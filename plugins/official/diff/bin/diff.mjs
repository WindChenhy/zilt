#!/usr/bin/env node
// diff — Zilt 官方插件（v0.13.1 精选集）。
// 文本统一 diff 与 JSON 结构差异（LCS 有界计算）。
// 所有能力均为本地纯计算或经宿主反向 RPC；不使用 node:fs/http/https/net/child_process。
import { createInterface } from 'node:readline';

const TOOLS = [
  {
    "name": "diffLines",
    "description": "生成统一 diff 文本与变更统计",
    "inputSchema": {
      "type": "object",
      "properties": {
        "left": {
          "type": "string"
        },
        "right": {
          "type": "string"
        }
      },
      "required": []
    }
  },
  {
    "name": "diffJson",
    "description": "递归比较两个 JSON 值",
    "inputSchema": {
      "type": "object",
      "properties": {
        "left": {},
        "right": {}
      },
      "required": []
    }
  }
];
const MAX_LINES = 1200;
const MAX_DEPTH = 16;
const MAX_NODES = 4096;

function linesOf(text, label) {
  if (typeof text !== 'string') throw new Error(`${label} is required`);
  const lines = text.replace(/\r\n?/g, '\n').split('\n');
  if (lines.length > MAX_LINES) throw new Error(`${label} too many lines`);
  return lines;
}

function buildOps(left, right) {
  const n = left.length, m = right.length;
  const dp = new Uint32Array((n + 1) * (m + 1));
  const stride = m + 1;
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      dp[i * stride + j] = left[i] === right[j]
        ? dp[(i + 1) * stride + j + 1] + 1
        : Math.max(dp[(i + 1) * stride + j], dp[i * stride + j + 1]);
    }
  }
  const ops = [];
  let i = 0, j = 0;
  while (i < n && j < m) {
    if (left[i] === right[j]) { ops.push({ kind: 'eq', text: left[i], a: i + 1, b: j + 1 }); i++; j++; }
    else if (dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) { ops.push({ kind: 'del', text: left[i], a: i + 1 }); i++; }
    else { ops.push({ kind: 'add', text: right[j], b: j + 1 }); j++; }
  }
  while (i < n) { ops.push({ kind: 'del', text: left[i], a: i + 1 }); i++; }
  while (j < m) { ops.push({ kind: 'add', text: right[j], b: j + 1 }); j++; }
  return ops;
}

function diffLines(args) {
  const left = linesOf(args?.left, 'left');
  const right = linesOf(args?.right, 'right');
  const context = args?.context ?? 3;
  if (!Number.isInteger(context) || context < 0 || context > 20) throw new Error('context must be an integer in 0..20');
  const ops = buildOps(left, right);
  const added = ops.filter((o) => o.kind === 'add').length;
  const removed = ops.filter((o) => o.kind === 'del').length;
  const changed = [];
  ops.forEach((o, idx) => { if (o.kind !== 'eq') changed.push(idx); });
  const hunks = [];
  let active = null;
  for (const idx of changed) {
    const start = Math.max(0, idx - context);
    const end = Math.min(ops.length, idx + context + 1);
    if (active && start <= active.end) { active.end = Math.max(active.end, end); continue; }
    active = { start, end };
    hunks.push(active);
  }
  const prefixA = new Uint32Array(ops.length + 1);
  const prefixB = new Uint32Array(ops.length + 1);
  for (let i = 0; i < ops.length; i++) {
    prefixA[i + 1] = prefixA[i] + (ops[i].kind !== 'add' ? 1 : 0);
    prefixB[i + 1] = prefixB[i] + (ops[i].kind !== 'del' ? 1 : 0);
  }
  const renderHunk = (h) => {
    const aCount = prefixA[h.end] - prefixA[h.start];
    const bCount = prefixB[h.end] - prefixB[h.start];
    const consumedA = prefixA[h.start];
    const consumedB = prefixB[h.start];
    const aStart = aCount === 0 ? consumedA : consumedA + 1;
    const bStart = bCount === 0 ? consumedB : consumedB + 1;
    const body = [];
    for (let i = h.start; i < h.end; i++) {
      const o = ops[i];
      body.push(`${o.kind === 'add' ? '+' : o.kind === 'del' ? '-' : ' '}${o.text}`);
    }
    return [`@@ -${aStart},${aCount} +${bStart},${bCount} @@`, ...body].join('\n');
  };
  return {
    added, removed, hunks: hunks.length,
    unified: hunks.length ? hunks.map(renderHunk).join('\n') : '',
  };
}

function diffJson(args) {
  if (args?.left === undefined || args?.right === undefined) throw new Error('left and right are required');
  const changes = [];
  let nodes = 0;
  const walk = (a, b, path) => {
    if (++nodes > MAX_NODES) throw new Error('json too large');
    if (path.length > MAX_DEPTH) throw new Error('json too deep');
    const bothObj = a && b && typeof a === 'object' && !Array.isArray(a) &&
      b && typeof b === 'object' && !Array.isArray(b);
    const bothArr = Array.isArray(a) && Array.isArray(b);
    if (bothObj) {
      const keys = [...new Set([...Object.keys(a), ...Object.keys(b)])].sort();
      for (const k of keys) {
        const child = path ? `${path}.${k}` : k;
        if (!(k in a)) changes.push({ path: child, kind: 'added', after: b[k] });
        else if (!(k in b)) changes.push({ path: child, kind: 'removed', before: a[k] });
        else walk(a[k], b[k], child);
      }
      return;
    }
    if (bothArr) {
      const len = Math.max(a.length, b.length);
      for (let i = 0; i < len; i++) {
        const child = `${path}[${i}]`;
        if (i >= a.length) changes.push({ path: child, kind: 'added', after: b[i] });
        else if (i >= b.length) changes.push({ path: child, kind: 'removed', before: a[i] });
        else walk(a[i], b[i], child);
      }
      return;
    }
    if (JSON.stringify(a) !== JSON.stringify(b)) {
      changes.push({ path: path || '$', kind: 'changed', before: a, after: b });
    }
  };
  walk(args.left, args.right, '');
  return { equal: changes.length === 0, changes };
}

const HANDLERS = { diffLines, diffJson };
;
let hostSeq = 900000;
const pending = new Map();

function hostRequest(method, params) {
  return new Promise((resolve, reject) => {
    const id = ++hostSeq;
    pending.set(id, { resolve, reject });
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
  });
}

function reply(id, result) {
  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, result }) + '\n');
}

function replyError(id, code, message) {
  process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, error: { code, message } }) + '\n');
}

function textResult(value) {
  return { content: [{ type: 'text', text: JSON.stringify(value) }] };
}

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on('line', (line) => {
  if (!line.trim()) return;
  let msg;
  try { msg = JSON.parse(line); } catch { return; }
  if (msg.id !== undefined && msg.method === undefined) {
    const waiter = pending.get(msg.id);
    if (!waiter) return;
    pending.delete(msg.id);
    if (msg.error) waiter.reject(new Error(msg.error.message || 'host error'));
    else waiter.resolve(msg.result);
    return;
  }
  if (msg.id === undefined) return;
  try {
    if (msg.method === 'initialize') {
      reply(msg.id, {
        protocolVersion: '2024-11-05',
        capabilities: { tools: {} },
        serverInfo: { name: 'diff', version: '1.0.0' },
      });
      return;
    }
    if (msg.method === 'tools/list') {
      reply(msg.id, { tools: TOOLS });
      return;
    }
    if (msg.method !== 'tools/call') {
      replyError(msg.id, -32601, `unknown method ${msg.method}`);
      return;
    }
    const name = msg.params?.name;
    const fn = HANDLERS[name];
    if (!fn) {
      replyError(msg.id, -32601, `unknown tool ${name}`);
      return;
    }
    Promise.resolve(fn(msg.params?.arguments ?? {}))
      .then((value) => reply(msg.id, textResult(value)))
      .catch((err) => replyError(msg.id, -32000, String((err && err.message) || err)));
  } catch (err) {
    replyError(msg.id, -32603, String((err && err.message) || err));
  }
});
rl.on('close', () => process.exit(0));
