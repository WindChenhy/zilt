#!/usr/bin/env node
// v0.6.4 性能回归门禁——headless 基准 JSON + GUI bench 日志行 → 阈值判定。
//
// 数据源：
//   --headless <json>  scripts/bench_headless.py 产出的 headless 基准
//   --log <zilt.log>   GUI bench 探针（ZILT_BENCH=1）打的 [frontend] [bench] 行
//   --gate <perf/gate.json> 阈值（缺省 perf/gate.json；CI runner 与本机共用同一份宽底线）
//   --out <json>       合并后的完整基准报告（可选，供 artifact/基线对比留档）
//   --self-test        门禁自身的自检（合成输入跑过/红两条路径）
//
// 退出码：0 = 全部阈值通过；1 = 有违规（CI 判红）。缺任一数据源时只检查存在的部分。
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const repo = resolve(here, '..');

function loadJson(path) {
  return JSON.parse(readFileSync(path, 'utf-8'));
}

// [frontend] [bench] invoke n=200 ok=200 avg_ms=1.234 p50_ms=...
// [frontend] [bench] binary bytes=4194304 frames=128 got=128 ms=123.4 mb_s=33.9 ok=1
function parseBenchLog(logPath) {
  const text = readFileSync(logPath, 'utf-8');
  const gui = {};
  const lines = text.split(/\r?\n/).filter((l) => l.includes('[bench]'));
  for (const line of lines) {
    const kv = {};
    const m = line.match(/\[bench\] (\w+) (.*)$/);
    if (!m) continue;
    for (const tok of m[2].split(/\s+/)) {
      const eq = tok.indexOf('=');
      if (eq > 0) kv[tok.slice(0, eq)] = tok.slice(eq + 1);
    }
    if (m[1] === 'invoke') gui.invoke = { n: +kv.n, ok: +kv.ok, avg_ms: +kv.avg_ms, p50_ms: +kv.p50_ms, p95_ms: +kv.p95_ms };
    if (m[1] === 'binary') gui.binary = { bytes: +kv.bytes, frames: +kv.frames, got: +kv.got, ms: +kv.ms, mb_s: +kv.mb_s, ok: kv.ok === '1' };
    if (m[1] === 'done') gui.done = kv.ok === '1';
  }
  return gui;
}

function checkGate(gate, headless, gui) {
  const violations = [];
  const rows = [];
  const add = (name, value, verdict, detail) => {
    rows.push({ name, value, verdict, detail });
    if (verdict === 'FAIL') violations.push({ name, value, detail });
  };

  if (headless) {
    const h = headless.headless ?? headless;
    const g = gate.headless ?? {};
    add('headless.startup_ms', h.startup_ms, h.startup_ms <= (g.startup_ms_max ?? Infinity) ? 'PASS' : 'FAIL', `≤ ${g.startup_ms_max}`);
    add('headless.ipc_ops_per_s', h.ipc_ops_per_s, h.ipc_ops_per_s >= (g.ipc_ops_per_s_min ?? 0) ? 'PASS' : 'FAIL', `≥ ${g.ipc_ops_per_s_min}`);
    add('headless.ipc_p95_ms', h.ipc_p95_ms, h.ipc_p95_ms <= (g.ipc_p95_ms_max ?? Infinity) ? 'PASS' : 'FAIL', `≤ ${g.ipc_p95_ms_max}`);
    if (h.rss_peak_mb != null) {
      add('headless.rss_peak_mb', h.rss_peak_mb, h.rss_peak_mb <= (g.rss_peak_mb_max ?? Infinity) ? 'PASS' : 'FAIL', `≤ ${g.rss_peak_mb_max}`);
    }
    add('headless.dispatch_ok', `${h.ok}/${h.requests}`, h.ok === h.requests ? 'PASS' : 'FAIL', 'dispatch 全部成功');
  }
  if (gui && (gui.invoke || gui.binary)) {
    const g = gate.gui ?? {};
    if (gui.invoke) {
      add('gui.invoke_ok', `${gui.invoke.ok}/${gui.invoke.n}`, gui.invoke.ok === gui.invoke.n ? 'PASS' : 'FAIL', 'invoke 全部成功');
      add('gui.invoke_avg_ms', gui.invoke.avg_ms, gui.invoke.avg_ms <= (g.invoke_avg_ms_max ?? Infinity) ? 'PASS' : 'FAIL', `≤ ${g.invoke_avg_ms_max}`);
    }
    if (gui.binary) {
      add('gui.binary_ok', `${gui.binary.got}/${gui.binary.frames}`, gui.binary.ok ? 'PASS' : 'FAIL', '回环帧全部验收');
      add('gui.binary_mb_s', gui.binary.mb_s, gui.binary.mb_s >= (g.binary_mb_s_min ?? 0) ? 'PASS' : 'FAIL', `≥ ${g.binary_mb_s_min}`);
    }
    if (gui.done != null) add('gui.done', String(gui.done), gui.done ? 'PASS' : 'FAIL', 'bench 套件完整跑完');
  }
  return { rows, violations };
}

function report(result) {
  console.log('== bench gate ==');
  for (const r of result.rows) {
    console.log(`  [${r.verdict}] ${r.name} = ${r.value}  (${r.detail})`);
  }
  if (result.violations.length > 0) {
    console.error(`bench gate: ${result.violations.length} violation(s)`);
    return 1;
  }
  console.log('bench gate: all thresholds passed');
  return 0;
}

function selfTest() {
  const gate = loadJson(resolve(repo, 'perf/gate.json'));
  const goodHeadless = { headless: { startup_ms: 900, ipc_ops_per_s: 900, ipc_p95_ms: 5, rss_peak_mb: 100, ok: 300, requests: 300 } };
  const goodGui = { invoke: { n: 200, ok: 200, avg_ms: 2 }, binary: { bytes: 4194304, frames: 128, got: 128, ms: 500, mb_s: 8, ok: true }, done: true };
  const r1 = checkGate(gate, goodHeadless, goodGui);
  if (r1.violations.length !== 0) throw new Error('self-test: 合成全绿输入被判红: ' + JSON.stringify(r1.violations));

  const badCases = [
    { name: 'startup 违规', headless: { headless: { startup_ms: 999999, ipc_ops_per_s: 900, ipc_p95_ms: 5, rss_peak_mb: 100, ok: 300, requests: 300 } }, gui: goodGui, expect: 'headless.startup_ms' },
    { name: '吞吐违规', headless: { headless: { startup_ms: 900, ipc_ops_per_s: 0.5, ipc_p95_ms: 5, rss_peak_mb: 100, ok: 300, requests: 300 } }, gui: goodGui, expect: 'headless.ipc_ops_per_s' },
    { name: 'dispatch 失败', headless: { headless: { startup_ms: 900, ipc_ops_per_s: 900, ipc_p95_ms: 5, rss_peak_mb: 100, ok: 299, requests: 300 } }, gui: goodGui, expect: 'headless.dispatch_ok' },
    { name: 'GUI invoke 失败', headless: null, gui: { invoke: { n: 200, ok: 198, avg_ms: 2 }, binary: goodGui.binary, done: true }, expect: 'gui.invoke_ok' },
    { name: 'GUI 吞吐违规', headless: null, gui: { invoke: goodGui.invoke, binary: { bytes: 1000, frames: 128, got: 128, ms: 999999, mb_s: 0.001, ok: true }, done: true }, expect: 'gui.binary_mb_s' },
    { name: 'GUI 未跑完', headless: null, gui: { invoke: goodGui.invoke, binary: goodGui.binary, done: false }, expect: 'gui.done' },
  ];
  for (const c of badCases) {
    const r = checkGate(gate, c.headless, c.gui);
    if (!r.violations.some((v) => v.name === c.expect)) {
      throw new Error(`self-test: ${c.name} 未命中预期违规 ${c.expect}: ` + JSON.stringify(r.violations));
    }
  }
  console.log('bench-gate self-test: PASS（全绿 + 6 类违规各命中一条）');
  return 0;
}

const args = process.argv.slice(2);
if (args.includes('--self-test')) {
  process.exit(selfTest());
}

const headlessPath = args.includes('--headless') ? args[args.indexOf('--headless') + 1] : null;
const logPath = args.includes('--log') ? args[args.indexOf('--log') + 1] : null;
const gatePath = args.includes('--gate') ? args[args.indexOf('--gate') + 1] : resolve(repo, 'perf/gate.json');
const outPath = args.includes('--out') ? args[args.indexOf('--out') + 1] : null;

if (!headlessPath && !logPath) {
  console.error('bench-gate: 需要 --headless <json> 或 --log <zilt.log> 至少一个数据源（--self-test 自检）');
  process.exit(2);
}
if (!existsSync(gatePath)) {
  console.error(`bench-gate: 阈值文件不存在: ${gatePath}`);
  process.exit(2);
}

const gate = loadJson(gatePath);
const headless = headlessPath ? loadJson(headlessPath) : null;
const gui = logPath && existsSync(logPath) ? parseBenchLog(logPath) : null;
const result = checkGate(gate, headless, gui);
if (outPath) {
  writeFileSync(outPath, JSON.stringify({ gate: gatePath, headless, gui, ...result }, null, 2));
}
process.exit(report(result));
