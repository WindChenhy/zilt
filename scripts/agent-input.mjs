// v0.13.3：Windows CDP Input.* 虚拟输入与「操作 → 截图 → 断言」闭环。
// 仅用 Node 内建模块实现最小 RFC6455 WebSocket 客户端，兼容 Node 20+；
// 真实输入仅 Windows 实装（其他平台返回 NotImplemented，编译/测试对齐）。
import { connect as netConnect } from 'node:net';
import { randomBytes } from 'node:crypto';
import { writeFileSync } from 'node:fs';

const MAX_FRAME_BYTES = 8 * 1024 * 1024;
const MAX_MESSAGE_BYTES = 16 * 1024 * 1024;
const DISCOVERY_TIMEOUT_MS = 5000;

export class CdpClient {
  constructor(wsUrl) {
    this.wsUrl = wsUrl;
    this.socket = null;
    this.buffer = Buffer.alloc(0);
    this.handshaken = false;
    this.nextId = 1;
    this.pending = new Map();
    this.fragments = [];
    this.fragmentOpcode = null;
    this.fragmentBytes = 0;
    this.closed = false;
  }

  connect(timeout_ms = 10000) {
    const url = new URL(this.wsUrl);
    if (url.protocol !== 'ws:') throw new Error('ws:// URL required');
    const port = Number(url.port || 80);
    return new Promise((resolve, reject) => {
      const socket = netConnect({ host: url.hostname, port });
      this.socket = socket;
      let settled = false;
      const timer = setTimeout(() => {
        if (!settled) { settled = true; reject(new Error('CDP connect timeout')); }
        try { socket.destroy(); } catch {}
      }, timeout_ms);
      const fail = (err) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        reject(err);
      };
      socket.on('error', (err) => fail(err));
      socket.on('close', () => {
        this.closed = true;
        for (const [, p] of this.pending) p.reject(new Error('CDP socket closed'));
        this.pending.clear();
      });
      socket.on('data', (chunk) => {
        this.buffer = Buffer.concat([this.buffer, chunk]);
        if (!this.handshaken) {
          const idx = this.buffer.indexOf('\r\n\r\n');
          if (idx < 0) return;
          const head = this.buffer.subarray(0, idx).toString('utf8');
          this.buffer = this.buffer.subarray(idx + 4);
          if (!head.startsWith('HTTP/1.1 101')) return fail(new Error(`WebSocket upgrade failed: ${head.split('\r\n')[0]}`));
          this.handshaken = true;
          settled = true;
          clearTimeout(timer);
          resolve(this);
        }
        this.drainFrames();
      });
      socket.on('connect', () => {
        const key = randomBytes(16).toString('base64');
        socket.write(
          `GET ${url.pathname}${url.search || ''} HTTP/1.1\r\n` +
          `Host: ${url.host}\r\n` +
          'Upgrade: websocket\r\nConnection: Upgrade\r\n' +
          `Sec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`,
        );
      });
    });
  }

  drainFrames() {
    while (!this.closed && this.buffer.length >= 2) {
      const b0 = this.buffer[0];
      const b1 = this.buffer[1];
      const fin = (b0 & 0x80) !== 0;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f;
      let offset = 2;
      if (len === 126) {
        if (this.buffer.length < 4) return;
        len = this.buffer.readUInt16BE(2);
        offset = 4;
      } else if (len === 127) {
        if (this.buffer.length < 10) return;
        len = Number(this.buffer.readBigUInt64BE(2));
        offset = 10;
      }
      if (!Number.isSafeInteger(len) || len > MAX_FRAME_BYTES) {
        this.close();
        return;
      }
      const maskLen = masked ? 4 : 0;
      if (this.buffer.length < offset + maskLen + len) return;
      let payload = this.buffer.subarray(offset + maskLen, offset + maskLen + len);
      if (masked) {
        const mask = this.buffer.subarray(offset, offset + 4);
        payload = Buffer.from(payload);
        for (let i = 0; i < payload.length; i++) payload[i] ^= mask[i % 4];
      }
      this.buffer = this.buffer.subarray(offset + maskLen + len);
      if (opcode === 0x9) { this.sendFrame(0xa, payload); continue; }
      if (opcode === 0x8) { this.close(); return; }
      if (opcode === 0xa) continue;
      if (opcode === 0x1 || opcode === 0x2) {
        if (this.fragmentOpcode !== null) { this.close(); return; }
        if (fin) {
          this.handleMessage(opcode, payload);
          continue;
        }
        this.fragmentOpcode = opcode;
        this.fragments = [payload];
        this.fragmentBytes = payload.length;
        if (this.fragmentBytes > MAX_MESSAGE_BYTES) { this.close(); return; }
        continue;
      }
      if (opcode === 0x0) {
        if (this.fragmentOpcode === null) { this.close(); return; }
        this.fragments.push(payload);
        this.fragmentBytes += payload.length;
        if (this.fragmentBytes > MAX_MESSAGE_BYTES) { this.close(); return; }
        if (!fin) continue;
        const startOpcode = this.fragmentOpcode;
        const data = Buffer.concat(this.fragments);
        this.fragments = [];
        this.fragmentOpcode = null;
        this.fragmentBytes = 0;
        this.handleMessage(startOpcode, data);
      }
    }
  }

  handleMessage(opcode, payload) {
    if (opcode !== 0x1) return; // CDP 为 JSON-RPC 文本消息；二进制帧忽略
    let msg;
    try { msg = JSON.parse(payload.toString('utf8')); } catch { return; }
    if (msg.id === undefined) return;
    const waiter = this.pending.get(msg.id);
    if (!waiter) return;
    this.pending.delete(msg.id);
    clearTimeout(waiter.timer);
    if (msg.error) waiter.reject(new Error(msg.error.message || 'CDP error'));
    else waiter.resolve(msg.result);
  }

  sendFrame(opcode, payload) {
    const data = Buffer.isBuffer(payload) ? payload : Buffer.from(String(payload), 'utf8');
    const mask = randomBytes(4);
    let header;
    if (data.length < 126) {
      header = Buffer.alloc(6);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | data.length;
      mask.copy(header, 2);
    } else if (data.length < 65536) {
      header = Buffer.alloc(8);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | 126;
      header.writeUInt16BE(data.length, 2);
      mask.copy(header, 4);
    } else {
      header = Buffer.alloc(14);
      header[0] = 0x80 | opcode;
      header[1] = 0x80 | 127;
      header.writeBigUInt64BE(BigInt(data.length), 2);
      mask.copy(header, 10);
    }
    const masked = Buffer.from(data);
    for (let i = 0; i < masked.length; i++) masked[i] ^= mask[i % 4];
    this.socket.write(Buffer.concat([header, masked]));
  }

  call(method, params = {}, timeout_ms = 15000) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`CDP timeout: ${method}`));
      }, timeout_ms);
      this.pending.set(id, { resolve, reject, timer });
      this.sendFrame(0x1, JSON.stringify({ id, method, params }));
    });
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    try { this.sendFrame(0x8, Buffer.alloc(0)); } catch {}
    try { this.socket?.destroy(); } catch {}
  }
}

export async function discoverPage(port = 9223) {
  const url = `http://127.0.0.1:${port}/json/list`;
  const res = await fetch(url, { signal: AbortSignal.timeout(DISCOVERY_TIMEOUT_MS) });
  if (!res.ok) throw new Error(`CDP discovery failed: HTTP ${res.status}`);
  const targets = await res.json();
  const page = (Array.isArray(targets) ? targets : []).find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
  if (!page) throw new Error('no CDP page target');
  return page;
}

const KEY_CODES = {
  Enter: 13, Escape: 27, Tab: 9, Backspace: 8, Delete: 46, Home: 36, End: 35,
  ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40, Space: 32,
};

export class VirtualInput {
  constructor(session) {
    this.session = session;
    this.client = null;
  }

  async cdp() {
    if (this.client && !this.client.closed) return this.client;
    const url = this.session.cdpUrl || (await discoverPage(this.session.cdpPort)).webSocketDebuggerUrl;
    const client = new CdpClient(url);
    await client.connect();
    this.client = client;
    return client;
  }

  close() { this.client?.close(); this.client = null; }

  async dispatch(tool, a) {
    const cdp = await this.cdp();
    switch (tool) {
      case 'input.connect': {
        const page = this.session.cdpUrl ? { url: this.session.cdpUrl } : await discoverPage(a.port ?? this.session.cdpPort);
        await this.cdp();
        return { connected: true, url: page.url, title: page.title || null, port: a.port ?? this.session.cdpPort };
      }
      case 'input.mouseMove':
        await cdp.call('Input.dispatchMouseEvent', { type: 'mouseMoved', x: a.x, y: a.y });
        return { x: a.x, y: a.y, action: 'mouseMove' };
      case 'input.mouseClick': {
        const button = a.button ?? 'left';
        const base = { x: a.x, y: a.y, button, clickCount: 1 };
        await cdp.call('Input.dispatchMouseEvent', { ...base, type: 'mousePressed', buttons: 1 });
        await cdp.call('Input.dispatchMouseEvent', { ...base, type: 'mouseReleased', buttons: 0 });
        return { x: a.x, y: a.y, button, action: 'mouseClick' };
      }
      case 'input.mouseDrag': {
        const steps = a.steps ?? 8;
        await cdp.call('Input.dispatchMouseEvent', { type: 'mouseMoved', x: a.from.x, y: a.from.y, buttons: 0 });
        await cdp.call('Input.dispatchMouseEvent', { type: 'mousePressed', x: a.from.x, y: a.from.y, button: 'left', buttons: 1, clickCount: 1 });
        for (let i = 1; i <= steps; i++) {
          const x = a.from.x + (a.to.x - a.from.x) * i / steps;
          const y = a.from.y + (a.to.y - a.from.y) * i / steps;
          await cdp.call('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, button: 'left', buttons: 1 });
        }
        await cdp.call('Input.dispatchMouseEvent', { type: 'mouseReleased', x: a.to.x, y: a.to.y, button: 'left', buttons: 0, clickCount: 1 });
        return { from: a.from, to: a.to, steps, action: 'mouseDrag' };
      }
      case 'input.keyboardType':
        await cdp.call('Input.insertText', { text: a.text });
        return { chars: a.text.length, action: 'keyboardType' };
      case 'input.keyboardKey': {
        const code = KEY_CODES[a.key] ?? 0;
        const base = { key: a.key, code: a.key, windowsVirtualKeyCode: code, nativeVirtualKeyCode: code, modifiers: a.modifiers ?? 0 };
        await cdp.call('Input.dispatchKeyEvent', { ...base, type: 'rawKeyDown' });
        await cdp.call('Input.dispatchKeyEvent', { ...base, type: 'keyUp' });
        return { key: a.key, action: 'keyboardKey' };
      }
      case 'input.scroll':
        await cdp.call('Input.dispatchMouseEvent', {
          type: 'mouseWheel', x: a.x, y: a.y, deltaX: a.deltaX ?? 0, deltaY: a.deltaY ?? 0,
        });
        return { x: a.x, y: a.y, deltaX: a.deltaX ?? 0, deltaY: a.deltaY ?? 0, action: 'scroll' };
      case 'input.waitFor': {
        const expr = buildProbe(a);
        const timeout = a.timeout_ms ?? 5000;
        const deadline = Date.now() + timeout;
        let last = false;
        while (Date.now() <= deadline) {
          last = await evalBool(cdp, expr);
          if (last) return { matched: true, selector: a.selector ?? null, text: a.text ?? null };
          await sleep(50);
        }
        this.fail('WaitTimeout', `condition not met within ${timeout}ms`);
      }
      case 'input.assert': {
        const expr = buildProbe(a);
        const matched = await evalBool(cdp, expr);
        if (!matched) this.fail('AssertionFailed', `assertion failed: ${JSON.stringify(a)}`);
        return { matched: true, assertion: a };
      }
      case 'input.sequence': {
        const results = [];
        for (const step of a.steps) {
          if (step.tool === 'input.sequence') this.fail('InvalidArgument', 'nested input.sequence is forbidden');
          const v = this.session.validate(step.tool, step.args || {});
          if (v) throw Object.assign(new Error(v.error.message), { agentCode: v.error.code });
          results.push(await this.dispatch(step.tool, step.args || {}));
        }
        let shot = null;
        if (a.shot_out) {
          const p = this.session.inside(a.shot_out);
          if (!p.ok) this.fail('InvalidPath', p.reason);
          const r = await cdp.call('Page.captureScreenshot', { format: 'png' });
          if (typeof r?.data !== 'string') this.fail('ScreenshotFailed', 'CDP returned no screenshot data');
          const buf = Buffer.from(r.data, 'base64');
          const { mkdirSync } = await import('node:fs');
          const { dirname } = await import('node:path');
          mkdirSync(dirname(p.path), { recursive: true });
          writeFileSync(p.path, buf);
          shot = { path: p.relative, bytes: buf.length };
        }
        let assertion = null;
        if (a.assert) {
          const v = this.session.validate('input.assert', a.assert);
          if (v) throw Object.assign(new Error(v.error.message), { agentCode: v.error.code });
          assertion = await this.dispatch('input.assert', a.assert);
        }
        return { steps: results, shot, assertion };
      }
      default:
        this.fail('ToolNotFound', `unknown input tool: ${tool}`);
    }
  }

  fail(code, message) {
    const err = new Error(message);
    err.agentCode = code;
    throw err;
  }
}

function sleep(ms) { return new Promise((r) => setTimeout(r, ms)); }

function buildProbe(a) {
  const checks = [];
  if (a.selector) checks.push(`!!document.querySelector(${JSON.stringify(a.selector)})`);
  if (a.text !== undefined) checks.push(`document.body && document.body.innerText.includes(${JSON.stringify(a.text)})`);
  if (a.visible === true && a.selector) {
    checks.push(`(() => { const e = document.querySelector(${JSON.stringify(a.selector)}); return !!e && !!(e.offsetWidth || e.offsetHeight || e.getClientRects().length); })()`);
  }
  return `(() => { try { return ${checks.join(' && ') || 'false'}; } catch (e) { return false; } })()`;
}

async function evalBool(cdp, expression) {
  const r = await cdp.call('Runtime.evaluate', { expression, returnByValue: true });
  return r?.result?.value === true;
}
