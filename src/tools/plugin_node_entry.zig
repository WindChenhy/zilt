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
