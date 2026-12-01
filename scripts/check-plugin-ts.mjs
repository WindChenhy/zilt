#!/usr/bin/env node
// v0.7.8-b：生成物 `frontend/bindings/plugins/*.ts` 的 `tsc --strict` 门禁。
//
// 找不到 tsc 时 SKIP（exit 0 + 告警）——本地无 node_modules 也能跑其它门禁；
// CI 里先 `npm i -g typescript`，缺失即视为失败（ZILT_REQUIRE_TSC=1）。
import { spawnSync } from "node:child_process";
import { existsSync, readdirSync } from "node:fs";
import path from "node:path";

const dir = "frontend/bindings/plugins";
if (!existsSync(dir)) {
  console.error(`check-plugin-ts: ${dir} 不存在（先跑 zig build gen）`);
  process.exit(1);
}
const files = readdirSync(dir).filter((f) => f.endsWith(".ts")).map((f) => path.join(dir, f));
if (files.length === 0) {
  console.log("check-plugin-ts: SKIP（没有生成文件）");
  process.exit(0);
}

const candidates = [
  process.env.ZILT_TSC,
  path.join(".zilt-probe", "tscheck", "node_modules", ".bin", process.platform === "win32" ? "tsc.cmd" : "tsc"),
  path.join("node_modules", ".bin", process.platform === "win32" ? "tsc.cmd" : "tsc"),
].filter(Boolean);
let tsc = candidates.find((c) => existsSync(c));
if (!tsc) {
  // 全局安装（CI: npm i -g typescript）
  const probe = spawnSync("tsc", ["--version"], { encoding: "utf8", shell: true });
  if (probe.status === 0 && /version/i.test(probe.stdout || "")) tsc = "tsc";
}
if (!tsc) {
  if (process.env.ZILT_REQUIRE_TSC === "1") {
    console.error("check-plugin-ts: 找不到 tsc（ZILT_REQUIRE_TSC=1 → 失败）");
    process.exit(1);
  }
  console.log("check-plugin-ts: SKIP（未安装 typescript；CI 用 ZILT_REQUIRE_TSC=1）");
  process.exit(0);
}

const r = spawnSync(
  tsc,
  ["--strict", "--noEmit", "--target", "ES2020", "--module", "esnext", "--moduleResolution", "bundler", ...files],
  { encoding: "utf8", shell: process.platform === "win32" },
);
if (r.stdout) process.stdout.write(r.stdout);
if (r.stderr) process.stderr.write(r.stderr);
if (r.status !== 0) {
  console.error(`check-plugin-ts: tsc --strict 失败（${files.length} 个文件）`);
  process.exit(1);
}
console.log(`check-plugin-ts: tsc --strict OK（${files.length} 个文件）`);
