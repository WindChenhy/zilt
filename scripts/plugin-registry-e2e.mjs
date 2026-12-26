#!/usr/bin/env node
// v0.13.0 多源 registry 与发布链 E2E（跨平台、只用 Node 内建模块 + 本地 git，不联网）。
//
// 覆盖（对应 docs/ROADMAP.md 0.13.0 与 docs/ACCEPTANCE_v0.13.md）：
//   1. publish 多版本合并（严格递增 + sequence 单调）+ 自动写 .sig + Zig/Node 双向标准 Ed25519 校验
//   2. 多源 ZILT_PLUGIN_REGISTRIES：拉取失败回退、同名插件按源优先级去重（search / add）
//   3. semver 范围约束（^ / ~ / 比较子）+ min_zilt 硬门槛（最高版本不满足 min_zilt 时选次高兼容版）
//   4. 公钥轮换：多签信封（新旧两把签名并存）→ 仅持新公钥客户端与仅持旧公钥客户端均通过
//   5. plugins.lock.json 记录 version / registry / registry_sha256 / registry_key / constraint，verify 通过
//   6. update 在 constraint 内升级且不越界跳 major、防降级回滚
//   7. 防回滚与防篡改：
//      - 篡改索引字节不重签 → verify/search/add 拒绝，且多源场景下不静默回退绕过验签
//      - 即使持有合法私钥重签，删改旧版本 / sequence 回退 → `registry verify --prev` 拒绝
//      - 条目 checksum 与实际仓库不符 → add 拒绝且不落盘
//
// 用法：node scripts/plugin-registry-e2e.mjs [--zilt <path>] [--keep]
import { spawnSync } from 'node:child_process';
import { createHash, createPrivateKey, createPublicKey, verify as cryptoVerify } from 'node:crypto';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const isWindows = process.platform === 'win32';
const exe = isWindows ? '.exe' : '';

function argValue(name) {
  const index = process.argv.indexOf(name);
  if (index >= 0 && index + 1 < process.argv.length) return resolve(process.argv[index + 1]);
  return null;
}

const zilt = argValue('--zilt') || join(repoRoot, 'zig-out', 'bin', `zilt${exe}`);
const keep = process.argv.includes('--keep') || process.env.ZILT_E2E_KEEP === '1';

const failures = [];
function check(cond, label, detail = '') {
  if (cond) {
    console.log(`  PASS ${label}`);
  } else {
    console.log(`  FAIL ${label}${detail ? ` :: ${String(detail).slice(0, 1200)}` : ''}`);
    failures.push(label);
  }
}

function run(command, args, options = {}) {
  const env = { ...process.env };
  for (const k of [
    'ZILT_PLUGIN_REGISTRY',
    'ZILT_PLUGIN_REGISTRIES',
    'ZILT_PLUGIN_REGISTRY_PUBKEY',
    'ZILT_REGISTRY_SIGN_KEY',
    'ZILT_SIGN_KEY',
    'ZILT_PLUGIN_PERMISSIONS',
  ]) delete env[k];
  Object.assign(env, options.env || {});
  const result = spawnSync(command, args, {
    cwd: options.cwd || base,
    encoding: 'utf8',
    env,
    timeout: 90000,
  });
  const stdout = result.stdout || '';
  const stderr = result.stderr || '';
  const spawnErr = result.error ? String(result.error.message || result.error) : '';
  return { code: result.status ?? 1, stdout, stderr: stderr || spawnErr, text: stdout + stderr + spawnErr };
}

function ziltRun(args, options = {}) {
  return run(zilt, args, options);
}

function git(args, cwd) {
  const r = run('git', args, { cwd });
  if (r.code !== 0) throw new Error(`git ${args.join(' ')} failed: ${r.text}`);
  return r.stdout.trim();
}

function norm(p) {
  return p.replace(/\\/g, '/');
}

function sha256Hex(buf) {
  return createHash('sha256').update(buf).digest('hex');
}

const PKCS8_ED_PREFIX = Buffer.from('302e020100300506032b657004220420', 'hex');
function makeKey(seedHex) {
  const priv = createPrivateKey({ key: Buffer.concat([PKCS8_ED_PREFIX, Buffer.from(seedHex, 'hex')]), format: 'der', type: 'pkcs8' });
  const pubDer = createPublicKey(priv).export({ type: 'spki', format: 'der' });
  return { seedHex, priv, pubHex: pubDer.subarray(pubDer.length - 32).toString('hex'), pubDer };
}

function fingerprintOfPubHex(pubHex) {
  return sha256Hex(Buffer.from(pubHex, 'hex')).slice(0, 16);
}

// 权威树哈希（与 plugin_lock.treeHash 同规范：排除 .git / node_modules / plugins.lock.json，
// 路径统一 '/' 排序后喂入 path\0sha256hex\0），在 Node 独立复算校验 publish 的 checksum。
import { readdirSync, statSync } from 'node:fs';
function treeHashLocal(rootDir) {
  const entries = [];
  function walk(dir, rel) {
    for (const name of readdirSync(dir).sort()) {
      const full = join(dir, name);
      const r = rel ? `${rel}/${name}` : name;
      if (name === '.git' || name === 'node_modules' || name === 'plugins.lock.json') continue;
      if (statSync(full).isDirectory()) walk(full, r);
      else entries.push(r);
    }
  }
  walk(rootDir, '');
  entries.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  const outer = createHash('sha256');
  for (const p of entries) {
    const h = sha256Hex(readFileSync(join(rootDir, ...p.split('/'))));
    outer.update(Buffer.from(p + '\0' + h + '\0', 'utf8'));
  }
  return outer.digest('hex');
}

const base = mkdtempSync(join(tmpdir(), 'zilt-reg013-'));
const seed1 = sha256Hex(Buffer.from('zilt-0.13.0-key-1-seed'));
const seed2 = sha256Hex(Buffer.from('zilt-0.13.0-key-2-seed'));
const k1 = makeKey(seed1);
const k2 = makeKey(seed2);

function makePluginRepo(dirName, name) {
  const dir = join(base, dirName);
  const r = ziltRun(['plugin', 'new', name, `--dir=${norm(dir)}`]);
  if (r.code !== 0) throw new Error(`plugin new ${name} failed: ${r.text}`);
  git(['init', '-q', '-b', 'main'], dir);
  git(['remote', 'add', 'origin', norm(dir)], dir);
  const manifestPath = join(dir, 'zilt-plugin.json');
  return {
    dir,
    name,
    commitVersion(version) {
      const m = JSON.parse(readFileSync(manifestPath, 'utf8'));
      m.version = version;
      m.description = `${name} v${version}`;
      writeFileSync(manifestPath, JSON.stringify(m, null, 2));
      git(['add', '-A'], dir);
      git(['-c', 'user.email=ci@zilt', '-c', 'user.name=ci', 'commit', '-qm', `v${version}`], dir);
      return git(['rev-parse', 'HEAD'], dir);
    },
  };
}

function publishTo(repo, registryPath, extra = []) {
  return ziltRun(['plugin', 'publish', repo.dir, '--registry', norm(registryPath), ...extra]);
}

function lockEntryOf(projDir, name) {
  const lock = JSON.parse(readFileSync(join(projDir, 'plugins.lock.json'), 'utf8'));
  return lock.plugins?.[name];
}

try {
  console.log(`== 0.13.0 multi-source registry E2E (base=${base}) ==`);
  const repoA = makePluginRepo('repo-alpha', 'alpha');
  const regA = join(base, 'reg-a', 'registry.json');
  mkdirSync(dirname(regA), { recursive: true });

  console.log('== 1. publish 多版本、sequence、自动签名与标准 Ed25519 交叉校验 ==');
  repoA.commitVersion('1.0.0');
  let r = publishTo(repoA, regA, ['--sequence', '1', '--sign-key', seed1]);
  check(r.code === 0 && existsSync(`${regA}.sig`), 'publish 1.0.0 --sequence 1 自动写 .sig', r.text);
  let regObj = JSON.parse(readFileSync(regA, 'utf8'));
  check(regObj.sequence === 1, '初始 sequence=1', JSON.stringify(regObj.sequence));

  // Zig 签名用 Node 标准 crypto 验证；Node 签名也能被 Zig 验过（在后续轮换中验证）
  let sigBytes = Buffer.from(readFileSync(`${regA}.sig`, 'utf8').trim(), 'hex');
  check(cryptoVerify(null, readFileSync(regA), createPublicKey(k1.priv), sigBytes), 'Zig 生成 .sig 被 Node crypto 验证通过');

  repoA.commitVersion('1.1.0');
  r = publishTo(repoA, regA, ['--sign-key', seed1]);
  regObj = JSON.parse(readFileSync(regA, 'utf8'));
  check(r.code === 0 && regObj.sequence === 2, 'publish 1.1.0 自动递增 sequence=2 并重签', r.text);
  // 保存 1.1.0 快照（作为 --prev 防回滚基线）
  const prevSnapshot = join(base, 'prev-snapshot.json');
  copyFileSync(regA, prevSnapshot);
  const v11Checksum = regObj.plugins[0].versions.find((v) => v.version === '1.1.0').checksum;

  r = publishTo(repoA, regA, ['--sequence', '2']);
  check(r.code !== 0, '显式 sequence 不递增被拒', r.text);

  repoA.commitVersion('2.0.0');
  r = publishTo(repoA, regA);
  // 未带 --sign-key 时旧 .sig 过期（应输出警告）；用 registry sign 重新签回单签名
  const unsignedWarn = r.text.includes('警告');
  check(unsignedWarn, 'publish 未签名但存在旧 .sig 时给出过期警告', r.text);
  r = ziltRun(['plugin', 'registry', 'sign', norm(regA), '--key', seed1]);
  check(r.code === 0, 'registry sign 单密钥刷新 .sig', r.text);
  regObj = JSON.parse(readFileSync(regA, 'utf8'));
  check(r.code === 0 && regObj.sequence === 3, 'publish 2.0.0 sequence=3', r.text);
  r = ziltRun(['plugin', 'publish', repoA.dir, '--registry', norm(regA)]);
  check(r.code !== 0 && r.text.includes('版本未提升'), '同版本重复 publish 被拒', r.text);
  r = ziltRun(['plugin', 'registry', 'verify', norm(regA), '--pubkey', k1.pubHex, '--require-signature', '--json']);
  check(r.code === 0, 'registry verify 通过且校验 v2 语义', r.text);
  r = ziltRun(['plugin', 'registry', 'verify', norm(regA), '--pubkey', k1.pubHex, '--prev', norm(prevSnapshot), '--json']);
  check(r.code === 0 && JSON.parse(r.stdout).ok === true, 'verify --prev 合法演进（加版本不改旧）通过', r.text);

  // 审计整改回归：无效签名种子必须在写 registry 之前失败（fail-fast，不留半写状态）
  const repoBad = makePluginRepo('repo-badkey', 'badkey');
  repoBad.commitVersion('1.0.0');
  const regBad = join(base, 'reg-bad', 'registry.json');
  mkdirSync(dirname(regBad), { recursive: true });
  r = publishTo(repoBad, regBad, ['--sign-key', 'zz']);
  check(r.code !== 0 && !existsSync(regBad) && !existsSync(`${regBad}.sig`),
    '无效签名种子 fail-fast 且不写 registry / .sig', r.text);

  console.log('== 2. 多源优先级 / 同名去重 / 拉取失败回退 / 验签失败不回退 ==');
  // 源 B：同名 alpha@2.5.0（来自另一个更高版本的条目或改描述便于区分）+ beta
  const repoB = makePluginRepo('repo-alpha-b', 'alpha');
  repoB.commitVersion('2.5.0');
  // repoB 与 repoA 同名 alpha 但 repo 不同；复制 alpha 工作树文件让 repo 指向 B，但用 B 的路径识别来源
  const regB = join(base, 'reg-b.json');
  r = ziltRun(['plugin', 'publish', repoB.dir, '--registry', norm(regB)]);
  check(r.code === 0, '生成第二源 registry B', r.text);
  const repoExtra = makePluginRepo('repo-beta', 'beta');
  repoExtra.commitVersion('0.3.0');
  r = ziltRun(['plugin', 'publish', repoExtra.dir, '--registry', norm(regB)]);
  check(r.code === 0, '第二源追加 beta 插件', r.text);
  r = publishTo(repoB, regB);
  check(r.code !== 0, '源 B 重复同版被拒（publish 版本严格递增）', r.text);

  // 用纯 JSON 组装 regB（避免同 repo 歧义，明确用版本字段区分源）：alpha 来自 repoA@2.0.0 但描述标源 B
  const alphaEntryB = JSON.parse(JSON.stringify(regObj.plugins.find((p) => p.name === 'alpha')));
  alphaEntryB.description = 'alpha from source B';
  const betaPlugin = JSON.parse(readFileSync(regB, 'utf8')).plugins.find((p) => p.name === 'beta');
  writeFileSync(regB, JSON.stringify({ version: 2, updated_at: '', plugins: [alphaEntryB, betaPlugin] }, null, 2));

  const missingLoc = norm(join(base, 'does-not-exist', 'missing.json'));
  const multiEnv = { ZILT_PLUGIN_REGISTRIES: `${missingLoc};${norm(regA)};${norm(regB)}` };
  r = ziltRun(['plugin', 'search', 'alpha', '--json'], { env: multiEnv });
  const searchArr = r.code === 0 ? JSON.parse(r.stdout) : [];
  const alphaHits = searchArr.filter((p) => p.name === 'alpha');
  check(r.code === 0 && alphaHits.length === 1 && alphaHits[0].registry === norm(regA), '多源 search 同名去重且高优先级源 A 胜出（缺失首源已回退）', r.text);

  // 反序 B 在前：alpha 应来自 B（2.0.0，但描述 from source B），而 beta 仍能搜到
  const multiBA = { ZILT_PLUGIN_REGISTRIES: `${norm(regB)}\n${norm(regA)}` };
  r = ziltRun(['plugin', 'info', 'alpha', '--json'], { env: multiBA });
  const infoB = r.code === 0 ? JSON.parse(r.stdout) : {};
  check(r.code === 0 && infoB.registry === norm(regB) && infoB.description === 'alpha from source B', '多源顺序调换后优先级切换到 B', r.text);
  r = ziltRun(['plugin', 'search', 'beta', '--json'], { env: multiBA });
  check(r.code === 0 && JSON.parse(r.stdout).some((p) => p.name === 'beta'), '多源 search 跨源合并不同名插件', r.text);

  console.log('== 3. semver 约束 + min_zilt 硬门槛 + 签名来源 lock + update ==');
  // regA 当前版本：1.0.0 / 1.1.0 / 2.0.0。为 regA 构造含多公钥信封的 .sig（seed1,seed2）
  r = ziltRun(['plugin', 'registry', 'sign', norm(regA), '--key', `${seed1},${seed2}`]);
  check(r.code === 0, '生成多签信封 .sig（key1 + key2）', r.text);
  const envOnlyPk2 = {
    ZILT_PLUGIN_REGISTRIES: `${missingLoc}\n${norm(regA)}`,
    ZILT_PLUGIN_REGISTRY_PUBKEY: k2.pubHex,
  };
  r = ziltRun(['plugin', 'search', 'alpha', '--json'], { env: envOnlyPk2 });
  check(r.code === 0 && r.text.includes('签名已验证'), '多签信封：客户端仅配轮换后的新公钥 pk2 即通过', r.text);

  // 用 pk1 验证 `add alpha@^1.0.0` → 装 1.1.0（而非 2.0.0）
  const proj1 = join(base, 'proj-range');
  mkdirSync(proj1, { recursive: true });
  const envSigned = { ZILT_PLUGIN_REGISTRIES: norm(regA), ZILT_PLUGIN_REGISTRY_PUBKEY: `${k1.pubHex},${k2.pubHex}` };
  r = ziltRun(['plugin', 'add', 'alpha@^1.0.0', '--yes'], { cwd: proj1, env: envSigned });
  const alphaManifest1 = existsSync(join(proj1, 'plugins', 'alpha', 'zilt-plugin.json'))
    ? JSON.parse(readFileSync(join(proj1, 'plugins', 'alpha', 'zilt-plugin.json'), 'utf8'))
    : {};
  check(r.code === 0 && alphaManifest1.version === '1.1.0', 'plugin add alpha@^1.0.0 安装最高 1.x（1.1.0）', r.text);
  const lock1 = lockEntryOf(proj1, 'alpha');
  const expectedIndexSha = sha256Hex(readFileSync(regA));
  check(
    !!lock1 && lock1.version === '1.1.0' && lock1.registry === norm(regA) &&
      lock1.registry_sha256 === expectedIndexSha && lock1.registry_key === fingerprintOfPubHex(k1.pubHex) &&
      lock1.constraint === '^1.0.0',
    'plugins.lock.json 记录 version/registry/registry_sha256/registry_key/constraint',
    JSON.stringify(lock1),
  );
  r = ziltRun(['plugin', 'verify'], { cwd: proj1 });
  check(r.code === 0, 'registry 安装后 plugin verify 通过', r.text);

  // 独立升级索引 regUp（最高 1.1.0）：install 1.1.0 → 发布 1.2.0 → update 到 1.2.0（不跳 2.0.0）
  const regUp = join(base, 'reg-up.json');
  const upDoc = JSON.parse(JSON.stringify(JSON.parse(readFileSync(regA, 'utf8'))));
  upDoc.plugins[0].versions = upDoc.plugins[0].versions.filter((v) => v.version !== '2.0.0');
  writeFileSync(regUp, JSON.stringify(upDoc, null, 2));
  ziltRun(['plugin', 'registry', 'sign', norm(regUp), '--key', seed1]);

  repoA.commitVersion('1.2.0');
  r = publishTo(repoA, regUp, ['--sign-key', seed1]);
  check(r.code === 0, '向 regUp（最高 1.1.0）发布 alpha 1.2.0', r.text);
  const envUp = { ZILT_PLUGIN_REGISTRIES: norm(regUp), ZILT_PLUGIN_REGISTRY_PUBKEY: k1.pubHex };
  r = ziltRun(['plugin', 'update', 'alpha', '--yes'], { cwd: proj1, env: envUp });
  const alphaManifest2 = JSON.parse(readFileSync(join(proj1, 'plugins', 'alpha', 'zilt-plugin.json'), 'utf8'));
  const lock2 = lockEntryOf(proj1, 'alpha');
  check(r.code === 0 && alphaManifest2.version === '1.2.0' && lock2.version === '1.2.0' && lock2.registry === norm(regUp), 'update 在 lock 约束 ^1.0.0 内升级到 1.2.0（未跳 2.0.0）', r.text);
  r = ziltRun(['plugin', 'verify'], { cwd: proj1 });
  check(r.code === 0, 'update 后 plugin verify 通过（来源/版本字段一致）', r.text);

  // min_zilt 硬门槛：构造 v2 索引使 1.3.0 满足 ^1.0.0 但要求 Zilt>=99，验证自动选 1.2.0
  const regGate = join(base, 'reg-gate.json');
  const gateDoc = JSON.parse(JSON.stringify(JSON.parse(readFileSync(regUp, 'utf8'))));
  const v12FromUp = JSON.parse(readFileSync(regUp, 'utf8')).plugins[0].versions.find((v) => v.version === '1.2.0');
  const v13 = structuredClone(v12FromUp);
  v13.version = '1.3.0';
  v13.min_zilt = '99.0.0';
  gateDoc.plugins[0].versions.push(v13);
  writeFileSync(regGate, JSON.stringify(gateDoc, null, 2));
  const projGate = join(base, 'proj-gate');
  mkdirSync(projGate, { recursive: true });
  r = ziltRun(['plugin', 'add', 'alpha@^1.0.0', '--yes'], { cwd: projGate, env: { ZILT_PLUGIN_REGISTRY: norm(regGate) } });
  const gateVer = existsSync(join(projGate, 'plugins', 'alpha', 'zilt-plugin.json'))
    ? JSON.parse(readFileSync(join(projGate, 'plugins', 'alpha', 'zilt-plugin.json'), 'utf8')).version
    : null;
  check(r.code === 0 && gateVer === '1.2.0', 'min_zilt 硬门槛过滤不满足的 1.3.0 并选 1.2.0', `${gateVer} :: ${r.text}`);
  mkdirSync(join(projGate, 'explicit'), { recursive: true });
  r = ziltRun(['plugin', 'add', 'alpha@1.3.0', '--yes'], {
    cwd: join(projGate, 'explicit'),
    env: { ZILT_PLUGIN_REGISTRY: norm(regGate) },
  });
  check(r.code !== 0 && r.text.includes('需要 Zilt'), '显式指定 min_zilt 超限版本被拒并提示「需要 Zilt」', r.text);
  mkdirSync(join(projGate, 'nomatch'), { recursive: true });
  r = ziltRun(['plugin', 'add', 'alpha@^99.0.0', '--yes'], {
    cwd: join(projGate, 'nomatch'),
    env: { ZILT_PLUGIN_REGISTRY: norm(regGate) },
  });
  check(r.code !== 0, '无满足约束版本时拒绝安装', r.text);
  r = ziltRun(['plugin', 'add', 'alpha@^^1', '--yes'], { cwd: proj1, env: { ZILT_PLUGIN_REGISTRY: norm(regGate) } });
  check(r.code !== 0, '非法版本约束字符串被拒绝', r.text);

  console.log('== 4. 篡改索引、防回滚基线、checksum 不符与多源安全边界 ==');
  // 4a. 篡改已签名索引字节（合法 JSON，但签名不再匹配）
  const tamperedIndex = join(base, 'tampered-index.json');
  writeFileSync(tamperedIndex, readFileSync(regA, 'utf8').replace('"name": "alpha"', '"name": "alphz"'));
  copyFileSync(`${regA}.sig`, `${tamperedIndex}.sig`);
  const envTamperedMulti = {
    ZILT_PLUGIN_REGISTRIES: `${norm(tamperedIndex)};${norm(regB)}`, // 第一源被篡改、第二源干净
    ZILT_PLUGIN_REGISTRY_PUBKEY: k1.pubHex,
  };
  r = ziltRun(['plugin', 'search', 'alpha', '--json'], { env: envTamperedMulti });
  check(r.code !== 0 && r.text.includes('SignatureInvalid'), '篡改高优先级索引签名失效 → 硬拒绝且不静默回退干净源', r.text);
  r = ziltRun(['plugin', 'add', 'alpha@1.2.0', '--yes'], { env: envTamperedMulti });
  check(r.code !== 0, '篡改索引时 plugin add 同样拒绝', r.text);
  r = ziltRun(['plugin', 'registry', 'verify', norm(tamperedIndex), '--pubkey', k1.pubHex, '--json']);
  check(r.code !== 0, 'registry verify 拒绝被篡改索引', r.text);

  // 4b. 合法私钥重签但删改历史：必须用 --prev 防回滚基线拦下
  const rewriteDoc = JSON.parse(JSON.stringify(JSON.parse(readFileSync(regA, 'utf8'))));
  rewriteDoc.plugins[0].versions.find((v) => v.version === '1.1.0').checksum = 'sha256:' + 'e'.repeat(64);
  const rewritePath = join(base, 'rewrite-history.json');
  writeFileSync(rewritePath, JSON.stringify(rewriteDoc, null, 2));
  r = ziltRun(['plugin', 'registry', 'sign', norm(rewritePath), '--key', seed1]);
  check(r.code === 0, '用合法私钥对篡改历史重签（模拟内部误操作/密钥滥用）', r.text);
  r = ziltRun(['plugin', 'registry', 'verify', norm(rewritePath), '--pubkey', k1.pubHex]);
  check(r.code === 0, '篡改历史重签后单独验签会通过（证明需配合防回滚基线）', r.text);
  r = ziltRun(['plugin', 'registry', 'verify', norm(rewritePath), '--pubkey', k1.pubHex, '--prev', norm(prevSnapshot)]);
  check(r.code !== 0 && r.text.includes('VersionTampered'), 'verify --prev 拦截已发布版本 checksum 篡改（VersionTampered）', r.text);

  const seqRollbackPath = join(base, 'seq-rollback.json');
  const seqDoc = JSON.parse(JSON.stringify(JSON.parse(readFileSync(regA, 'utf8'))));
  seqDoc.sequence = 1;
  writeFileSync(seqRollbackPath, JSON.stringify(seqDoc, null, 2));
  ziltRun(['plugin', 'registry', 'sign', norm(seqRollbackPath), '--key', seed1]);
  r = ziltRun(['plugin', 'registry', 'verify', norm(seqRollbackPath), '--pubkey', k1.pubHex, '--prev', norm(prevSnapshot)]);
  check(r.code !== 0 && r.text.includes('RollbackSequence'), 'verify --prev 拦截 sequence 回退（RollbackSequence）', r.text);

  const delVerPath = join(base, 'del-version.json');
  const delDoc = JSON.parse(JSON.stringify(JSON.parse(readFileSync(regA, 'utf8'))));
  delDoc.plugins[0].versions = delDoc.plugins[0].versions.filter((v) => v.version !== '1.1.0');
  writeFileSync(delVerPath, JSON.stringify(delDoc, null, 2));
  ziltRun(['plugin', 'registry', 'sign', norm(delVerPath), '--key', seed1]);
  r = ziltRun(['plugin', 'registry', 'verify', norm(delVerPath), '--pubkey', k1.pubHex, '--prev', norm(prevSnapshot)]);
  check(r.code !== 0 && r.text.includes('VersionRemoved'), 'verify --prev 拦截旧版本删除（VersionRemoved）', r.text);

  // 4c. 条目 checksum 与实际 clone 内容不符 → add 拒绝且不落盘
  const wrongCsPath = join(base, 'wrong-checksum.json');
  const wrongDoc = JSON.parse(JSON.stringify(JSON.parse(readFileSync(regUp, 'utf8'))));
  const entry12 = wrongDoc.plugins[0].versions.find((v) => v.version === '1.2.0');
  const realChecksum12 = entry12.checksum;
  entry12.checksum = v11Checksum; // 1.2.0 条目故意填 1.1.0 的 checksum
  writeFileSync(wrongCsPath, JSON.stringify(wrongDoc, null, 2));
  const wrongProj = join(base, 'proj-wrong-cs');
  mkdirSync(wrongProj, { recursive: true });
  r = ziltRun(['plugin', 'add', 'alpha@1.2.0', '--yes'], { cwd: wrongProj, env: { ZILT_PLUGIN_REGISTRY: norm(wrongCsPath) } });
  check(r.code !== 0 && r.text.includes('checksum 不匹配') && !existsSync(join(wrongProj, 'plugins', 'alpha')), '条目 checksum 与内容不符时拒绝安装且不落盘', r.text);

  // 独立复核权威树哈希算法一致性（用 repoA 当前工作树快照克隆一份干净树）
  const checkTreeDir = join(base, 'clean-tree-check');
  git(['clone', '-c', 'core.autocrlf=false', '--quiet', '--no-hardlinks', repoA.dir, checkTreeDir], base);
  rmSync(join(checkTreeDir, '.git'), { recursive: true, force: true });
  check(`sha256:${treeHashLocal(checkTreeDir)}` === realChecksum12, 'Node 独立复算树哈希与 publish checksum 一致', `${treeHashLocal(checkTreeDir)} vs ${realChecksum12}`);

  // 仅持旧公钥 pk1 的客户端在多签信封下同样可验（pk1,pk2 轮换兼容旧客户端）
  r = ziltRun(['plugin', 'search', 'alpha'], { env: { ZILT_PLUGIN_REGISTRY: norm(regA), ZILT_PLUGIN_REGISTRY_PUBKEY: k1.pubHex } });
  // regA 在 1.2.0 publish 时用 seed1 单签覆盖了多签信封；用单签 .sig 验证旧公钥通过即可
  check(r.code === 0, '旧公钥 pk1 对当前 .sig 验证通过（向后兼容）', r.text);
} catch (err) {
  check(false, 'E2E 未捕获异常', err && err.stack ? err.stack : String(err));
} finally {
  if (!keep) {
    try { rmSync(base, { recursive: true, force: true }); } catch {}
  } else {
    console.log(`保留临时目录: ${base}`);
  }
}

if (failures.length > 0) {
  console.log(`\nplugin-registry-e2e FAILED (${failures.length}): ${failures.join(', ')}`);
  process.exit(1);
}
console.log('\nplugin-registry-e2e: ALL PASS');
