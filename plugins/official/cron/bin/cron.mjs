#!/usr/bin/env node
// cron — Zilt 官方插件（v0.13.1 精选集）。
// 5 字段 cron 解析与下次运行时间计算（UTC、确定性）。
// 所有能力均为本地纯计算或经宿主反向 RPC；不使用 node:fs/http/https/net/child_process。
import { createInterface } from 'node:readline';

const TOOLS = [
  {
    "name": "parseExpression",
    "description": "解析 5 字段 cron 表达式",
    "inputSchema": {
      "type": "object",
      "properties": {
        "expression": {
          "type": "string"
        }
      },
      "required": [
        "expression"
      ]
    }
  },
  {
    "name": "nextRuns",
    "description": "计算接下来的 N 次触发时间（UTC ISO）",
    "inputSchema": {
      "type": "object",
      "properties": {
        "expression": {
          "type": "string"
        }
      },
      "required": []
    }
  }
];
const MONTHS = ['JAN','FEB','MAR','APR','MAY','JUN','JUL','AUG','SEP','OCT','NOV','DEC'];
const DAYS = ['SUN','MON','TUE','WED','THU','FRI','SAT'];
const LIMITS = [[0, 59], [0, 23], [1, 31], [1, 12], [0, 6]];
const NAMES = [null, null, null, MONTHS, DAYS];

function parseField(raw, min, max, names) {
  if (typeof raw !== 'string' || raw.length === 0) throw new Error('empty cron field');
  const values = new Set();
  for (const part of raw.split(',')) {
    if (!part) throw new Error('empty cron segment');
    const [rangePart, stepRaw] = part.split('/');
    let step = 1;
    if (stepRaw !== undefined) {
      if (!/^\d+$/.test(stepRaw)) throw new Error('invalid cron step');
      step = Number(stepRaw);
      if (step < 1 || step > max - min + 1) throw new Error('cron step out of range');
    }
    const resolve = (token) => {
      if (/^\d+$/.test(token)) return Number(token);
      if (names) {
        const idx = names.indexOf(token.toUpperCase());
        if (idx >= 0) return idx + (names === MONTHS ? 1 : 0);
      }
      throw new Error(`invalid cron value: ${token}`);
    };
    let start, end;
    if (rangePart === '*') { start = min; end = max; }
    else if (rangePart.includes('-')) {
      const bounds = rangePart.split('-');
      if (bounds.length !== 2 || bounds[0] === '' || bounds[1] === '') throw new Error('invalid cron range');
      start = resolve(bounds[0]); end = resolve(bounds[1]);
      if (start > end) throw new Error('cron range start greater than end');
    } else {
      start = resolve(rangePart);
      end = stepRaw !== undefined ? max : start;
    }
    if (start < min || end > max) throw new Error(`value out of range: ${min}..${max}`);
    for (let v = start; v <= end; v += step) values.add(v);
  }
  if (values.size === 0) throw new Error('cron field matched no values');
  return [...values].sort((a, b) => a - b);
}

function compile(expression) {
  if (typeof expression !== 'string') throw new Error('expression is required');
  const fields = expression.trim().split(/\s+/);
  if (fields.length !== 5) throw new Error('expected 5 cron fields');
  return fields.map((f, i) => parseField(f, LIMITS[i][0], LIMITS[i][1], NAMES[i]));
}

function parseExpression(args) {
  const fields = compile(args?.expression);
  const restricted = (arr, min, max) => !(arr.length === max - min + 1);
  return {
    expression: args.expression.trim(),
    fields: { minute: fields[0], hour: fields[1], dayOfMonth: fields[2], month: fields[3], dayOfWeek: fields[4] },
    domRestricted: restricted(fields[2], 1, 31),
    dowRestricted: restricted(fields[4], 0, 6),
    description: `minute=${fields[0].join(',')} hour=${fields[1].join(',')} dom=${fields[2].join(',')} month=${fields[3].join(',')} dow=${fields[4].join(',')}`,
  };
}

function nextRuns(args) {
  const expr = parseExpression(args);
  const count = args?.count ?? 3;
  if (!Number.isInteger(count) || count < 1 || count > 100) throw new Error('count must be an integer in 1..100');
  const from = args?.from === undefined ? new Date() : new Date(args.from);
  if (Number.isNaN(from.getTime())) throw new Error('invalid from timestamp');
  let t = Math.floor(from.getTime() / 60000) * 60000 + 60000;
  const stop = from.getTime() + 366 * 24 * 3600 * 1000;
  const runs = [];
  const { minute: mins, hour: hours, dayOfMonth: doms, month: months, dayOfWeek: dows } = expr.fields;
  const has = (arr, v) => arr.includes(v);
  while (runs.length < count && t <= stop) {
    const d = new Date(t);
    if (has(months, d.getUTCMonth() + 1) && has(hours, d.getUTCHours()) && has(mins, d.getUTCMinutes())) {
      const dom = d.getUTCDate();
      const dow = d.getUTCDay();
      const domOk = expr.domRestricted ? has(doms, dom) : true;
      const dowOk = expr.dowRestricted ? has(dows, dow) : true;
      const dayOk = expr.domRestricted && expr.dowRestricted ? (domOk || dowOk) : (domOk && dowOk);
      if (dayOk) runs.push(d.toISOString());
    }
    t += 60000;
  }
  if (runs.length < count) throw new Error('no matching run within 366 days');
  return { expression: expr.expression, count: runs.length, runs };
}

const HANDLERS = { parseExpression, nextRuns };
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
        serverInfo: { name: 'cron', version: '1.0.0' },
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
