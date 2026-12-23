import { createInterface } from 'node:readline';
import { HostClient } from './client.mjs';

/** 显式返回 MCP `content` 结构（一般 handler 直接返回 string 或任意 JSON 可序列化值即可）。 */
export function mcpResult(content) {
  return { content };
}

export function textContent(text) {
  return { content: [{ type: 'text', text: String(text) }] };
}

/** 类型化工具定义辅助。 */
export function defineTool(def) {
  if (!def || typeof def.name !== 'string' || typeof def.handler !== 'function') {
    throw new TypeError('tool requires string name and function handler');
  }
  return def;
}

/**
 * 创建 MCP stdio 插件服务器（内存可测；`listen()` 接真实 stdin/stdout）。
 *
 * 与宿主的契约（对齐 `plugin_host.zig` / `plugin_node_entry.zig`）：
 * - 每个响应单行 JSON（`JSON.stringify` 输出天然单行）；
 * - `tools/list` 的工具名必须与 manifest `provides.commands` 一致（宿主装载时校验）；
 * - 宿主事件通知 `zilt/host-event`（params = `{event, payload}`）触发 `onEvent` 与订阅回调；
 * - 插件事件通过 `ctx.emit(event, payload)` 发出 `zilt/plugin-event`（需在 `provides.events` 白名单内）。
 */
export function createPluginServer(options) {
  const {
    name,
    version = '0.1.0',
    protocolVersion = '2024-11-05',
    tools = [],
    onEvent = null,
    writeLine = (line) => process.stdout.write(line + '\n'),
  } = options || {};
  if (typeof name !== 'string' || !name) throw new TypeError('plugin server requires non-empty name');

  const host = options.host || new HostClient({ writeLine });
  const toolMap = new Map();
  for (const t of tools) {
    if (!t || typeof t.name !== 'string' || typeof t.handler !== 'function') {
      throw new TypeError('every tool needs name and handler');
    }
    toolMap.set(t.name, t);
  }

  const ctx = {
    host,
    emit(event, payload) {
      writeLine(JSON.stringify({ jsonrpc: '2.0', method: 'zilt/plugin-event', params: { event, payload } }));
    },
    log(...args) {
      process.stderr.write(args.map((a) => (typeof a === 'string' ? a : JSON.stringify(a))).join(' ') + '\n');
    },
  };

  function reply(id, result) {
    writeLine(JSON.stringify({ jsonrpc: '2.0', id, result }));
  }
  function replyError(id, code, message) {
    writeLine(JSON.stringify({ jsonrpc: '2.0', id, error: { code, message } }));
  }

  async function handleMessage(msg) {
    if (!msg || typeof msg !== 'object') return;
    // 宿主事件：同时通知 HostClient 订阅者（on / onEvent）与插件级 onEvent
    if (msg.method === 'zilt/host-event') {
      host.handleMessage(msg);
      if (onEvent) await onEvent(msg.params?.event, msg.params?.payload, ctx);
      return;
    }
    // 宿主对插件反向 RPC 的回包 → 交给 HostClient 匹配 pending Promise
    if (host.handleMessage(msg)) return;
    if (msg.id === undefined || msg.id === null || typeof msg.method !== 'string') {
      return; // 通知一律不回包
    }

    const id = msg.id;
    try {
      if (msg.method === 'initialize') {
        reply(id, {
          protocolVersion,
          capabilities: { tools: {} },
          serverInfo: { name, version },
        });
      } else if (msg.method === 'ping') {
        reply(id, {});
      } else if (msg.method === 'tools/list') {
        reply(id, {
          tools: tools.map((t) => ({
            name: t.name,
            description: t.description || '',
            inputSchema: t.inputSchema || { type: 'object' },
          })),
        });
      } else if (msg.method === 'tools/call') {
        const toolName = msg.params?.name;
        const tool = toolMap.get(toolName);
        if (!tool) {
          replyError(id, -32601, `unknown tool ${toolName}`);
          return;
        }
        const args = msg.params?.arguments ?? {};
        const out = await tool.handler(args, ctx);
        if (out && typeof out === 'object' && Array.isArray(out.content)) {
          reply(id, { content: out.content });
        } else {
          const text = typeof out === 'string' ? out : (out === undefined ? '' : JSON.stringify(out));
          reply(id, { content: [{ type: 'text', text }] });
        }
      } else {
        replyError(id, -32601, `method not found: ${msg.method}`);
      }
    } catch (err) {
      replyError(id, typeof err?.code === 'number' && err.code < -32000 ? err.code : -32603, err?.message || String(err));
    }
  }

  async function handleLine(line) {
    const t = String(line).trim();
    if (!t) return;
    let msg;
    try { msg = JSON.parse(t); } catch { return; }
    await handleMessage(msg);
  }

  /** 接入 stdin/stdout 行循环（返回 readline 实例，便于调用方监听 close）。 */
  function listen({ input = process.stdin } = {}) {
    const rl = createInterface({ input, crlfDelay: Infinity });
    // 必须按行独立派发：工具 handler 内阻塞等待宿主反向 RPC 回包时，
    // 回包行若排在 tools/call 之后会自死锁（writeLine 单次写整行 JSON，原子不串行）。
    rl.on('line', (line) => {
      handleLine(line).catch((err) => ctx.log('server line error', err));
    });
    return rl;
  }

  return { name, version, host, tools: tools.map((t) => ({ name: t.name, description: t.description || '', inputSchema: t.inputSchema || { type: 'object' } })), handleLine, handleMessage, listen };
}

/** 一步创建并监听 stdin（退出码随 stdin EOF / 宿主断开自然结束）。 */
export function servePlugin(options) {
  const server = createPluginServer(options);
  const rl = server.listen({ input: options?.input || process.stdin });
  if (options?.exitOnClose !== false) rl.on('close', () => process.exit(0));
  return server;
}
