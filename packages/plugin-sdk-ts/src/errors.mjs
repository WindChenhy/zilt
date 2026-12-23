/** 宿主反向 RPC 返回的错误（`error.message` 即稳定错误名，如 ScopeDenied / NotFound）。 */
export class HostRpcError extends Error {
  constructor(message, code = -32010, data) {
    super(message || 'host error');
    this.name = 'HostRpcError';
    /** JSON-RPC error code（Zilt 宿主反向 RPC 恒为 -32010） */
    this.code = code;
    /** 稳定错误名（等于 message，语义化别名便于 TS 使用） */
    this.reason = message || 'host error';
    if (data !== undefined) this.data = data;
  }
}

/** manifest 校验失败（`errors` 为全部错误列表，不遇首个错误即停）。 */
export class ManifestValidationError extends Error {
  constructor(errors) {
    super(`invalid zilt-plugin.json: ${errors.join('; ')}`);
    this.name = 'ManifestValidationError';
    this.errors = [...errors];
  }
}
