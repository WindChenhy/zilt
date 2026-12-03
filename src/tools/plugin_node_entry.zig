//! v0.7.1：`zilt plugin new` 生成的 Node 入口源码（comptime 字符串——脚手架
//! 原样写出）。行协议：一行一条 JSON-RPC（initialize / tools/list / tools/call），
//! 与宿主 plugin_host 对齐；**每个响应必须单行**（宿主按 \n 分帧）。

pub const source =
    \\#!/usr/bin/env node
    \\// <name> — Zilt 插件入口（MCP stdio）。工具面：TOOLS + tools/call 分支。
    \\// 规则：每个响应必须单行（宿主按 \n 分帧）；tools/list 返回的工具名
    \\// 必须全部出现在 zilt-plugin.json 的 provides.commands（装载时校验）。
    \\import { createInterface } from 'node:readline';
    \\const TOOLS = [
    \\  {
    \\    name: 'hello',
    \\    description: '回显 name（演示）',
    \\    inputSchema: { type: 'object', properties: { name: { type: 'string' } } },
    \\  },
    \\];
    \\const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
    \\rl.on('line', (line) => {
    \\  if (!line.trim()) return;
    \\  let msg;
    \\  try { msg = JSON.parse(line); } catch { return; }
    \\  if (!msg.id) { // 通知不回包
    \\    // v0.7.6：宿主事件（manifest subscribes 命中）→ 回显为插件事件
    \\    // （provides.events 白名单；JS 侧收到 pluginEvent {event,payload}）
    \\    if (msg.method === 'zilt/host-event') {
    \\      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'zilt/plugin-event',
    \\        params: { event: 'echoEvent', payload: msg.params } }) + '\n');
    \\    }
    \\    return;
    \\  }
    \\  let resp;
    \\  if (msg.method === 'initialize') {
    \\    resp = { jsonrpc: '2.0', id: msg.id, result: {
    \\      protocolVersion: '2024-11-05',
    \\      capabilities: { tools: {} },
    \\      serverInfo: { name: '<name>', version: '0.1.0' },
    \\    } };
    \\  } else if (msg.method === 'tools/list') {
    \\    resp = { jsonrpc: '2.0', id: msg.id, result: { tools: TOOLS } };
    \\  } else if (msg.method === 'tools/call') {
    \\    const tool = msg.params?.name;
    \\    const args = msg.params?.arguments ?? {};
    \\    if (tool === 'hello') {
    \\      const text = JSON.stringify({ hello: args.name ?? 'world' });
    \\      resp = { jsonrpc: '2.0', id: msg.id, result: { content: [{ type: 'text', text }] } };
    \\    } else {
    \\      resp = { jsonrpc: '2.0', id: msg.id, error: { code: -32601, message: `unknown tool ${tool}` } };
    \\    }
    \\  } else {
    \\    return;
    \\  }
    \\  process.stdout.write(JSON.stringify(resp) + '\n');
    \\});
    \\rl.on('close', () => process.exit(0));
    \\
;

/// v0.8.2：`--with-settings` 变体——额外提供 settings 工具与反向 `zilt/settings`
/// 请求辅助（按 id 匹配回包、忽略无关行；单行响应）。
pub const source_with_settings =
    \\#!/usr/bin/env node
    \\// <name> — Zilt 插件入口（MCP stdio）。工具面：hello + settings（反向 zilt/settings）。
    \\// 规则：每个响应必须单行（宿主按 \n 分帧）；tools/list 返回的工具名
    \\// 必须全部出现在 zilt-plugin.json 的 provides.commands（装载时校验）。
    \\import { createInterface } from 'node:readline';
    \\const TOOLS = [
    \\  {
    \\    name: 'hello',
    \\    description: '回显 name（演示）',
    \\    inputSchema: { type: 'object', properties: { name: { type: 'string' } } },
    \\  },
    \\  {
    \\    name: 'settings',
    \\    description: '读写插件设置（反向 zilt/settings：get/set/all）',
    \\    inputSchema: {
    \\      type: 'object',
    \\      properties: {
    \\        action: { type: 'string', enum: ['get', 'set', 'all'] },
    \\        key: { type: 'string' },
    \\        value: {},
    \\      },
    \\    },
    \\  },
    \\];
    \\let hostSeq = 900000;
    \\const pending = new Map();
    \\function hostRequest(method, params) {
    \\  return new Promise((resolve, reject) => {
    \\    const id = ++hostSeq;
    \\    pending.set(id, { resolve, reject });
    \\    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    \\  });
    \\}
    \\function reply(id, result) {
    \\  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, result }) + '\n');
    \\}
    \\function replyError(id, code, message) {
    \\  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, error: { code, message } }) + '\n');
    \\}
    \\const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
    \\rl.on('line', async (line) => {
    \\  if (!line.trim()) return;
    \\  let msg;
    \\  try { msg = JSON.parse(line); } catch { return; }
    \\  // 反向请求的回包（有 id、无 method）→ 按 id 交给等待者；无关行忽略
    \\  if (msg.id !== undefined && msg.method === undefined) {
    \\    const waiter = pending.get(msg.id);
    \\    if (!waiter) return;
    \\    pending.delete(msg.id);
    \\    if (msg.error) waiter.reject(new Error((msg.error && msg.error.message) || 'host error'));
    \\    else waiter.resolve(msg.result);
    \\    return;
    \\  }
    \\  if (!msg.id) { // 通知不回包
    \\    if (msg.method === 'zilt/host-event') {
    \\      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'zilt/plugin-event',
    \\        params: { event: 'echoEvent', payload: msg.params } }) + '\n');
    \\    }
    \\    return;
    \\  }
    \\  try {
    \\    if (msg.method === 'initialize') {
    \\      reply(msg.id, {
    \\        protocolVersion: '2024-11-05',
    \\        capabilities: { tools: {} },
    \\        serverInfo: { name: '<name>', version: '0.1.0' },
    \\      });
    \\    } else if (msg.method === 'tools/list') {
    \\      reply(msg.id, { tools: TOOLS });
    \\    } else if (msg.method === 'tools/call') {
    \\      const tool = msg.params?.name;
    \\      const args = msg.params?.arguments ?? {};
    \\      if (tool === 'hello') {
    \\        reply(msg.id, { content: [{ type: 'text', text: JSON.stringify({ hello: args.name ?? 'world' }) }] });
    \\      } else if (tool === 'settings') {
    \\        const action = args.action ?? 'all';
    \\        const params = action === 'get' ? { action: 'get', key: args.key }
    \\          : action === 'set' ? { action: 'set', key: args.key, value: args.value }
    \\          : { action: 'all' };
    \\        const result = await hostRequest('zilt/settings', params);
    \\        const text = JSON.stringify(action === 'all' ? { values: result.values } : { value: result.value });
    \\        reply(msg.id, { content: [{ type: 'text', text }] });
    \\      } else {
    \\        replyError(msg.id, -32601, `unknown tool ${tool}`);
    \\      }
    \\    }
    \\  } catch (err) {
    \\    replyError(msg.id, -32603, String((err && err.message) || err));
    \\  }
    \\});
    \\rl.on('close', () => process.exit(0));
    \\
;
