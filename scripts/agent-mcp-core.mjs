// v0.13.2：Agent 生命周期 MCP 工具面纯逻辑核心（零 IO）。
// 统一 JSON 输出 schema、工程根边界、工具级 ACL、审计记录与参数校验。
// 由 scripts/agent-mcp.mjs 与 scripts/test-agent-mcp.mjs 共用。

export const SERVER_VERSION = '0.13.2';
export const PROTOCOL_VERSION = '2024-11-05';

export const TOOLS = [
  { name: 'project.templates', description: '列出可用项目模板', default_allowed: true,
    inputSchema: { type: 'object', properties: {} } },
  { name: 'project.new', description: '在工程根内从模板创建新项目（禁止覆盖）', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      name: { type: 'string' }, template: { type: 'string' }, dir: { type: 'string' }, vendored: { type: 'boolean' },
    }, required: ['name'] } },
  { name: 'ui.add_page', description: '向项目 ui/pages 添加页面片段', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      project: { type: 'string' }, name: { type: 'string' }, title: { type: 'string' },
    }, required: ['project', 'name'] } },
  { name: 'ui.add_component', description: '向项目 ui/components 添加组件片段', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      project: { type: 'string' }, name: { type: 'string' },
    }, required: ['project', 'name'] } },
  { name: 'project.build', description: '在项目目录运行 zig build（可指定 step）', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      project: { type: 'string' }, step: { type: 'string' },
    }, required: ['project'] } },
  { name: 'project.run', description: '运行项目构建产物（需显式开启，10s 超时）', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      project: { type: 'string' }, timeout_ms: { type: 'integer' },
    }, required: ['project'] } },
  { name: 'project.doctor', description: '运行 zilt doctor --json 自检', default_allowed: true,
    inputSchema: { type: 'object', properties: { project: { type: 'string' } } } },
  { name: 'commands.metadata', description: '返回运行时/CLI 冻结命令清单（从 governance.zig 提取）', default_allowed: true,
    inputSchema: { type: 'object', properties: {} } },
  { name: 'logs', description: '读取项目 zilt.log 或 agent 审计日志尾部', default_allowed: true,
    inputSchema: { type: 'object', properties: {
      project: { type: 'string' }, source: { type: 'string', enum: ['app', 'audit'] }, lines: { type: 'integer' },
    } } },
  { name: 'shot', description: '调用 zilt shot 截图（Windows 实装，其他平台返回 NotImplemented）', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      project: { type: 'string' }, app: { type: 'string' }, out: { type: 'string' }, dry_run: { type: 'boolean' },
    } } },
  // v0.13.3：虚拟输入工具面（Windows CDP Input.*，默认关闭，需 ZILT_AGENT_VIRTUAL_INPUT=1 且显式授权）
  { name: 'input.connect', description: '连接 Windows WebView2 CDP 页面目标', default_allowed: false,
    inputSchema: { type: 'object', properties: { port: { type: 'integer' }, url: { type: 'string' } } } },
  { name: 'input.mouseMove', description: '移动鼠标到 (x, y)', default_allowed: false,
    inputSchema: { type: 'object', properties: { x: { type: 'number' }, y: { type: 'number' } }, required: ['x', 'y'] } },
  { name: 'input.mouseClick', description: '在 (x, y) 点击鼠标', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      x: { type: 'number' }, y: { type: 'number' }, button: { type: 'string', enum: ['left', 'right', 'middle'] },
    }, required: ['x', 'y'] } },
  { name: 'input.mouseDrag', description: '从 from 拖拽到 to', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      from: { type: 'object' }, to: { type: 'object' }, steps: { type: 'integer' },
    }, required: ['from', 'to'] } },
  { name: 'input.keyboardType', description: '通过 CDP 输入文本', default_allowed: false,
    inputSchema: { type: 'object', properties: { text: { type: 'string' } }, required: ['text'] } },
  { name: 'input.keyboardKey', description: '发送单个按键（含修饰键）', default_allowed: false,
    inputSchema: { type: 'object', properties: { key: { type: 'string' }, modifiers: { type: 'integer' } }, required: ['key'] } },
  { name: 'input.scroll', description: '在 (x, y) 滚动滚轮', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      x: { type: 'number' }, y: { type: 'number' }, deltaX: { type: 'number' }, deltaY: { type: 'number' },
    }, required: ['x', 'y'] } },
  { name: 'input.waitFor', description: '等待选择器或文本出现在页面', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      selector: { type: 'string' }, text: { type: 'string' }, timeout_ms: { type: 'integer' },
    } } },
  { name: 'input.assert', description: '断言页面选择器 / 文本 / 可见性', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      selector: { type: 'string' }, text: { type: 'string' }, visible: { type: 'boolean' },
    } } },
  { name: 'input.sequence', description: '闭环执行：一组输入步骤 → 截图 → 断言', default_allowed: false,
    inputSchema: { type: 'object', properties: {
      steps: { type: 'array', items: { type: 'object' } }, shot_out: { type: 'string' },
      assert: { type: 'object' },
    }, required: ['steps'] } },
];

export const VIRTUAL_INPUT_TOOLS = TOOLS.filter((t) => t.name.startsWith('input.')).map((t) => t.name);
export const DEFAULT_ALLOW = TOOLS.filter((t) => t.default_allowed).map((t) => t.name);
export const ALL_TOOLS = TOOLS.map((t) => t.name);

// 统一结果 schema：{ ok, tool, data, error }。
export function okResult(tool, data) {
  return { ok: true, tool, data, error: null };
}

export function errResult(tool, code, message) {
  return { ok: false, tool, data: null, error: { code, message } };
}

export function toolNames() {
  return TOOLS.map((t) => t.name);
}

export function toolsList(allow, virtualEnabled = false) {
  const allowed = new Set(allow);
  return { tools: TOOLS.filter((t) => allowed.has(t.name) && toolAllowed(t.name, allow, virtualEnabled)).map((t) => ({
    name: t.name, description: t.description, inputSchema: t.inputSchema,
  })) };
}

export function parseAllow(raw, virtualEnabled = false) {
  if (raw === undefined || raw === null || String(raw).trim() === '') return [...DEFAULT_ALLOW];
  const text = String(raw).trim();
  if (text === '*') return virtualEnabled ? [...ALL_TOOLS] : ALL_TOOLS.filter((n) => !VIRTUAL_INPUT_TOOLS.includes(n));
  const names = text.split(',').map((s) => s.trim()).filter(Boolean);
  const unknown = names.filter((n) => !ALL_TOOLS.includes(n));
  if (unknown.length) throw new Error(`unknown agent tool: ${unknown.join(',')}`);
  return [...new Set(names)].sort();
}

export function toolAllowed(tool, allow, virtualEnabled = false) {
  if (!ALL_TOOLS.includes(tool) || !allow.includes(tool)) return false;
  if (VIRTUAL_INPUT_TOOLS.includes(tool) && !virtualEnabled) return false;
  return true;
}

/** 严格相对路径：禁止绝对路径、盘符、UNC、反斜杠、NUL 与 `..` 上跳。 */
export function validateRelative(rel) {
  if (typeof rel !== 'string' || rel.length === 0 || rel.length > 512) return { ok: false, reason: 'invalid path' };
  if (rel.includes('\0') || rel.includes('\\')) return { ok: false, reason: 'invalid path' };
  if (rel.startsWith('/') || rel.startsWith('~') || rel.startsWith('//')) return { ok: false, reason: 'invalid path' };
  if (/^[A-Za-z]:/.test(rel)) return { ok: false, reason: 'invalid path' };
  const segments = rel.split('/');
  for (const s of segments) {
    if (s.length === 0 || s === '.' || s === '..') return { ok: false, reason: 'invalid path' };
  }
  return { ok: true, path: rel };
}

/** 解析 root 内路径，二次确认 realtive 不逃逸 root。 */
export function resolveInside(root, rel, pathMod) {
  const check = validateRelative(rel);
  if (!check.ok) return check;
  const base = pathMod.resolve(root);
  const full = pathMod.resolve(base, check.path);
  const back = pathMod.relative(base, full);
  if (back === '' || back.startsWith('..') || pathMod.isAbsolute(back)) return { ok: false, reason: 'path escapes agent root' };
  return { ok: true, path: full, relative: back };
}

export const SAFE_IDENT = /^[A-Za-z][A-Za-z0-9_-]{0,63}$/;
export const SAFE_APP_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;

export function validateCall(tool, args, allow = DEFAULT_ALLOW, virtualEnabled = false) {
  const a = args && typeof args === 'object' && !Array.isArray(args) ? args : {};
  if (!ALL_TOOLS.includes(tool)) return errResult(tool, 'ToolNotFound', `unknown tool: ${tool}`);
  if (!allow.includes(tool)) return errResult(tool, 'ToolDenied', `tool not allowed: ${tool}`);
  if (VIRTUAL_INPUT_TOOLS.includes(tool) && !virtualEnabled) {
    return errResult(tool, 'VirtualInputDisabled', 'virtual input requires ZILT_AGENT_VIRTUAL_INPUT=1');
  }
  switch (tool) {
    case 'project.templates':
    case 'commands.metadata':
      return null;
    case 'project.new': {
      if (!SAFE_IDENT.test(a.name)) return errResult(tool, 'InvalidArgument', 'name must match [A-Za-z][A-Za-z0-9_-]{0,63}');
      if (a.template !== undefined && !SAFE_IDENT.test(a.template)) return errResult(tool, 'InvalidArgument', 'invalid template');
      const dir = a.dir ?? a.name;
      const v = validateRelative(dir);
      if (!v.ok) return errResult(tool, 'InvalidPath', v.reason);
      return null;
    }
    case 'ui.add_page':
    case 'ui.add_component': {
      const p = validateRelative(a.project);
      if (!p.ok) return errResult(tool, 'InvalidPath', p.reason);
      if (!SAFE_IDENT.test(a.name)) return errResult(tool, 'InvalidArgument', 'name must match [A-Za-z][A-Za-z0-9_-]{0,63}');
      return null;
    }
    case 'project.build':
    case 'project.run':
    case 'project.doctor':
    case 'logs': {
      if (a.project !== undefined) {
        const p = validateRelative(a.project);
        if (!p.ok) return errResult(tool, 'InvalidPath', p.reason);
      }
      if (tool === 'logs' && a.lines !== undefined &&
          (!Number.isInteger(a.lines) || a.lines < 1 || a.lines > 1000)) {
        return errResult(tool, 'InvalidArgument', 'lines must be an integer in 1..1000');
      }
      return null;
    }
    case 'shot': {
      if (a.project !== undefined) {
        const p = validateRelative(a.project);
        if (!p.ok) return errResult(tool, 'InvalidPath', p.reason);
      }
      if (a.out !== undefined) {
        const o = validateRelative(a.out);
        if (!o.ok) return errResult(tool, 'InvalidPath', o.reason);
      }
      if (a.app !== undefined) {
        const ap = validateRelative(a.app);
        if (!ap.ok) return errResult(tool, 'InvalidPath', ap.reason);
      }
      return null;
    }
    case 'input.connect': {
      if (a.port !== undefined && (!Number.isInteger(a.port) || a.port < 1 || a.port > 65535)) {
        return errResult(tool, 'InvalidArgument', 'port must be an integer in 1..65535');
      }
      if (a.url !== undefined && !String(a.url).startsWith('ws://')) {
        return errResult(tool, 'InvalidArgument', 'url must start with ws://');
      }
      return null;
    }
    case 'input.mouseMove':
    case 'input.mouseClick':
    case 'input.scroll': {
      if (!Number.isFinite(a.x) || !Number.isFinite(a.y)) {
        return errResult(tool, 'InvalidArgument', 'x and y must be finite numbers');
      }
      if (tool === 'input.scroll' && (a.deltaX !== undefined && !Number.isFinite(a.deltaX) ||
          a.deltaY !== undefined && !Number.isFinite(a.deltaY))) {
        return errResult(tool, 'InvalidArgument', 'delta must be finite');
      }
      return null;
    }
    case 'input.mouseDrag': {
      const pt = (p) => p && Number.isFinite(p.x) && Number.isFinite(p.y);
      if (!pt(a.from) || !pt(a.to)) return errResult(tool, 'InvalidArgument', 'from/to must have numeric x,y');
      if (a.steps !== undefined && (!Number.isInteger(a.steps) || a.steps < 1 || a.steps > 100)) {
        return errResult(tool, 'InvalidArgument', 'steps must be an integer in 1..100');
      }
      return null;
    }
    case 'input.keyboardType': {
      if (typeof a.text !== 'string' || a.text.length === 0 || a.text.length > 4096) {
        return errResult(tool, 'InvalidArgument', 'text must be a non-empty string up to 4096 chars');
      }
      return null;
    }
    case 'input.keyboardKey': {
      if (typeof a.key !== 'string' || a.key.length === 0 || a.key.length > 64) {
        return errResult(tool, 'InvalidArgument', 'key is required');
      }
      return null;
    }
    case 'input.waitFor': {
      if (!a.selector && !a.text) return errResult(tool, 'InvalidArgument', 'selector or text is required');
      if (a.timeout_ms !== undefined && (!Number.isInteger(a.timeout_ms) || a.timeout_ms < 10 || a.timeout_ms > 60000)) {
        return errResult(tool, 'InvalidArgument', 'timeout_ms must be an integer in 10..60000');
      }
      return null;
    }
    case 'input.assert': {
      if (!a.selector && a.text === undefined && a.visible === undefined) {
        return errResult(tool, 'InvalidArgument', 'selector, text or visible is required');
      }
      return null;
    }
    case 'input.sequence': {
      if (!Array.isArray(a.steps) || a.steps.length === 0 || a.steps.length > 64) {
        return errResult(tool, 'InvalidArgument', 'steps must be a non-empty array up to 64');
      }
      for (const s of a.steps) {
        if (!s || typeof s.tool !== 'string' || !s.tool.startsWith('input.') || s.tool === 'input.sequence') {
          return errResult(tool, 'InvalidArgument', 'each step must specify a non-sequence input.* tool');
        }
      }
      if (a.shot_out !== undefined) {
        const o = validateRelative(a.shot_out);
        if (!o.ok) return errResult(tool, 'InvalidPath', o.reason);
      }
      return null;
    }
    default:
      return errResult(tool, 'ToolNotFound', `unknown tool: ${tool}`);
  }
}

/** 审计行（JSONL，单行）；时间由调用方注入以保持核心纯逻辑。 */
export function auditLine(iso, tool, ok, code = null) {
  return JSON.stringify({ ts: iso, tool, ok: Boolean(ok), code }) + '\n';
}

/** 渲染 MCP initialize 响应。 */
export function initializeResult() {
  return {
    protocolVersion: PROTOCOL_VERSION,
    capabilities: { tools: {} },
    serverInfo: { name: 'zilt-agent-mcp', version: SERVER_VERSION },
  };
}
