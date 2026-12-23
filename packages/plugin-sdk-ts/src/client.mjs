import { HostRpcError } from './errors.mjs';

const enc = new TextEncoder();
const dec = new TextDecoder();

function toBase64(data) {
  if (data === undefined || data === null) return '';
  const buf = data instanceof Uint8Array ? data : enc.encode(String(data));
  return Buffer.from(buf).toString('base64');
}

function fromBase64(b64) {
  const buf = Buffer.from(b64 || '', 'base64');
  return new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
}

/**
 * 类型化反向 RPC 客户端（`zilt/fs` / `zilt/http` / `zilt/settings`）与宿主事件分发。
 * 与插件 stdio 循环配合：`handleLine` 处理来自宿主的行（回包或 `zilt/host-event`）。
 */
export class HostClient {
  constructor(options = {}) {
    const write = options.writeLine || ((line) => process.stdout.write(line + '\n'));
    this._writeLine = write;
    this._seq = (options.idStart ?? 900000) | 0;
    this._pending = new Map();
    this._listeners = new Map();
    this.onEvent = options.onEvent || null;
    this.defaultTimeoutMs = options.timeoutMs ?? 0; // 0 = 不超时（宿主请求可能阻塞 UI 授权弹窗）

    this.fs = {
      /** 读取文件 → `{ data: Uint8Array, len }` */
      read: async (opts) => {
        const p = { op: 'read', scope: opts.scope, path: opts.path };
        if (opts.offset !== undefined) p.offset = opts.offset;
        if (opts.len !== undefined) p.len = opts.len;
        const res = await this.request('zilt/fs', p, opts);
        return { data: fromBase64(res?.data_b64), len: Number(res?.len ?? 0) };
      },
      /** 读取 UTF-8 文本（非 UTF-8 场景用 `read`） */
      readText: async (opts) => {
        const r = await this.fs.read(opts);
        return dec.decode(r.data);
      },
      /** 写入文件（`data` 支持 string / Uint8Array） → `{ written }` */
      write: (opts) => {
        const p = { op: 'write', scope: opts.scope, path: opts.path, data_b64: toBase64(opts.data) };
        if (opts.append !== undefined) p.append = !!opts.append;
        return this.request('zilt/fs', p, opts);
      },
      /** 列目录 → `FsEntry[]`（`{name, kind: 'dir'|'file', size}`） */
      list: async (opts) => {
        const res = await this.request('zilt/fs', { op: 'list', scope: opts.scope, path: opts.path }, opts);
        return Array.isArray(res?.entries) ? res.entries : [];
      },
      /** 元信息 → `{ kind: 'dir'|'file', size }` */
      stat: (opts) => this.request('zilt/fs', { op: 'stat', scope: opts.scope, path: opts.path }, opts),
    };

    this.http = {
      /** 发 HTTP 请求 → `{ status, headers, body: Uint8Array, text, len }` */
      request: async (opts) => {
        const p = { method: (opts.method || 'GET').toUpperCase(), url: opts.url };
        if (opts.headers && Object.keys(opts.headers).length > 0) p.headers = { ...opts.headers };
        if (opts.body !== undefined && opts.body !== null && opts.body !== '') p.body_b64 = toBase64(opts.body);
        if (opts.timeout_ms !== undefined) p.timeout_ms = opts.timeout_ms;
        if (opts.stream !== undefined) p.stream = !!opts.stream;
        const res = await this.request('zilt/http', p, opts);
        const body = fromBase64(res?.body_b64);
        return {
          status: Number(res?.status ?? 0),
          headers: res?.headers ?? null,
          body,
          len: Number(res?.len ?? body.byteLength),
          text: dec.decode(body),
        };
      },
      get: (url, opts = {}) => this.http.request({ ...opts, method: 'GET', url }),
      post: (url, body, opts = {}) => this.http.request({ ...opts, method: 'POST', url, body }),
    };

    this.settings = {
      /** 单键读 → schema 中的值类型（解析宿主 `{value}` 包装） */
      get: async (key, opts) => {
        const res = await this.request('zilt/settings', { action: 'get', key }, opts);
        return res?.value;
      },
      /** 单键写 → 写入后的值 */
      set: async (key, value, opts) => {
        const res = await this.request('zilt/settings', { action: 'set', key, value }, opts);
        return res?.value;
      },
      /** 全量读 → `{ [key]: value }` */
      all: async (opts) => {
        const res = await this.request('zilt/settings', { action: 'all' }, opts);
        return res?.values ?? {};
      },
    };
  }

  /** 发一条底层 JSON-RPC 请求。 */
  request(method, params = {}, opts = {}) {
    const id = ++this._seq;
    const timeoutMs = opts.timeoutMs ?? this.defaultTimeoutMs;
    return new Promise((resolve, reject) => {
      const timer = timeoutMs > 0
        ? setTimeout(() => {
            this._pending.delete(id);
            reject(new HostRpcError(`host request timeout: ${method}`, -32000));
          }, timeoutMs)
        : null;
      this._pending.set(id, { resolve, reject, timer });
      try {
        this._writeLine(JSON.stringify({ jsonrpc: '2.0', id, method, params }));
      } catch (err) {
        if (timer) clearTimeout(timer);
        this._pending.delete(id);
        reject(err);
      }
    });
  }

  /** 订阅宿主事件（manifest 需声明 `subscribes` 才会收到对应事件）。 */
  on(event, listener) {
    if (!this._listeners.has(event)) this._listeners.set(event, new Set());
    this._listeners.get(event).add(listener);
    return () => this._listeners.get(event)?.delete(listener);
  }

  /**
   * 处理来自宿主的一行文本；返回 true 表示该行已被消费（回包或 `zilt/host-event`）。
   */
  handleLine(line) {
    const t = String(line).trim();
    if (!t) return false;
    let msg;
    try { msg = JSON.parse(t); } catch { return false; }
    return this.handleMessage(msg);
  }

  /** 处理已解析的宿主消息对象。 */
  handleMessage(msg) {
    if (!msg || typeof msg !== 'object') return false;
    if (msg.id !== undefined && msg.method === undefined) {
      const entry = this._pending.get(msg.id);
      if (!entry) return true;
      this._pending.delete(msg.id);
      if (entry.timer) clearTimeout(entry.timer);
      if (msg.error) {
        const message = typeof msg.error === 'object' ? msg.error.message : String(msg.error);
        const code = typeof msg.error === 'object' ? (msg.error.code ?? -32010) : -32010;
        entry.reject(new HostRpcError(message || 'host error', code));
      } else {
        entry.resolve(msg.result);
      }
      return true;
    }
    if (msg.method === 'zilt/host-event') {
      const ev = msg.params?.event;
      const payload = msg.params?.payload;
      if (this.onEvent) this.onEvent(ev, payload, msg.params);
      const set = this._listeners.get(ev);
      if (set) for (const fn of [...set]) fn(payload, msg.params);
      return true;
    }
    return false;
  }
}

export function createHostClient(options) {
  return new HostClient(options);
}
