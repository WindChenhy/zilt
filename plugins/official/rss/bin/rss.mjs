#!/usr/bin/env node
// rss — Zilt 官方参考插件（RSS 2.0 / Atom 拉取）。
// 网络仅经反向 zilt/http；解析器零依赖，不使用 DOM/第三方库。
import { createInterface } from 'node:readline';

const TOOLS = [
  {
    name: 'fetchFeed',
    description: '拉取并解析 RSS 2.0 / Atom feed',
    inputSchema: {
      type: 'object',
      properties: { url: { type: 'string' }, maxItems: { type: 'integer' } },
      required: ['url'],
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

function decodeEntities(text) {
  return text.replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);/g, (match, entity) => {
    if (entity === 'amp') return '&';
    if (entity === 'lt') return '<';
    if (entity === 'gt') return '>';
    if (entity === 'quot') return '"';
    if (entity === 'apos') return "'";
    if (entity.startsWith('#x')) {
      const code = Number.parseInt(entity.slice(2), 16);
      return Number.isFinite(code) ? String.fromCodePoint(code) : match;
    }
    if (entity.startsWith('#')) {
      const code = Number.parseInt(entity.slice(1), 10);
      return Number.isFinite(code) ? String.fromCodePoint(code) : match;
    }
    return match;
  });
}

/** CDATA 优先，否则去标签 + 解实体 + 压缩空白。 */
function cleanText(raw) {
  if (typeof raw !== 'string') return '';
  const cdata = raw.match(/<!\[CDATA\[([\s\S]*?)\]\]>/);
  const inner = cdata ? cdata[1] : raw;
  const stripped = inner.replace(/<[^>]*>/g, ' ');
  return decodeEntities(stripped).replace(/\s+/g, ' ').trim();
}

function tagText(block, name) {
  const re = new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)<\\/${name}>`, 'i');
  const match = block.match(re);
  return match ? cleanText(match[1]) : '';
}

function linkOf(block) {
  const attr = block.match(/<link\b[^>]*\bhref="([^"]+)"/i);
  if (attr) return decodeEntities(attr[1]);
  return tagText(block, 'link');
}

function collect(block, name) {
  const re = new RegExp(`<${name}\\b[\\s\\S]*?<\\/${name}>`, 'gi');
  return block.match(re) || [];
}

function parseFeed(xml, maxItems) {
  const isAtom = /<feed\b/i.test(xml) && !/<rss\b/i.test(xml);
  if (isAtom) {
    const feed = (xml.match(/<feed\b[\s\S]*<\/feed>/i) || [xml])[0];
    const items = collect(feed, 'entry').slice(0, maxItems).map((entry) => ({
      title: tagText(entry, 'title'),
      link: linkOf(entry),
      description: cleanText(tagText(entry, 'summary') || tagText(entry, 'content')),
      publishedAt: tagText(entry, 'published') || tagText(entry, 'updated') || undefined,
    }));
    return { title: tagText(feed, 'title'), description: tagText(feed, 'subtitle'), items };
  }
  const channelMatch = xml.match(/<channel\b[\s\S]*<\/channel>/i);
  const channel = channelMatch ? channelMatch[0] : xml;
  const items = collect(channel, 'item').slice(0, maxItems).map((item) => ({
    title: tagText(item, 'title'),
    link: linkOf(item),
    description: cleanText(tagText(item, 'description')),
    publishedAt: tagText(item, 'pubDate') || undefined,
  }));
  return { title: tagText(channel, 'title'), description: tagText(channel, 'description'), items };
}

async function fetchFeed(args) {
  if (typeof args?.url !== 'string' || !/^https:\/\//i.test(args.url)) {
    throw new Error('url must be an https:// URL');
  }
  const requested = Number.isInteger(args.maxItems) ? args.maxItems : 20;
  const maxItems = Math.max(1, Math.min(requested, 50));
  const response = await hostRequest('zilt/http', {
    method: 'GET',
    url: args.url,
    headers: { Accept: 'application/rss+xml, application/atom+xml, application/xml, text/xml' },
  });
  if (typeof response?.status !== 'number') throw new Error('host returned no status');
  if (response.status < 200 || response.status >= 300) throw new Error(`feed HTTP ${response.status}`);
  const buffer = Buffer.from(response.body_b64 || '', 'base64');
  const limit = Number.isInteger(response.len) ? Math.min(response.len, buffer.length) : buffer.length;
  return parseFeed(buffer.toString('utf8', 0, limit), maxItems);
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
        serverInfo: { name: 'rss', version: '1.0.0' },
      });
      return;
    }
    if (msg.method === 'tools/list') {
      reply(msg.id, { tools: TOOLS });
      return;
    }
    if (msg.method !== 'tools/call') return;
    const tool = msg.params?.name;
    if (tool === 'fetchFeed') {
      reply(msg.id, textResult(JSON.stringify(await fetchFeed(msg.params?.arguments ?? {}))));
      return;
    }
    replyError(msg.id, -32601, `unknown tool ${tool}`);
  } catch (err) {
    replyError(msg.id, -32603, String((err && err.message) || err));
  }
});
rl.on('close', () => process.exit(0));
