# 测试、日志与调试

用 `zig test`、Vitest、`zilt shot`、DevTools 与 `zilt.log` 为 Zilt 应用建立可重复的测试与排障闭环。

本指南对应 Wails 3 的「调试 / 测试 / 端到端测试 / panic 处理」几篇指南，但全部落在 Zilt 的 Zig + 原生 WebView 工具链上。

## 1. 分层测试策略

| 层次 | 测什么 | 工具 | 是否需要图形环境 |
|---|---|---|---|
| 纯逻辑单测 | 字数统计、解析、校验、分页计算 | `zig test`（Zig 标准测试） | 否 |
| 框架/工具链回归 | 修改了 vendored 的 `src/zilt/`、`build.zig` 或 `templates/` 时 | `zig build test` | 否 |
| 前端单测 | 组件纯函数、状态 reducer、绑定调用参数 | Vitest + 模拟绑定 / `window.zilt` | 否 |
| 端到端冒烟 | 应用能启动、首屏渲染、真实 IPC 往返 | `zilt shot`、自测退出模式、`zilt mcp` | 是（Linux CI 用 `xvfb-run`） |

原则：**把能脱离 WebView 的逻辑下沉到可 `zig test` 的纯 Zig 模块或纯 JS/TS 函数**，命令层与 UI 层只做薄适配。这样绝大多数回归不需要拉起窗口。

## 2. 后端单元测试（`zig test`）

不要在 `src/commands.zig` 里堆业务逻辑——把纯函数拆到独立文件，命令只做参数解包与调用。例如把 [笔记应用教程](/zh-tw/guide/tutorial-notes) 的统计逻辑抽到 `src/note_stats.zig`：

```zig
const std = @import("std");

pub const Stats = struct { chars: u32, words: u32 };

/// 统计非空白字符数与词数（CJK 宽字符按单字计词）。
pub fn count(text: []const u8) Stats {
    var chars: u32 = 0;
    var words: u32 = 0;
    var in_word = false;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |cp| {
        const is_space = cp == ' ' or cp == '\t' or cp == '\n' or cp == '\r';
        if (is_space) {
            in_word = false;
            continue;
        }
        chars += 1;
        if (cp < 0x80) {
            if (!in_word) {
                words += 1;
                in_word = true;
            }
        } else {
            words += 1;
            in_word = false;
        }
    }
    return .{ .chars = chars, .words = words };
}

test "count: 中英文混排" {
    const s = count("hello 世界");
    try std.testing.expectEqual(@as(u32, 7), s.chars);
    try std.testing.expectEqual(@as(u32, 3), s.words); // hello + 世 + 界
}

test "count: 空串与纯空白" {
    const s = count("  \n\t ");
    try std.testing.expectEqual(@as(u32, 0), s.chars);
    try std.testing.expectEqual(@as(u32, 0), s.words);
}
```

```sh
zig test src/note_stats.zig
```

然后在 `src/commands.zig` 里调用它：

```zig
const note_stats = @import("note_stats.zig");

pub fn noteStats(_: Context, args: struct { content: []const u8 }) !struct { chars: u32, words: u32 } {
    const s = note_stats.count(args.content);
    return .{ .chars = s.chars, .words = s.words };
}
```

- `zig test <file>` 直接编译该文件及其 `@import`，不需要图形环境，毫秒级反馈；
- 用 `std.testing.allocator` 作为分配器时，测试结束会自动检测内存泄漏；
- 错误路径同样可测：`try std.testing.expectError(error.OutOfRange, parsePage(0));`；
- 生成项目里的 `zig build test` 运行的是 **vendored 框架 + 工具链测试**（`src/zilt/` 与 `src/tools/tests.zig`），适合改动框架源码或 `build.zig` 模板后的回归；业务逻辑请用上面的独立测试文件，不要把框架全量测试当日常单测。

### 命令错误 vs panic

- `commands.zig` 里用 Zig 错误联合（`!Return`）表达可预期失败（如 `error.NotFound`、`error.TooLarge`），不要用 `unreachable` / `@panic` 处理用户输入；
- 错误会被序列化到前端，类型化绑定抛出 `ZiltCommandError`，`e.code` 即错误名（见 [命令与前后端 IPC](/zh-tw/guide/commands-ipc)）；前端应 `try/catch` 并给出可恢复的提示；
- 真正的 panic 会终止进程——它只应出现在「程序逻辑 bug」上，而不是 I/O、解析、权限等运行期失败上。

## 3. 前端单元测试（Vitest）

在 Vite 模板的 `frontend/` 中安装 Vitest，并加一条 `test` 脚本：

```sh
cd frontend
npm i -D vitest
```

```json
{
  "scripts": {
    "dev": "vite",
    "build": "vite build",
    "test": "vitest run"
  }
}
```

**测试纯函数**（推荐把过滤/排序/格式化等抽到 `src/lib/`）：

```ts
// frontend/src/lib/todo.ts
export type Todo = { id: number; text: string; done: boolean };
export type Filter = 'all' | 'active' | 'done';

export function filterTodos(todos: Todo[], filter: Filter): Todo[] {
  if (filter === 'active') return todos.filter((t) => !t.done);
  if (filter === 'done') return todos.filter((t) => t.done);
  return todos;
}
```

```ts
// frontend/src/lib/todo.test.ts
import { describe, expect, it } from 'vitest';
import { filterTodos, type Todo } from './todo';

const sample: Todo[] = [
  { id: 1, text: '写文档', done: false },
  { id: 2, text: '发版本', done: true },
];

describe('filterTodos', () => {
  it('按状态过滤', () => {
    expect(filterTodos(sample, 'all')).toHaveLength(2);
    expect(filterTodos(sample, 'active').map((t) => t.id)).toEqual([1]);
    expect(filterTodos(sample, 'done').map((t) => t.id)).toEqual([2]);
  });
});
```

**模拟生成的绑定与 `window.zilt`**：

```ts
// frontend/src/lib/summary.test.ts
import { beforeEach, describe, expect, it, vi } from 'vitest';

// 方式 1：模拟 zig build gen 生成的绑定模块
vi.mock('../../bindings/zilt', () => ({
  todoSummary: vi.fn().mockResolvedValue({ text: '共 2 项 · 待办 1 项 · 已完成 1 项' }),
  notifyMe: vi.fn().mockResolvedValue(undefined),
}));

// 方式 2：模拟内置能力（直接调用 window.zilt.store 的代码）
const store = { get: vi.fn(), set: vi.fn() };
beforeEach(() => {
  store.get.mockReset().mockResolvedValue('[]');
  store.set.mockReset().mockResolvedValue(undefined);
  vi.stubGlobal('window', { zilt: { store, dialog: { messageBox: vi.fn() } } });
});

import { todoSummary } from '../../bindings/zilt';

describe('todo summary binding', () => {
  it('返回后端统计文案', async () => {
    const res = await todoSummary(2, 1);
    expect(res.text).toContain('待办 1 项');
  });
});
```

```sh
cd frontend && npm test
```

## 4. 运行时调试工具箱

| 场景 | 手段 |
|---|---|
| 页面布局 / 样式 / 网络 / 性能 | `await window.zilt.webview.devtools()` 打开 WebView 开发者工具（Windows WebView2 / macOS WKWebView 开发菜单 / Linux WebKitGTK Inspector）；Windows 还可用 `window.zilt.webview.cdp` 与 `captureScreenshot`（见 [多窗口与子 WebView](/zh-tw/guide/windows-webviews)） |
| 把前端日志写进统一日志 | `window.zilt.log('info', '用户点击了导出')`；后端用 `zilt.log.print("[tag] {s}", .{msg})` |
| 查看日志文件 | 应用工作目录下的 `zilt.log`（开发时即项目根目录；`zig build dev` 同样写入这里） |
| 在运行中的页面执行 JS | `await window.zilt.eval('document.title')` |
| 页内元素检查器 | `window.zilt.inspector.*`（`open / close / active / report / inspect / pick`，见 [API 速查](/zh-tw/guide/api-cheatsheet)） |
| 环境与依赖自检 | `zilt doctor` / `zilt doctor --json`（框架仓库内 `zig build doctor`） |
| 项目配置摘要 | `zilt info` |
| 截图验证首屏 | `zilt shot`（见下一节） |

排障顺序建议：先 `zilt doctor` 排除环境问题 → 看 `zilt.log` 里 `[webview]` / `[ipc]` / `[frontend]` 前缀定位阶段 → 需要看页面内部时开 DevTools 或 `eval` → 权限类错误（`PermissionDenied` / `PermissionNotGranted`）对照 [安全模型与权限 ACL](/zh-tw/guide/security-acl)。

## 5. 端到端：截图冒烟与自测退出

### 5.1 `zilt shot` 截图冒烟

```sh
zig build
zilt shot ./zig-out/bin/app -o shot.png --settle 800 --timeout 15000
```

- `-o/--out` 输出文件（默认 `zilt-shot.png`）；
- `--settle` 导航完成后等待渲染的毫秒数（默认 500）；`--timeout` 应用与截图总超时（1000..600000，默认 20000），且需满足 `settle + 1000 <= timeout`；
- 三桌面平台均已实装（Windows / macOS / Linux）；Linux 无显示器 CI 用 `xvfb-run -a zilt shot ...` 包裹。

适合 CI 断言「应用能启动、进程不崩、首屏能渲染并产出非空 PNG」。

### 5.2 无实机端到端：自测退出模式

想连 **真实 IPC 往返**也自动化，可以让页面在完成断言后主动退出，用退出码/日志判定成败。框架仓库的模板 dev E2E（`scripts/test-template-dev.mjs`）就是这个模式：

1. 用 `zilt new` 生成临时项目，`zig build dev` 背后的 dev server 提供测试页；
2. 测试页只存在于 dev server（不在内嵌资产里）——如果应用没真正加载 dev URL，就不会自动退出；
3. 页面执行 `await window.zilt.invoke('greet', { name: 'e2e' })` → `window.zilt.emit('frontendLog', { msg: 'dev-e2e-ok ...' })` → 600ms 后 `await window.zilt.invoke('exitApp', {})`；
4. 进程退出后断言 `zilt.log` 出现 `dev-e2e-ok`、dev server 收到请求、退出码为 0。

同样的套路可用于你的应用：加一个仅测试构建启用的命令（或仅在 dev 页面里调用 `exitApp`），在 CI 里检查日志与退出码。

### 5.3 CI 示例

```yaml
name: ci
on: [push, pull_request]
jobs:
  test:
    strategy:
      matrix:
        os: [ubuntu-latest, windows-latest, macos-latest]
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@v4
      - uses: mlugg/setup-zig@v2
        with:
          version: 0.17.1
      - name: 纯逻辑单测
        run: zig test src/note_stats.zig
      - name: 构建应用
        run: zig build
      - name: 前端单测
        if: hashFiles('frontend/package.json') != ''
        run: cd frontend && npm ci && npm test
```

> 原生窗口冒烟（`zilt shot` 或自测退出）不能只在浏览器里跑——它需要真实 WebView；在 Linux runner 上加 `xvfb-run -a`。把单测作业与原生冒烟作业拆开，失败时更容易定位。

### 5.4 用 MCP 让 AI Agent 驱动真实应用

`zilt mcp` 通过 stdio 暴露页面/命令/截图等能力，可直接接入 Claude Desktop、Cursor 等 MCP 客户端做探索式验证与自动化；协议细节与客户端配置见 [移动端、MCP 与调试 §2](/zh-tw/guide/mobile-mcp-agent)。

## 6. 最佳实践

**✅ 应该做**

- 先写可复现的测试（纯逻辑 `zig test` / 前端 Vitest），再修 bug；
- 命令层保持薄，业务规则放进独立文件，方便测试与复用；
- 模拟绑定模块（`vi.mock('../bindings/zilt')`）而不是在单测里真的拉起后端；
- 测试错误路径（`ZiltCommandError.code`）与边界输入（空串、超大分页、非法 JSON）；
- CI 覆盖三平台的原生冒烟，并保留失败时的日志/截图产物。

**❌ 不应该做**

- 不要在命令里用 `panic` / `unreachable` 表达业务错误；
- 不要依赖固定 `sleep` 后的 DOM 断言——用事件/轮询/自测退出信号等待异步结果；
- 不要把 vendored 框架全量 `zig build test` 当业务单测（慢且与你的改动无关）；
- 不要跳过失败测试或提交不稳定的时间敏感断言；
- 不要用浏览器直接打开 `frontend/index.html` 当“端到端”——它没有 `window.zilt` 运行时。

## 7. 检查清单

- [ ] 纯逻辑有独立文件与 `zig test` 用例，且测试了错误/边界路径
- [ ] 前端纯函数与绑定模拟有 Vitest 用例
- [ ] `zilt doctor` 在开发机与 CI 均为绿
- [ ] `zilt.log` 的日志级别与 tag 前缀清晰（`[tag]` / `[webview]` / `[ipc]`）
- [ ] CI 有三平台原生冒烟（`zilt shot` 或自测退出），失败时保留日志/截图
- [ ] 权限收紧后回归过全部命令与事件（避免遗漏白名单）

## 8. 后续步骤

- 权限被拒绝如何排查：[安全模型与权限 ACL](/zh-tw/guide/security-acl)
- 让应用跑得更快更省内存：[性能优化](/zh-tw/guide/performance)
- 用 MCP 与 Agent 自动化你的应用：[移动端、MCP 与调试](/zh-tw/guide/mobile-mcp-agent)
- 查 API 与事件清单：[API 速查与配置手册](/zh-tw/guide/api-cheatsheet) · 返回 [教程总览](/zh-tw/guide/tutorials)
