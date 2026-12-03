#!/usr/bin/env node
// llm — Zilt 官方参考插件（OpenAI 兼容 Chat Completions）。
// 网络仅经反向 zilt/http；API key 只从 ZILT_LLM_API_KEY 读取，绝不写入设置/日志/结果。
import { createInterface } from 'node:readline';

const DEFAULT_MODEL = 'gpt-4o-mini';
const DEFAULT_BASE = 'https://api.openai.com/v1';
const ROLES = new Set(['system', 'user', 'assistant']);

const TOOLS = [
  {
    name: 'chat',
    description: '调用 OpenAI 兼容 /chat/completions',
    inputSchema: {
      type: 'object',
      properties: {
        messages: {
          type: 'array',
          items: {
            type: 'object',
            properties: {
              role: { type: 'string', enum: ['system', 'user', 'assistant'] },
              content: { type: 'string' },
            },
            required: ['role', 'content'],
          },
        },
        model: { type: 'string' },
        temperature: { type: 'number' },
        maxTokens: { type: 'integer' },
      },
      required: ['messages'],
    },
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

function normalizeMessages(value) {
  if (!Array.isArray(value) || value.length === 0) throw new Error('messages is required');
  return value.map((item, index) => {
    if (!item || typeof item !== 'object') throw new Error(`messages[${index}] must be an object`);
    if (!ROLES.has(item.role)) throw new Error(`messages[${index}].role must be system|user|assistant`);
    if (typeof item.content !== 'string') throw new Error(`messages[${index}].content must be a string`);
    return { role: item.role, content: item.content };
  });
}

async function chat(args) {
  const messages = normalizeMessages(args.messages);
  const apiKey = process.env.ZILT_LLM_API_KEY;
  if (!apiKey) throw new Error('ZILT_LLM_API_KEY is required');
  const model = typeof args.model === 'string' && args.model.length > 0
    ? args.model
    : (process.env.ZILT_LLM_MODEL || DEFAULT_MODEL);
  const base = (process.env.ZILT_LLM_BASE_URL || DEFAULT_BASE).replace(/\/+$/, '');

  const body = { model, messages };
  if (typeof args.temperature === 'number' && Number.isFinite(args.temperature)) {
    body.temperature = args.temperature;
  }
  if (Number.isInteger(args.maxTokens) && args.maxTokens > 0) {
    body.max_tokens = args.maxTokens;
  }

  const response = await hostRequest('zilt/http', {
    method: 'POST',
    url: `${base}/chat/completions`,
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body_b64: Buffer.from(JSON.stringify(body), 'utf8').toString('base64'),
  });
  if (typeof response?.status !== 'number') throw new Error('host returned no status');
  const raw = Buffer.from(response.body_b64 || '', 'base64').toString('utf8');
  if (response.status < 200 || response.status >= 300) {
    throw new Error(`LLM HTTP ${response.status}`);
  }
  let parsed;
  try { parsed = raw ? JSON.parse(raw) : {}; } catch { throw new Error('invalid JSON from LLM endpoint'); }
  const choice = Array.isArray(parsed.choices) ? parsed.choices[0] : null;
  const text = choice?.message?.content;
  if (typeof text !== 'string') throw new Error('LLM response missing choices[0].message.content');
  const out = { model: parsed.model || model, text };
  if (parsed.usage && typeof parsed.usage === 'object') out.usage = parsed.usage;
  return out;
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
        serverInfo: { name: 'llm', version: '1.0.0' },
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
    if (tool === 'chat') {
      reply(msg.id, textResult(JSON.stringify(await chat(args))));
      return;
    }
    replyError(msg.id, -32601, `unknown tool ${tool}`);
  } catch (err) {
    replyError(msg.id, -32603, String((err && err.message) || err));
  }
});
rl.on('close', () => process.exit(0));
