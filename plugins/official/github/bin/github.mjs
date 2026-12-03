#!/usr/bin/env node
// github — Zilt 官方参考插件（GitHub REST）。所有网络访问经反向 zilt/http；
// 不直接使用 fetch / node:http(s) / node:fs / child_process。
import { createInterface } from 'node:readline';

const API = 'https://api.github.com';

const TOOLS = [
  {
    name: 'searchRepositories',
    description: '搜索 GitHub 仓库',
    inputSchema: {
      type: 'object',
      properties: { query: { type: 'string' }, perPage: { type: 'integer' } },
      required: ['query'],
    },
  },
  {
    name: 'getRepository',
    description: '读取仓库元数据',
    inputSchema: {
      type: 'object',
      properties: { owner: { type: 'string' }, repo: { type: 'string' } },
      required: ['owner', 'repo'],
    },
  },
  {
    name: 'listIssues',
    description: '列出仓库 issue',
    inputSchema: {
      type: 'object',
      properties: {
        owner: { type: 'string' },
        repo: { type: 'string' },
        state: { type: 'string', enum: ['open', 'closed', 'all'] },
      },
      required: ['owner', 'repo'],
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

async function httpJson(method, url, body) {
  const headers = {
    Accept: 'application/vnd.github+json',
    'User-Agent': 'zilt-plugin-github/1.0',
  };
  const token = process.env.GITHUB_TOKEN;
  if (token) headers.Authorization = `Bearer ${token}`;
  const params = { method, url, headers };
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
    params.body_b64 = Buffer.from(JSON.stringify(body), 'utf8').toString('base64');
  }
  const response = await hostRequest('zilt/http', params);
  if (typeof response?.status !== 'number') throw new Error('host returned no status');
  const raw = Buffer.from(response.body_b64 || '', 'base64').toString('utf8');
  if (response.status < 200 || response.status >= 300) {
    throw new Error(`GitHub HTTP ${response.status}`);
  }
  return raw ? JSON.parse(raw) : {};
}

function requireString(args, name) {
  const value = args?.[name];
  if (typeof value !== 'string' || value.length === 0) {
    throw new Error(`${name} is required`);
  }
  return value;
}

const seg = (value) => encodeURIComponent(value);

function repoView(r) {
  return {
    name: r?.name ?? null,
    fullName: r?.full_name ?? null,
    description: r?.description ?? null,
    url: r?.html_url ?? null,
    stars: r?.stargazers_count ?? 0,
    forks: r?.forks_count ?? 0,
    language: r?.language ?? null,
    openIssues: r?.open_issues_count ?? 0,
  };
}

function issueView(i) {
  return {
    number: i?.number ?? 0,
    title: i?.title ?? null,
    state: i?.state ?? null,
    url: i?.html_url ?? null,
    user: i?.user?.login ?? null,
    createdAt: i?.created_at ?? null,
    updatedAt: i?.updated_at ?? null,
    comments: i?.comments ?? 0,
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
        serverInfo: { name: 'github', version: '1.0.0' },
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
    if (tool === 'searchRepositories') {
      const query = requireString(args, 'query');
      const perPageRaw = Number.isInteger(args.perPage) ? args.perPage : 10;
      const perPage = Math.max(1, Math.min(perPageRaw, 50));
      const data = await httpJson('GET', `${API}/search/repositories?q=${seg(query)}&per_page=${perPage}`);
      reply(msg.id, textResult(JSON.stringify({
        totalCount: data?.total_count ?? 0,
        items: Array.isArray(data?.items) ? data.items.map(repoView) : [],
      })));
      return;
    }
    if (tool === 'getRepository') {
      const owner = requireString(args, 'owner');
      const repo = requireString(args, 'repo');
      reply(msg.id, textResult(JSON.stringify(repoView(await httpJson('GET', `${API}/repos/${seg(owner)}/${seg(repo)}`)))));
      return;
    }
    if (tool === 'listIssues') {
      const owner = requireString(args, 'owner');
      const repo = requireString(args, 'repo');
      const state = typeof args.state === 'string' ? args.state : 'open';
      if (!['open', 'closed', 'all'].includes(state)) throw new Error('state must be open|closed|all');
      const data = await httpJson('GET', `${API}/repos/${seg(owner)}/${seg(repo)}/issues?state=${seg(state)}`);
      reply(msg.id, textResult(JSON.stringify({
        items: Array.isArray(data) ? data.map(issueView) : [],
      })));
      return;
    }
    replyError(msg.id, -32601, `unknown tool ${tool}`);
  } catch (err) {
    replyError(msg.id, -32603, String((err && err.message) || err));
  }
});
rl.on('close', () => process.exit(0));
