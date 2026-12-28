#!/usr/bin/env node
// v1.0.1-b：scripts/release-signing.mjs 单测（签名状态解析 / flag 输出 / 摘要 / 与 release-assets 联动）。
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  detectPlatforms, resolveSigning, signingArgs, renderSigningSummary,
  hasWindowsSigning, hasMacosSigning, hasMacosNotarization, hasLinuxSigning,
} from './release-signing.mjs';
import { stageRelease, ReleaseAssetsError } from './release-assets.mjs';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const signingCli = join(scriptDir, 'release-signing.mjs');
const failures = [];
function check(cond, label, detail = '') {
  if (cond) console.log(`  PASS ${label}`);
  else { console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`); failures.push(label); }
}
function write(root, rel, data) {
  const full = join(root, rel);
  mkdirSync(dirname(full), { recursive: true });
  writeFileSync(full, data);
  return full;
}
function runCli(args, env) {
  return spawnSync(process.execPath, [signingCli, ...args], {
    encoding: 'utf8',
    env: { ...process.env, ...env },
  });
}

const base = mkdtempSync(join(tmpdir(), 'zilt-signing-test-'));
try {
  console.log('== Release signing state (v1.0.1-b) ==');

  const allSecrets = {
    WINDOWS_CERTIFICATE_BASE64: 'base64pfx',
    WINDOWS_CERTIFICATE_PASSWORD: 'pw',
    MACOS_CERTIFICATE_P12: 'base64p12',
    MACOS_CERTIFICATE_PASSWORD: 'pw',
    ZILT_MACOS_IDENTITY: 'Developer ID Application: Zilt (TEAM)',
    APPLE_ID: 'release@zilt.example',
    APPLE_APP_PASSWORD: 'app-pw',
    APPLE_TEAM_ID: 'TEAM',
    LINUX_GPG_PRIVATE_KEY: '-----BEGIN PGP PRIVATE KEY BLOCK-----',
    LINUX_GPG_KEY_ID: 'ABCDEF0123',
  };

  // 1. 无 secrets：全部如实在未签名/未配置，fullySigned 为 false
  {
    const s = resolveSigning({}, ['windows', 'linux', 'macos']);
    check(s.windows === 'unsigned' && s.macos === 'unsigned' && s.linux === 'unsigned',
      '无 secrets 时三平台均 unsigned', JSON.stringify(s));
    check(s.macosNotarized === 'not_configured', '无 Apple secrets 时公证状态 not_configured', s.macosNotarized);
    check(s.fullySigned === false, '无 secrets 时 fullySigned=false');
  }

  // 2. 全量 secrets：signed + 公证 yes，fullySigned 为 true
  {
    const s = resolveSigning(allSecrets, ['windows', 'linux', 'macos']);
    check(s.windows === 'signed' && s.macos === 'signed' && s.linux === 'signed',
      '全量 secrets 时三平台均 signed', JSON.stringify(s));
    check(s.macosNotarized === 'yes', '全量 secrets 时 macos 公证为 yes', s.macosNotarized);
    check(s.fullySigned === true, '全量 secrets 时 fullySigned=true');
  }

  // 3. 平台缺失 → not_configured（不把未构建平台谎报为 unsigned）
  {
    const s = resolveSigning({}, ['windows']);
    check(s.windows === 'unsigned' && s.macos === 'not_configured' && s.linux === 'not_configured',
      '缺失平台标记 not_configured', JSON.stringify(s));
    check(s.macosNotarized === 'not_configured', 'macOS 缺失时公证 not_configured');
    check(s.fullySigned === false, '仅 windows unsigned 时 fullySigned=false');
  }

  // 4. 缺一项秘密即不算已签名（防半配置被当作 signed）
  {
    const noPw = { ...allSecrets, WINDOWS_CERTIFICATE_PASSWORD: '' };
    check(hasWindowsSigning(noPw) === false && resolveSigning(noPw, ['windows']).windows === 'unsigned',
      'Windows 缺证书密码不算签名');
    const noId = { ...allSecrets, ZILT_MACOS_IDENTITY: '' };
    check(hasMacosSigning(noId) === false && resolveSigning(noId, ['macos']).macos === 'unsigned',
      'macOS 缺 identity 不算签名');
    check(resolveSigning(noId, ['macos']).macosNotarized === 'no',
      'macOS 有 Apple 凭据但无证书 → 不能公证（notarized=no）');
    const noNotary = { ...allSecrets, APPLE_TEAM_ID: undefined };
    check(hasMacosNotarization(noNotary) === false && resolveSigning(noNotary, ['macos']).macosNotarized === 'not_configured',
      '缺 Apple Team ID → 公证 not_configured');
    const noGpgId = { ...allSecrets, LINUX_GPG_KEY_ID: '' };
    check(hasLinuxSigning(noGpgId) === false && resolveSigning(noGpgId, ['linux']).linux === 'unsigned',
      'Linux 缺 GPG key id 不算签名');
  }

  // 5. signingArgs 输出格式与 release-assets 参数一致
  {
    const args = signingArgs(resolveSigning(allSecrets, ['windows', 'linux', 'macos']));
    check(args.length === 4 && args[0] === '--signing-windows=signed' &&
      args[1] === '--signing-macos=signed' && args[2] === '--signing-macos-notarized=yes' &&
      args[3] === '--signing-linux=signed', 'signingArgs 生成四行 --flag=value 参数', args.join(' | '));
  }

  // 6. 与 release-assets 联动：无 secrets 时 --require-signed 必须被拒；全量 secrets 时放行
  {
    const input = join(base, 'input');
    write(input, 'windows/Zilt-1.0.1-x64-setup.exe', 'exe');
    write(input, 'linux-x64/zilt_1.0.1_amd64.deb', 'deb');
    write(input, 'macos/Zilt-1.0.1-universal.dmg', 'dmg');
    write(input, 'macos/Zilt-1.0.1-universal.pkg', 'pkg');
    check(JSON.stringify(detectPlatforms(input)) === JSON.stringify(['windows', 'linux', 'macos']),
      'detectPlatforms 识别三平台目录', JSON.stringify(detectPlatforms(input)));

    const s0 = resolveSigning({}, detectPlatforms(input));
    let rejected = null;
    try {
      stageRelease({ inputDir: input, outDir: join(base, 'out-unsigned'), version: '1.0.1', commit: 'abcdef12', signing: s0, requireSigned: true });
    } catch (err) { rejected = err; }
    check(rejected instanceof ReleaseAssetsError && rejected.code === 'NotFullySigned',
      '无 secrets 时 --require-signed 被拒', rejected?.code);

    const s1 = resolveSigning(allSecrets, detectPlatforms(input));
    const staged = stageRelease({ inputDir: input, outDir: join(base, 'out-signed'), version: '1.0.1', commit: 'abcdef12', signing: s1, requireSigned: true });
    check(staged.manifest.signing.fully_signed === true && staged.manifest.signing.macos_notarized === 'yes',
      '全量 secrets 时 --require-signed 通过且 manifest 记录 fully_signed', JSON.stringify(staged.manifest.signing));
  }

  // 7. 摘要 Markdown：未签名/已签名两种文案
  {
    const uns = renderSigningSummary({ signing: { windows: 'unsigned', macos: 'unsigned', macos_notarized: 'not_configured', linux: 'unsigned', fully_signed: false } });
    check(uns.includes('## 签名与公证状态') && uns.includes('`unsigned`') && uns.includes('未完成全部平台签名/公证'),
      '未签名摘要明确披露未签名', uns.slice(0, 160));
    const sig = renderSigningSummary({ signing: { windows: 'signed', macos: 'signed', macos_notarized: 'yes', linux: 'signed', fully_signed: true } });
    check(sig.includes('全部平台资产已完成签名与公证') && !sig.includes('未完成全部平台签名'), '已签名摘要声明完成签名与公证');
  }

  // 8. CLI：args 写文件 + json 输出（只传部分平台）
  {
    const input = join(base, 'cli-input');
    write(input, 'windows/a.exe', 'x');
    write(input, 'linux-x64/b.deb', 'y');
    const outFile = join(base, 'flags.txt');
    const r = runCli(['args', '--input', input, '--out', outFile], {
      WINDOWS_CERTIFICATE_BASE64: 'abc', WINDOWS_CERTIFICATE_PASSWORD: 'pw',
      MACOS_CERTIFICATE_P12: '', APPLE_ID: '', LINUX_GPG_PRIVATE_KEY: '', LINUX_GPG_KEY_ID: '',
    });
    const flags = readFileSync(outFile, 'utf8').trim().split(/\r?\n/);
    check(r.status === 0 && flags.includes('--signing-windows=signed') &&
      flags.includes('--signing-macos=not_configured') && flags.includes('--signing-linux=unsigned'),
      'CLI args 按平台目录写 flags', `${flags.join(' | ')} ${r.stderr}`);
    const j = runCli(['json', '--input', input], { WINDOWS_CERTIFICATE_BASE64: '' });
    const parsed = JSON.parse(j.stdout);
    check(j.status === 0 && parsed.signing.windows === 'unsigned' && parsed.signing.macos === 'not_configured',
      'CLI json 输出平台与签名状态', j.stdout.slice(0, 200));
  }

  // 9. CLI：summary 从 manifest 生成 Markdown 文件
  {
    const manifestPath = join(base, 'manifest.json');
    writeFileSync(manifestPath, JSON.stringify({
      signing: { windows: 'signed', macos: 'unsigned', macos_notarized: 'not_configured', linux: 'signed', fully_signed: false },
    }));
    const mdPath = join(base, 'signing.md');
    const r = runCli(['summary', '--manifest', manifestPath, '--out', mdPath]);
    const md = readFileSync(mdPath, 'utf8');
    check(r.status === 0 && md.includes('| Windows | `signed`（已签名） | — |') &&
      md.includes('| macOS | `unsigned`（未签名） | `not_configured`（未配置） |') &&
      md.includes('| Linux（deb / rpm） | `signed`（已签名） | — |'),
      'CLI summary 渲染平台表格', md);
  }
} finally {
  rmSync(base, { recursive: true, force: true });
}

if (failures.length > 0) {
  console.error(`\nrelease signing tests: ${failures.length} FAILED`);
  process.exit(1);
}
console.log('\nrelease signing tests: all passed');
