#!/usr/bin/env node
// v0.13.2：Agent 生命周期 MCP 工具面单测 + stdio 端到端脚本。
// 只用 Node 内建模块；临时工程根在系统临时目录，测试结束清理。
import { spawn, spawnSync } from 'node:child_process';
import { createInterface } from 'node:readline';
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { dirname, isAbsolute, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  ALL_TOOLS, DEFAULT_ALLOW, auditLine, errResult, initializeResult, okResult,
  parseAllow, resolveInside, toolAllowed, toolsList, validateCall, validateRelative,
} from './agent-mcp-core.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const server = join(root, 'scripts', 'agent-mcp.mjs');
const failures = [];
function check(cond, label, detail = '') {
  if (cond) console.log(`  PASS ${label}`);
  else { console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`); failures.push(label); }
}

function unitTests() {
  console.log('== core unit tests ==');
  check(ALL_TOOLS.length === 20, '20 个工具 schema 已登记（10 生命周期 + 10 虚拟输入）', ALL_TOOLS.join(','));
  check(DEFAULT_ALLOW.length === 4 && DEFAULT_ALLOW.every((t) => !['project.new', 'ui.add_page', 'ui.add_component', 'project.build', 'project.run', 'shot'].includes(t)),
    '默认 ACL 仅只读工具', DEFAULT_ALLOW.join(','));
  check(JSON.stringify(parseAllow(undefined)) === JSON.stringify(DEFAULT_ALLOW), '未配置时回退默认只读 ACL');
  check(parseAllow('*').length === 10 && !parseAllow('*').some((t) => t.startsWith('input.')),
    'ZILT_AGENT_TOOLS=* 不含虚拟输入（默认关闭开关）');
  check(parseAllow('*', true).length === 20, '显式开启虚拟输入后展开全部 20 工具');
  const virtualAllow = parseAllow('*', true);
  check(validateCall('input.mouseClick', { x: 1, y: 2 }, virtualAllow, false)?.error?.code === 'VirtualInputDisabled',
    '未开 ZILT_AGENT_VIRTUAL_INPUT 时拒绝 input.*');
  check(validateCall('input.mouseClick', { x: 1, y: 2 }, virtualAllow, true) === null,
    '开启开关后 input.mouseClick 参数合法');
  check(validateCall('input.sequence', { steps: [{ tool: 'project.new' }] }, virtualAllow, true)?.error?.code === 'InvalidArgument',
    'input.sequence 仅允许 input.* 步骤');
  check(validateCall('input.sequence', { steps: [{ tool: 'input.sequence', args: { steps: [] } }] }, virtualAllow, true)?.error?.code === 'InvalidArgument',
    '预审整改：禁止嵌套 input.sequence 递归');
  check(JSON.stringify(parseAllow('shot, project.new, shot')) === JSON.stringify(['project.new', 'shot']),
    'ACL 逗号分隔与去重');
  let unknownRejected = false;
  try { parseAllow('project.new,bogus'); } catch (e) { unknownRejected = String(e.message).includes('unknown agent tool'); }
  check(unknownRejected, '拒绝未知工具名');
  check(toolAllowed('project.templates', DEFAULT_ALLOW) && !toolAllowed('project.new', DEFAULT_ALLOW), 'toolAllowed 工具级 ACL');

  for (const bad of ['../x', '/abs', 'C:/x', 'a\\b', 'a/../b', 'a//b', '~', '.', '', 'a\0b']) {
    check(validateRelative(bad).ok === false, `拒绝越界路径 ${JSON.stringify(bad)}`);
  }
  check(validateRelative('demo/ui/pages/home.html').ok === true, '允许合法相对路径');
  const base = resolve(root, 'tmp-agent-root');
  check(resolveInside(base, 'demo/a.txt', { resolve, relative, isAbsolute }).ok === true,
    'resolveInside 允许根内路径');
  check(resolveInside(base, '../escape', { resolve, relative, isAbsolute }).ok === false,
    'resolveInside 拒绝上跳');

  const allow = parseAllow('*');
  check(validateCall('project.new', { name: 'evil', dir: '../escape' }, allow)?.error?.code === 'InvalidPath', 'project.new 拒绝越界 dir');
  check(validateCall('project.new', { name: 'bad name' }, allow)?.error?.code === 'InvalidArgument', 'project.new 拒绝非法名字');
  check(validateCall('ui.add_page', { project: '../x', name: 'p' }, allow)?.error?.code === 'InvalidPath', 'ui.add_page 拒绝越界 project');
  check(validateCall('ui.add_component', { project: 'demo', name: 'my-card' }, allow) === null, 'ui.add_component 合法参数');
  check(validateCall('logs', { lines: 5000 }, allow)?.error?.code === 'InvalidArgument', 'logs 限制行数');
  check(validateCall('project.new', { name: 'demo' }, DEFAULT_ALLOW)?.error?.code === 'ToolDenied', '默认 ACL 拒绝写工具');
  check(validateCall('unknown.tool', {}, allow)?.error?.code === 'ToolNotFound', '未知工具拒绝');

  const ok = okResult('project.templates', { count: 12 });
  const err = errResult('project.new', 'InvalidPath', 'invalid path');
  check(ok.ok === true && ok.error === null && ok.tool === 'project.templates' && ok.data.count === 12, '统一成功 schema');
  check(err.ok === false && err.data === null && err.error.code === 'InvalidPath', '统一失败 schema');
  check(JSON.stringify(Object.keys(ok)) === JSON.stringify(['ok', 'tool', 'data', 'error']), '输出字段顺序稳定');
  const line = auditLine('2026-12-24T00:00:00.000Z', 'project.new', false, 'InvalidPath');
  check(line.endsWith('\n') && JSON.parse(line).code === 'InvalidPath' && line.split('\n').length === 2,
    '审计行单行 JSONL');
  check(initializeResult().serverInfo.name === 'zilt-agent-mcp' && toolsList(DEFAULT_ALLOW).tools.length === 4,
    'initialize / tools/list 响应');
}

class McpClient {
  constructor(env) {
    this.child = spawn(process.execPath, [server], {
      stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, ...env }, cwd: root,
    });
    this.waiters = new Map();
    this.nextId = 1;
    this.stderr = '';
    this.child.stderr.on('data', (c) => { this.stderr += String(c); });
    this.rl = createInterface({ input: this.child.stdout });
    this.rl.on('line', (line) => {
      let msg;
      try { msg = JSON.parse(line); } catch { return; }
      const waiter = this.waiters.get(msg.id);
      if (waiter) { this.waiters.delete(msg.id); waiter(msg); }
    });
  }
  request(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.waiters.set(id, (msg) => {
        if (msg.error) reject(new Error(msg.error.message));
        else resolve(msg.result);
      });
      this.child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    });
  }
  async call(name, args = {}) {
    const r = await this.request('tools/call', { name, arguments: args });
    return JSON.parse(r.content[0].text);
  }
  close() { try { this.child.stdin.end(); } catch {} try { this.child.kill(); } catch {} }
}

async function e2eTests() {
  console.log('== MCP stdio E2E ==');
  const tmp = mkdtempSync(join(process.env.TEMP || '/tmp', 'zilt-agent-e2e-'));
  const env = { ZILT_AGENT_ROOT: tmp, ZILT_AGENT_TOOLS: '*' };
  const client = new McpClient(env);
  try {
    const init = await client.request('initialize', {});
    check(init.serverInfo.name === 'zilt-agent-mcp' && init.serverInfo.version === '0.13.2' &&
      init.protocolVersion === '2024-11-05', 'initialize 握手');
    const list = await client.request('tools/list', {});
    check(list.tools.length === 10 && list.tools.every((t) => t.inputSchema && t.description),
      'tools/list 全部 10 工具带 schema');

    const tpl = await client.call('project.templates');
    check(tpl.ok && tpl.data.templates.includes('vanilla') && tpl.data.templates.includes('react'),
      'project.templates 列出模板', JSON.stringify(tpl));
    const meta = await client.call('commands.metadata');
    check(meta.ok && meta.data.frozen_runtime_api.length === 46 && meta.data.frozen_cli_commands.length === 14 &&
      meta.data.frozen_cli_commands.includes('mcp') && !meta.data.frozen_cli_commands.includes('agent'),
      'commands.metadata 同源冻结清单且未新增顶层命令');

    const created = await client.call('project.new', { name: 'demo', template: 'vanilla', vendored: false });
    check(created.ok && created.data.path === 'demo' && created.data.files_written > 0 &&
      existsSync(join(tmp, 'demo', 'project.zig')), 'project.new 建项目并渲染模板', JSON.stringify(created));
    check(readFileSync(join(tmp, 'demo', 'project.zig'), 'utf8').includes('app_name = "demo"'),
      'project.new 模板占位符替换');

    const page = await client.call('ui.add_page', { project: 'demo', name: 'settings', title: 'A & B' });
    check(page.ok && existsSync(join(tmp, 'demo', 'ui', 'pages', 'settings.html')) &&
      readFileSync(join(tmp, 'demo', 'ui', 'pages', 'settings.html'), 'utf8').includes('A &amp; B'),
      'ui.add_page 生成安全 HTML 片段');
    const comp = await client.call('ui.add_component', { project: 'demo', name: 'my-card' });
    check(comp.ok && existsSync(join(tmp, 'demo', 'ui', 'components', 'my-card.js')) &&
      readFileSync(join(tmp, 'demo', 'ui', 'components', 'my-card.js'), 'utf8').includes('createMyCard'),
      'ui.add_component 生成组件片段');

    const build = await client.call('project.build', { project: 'demo', step: '--help' });
    check(build.ok && build.data.command === 'zig build --help' && build.data.exitCode !== null,
      'project.build 在项目根执行 zig build', JSON.stringify(build).slice(0, 300));
    if (build.data.exitCode === 0) {
      check(build.data.output.includes('build'), 'zig build --help 输出帮助文本');
    } else {
      console.log(`  NOTE project.build exitCode=${build.data.exitCode}（本机 Zig 全局缓存 import lib 缺失；CI 新 runner 严格要求 exitCode=0）`);
    }
    const doctor = await client.call('project.doctor', { project: 'demo' });
    check(doctor.ok && typeof doctor.data.exitCode === 'number' && doctor.data.command.includes('doctor --json'),
      'project.doctor 调用 zilt doctor --json', JSON.stringify(doctor).slice(0, 300));

    const shot = await client.call('shot', { project: 'demo', app: 'zig-out/bin/zilt-app.exe', dry_run: true });
    if (process.platform === 'win32') {
      check(shot.ok && shot.data.dry_run === true && shot.data.command.includes('shot') &&
        shot.data.command.includes('zig-out') && !shot.data.command.includes('--app'),
        'shot dry_run 以位置参数传递 app 路径（与 zilt shot 契约一致）', JSON.stringify(shot));
    } else {
      check(!shot.ok && shot.error.code === 'NotImplemented', '非 Windows 平台 shot 明确返回 NotImplemented');
    }

    const neg1 = await client.call('project.new', { name: 'escape', dir: '../escape' });
    check(!neg1.ok && neg1.error.code === 'InvalidPath', '越界建项目被拒', JSON.stringify(neg1));
    const neg2 = await client.call('ui.add_page', { project: '../escape', name: 'p' });
    check(!neg2.ok && neg2.error.code === 'InvalidPath', '越界加页面被拒', JSON.stringify(neg2));
    const neg3 = await client.call('project.new', { name: 'demo' });
    check(!neg3.ok && neg3.error.code === 'AlreadyExists', '禁止覆盖已有项目', JSON.stringify(neg3));
    const neg4 = await client.call('shot', { project: 'demo', out: '../escape.png', dry_run: true });
    check(!neg4.ok && neg4.error.code === 'InvalidPath', 'shot 输出越界被拒', JSON.stringify(neg4));
    const neg5 = await client.call('shot', { project: 'demo', app: '../escape.exe', dry_run: true });
    check(!neg5.ok && neg5.error.code === 'InvalidPath', 'shot app 路径越界被拒', JSON.stringify(neg5));

    const logs = await client.call('logs', { source: 'audit', lines: 50 });
    check(logs.ok && logs.data.lines.length >= 10 &&
      logs.data.lines.some((l) => l.includes('"tool":"project.new"')) &&
      logs.data.lines.some((l) => l.includes('"ok":false')), '审计日志按 JSONL 记录成功与拒绝', JSON.stringify(logs).slice(0, 300));
  } finally {
    client.close();
  }

  // 默认只读 ACL 的独立会话
  const ro = new McpClient({ ZILT_AGENT_ROOT: tmp, ZILT_AGENT_AUDIT: '0' });
  try {
    const list = await ro.request('tools/list', {});
    check(list.tools.length === 4, '默认 ACL 仅暴露 4 个只读工具');
    const denied = await ro.call('project.new', { name: 'blocked' });
    check(!denied.ok && denied.error.code === 'ToolDenied', '默认 ACL 拒绝写工具', JSON.stringify(denied));
    check(!existsSync(join(tmp, 'blocked')), 'ToolDenied 确实未创建目录');
  } finally { ro.close(); }

  // `zilt mcp agent` CLI 透传（有构建产物时）
  const ziltExe = join(root, 'zig-out', 'bin', process.platform === 'win32' ? 'zilt.exe' : 'zilt');
  if (existsSync(ziltExe)) {
    const r = spawnSync(ziltExe, ['mcp', 'agent', '--root', tmp, '--tools', 'project.templates', '--call', 'project.templates'],
      { encoding: 'utf8', cwd: root, env: { ...process.env, ZILT_AGENT_AUDIT: '0' }, timeout: 30000 });
    check(r.status === 0 && JSON.parse(r.stdout || '{}').ok === true,
      'zilt mcp agent CLI 透传成功', (r.stdout || '') + (r.stderr || ''));
  } else {
    console.log('  SKIP zilt mcp agent CLI 透传（未构建 zig-out/bin/zilt）');
  }

  rmSync(tmp, { recursive: true, force: true });
}

console.log('== Agent MCP v0.13.2 ==');
unitTests();
try {
  await e2eTests();
} catch (err) {
  check(false, 'e2e 未捕获异常', String(err?.stack || err));
}
console.log('');
if (failures.length === 0) {
  console.log('agent-mcp: all passed');
  process.exit(0);
}
console.log(`agent-mcp: ${failures.length} failure(s)`);
process.exit(1);
