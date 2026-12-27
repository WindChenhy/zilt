#!/usr/bin/env node
// v1.0.1-a：scripts/release-assets.mjs 单测（清单 / SHA256SUMS / 篡改检测 / 边界）。
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync, appendFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stageRelease, verifyRelease, sha256File, canonicalName, ReleaseAssetsError } from './release-assets.mjs';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const cli = join(scriptDir, 'release-assets.mjs');
const failures = [];
function check(cond, label, detail = '') {
  if (cond) console.log(`  PASS ${label}`);
  else { console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`); failures.push(label); }
}
function expectCode(fn, code, label) {
  try {
    fn();
    check(false, label, 'no error thrown');
  } catch (err) {
    check(err instanceof ReleaseAssetsError && err.code === code, label, `${err?.code}: ${err?.message}`);
  }
}
function write(root, rel, data) {
  const full = join(root, rel);
  mkdirSync(dirname(full), { recursive: true });
  writeFileSync(full, data);
  return full;
}
function sha(data) { return createHash('sha256').update(data).digest('hex'); }

const base = mkdtempSync(join(tmpdir(), 'zilt-release-test-'));
try {
  console.log('== Release assets manifest (v1.0.1-a) ==');

  // 1. 正常 stage：Windows / Linux x64 / Linux arm64 / macOS + 元数据忽略
  const input = join(base, 'in');
  const out = join(base, 'out');
  const payload = {
    exe: Buffer.from('fake-setup-exe'),
    zip: Buffer.from('fake-zip'),
    deb: Buffer.from('fake-deb'),
    rpm: Buffer.from('fake-rpm'),
    appimage: Buffer.from('fake-appimage'),
    squashfs: Buffer.from('fake-squashfs'),
    dmg: Buffer.from('fake-dmg'),
    pkg: Buffer.from('fake-pkg'),
  };
  write(input, 'windows/Zilt-1.0.1-x64-setup.exe', payload.exe);
  write(input, 'windows/Zilt-1.0.1-x64.zip', payload.zip);
  write(input, 'linux-x64/zilt_1.0.1_amd64.deb', payload.deb);
  write(input, 'linux-x64/zilt-1.0.1-1.x86_64.rpm', payload.rpm);
  write(input, 'linux-x64/Zilt.AppImage', payload.appimage);
  write(input, 'linux-x64/zilt_1.0.1_amd64.squashfs', payload.squashfs);
  write(input, 'linux-x64/flatpak/app.json', '{"ignored":true}');
  write(input, 'linux-x64/Zilt.spec', 'Name: zilt');
  write(input, 'linux-x64/aur/PKGBUILD', 'pkgname=zilt');
  write(input, 'linux-arm64/zilt_1.0.1_arm64.deb', payload.deb);
  write(input, 'linux-arm64/Zilt.AppImage', payload.appimage);
  write(input, 'macos/Zilt.dmg', payload.dmg);
  write(input, 'macos/Zilt.pkg', payload.pkg);
  write(input, 'macos/notes.txt', 'ignored');

  const res = stageRelease({
    inputDir: input,
    outDir: out,
    version: '1.0.1',
    commit: 'abc123def4567890',
    tag: 'v1.0.1',
    generatedAt: '2026-12-27T00:00:00.000Z',
    requirePlatforms: ['windows', 'linux', 'macos'],
    signing: { windows: 'unsigned', macos: 'not_configured', macosNotarized: 'not_configured', linux: 'unsigned' },
  });
  const m = res.manifest;
  const names = m.assets.map((a) => a.name);
  const expectedNames = [
    'Zilt-1.0.1-arm64.AppImage',
    'Zilt-1.0.1-arm64.deb',
    'Zilt-1.0.1-universal.dmg',
    'Zilt-1.0.1-universal.pkg',
    'Zilt-1.0.1-x64-setup.exe',
    'Zilt-1.0.1-x64.AppImage',
    'Zilt-1.0.1-x64.deb',
    'Zilt-1.0.1-x64.rpm',
    'Zilt-1.0.1-x64.squashfs',
    'Zilt-1.0.1-x64.zip',
  ];
  check(JSON.stringify(names) === JSON.stringify(expectedNames), '规范命名 + 排序 + 元数据忽略', JSON.stringify(names));
  check(m.schema === 1 && m.version === '1.0.1' && m.tag === 'v1.0.1' && m.commit === 'abc123def4567890' &&
    m.generated_at === '2026-12-27T00:00:00.000Z' && m.checksums === 'SHA256SUMS.txt', 'manifest 顶层字段完整');
  const exe = m.assets.find((a) => a.name === 'Zilt-1.0.1-x64-setup.exe');
  check(exe && exe.platform === 'windows' && exe.arch === 'x64' && exe.kind === 'installer' &&
    exe.size === payload.exe.length && exe.sha256 === sha(payload.exe), 'Windows setup 元数据与哈希一致');
  const armDeb = m.assets.find((a) => a.name === 'Zilt-1.0.1-arm64.deb');
  check(armDeb && armDeb.platform === 'linux' && armDeb.arch === 'arm64' && armDeb.kind === 'package', 'arm64 Linux 资产分类正确');
  check(m.signing.windows === 'unsigned' && m.signing.linux === 'unsigned' &&
    m.signing.macos === 'not_configured' && m.signing.macos_notarized === 'not_configured' &&
    m.signing.fully_signed === false, '签名状态如实记录且 fully_signed=false');
  const sums = readFileSync(res.checksumsPath, 'utf8');
  const sumLines = sums.trimEnd().split('\n');
  check(sumLines.length === expectedNames.length, 'SHA256SUMS 行数与资产数一致');
  check(sumLines.every((line, i) => line === `${m.assets[i].sha256}  ${m.assets[i].name}`), 'SHA256SUMS 顺序/格式与 manifest 一致');
  check(sha256File(join(out, 'Zilt-1.0.1-x64.zip')) === sha(payload.zip), '输出文件哈希与源内容一致');
  const v1 = verifyRelease(out);
  check(v1.ok === true && v1.errors.length === 0, 'verify 正常通过', JSON.stringify(v1.errors));

  // 2. 篡改检测：资产 / checksums / 缺失文件
  appendFileSync(join(out, 'Zilt-1.0.1-x64.deb'), 'tampered');
  const v2 = verifyRelease(out);
  check(v2.ok === false && v2.errors.some((e) => e.includes('sha256 mismatch') && e.includes('Zilt-1.0.1-x64.deb')),
    '篡改资产字节被 verify 检出', JSON.stringify(v2.errors));
  const cliBad = spawnSync(process.execPath, [cli, 'verify', '--out', out], { encoding: 'utf8' });
  check(cliBad.status === 1 && cliBad.stderr.includes('verify FAILED'), 'CLI verify 篡改目录返回非 0');
  rmSync(out, { recursive: true, force: true });

  // 3. 错误边界：重复规范名 / 缺失平台 / 未知平台 / 非法版本或 commit / 空资产
  const dup = join(base, 'dup');
  write(dup, 'linux-x64/a.deb', 'a');
  write(dup, 'linux-x64/b.deb', 'b');
  expectCode(() => stageRelease({ inputDir: dup, outDir: join(base, 'dup-out'), version: '1.0.1', commit: 'abc1234' }),
    'DuplicateAssetName', '同平台同扩展名冲突被拒');
  const onlyWin = join(base, 'only-win');
  write(onlyWin, 'windows/Zilt-1.0.1-x64.zip', payload.zip);
  expectCode(() => stageRelease({
    inputDir: onlyWin, outDir: join(base, 'only-out'), version: '1.0.1', commit: 'abc1234',
    requirePlatforms: ['windows', 'linux'],
  }), 'MissingPlatform', '缺失必需平台被拒');
  const unknown = join(base, 'unknown');
  write(unknown, 'other/a.zip', 'x');
  expectCode(() => stageRelease({ inputDir: unknown, outDir: join(base, 'u-out'), version: '1.0.1', commit: 'abc1234' }),
    'UnknownPlatform', '未知平台目录被拒');
  const good = join(base, 'good');
  write(good, 'windows/Zilt-1.0.1-x64.zip', payload.zip);
  expectCode(() => stageRelease({ inputDir: good, outDir: join(base, 'v-out'), version: 'v1.0.1', commit: 'abc1234' }),
    'InvalidVersion', '非法版本号被拒');
  expectCode(() => stageRelease({ inputDir: good, outDir: join(base, 'c-out'), version: '1.0.1', commit: 'xyz' }),
    'InvalidCommit', '非法 commit 被拒');
  expectCode(() => stageRelease({
    inputDir: good, outDir: join(base, 's-out'), version: '1.0.1', commit: 'abc1234',
    signing: { windows: 'unsigned' }, requireSigned: true,
  }), 'NotFullySigned', '--require-signed 在未签名平台下被拒');
  expectCode(() => stageRelease({
    inputDir: input, outDir: join(base, 's2-out'), version: '1.0.1', commit: 'abc1234',
    signing: { windows: 'signed', macos: 'signed', macosNotarized: 'not_configured', linux: 'signed' },
    requireSigned: true,
  }), 'NotFullySigned', '--require-signed 在公证状态缺失时被拒');
  const empty = join(base, 'empty');
  write(empty, 'windows/Zilt-1.0.1-x64.zip', '');
  expectCode(() => stageRelease({ inputDir: empty, outDir: join(base, 'e-out'), version: '1.0.1', commit: 'abc1234' }),
    'EmptyAsset', '空资产被拒');
  // 符号链接忽略（不能把外部文件打进发布）
  const sym = join(base, 'sym');
  write(sym, 'windows/a.zip', payload.zip);
  try { symlinkSync(join(sym, 'windows/a.zip'), join(sym, 'windows/link.zip')); } catch { /* Windows 无权限时跳过 */ }
  const symStage = stageRelease({ inputDir: sym, outDir: join(base, 'sym-out'), version: '1.0.1', commit: 'abc1234' });
  check(symStage.manifest.assets.length === 1 && symStage.manifest.assets[0].name === 'Zilt-1.0.1-x64.zip',
    '符号链接不进入发布资产');

  // 4. --require-signed 全签名通过 + canonicalName 细节
  const allOut = join(base, 'all-signed');
  const allStage = stageRelease({
    inputDir: input,
    outDir: allOut,
    version: '1.0.1',
    commit: 'abc1234',
    requirePlatforms: ['windows', 'linux', 'macos'],
    signing: { windows: 'signed', macos: 'signed', macosNotarized: 'yes', linux: 'signed' },
    requireSigned: true,
  });
  check(allStage.manifest.signing.fully_signed === true, '全签名 + 公证时 fully_signed=true');
  check(canonicalName('windows', 'x64', '.exe', '1.0.1', 'foo-setup.exe') === 'Zilt-1.0.1-x64-setup.exe' &&
    canonicalName('windows', 'x64', '.exe', '1.0.1', 'foo.exe') === 'Zilt-1.0.1-x64.exe' &&
    canonicalName('linux', 'arm64', '.appimage', '1.0.1', 'x') === 'Zilt-1.0.1-arm64.AppImage' &&
    canonicalName('macos', 'universal', '.dmg', '1.0.1', 'x') === 'Zilt-1.0.1-universal.dmg', 'canonicalName 规则正确');
  const pair = { assets: allStage.manifest.assets, signing: allStage.manifest.signing };
  check(pair.signing.windows === 'signed' && pair.signing.macos_notarized === 'yes', '全签名状态字段正确');
  const cliOk = spawnSync(process.execPath, [cli, 'verify', '--out', allOut], { encoding: 'utf8' });
  check(cliOk.status === 0 && cliOk.stdout.includes('verify OK'), 'CLI verify 正常目录返回 0');
  const cliUsage = spawnSync(process.execPath, [cli, 'bogus'], { encoding: 'utf8' });
  check(cliUsage.status === 2 && cliUsage.stderr.includes('用法'), 'CLI 未知子命令返回 2 并打印用法');
} finally {
  rmSync(base, { recursive: true, force: true });
}
console.log('');
if (failures.length === 0) {
  console.log('release-assets: all passed');
  process.exit(0);
}
console.log(`release-assets: ${failures.length} failure(s)`);
process.exit(1);
