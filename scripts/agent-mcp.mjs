#!/usr/bin/env node
// v0.13.2：Zilt Agent 项目生命周期 MCP stdio 服务端（由 `zilt mcp agent` 启动）。
// 工具面 / 统一 JSON schema / 工程根边界 / 工具级 ACL 见 scripts/agent-mcp-core.mjs。
// 可选环境变量：
//   ZILT_AGENT_ROOT     工程根（必填，默认当前目录）
//   ZILT_AGENT_TOOLS    允许的工具逗号列表（默认只读集合；* 全部）
//   ZILT_AGENT_AUDIT    0 关闭审计日志（默认 1，写 <root>/.zilt-agent/audit.jsonl）
//   ZILT_AGENT_ZILT     zilt CLI 路径（默认自动定位 zig-out/bin/zilt.exe|zilt）
import { createInterface } from 'node:readline';
import { spawnSync } from 'node:child_process';
import {
  closeSync, existsSync, mkdirSync, openSync, readFileSync, readdirSync, readSync, statSync, writeFileSync, copyFileSync,
} from 'node:fs';
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  ALL_TOOLS, DEFAULT_ALLOW, PROTOCOL_VERSION, SERVER_VERSION, VIRTUAL_INPUT_TOOLS,
  auditLine, errResult, initializeResult, okResult, parseAllow,
  resolveInside, toolsList, validateCall,
} from './agent-mcp-core.mjs';
import { VirtualInput } from './agent-input.mjs';

const scriptDir = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(scriptDir, '..');
const MAX_LOG_BYTES = 8 * 1024 * 1024;

function readTextTail(file, maxBytes) {
  const st = statSync(file);
  if (st.size <= maxBytes) return { text: readFileSync(file, 'utf8'), truncated: false };
  const start = st.size - maxBytes;
  const readStart = start > 0 ? start - 1 : 0; // 多读前一个字节以判断截断点是否在行首
  const want = st.size - readStart;
  const fd = openSync(file, 'r');
  try {
    const buf = Buffer.alloc(want);
    let got = 0;
    while (got < want) {
      const n = readSync(fd, buf, got, want - got, readStart + got);
      if (n <= 0) break; // 短读或并发截断：保留已读部分
      got += n;
    }
    let view = buf.subarray(0, got);
    if (start > 0) {
      if (view[0] !== 0x0a) {
        // 截断点位于行中：丢弃首个残行（含半个 UTF-8 序列/不完整行）
        const nl = view.indexOf(0x0a);
        view = nl >= 0 && nl + 1 < view.length ? view.subarray(nl + 1) : Buffer.alloc(0);
      } else {
        view = view.subarray(1);
      }
    }
    while (view.length > 0 && (view[0] & 0xc0) === 0x80) view = view.subarray(1);
    return { text: view.toString('utf8'), truncated: true };
  } finally {
    closeSync(fd);
  }
}

function ziltBinary() {
  if (process.env.ZILT_AGENT_ZILT) return process.env.ZILT_AGENT_ZILT;
  const name = process.platform === 'win32' ? 'zilt.exe' : 'zilt';
  const candidate = join(repoRoot, 'zig-out', 'bin', name);
  return existsSync(candidate) ? candidate : name;
}

class Session {
  constructor(root, allow, auditEnabled, virtualEnabled = false, opts = {}) {
    this.root = resolve(root);
    this.allow = allow;
    this.auditEnabled = auditEnabled;
    this.virtualEnabled = virtualEnabled;
    this.cdpPort = opts.cdpPort ?? 9223;
    this.cdpUrl = opts.cdpUrl ?? null;
    this.allowMockCdp = opts.allowMockCdp ?? false;
    this.input = new VirtualInput(this);
    this.auditPath = join(this.root, '.zilt-agent', 'audit.jsonl');
    if (!existsSync(this.root)) mkdirSync(this.root, { recursive: true });
    if (this.auditEnabled) {
      mkdirSync(dirname(this.auditPath), { recursive: true });
      if (!existsSync(this.auditPath)) writeFileSync(this.auditPath, '', 'utf8');
    }
  }

  writeAudit(tool, ok, code = null) {
    if (!this.auditEnabled) return;
    try {
      writeFileSync(this.auditPath, auditLine(new Date().toISOString(), tool, ok, code), { encoding: 'utf8', flag: 'a' });
    } catch {}
  }

  inside(rel) {
    return resolveInside(this.root, rel, { resolve, relative, isAbsolute });
  }

  runCommand(argv, cwd, timeout_ms = 120000) {
    const r = spawnSync(argv[0], argv.slice(1), {
      cwd, encoding: 'utf8', timeout: timeout_ms, windowsHide: true,
      maxBuffer: 256 * 1024,
    });
    const output = ((r.stdout || '') + (r.stderr || '')).slice(-16384);
    return {
      command: argv.join(' '),
      exitCode: r.status === null ? null : r.status,
      signal: r.signal || null,
      timedOut: Boolean(r.error && r.error.code === 'ETIMEDOUT'),
      output,
    };
  }

  validate(tool, args) {
    return validateCall(tool, args, this.allow, this.virtualEnabled);
  }

  async dispatch(tool, args) {
    const invalid = this.validate(tool, args);
    if (invalid) {
      this.writeAudit(tool, false, invalid.error.code);
      return invalid;
    }
    if (VIRTUAL_INPUT_TOOLS.includes(tool) && process.platform !== 'win32' && !this.allowMockCdp) {
      this.writeAudit(tool, false, 'NotImplemented');
      return errResult(tool, 'NotImplemented', 'virtual input is Windows-only (other platforms compile-aligned)');
    }
    const a = args && typeof args === 'object' ? args : {};
    try {
      const data = await this.execute(tool, a);
      this.writeAudit(tool, true);
      return okResult(tool, data);
    } catch (err) {
      const code = err?.agentCode || 'InternalError';
      this.writeAudit(tool, false, code);
      return errResult(tool, code, String(err?.message || err));
    }
  }

  fail(agentCode, message) {
    const err = new Error(message);
    err.agentCode = agentCode;
    throw err;
  }

  async execute(tool, a) {
    switch (tool) {
      case 'project.templates': {
        const dir = join(repoRoot, 'templates');
        const names = readdirSync(dir, { withFileTypes: true })
          .filter((e) => e.isDirectory() && !e.name.startsWith('_'))
          .map((e) => e.name).sort();
        return { root: this.root, templates: names, count: names.length };
      }
      case 'commands.metadata': {
        const src = readFileSync(join(repoRoot, 'src', 'zilt', 'governance.zig'), 'utf8');
        const extract = (name) => {
          const start = src.indexOf(`pub const ${name}`);
          if (start < 0) return [];
          const end = src.indexOf('};', start);
          const block = src.slice(start, end < 0 ? src.length : end);
          return [...block.matchAll(/"([A-Za-z0-9._-]+)"/g)].map((m) => m[1]);
        };
        return {
          server_version: SERVER_VERSION,
          protocol_version: PROTOCOL_VERSION,
          frozen_runtime_api: extract('frozen_runtime_api'),
          frozen_cli_commands: extract('frozen_cli_commands'),
          allowed_tools: [...this.allow],
        };
      }
      case 'project.new': {
        const template = a.template ?? 'vanilla';
        const tplDir = join(repoRoot, 'templates', template);
        if (!existsSync(tplDir) || !statSync(tplDir).isDirectory()) {
          this.fail('TemplateNotFound', `template not found: ${template}`);
        }
        const target = this.inside(a.dir ?? a.name);
        if (!target.ok) this.fail('InvalidPath', target.reason);
        if (existsSync(target.path)) this.fail('AlreadyExists', `target already exists: ${target.relative}`);
        mkdirSync(target.path, { recursive: true });
        const appId = `app.zilt.${a.name.toLowerCase().replace(/[^a-z0-9]/g, '')}`;
        const vars = {
          APP_NAME: a.name, APP_ID: appId, VERSION: '0.1.0',
          ZON_NAME: a.name.toLowerCase().replace(/[^a-z0-9_-]/g, ''),
          TEMPLATE: template, FINGERPRINT: '0x0123456789abcdef',
        };
        const render = (text) => text.replace(/\{\{([A-Z_]+)\}\}/g, (m, k) => (k in vars ? vars[k] : m));
        const copyTree = (src, dst) => {
          mkdirSync(dst, { recursive: true });
          for (const e of readdirSync(src, { withFileTypes: true })) {
            if (e.name === '.zig-cache' || e.name === 'zig-out' || e.name === '.git') continue;
            if (e.isSymbolicLink()) continue; // 审计：不跟随符号链接，避免复制模板树之外的内容
            const from = join(src, e.name);
            const to = join(dst, e.name.endsWith('.tmpl') ? e.name.slice(0, -5) : e.name);
            if (e.isDirectory()) copyTree(from, to);
            else if (e.name.endsWith('.tmpl')) writeFileSync(to, render(readFileSync(from, 'utf8')), 'utf8');
            else copyFileSync(from, to);
          }
        };
        copyTree(join(repoRoot, 'templates', '_common'), target.path);
        copyTree(tplDir, target.path);
        if (a.vendored !== false) copyTree(join(repoRoot, 'packages'), join(target.path, 'packages'));
        return { name: a.name, template, path: target.relative, files_written: countFiles(target.path) };
      }
      case 'ui.add_page': {
        const proj = this.inside(a.project);
        if (!proj.ok) this.fail('InvalidPath', proj.reason);
        const file = join(proj.path, 'ui', 'pages', `${a.name}.html`);
        const title = a.title ?? a.name;
        mkdirSync(dirname(file), { recursive: true });
        writeFileSync(file,
          `<!doctype html>\n<html lang="zh-CN">\n<head><meta charset="utf-8"><title>${escapeHtml(title)}</title></head>\n` +
          `<body data-zilt-page="${a.name}"><h1>${escapeHtml(title)}</h1></body>\n</html>\n`, 'utf8');
        return { project: proj.relative, kind: 'page', name: a.name, path: relativeTo(this.root, file) };
      }
      case 'ui.add_component': {
        const proj = this.inside(a.project);
        if (!proj.ok) this.fail('InvalidPath', proj.reason);
        const ident = a.name.replace(/-([a-z])/g, (_, c) => c.toUpperCase());
        const file = join(proj.path, 'ui', 'components', `${a.name}.js`);
        mkdirSync(dirname(file), { recursive: true });
        writeFileSync(file,
          `// Zilt Agent 生成的组件片段：${a.name}\n` +
          `export function create${ident.charAt(0).toUpperCase()}${ident.slice(1)}(options = {}) {\n` +
          `  const el = document.createElement('div');\n` +
          `  el.dataset.ziltComponent = ${JSON.stringify(a.name)};\n` +
          `  el.textContent = options.label || ${JSON.stringify(a.name)};\n` +
          `  return el;\n}\n`, 'utf8');
        return { project: proj.relative, kind: 'component', name: a.name, path: relativeTo(this.root, file) };
      }
      case 'project.build': {
        const proj = this.inside(a.project);
        if (!proj.ok) this.fail('InvalidPath', proj.reason);
        const argv = ['zig', 'build', ...(a.step ? String(a.step).split(/\s+/) : [])];
        return { project: proj.relative, ...this.runCommand(argv, proj.path) };
      }
      case 'project.run': {
        const proj = this.inside(a.project);
        if (!proj.ok) this.fail('InvalidPath', proj.reason);
        const name = process.platform === 'win32' ? 'zilt-app.exe' : 'zilt-app';
        const app = join(proj.path, 'zig-out', 'bin', name);
        if (!existsSync(app)) this.fail('AppNotFound', `built app not found: ${relativeTo(this.root, app)}`);
        const timeout = a.timeout_ms ?? 10000;
        if (!Number.isInteger(timeout) || timeout < 100 || timeout > 60000) {
          this.fail('InvalidArgument', 'timeout_ms must be an integer in 100..60000');
        }
        return { project: proj.relative, ...this.runCommand([app], proj.path, timeout) };
      }
      case 'project.doctor': {
        let cwd = this.root;
        if (a.project) {
          const proj = this.inside(a.project);
          if (!proj.ok) this.fail('InvalidPath', proj.reason);
          cwd = proj.path;
        }
        const r = this.runCommand([ziltBinary(), 'doctor', '--json'], cwd, 60000);
        let report = null;
        try { report = JSON.parse(r.output); } catch {}
        return { command: r.command, exitCode: r.exitCode, report };
      }
      case 'logs': {
        const source = a.source ?? 'app';
        let file;
        if (source === 'audit') file = this.auditPath;
        else if (a.project) {
          const proj = this.inside(a.project);
          if (!proj.ok) this.fail('InvalidPath', proj.reason);
          file = join(proj.path, 'zilt.log');
        } else file = join(this.root, 'zilt.log');
        if (!existsSync(file)) return { source, path: relativeTo(this.root, file), lines: [], truncated: false };
        const tail = readTextTail(file, MAX_LOG_BYTES);
        const all = tail.text.split(/\r?\n/).filter(Boolean);
        const n = a.lines ?? 100;
        return { source, path: relativeTo(this.root, file), lines: all.slice(-n), truncated: tail.truncated || all.length > n };
      }
      case 'shot': {
        if (process.platform !== 'win32') {
          this.fail('NotImplemented', 'zilt shot is Windows-only (other platforms compile-aligned)');
        }
        const out = a.out ?? '.zilt-agent/shots/shot.png';
        const outPath = this.inside(out);
        if (!outPath.ok) this.fail('InvalidPath', outPath.reason);
        let cwd = this.root;
        if (a.project) {
          const proj = this.inside(a.project);
          if (!proj.ok) this.fail('InvalidPath', proj.reason);
          cwd = proj.path;
        }
        const argv = [ziltBinary(), 'shot', '--out', outPath.path];
        if (a.app) {
          // zilt shot 的参数契约是位置参数 [app-path]（没有 --app 选项）；限制在 cwd 根内。
          const appPath = resolveInside(cwd, a.app, { resolve, relative, isAbsolute });
          if (!appPath.ok) this.fail('InvalidPath', appPath.reason);
          argv.push(appPath.path);
        }
        if (a.dry_run) return { dry_run: true, command: argv.join(' '), out: outPath.relative, platform: process.platform };
        mkdirSync(dirname(outPath.path), { recursive: true });
        const r = this.runCommand(argv, cwd, 60000);
        return { dry_run: false, out: outPath.relative, exists: existsSync(outPath.path), ...r };
      }
      default:
        if (VIRTUAL_INPUT_TOOLS.includes(tool)) return await this.input.dispatch(tool, a);
        this.fail('ToolNotFound', `unknown tool: ${tool}`);
    }
  }
}

function escapeHtml(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}
function countFiles(dir) {
  let n = 0;
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    if (e.isSymbolicLink()) continue; // 与 copyTree 保持一致：不复制符号链接
    if (e.isDirectory()) n += countFiles(join(dir, e.name));
    else n += 1;
  }
  return n;
}
function relativeTo(root, file) {
  return relative(root, file).split(sep).join('/');
}

async function handleRequest(session, msg) {
  if (msg.method === 'initialize') return { result: initializeResult() };
  if (msg.method === 'tools/list') return { result: toolsList(session.allow, session.virtualEnabled) };
  if (msg.method === 'tools/call') {
    const tool = msg.params?.name;
    const args = msg.params?.arguments ?? {};
    const result = await session.dispatch(tool, args);
    return { result: { content: [{ type: 'text', text: JSON.stringify(result) }] } };
  }
  return { error: { code: -32601, message: `unknown method ${msg.method}` } };
}

function makeSession(root, allowRaw, auditEnabled, opts = {}) {
  const virtualEnabled = opts.virtualEnabled ?? (process.env.ZILT_AGENT_VIRTUAL_INPUT === '1');
  return new Session(root, parseAllow(allowRaw, virtualEnabled), auditEnabled, virtualEnabled, opts);
}

async function main() {
  let root = process.env.ZILT_AGENT_ROOT || process.cwd();
  const args = process.argv.slice(2);
  let allowRaw = process.env.ZILT_AGENT_TOOLS;
  while (args.length) {
    const a = args.shift();
    if (a === '--help' || a === '-h') {
      console.log('用法: zilt mcp agent [--root <dir>] [--tools <csv|*>] [--list-tools] [--call <tool> <json>]');
      console.log(`默认只读工具: ${DEFAULT_ALLOW.join(',')}；全部工具: ${ALL_TOOLS.join(',')}`);
      return 0;
    }
    if (a === '--root') root = args.shift() || root;
    else if (a.startsWith('--root=')) root = a.slice('--root='.length);
    else if (a === '--tools') allowRaw = args.shift();
    else if (a.startsWith('--tools=')) allowRaw = a.slice('--tools='.length);
    else if (a === '--list-tools') {
      const s = makeSession(root, allowRaw, false);
      console.log(JSON.stringify(toolsList(s.allow, s.virtualEnabled)));
      return 0;
    }
    else if (a === '--call') {
      const tool = args.shift();
      const raw = args.shift() || '{}';
      const session = makeSession(root, allowRaw, process.env.ZILT_AGENT_AUDIT !== '0');
      console.log(JSON.stringify(await session.dispatch(tool, JSON.parse(raw))));
      return 0;
    } else {
      console.error(`zilt mcp agent: 未知选项 ${a}`);
      return 2;
    }
  }
  const session = makeSession(root, allowRaw, process.env.ZILT_AGENT_AUDIT !== '0', {
    cdpPort: process.env.ZILT_AGENT_CDP_PORT ? Number(process.env.ZILT_AGENT_CDP_PORT) : 9223,
    cdpUrl: process.env.ZILT_AGENT_CDP_URL || null,
    allowMockCdp: process.env.ZILT_AGENT_ALLOW_MOCK_CDP === '1',
  });
  const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
  rl.on('line', async (line) => {
    if (!line.trim()) return;
    let msg;
    try { msg = JSON.parse(line); } catch { return; }
    if (msg.id === undefined) return;
    const out = await handleRequest(session, msg);
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, ...out }) + '\n');
  });
  rl.on('close', () => process.exit(0));
  return 0;
}

if (basename(process.argv[1] || '') === 'agent-mcp.mjs') {
  main().then((code) => { if (code !== 0) process.exit(code); }, (err) => {
    console.error(`zilt mcp agent: ${err?.message || err}`);
    process.exit(1);
  });
}
