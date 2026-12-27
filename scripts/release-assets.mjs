#!/usr/bin/env node
// v1.0.1-a：发布产物清单与校验（跨平台、零依赖；仅 Node 内建模块）。
//
// 用法：
//   node scripts/release-assets.mjs stage --input <目录> --out <目录> --version <semver> --commit <sha>
//        [--tag <vX.Y.Z>] [--generated-at <ISO>] [--require-platforms windows,linux,macos]
//        [--signing-windows signed|unsigned|not_configured]
//        [--signing-macos signed|unsigned|not_configured]
//        [--signing-macos-notarized yes|no|not_configured]
//        [--signing-linux signed|unsigned|not_configured]
//        [--require-signed]
//   node scripts/release-assets.mjs verify --out <目录>
//
// 输入布局：<input>/<platform-dir>/...，platform-dir 为 windows / linux-x64 / linux-arm64 / macos。
// 支持扩展名：.exe .zip .deb .rpm .AppImage .squashfs .dmg .pkg（其余文件忽略，如 flatpak/spec/aur 元数据）。
// 输出：平铺的规范命名资产副本 + SHA256SUMS.txt + release-manifest.json。
import { createHash } from 'node:crypto';
import {
  closeSync, copyFileSync, existsSync, mkdirSync, openSync, readFileSync, readdirSync, readSync, statSync, writeFileSync,
} from 'node:fs';
import { basename, join, resolve } from 'node:path';

const SCHEMA = 1;
const HASH_BUF = Buffer.alloc(1024 * 1024);

const EXT_KIND = new Map([
  ['.exe', 'installer'],
  ['.zip', 'archive'],
  ['.deb', 'package'],
  ['.rpm', 'package'],
  ['.appimage', 'appimage'],
  ['.squashfs', 'squashfs'],
  ['.dmg', 'dmg'],
  ['.pkg', 'pkg'],
]);

const SIGNING_STATES = new Set(['signed', 'unsigned', 'not_configured']);
const NOTARIZED_STATES = new Set(['yes', 'no', 'not_configured']);
const VERSION_RE = /^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$/;
const COMMIT_RE = /^[0-9a-fA-F]{7,64}$/;

export class ReleaseAssetsError extends Error {
  constructor(code, message) {
    super(message);
    this.name = 'ReleaseAssetsError';
    this.code = code;
  }
}

function fail(code, message) {
  throw new ReleaseAssetsError(code, message);
}

/** 流式计算文件 SHA-256（hex）。 */
export function sha256File(file) {
  const hash = createHash('sha256');
  const fd = openSync(file, 'r');
  try {
    for (;;) {
      const n = readSync(fd, HASH_BUF, 0, HASH_BUF.length, null);
      if (n <= 0) break;
      hash.update(HASH_BUF.subarray(0, n));
    }
  } finally {
    closeSync(fd);
  }
  return hash.digest('hex');
}

function platformFromDir(name) {
  const d = String(name).toLowerCase();
  const arch = d.includes('arm64') ? 'arm64' : (d.includes('x64') ? 'x64' : null);
  if (d === 'windows' || d.startsWith('windows-')) return { platform: 'windows', arch: arch ?? 'x64' };
  if (d === 'linux' || d.startsWith('linux-') || d.startsWith('linux')) return { platform: 'linux', arch: arch ?? 'x64' };
  if (d === 'macos' || d.startsWith('macos')) return { platform: 'macos', arch: arch ?? 'universal' };
  return null;
}

/** 规范发布文件名（避免 CI 原始产物名缺版本号或跨平台重名）。 */
export function canonicalName(platform, arch, extLower, version, sourceName) {
  if (platform === 'windows') {
    if (extLower === '.exe') {
      return /setup/i.test(sourceName)
        ? `Zilt-${version}-${arch}-setup.exe`
        : `Zilt-${version}-${arch}.exe`;
    }
    return `Zilt-${version}-${arch}${extLower}`;
  }
  if (platform === 'macos') return `Zilt-${version}-${arch}${extLower}`;
  const ext = extLower === '.appimage' ? '.AppImage' : extLower;
  return `Zilt-${version}-${arch}${ext}`;
}

/** 递归收集受支持的发布文件（跳过符号链接与元数据文件）。 */
function collectAssets(inputDir, version) {
  if (!existsSync(inputDir) || !statSync(inputDir).isDirectory()) {
    fail('InputMissing', `input directory not found: ${inputDir}`);
  }
  const assets = [];
  const byName = new Map();
  const walk = (dir, platform, arch) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      if (entry.isSymbolicLink()) continue;
      const full = join(dir, entry.name);
      if (entry.isDirectory()) {
        walk(full, platform, arch);
        continue;
      }
      const extLower = entry.name.slice(entry.name.lastIndexOf('.')).toLowerCase();
      if (entry.name.lastIndexOf('.') <= 0 || !EXT_KIND.has(extLower)) continue;
      const name = canonicalName(platform, arch, extLower, version, entry.name);
      if (byName.has(name)) {
        fail('DuplicateAssetName', `duplicate release asset name "${name}": ${byName.get(name)} vs ${full}`);
      }
      const kind = EXT_KIND.get(extLower);
      const asset = { name, platform, arch, kind, source: full };
      byName.set(name, full);
      assets.push(asset);
    }
  };
  for (const entry of readdirSync(inputDir, { withFileTypes: true })) {
    if (entry.isSymbolicLink()) continue;
    const full = join(inputDir, entry.name);
    if (!entry.isDirectory()) fail('UnexpectedInputFile', `unexpected file at input root (expected platform directories): ${full}`);
    const info = platformFromDir(entry.name);
    if (!info) fail('UnknownPlatform', `unknown platform directory "${entry.name}" (expected windows / linux-x64 / linux-arm64 / macos)`);
    walk(full, info.platform, info.arch);
  }
  if (assets.length === 0) fail('NoAssets', `no supported release assets found under ${inputDir}`);
  assets.sort((a, b) => a.name.localeCompare(b.name, 'en'));
  return assets;
}

export function renderChecksums(assets) {
  return assets.map((a) => `${a.sha256}  ${a.name}\n`).join('');
}

function normSigning(value, allowed, fallback) {
  if (value === undefined || value === null || value === '') return fallback;
  if (!allowed.has(value)) fail('InvalidSigning', `invalid signing state "${value}" (allowed: ${[...allowed].join(' | ')})`);
  return value;
}

/**
 * 收集、规范化、复制发布资产并生成 SHA256SUMS.txt + release-manifest.json。
 * @param {object} opts { inputDir, outDir, version, commit, tag?, generatedAt?, requirePlatforms?, signing?, requireSigned? }
 */
export function stageRelease(opts) {
  const {
    inputDir, outDir, version, commit, tag, generatedAt,
    requirePlatforms = [], signing = {}, requireSigned = false,
  } = opts ?? {};
  if (!inputDir || !outDir) fail('MissingArgument', 'input and out directories are required');
  if (typeof version !== 'string' || !VERSION_RE.test(version)) fail('InvalidVersion', `invalid version: ${String(version)}`);
  if (typeof commit !== 'string' || !COMMIT_RE.test(commit)) fail('InvalidCommit', `invalid commit: ${String(commit)}`);
  const releaseTag = tag && tag.length > 0 ? String(tag) : `v${version}`;
  const iso = generatedAt && generatedAt.length > 0 ? String(generatedAt) : new Date().toISOString();
  const signingInfo = {
    windows: normSigning(signing.windows, SIGNING_STATES, 'not_configured'),
    macos: normSigning(signing.macos, SIGNING_STATES, 'not_configured'),
    macos_notarized: normSigning(signing.macosNotarized ?? signing.macos_notarized, NOTARIZED_STATES, 'not_configured'),
    linux: normSigning(signing.linux, SIGNING_STATES, 'not_configured'),
  };
  const assets = collectAssets(inputDir, version);
  const presentPlatforms = new Set(assets.map((a) => a.platform));
  for (const p of requirePlatforms) {
    if (!['windows', 'linux', 'macos'].includes(p)) fail('InvalidPlatform', `invalid required platform: ${p}`);
    if (!presentPlatforms.has(p)) fail('MissingPlatform', `required platform has no release asset: ${p}`);
  }
  const fullySigned = [...presentPlatforms].every((p) => (
    signingInfo[p] === 'signed' && (p !== 'macos' || signingInfo.macos_notarized === 'yes')
  ));
  if (requireSigned && !fullySigned) {
    fail('NotFullySigned', `--require-signed set but signing is incomplete: windows=${signingInfo.windows} macos=${signingInfo.macos} notarized=${signingInfo.macos_notarized} linux=${signingInfo.linux}`);
  }

  const outAbs = resolve(outDir);
  mkdirSync(outAbs, { recursive: true });
  const records = [];
  for (const a of assets) {
    const dst = join(outAbs, a.name);
    const st = statSync(a.source);
    if (st.size <= 0) fail('EmptyAsset', `asset is empty: ${a.source}`);
    copyFileSync(a.source, dst);
    records.push({
      name: a.name,
      platform: a.platform,
      arch: a.arch,
      kind: a.kind,
      size: st.size,
      sha256: sha256File(dst),
    });
  }
  const checksums = renderChecksums(records);
  const manifest = {
    schema: SCHEMA,
    version,
    tag: releaseTag,
    commit,
    generated_at: iso,
    checksums: 'SHA256SUMS.txt',
    signing: { ...signingInfo, fully_signed: fullySigned },
    assets: records,
  };
  const checksumsPath = join(outAbs, 'SHA256SUMS.txt');
  const manifestPath = join(outAbs, 'release-manifest.json');
  writeFileSync(checksumsPath, checksums, 'utf8');
  writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
  return { outDir: outAbs, manifest, checksumsPath, manifestPath };
}

/** 校验已生成的发布目录：资产存在、大小/SHA-256 与 manifest / SHA256SUMS.txt 一致。 */
export function verifyRelease(outDir) {
  const errors = [];
  const outAbs = resolve(outDir);
  const manifestPath = join(outAbs, 'release-manifest.json');
  const checksumsPath = join(outAbs, 'SHA256SUMS.txt');
  const finish = (manifest) => ({ ok: errors.length === 0, errors, manifest: manifest ?? null });
  if (!existsSync(manifestPath)) {
    errors.push(`missing manifest: ${manifestPath}`);
    return finish(null);
  }
  let manifest;
  try {
    manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
  } catch (err) {
    errors.push(`invalid manifest JSON: ${err.message}`);
    return finish(null);
  }
  if (manifest.schema !== SCHEMA) errors.push(`unsupported manifest schema: ${String(manifest.schema)}`);
  if (!Array.isArray(manifest.assets) || manifest.assets.length === 0) {
    errors.push('manifest has no assets');
    return finish(manifest);
  }
  const sums = new Map();
  if (!existsSync(checksumsPath)) {
    errors.push(`missing checksums file: ${checksumsPath}`);
  } else {
    for (const [idx, line] of readFileSync(checksumsPath, 'utf8').split('\n').entries()) {
      if (line === '') continue;
      const m = /^([0-9a-f]{64})  (.+)$/.exec(line);
      if (!m) {
        errors.push(`checksums line ${idx + 1} is malformed`);
        continue;
      }
      if (sums.has(m[2])) errors.push(`duplicate checksums entry: ${m[2]}`);
      sums.set(m[2], m[1]);
    }
  }
  const manifestNames = new Set();
  for (const asset of manifest.assets) {
    if (!asset || typeof asset.name !== 'string' || !/^[A-Za-z0-9._+-]+$/.test(asset.name)) {
      errors.push(`invalid manifest asset name: ${JSON.stringify(asset?.name)}`);
      continue;
    }
    manifestNames.add(asset.name);
    const file = join(outAbs, asset.name);
    if (!existsSync(file)) {
      errors.push(`missing asset file: ${asset.name}`);
      continue;
    }
    const st = statSync(file);
    if (st.size !== asset.size) errors.push(`size mismatch: ${asset.name} (manifest ${asset.size}, actual ${st.size})`);
    const sha = sha256File(file);
    if (sha !== asset.sha256) errors.push(`sha256 mismatch: ${asset.name} (manifest ${asset.sha256}, actual ${sha})`);
    if (sums.size > 0) {
      if (!sums.has(asset.name)) errors.push(`checksums missing entry: ${asset.name}`);
      else if (sums.get(asset.name) !== asset.sha256) errors.push(`checksums sha256 mismatch: ${asset.name}`);
    }
  }
  for (const name of sums.keys()) {
    if (!manifestNames.has(name)) errors.push(`checksums has unknown entry: ${name}`);
  }
  return finish(manifest);
}

function parseFlags(argv) {
  const flags = {};
  const positional = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) {
      positional.push(a);
      continue;
    }
    const eq = a.indexOf('=');
    if (eq >= 0) {
      flags[a.slice(2, eq)] = a.slice(eq + 1);
      continue;
    }
    const key = a.slice(2);
    if (key === 'require-signed') {
      flags[key] = 'true';
      continue;
    }
    if (i + 1 >= argv.length) fail('MissingValue', `missing value for --${key}`);
    flags[key] = argv[++i];
  }
  return { flags, positional };
}

function usage() {
  return [
    '用法：',
    '  node scripts/release-assets.mjs stage --input <目录> --out <目录> --version <semver> --commit <sha> [选项]',
    '  node scripts/release-assets.mjs verify --out <目录>',
    'stage 选项：--tag <vX.Y.Z> --generated-at <ISO> --require-platforms windows,linux,macos',
    '  --signing-windows signed|unsigned|not_configured --signing-macos signed|unsigned|not_configured',
    '  --signing-macos-notarized yes|no|not_configured --signing-linux signed|unsigned|not_configured --require-signed',
  ].join('\n');
}

function main() {
  const { flags, positional } = parseFlags(process.argv.slice(2));
  const command = positional[0];
  if (command === 'stage') {
    const requirePlatforms = (flags['require-platforms'] ?? '').split(',').map((s) => s.trim()).filter(Boolean);
    const result = stageRelease({
      inputDir: flags.input,
      outDir: flags.out,
      version: flags.version,
      commit: flags.commit,
      tag: flags.tag,
      generatedAt: flags['generated-at'],
      requirePlatforms,
      signing: {
        windows: flags['signing-windows'],
        macos: flags['signing-macos'],
        macosNotarized: flags['signing-macos-notarized'],
        linux: flags['signing-linux'],
      },
      requireSigned: flags['require-signed'] === 'true',
    });
    const m = result.manifest;
    console.log(`release-assets: staged ${m.assets.length} assets -> ${result.outDir}`);
    console.log(`  version=${m.version} tag=${m.tag} commit=${m.commit.slice(0, 12)}`);
    console.log(`  signing: windows=${m.signing.windows} macos=${m.signing.macos} macos_notarized=${m.signing.macos_notarized} linux=${m.signing.linux} fully_signed=${m.signing.fully_signed}`);
    for (const a of m.assets) console.log(`  ${a.name}  ${a.size}B  ${a.sha256}`);
    return 0;
  }
  if (command === 'verify') {
    const result = verifyRelease(flags.out);
    if (result.ok) {
      console.log(`release-assets: verify OK (${result.manifest.assets.length} assets, ${flags.out})`);
      return 0;
    }
    console.error('release-assets: verify FAILED');
    for (const err of result.errors) console.error(`  - ${err}`);
    return 1;
  }
  console.error(usage());
  return 2;
}

if (process.argv[1] && basename(process.argv[1]) === 'release-assets.mjs') {
  try {
    process.exitCode = main();
  } catch (err) {
    console.error(`release-assets: ${err.code ? `[${err.code}] ` : ''}${err.message}`);
    process.exitCode = 1;
  }
}
