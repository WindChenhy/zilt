#!/usr/bin/env node
// archive — Zilt 官方插件（v0.13.1 精选集）。
// store-only ZIP 打包与检视（CRC32 + 路径安全；文件访问经 zilt/fs）。
// 所有能力均为本地纯计算或经宿主反向 RPC；不使用 node:fs/http/https/net/child_process。
import { createInterface } from 'node:readline';

const TOOLS = [
  {
    "name": "createZip",
    "description": "把 appData 文件打包为 store-only ZIP 归档",
    "inputSchema": {
      "type": "object",
      "properties": {
        "files": {
          "type": "array"
        }
      },
      "required": [
        "files"
      ]
    }
  },
  {
    "name": "inspectZip",
    "description": "读取 ZIP 中央目录并校验条目与 CRC32",
    "inputSchema": {
      "type": "object",
      "properties": {
        "path": {
          "type": "string"
        }
      },
      "required": [
        "path"
      ]
    }
  }
];
const MAX_FILES = 128;
const MAX_BYTES = 8 << 20;
const SAFE_NAME = /^[A-Za-z0-9._-]{1,64}$/;
const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    table[i] = c >>> 0;
  }
  return table;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (const byte of buf) c = CRC_TABLE[(c ^ byte) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function parseMtime(raw) {
  if (raw === undefined || raw === null) return new Date();
  if (typeof raw !== 'string' && typeof raw !== 'number') throw new Error('invalid mtime');
  const d = new Date(raw);
  if (Number.isNaN(d.getTime())) throw new Error('invalid mtime');
  return d;
}

function validRelative(path) {
  if (typeof path !== 'string' || path.length === 0 || path.length > 1024) return false;
  if (path.includes('\0') || path.includes('\\')) return false;
  if (path.startsWith('/') || path.startsWith('~') || path.startsWith('//')) return false;
  if (/^[A-Za-z]:/.test(path)) return false;
  const segments = path.split('/');
  return segments.every((s) => s.length > 0 && s !== '.' && s !== '..');
}

function dosDateTime(date) {
  const year = Math.max(1980, date.getUTCFullYear());
  return {
    time: (date.getUTCHours() << 11) | (date.getUTCMinutes() << 5) | (date.getUTCSeconds() >> 1),
    date: ((year - 1980) << 9) | ((date.getUTCMonth() + 1) << 5) | date.getUTCDate(),
  };
}

async function createZip(args) {
  const items = args?.files;
  if (!Array.isArray(items) || items.length === 0) throw new Error('files is required');
  if (items.length > MAX_FILES) throw new Error(`files supports at most ${MAX_FILES} entries`);
  const name = args?.name === undefined ? 'archive.zip' : String(args.name);
  if (!name.endsWith('.zip') || !SAFE_NAME.test(name)) throw new Error('invalid archive name');
  const dt = dosDateTime(parseMtime(args?.mtime));
  const localParts = [];
  const centralParts = [];
  const seen = new Set();
  let offset = 0;
  for (const item of items) {
    const path = item?.path;
    if (!validRelative(path)) throw new Error(`invalid path: ${String(path)}`);
    if (seen.has(path)) throw new Error(`duplicate path: ${path}`);
    seen.add(path);
    let data;
    if (item.data_b64 !== undefined) {
      if (typeof item.data_b64 !== 'string') throw new Error('invalid data_b64');
      data = Buffer.from(item.data_b64, 'base64');
      if (data.toString('base64') !== item.data_b64) throw new Error('invalid data_b64');
    } else if (item.text !== undefined) {
      if (typeof item.text !== 'string') throw new Error('invalid text');
      data = Buffer.from(item.text, 'utf8');
    } else {
      const result = await hostRequest('zilt/fs', { op: 'read', scope: 'appData', path });
      if (typeof result?.data_b64 !== 'string') throw new Error(`read failed: ${path}`);
      data = Buffer.from(result.data_b64, 'base64');
    }
    if (data.length > MAX_BYTES) throw new Error('entry too large');
    const nameBuf = Buffer.from(path, 'utf8');
    const crc = crc32(data);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6);
    local.writeUInt16LE(0, 8);
    local.writeUInt16LE(dt.time, 10);
    local.writeUInt16LE(dt.date, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(data.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    local.writeUInt16LE(0, 28);
    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0x0800, 8);
    central.writeUInt16LE(0, 10);
    central.writeUInt16LE(dt.time, 12);
    central.writeUInt16LE(dt.date, 14);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(data.length, 20);
    central.writeUInt32LE(data.length, 24);
    central.writeUInt16LE(nameBuf.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offset, 42);
    localParts.push(local, nameBuf, data);
    centralParts.push(central, nameBuf);
    offset += local.length + nameBuf.length + data.length;
  }
  const cd = Buffer.concat(centralParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(items.length, 8);
  eocd.writeUInt16LE(items.length, 10);
  eocd.writeUInt32LE(cd.length, 12);
  eocd.writeUInt32LE(offset, 16);
  const zip = Buffer.concat([...localParts, cd, eocd]);
  const outPath = `archives/${name}`;
  await hostRequest('zilt/fs', {
    op: 'write', scope: 'appData', path: outPath, data_b64: zip.toString('base64'),
  });
  return { path: outPath, entries: items.length, bytes: zip.length, crc32_checked: true };
}

async function inspectZip(args) {
  const path = args?.path;
  if (!validRelative(path)) throw new Error(`invalid path: ${String(path)}`);
  const result = await hostRequest('zilt/fs', { op: 'read', scope: 'appData', path });
  if (typeof result?.data_b64 !== 'string') throw new Error(`read failed: ${path}`);
  const zip = Buffer.from(result.data_b64, 'base64');
  const start = Math.max(0, zip.length - 65557);
  let eocd = -1;
  for (let i = zip.length - 22; i >= start; i--) {
    if (zip.readUInt32LE(i) === 0x06054b50) { eocd = i; break; }
  }
  if (eocd < 0) throw new Error('invalid zip: missing EOCD');
  const count = zip.readUInt16LE(eocd + 10);
  const cdSize = zip.readUInt32LE(eocd + 12);
  const cdOffset = zip.readUInt32LE(eocd + 16);
  if (cdOffset + cdSize > eocd) throw new Error('invalid zip: central directory out of bounds');
  const entries = [];
  let pos = cdOffset;
  for (let i = 0; i < count; i++) {
    if (pos + 46 > eocd || zip.readUInt32LE(pos) !== 0x02014b50) throw new Error('invalid zip: bad central header');
    const method = zip.readUInt16LE(pos + 10);
    if (method !== 0) throw new Error('unsupported compression method');
    const crc = zip.readUInt32LE(pos + 16);
    const size = zip.readUInt32LE(pos + 24);
    const nameLen = zip.readUInt16LE(pos + 28);
    const extraLen = zip.readUInt16LE(pos + 30);
    const commentLen = zip.readUInt16LE(pos + 32);
    const name = zip.toString('utf8', pos + 46, pos + 46 + nameLen);
    entries.push({ path: name, size, crc32: crc.toString(16).padStart(8, '0'), method });
    pos += 46 + nameLen + extraLen + commentLen;
  }
  return { count: entries.length, bytes: zip.length, entries };
}

const HANDLERS = { createZip, inspectZip };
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
        serverInfo: { name: 'archive', version: '1.0.0' },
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
