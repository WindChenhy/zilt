#!/usr/bin/env node
// v0.6.5 模板一致性门禁——三处清单/约定漂移在 CI 上直接判红：
//   1. init.zig 的 templates_available（权威清单，12 套）== npm/create-zilt-app 的 TEMPLATES
//   2. 每个模板目录存在：基础模板有 project.zig.tmpl；TS 变体有 base 映射（tsVariantBase）
//   3. 模板文本里的 {{TOKEN}} 全部在已实现占位符集合内（{{TEMPLATE}} 类漂移永绝）
//      （未知 token 此前会原样留进产出项目——README.md.tmpl 的 {{TEMPLATE}} 实际缺陷）
//   4. create-zilt-app 版本随框架版本走（两处一起发版）
// 用法：node scripts/check-templates.mjs
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = resolve(dirname(fileURLToPath(import.meta.url)), '..');
let failures = 0;
const fail = (msg) => { console.error(`FAIL ${msg}`); failures += 1; };
const ok = (msg) => console.log(`ok   ${msg}`);

// ---- 1. 清单对齐 ----
const initSrc = readFileSync(join(repo, 'src/tools/init.zig'), 'utf-8');
const m1 = initSrc.match(/pub const templates_available = \[_\]\[\]const u8\{([^}]*)\}/);
if (!m1) fail('init.zig 里找不到 templates_available 清单');
const initTemplates = m1 ? m1[1].split(',').map((s) => s.trim().replace(/"/g, '')).filter(Boolean) : [];

const npmSrc = readFileSync(join(repo, 'npm/create-zilt-app/index.js'), 'utf-8');
const m2 = npmSrc.match(/const TEMPLATES = \[([^\]]*)\]/);
if (!m2) fail('npm/create-zilt-app/index.js 里找不到 TEMPLATES 清单');
const npmTemplates = m2 ? m2[1].split(',').map((s) => s.trim().replace(/['"]/g, '')).filter(Boolean) : [];

const onlyInInit = initTemplates.filter((t) => !npmTemplates.includes(t));
const onlyInNpm = npmTemplates.filter((t) => !initTemplates.includes(t));
if (onlyInInit.length || onlyInNpm.length) {
  fail(`模板清单漂移 — 仅 init.zig: [${onlyInInit}]，仅 create-zilt-app: [${onlyInNpm}]`);
} else {
  ok(`模板清单一致（${initTemplates.length} 套）`);
}

// ---- 2. TS 变体映射与模板目录 ----
// tsVariantBase 是函数 + 结构体数组：.{ .variant = "vue-ts", .base = "vue" }
const variantBases = {};
for (const mm of initSrc.matchAll(/\.variant\s*=\s*"([\w-]+)"\s*,\s*\.base\s*=\s*"([\w-]+)"/g)) {
  variantBases[mm[1]] = mm[2];
}
if (Object.keys(variantBases).length === 0) fail('init.zig 里找不到 tsVariantBase 变体映射');
for (const t of initTemplates) {
  const dir = join(repo, 'templates', t);
  if (!existsSync(dir)) { fail(`模板目录缺失: templates/${t}`); continue; }
  if (variantBases[t]) {
    if (!initTemplates.includes(variantBases[t])) {
      fail(`TS 变体 ${t} 的 base '${variantBases[t]}' 不在清单里`);
    } else {
      ok(`TS 变体 ${t} → base ${variantBases[t]}`);
    }
  } else {
    const hasProject = existsSync(join(dir, 'project.zig.tmpl'));
    const hasFrontend = existsSync(join(dir, 'frontend'));
    if (!hasProject || !hasFrontend) {
      fail(`基础模板 ${t} 缺 project.zig.tmpl / frontend/`);
    } else {
      ok(`基础模板 ${t} 完整`);
    }
  }
}
if (!existsSync(join(repo, 'templates/_common/build.zig.tmpl'))) {
  fail('templates/_common/build.zig.tmpl 缺失（共享壳）');
} else {
  ok('共享壳 _common 存在');
}

// ---- 3. 占位符全实现 ----
const KNOWN = new Set(['APP_NAME', 'APP_ID', 'VERSION', 'ZON_NAME', 'FINGERPRINT', 'TEMPLATE']);
const TEXT_EXT = new Set(['.tmpl', '.html', '.htm', '.js', '.json', '.css', '.md', '.txt', '.xml', '.yml', '.yaml', '.zig']);
function walk(dir, cb) {
  for (const e of readdirSync(dir)) {
    const p = join(dir, e);
    const st = statSync(p);
    if (st.isDirectory()) walk(p, cb);
    else cb(p);
  }
}
let tokenFiles = 0;
walk(join(repo, 'templates'), (p) => {
  const ext = p.slice(p.lastIndexOf('.'));
  if (!TEXT_EXT.has(ext)) return;
  const text = readFileSync(p, 'utf-8');
  const tokens = [...text.matchAll(/\{\{([A-Z_]+)\}\}/g)].map((m) => m[1]);
  if (tokens.length === 0) return;
  tokenFiles += 1;
  for (const tk of tokens) {
    if (!KNOWN.has(tk)) fail(`未实现的占位符 {{${tk}}} 在 ${p.slice(repo.length + 1)}（会原样留进产出项目）`);
  }
});
ok(`占位符扫描完成（${tokenFiles} 个含 token 的文本文件，已知集: ${[...KNOWN].join('/')}）`);

// ---- 4. 版本随框架 ----
const projSrc = readFileSync(join(repo, 'src/project.zig'), 'utf-8');
const mv = projSrc.match(/pub const version = "([^"]+)"/);
const npmPkg = JSON.parse(readFileSync(join(repo, 'npm/create-zilt-app/package.json'), 'utf-8'));
if (!mv) fail('src/project.zig 缺版本字面量');
else if (npmPkg.version !== mv[1]) {
  fail(`create-zilt-app 版本 (${npmPkg.version}) 与框架 (${mv[1]}) 不一致——两处一起发版`);
} else {
  ok(`create-zilt-app 版本随框架: ${npmPkg.version}`);
}

if (failures > 0) {
  console.error(`check-templates: ${failures} failure(s)`);
  process.exit(1);
}
console.log('check-templates: all consistent');
