#!/usr/bin/env node
// v0.13.5：外审准备证据包确定性门禁（只用 Node 内建模块）。
// 校验攻击面/威胁表/证据包完整性、1.0 冻结计数、官方插件权限矩阵与静态守卫、SBOM 清单。
// 用法：node scripts/check-security-evidence.mjs [--json]
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const asJson = process.argv.includes('--json');
const failures = [];
function check(cond, label, detail = '') {
  if (!cond) failures.push(`${label}${detail ? ` :: ${detail}` : ''}`);
  if (!asJson && !cond) console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`);
}

const read = (rel) => readFileSync(join(root, rel), 'utf8');
const threat = read('docs/security/THREAT_MODEL_0.13.md');
const evidence = read('docs/security/EVIDENCE_PACK_0.13.md');
const gov = read('src/zilt/governance.zig');

// 1. 文档完整性与诚实声明
for (const [name, text] of [['THREAT_MODEL_0.13.md', threat], ['EVIDENCE_PACK_0.13.md', evidence]]) {
  check(text.includes('R-7') && text.includes('未执行') && text.includes('外部'), `${name} 如实标注 R-7 外审未执行`);
}
for (let i = 1; i <= 14; i++) {
  check(threat.includes(`T-${String(i).padStart(2, '0')}`), `威胁表含 T-${String(i).padStart(2, '0')}`);
}
for (const id of ['PRE-0135-01', 'PRE-0135-02', 'PRE-0135-03']) {
  check(threat.includes(id), `预审整改含 ${id}`);
}
check(evidence.includes('INDEX.json') && evidence.includes('ZILT_AGENT_ROOT') && evidence.includes('ZILT_AGENT_VIRTUAL_INPUT'),
  '证据包含权限矩阵与 Agent 开关');

// 2. 1.0 冻结计数（纯文本解析，与治理门禁同源）
function frozenCount(name) {
  const start = gov.indexOf(`pub const ${name}`);
  if (start < 0) return 0;
  const open = gov.indexOf('{', start);
  const end = gov.indexOf('}', open);
  const block = gov.slice(start, end < 0 ? gov.length : end);
  return [...block.matchAll(/"([A-Za-z0-9._\/-]+)"/g)].length;
}
check(frozenCount('frozen_runtime_api') === 46, 'runtime 冻结 46 项', String(frozenCount('frozen_runtime_api')));
check(frozenCount('frozen_cli_commands') === 14, 'CLI 冻结 14 项', String(frozenCount('frozen_cli_commands')));
check(frozenCount('frozen_wml_attributes') === 6, 'WML 冻结 6 项');
check(frozenCount('frozen_plugin_manifest_fields') === 10, '插件 manifest 冻结 10 项');
check(frozenCount('frozen_plugin_rpc') === 3, '插件反向 RPC 冻结 3 项');

// 3. 官方插件权限矩阵与源码守卫
const index = JSON.parse(read('plugins/official/INDEX.json'));
check(index.schema === 1 && index.count === index.plugins.length && index.plugins.length === 10,
  '官方插件索引 10 项且确定性');
const banned = [
  [/\bfetch\s*\(/, 'fetch('],
  [/node:(fs|http|https|net|child_process)/, 'node:http(s)/fs/child_process'],
  [/\brequire\s*\(\s*['"](fs|http|https|child_process)['"]\s*\)/, 'require(fs/http)'],
  [/\bexecSync\b|\bspawn\s*\(/, 'exec/spawn'],
];
for (const p of index.plugins) {
  const dir = join(root, 'plugins', 'official', p.name);
  const manifest = JSON.parse(readFileSync(join(dir, 'zilt-plugin.json'), 'utf8'));
  check(manifest.name === p.name && manifest.version === p.version,
    `${p.name} manifest 与 INDEX.json 一致`);
  for (const s of p.permissions.fs) check(!s.includes(':') && s.length > 0, `${p.name} fs scope 合法`);
  for (const s of p.permissions.http) check(/^https?:\/\//.test(s), `${p.name} http scope 合法`);
  for (const file of readdirSync(join(dir, 'bin')).filter((f) => f.endsWith('.mjs'))) {
    const src = readFileSync(join(dir, 'bin', file), 'utf8').replace(/\/\/[^\n]*/g, '');
    for (const [re, label] of banned) check(!re.test(src), `${p.name}/${file} 不含 ${label}`);
  }
}

// 4. SBOM 清单存在性
const zons = readdirSync(join(root, 'packages'), { withFileTypes: true })
  .filter((d) => d.isDirectory() && existsSync(join(root, 'packages', d.name, 'build.zig.zon')))
  .map((d) => d.name);
check(zons.length >= 6, `Zig 独立包 >= 6（当前 ${zons.length}）`);
for (const rel of ['npm/create-zilt-app/package.json', 'packages/plugin-sdk-ts/package.json', 'build.zig.zon']) {
  check(existsSync(join(root, rel)), `SBOM 依赖清单存在：${rel}`);
}
check(evidence.includes('mysql-driver') && evidence.includes('postgres-driver') && evidence.includes('plugin-kit'),
  '证据包列出核心 Zig 包');

const summary = {
  ok: failures.length === 0,
  official_plugins: index.plugins.length,
  zig_packages: zons.length,
  frozen: { runtime: 46, cli: 14, wml: 6, manifest_fields: 10, rpc: 3 },
  failures,
};
if (asJson) console.log(JSON.stringify(summary, null, 2));
else if (failures.length === 0) console.log(`security evidence: OK (${index.plugins.length} official plugins, ${zons.length} Zig packages, R-7 honest)`);
else console.log(`security evidence: ${failures.length} failure(s)`);
process.exit(failures.length === 0 ? 0 : 1);
