#!/usr/bin/env node
// v0.13.1：官方插件统一权限清单 / README / 确定性索引生成器。
// 用法：node scripts/gen-official-index.mjs [--check]
//   - 默认：生成 plugins/official/INDEX.json、plugins/official/README.md 与各插件 README.md；
//   - --check：只校验磁盘内容与生成结果逐字节一致（CI 门禁，不写盘）。
import { readdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const official = join(root, 'plugins', 'official');
const checkOnly = process.argv.includes('--check');

const CATEGORY = {
  archive: '文件与归档', backup: '文件与归档', upload: '文件与归档',
  markdown: '文本与数据', diff: '文本与数据', crypto: '文本与数据', cron: '文本与数据',
  github: '外部服务', llm: '外部服务', rss: '外部服务',
};
const CMD_DESC = {
  renderMarkdown: '把 Markdown 渲染为安全 HTML 并提取标题与链接',
  stripMarkdown: '剥离 Markdown 标记返回纯文本',
  lintMarkdown: '检查尾随空格、空标题、不安全链接与未闭合代码块',
  sha256: '计算 SHA-256 摘要（text/hex/base64 三选一）',
  hmac: '计算 HMAC-SHA-256 / HMAC-SHA-512',
  randomBytes: '生成安全随机字节',
  encode: '在 utf8 / hex / base64 / base64url 间转换',
  createZip: '把 appData 文件打包为 store-only ZIP 归档',
  inspectZip: '读取 ZIP 中央目录并校验条目与 CRC32',
  parseExpression: '解析 5 字段 cron 表达式',
  nextRuns: '计算接下来的 N 次触发时间（UTC ISO）',
  diffLines: '生成统一 diff 文本与变更统计',
  diffJson: '递归比较两个 JSON 值',
  planUpload: '计算分块偏移计划（纯本地，不读写文件/网络）',
  uploadFile: '按分块上传 appData 文件到 HTTPS 地址',
  status: '返回插件能力与限制',
  createBackup: '把 appData 下的多个文件打包为 JSON 归档',
  listBackups: '列出 appData/backups 下的归档',
  searchRepositories: '搜索 GitHub 仓库',
  getRepository: '获取仓库详情',
  listIssues: '列出 issue',
  chat: '调用 OpenAI 兼容 Chat Completions',
  fetchFeed: '拉取并解析 RSS 2.0 / Atom 订阅',
};

function collect() {
  const dirs = readdirSync(official, { withFileTypes: true })
    .filter((d) => d.isDirectory() && !d.name.startsWith('.'))
    .map((d) => d.name)
    .sort();
  const entries = [];
  for (const dir of dirs) {
    const manifestPath = join(official, dir, 'zilt-plugin.json');
    if (!existsSync(manifestPath)) continue;
    const m = JSON.parse(readFileSync(manifestPath, 'utf8'));
    const required = [
      join(official, dir, 'zilt-plugin.test.json'),
      join(official, dir, 'bin', `${dir}.mjs`),
    ];
    for (const file of required) {
      if (!existsSync(file)) throw new Error(`官方插件 ${dir} 缺少必需文件: ${file}`);
    }
    if (m.name !== dir) throw new Error(`官方插件目录名与 manifest.name 不一致: ${dir} != ${m.name}`);
    const commands = (m.provides?.commands || []).map((c) => typeof c === 'string' ? c : c.name);
    const fs = m.permissions?.fs || [];
    const http = m.permissions?.http || [];
    entries.push({
      name: m.name,
      version: m.version,
      description: m.description || '',
      category: CATEGORY[m.name] || '工具',
      commands,
      permissions: { fs, http },
    });
  }
  return entries;
}

function renderIndex(entries) {
  return JSON.stringify({
    schema: 1,
    generated_by: 'scripts/gen-official-index.mjs',
    count: entries.length,
    plugins: entries,
  }, null, 2) + '\n';
}

function renderCatalog(entries) {
  const lines = [
    '# Zilt 官方插件精选集',
    '',
    '> 由 `node scripts/gen-official-index.mjs` 生成；`--check` 做确定性校验，请勿手改。',
    '> 全部插件遵守最小权限、宿主反向代理（`zilt/fs` / `zilt/http` / `zilt/settings`）与源码守卫',
    '> （不得直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`）。',
    '',
    `共 ${entries.length} 个官方插件，索引见 [INDEX.json](INDEX.json)。`,
    '',
    '| 插件 | 分类 | 版本 | 命令 | fs 权限 | http 权限 |',
    '|---|---|---|---|---|---|',
  ];
  for (const e of entries) {
    lines.push(`| \`${e.name}\` | ${e.category} | ${e.version} | ${e.commands.join(', ') || '-'} | ` +
      `${e.permissions.fs.join(', ') || '-'} | ${e.permissions.http.join(', ') || '-'} |`);
  }
  lines.push('', '## 验证', '',
    '- `node scripts/gen-official-index.mjs --check`：索引与 README 确定性校验',
    '- `node scripts/test-official-plugins.mjs`：mock-host 端到端与源码守卫',
    '- `zig build check-plugin-api`：`docs/PLUGIN_API.md` 官方插件索引与 manifest 同步',
    '');
  return lines.join('\n');
}

function renderPluginReadme(e) {
  const lines = [
    `# ${e.name}（Zilt 官方插件）`,
    '',
    `> 由 \`node scripts/gen-official-index.mjs\` 生成；分类：${e.category}；版本：${e.version}。`,
    '',
    e.description,
    '',
    '## 权限清单（最小权限）',
    '',
    `- \`permissions.fs\`：${e.permissions.fs.length ? e.permissions.fs.map((s) => `\`${s}\``).join(', ') : '无'}`,
    `- \`permissions.http\`：${e.permissions.http.length ? e.permissions.http.map((s) => `\`${s}\``).join(', ') : '无'}`,
    '- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。',
    '',
    '## 命令',
    '',
  ];
  for (const c of e.commands) {
    lines.push(`- \`${c}\`：${CMD_DESC[c] || c}`);
  }
  lines.push('', '## 测试', '',
    '- `zilt plugin check plugins/official/' + e.name + '`：manifest v2 与入口校验',
    '- `zilt plugin test plugins/official/' + e.name + '`：读取 `zilt-plugin.test.json` 负向 / 契约用例',
    '- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫',
    '');
  return lines.join('\n');
}

const entries = collect();
const outputs = [
  [join(official, 'INDEX.json'), renderIndex(entries)],
  [join(official, 'README.md'), renderCatalog(entries)],
  ...entries.map((e) => [join(official, e.name, 'README.md'), renderPluginReadme(e)]),
];

const lf = (s) => s.replace(/\r\n/g, '\n');
let drift = 0;
for (const [path, text] of outputs) {
  const current = existsSync(path) ? readFileSync(path, 'utf8') : null;
  if (current !== null && lf(current) === lf(text)) continue;
  if (checkOnly) {
    console.error(`[drift] ${path}`);
    drift += 1;
  } else {
    writeFileSync(path, text, 'utf8');
    console.log(`[write] ${path}`);
  }
}
if (checkOnly) {
  if (drift > 0) {
    console.error(`official index: ${drift} file(s) drifted; run node scripts/gen-official-index.mjs`);
    process.exit(1);
  }
  console.log(`official index: deterministic OK (${entries.length} plugins)`);
  process.exit(0);
}
console.log(`official index: generated ${entries.length} plugins`);
