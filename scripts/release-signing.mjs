#!/usr/bin/env node
// v1.0.1-b：发布签名状态解析与签名摘要生成（零依赖；仅 Node 内建模块）。
//
// 背景：tag 发布作业按 secrets 是否配置决定 Windows Authenticode / macOS Developer ID +
// 公证 / Linux GPG（deb+rpm）能否执行。未配置凭据时必须如实标记 unsigned / not_configured，
// 不得伪称已签名；`--require-signed` 严格门禁在 release-assets.mjs 侧生效。
//
// 用法：
//   node scripts/release-signing.mjs args --input <release-input 目录> --out <flags 文件>
//        [--platforms windows,linux,macos]
//        按目录探测到的平台 + 环境变量解析签名状态，写出 release-assets.mjs 可用的 flag 行。
//   node scripts/release-signing.mjs summary --manifest <release-manifest.json> --out <markdown 文件>
//        从 manifest 生成「签名与公证状态」Markdown 段（追加到 GitHub Release 说明）。
//   node scripts/release-signing.mjs json --input <目录> [--platforms ...]
//        直接打印解析结果 JSON（本地/测试用）。
//
// 环境变量（与 workflows/ci.yml 的 secrets 映射一致）：
//   WINDOWS_CERTIFICATE_BASE64 + WINDOWS_CERTIFICATE_PASSWORD    → Windows Authenticode(signtool)
//   MACOS_CERTIFICATE_P12 + MACOS_CERTIFICATE_PASSWORD + ZILT_MACOS_IDENTITY → macOS Developer ID codesign
//   APPLE_ID + APPLE_APP_PASSWORD + APPLE_TEAM_ID               → Apple notarytool 公证
//   MACOS_MAS_APP_IDENTITY + MACOS_MAS_INSTALLER_IDENTITY       → MAS pkg 签名（不参与 DMG 平台状态判定）
//   LINUX_GPG_PRIVATE_KEY + LINUX_GPG_KEY_ID                    → Linux deb/rpm GPG 签名
import { existsSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';

export const PLATFORMS = ['windows', 'linux', 'macos'];
// 平台目录名前缀 → 平台名（与 release-assets.mjs 的 platformFromDir 保持一致）
const PLATFORM_DIR_PREFIXES = [
  ['windows', 'windows'],
  ['linux', 'linux'],
  ['macos', 'macos'],
];

function envStr(env, key) {
  const v = env?.[key];
  return typeof v === 'string' && v.trim() !== '' ? v.trim() : '';
}

export function hasWindowsSigning(env) {
  return envStr(env, 'WINDOWS_CERTIFICATE_BASE64') !== '' && envStr(env, 'WINDOWS_CERTIFICATE_PASSWORD') !== '';
}

export function hasMacosSigning(env) {
  return envStr(env, 'MACOS_CERTIFICATE_P12') !== ''
    && envStr(env, 'MACOS_CERTIFICATE_PASSWORD') !== ''
    && envStr(env, 'ZILT_MACOS_IDENTITY') !== '';
}

export function hasMacosNotarization(env) {
  return envStr(env, 'APPLE_ID') !== ''
    && envStr(env, 'APPLE_APP_PASSWORD') !== ''
    && envStr(env, 'APPLE_TEAM_ID') !== '';
}

export function hasLinuxSigning(env) {
  return envStr(env, 'LINUX_GPG_PRIVATE_KEY') !== '' && envStr(env, 'LINUX_GPG_KEY_ID') !== '';
}

/** 探测 release-input 下存在的平台目录（只看目录名，不枚举文件内容）。 */
export function detectPlatforms(inputDir) {
  const present = new Set();
  if (!inputDir || !existsSync(inputDir) || !statSync(inputDir).isDirectory()) return [];
  for (const entry of readdirSync(inputDir, { withFileTypes: true })) {
    if (!entry.isDirectory()) continue;
    const name = entry.name.toLowerCase();
    for (const [prefix, platform] of PLATFORM_DIR_PREFIXES) {
      if (name === prefix || name.startsWith(prefix)) { present.add(platform); break; }
    }
  }
  return PLATFORMS.filter((p) => present.has(p));
}

/**
 * 解析签名状态。platforms 为本次实际存在的平台；缺失平台一律 not_configured。
 * @returns {{windows: string, macos: string, macosNotarized: string, linux: string, fullySigned: boolean}}
 */
export function resolveSigning(env, platforms) {
  const present = new Set(platforms ?? []);
  let windows = 'not_configured';
  if (present.has('windows')) windows = hasWindowsSigning(env) ? 'signed' : 'unsigned';

  let macos = 'not_configured';
  let macosNotarized = 'not_configured';
  if (present.has('macos')) {
    const signed = hasMacosSigning(env);
    macos = signed ? 'signed' : 'unsigned';
    if (hasMacosNotarization(env)) macosNotarized = signed ? 'yes' : 'no';
  }

  let linux = 'not_configured';
  if (present.has('linux')) linux = hasLinuxSigning(env) ? 'signed' : 'unsigned';

  const fullySigned = [...present].every((p) => {
    if (p === 'windows') return windows === 'signed';
    if (p === 'macos') return macos === 'signed' && macosNotarized === 'yes';
    if (p === 'linux') return linux === 'signed';
    return false;
  }) && present.size > 0;
  return { windows, macos, macosNotarized, linux, fullySigned };
}

/** 生成 release-assets.mjs stage 的签名 flag 行（每行一个参数）。 */
export function signingArgs(signing) {
  // 一行一个 argv token（--flag=value 形式），shell 与 pwsh 都可按行直接 splat
  return [
    `--signing-windows=${signing.windows}`,
    `--signing-macos=${signing.macos}`,
    `--signing-macos-notarized=${signing.macosNotarized}`,
    `--signing-linux=${signing.linux}`,
  ];
}

function labelSigning(v) {
  if (v === 'signed') return '`signed`（已签名）';
  if (v === 'unsigned') return '`unsigned`（未签名）';
  return '`not_configured`（未配置）';
}

function labelNotarized(v) {
  if (v === 'yes') return '`yes`（已公证）';
  if (v === 'no') return '`no`（未公证）';
  return '`not_configured`（未配置）';
}

/** 由 manifest 生成签名状态 Markdown 段（追加到 GitHub Release 说明）。 */
export function renderSigningSummary(manifest) {
  const s = manifest?.signing ?? {};
  const lines = [];
  lines.push('## 签名与公证状态');
  lines.push('');
  lines.push('| 平台 | 签名 | 公证 |');
  lines.push('|---|---|---|');
  lines.push(`| Windows | ${labelSigning(s.windows)} | — |`);
  lines.push(`| macOS | ${labelSigning(s.macos)} | ${labelNotarized(s.macos_notarized)} |`);
  lines.push(`| Linux（deb / rpm） | ${labelSigning(s.linux)} | — |`);
  lines.push('');
  if (s.fully_signed === true) {
    lines.push('全部平台资产已完成签名与公证；清单与 `SHA256SUMS.txt` 由 CI 生成，可用 `node scripts/release-assets.mjs verify` 复验完整性。');
  } else {
    lines.push('**注意：本次发布未完成全部平台签名/公证**——未配置凭据的平台产物为未签名构建；');
    lines.push('Windows 未签名附件在首次运行可能触发 SmartScreen 提示，macOS 未公证 DMG 需在系统设置中手动放行。');
    lines.push('完成凭据配置后将在后续补丁版本补齐签名/公证。清单与 `SHA256SUMS.txt` 由 CI 生成，可用 `node scripts/release-assets.mjs verify` 复验完整性。');
  }
  return `${lines.join('\n')}\n`;
}

function parseFlags(argv) {
  const flags = {};
  const positional = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) { positional.push(a); continue; }
    const eq = a.indexOf('=');
    if (eq >= 0) { flags[a.slice(2, eq)] = a.slice(eq + 1); continue; }
    const key = a.slice(2);
    if (i + 1 >= argv.length) throw new Error(`missing value for --${key}`);
    flags[key] = argv[++i];
  }
  return { flags, positional };
}

function main() {
  const { flags, positional } = parseFlags(process.argv.slice(2));
  const command = positional[0];
  const platformOverride = flags.platforms
    ? flags.platforms.split(',').map((s) => s.trim()).filter(Boolean)
    : null;
  if (command === 'args' || command === 'json') {
    const detected = platformOverride ?? detectPlatforms(flags.input);
    const unknown = detected.filter((p) => !PLATFORMS.includes(p));
    if (unknown.length > 0) throw new Error(`unknown platform: ${unknown.join(',')}`);
    const signing = resolveSigning(process.env, detected);
    if (command === 'json') {
      console.log(JSON.stringify({ platforms: detected, signing }, null, 2));
      return 0;
    }
    if (!flags.out) throw new Error('args requires --out');
    const content = `${signingArgs(signing).join('\n')}\n`;
    writeFileSync(flags.out, content, 'utf8');
    console.log(`release-signing: platforms=${detected.join(',') || '(none)'} ` +
      `windows=${signing.windows} macos=${signing.macos} notarized=${signing.macosNotarized} ` +
      `linux=${signing.linux} fully_signed=${signing.fullySigned}`);
    return 0;
  }
  if (command === 'summary') {
    if (!flags.manifest) throw new Error('summary requires --manifest');
    if (!existsSync(flags.manifest)) throw new Error(`manifest not found: ${flags.manifest}`);
    const manifest = JSON.parse(readFileSync(flags.manifest, 'utf8'));
    const md = renderSigningSummary(manifest);
    if (flags.out) {
      writeFileSync(flags.out, md, 'utf8');
      console.log(`release-signing: summary written -> ${flags.out}`);
    } else {
      process.stdout.write(md);
    }
    return 0;
  }
  console.error('usage: release-signing.mjs args --input <dir> --out <file> | summary --manifest <file> [--out <file>] | json --input <dir>');
  return 2;
}

if (process.argv[1] && basename(process.argv[1]) === 'release-signing.mjs') {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`release-signing: ${err.message}`);
    process.exitCode = 1;
  }
}
