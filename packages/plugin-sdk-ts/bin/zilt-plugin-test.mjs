#!/usr/bin/env node
// zilt-plugin-test <dir> [--json] [--mock <file.mjs>]
// 读取 <dir>/zilt-plugin.test.json 并启动插件入口测试；反向 zilt/fs|http|settings
// 默认交给 <dir>/zilt-plugin.mock.mjs（default export mock spec 或 { handle }）模拟。
import { existsSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createMockHost, runPluginTests } from '../src/test-runner.mjs';

const args = process.argv.slice(2);
let dir = null;
let jsonOut = false;
let mockPath = null;
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  if (a === '--json') jsonOut = true;
  else if (a === '--mock') mockPath = args[++i];
  else if (a.startsWith('--mock=')) mockPath = a.slice('--mock='.length);
  else if (a === '-h' || a === '--help') {
    console.log('用法: zilt-plugin-test <dir> [--json] [--mock <mock.mjs>]');
    process.exit(0);
  } else if (!dir) dir = a;
}

if (!dir) {
  console.error('用法: zilt-plugin-test <dir> [--json] [--mock <mock.mjs>]');
  process.exit(2);
}

const absDir = resolve(dir);
let mockHost;
const chosenMock = mockPath ? resolve(mockPath) : join(absDir, 'zilt-plugin.mock.mjs');
if (existsSync(chosenMock)) {
  const mod = await import(pathToFileURL(chosenMock).href);
  const spec = mod.default || mod;
  mockHost = typeof spec.handle === 'function' ? spec : createMockHost(spec);
} else {
  mockHost = createMockHost({});
}

try {
  const res = await runPluginTests(absDir, { mockHost, quiet: jsonOut });
  if (jsonOut) {
    console.log(JSON.stringify({ passed: res.passed, failed: res.failed, results: res.results }));
  } else {
    console.log(`zilt-plugin-test: ${res.passed} passed, ${res.failed} failed`);
  }
  process.exit(res.failed > 0 ? 1 : 0);
} catch (err) {
  console.error(`zilt-plugin-test: ${err?.message || err}`);
  process.exit(1);
}
