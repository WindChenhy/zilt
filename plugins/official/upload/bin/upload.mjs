#!/usr/bin/env node
// upload — Zilt 官方插件（v0.13.1 精选集）。
// 分块 HTTPS 上传编排（文件经 zilt/fs、网络经 zilt/http）。
// 所有能力均为本地纯计算或经宿主反向 RPC；不使用 node:fs/http/https/net/child_process。
import { createInterface } from 'node:readline';

const TOOLS = [
  {
    "name": "planUpload",
    "description": "计算分块偏移计划（纯本地，不读写文件/网络）",
    "inputSchema": {
      "type": "object",
      "properties": {
        "path": {
          "type": "string"
        }
      },
      "required": []
    }
  },
  {
    "name": "uploadFile",
    "description": "按分块上传 appData 文件到 HTTPS 地址",
    "inputSchema": {
      "type": "object",
      "properties": {
        "url": {
          "type": "string"
        },
        "path": {
          "type": "string"
        }
      },
      "required": []
    }
  },
  {
    "name": "status",
    "description": "返回插件能力与限制",
    "inputSchema": {
      "type": "object",
      "properties": {},
      "required": []
    }
  }
];
const MAX_FILE_BYTES = 64 << 20;
const MAX_CHUNK = 16 << 20;
const SAFE_NAME = /^[A-Za-z0-9._-]{1,64}$/;

function validRelative(path) {
  if (typeof path !== 'string' || path.length === 0 || path.length > 1024) return false;
  if (path.includes('\0') || path.includes('\\')) return false;
  if (path.startsWith('/') || path.startsWith('~') || path.startsWith('//')) return false;
  if (/^[A-Za-z]:/.test(path)) return false;
  return path.split('/').every((s) => s.length > 0 && s !== '.' && s !== '..');
}

function requireHttps(url) {
  if (typeof url !== 'string') throw new Error('url is required');
  let parsed;
  try { parsed = new URL(url); } catch { throw new Error('invalid url'); }
  if (parsed.protocol !== 'https:') throw new Error('https url is required');
  if (parsed.username || parsed.password) throw new Error('url credentials are not allowed');
  return parsed;
}

function chunkSizeOf(args) {
  const size = args?.chunkSize ?? 65536;
  if (!Number.isInteger(size) || size < 1 || size > MAX_CHUNK) throw new Error('chunkSize must be an integer in 1..16777216');
  return size;
}

function planUpload(args) {
  const path = args?.path;
  if (!validRelative(path)) throw new Error(`invalid path: ${String(path)}`);
  const chunkSize = chunkSizeOf(args);
  if (args?.url !== undefined) requireHttps(args.url);
  const totalBytes = args?.totalBytes ?? args?.size ?? 0;
  if (!Number.isInteger(totalBytes) || totalBytes < 0 || totalBytes > MAX_FILE_BYTES) {
    throw new Error('totalBytes out of range');
  }
  const chunks = totalBytes === 0 ? 0 : Math.ceil(totalBytes / chunkSize);
  const offsets = [];
  for (let i = 0; i < chunks; i++) offsets.push(i * chunkSize);
  return { path, chunkSize, totalBytes, chunks, offsets };
}

async function uploadFile(args) {
  const url = requireHttps(args?.url).toString();
  const plan = planUpload({ path: args?.path, chunkSize: args?.chunkSize, url });
  const result = await hostRequest('zilt/fs', { op: 'read', scope: 'appData', path: plan.path });
  if (typeof result?.data_b64 !== 'string') throw new Error(`read failed: ${plan.path}`);
  const buf = Buffer.from(result.data_b64, 'base64');
  if (buf.length > MAX_FILE_BYTES) throw new Error('file too large');
  const total = buf.length;
  const fileName = plan.path.split('/').pop();
  if (!SAFE_NAME.test(fileName)) throw new Error('invalid file name');
  const statuses = [];
  let offset = 0;
  while (offset < total) {
    const end = Math.min(offset + plan.chunkSize, total);
    const slice = buf.subarray(offset, end);
    const headers = {
      'Content-Type': 'application/octet-stream',
      'X-Zilt-Upload-Offset': String(offset),
      'X-Zilt-Upload-Total': String(total),
      'X-Zilt-Upload-Name': fileName,
    };
    const response = await hostRequest('zilt/http', {
      method: 'POST', url, headers, body_b64: slice.toString('base64'),
    });
    if (typeof response?.status !== 'number' || response.status < 200 || response.status >= 300) {
      throw new Error(`upload failed at offset ${offset}: HTTP ${response?.status ?? 'no status'}`);
    }
    statuses.push({ offset, bytes: slice.length, status: response.status });
    offset = end;
  }
  return { url, path: plan.path, chunkSize: plan.chunkSize, bytes: total, chunks: statuses.length, statuses };
}

function status() {
  return { version: 1, transport: 'zilt/http', capabilities: ['chunked-upload', 'https-only', 'appData-scope'], maxFileBytes: MAX_FILE_BYTES };
}

const HANDLERS = { planUpload, uploadFile, status };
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
        serverInfo: { name: 'upload', version: '1.0.0' },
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
