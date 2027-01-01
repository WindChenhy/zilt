# 性能优化

让 Zilt 应用启动更快、IPC 更轻、内存更稳、安装包更小。

本指南参考 Wails 3 的「性能优化」组织方式（前端 / 后端 / 内存 / 事件 / 构建 / 性能分析），示例全部对应 Zilt 的 `window.zilt` 能力与 Zig 命令模型。

## 1. 前端优化

### 包体积

前端产物会直接内嵌进二进制（`zig build frontend` → `frontend/dist`），**`frontend/dist` 每多 1 MB，安装包就大约多 1 MB**。构建前先看体积：

```sh
cd frontend && npm run build
du -sh dist        # Windows: Get-ChildItem dist -Recurse | Measure-Object Length -Sum
```

Vite 项目（React / Vue / Svelte / Solid / Preact / Angular 模板）可做的裁剪：

```ts
// frontend/vite.config.ts（模板已带 @vitejs/plugin-react 等，按需合并）
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  build: {
    target: 'es2022',
    sourcemap: false, // 生产包不需要 source map
    rollupOptions: {
      output: {
        manualChunks: {
          vendor: ['react', 'react-dom'], // 框架代码单独分包，利于缓存与增量更新
        },
      },
    },
  },
  esbuild: {
    drop: ['console', 'debugger'], // 去掉调试输出（保留 error 时改为 pure: ['console.log']）
  },
});
```

### 代码拆分与懒加载

首屏只加载首屏需要的代码，把设置页、图表、编辑器等重模块按路由/交互懒加载：

```tsx
import { lazy, Suspense } from 'react';

const Settings = lazy(() => import('./Settings'));

export function Shell() {
  return (
    <Suspense fallback={<p>加载设置…</p>}>
      <Settings />
    </Suspense>
  );
}
```

### 静态资源

- 图片优先使用 WebP / SVG，并在构建前压缩；确认不会把几十 MB 的原始素材放进 `frontend/public/`（它们会被原样拷进 `dist` 并内嵌）；
- 大文件不要用 base64 塞进 JS/CSS；需要读取本地大文件时用 `window.zilt.fs.readStream` 分块或 `window.zilt.http.uploadResumable` 断点续传；
- 字体只保留用到的字重/子集，避免打包整套中文字体。

## 2. 后端命令与 IPC

Vue/React 页面与 Zig 之间走的是 WebView IPC（JSON 序列化），**每次 `invoke` 的成本与参数/返回体的体积成正比**。

### 分页与投影，别一次返回全部数据

```ts
// ❌ 不好：把全部笔记一次拉回前端
const all = await window.zilt.invoke('listNotes', {});

// ✅ 好：分页 + 只查需要的列（SQLite 示例，schema 见数据指南 §3）
const page = 1;
const size = 50;
const rows = await window.zilt.sql.query(
  'app.db',
  'SELECT id, title, updated_at FROM notes ORDER BY updated_at DESC LIMIT ? OFFSET ?',
  [size, (page - 1) * size],
);
```

Zig 命令同理：入参带 `limit` / `offset` / `cursor`，返回 `{ items, next_cursor, total }`，不要返回整个表或整段日志。

### 长任务拆分与流式进度

同步命令在返回前持续执行，页面只能等到 Promise 完成且 UI 会显得卡顿。把长任务拆成「启动 + 通道推送进度」：

```js
// 前端：创建带背压的通道，把 channel id 交给 Zig
const ch = window.zilt.channel.create({
  maxInFlight: 16,
  onmessage: (data, seq) => renderProgress(data),
  onclose: (err) => { if (err) showError(err); },
});
await window.zilt.invoke('exportAll', { channel_id: ch.id });
```

```zig
// Zig：分块推送进度/结果，最后关闭通道（完整 API 见命令与 IPC §4）
pub fn exportAll(ctx: Context, args: struct { channel_id: u32 }) !void {
    var seq: u32 = 0;
    while (seq < total_chunks) : (seq += 1) {
        // 只处理一块，避免一次性构造巨大返回值
        const payload = try buildChunk(ctx.allocator, seq);
        ctx.channelSendText(args.channel_id, seq, payload);
    }
    ctx.channelClose(args.channel_id, null);
}
```

- 二进制数据用 `ctx.channelSendBinary` / `channelSendBinary` 或 `ctx.postBinary`，避免 JSON/base64 膨胀；
- 上行/下行都支持 `maxInFlight` 背压（`window.zilt.channel.create({ maxInFlight })` + 后端 `ctx.channelCredit(id, n)`），消费者慢时不会把内存撑爆；
- 下行帧带 FNV-1a32 校验，校验失败会触发 `onclose('checksum')`。

### 缓存昂贵结果

- 只读的配置、解析后的模板、索引表在内存中缓存；变更时失效（例如基于文件修改时间或版本号）；
- 不要为了“缓存”把无界数据塞进模块级全局变量——模块级容器会跟随进程常驻（见下一节）；
- 相同请求可合并：前端对同一 key 的并发请求做单飞（in-flight promise 复用）。

## 3. 内存优化

- **返回给前端的动态字符串用 `ctx.allocator` 分配**，不要返回函数栈缓冲或手写 `malloc` 后失去所有权；
- 长时间运行的长任务/插件/后台状态中，手动申请的内存要成对释放；在测试里用 `std.testing.allocator` 运行相关逻辑，测试结束会自动报告泄漏；
- 模块级容器（`ArrayList` / `HashMap` / 缓存）必须有上限或清理策略，避免用户长时间使用后只增不减；
- 前端侧：`URL.createObjectURL` 用完 `revokeObjectURL`；`window.zilt.channel` / 事件监听在页面卸载（`beforeunload`）或组件卸载时 `close()` / 解绑，避免重复注册导致回调堆积；
- 大数组渲染（日志、表格）只保留可见窗口（虚拟列表），不要把十万行全部挂到 DOM。

## 4. 事件与流优化

- **高频输入防抖 / 节流**：输入框、滚动、窗口 resize 不要每次触发都 `invoke`；用防抖（停止输入后再调用）或节流（固定窗口一次）：

```js
let timer;
input.addEventListener('input', (e) => {
  clearTimeout(timer);
  timer = setTimeout(() => {
    window.zilt.invoke('noteStats', { content: e.target.value });
  }, 120); // 例如笔记教程的统计防抖
});
```

- **批量更新状态**：多帧 `emit` 合并为一帧数组（`ctx.emit('progress', .{ .items = batch })`），减少 IPC 往返与前端重渲染次数；
- **优先事件而不是轮询**：后端状态变化用 `ctx.emit` / 通道推送，不要让前端 `setInterval` 反复 `invoke`；
- **按需订阅**：`window.zilt.on('event', cb)` 在不需要时取消订阅；只给确实需要的窗口派发（`ctx.emitTo` 指定窗口）。
- 下载/上传进度本身有节流：`http.upload` 在 Windows 约 10Hz 真实进度，Linux（libsoup3）只有 0/total 两帧粗粒度进度——进度条要做不确定态兜底（见 [数据存储、文件与网络 §4](/zh-tw/guide/data-storage-network)）。

## 5. 构建与运行优化

- `zig build run` 默认是 **Debug** 构建（编译快、带完整调试检查，但运行慢）；性能对比/压测请用 Release：

```sh
zig build -Doptimize=ReleaseFast run
zig build -Doptimize=ReleaseSafe run
```

- 分发产物（`zig build bundle` / `pack` 使用的 `rel_app`）在模板 `build.zig` 中固定为 `.ReleaseSafe`：保留边界/溢出/未定义行为检查，性能接近 ReleaseFast，是桌面分发的稳妥默认；
- 体积极度敏感时可把 `build.zig` 里 `rel_app_mod` 的 `.optimize = .ReleaseSafe` 改为 `.ReleaseSmall`（会牺牲部分速度，改完请回归全部功能并重新压测）；
- 减少内嵌资产：`frontend/dist` 体积直接决定二进制大小；不需要的文件不要放进 `frontend/public/` 或 `frontend.dist` 目录；
- 打包外部二进制（sidecar）放 `bin/<name>-<triple>` 并用 `external_bin` 声明，不要内嵌进主程序（见快速开始的 `external_bin`）。

## 6. 性能分析

先测量，再优化。常用手段：

| 层面 | 工具 |
|---|---|
| 前端渲染 / JS 执行 / 内存快照 | `await window.zilt.webview.devtools()` 打开 DevTools 的 Performance / Memory 面板；Windows 可进一步用 `window.zilt.webview.cdp` 脚本化采集 |
| 页内元素定位与布局检查 | `window.zilt.inspector.*`（元素检查器） |
| Zig 后端 | 用 `zig build -Doptimize=ReleaseFast` 复现；在测试里用 `std.testing.allocator` 检查泄漏；Windows 可用 Visual Studio / WPR（ETW），macOS 用 Instruments（Time Profiler / Allocations），Linux 用 `perf` / `valgrind --tool=massif` |
| IPC 往返次数与体积 | 在命令/事件入口临时打日志（`zilt.log.print`）或用 `window.zilt.log` 计数，统计调用频率与 payload 大小 |
| 包体积 | 对比 `frontend/dist` 总体积与 `zig build bundle`/`pack` 产物大小；改动前后各测一次 |

## 7. 最佳实践

**✅ 应该做**

- 先量化瓶颈（DevTools / 计时日志 / 产物大小），再针对性优化；
- 大结果集分页、只查需要的列、流式传输大文件；
- 高频事件防抖/节流、合并批量更新、用事件代替轮询；
- 给模块级缓存设上限并在测试里用 `std.testing.allocator` 查泄漏；
- 裁剪前端依赖与静态资源，发布前看 `frontend/dist` 大小；
- 压测与发布用 Release 构建，日常开发保留 Debug 的可调试性。

**❌ 不应该做**

- 不要一次性把整张表/整个文件/整段日志通过 `invoke` 返回；
- 不要在主线程同步命令里做耗时数秒的重计算再返回（改用通道分块/进度）；
- 不要用 `setInterval` 轮询后端状态；
- 不要为了“快”而关闭安全校验（`insecureTls` 仅限本地自签测试，生产严禁开启）；
- 不要在 `zig build run`（Debug）下得性能结论；
- 不要无上限地往模块级全局容器里塞数据。

## 8. 性能检查清单

- [ ] `frontend/dist` 体积已检查，未使用依赖/大图/整套字体已剔除
- [ ] 首屏非必要模块已懒加载
- [ ] 列表/查询命令已分页，SQL 只查需要的列
- [ ] 长任务用通道分块 + 进度推送，并设置了 `maxInFlight` 背压
- [ ] 高频输入/滚动/事件已防抖或节流，批量更新已合并
- [ ] 模块级容器有上限/清理策略，测试无内存泄漏
- [ ] 已在 Release 构建下复测关键路径
- [ ] 已用 DevTools / OS profiler 验证优化收益

## 9. 后续步骤

- 命令、事件、通道与 WML 全量 API：[命令与前后端 IPC](/zh-tw/guide/commands-ipc)
- 文件/网络/数据库接口细节：[数据存储、文件与网络](/zh-tw/guide/data-storage-network)
- 错误排查与日志调试：[测试、日志与调试](/zh-tw/guide/testing-debugging)
- 打包与更新：[打包、签名与自动更新](/zh-tw/guide/packaging-updates) · 返回 [教程总览](/zh-tw/guide/tutorials)
