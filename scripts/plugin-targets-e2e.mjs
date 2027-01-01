#!/usr/bin/env node
// registry v2 按平台预编译 targets 分发端到端测试（离线、零外部依赖）：
//   publish --target → registry verify / info → 权限确认负向 → plugin add 预编译安装 → verify/test
//   → 1.0.1 版本递增合并 publish → plugin update 升级
//   → 负向：sha256 篡改拒绝 / Zip Slip 拒绝 / --target 不匹配回退
//   → 兼容性：不带 --target 的 publish 不输出 targets 键、走原 git 安装且 lock 不含新字段。
import { mkdtempSync, mkdirSync, rmSync, readFileSync, writeFileSync, existsSync, cpSync } from 'node:fs';
import { join, dirname, basename } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..');
const isWin = process.platform === 'win32';
const exe = isWin ? '.exe' : '';
const ziltBin = join(repoRoot, 'zig-out', 'bin', `zilt${exe}`);
const vaultBinSrc = join(repoRoot, 'zig-out', 'plugins', 'official', 'vault', 'bin', `vault${exe}`);

if (!existsSync(ziltBin) || !existsSync(vaultBinSrc)) {
  console.error('缺少构建产物（先运行 zig build）：', { ziltBin, vaultBinSrc });
  process.exit(1);
}

const triple = `${process.platform === 'win32' ? 'windows' : process.platform === 'darwin' ? 'macos' : 'linux'}-${process.arch === 'x64' ? 'x64' : process.arch === 'arm64' ? 'arm64' : process.arch}`;
const otherTriple = triple.startsWith('windows') ? 'macos-arm64' : 'windows-x64';

// CRC32 查表
const crcTable = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();
function crc32(buf) {
  let c = 0xffffffff;
  for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

/** 手工构造 store(method 0) zip（纯 Node，支持自定义 Unix mode 与任意条目名用于安全负向测试）。 */
function buildStoreZip(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;
  for (const e of entries) {
    const nameBuf = Buffer.from(e.name, 'utf8');
    const data = Buffer.isBuffer(e.data) ? e.data : Buffer.from(e.data, 'utf8');
    const crc = crc32(data);
    const mode = e.mode ?? 0o644;

    const lh = Buffer.alloc(30);
    lh.writeUInt32LE(0x04034b50, 0);
    lh.writeUInt16LE(20, 4);
    lh.writeUInt16LE(0x0800, 6); // UTF-8 flag
    lh.writeUInt16LE(0, 8); // store
    lh.writeUInt32LE(crc, 14);
    lh.writeUInt32LE(data.length, 18);
    lh.writeUInt32LE(data.length, 22);
    lh.writeUInt16LE(nameBuf.length, 26);
    lh.writeUInt16LE(0, 28);
    localParts.push(lh, nameBuf, data);

    const ch = Buffer.alloc(46);
    ch.writeUInt32LE(0x02014b50, 0);
    ch.writeUInt16LE(0x0314, 4); // Unix 3.0
    ch.writeUInt16LE(20, 6);
    ch.writeUInt16LE(0x0800, 8);
    ch.writeUInt16LE(0, 10);
    ch.writeUInt32LE(crc, 16);
    ch.writeUInt32LE(data.length, 20);
    ch.writeUInt32LE(data.length, 24);
    ch.writeUInt16LE(nameBuf.length, 28);
    ch.writeUInt32LE(((0o100000 | mode) << 16) >>> 0, 38);
    ch.writeUInt32LE(offset, 42);
    centralParts.push(ch, nameBuf);
    offset += lh.length + nameBuf.length + data.length;
  }
  const cdBuf = Buffer.concat(centralParts);
  const localBuf = Buffer.concat(localParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(cdBuf.length, 12);
  eocd.writeUInt32LE(localBuf.length, 16);
  return Buffer.concat([localBuf, cdBuf, eocd]);
}

const sha256Tag = (buf) => 'sha256:' + createHash('sha256').update(buf).digest('hex');

let passed = 0;
function ok(name) {
  passed++;
  console.log(`  PASS ${name}`);
}

function run(cwd, args, envExtra = {}) {
  const r = spawnSync(ziltBin, args, {
    cwd,
    env: { ...process.env, ...envExtra },
    encoding: 'utf8',
    timeout: 90000,
  });
  return { code: r.status ?? -1, out: (r.stdout || '') + (r.stderr || '') };
}

const work = mkdtempSync(join(tmpdir(), 'zilt-targets-e2e-'));
try {
  // 1. 准备源码仓库（本地路径作为 origin，保证离线 git 回退可测试）
  const srcDir = join(work, 'src-repo');
  mkdirSync(join(srcDir, 'bin'), { recursive: true });
  const baseManifest = JSON.parse(readFileSync(join(repoRoot, 'plugins', 'official', 'vault', 'zilt-plugin.json'), 'utf8'));
  const curPlat = isWin ? 'windows' : process.platform === 'darwin' ? 'macos' : 'linux';
  const entryName = basename(baseManifest.entry[curPlat]);
  writeFileSync(join(srcDir, 'zilt-plugin.json'), JSON.stringify(baseManifest, null, 2));
  writeFileSync(join(srcDir, 'bin', entryName), readFileSync(vaultBinSrc));
  const git = (args) => {
    const r = spawnSync('git', args, { cwd: srcDir, encoding: 'utf8' });
    assert.equal(r.status, 0, `git ${args.join(' ')} failed: ${r.stderr}`);
  };
  git(['init', '-q']);
  git(['config', 'user.email', 'test@example.com']);
  git(['config', 'user.name', 'test']);
  git(['add', '.']);
  git(['-c', 'commit.gpgsign=false', 'commit', '-qm', 'v1']);
  git(['remote', 'add', 'origin', srcDir]);

  // 打包 1.0.0 预编译 zip（根含 zilt-plugin.json 与 bin/<entry>）
  const pkgZip = join(work, `vault-${triple}.zip`);
  const zipBuf = buildStoreZip([
    { name: 'zilt-plugin.json', data: JSON.stringify(baseManifest), mode: 0o644 },
    { name: `bin/${entryName}`, data: readFileSync(vaultBinSrc), mode: 0o755 },
    { name: 'zilt-plugin.test.json', data: readFileSync(join(repoRoot, 'plugins', 'official', 'vault', 'zilt-plugin.test.json')), mode: 0o644 },
  ]);
  writeFileSync(pkgZip, zipBuf);

  // 2. publish --target 生成 v2 registry（默认相对路径 url = zip 文件名）
  const regPath = join(work, 'registry.json');
  const pub = run(work, ['plugin', 'publish', srcDir, '--out', regPath, '--target', `${triple}=${pkgZip}`]);
  assert.equal(pub.code, 0, `publish failed: ${pub.out}`);
  const regObj = JSON.parse(readFileSync(regPath, 'utf8'));
  const targets = regObj.plugins[0].versions[0].targets;
  assert.equal(targets.length, 1);
  assert.equal(targets[0].target, triple);
  assert.equal(targets[0].sha256, sha256Tag(zipBuf));
  assert.equal(targets[0].url, basename(pkgZip));
  ok('publish --target 离线生成正确 targets 与 zip sha256（相对 url）');

  const verifyReg = run(work, ['plugin', 'registry', 'verify', regPath]);
  assert.equal(verifyReg.code, 0, `registry verify failed: ${verifyReg.out}`);
  const infoRes = run(work, ['plugin', 'info', 'vault'], { ZILT_PLUGIN_REGISTRY: regPath });
  assert.equal(infoRes.code, 0);
  assert.ok(infoRes.out.includes(triple), 'plugin info 输出包含 target 名');
  ok('registry verify 与 plugin info targets 展示正常');

  // 3. 权限确认负向：不带 --yes 拒绝安装预编译包
  const appPerm = join(work, 'app-perm');
  mkdirSync(appPerm, { recursive: true });
  const noYes = run(appPerm, ['plugin', 'add', 'vault'], { ZILT_PLUGIN_REGISTRY: regPath });
  assert.notEqual(noYes.code, 0, '未加 --yes 时非空权限预编译包必须拒绝安装');
  assert.equal(existsSync(join(appPerm, 'plugins', 'vault')), false);
  ok('权限确认保护：非空权限未 --yes 时预编译安装被拒绝');

  // 4. 正常预编译安装 + lock 记录 + verify + 解压后二进制可运行
  const appDir = join(work, 'app-install');
  mkdirSync(appDir, { recursive: true });
  const envReg = { ZILT_PLUGIN_REGISTRY: regPath };
  const add1 = run(appDir, ['plugin', 'add', 'vault', '--yes'], envReg);
  assert.equal(add1.code, 0, `plugin add targets failed: ${add1.out}`);
  const installedEntry = join(appDir, 'plugins', 'vault', 'bin', entryName);
  assert.ok(existsSync(installedEntry), '解压安装后入口二进制存在');
  assert.ok(readFileSync(installedEntry).equals(readFileSync(vaultBinSrc)), '解压安装二进制字节与预编译产物完全一致');
  const lock1 = JSON.parse(readFileSync(join(appDir, 'plugins.lock.json'), 'utf8')).plugins.vault;
  assert.equal(lock1.target, triple);
  assert.equal(lock1.archive_sha256, targets[0].sha256);
  assert.ok(lock1.tree_sha256 && lock1.tree_sha256.length === 64);

  const ver1 = run(appDir, ['plugin', 'verify'], envReg);
  assert.equal(ver1.code, 0, `plugin verify after target install failed: ${ver1.out}`);
  const testBin = run(appDir, ['plugin', 'test', join(appDir, 'plugins', 'vault')], envReg);
  assert.equal(testBin.code, 0, `plugin test on installed binary failed: ${testBin.out}`);
  ok('plugin add 预编译安装落盘正确、lock 含 target、verify 与 plugin test 通过');

  // 5. 发布 1.0.1 新版本（带 package marker 文件）并验证 plugin update 走 targets 升级
  const manifest101 = { ...baseManifest, version: '1.0.1' };
  writeFileSync(join(srcDir, 'zilt-plugin.json'), JSON.stringify(manifest101, null, 2));
  git(['add', 'zilt-plugin.json']);
  git(['-c', 'commit.gpgsign=false', 'commit', '-qm', 'v1.0.1']);

  const pkgZip2 = join(work, `vault-${triple}-1.0.1.zip`);
  writeFileSync(pkgZip2, buildStoreZip([
    { name: 'zilt-plugin.json', data: JSON.stringify(manifest101), mode: 0o644 },
    { name: `bin/${entryName}`, data: readFileSync(vaultBinSrc), mode: 0o755 },
    { name: 'zilt-plugin.test.json', data: readFileSync(join(repoRoot, 'plugins', 'official', 'vault', 'zilt-plugin.test.json')), mode: 0o644 },
    { name: 'pkg-101-marker.txt', data: 'version 1.0.1 prebuilt package', mode: 0o644 },
  ]));
  const pub2 = run(work, ['plugin', 'publish', srcDir, '--registry', regPath, '--target', `${triple}=${pkgZip2}`]);
  assert.equal(pub2.code, 0, `publish 1.0.1 merge failed: ${pub2.out}`);

  const upd = run(appDir, ['plugin', 'update', 'vault', '--yes'], envReg);
  assert.equal(upd.code, 0, `plugin update via targets failed: ${upd.out}`);
  assert.ok(existsSync(join(appDir, 'plugins', 'vault', 'pkg-101-marker.txt')), 'update 后新版本包文件落位');
  const lockAfterUpd = JSON.parse(readFileSync(join(appDir, 'plugins.lock.json'), 'utf8')).plugins.vault;
  assert.equal(lockAfterUpd.version, '1.0.1');
  const verAfterUpd = run(appDir, ['plugin', 'verify'], envReg);
  assert.equal(verAfterUpd.code, 0, `verify after update failed: ${verAfterUpd.out}`);
  ok('publish --registry 递增合并新版本 targets 与 plugin update 升级通过');

  // 6. 负向 1：篡改 targets.sha256 后拒绝安装（不落盘、不写 lock）
  const badShaReg = JSON.parse(readFileSync(regPath, 'utf8'));
  const targetVer = badShaReg.plugins[0].versions.find((x) => x.version === '1.0.0');
  targetVer.targets = [{ target: triple, url: basename(pkgZip), sha256: 'sha256:' + '0'.repeat(64) }];
  // 旧版本 checksum/min_zilt 仍需满足 v2 规则，该构造保持版本合法但 sha 为全 0
  const badShaPath = join(work, 'registry-bad-sha.json');
  writeFileSync(badShaPath, JSON.stringify(badShaReg));
  const appBad = join(work, 'app-bad');
  mkdirSync(appBad, { recursive: true });
  const badRun = run(appBad, ['plugin', 'add', 'vault@1.0.0', '--yes'], { ZILT_PLUGIN_REGISTRY: badShaPath });
  assert.notEqual(badRun.code, 0, 'sha256 不匹配必须拒绝安装');
  assert.equal(existsSync(join(appBad, 'plugins', 'vault')), false);
  assert.equal(existsSync(join(appBad, 'plugins.lock.json')), false);
  ok('安全负向：预编译包 sha256 不匹配时拒绝安装且零落盘');

  // 7. 负向 2：Zip Slip 包（即使 sha256 完全正确）被解包器拒绝且目录外不产生文件
  const evilZipPath = join(work, 'evil.zip');
  writeFileSync(evilZipPath, buildStoreZip([
    { name: 'zilt-plugin.json', data: JSON.stringify(baseManifest), mode: 0o644 },
    { name: '../evil-escaped-marker.txt', data: 'escaped!', mode: 0o644 },
  ]));
  const evilRegObj = {
    version: 2,
    plugins: [{
      name: 'evil-pack',
      repo: 'placeholder',
      versions: [{
        version: '1.0.0',
        min_zilt: '1.0.0',
        checksum: sha256Tag(Buffer.from('src-tree')),
        targets: [{ target: triple, url: 'evil.zip', sha256: sha256Tag(readFileSync(evilZipPath)) }],
      }],
    }],
  };
  // evil-pack manifest name 是 evil-pack 才能通过一致性校验（但 Zip Slip 会更先被拦截）
  writeFileSync(evilZipPath, buildStoreZip([
    { name: 'zilt-plugin.json', data: JSON.stringify({ ...baseManifest, name: 'evil-pack' }), mode: 0o644 },
    { name: '../evil-escaped-marker.txt', data: 'escaped!', mode: 0o644 },
  ]));
  evilRegObj.plugins[0].versions[0].targets[0].sha256 = sha256Tag(readFileSync(evilZipPath));
  const evilRegPath = join(work, 'registry-evil.json');
  writeFileSync(evilRegPath, JSON.stringify(evilRegObj));

  const appEvil = join(work, 'apps', 'evil-cwd');
  mkdirSync(appEvil, { recursive: true });
  const evilRun = run(appEvil, ['plugin', 'add', 'evil-pack', '--yes'], { ZILT_PLUGIN_REGISTRY: evilRegPath });
  assert.notEqual(evilRun.code, 0, 'Zip Slip 包必须被拒绝');
  assert.equal(existsSync(join(appEvil, 'evil-escaped-marker.txt')), false);
  assert.equal(existsSync(join(appEvil, '..', 'evil-escaped-marker.txt')), false);
  ok('安全负向：包 sha256 合法但含 ../ 路径穿越条目仍被拒绝且目录外零写入');

  // 8. 无匹配 target 回退源码安装验证（--target 指定其他平台）与无 targets 兼容回归
  const appFallback = join(work, 'app-fallback');
  mkdirSync(appFallback, { recursive: true });
  const fbRun = run(appFallback, ['plugin', 'add', 'vault@1.0.0', '--yes', '--target', otherTriple], { ZILT_PLUGIN_REGISTRY: regPath });
  assert.equal(fbRun.code, 0, `指定不匹配 target 时应回退 git 源码安装成功: ${fbRun.out}`);
  assert.ok(fbRun.out.includes('回退源码'), '输出包含回退源码提示');
  ok('未匹配指定 target 时回退现有 git 源码通道成功');

  const regPlainPath = join(work, 'registry-plain.json');
  const pubPlain = run(work, ['plugin', 'publish', srcDir, '--out', regPlainPath]);
  assert.equal(pubPlain.code, 0, `publish plain failed: ${pubPlain.out}`);
  const plainText = readFileSync(regPlainPath, 'utf8');
  assert.ok(!plainText.includes('"targets"'), '未指定 --target 时 publish 输出不包含 targets 字段');
  const appPlain = join(work, 'app-plain');
  mkdirSync(appPlain, { recursive: true });
  const plainAdd = run(appPlain, ['plugin', 'add', 'vault', '--yes'], { ZILT_PLUGIN_REGISTRY: regPlainPath });
  assert.equal(plainAdd.code, 0, `普通 git registry add failed: ${plainAdd.out}`);
  const plainLockText = readFileSync(join(appPlain, 'plugins.lock.json'), 'utf8');
  assert.ok(!plainLockText.includes('"target"') && !plainLockText.includes('archive_sha256'), '非预编译安装 lock 不包含 target/archive_sha256');
  const plainVerify = run(appPlain, ['plugin', 'verify']);
  assert.equal(plainVerify.code, 0, `普通 git 安装 verify failed: ${plainVerify.out}`);
  ok('向后兼容：无 targets 的 publish 渲染、git 安装、lock 字段与 verify 完全保持原行为');

  console.log(`plugin targets e2e: ${passed} passed`);
} finally {
  rmSync(work, { recursive: true, force: true });
}
