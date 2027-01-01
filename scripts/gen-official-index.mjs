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
  compress: '文件与归档', excel: '文件与归档', 'image-info': '文件与归档', notes: '文件与归档',
  markdown: '文本与数据', diff: '文本与数据', crypto: '文本与数据', cron: '文本与数据',
  'data-convert': '文本与数据', datetime: '文本与数据', dotenv: '文本与数据',
  'json-schema': '文本与数据', mime: '文本与数据', 'path-tools': '文本与数据',
  semver: '文本与数据', template: '文本与数据', 'text-utils': '文本与数据',
  uuid: '文本与数据', validate: '文本与数据', calculator: '文本与数据', color: '文本与数据',
  github: '外部服务', llm: '外部服务', rss: '外部服务', s3: '外部服务', webhook: '外部服务',
  vault: '安全与凭据',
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
  create: '创建并解锁新保险库（默认拒绝覆盖）',
  open: '用口令打开并解锁已有保险库',
  set: '写入字符串键值并加密落盘',
  get: '读取键值（不存在返回 found:false）',
  delete: '删除指定键并加密落盘（幂等）',
  keys: '按字典序列出全部键名',
  lock: '锁定保险库并清零内存中的密钥与明文',
  generate: '生成 UUID（默认 v4，可选 v7；count 1..100）',
  normalize: '规范化路径（解析 ./.. 与重复分隔符）',
  split: '拆分路径为 dir/base/stem/ext',
  sanitizeFilename: '清洗跨平台安全文件名',
  isSafeRelative: '检查路径是否为无逃逸相对路径',
  format: '转换为指定表示形式',
  contrast: '计算两色 WCAG 对比度与 AA/AAA 通过性',
  email: '校验邮箱地址格式',
  url: '解析并校验 URL（scheme/host/port）',
  ipv4: '校验 IPv4 地址',
  hostname: '校验 DNS 主机名',
  luhn: '校验银行卡号 Luhn 校验和',
  json: '校验 JSON 文本格式',
  detect: '按魔数/扩展名识别 MIME 类型',
  parseContentType: '解析 Content-Type 头（type/subtype 与参数）',
  stats: '统计字节数/字符数/单词数/行数',
  case: '转换大小写/命名风格',
  slugify: '生成 URL 友好 slug',
  truncate: '按 Unicode 码点安全截断并追加后缀',
  serialize: '序列化为确定性文本',
  compare: '比较两个版本号（-1/0/1）',
  satisfies: '判断版本是否满足范围（^ ~ >= < || 连字符）',
  bump: '升级 major/minor/patch',
  eval: '求值算术表达式（支持括号、^、% 与常用函数）',
  jsonToCsv: '把 JSON 对象数组转换为 CSV/TSV',
  csvToJson: '把 CSV/TSV 转换为 JSON 对象数组',
  gzip: 'gzip 压缩文本或 base64 字节（≤4 MiB）',
  gunzip: '解压 base64 gzip 字节（输出 ≤8 MiB）',
  gzipFile: '经 zilt/fs 压缩 appData 文件（默认写入 <path>.gz）',
  gunzipFile: '经 zilt/fs 解压 appData 文件（默认去掉 .gz 或写 .out）',
  render: '渲染占位符模板',
  placeholders: '列出模板中的全部占位符路径（排序去重）',
  add: '对时间添加秒/分/时/天',
  diff: '计算两个时间之差',
  probe: '探测图片尺寸与格式',
  write: '写入 appData 笔记文件',
  read: '读取指定笔记',
  list: '列出全部笔记（按名排序）',
  search: '按行大小写不敏感搜索笔记内容',
  postJson: '向 HTTPS URL POST JSON 载荷（经 zilt/http）',
  signRequest: '计算 AWS Signature V4（纯计算，不发起网络请求）',
  listObjects: '经 zilt/http 调用 S3 ListObjectsV2',
  putObject: '经 zilt/http 上传 S3 对象（SigV4 签名）',
  getObject: '经 zilt/http 下载 S3 对象（返回 base64）',
  writeXlsx: '把二维数组写为最小 XLSX（base64 返回）',
  writeXlsxFile: '经 zilt/fs 把 XLSX 写入 appData 文件',
  readXlsx: '读取 base64 XLSX 的首个工作表',
  readXlsxFile: '经 zilt/fs 读取 appData XLSX 文件',
};

const PLUGIN_CMD_DESC = {
  vault: { status: '查询锁定状态、当前路径与键数（不含值）' },
  uuid: { validate: '校验并规范化 UUID（返回版本与变体）' },
  color: { parse: '解析 CSS 颜色为 RGBA 与 hex' },
  dotenv: { parse: '解析 .env 文本为键值列表' },
  semver: { parse: '解析 SemVer 2.0 版本号' },
  'json-schema': { validate: '按 JSON Schema 常用子集校验 JSON 值' },
  datetime: {
    parse: '解析 RFC3339 / 日期 / Unix 时间戳为 UTC 字段',
    format: '把 Unix 时间戳格式化为 iso/date/time',
  },
  compress: { status: '返回插件能力与大小上限' },
  'image-info': { status: '返回支持的格式与大小上限' },
  notes: { status: '返回笔记目录与大小上限' },
  webhook: { status: '返回传输方式、能力与载荷上限' },
  s3: { status: '返回 S3 插件能力与签名算法' },
  excel: { status: '返回格式与行列/大小上限' },
};

const SUPPORT_PLATFORMS = ['windows', 'macos', 'linux', 'ios', 'android'];
const SUPPORT_LABEL = { windows: 'Windows', macos: 'macOS', linux: 'Linux', ios: 'iOS', android: 'Android' };

// 与 src/zilt/plugin_manifest.zig 的 platformSupport / 命令级 platforms 校验及默认推导保持一致。
function resolvePlatformSupport(m, dir) {
  const oop = m.platforms || [];
  const explicit = m.platformSupport;
  const hasExplicit = explicit !== undefined && explicit !== null;
  if (hasExplicit && (typeof explicit !== 'object' || Array.isArray(explicit))) {
    throw new Error(`官方插件 ${dir} platformSupport 必须是对象`);
  }
  const levels = {};
  if (hasExplicit) {
    for (const [key, val] of Object.entries(explicit)) {
      if (!SUPPORT_PLATFORMS.includes(key)) throw new Error(`官方插件 ${dir} platformSupport 未知平台: ${key}`);
      if (!val || typeof val !== 'object' || Array.isArray(val)) throw new Error(`官方插件 ${dir} platformSupport.${key} 必须是对象`);
      for (const k of Object.keys(val)) {
        if (k !== 'level' && k !== 'notes') throw new Error(`官方插件 ${dir} platformSupport.${key} 未知字段: ${k}`);
      }
      if (val.level !== 'full' && val.level !== 'partial' && val.level !== 'none') {
        throw new Error(`官方插件 ${dir} platformSupport.${key}.level 非法: ${val.level}`);
      }
      if (val.notes !== undefined) {
        if (typeof val.notes !== 'string' || val.notes.length > 240) {
          throw new Error(`官方插件 ${dir} platformSupport.${key}.notes 非法或超过 240 字节`);
        }
      }
      if (val.level === 'partial' && (!val.notes || !val.notes.trim())) {
        throw new Error(`官方插件 ${dir} platformSupport.${key} 为 partial 时必须提供非空 notes`);
      }
      if (val.level === 'none' && oop.includes(key)) {
        throw new Error(`官方插件 ${dir} platformSupport.${key} 不能标 none（已声明进程外入口）`);
      }
      levels[key] = { level: val.level, notes: val.notes && val.notes.length ? val.notes : null };
    }
  }
  const resolved = {};
  for (const p of SUPPORT_PLATFORMS) {
    const item = levels[p] || { level: oop.includes(p) ? 'full' : 'none', notes: null };
    resolved[p] = item.notes ? { level: item.level, notes: item.notes } : { level: item.level };
  }
  // 命令级 platforms 一致性校验
  for (const c of m.provides?.commands || []) {
    if (typeof c === 'object' && c !== null && c.platforms !== undefined) {
      const ps = c.platforms;
      if (!Array.isArray(ps) || ps.length === 0) throw new Error(`官方插件 ${dir} 命令 ${c.name} platforms 必须为非空数组`);
      for (const p of ps) {
        if (!SUPPORT_PLATFORMS.includes(p)) throw new Error(`官方插件 ${dir} 命令 ${c.name} platforms 非法平台: ${p}`);
        if (resolved[p].level === 'none') throw new Error(`官方插件 ${dir} 命令 ${c.name} 支持了顶层 none 平台: ${p}`);
      }
      if (new Set(ps).size !== ps.length) throw new Error(`官方插件 ${dir} 命令 ${c.name} platforms 重复平台`);
    }
  }
  return resolved;
}

const cleanCell = (s) => String(s).replace(/\|/g, '/').replace(/[\r\n]+/g, ' ');
const SUPPORT_CELL = { full: '✅', partial: '⚠️', none: '—' };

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
    const required = [join(official, dir, 'zilt-plugin.test.json')];
    for (const file of required) {
      if (!existsSync(file)) throw new Error(`官方插件 ${dir} 缺少必需文件: ${file}`);
    }
    if (m.name !== dir) throw new Error(`官方插件目录名与 manifest.name 不一致: ${dir} != ${m.name}`);
    if (!Array.isArray(m.platforms) || m.platforms.length === 0 || !m.entry || typeof m.entry !== 'object') {
      throw new Error(`官方插件 ${dir} manifest 缺少 platforms 或 entry`);
    }
    for (const p of m.platforms) {
      const ep = m.entry[p];
      if (typeof ep !== 'string' || !ep || ep.startsWith('/') || ep.startsWith('\\') || ep.split(/[\\/]/).includes('..')) {
        throw new Error(`官方插件 ${dir} 平台 ${p} 的 entry 必须为相对路径`);
      }
    }
    const platformSupport = resolvePlatformSupport(m, dir);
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
      entry: m.entry,
      platformSupport,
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
    '> 全部插件遵守最小权限、宿主反向代理（`zilt/fs` / `zilt/http` / `zilt/settings`）与资源边界约束',
    '> （Node 入口不得直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`；原生入口仅经宿主代理访问受管文件）。',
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
  lines.push('', '> 运行时前提：`.mjs` / `.js` 入口插件需要可用的 Node 运行时（宿主解析顺序：`ZILT_PLUGIN_NODE` → 宿主旁 `runtimes/node/node` → 系统 `PATH`）；原生二进制入口插件（`vault`、`s3`、`excel` 等 20 个纯 Zig 插件）经 `zig build` 生成到 `zig-out/plugins/official/<name>/bin/`，不依赖 Node。', '');
  lines.push('## 平台支持矩阵', '',
    '> ✅ 完整支持；⚠️ 部分支持（见说明）；— 不支持。由 manifest `platformSupport` 生成，详细说明见 [INDEX.json](INDEX.json)。', '',
    '| 插件 | Windows | macOS | Linux | iOS | Android | 说明 |',
    '|---|---|---|---|---|---|---|');
  for (const e of entries) {
    const ps = e.platformSupport;
    const notes = SUPPORT_PLATFORMS
      .filter((p) => ps[p].notes)
      .map((p) => `${SUPPORT_LABEL[p]}: ${cleanCell(ps[p].notes)}`);
    lines.push(`| \`${e.name}\` | ${SUPPORT_CELL[ps.windows.level]} | ${SUPPORT_CELL[ps.macos.level]} | ` +
      `${SUPPORT_CELL[ps.linux.level]} | ${SUPPORT_CELL[ps.ios.level]} | ${SUPPORT_CELL[ps.android.level]} | ${notes.join('；') || '-'} |`);
  }
  lines.push('', '## 验证', '',
    '- `node scripts/gen-official-index.mjs --check`：索引与 README 确定性校验',
    '- `node scripts/test-official-plugins.mjs`：mock-host 端到端与源码守卫',
    '- `node scripts/test-plugin-routing.mjs`：前端 `invoke` 跨端原生回退路由行为测试',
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
    '## 平台支持', '',
    '| 平台 | 支持等级 | 说明 |',
    '|---|---|---|',
  ];
  for (const p of SUPPORT_PLATFORMS) {
    const item = e.platformSupport[p];
    lines.push(`| ${SUPPORT_LABEL[p]} | \`${item.level}\` | ${item.notes ? cleanCell(item.notes) : '-'} |`);
  }
  const winEntry = e.entry?.windows || '';
  const isNodeEntry = winEntry.endsWith('.mjs') || winEntry.endsWith('.js');
  lines.push('', '## 权限清单（最小权限）', '',
    `- \`permissions.fs\`：${e.permissions.fs.length ? e.permissions.fs.map((s) => `\`${s}\``).join(', ') : '无'}`,
    `- \`permissions.http\`：${e.permissions.http.length ? e.permissions.http.map((s) => `\`${s}\``).join(', ') : '无'}`,
    isNodeEntry
      ? '- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。'
      : '- 文件访问经宿主反向 RPC（`zilt/fs`）执行；纯 Zig 原生二进制入口，不依赖 Node.js。',
    '',
    '## 命令',
    '',
  );
  for (const c of e.commands) {
    lines.push(`- \`${c}\`：${PLUGIN_CMD_DESC[e.name]?.[c] || CMD_DESC[c] || c}`);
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
