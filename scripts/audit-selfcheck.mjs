#!/usr/bin/env node
// v0.13.6 / 1.0.0 / 1.0.1：审计收尾与发布准备自检运行器（1.0.1 起版本守卫同步为 1.0.1）。
// 诚实原则：绝不宣称已通过第三方外部审计；第三方外审未委托/未执行必须始终如实标注。
// 用法：node scripts/audit-selfcheck.mjs [--json] [--full]
//   默认 static：文档/版本/静态守卫/诚实声明（秒级，CI 门禁）；
//   --full：额外运行官方插件、registry、Agent MCP、虚拟输入、dev_state 端到端脚本。
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const args = new Set(process.argv.slice(2));
const asJson = args.has('--json');
const full = args.has('--full');

const checks = [];
function record(name, ok, detail = '') {
  checks.push({ name, ok: Boolean(ok), detail: String(detail).slice(0, 500) });
}
const read = (rel) => readFileSync(join(root, rel), 'utf8');
const exists = (rel) => existsSync(join(root, rel));

function runNode(label, rel, extra = []) {
  const r = spawnSync(process.execPath, [join(root, rel), ...extra], {
    cwd: root, encoding: 'utf8', timeout: 300000, windowsHide: true,
  });
  const ok = r.status === 0 && !r.error;
  record(label, ok, ok ? 'exit 0' : `${(r.stdout || '') + (r.stderr || '')}`.trim());
  return { ok, out: r.stdout || '' };
}

// 1. 文档存在性
for (const rel of [
  'docs/security/THREAT_MODEL_0.13.md',
  'docs/security/EVIDENCE_PACK_0.13.md',
  'docs/security/AUDIT_RUNBOOK_0.13.md',
  'docs/security/AUDIT-2026-12.md',
  'docs/security/AUDIT-2026-12-26.md',
  'docs/RELEASE_1.0_CHECKLIST.md',
  'docs/ACCEPTANCE_v1.0.md',
  'docs/RELEASE_NOTES_1.0.0.md',
  'docs/ACCEPTANCE_v1.0.1.md', 'docs/RELEASE_NOTES_1.0.1.md', 'docs/RELEASE_PIPELINE.md',
  'SECURITY.md', 'docs/GOVERNANCE.md', 'docs/API_FREEZE.md', 'docs/DEPRECATIONS.md',
]) record(`文档存在：${rel}`, exists(rel));

// 2. 诚实声明：任何文档不得出现未被否定的「已通过外部审计」类虚假表述
const docFiles = [
  'README.md', 'SECURITY.md', 'docs/GOVERNANCE.md', 'docs/ROADMAP.md', 'docs/ZILT.md',
  'docs/ACCEPTANCE_v0.13.md', 'docs/ACCEPTANCE_v1.0.md', 'docs/RELEASE_1.0_CHECKLIST.md',
  'docs/RELEASE_NOTES_1.0.0.md', 'docs/ACCEPTANCE_v1.0.1.md', 'docs/RELEASE_NOTES_1.0.1.md',
  'docs/RELEASE_PIPELINE.md', 'docs/security/AUDIT-2026-12.md',
  'docs/security/AUDIT-2026-12-26.md', 'docs/security/THREAT_MODEL_0.13.md',
  'docs/security/EVIDENCE_PACK_0.13.md', 'docs/security/AUDIT_RUNBOOK_0.13.md',
];
const claimRe = /已通过外部审计|已通过第三方审计|外部审计已通过|已通过独立安全审计|已通过外部安全审计/g;
const negatedRe = /不得|禁止|不冒充|不伪称|不能据此|未执行|未委托|未被否定|虚假表述/;
const missingDocs = docFiles.filter((rel) => !exists(rel));
record('诚实声明扫描：全部声明文档存在', missingDocs.length === 0, missingDocs.join(', '));
let falseClaim = null;
for (const rel of docFiles) {
  if (!exists(rel)) continue;
  for (const line of read(rel).split(/\r?\n/)) {
    for (const m of line.matchAll(claimRe)) {
      // 仅当否定/引用语境出现在 claim 邻近窗口内才豁免，避免同行无关词（如“没有”）掩盖虚假声明
      const context = line.slice(Math.max(0, m.index - 40), m.index + m[0].length + 12);
      if (!negatedRe.test(context)) {
        falseClaim = `${rel}: ${line.trim().slice(0, 120)}`;
        break;
      }
    }
    if (falseClaim) break;
  }
  if (falseClaim) break;
}
record('诚实声明：无「已通过外部审计」类虚假表述', falseClaim === null, falseClaim || '');
record('R-7 标注：SECURITY.md / GOVERNANCE.md / ROADMAP.md 明确第三方外审未执行',
  ['SECURITY.md', 'docs/GOVERNANCE.md', 'docs/ROADMAP.md'].every((rel) => /R-7/.test(read(rel)) && /未执行|未委托|弹性项/.test(read(rel))));
record('AUDIT-2026-12.md 仍标注外部独立审计未执行',
  /外部独立审计[^。\n]*未执行|未执行[^。\n]*外部/.test(read('docs/security/AUDIT-2026-12.md')));
record('AUDIT-2026-12-26.md 如实标注非第三方 / 第三方未委托',
  /非第三方/.test(read('docs/security/AUDIT-2026-12-26.md')) && /未委托/.test(read('docs/security/AUDIT-2026-12-26.md')));

// 3. 版本 1.0.1 一致性（G-1；1.0.1 patch release）
record('build.zig.zon 版本 1.0.1', /\.version\s*=\s*"1\.0\.1"/.test(read('build.zig.zon')));
record('src/project.zig 版本 1.0.1', /pub const version = "1\.0\.1";/.test(read('src/project.zig')));
record('npm/create-zilt-app 版本 1.0.1',
  JSON.parse(read('npm/create-zilt-app/package.json')).version === '1.0.1');
record('docs/PLUGIN_API.md 生成物版本 1.0.1', read('docs/PLUGIN_API.md').includes('框架版本 **1.0.1**'));
record('RELEASE_1.0_CHECKLIST.md 记录 1.0.0 与审计报告', /1\.0\.0/.test(read('docs/RELEASE_1.0_CHECKLIST.md')) &&
  read('docs/RELEASE_1.0_CHECKLIST.md').includes('AUDIT-2026-12-26.md'));

// 4. 关键安全源码静态检查
const inputSrc = read('scripts/agent-input.mjs');
const mcpSrc = read('scripts/agent-mcp.mjs');
const devStateSrc = read('frontend/dev_state.js');
record('agent-input.mjs 无动态 eval / new Function',
  !/\beval\s*\(/.test(inputSrc) && !/new\s+Function\s*\(/.test(inputSrc));
record('agent-mcp.mjs 无 shell 拼接执行（仅 spawnSync 参数数组）',
  !/\bexecSync\b|\bexec\s*\(|\/bin\/sh|\/c\s/.test(mcpSrc) && /spawnSync\s*\(/.test(mcpSrc));
record('dev_state.js 无 innerHTML / document.write / eval',
  !/innerHTML|outerHTML|document\.write|\beval\s*\(/.test(devStateSrc));
record('dev_state.js 不触碰 window.zilt 冻结面', !/window\.zilt\s*=/.test(devStateSrc));

// 5. 审计整改回归守卫（AUD-R7-01..11）
const fixGuards = [
  ['scripts/agent-input.mjs', 'MAX_FRAME_BYTES', 'AUD-R7-01 WebSocket 帧大小上限'],
  ['scripts/agent-input.mjs', 'MAX_MESSAGE_BYTES', 'AUD-R7-01 分片消息上限'],
  ['scripts/agent-mcp.mjs', 'readTextTail', 'AUD-R7-07 logs 尾部有界读'],
  ['scripts/agent-mcp.mjs', 'isSymbolicLink', 'AUD-R7-07 模板复制跳过符号链接'],
  ['scripts/agent-mcp.mjs', 'argv.push(appPath.path)', 'AUD-R7-02 shot 位置参数路径'],
  ['scripts/agent-mcp-core.mjs', "validateRelative(a.app)", 'AUD-R7-02 shot app 根内校验'],
  // 复审修正：markdown 解析器嵌套天然 ≤2，原深度守卫为不可达死代码已移除；守卫改为回归用例断言
  ['scripts/test-official-plugins.mjs', 'markdown 嵌套强调最多两层', 'AUD-R7-03 markdown 嵌套边界回归'],
  ['src/tools/plugin_registry.zig', 'InvalidPluginName', 'AUD-R7-04 registry v2 插件名校验'],
  ['src/tools/plugin_cli.zig', 'computeSigText', 'AUD-R7-05 publish 签名预计算 fail-fast'],
  ['frontend/dev_state.js', "'password'", 'AUD-R7-06 密码字段不落快照'],
  ['plugins/official/cron/bin/cron.mjs', 'bounds.length !== 2', 'AUD-R7-08 cron 三段范围拒绝'],
  ['plugins/official/archive/bin/archive.mjs', 'invalid mtime', 'AUD-R7-09 archive mtime 校验'],
  ['plugins/official/diff/bin/diff.mjs', 'consumedA', 'AUD-R7-10 diff hunk 起始行修复'],
  ['plugins/official/upload/bin/upload.mjs', 'url credentials are not allowed', 'AUD-R7-11 upload 拒绝 URL 凭据'],
];
for (const [file, token, label] of fixGuards) record(`整改守卫：${label}`, exists(file) && read(file).includes(token));

// 6. 确定性证据门禁 + 官方索引检查
runNode('check-security-evidence.mjs', 'scripts/check-security-evidence.mjs', ['--json']);
runNode('gen-official-index.mjs --check', 'scripts/gen-official-index.mjs', ['--check']);
record('官方插件索引 10 项', JSON.parse(read('plugins/official/INDEX.json')).count === 10);
for (const rel of [
  'docs/ACCEPTANCE_v0.13.md', 'docs/ACCEPTANCE_v1.0.md', 'docs/ROADMAP.md', 'docs/RELEASE_1.0_CHECKLIST.md',
]) record(`${rel} 含 R-7 字样`, /R-7/.test(read(rel)));

// 7. 全量 E2E（--full 时）
if (full) {
  runNode('test-official-plugins.mjs', 'scripts/test-official-plugins.mjs');
  runNode('plugin-registry-e2e.mjs', 'scripts/plugin-registry-e2e.mjs');
  runNode('test-agent-mcp.mjs', 'scripts/test-agent-mcp.mjs');
  runNode('test-agent-input.mjs', 'scripts/test-agent-input.mjs');
  runNode('test-dev-state.mjs', 'scripts/test-dev-state.mjs');
}

const failures = checks.filter((c) => !c.ok);
const report = {
  ok: failures.length === 0,
  mode: full ? 'full' : 'static',
  version: '1.0.1',
  scope: '1.0.1 patch release (1.0.0 baseline; 0.13.x audit executed)',
  external_audit: 'not_executed',
  r7_audit_execution: 'completed_internal',
  r7_status: 'third_party_not_commissioned',
  release_1_0_blockers: [
    { id: 'R-7', status: 'accepted_residual', note: 'internal deep audit executed 2026-12-26 with 11 fixes; independent third-party audit not commissioned/executed, not claimed' },
    { id: 'V-1', status: 'accepted_boundary', note: 'real-device validation (macOS/Linux/iOS) deferred by policy; simulator/emulator CI + compile alignment boundary' },
    { id: 'G-1', status: 'done', note: 'version bumped to 1.0.1 across build.zig.zon/src/project.zig/npm/docs/PLUGIN_API; 1.0.1 patch slices in docs/ACCEPTANCE_v1.0.1.md' },
  ],
  checks_total: checks.length,
  checks_failed: failures.length,
  checks,
};
if (asJson) {
  console.log(JSON.stringify(report, null, 2));
} else {
  for (const c of checks) {
    if (!c.ok) console.log(`  FAIL ${c.name}${c.detail ? ` :: ${c.detail}` : ''}`);
  }
  console.log(`audit-selfcheck (${report.mode}): ${report.ok ? 'OK' : `${failures.length} failure(s)`} — ` +
    `1.0.1；第三方外审未执行（内部深度审计已完成），v1.0.0 已发布（Windows x64 附件未签名，详见 docs/RELEASE_1.0_CHECKLIST.md §4；1.0.1 发布说明见 docs/RELEASE_NOTES_1.0.1.md）`);
}
process.exit(report.ok ? 0 : 1);
