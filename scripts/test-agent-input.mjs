#!/usr/bin/env node
// v0.13.3：虚拟输入 MCP 工具面单测 + 本地 mock CDP WebSocket 闭环 E2E。
// 只用 Node 内建模块；mock CDP 在任意平台验证 RFC6455 帧、Input.* 映射与「操作→截图→断言」闭环；
// 真实输入门控仅 Windows（其他平台未开 mock 开关时返回 NotImplemented）。
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createInterface } from 'node:readline';
import { createServer } from 'node:http';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const server = join(root, 'scripts', 'agent-mcp.mjs');
const failures = [];
function check(cond, label, detail = '') {
  if (cond) console.log(`  PASS ${label}`);
  else { console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`); failures.push(label); }
}

const PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l7kAAAAASUVORK5CYII=',
  'base64',
);

function frame(opcode, payload, fin = true) {
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(String(payload), 'utf8');
  const head = Buffer.alloc(data.length < 126 ? 2 : 4);
  head[0] = (fin ? 0x80 : 0x00) | opcode;
  if (data.length < 126) head[1] = data.length;
  else { head[1] = 126; head.writeUInt16BE(data.length, 2); }
  return Buffer.concat([head, data]);
}

class MockCdp {
  constructor() {
    this.methods = [];
    this.fragment = false;
    this.state = { text: 'Zilt Mock', selector: '#app', clicks: [], keys: [], scrolls: [] };
    this.server = createServer((req, res) => {
      if (req.url === '/json/list') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify([{ type: 'page', url: 'zilt://mock', title: 'Mock', webSocketDebuggerUrl: this.wsUrl }]));
        return;
      }
      res.writeHead(404); res.end();
    });
    this.server.on('upgrade', (req, socket) => {
      const key = req.headers['sec-websocket-key'];
      const accept = createHash('sha1').update(`${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest('base64');
      socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n' +
        `Connection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
      let buf = Buffer.alloc(0);
      socket.on('error', () => {});
      socket.on('data', (chunk) => {
        buf = Buffer.concat([buf, chunk]);
        while (buf.length >= 2) {
          const len0 = buf[1] & 0x7f;
          let len = len0, off = 2;
          if (len0 === 126) { if (buf.length < 4) return; len = buf.readUInt16BE(2); off = 4; }
          else if (len0 === 127) { if (buf.length < 10) return; len = Number(buf.readBigUInt64BE(2)); off = 10; }
          if (buf.length < off + 4 + len) return;
          const mask = buf.subarray(off, off + 4);
          const data = Buffer.from(buf.subarray(off + 4, off + 4 + len));
          for (let i = 0; i < data.length; i++) data[i] ^= mask[i % 4];
          buf = buf.subarray(off + 4 + len);
          let msg;
          try { msg = JSON.parse(data.toString('utf8')); } catch { continue; }
          const result = this.handle(msg);
          const out = Buffer.from(JSON.stringify({ id: msg.id, result }), 'utf8');
          if (this.fragment) {
            const cut = Math.max(1, Math.floor(out.length / 2));
            socket.write(Buffer.concat([
              frame(0x1, out.subarray(0, cut), false),
              frame(0x0, out.subarray(cut), true),
            ]));
          } else {
            socket.write(frame(0x1, out));
          }
        }
      });
    });
  }

  async start() {
    await new Promise((r) => this.server.listen(0, '127.0.0.1', r));
    this.port = this.server.address().port;
    this.wsUrl = `ws://127.0.0.1:${this.port}/devtools/page/mock`;
  }
  stop() { this.server.close(); }

  handle(msg) {
    this.methods.push(msg.method);
    const p = msg.params || {};
    switch (msg.method) {
      case 'Input.dispatchMouseEvent':
        if (p.type === 'mousePressed' && p.button === 'left') {
          this.state.clicks.push({ x: p.x, y: p.y });
          this.state.text += ' clicked';
        }
        return {};
      case 'Input.insertText':
        this.state.text += p.text;
        return {};
      case 'Input.dispatchKeyEvent':
        if (p.type === 'rawKeyDown') this.state.keys.push(p.key);
        return {};
      case 'Page.captureScreenshot':
        return { data: PNG.toString('base64') };
      case 'Runtime.evaluate': {
        const doc = {
          body: { innerText: this.state.text },
          querySelector: (sel) => (sel === this.state.selector ? {
            offsetWidth: 100, offsetHeight: 40, getClientRects: () => [1],
          } : null),
        };
        const value = Boolean(new Function('document', `return (${p.expression})`)(doc));
        return { result: { value } };
      }
      default:
        return {};
    }
  }
}

class McpClient {
  constructor(env) {
    this.child = spawn(process.execPath, [server], { stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, ...env }, cwd: root });
    this.waiters = new Map();
    this.nextId = 1;
    this.stderr = '';
    this.child.stderr.on('data', (c) => { this.stderr += String(c); });
    this.rl = createInterface({ input: this.child.stdout });
    this.rl.on('line', (line) => {
      let msg;
      try { msg = JSON.parse(line); } catch { return; }
      const w = this.waiters.get(msg.id);
      if (w) { this.waiters.delete(msg.id); w(msg); }
    });
  }
  request(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.waiters.set(id, (msg) => msg.error ? reject(new Error(msg.error.message)) : resolve(msg.result));
      this.child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    });
  }
  async call(name, args = {}) {
    const r = await this.request('tools/call', { name, arguments: args });
    return JSON.parse(r.content[0].text);
  }
  close() { try { this.child.stdin.end(); } catch {} try { this.child.kill(); } catch {} }
}

async function main() {
  console.log('== Agent Virtual Input v0.13.3 ==');
  const cdp = new MockCdp();
  await cdp.start();
  const tmp = mkdtempSync(join(process.env.TEMP || '/tmp', 'zilt-input-e2e-'));
  const common = {
    ZILT_AGENT_ROOT: tmp,
    ZILT_AGENT_TOOLS: '*',
    ZILT_AGENT_VIRTUAL_INPUT: '1',
    ZILT_AGENT_CDP_URL: cdp.wsUrl,
  };
  const client = new McpClient({ ...common, ZILT_AGENT_ALLOW_MOCK_CDP: '1' });
  try {
    const list = await client.request('tools/list', {});
    check(list.tools.length === 20 && list.tools.filter((t) => t.name.startsWith('input.')).length === 10,
      '开启虚拟输入开关后 tools/list 暴露 10 个 input.* 工具');

    const conn = await client.call('input.connect', {});
    check(conn.ok && conn.data.connected === true && String(conn.data.url).startsWith('ws://127.0.0.1:'),
      'input.connect 发现并连接 CDP 页面', JSON.stringify(conn));
    check((await client.call('input.mouseMove', { x: 10, y: 20 })).ok, 'input.mouseMove 派发 Input.dispatchMouseEvent');
    const click = await client.call('input.mouseClick', { x: 12, y: 24, button: 'left' });
    check(click.ok && cdp.state.clicks.length === 1 && cdp.state.clicks[0].x === 12,
      'input.mouseClick 派发按下/释放并更新 mock 页面');
    check((await client.call('input.mouseDrag', { from: { x: 1, y: 2 }, to: { x: 30, y: 40 }, steps: 4 })).ok,
      'input.mouseDrag 多步拖拽');
    check((await client.call('input.keyboardType', { text: 'Hi' })).ok && cdp.state.text.includes('Hi'),
      'input.keyboardType 经 Input.insertText 输入文本');
    check((await client.call('input.keyboardKey', { key: 'Enter' })).ok && cdp.state.keys.includes('Enter'),
      'input.keyboardKey 派发 rawKeyDown/keyUp');
    check((await client.call('input.scroll', { x: 5, y: 6, deltaY: 120 })).ok, 'input.scroll 派发滚轮事件');
    cdp.fragment = true;
    const fragScroll = await client.call('input.scroll', { x: 7, y: 8, deltaY: 60 });
    cdp.fragment = false;
    check(fragScroll.ok && fragScroll.data.deltaY === 60,
      'WS 分片响应（FIN=0 文本 + FIN=1 续帧）正确重组', JSON.stringify(fragScroll));
    const wait = await client.call('input.waitFor', { text: 'clicked', timeout_ms: 1000 });
    check(wait.ok && wait.data.matched === true, 'input.waitFor 等待页面文本出现');
    check((await client.call('input.assert', { selector: '#app', text: 'Hi', visible: true })).ok,
      'input.assert 页面选择器/文本/可见性断言');
    const bad = await client.call('input.assert', { text: 'NOT_PRESENT' });
    check(!bad.ok && bad.error.code === 'AssertionFailed', 'input.assert 失败返回 AssertionFailed');

    const seq = await client.call('input.sequence', {
      steps: [
        { tool: 'input.mouseClick', args: { x: 44, y: 55 } },
        { tool: 'input.keyboardType', args: { text: 'Zilt' } },
      ],
      shot_out: 'shots/closed-loop.png',
      assert: { text: 'Zilt' },
    });
    check(seq.ok && seq.data.steps.length === 2 && seq.data.shot?.bytes === PNG.length &&
      seq.data.assertion?.matched === true, 'input.sequence 操作→截图→断言闭环', JSON.stringify(seq).slice(0, 300));
    const shotPath = join(tmp, 'shots', 'closed-loop.png');
    check(existsSync(shotPath) && readFileSync(shotPath).subarray(0, 8).equals(PNG.subarray(0, 8)),
      '闭环截图 PNG 落盘且魔数合法');
    check(cdp.methods.includes('Page.captureScreenshot') && cdp.methods.includes('Runtime.evaluate') &&
      cdp.methods.includes('Input.dispatchMouseEvent'), 'mock CDP 收到 Input / Runtime / Page 方法');
    const audit = await client.call('logs', { source: 'audit', lines: 100 });
    check(audit.ok && audit.data.lines.some((l) => l.includes('"tool":"input.sequence"')) &&
      audit.data.lines.some((l) => l.includes('"code":"AssertionFailed"')),
      '虚拟输入调用审计记录成功与断言失败');
  } finally {
    client.close();
  }

  // 默认关闭开关：即使 ZILT_AGENT_TOOLS=*，未设 ZILT_AGENT_VIRTUAL_INPUT=1 也拒绝
  const off = new McpClient({ ZILT_AGENT_ROOT: tmp, ZILT_AGENT_TOOLS: '*', ZILT_AGENT_AUDIT: '0', ZILT_AGENT_CDP_URL: cdp.wsUrl });
  try {
    const list = await off.request('tools/list', {});
    check(list.tools.length === 10 && !list.tools.some((t) => t.name.startsWith('input.')),
      '默认关闭时不暴露 input.* 工具');
    const denied = await off.call('input.mouseClick', { x: 1, y: 2 });
    check(!denied.ok && ['ToolDenied', 'VirtualInputDisabled'].includes(denied.error.code),
      '默认关闭时拒绝 input.* 调用', JSON.stringify(denied));
  } finally { off.close(); }

  // 平台门控：非 Windows 且无 mock 开关时返回 NotImplemented
  if (process.platform !== 'win32') {
    const gate = new McpClient({ ...common, ZILT_AGENT_AUDIT: '0' });
    try {
      const r = await gate.call('input.mouseMove', { x: 1, y: 2 });
      check(!r.ok && r.error.code === 'NotImplemented', '非 Windows 虚拟输入返回 NotImplemented（编译/测试对齐）');
    } finally { gate.close(); }
  } else {
    console.log('  SKIP 非 Windows NotImplemented 门控（当前为 Windows）');
  }

  cdp.stop();
  rmSync(tmp, { recursive: true, force: true });
  console.log('');
  if (failures.length === 0) { console.log('agent-input: all passed'); process.exit(0); }
  console.log(`agent-input: ${failures.length} failure(s)`);
  process.exit(1);
}

main().catch((err) => { console.error(err); process.exit(1); });
