/** `@zilt/plugin-sdk` 公共类型（Node ≥ 18.18，零外部类型依赖）。 */

export type Platform = 'windows' | 'linux' | 'macos';
export type SandboxRequirement = 'optional' | 'required';
export type FsScope = 'appData' | 'appLocalData' | 'appConfig' | 'appCache' | 'resource' | string;

export type BinaryData = string | Uint8Array;

export interface FsReadOptions {
  scope: FsScope;
  path: string;
  offset?: number;
  len?: number;
  timeoutMs?: number;
}

export interface FsWriteOptions {
  scope: FsScope;
  path: string;
  data: BinaryData;
  append?: boolean;
  timeoutMs?: number;
}

export interface FsPathOptions {
  scope: FsScope;
  path: string;
  timeoutMs?: number;
}

export interface FsEntry {
  name: string;
  kind: 'dir' | 'file' | string;
  size: number;
}

export interface FsStat {
  kind: 'dir' | 'file' | string;
  size: number;
}

export interface HttpRequestOptions {
  method?: string;
  url: string;
  headers?: Record<string, string>;
  body?: BinaryData;
  timeout_ms?: number;
  stream?: boolean;
  timeoutMs?: number;
}

export interface HttpResponse {
  status: number;
  headers: Record<string, string> | null;
  body: Uint8Array;
  text: string;
  len: number;
}

export class HostRpcError extends Error {
  constructor(message: string, code?: number, data?: unknown);
  code: number;
  reason: string;
  data?: unknown;
}

export class ManifestValidationError extends Error {
  constructor(errors: string[]);
  errors: string[];
}

export interface FsClient {
  read(opts: FsReadOptions): Promise<{ data: Uint8Array; len: number }>;
  readText(opts: FsReadOptions): Promise<string>;
  write(opts: FsWriteOptions): Promise<{ written: number }>;
  list(opts: FsPathOptions): Promise<FsEntry[]>;
  stat(opts: FsPathOptions): Promise<FsStat>;
}

export interface HttpClient {
  request(opts: HttpRequestOptions): Promise<HttpResponse>;
  get(url: string, opts?: Omit<HttpRequestOptions, 'url' | 'method'>): Promise<HttpResponse>;
  post(url: string, body?: BinaryData, opts?: Omit<HttpRequestOptions, 'url' | 'method'>): Promise<HttpResponse>;
}

export interface SettingsClient<TSchema = Record<string, unknown>> {
  get<K extends Extract<keyof TSchema, string>>(key: K, opts?: { timeoutMs?: number }): Promise<TSchema[K]>;
  set<K extends Extract<keyof TSchema, string>>(key: K, value: TSchema[K], opts?: { timeoutMs?: number }): Promise<TSchema[K]>;
  all(opts?: { timeoutMs?: number }): Promise<Partial<TSchema>>;
}

export interface HostClientOptions<TSchema = Record<string, unknown>> {
  writeLine?: (line: string) => void;
  idStart?: number;
  timeoutMs?: number;
  onEvent?: (event: string | undefined, payload: unknown, params: unknown) => void;
}

export class HostClient<TSchema = Record<string, unknown>> {
  constructor(options?: HostClientOptions<TSchema>);
  fs: FsClient;
  http: HttpClient;
  settings: SettingsClient<TSchema>;
  request(method: string, params?: Record<string, unknown>, opts?: { timeoutMs?: number }): Promise<any>;
  on(event: string, listener: (payload: any, params?: any) => void): () => void;
  handleLine(line: string): boolean;
  handleMessage(msg: unknown): boolean;
}

export function createHostClient<TSchema = Record<string, unknown>>(options?: HostClientOptions<TSchema>): HostClient<TSchema>;

export interface ToolContext<TSchema = Record<string, unknown>> {
  host: HostClient<TSchema>;
  emit(event: string, payload?: unknown): void;
  log(...args: unknown[]): void;
}

export interface ToolDefinition<A = any, R = unknown, TSchema = Record<string, unknown>> {
  name: string;
  description?: string;
  inputSchema?: Record<string, unknown>;
  handler(args: A, ctx: ToolContext<TSchema>): R | Promise<R>;
}

export function defineTool<A = any, R = unknown, TSchema = Record<string, unknown>>(def: ToolDefinition<A, R, TSchema>): ToolDefinition<A, R, TSchema>;
export function mcpResult(content: Array<Record<string, unknown>>): { content: Array<Record<string, unknown>> };
export function textContent(text: string): { content: Array<{ type: 'text'; text: string }> };

export interface PluginServerOptions<TSchema = Record<string, unknown>> {
  name: string;
  version?: string;
  protocolVersion?: string;
  tools?: Array<ToolDefinition<any, any, TSchema>>;
  onEvent?: (event: string | undefined, payload: unknown, ctx: ToolContext<TSchema>) => void | Promise<void>;
  writeLine?: (line: string) => void;
  host?: HostClient<TSchema>;
}

export interface PluginServer {
  name: string;
  version: string;
  host: HostClient;
  tools: Array<{ name: string; description: string; inputSchema: Record<string, unknown> }>;
  handleLine(line: string): Promise<void>;
  handleMessage(msg: unknown): Promise<void>;
  listen(options?: { input?: NodeJS.ReadableStream }): NodeJS.EventEmitter;
}

export function createPluginServer(options: PluginServerOptions): PluginServer;
export function servePlugin(options: PluginServerOptions & { input?: NodeJS.ReadableStream; exitOnClose?: boolean }): PluginServer;

export interface CommandSpec {
  name: string;
  input?: Record<string, unknown>;
  output?: Record<string, unknown>;
}

export interface EventSpec {
  name: string;
  payload?: Record<string, unknown>;
}

export interface ZiltPluginManifest {
  name: string;
  version: string;
  description?: string;
  platforms?: Platform[];
  entry: { windows?: string; linux?: string; macos?: string };
  provides?: {
    commands?: Array<string | CommandSpec>;
    events?: Array<string | EventSpec>;
  };
  subscribes?: string[];
  sandbox?: SandboxRequirement;
  permissions?: { fs?: string[]; http?: string[] } & Record<string, unknown>;
  contributes?: {
    settings?: Record<string, unknown>;
    menus?: Array<Record<string, unknown>>;
  };
}

export function validPluginName(name: unknown): boolean;
export function validIdent(s: unknown): boolean;
export function validateManifest(m: unknown): { ok: boolean; errors: string[] };
export function defineManifest<T extends ZiltPluginManifest>(m: T): T;
export function buildManifest(spec: {
  name: string;
  version?: string;
  description?: string;
  platforms?: Platform[];
  entry?: ZiltPluginManifest['entry'];
  entryFile?: string;
  commands?: Array<string | CommandSpec>;
  events?: Array<string | EventSpec>;
  subscribes?: string[];
  sandbox?: SandboxRequirement;
  permissions?: ZiltPluginManifest['permissions'];
  settingsSchema?: Record<string, unknown>;
  menus?: Array<Record<string, unknown>>;
}): ZiltPluginManifest;

export interface TestCallSpec {
  name: string;
  arguments?: unknown;
  expect?: unknown;
  expectText?: string;
  expectError?: string;
  expect_text?: string;
  expect_error?: string;
  timeoutMs?: number;
}

export function parseTestSpec(input: string | { calls: TestCallSpec[] }): Array<Required<Pick<TestCallSpec, 'name'>> & TestCallSpec>;
export function matchesExpect(expected: unknown, actual: unknown): boolean;

export interface MockHost {
  handle(method: string, params?: Record<string, unknown>): Promise<{ ok: true; result: unknown } | { ok: false; message: string }>;
}

export function createMockHost(spec?: {
  files?: Record<string, string | Uint8Array>;
  fs?: Record<string, (params: any) => any>;
  http?: ((params: any) => any) | { routes?: Record<string, any> };
  httpRoutes?: Record<string, { status?: number; body?: string } | ((params: any) => any)>;
  settings?: Record<string, unknown>;
  settingsHandler?: (params: any) => any;
}): MockHost;

export function runPluginTests(
  target: string | { calls: TestCallSpec[] },
  options?: {
    mockHost?: MockHost;
    mock?: Parameters<typeof createMockHost>[0];
    manifest?: ZiltPluginManifest;
    entry?: string;
    dir?: string;
    timeoutMs?: number;
    quiet?: boolean;
  },
): Promise<{
  passed: number;
  failed: number;
  results: Array<{ name: string; ok: boolean; detail?: string }>;
  events: unknown[];
  failures: unknown[];
}>;
