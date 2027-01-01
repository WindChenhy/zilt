# 集成模式：SQLite、HTTP、Sidecar 与插件

用四种经过验证的模式把 Zilt 应用接入本地数据、远端服务、外部二进制与可插拔扩展。

本指南对应 Wails 3 的「集成模式：数据库 / REST API」以及 sidecar、插件选型内容，全部使用 Zilt 内置的 `sql` / `http` / `process` 与插件体系。

## 1. 先选型：四种集成方式

| 需求 | 推荐方式 | Zilt 能力 | 权限要求 |
|---|---|---|---|
| 本地结构化数据（列表、搜索、关联） | 内置 SQLite | `window.zilt.sql`（可切 MySQL / PostgreSQL） | `__zilt.sql` 或模板已有 `"*"` |
| 调用远端 HTTP/JSON API | 原生 HTTP 客户端 | `window.zilt.http.request / stream / upload` | capability `scopes` 里的 `http:` 规则 |
| 调用本机 CLI / 打包的 sidecar 二进制 | 子进程 | `project.zig` 的 `external_bin` + `window.zilt.process` | `scopes` 里的 `shell:<程序名>` |
| 第三方扩展、隔离执行、可单独发布的能力 | 插件（独立进程） | `Config.plugins` + `window.zilt.plugins` | 插件权限策略（见 [插件体系](/zh-tw/guide/plugins)） |

简单的业务 CRUD 优先写在 `src/commands.zig`（同进程、零序列化边界之外的开销）；需要独立生命周期/权限隔离/第三方分发时再考虑插件。

## 2. 本地数据：SQLite 仓储模式

把表结构与读写集中在一个前端模块里，组件只调用仓储函数。以「笔记」为例：

```ts
// frontend/src/lib/notesRepo.ts
export type NoteRow = {
  id: number;
  title: string;
  body: string;
  updated_at: number;
};

const DB = 'notes.db'; // SQLite 数据库文件

export async function initNotesDb(): Promise<void> {
  // 版本化迁移：只在版本提升时执行；成功后将 PRAGMA user_version 设为 version
  await window.zilt.sql.migrate(DB, 1, [
    `CREATE TABLE IF NOT EXISTS notes (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       title TEXT NOT NULL,
       body TEXT NOT NULL DEFAULT '',
       updated_at INTEGER NOT NULL,
       synced_at INTEGER,
       remote_id TEXT
     )`,
    `CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes(updated_at DESC)`,
  ]);
}

export async function listNotes(limit = 50, offset = 0): Promise<NoteRow[]> {
  return (await window.zilt.sql.query(
    DB,
    'SELECT id, title, body, updated_at FROM notes ORDER BY updated_at DESC LIMIT ? OFFSET ?',
    [limit, offset],
  )) as NoteRow[];
}

export async function searchNotes(keyword: string, limit = 50): Promise<NoteRow[]> {
  return (await window.zilt.sql.query(
    DB,
    'SELECT id, title, body, updated_at FROM notes WHERE title LIKE ? OR body LIKE ? ORDER BY updated_at DESC LIMIT ?',
    [`%${keyword}%`, `%${keyword}%`, limit],
  )) as NoteRow[];
}

export async function insertNote(title: string, body: string): Promise<number> {
  const res = await window.zilt.sql.execute(
    DB,
    'INSERT INTO notes (title, body, updated_at) VALUES (?, ?, ?)',
    [title, body, Date.now()],
  );
  return res.last_id;
}

export async function updateNote(id: number, title: string, body: string): Promise<void> {
  await window.zilt.sql.execute(DB, 'UPDATE notes SET title = ?, body = ?, updated_at = ? WHERE id = ?', [
    title,
    body,
    Date.now(),
    id,
  ]);
}

export async function deleteNote(id: number): Promise<void> {
  await window.zilt.sql.execute(DB, 'DELETE FROM notes WHERE id = ?', [id]);
}
```

要点：

- **迁移只增不改**：新增字段/索引就提升 `version` 并追加迁移语句，不要修改已发布版本的旧语句；
- **参数化查询**（`?` + params）防 SQL 注入，不要拼接 SQL 字符串；参数类型按 [数据存储、文件与网络 §3](/zh-tw/guide/data-storage-network) 的规则映射（number / string / null）；
- **查询只取需要的列 + LIMIT/OFFSET 分页**，配合 `updated_at DESC` 索引；
- 切远端数据库时只改第 1 参为 DSN、第 4 参传 `'mysql'` / `'postgresql'`，仓储层函数签名不变；
- 具体存储位置与 scope 行为以 [数据存储、文件与网络](/zh-tw/guide/data-storage-network) 为准；大文件/二进制不要塞进 SQLite BLOB，改用 `fs` 或对象存储。

## 3. 远端 API：HTTP 客户端模式

Zilt 的 `window.zilt.http` 由 Zig 后端发起请求，不受页面 CORS 限制，并且支持超时、代理与流式读写。

### 3.1 封装一个带超时与错误映射的 API 客户端

```ts
// frontend/src/lib/api.ts
export class ApiError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}

export async function apiFetch<T>(path: string, init: RequestInit = {}): Promise<T> {
  let res;
  try {
    res = await window.zilt.http.request({
      url: `https://api.example.com${path}`,
      method: init.method ?? 'GET',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json',
        ...(init.headers as Record<string, string> | undefined),
      },
      body: typeof init.body === 'string' ? init.body : undefined,
      timeout_ms: 15000,
      followRedirects: true,
    });
  } catch (e) {
    // 超时、DNS、连接失败、ACL 拒绝等在这里抛出
    throw new ApiError(0, `network error: ${String(e)}`);
  }
  if (res.status < 200 || res.status >= 300) {
    throw new ApiError(res.status, res.body.slice(0, 300));
  }
  return (res.body ? JSON.parse(res.body) : undefined) as T;
}

export async function getItems(): Promise<{ id: number; name: string }[]> {
  return apiFetch('/items');
}
```

### 3.2 重试与退避（只对幂等请求）

```ts
export async function retry<T>(fn: () => Promise<T>, times = 3): Promise<T> {
  let lastErr: unknown;
  for (let i = 0; i < times; i++) {
    try {
      return await fn();
    } catch (e) {
      lastErr = e;
      const status = e instanceof ApiError ? e.status : 0;
      const retryable = status === 0 || status === 429 || status >= 500;
      if (!retryable || i === times - 1) break;
      await new Promise((r) => setTimeout(r, 300 * 2 ** i)); // 300ms → 600ms → …
    }
  }
  throw lastErr;
}
```

### 3.3 大文件与安全

- 大下载用 `window.zilt.http.stream(opts, onChunk)` 分块处理进度；multipart 用 `http.upload`；可断点续传的分块上传用 `http.uploadResumable`（需传本地文件绝对路径，受 fs scope 校验）；
- ACL：在 `app_config.zig` 对应 capability 的 `scopes` 里显式声明 `"http:https://api.example.com/*"`，收紧后未匹配的 URL 会被拒绝（见 [安全模型与权限 ACL](/zh-tw/guide/security-acl)）；
- 生产环境**不要**设置 `insecureTls: true`（仅用于本地自签证书测试）；
- 令牌/凭据不要硬编码在前端源码里随 `frontend/dist` 内嵌分发——需要时由用户在设置页输入并存入 `window.zilt.store`，或由同进程 Zig 命令读取受保护的外部配置。

## 4. 外部工具：Sidecar 与子进程

需要调用本机 CLI（如 `git`、`ffmpeg`）或随应用分发的独立可执行文件时：

```ts
// 1) 用唯一 id 启动子进程；argv[0] 是程序名，path 是工作目录
await window.zilt.process.spawn({
  id: 1001,
  argv: ['git', 'status', '--short'],
  path: 'C:/work/my-repo',
});

// 2) 订阅该 id 的 stdout / stderr / 退出事件
const off = window.zilt.process.on(1001, (evt) => {
  console.log('process event:', evt);
});

// 3) 需要时列出或终止
const running = await window.zilt.process.list();
await window.zilt.process.kill(1001, 1);
off();
```

要点与陷阱：

- `id` 建议自己指定唯一正整数（多个进程不要依赖默认 `0`，否则事件会串号）；页面卸载时记得 `off()` 并终止不再需要的进程，避免孤儿进程；
- 权限：在 capability `scopes` 声明 `"shell:git"`（或具体可执行文件名）才会放行；
- 打包外部二进制：放到项目 `bin/<name>-<triple>` 并在 `src/project.zig` 的 `external_bin` 列出，`packaging-updates` 会随包分发（见 [快速开始](/zh-tw/guide/getting-started) 的 `external_bin`）；
- 需要复杂双向协议（大量 JSON-RPC 帧、独立崩溃隔离）时，优先做成 **Zilt 插件**，而不是自己管理裸进程的流解析。插件 manifest、权限策略与前端管理 API 见 [插件体系](/zh-tw/guide/plugins)。

## 5. 组合模式：本地优先 + 后台同步

典型业务：本地 SQLite 读写即时响应，网络可用时同步到远端 API。

```ts
// frontend/src/lib/sync.ts
import { apiFetch } from './api';

type PendingNote = { id: number; title: string; body: string };

export async function syncNotes(): Promise<{ pushed: number; failed: number }> {
  const pending = (await window.zilt.sql.query(
    'notes.db',
    'SELECT id, title, body FROM notes WHERE synced_at IS NULL ORDER BY id LIMIT 100',
  )) as PendingNote[];

  let pushed = 0;
  let failed = 0;
  for (const note of pending) {
    try {
      const remote = await apiFetch<{ id: string }>('/notes', {
        method: 'POST',
        body: JSON.stringify({ title: note.title, body: note.body }),
      });
      await window.zilt.sql.execute(
        'notes.db',
        'UPDATE notes SET synced_at = ?, remote_id = ? WHERE id = ?',
        [Date.now(), remote.id, note.id],
      );
      pushed += 1;
    } catch {
      failed += 1; // 保持 synced_at 为空，下次继续重试
    }
  }
  return { pushed, failed };
}
```

- 本地写入永远不等网络；同步失败只记录待同步状态，不阻塞 UI；
- 批量同步一次只取 `LIMIT 100`，避免长事务与内存峰值；
- 同步进度可以用通道/事件通知页面（见 [性能优化](/zh-tw/guide/performance) 与 [命令与前后端 IPC](/zh-tw/guide/commands-ipc)）；
- 冲突策略（以谁为准、更新时间/版本号比较）要显式定义，不要默认“后写覆盖”。

## 6. 最佳实践与检查清单

**✅ 应该做**

- CRUD 用参数化 SQL + 分页 + 只读必要列；schema 变更走版本化 `migrate`；
- HTTP 统一封装：超时、状态码映射、仅幂等请求重试退避、错误有用户可读提示；
- ACL 白名单最小化：`http:` 精确到域，`shell:` 精确到程序名；
- 子进程用唯一 id、记得监听与清理；复杂扩展做成插件；
- 同步/离线场景显式设计冲突与重试策略，批量分页处理。

**❌ 不应该做**

- 不要拼 SQL 字符串或用 `insecureTls: true` 上生产；
- 不要把 API 令牌/密钥写死进会内嵌进前端包的代码；
- 不要在 `invoke` 里一次返回整表或整段外部进程输出；
- 不要依赖 `process.spawn` 的默认 id，也不要忘记 `off()` / `kill()`；
- 不要让网络失败阻塞本地核心操作。

**检查清单**

- [ ] 数据表/索引有版本化迁移，查询已分页并带参数
- [ ] 远端 API 有统一的超时、错误映射与重试策略
- [ ] capability `scopes` 已显式声明 `http:` / `shell:` 规则并通过收紧 ACL 回归
- [ ] 子进程有唯一 id、事件解绑与异常退出处理；sidecar 已配置 `external_bin`
- [ ] 离线/同步失败路径可恢复，冲突策略明确
- [ ] 敏感配置未进入前端构建产物

## 7. 后续步骤

- SQLite / 文件 / HTTP / 子进程 API 细节：[数据存储、文件与网络](/zh-tw/guide/data-storage-network)
- 插件 manifest 与权限：[插件体系](/zh-tw/guide/plugins)
- 权限收敛与排查：[安全模型与权限 ACL](/zh-tw/guide/security-acl)
- 性能与带宽优化：[性能优化](/zh-tw/guide/performance) · 返回 [教程总览](/zh-tw/guide/tutorials)
