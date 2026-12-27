#!/usr/bin/env node
// markdown — Zilt 官方插件（v0.13.1 精选集）。
// Markdown 渲染 / 去标记 / 静态检查（本地纯计算，HTML 转义 + 安全链接白名单）。
// 所有能力均为本地纯计算或经宿主反向 RPC；不使用 node:fs/http/https/net/child_process。
import { createInterface } from 'node:readline';

const TOOLS = [
  {
    "name": "renderMarkdown",
    "description": "把 Markdown 渲染为安全 HTML 并提取标题与链接",
    "inputSchema": {
      "type": "object",
      "properties": {
        "text": {
          "type": "string"
        },
        "maxLength": {
          "type": "integer"
        }
      },
      "required": [
        "text"
      ]
    }
  },
  {
    "name": "stripMarkdown",
    "description": "剥离 Markdown 标记返回纯文本",
    "inputSchema": {
      "type": "object",
      "properties": {
        "text": {
          "type": "string"
        }
      },
      "required": [
        "text"
      ]
    }
  },
  {
    "name": "lintMarkdown",
    "description": "检查尾随空格、空标题、不安全链接与未闭合代码块",
    "inputSchema": {
      "type": "object",
      "properties": {
        "text": {
          "type": "string"
        }
      },
      "required": [
        "text"
      ]
    }
  }
];
const MAX_TEXT = 65536;
function safeUrl(url) {
  if (typeof url !== 'string' || url.length === 0) return false;
  if (url.startsWith('https://') || url.startsWith('http://') || url.startsWith('zilt://') || url.startsWith('#') || url.startsWith('/')) return true;
  const slash = url.indexOf('/');
  return slash > 0 && !url.includes(':') && !url.includes('..');
}

function requireText(args) {
  const text = args?.text;
  if (typeof text !== 'string') throw new Error('text is required');
  if (text.length > (args.maxLength ?? MAX_TEXT)) throw new Error('text too long');
  return text.replace(/\r\n?/g, '\n');
}

function esc(text) {
  return String(text)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

// 说明：本解析器的 strong/em 均以「首个闭合定界符」切分内容，
// strong 内容不含 `**`、em 内容不含 `*`，递归深度天然 ≤ 2，不存在深层递归栈溢出；
// 不再保留不可达的深度守卫（复审修正 AUD-R7-03）。
function inline(text, links) {
  let out = '';
  let i = 0;
  while (i < text.length) {
    const ch = text[i];
    const link = /^\[([^\]]+)\]\(((?:[^()\s]|\([^()]*\))+)\)/.exec(text.slice(i));
    if (link) {
      const label = link[1];
      const url = link[2];
      if (!safeUrl(url)) {
        out += esc(label);
        links.push({ label, url: null, blocked: true });
      } else {
        out += `<a href="${esc(url)}">${esc(label)}</a>`;
        links.push({ label, url, blocked: false });
      }
      i += link[0].length;
      continue;
    }
    if (text.startsWith('**', i)) {
      const end = text.indexOf('**', i + 2);
      if (end > i + 2) { out += `<strong>${inline(text.slice(i + 2, end), links)}</strong>`; i = end + 2; continue; }
    }
    if (ch === '*') {
      const end = text.indexOf('*', i + 1);
      if (end > i + 1) { out += `<em>${inline(text.slice(i + 1, end), links)}</em>`; i = end + 1; continue; }
    }
    if (ch === '`') {
      const end = text.indexOf('`', i + 1);
      if (end > i + 1) { out += `<code>${esc(text.slice(i + 1, end))}</code>`; i = end + 1; continue; }
    }
    out += esc(ch);
    i += 1;
  }
  return out;
}

function renderMarkdown(args) {
  const text = requireText(args);
  const lines = text.split('\n');
  const headings = [];
  const links = [];
  const html = [];
  let inFence = false;
  let listKind = null;
  let paragraph = [];
  const flushParagraph = () => {
    if (paragraph.length) {
      html.push(`<p>${inline(paragraph.join(' '), links)}</p>`);
      paragraph = [];
    }
  };
  const closeList = () => { if (listKind) { html.push(`</${listKind}>`); listKind = null; } };
  for (const line of lines) {
    if (line.startsWith('```')) {
      flushParagraph(); closeList();
      if (!inFence) { inFence = true; html.push('<pre><code>'); }
      else { inFence = false; html.push('</code></pre>'); }
      continue;
    }
    if (inFence) { html.push(esc(line)); continue; }
    const heading = /^(#{1,6})\s+(.+?)\s*#*$/.exec(line);
    if (heading) {
      flushParagraph(); closeList();
      const level = heading[1].length;
      const plain = heading[2].replace(/[*_`]/g, '');
      headings.push({ level, text: plain });
      html.push(`<h${level}>${inline(heading[2], links)}</h${level}>`);
      continue;
    }
    if (/^\s*([-*_])\s*\1\s*\1[\s-]*$/.test(line)) {
      flushParagraph(); closeList(); html.push('<hr>'); continue;
    }
    if (/^>\s?/.test(line)) {
      flushParagraph(); closeList(); html.push(`<blockquote>${inline(line.replace(/^>\s?/, ''), links)}</blockquote>`); continue;
    }
    const ul = /^\s*[-*+]\s+(.+)$/.exec(line);
    const ol = /^\s*\d+\.\s+(.+)$/.exec(line);
    if (ul || ol) {
      flushParagraph();
      const kind = ul ? 'ul' : 'ol';
      if (listKind !== kind) { closeList(); html.push(`<${kind}>`); listKind = kind; }
      html.push(`<li>${inline((ul || ol)[1], links)}</li>`);
      continue;
    }
    if (!line.trim()) { flushParagraph(); closeList(); continue; }
    paragraph.push(line.trim());
  }
  flushParagraph(); closeList();
  if (inFence) html.push('</code></pre>');
  return { html: html.join('\n'), headings, links };
}

function stripMarkdown(args) {
  const text = requireText(args);
  const plain = text
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
    .replace(/^#{1,6}\s+/gm, '')
    .replace(/^\s*>\s?/gm, '')
    .replace(/^\s*(?:[-*+]|\d+\.)\s+/gm, '')
    .replace(/(\*\*|__|\*|_|`)/g, '')
    .replace(/\r?\n/g, ' ');
  return { text: plain.replace(/[ \t]+/g, ' ').trim() };
}

function lintMarkdown(args) {
  const text = requireText(args);
  const issues = [];
  const lines = text.split('\n');
  let fence = false;
  lines.forEach((line, i) => {
    const lineNo = i + 1;
    if (line.startsWith('```')) { fence = !fence; return; }
    if (fence) return;
    if (/[ \t]+$/.test(line)) issues.push({ line: lineNo, code: 'trailing-space', message: 'trailing whitespace' });
    const heading = /^#{1,6}\s+(.+?)\s*$/.exec(line);
    if (heading && !heading[1].trim()) issues.push({ line: lineNo, code: 'empty-heading', message: 'heading has no text' });
    const l = /\[[^\]]+\]\(([^)\s]+)\)/g;
    let m;
    while ((m = l.exec(line)) !== null) {
      if (!safeUrl(m[1])) issues.push({ line: lineNo, code: 'unsafe-link', message: 'blocked URL scheme' });
    }
  });
  if (fence) issues.push({ line: lines.length, code: 'unclosed-fence', message: 'unclosed code fence' });
  return { ok: issues.length === 0, issues };
}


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
        serverInfo: { name: 'markdown', version: '1.0.0' },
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

const HANDLERS = { renderMarkdown, stripMarkdown, lintMarkdown };
