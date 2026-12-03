#!/usr/bin/env node
// backup — Zilt 官方参考插件（appData 文件 JSON 归档）。
// 所有文件访问经反向 zilt/fs；不使用 node:fs / child_process / shell。
import { createInterface } from 'node:readline';

const MAX_FILES = 128;
const SAFE_NAME = /^[A-Za-z0-9._-]{1,64}$/;

const TOOLS = [
  {
    name: 'createBackup',
    description: '把 appData 下的多个文件打包为 JSON 归档',
    inputSchema: {
      type: 'object',
      properties: {
        paths: { type: 'array', items: { type: 'string' } },
        name: { type: 'string' },
      },
      required: ['paths'],
    },
  },
  {
    name: 'listBackups',
    description: '列出 appData/backups 下的归档',
    inputSchema: { type: 'object' },
  },
];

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

function textResult(text) {
  return { content: [{ type: 'text', text }] };
}

function validRelative(path) {
  if (typeof path !== 'string' || path.length === 0 || path.length > 1024) return false;
  if (path.includes('\0') || path.includes('\\')) return false;
  if (path.startsWith('/') || path.startsWith('~')) return false;
  if (/^[A-Za-z]:/.test(path) || path.startsWith('//')) return false;
  const segments = path.split('/');
  for (const segment of segments) {
    if (segment.length === 0 || segment === '.' || segment === '..') return false;
  }
  return true;
}

function requirePaths(value) {
  if (!Array.isArray(value) || value.length === 0) throw new Error('paths is required');
  if (value.length > MAX_FILES) throw new Error(`paths supports at most ${MAX_FILES} files`);
  for (const path of value) {
    if (!validRelative(path)) throw new Error(`invalid path: ${String(path)}`);
  }
  return value;
}

function archiveName(args) {
  if (args?.name === undefined) {
    return `${new Date().toISOString().replace(/[:.]/g, '-')}.json`;
  }
  if (typeof args.name !== 'string') throw new Error('name must be a string');
  const name = args.name.endsWith('.json') ? args.name : `${args.name}.json`;
  if (!SAFE_NAME.test(name)) throw new Error('name may only contain letters, digits, dot, dash and underscore');
  return name;
}

async function readFile(path) {
  const result = await hostRequest('zilt/fs', { op: 'read', scope: 'appData', path });
  if (typeof result?.data_b64 !== 'string') throw new Error(`read failed: ${path}`);
  return result.data_b64;
}

async function createBackup(args) {
  const paths = requirePaths(args?.paths);
  const name = archiveName(args);
  const files = [];
  for (const path of paths) {
    files.push({ path, data_b64: await readFile(path) });
  }
  const archive = {
    version: 1,
    createdAt: new Date().toISOString(),
    files,
  };
  const text = JSON.stringify(archive);
  const archivePath = `backups/${name}`;
  await hostRequest('zilt/fs', {
    op: 'write',
    scope: 'appData',
    path: archivePath,
    data_b64: Buffer.from(text, 'utf8').toString('base64'),
  });
  return { path: archivePath, files: files.length, bytes: Buffer.byteLength(text, 'utf8') };
}

async function listBackups() {
  let result;
  try {
    result = await hostRequest('zilt/fs', { op: 'list', scope: 'appData', path: 'backups' });
  } catch (err) {
    const message = String((err && err.message) || err);
    if (message.includes('NotFound')) return { backups: [] };
    throw err;
  }
  const entries = Array.isArray(result?.entries) ? result.entries : [];
  return {
    backups: entries
      .filter((entry) => entry && entry.kind === 'file')
      .map((entry) => ({ path: `backups/${entry.name}`, bytes: entry.size ?? 0 })),
  };
}

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on('line', async (line) => {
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
  if (!msg.id) return;
  try {
    if (msg.method === 'initialize') {
      reply(msg.id, {
        protocolVersion: '2024-11-05',
        capabilities: { tools: {} },
        serverInfo: { name: 'backup', version: '1.0.0' },
      });
      return;
    }
    if (msg.method === 'tools/list') {
      reply(msg.id, { tools: TOOLS });
      return;
    }
    if (msg.method !== 'tools/call') return;
    const tool = msg.params?.name;
    const args = msg.params?.arguments ?? {};
    if (tool === 'createBackup') {
      reply(msg.id, textResult(JSON.stringify(await createBackup(args))));
      return;
    }
    if (tool === 'listBackups') {
      reply(msg.id, textResult(JSON.stringify(await listBackups())));
      return;
    }
    replyError(msg.id, -32601, `unknown tool ${tool}`);
  } catch (err) {
    replyError(msg.id, -32603, String((err && err.message) || err));
  }
});
rl.on('close', () => process.exit(0));
