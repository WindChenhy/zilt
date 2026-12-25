#!/usr/bin/env node
// v0.13.6：外审收尾准备自检运行器（R-7 弹性项；绝不宣称已通过第三方审计）。
// 用法：node scripts/audit-selfcheck.mjs [--json] [--full]
//   默认 static：证据包/索引/静态守卫/诚实声明（秒级，CI 门禁）；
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
  'docs/RELEASE_1.0_CHECKLIST.md',
  'SECURITY.md', 'docs/GOVERNANCE.md', 'docs/API_FREEZE.md', 'docs/DEPRECATIONS.md',
]) record(`文档存在：${rel}`, exists(rel));

// 2. 诚实声明：任何文档不得出现「已通过外部审计」类虚假表述；R-7 必须明确未执行
const docFiles = [
  'README.md', 'SECURITY.md', 'docs/GOVERNANCE.md', 'docs/ROADMAP.md', 'docs/ZILT.md',
  'docs/ACCEPTANCE_v0.13.md', 'docs/security/AUDIT-2026-12.md',
  'docs/security/THREAT_MODEL_0.13.md', 'docs/security/EVIDENCE_PACK_0.13.md',
  'docs/security/AUDIT_RUNBOOK_0.13.md', 'docs/RELEASE_1.0_CHECKLIST.md',
];
const claimRe = /已通过外部审计|已通过第三方审计|外部审计已通过|已通过独立安全审计/;
const negatedRe = /不得|不能|不可|不将|不冒充|禁止|不是|并非|未执行|未获|不得将|不伪称/;
let falseClaim = null;
for (const rel of docFiles) {
  if (!exists(rel)) continue;
  for (const line of read(rel).split(/\r?\n/)) {
    if (claimRe.test(line) && !negatedRe.test(line)) {
      falseClaim = `${rel}: ${line.trim().slice(0, 120)}`;
      break;
    }
  }
  if (falseClaim) break;
}
record('诚实声明：无「已通过外部审计」类虚假表述', falseClaim === null, falseClaim || '');
record('R-7 标注：SECURITY.md / GOVERNANCE.md / ROADMAP.md 明确外审未执行',
  ['SECURITY.md', 'docs/GOVERNANCE.md', 'docs/ROADMAP.md'].every((rel) => /R-7/.test(read(rel)) && /未执行|未委托|弹性项/.test(read(rel))));
record('AUDIT-2026-12.md 仍标注外部独立审计未执行',
  /外部独立审计[^。\n]*未执行|未执行[^。\n]*外部/.test(read('docs/security/AUDIT-2026-12.md')));

// 3. 关键安全源码静态检查
const inputSrc = read('scripts/agent-input.mjs');
const mcpSrc = read('scripts/agent-mcp.mjs');
const devStateSrc = read('frontend/dev_state.js');
record('agent-input.mjs 无动态 eval / new Function（仅测试脚本可用 mock 求值）',
  !/\beval\s*\(/.test(inputSrc) && !/new\s+Function\s*\(/.test(inputSrc));
record('agent-mcp.mjs 无 shell 拼接执行（仅 spawnSync 参数数组）',
  !/\bexecSync\b|\bexec\s*\(|\/bin\/sh|\/c\s/.test(mcpSrc) && /spawnSync\s*\(/.test(mcpSrc));
record('dev_state.js 无 innerHTML / document.write / eval',
  !/innerHTML|outerHTML|document\.write|\beval\s*\(/.test(devStateSrc));
record('dev_state.js 不触碰 window.zilt 冻结面',
  !/window\.zilt\s*=/.test(devStateSrc));

// 4. 确定性证据门禁 + 官方索引检查
runNode('check-security-evidence.mjs', 'scripts/check-security-evidence.mjs', ['--json']);
runNode('gen-official-index.mjs --check', 'scripts/gen-official-index.mjs', ['--check']);
record('官方插件索引 10 项', JSON.parse(read('plugins/official/INDEX.json')).count === 10);
for (const rel of [
  'docs/ACCEPTANCE_v0.13.md', 'docs/ROADMAP.md', 'docs/RELEASE_1.0_CHECKLIST.md',
]) {
  record(`${rel} 含 R-7 字样`, /R-7/.test(read(rel)));
}

// 5. 全量 E2E（--full 时）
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
  scope: '0.13.x',
  external_audit: 'not_executed',
  r7_status: 'open',
  open_blockers_1_0: [
    { id: 'R-7', status: 'open', note: 'independent external security audit not commissioned (budget/coordination pending)' },
    { id: 'V-1', status: 'deferred', note: 'real-device validation (macOS/Linux/iOS) deferred by project policy; simulator/emulator CI only' },
    { id: 'G-1', status: 'deferred', note: '1.0.0 version bump deferred until 0.13.6 closes; build.zig.zon remains 0.10.9' },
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
    `R-7 外部审计未执行（open），1.0 阻塞项 R-7 / V-1 / G-1`);
}
process.exit(report.ok ? 0 : 1);
