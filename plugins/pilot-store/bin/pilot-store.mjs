#!/usr/bin/env node
// pilot-store — v0.7.2 试点插件：KV 存储扩展点验证。
// 状态自持（<插件根>/data/pilot-store.json）——内置 store 保持默认；
// manifest permissions.fs 声明 pluginData/**（宿主代理执行点待 v0.7.x 后续，本试点自持状态）。
// 行协议：一行一条 JSON-RPC；每个响应必须单行（宿主按 \n 分帧）。
import { createInterface } from 'node:readline';
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const DATA = join(dirname(fileURLToPath(import.meta.url)), '..', 'data', 'pilot-store.json');
function load() {
  try { return JSON.parse(readFileSync(DATA, 'utf-8')); } catch { return {}; }
}
function save(map) {
  mkdirSync(dirname(DATA), { recursive: true });
  writeFileSync(DATA, JSON.stringify(map, null, 2));
}

const TOOLS = [
  { name: 'set', description: '写入键值', inputSchema: { type: 'object', properties: { key: { type: 'string' }, value: {} }, required: ['key'] } },
  { name: 'get', description: '读取键值', inputSchema: { type: 'object', properties: { key: { type: 'string' } }, required: ['key'] } },
  { name: 'delete', description: '删除键', inputSchema: { type: 'object', properties: { key: { type: 'string' } }, required: ['key'] } },
];

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on('line', (line) => {
  if (!line.trim()) return;
  let msg;
  try { msg = JSON.parse(line); } catch { return; }
  if (!msg.id) return;
  let resp;
  if (msg.method === 'initialize') {
    resp = { jsonrpc: '2.0', id: msg.id, result: {
      protocolVersion: '2024-11-05', capabilities: { tools: {} },
      serverInfo: { name: 'pilot-store', version: '0.1.0' },
    } };
  } else if (msg.method === 'tools/list') {
    resp = { jsonrpc: '2.0', id: msg.id, result: { tools: TOOLS } };
  } else if (msg.method === 'tools/call') {
    const tool = msg.params?.name;
    const args = msg.params?.arguments ?? {};
    const map = load();
    let out;
    if (tool === 'set') { map[args.key] = args.value; save(map); out = { ok: true, key: args.key }; }
    else if (tool === 'get') out = { key: args.key, value: map[args.key] ?? null };
    else if (tool === 'delete') { const had = args.key in map; delete map[args.key]; save(map); out = { ok: had, key: args.key }; }
    else { resp = { jsonrpc: '2.0', id: msg.id, error: { code: -32601, message: `unknown tool ${tool}` } }; return; }
    resp = { jsonrpc: '2.0', id: msg.id, result: { content: [{ type: 'text', text: JSON.stringify(out) }] } };
  } else {
    return;
  }
  process.stdout.write(JSON.stringify(resp) + '\n');
});
rl.on('close', () => process.exit(0));
