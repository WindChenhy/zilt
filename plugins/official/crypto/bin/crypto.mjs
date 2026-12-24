#!/usr/bin/env node
// crypto — Zilt 官方插件（v0.13.1 精选集）。
// SHA-256 / HMAC / 编解码（本地纯计算，仅使用 Node 标准 crypto）。
// 所有能力均为本地纯计算或经宿主反向 RPC；不使用 node:fs/http/https/net/child_process。
import { createInterface } from 'node:readline';
import { createHash, createHmac, randomBytes as cryptoRandomBytes } from 'node:crypto';

const TOOLS = [
  {
    "name": "sha256",
    "description": "计算 SHA-256 摘要（text/hex/base64 三选一）",
    "inputSchema": {
      "type": "object",
      "properties": {
        "text": {
          "type": "string"
        }
      },
      "required": []
    }
  },
  {
    "name": "hmac",
    "description": "计算 HMAC-SHA-256 / HMAC-SHA-512",
    "inputSchema": {
      "type": "object",
      "properties": {
        "key": {
          "type": "string"
        },
        "text": {
          "type": "string"
        }
      },
      "required": []
    }
  },
  {
    "name": "randomBytes",
    "description": "生成安全随机字节",
    "inputSchema": {
      "type": "object",
      "properties": {
        "bytes": {
          "type": "integer"
        }
      },
      "required": []
    }
  },
  {
    "name": "encode",
    "description": "在 utf8 / hex / base64 / base64url 间转换",
    "inputSchema": {
      "type": "object",
      "properties": {
        "data": {
          "type": "string"
        }
      },
      "required": []
    }
  }
];
const MAX_BYTES = 1 << 20;
const ALGS = { sha256: 'sha256', sha512: 'sha512' };

function decodeInput(args) {
  const modes = ['text', 'hex', 'base64'].filter((k) => args?.[k] !== undefined);
  if (modes.length !== 1) throw new Error('exactly one of text/hex/base64 is required');
  const mode = modes[0];
  const value = args[mode];
  if (typeof value !== 'string') throw new Error(`${mode} must be a string`);
  const buf = mode === 'text' ? Buffer.from(value, 'utf8') : Buffer.from(value, mode);
  if (mode === 'hex' && !/^(?:[0-9a-fA-F]{2})+$/.test(value)) throw new Error('invalid hex input');
  if (mode === 'base64' && (!/^[A-Za-z0-9+/]+={0,2}$/.test(value) || value.length % 4 !== 0)) {
    throw new Error('invalid base64 input');
  }
  if (buf.length > MAX_BYTES) throw new Error('input too large');
  return buf;
}

function sha256(args) {
  const buf = decodeInput(args);
  const digest = createHash('sha256').update(buf).digest();
  return { hex: digest.toString('hex'), base64: digest.toString('base64'), bytes: buf.length };
}

function hmac(args) {
  if (typeof args?.key !== 'string' || args.key.length === 0) throw new Error('key is required');
  if (Buffer.byteLength(args.key, 'utf8') > MAX_BYTES) throw new Error('key too large');
  const alg = args.alg ?? 'sha256';
  if (!ALGS[alg]) throw new Error('unsupported alg');
  const buf = decodeInput(args);
  const digest = createHmac(ALGS[alg], Buffer.from(args.key, 'utf8')).update(buf).digest();
  return { alg, hex: digest.toString('hex'), base64: digest.toString('base64'), bytes: buf.length };
}

function randomBytes(args) {
  const n = args?.bytes ?? 32;
  if (!Number.isInteger(n) || n < 1 || n > 1024) throw new Error('bytes must be an integer in 1..1024');
  const buf = cryptoRandomBytes(n);
  return { hex: buf.toString('hex'), base64: buf.toString('base64'), bytes: buf.length };
}

const ENCODINGS = { utf8: 'utf8', hex: 'hex', base64: 'base64', base64url: 'base64url' };
function encode(args) {
  const from = args?.from ?? 'utf8';
  const to = args?.to ?? 'hex';
  if (!ENCODINGS[from] || !ENCODINGS[to]) throw new Error('unsupported encoding');
  if (typeof args?.data !== 'string') throw new Error('data is required');
  let buf;
  if (from === 'utf8') buf = Buffer.from(args.data, 'utf8');
  else {
    buf = Buffer.from(args.data, from);
    if (buf.toString(from) !== args.data) throw new Error(`invalid ${from} input`);
  }
  if (buf.length > MAX_BYTES) throw new Error('input too large');
  return { data: buf.toString(ENCODINGS[to]), bytes: buf.length };
}

const HANDLERS = { sha256, hmac, randomBytes, encode };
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
        serverInfo: { name: 'crypto', version: '1.0.0' },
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
