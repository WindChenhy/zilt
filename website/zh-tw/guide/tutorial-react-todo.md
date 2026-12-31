# 待办清单（React + TypeScript 模板）

在 Vite + React 19 模板里使用自动生成的 TypeScript 绑定、HMR 开发模式与 Zig 后端命令，构建一款可过滤的待办应用。

## 你将构建什么

- 一款 React + TypeScript 待办清单：添加、勾选、删除、按「全部 / 待办 / 已完成」过滤
- 数据通过 `window.zilt.store` 持久化，重启仍在
- 使用 `zig build gen` 生成的**类型化绑定**调用 Zig 命令 `todoSummary(total, done)`，并展示实时统计
- 在 `zig build dev` 的 HMR 模式下开发，最后打包分发

## 你将学到什么

- `zilt new -t react-ts` 生成的 Vite 工程结构与构建步骤（`zig build frontend` / `zig build run` / `zig build dev`）
- `zig build gen` 如何把 `src/commands.zig` 里的 `pub fn` 反射生成为 `frontend/bindings/zilt.ts`
- 在 React 中管理异步加载（`useEffect`）、跨组件状态与持久化副作用
- 自定义命令参数 `snake_case` 约定的实际影响（绑定生成器已替你处理）
- 收紧 ACL 与三平台打包

## 前置条件

- 已完成 [快速开始 §1](/zh-tw/guide/getting-started)：安装 **Zig 0.17.1** 与平台依赖，并在框架仓库根目录 `zig build`；
- 已安装 **Node.js 20+** 与 npm（Vite 前端构建需要）；
- 第一次接触 Zilt 可先做 [待办清单（Vanilla）](/zh-tw/guide/first-app)。

## 1. 创建 React + TypeScript 项目

```sh
# 在框架仓库根目录（zilt CLI 所在位置）
./zig-out/bin/zilt new ../zilt-react-todo -t react-ts -n zilt-react-todo

cd ../zilt-react-todo
```

生成的关键文件：

```text
zilt-react-todo/
├─ src/
│  ├─ main.zig         窗口/托盘配置与入口
│  ├─ commands.zig     JS → Zig 命令（绑定生成源）
│  ├─ events.zig       JS → Zig 事件处理器
│  ├─ app_config.zig   命令/事件/资产 + ACL 白名单
│  └─ project.zig      应用身份与前端配置（dev_command = "npm run dev"、
│                      dev_url = "http://localhost:1420"、dist = "frontend/dist"）
└─ frontend/
   ├─ package.json     react 19 / vite 7 / @vitejs/plugin-react
   ├─ vite.config.ts
   ├─ index.html
   └─ src/{main.tsx, App.tsx, styles.css}
```

## 2. 安装依赖并运行初始模板

Vite 系模板需要先构建前端产物到 `frontend/dist`，`zig build run` 才能把它内嵌进二进制：

```sh
cd frontend && npm install && cd ..
zig build frontend    # 执行 npm run build（等价于 cd frontend && npm run build）
zig build run
```

你应该看到标题为 **Zilt React Todo** 的窗口，页面上有 `greet → Zig`、`系统通知`、`打开文件…` 按钮（模板自带示例，依赖生成的 `frontend/bindings/zilt.ts`）。

## 3. 新增后端命令 `todoSummary`

在 `src/commands.zig` 末尾追加（和 Vanilla 教程同款命令）：

```zig
/// 根据总数与已完成数返回统计文案。
pub fn todoSummary(ctx: Context, args: struct { total: u32, done: u32 }) !struct { text: []const u8 } {
    const pending = args.total -| args.done; // 饱和减法：done > total 也不会下溢
    const text = try std.fmt.allocPrint(
        ctx.allocator,
        "共 {d} 项 · 待办 {d} 项 · 已完成 {d} 项",
        .{ args.total, pending, args.done },
    );
    return .{ .text = text };
}
```

规则回顾：参数结构体字段名就是前端 JSON 键名（`snake_case`，不会自动 camelCase 转换）；动态字符串用 `ctx.allocator` 分配。

## 4. 重新生成 TypeScript 绑定

```sh
zig build gen
```

产物在 `frontend/bindings/zilt.ts`（以及 `frontend/bindings/capabilities.json`、`frontend/bindings/plugins/`）。本次追加的命令会被生成为：

```ts
// 由 Zig comptime 反射自动生成，请勿手改；改动 src/commands.zig 后重新 zig build gen
export async function todoSummary(total: number, done: number): Promise<{ text: string }> {
  try {
    return (await window.zilt.invoke("todoSummary", { total, done })) as { text: string };
  } catch (e) {
    throw new ZiltCommandError<ZiltCommandErrors["todoSummary"]>("todoSummary", __ziltErrorCode(e) as ZiltCommandErrors["todoSummary"]);
  }
}
```

- 简单字段的参数 → 生成扁平参数 `todoSummary(total, done)`；返回值结构与 Zig 返回类型一一对应（`?[]const u8` → `string | undefined`）；Zig 错误会被包装成 `ZiltCommandError` 抛出；
- **每次修改 `src/commands.zig` 的签名后都要重新 `zig build gen`**，否则前端拿到的是旧类型/旧绑定；生成文件不要手改。

## 5. 编写 React 界面

用下面的代码替换 `frontend/src/App.tsx`：

```tsx
import { useEffect, useMemo, useState, type FormEvent } from 'react';
// 由 zig build gen 生成的类型化绑定
import { notifyMe, todoSummary } from '../bindings/zilt';

type Todo = { id: number; text: string; done: boolean };
type Filter = 'all' | 'active' | 'done';

const STORAGE_KEY = 'todos';

export default function App() {
  const [todos, setTodos] = useState<Todo[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [text, setText] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [summary, setSummary] = useState('加载中…');

  // 启动时从 store 恢复（只会跑一次）
  useEffect(() => {
    window.zilt.store.get(STORAGE_KEY).then((raw) => {
      try {
        setTodos(raw ? (JSON.parse(raw) as Todo[]) : []);
      } catch {
        setTodos([]);
      }
      setLoaded(true);
    });
  }, []);

  // 变更后写回 store（等首次加载完成后再开始写，避免覆盖旧数据）
  useEffect(() => {
    if (!loaded) return;
    void window.zilt.store.set(STORAGE_KEY, JSON.stringify(todos));
  }, [todos, loaded]);

  const total = todos.length;
  const done = useMemo(() => todos.filter((t) => t.done).length, [todos]);

  // 调用 Zig 命令 todoSummary（类型化绑定，参数自动映射为 { total, done }）
  useEffect(() => {
    if (!loaded) return;
    let cancelled = false;
    todoSummary(total, done)
      .then((res) => { if (!cancelled) setSummary(res.text); })
      .catch(() => { if (!cancelled) setSummary('统计失败'); });
    return () => { cancelled = true; };
  }, [total, done, loaded]);

  const visible = useMemo(() => {
    if (filter === 'active') return todos.filter((t) => !t.done);
    if (filter === 'done') return todos.filter((t) => t.done);
    return todos;
  }, [todos, filter]);

  async function addTodo(e: FormEvent) {
    e.preventDefault();
    const value = text.trim();
    if (!value) return;
    setTodos((prev) => [{ id: Date.now(), text: value, done: false }, ...prev]);
    setText('');
    // 类型化绑定：notifyMe(title, body)
    notifyMe('待办已添加', value).catch(() => {});
  }

  const toggle = (id: number) =>
    setTodos((prev) => prev.map((t) => (t.id === id ? { ...t, done: !t.done } : t)));

  const remove = (id: number) => setTodos((prev) => prev.filter((t) => t.id !== id));

  return (
    <main className="app">
      <h1>待办清单 <span className="badge">Zilt · React · TS</span></h1>
      <form className="row" onSubmit={addTodo}>
        <input
          value={text}
          onChange={(e) => setText(e.target.value)}
          placeholder="输入待办，回车添加"
          autoFocus
        />
        <button type="submit">添加</button>
      </form>

      <p className="summary">{summary}</p>

      <div className="filters">
        {(['all', 'active', 'done'] as Filter[]).map((f) => (
          <button
            key={f}
            type="button"
            className={filter === f ? 'chip active' : 'chip'}
            onClick={() => setFilter(f)}
          >
            {f === 'all' ? '全部' : f === 'active' ? '待办' : '已完成'}
          </button>
        ))}
      </div>

      <ul className="list">
        {visible.map((todo) => (
          <li key={todo.id} className={todo.done ? 'done' : ''}>
            <input type="checkbox" checked={todo.done} onChange={() => toggle(todo.id)} />
            <span className="text">{todo.text}</span>
            <button type="button" className="del" onClick={() => remove(todo.id)}>删除</button>
          </li>
        ))}
        {visible.length === 0 && <li className="empty">暂无待办</li>}
      </ul>
    </main>
  );
}
```

用下面的样式替换 `frontend/src/styles.css`：

```css
:root { color-scheme: dark; }
* { box-sizing: border-box; }
body { margin: 0; font-family: system-ui, sans-serif; background: #0b0f14; color: #e6edf3; }
.app { max-width: 560px; margin: 44px auto; padding: 0 20px; }
h1 { font-size: 24px; margin: 0 0 16px; display: flex; align-items: center; gap: 10px; }
.badge { font-size: 12px; font-weight: 500; color: #7cc4ff; border: 1px solid #28405a; border-radius: 999px; padding: 2px 9px; }
.row { display: flex; gap: 8px; }
input[type="text"], .row input {
  flex: 1; padding: 10px 12px; border-radius: 8px; font-size: 15px;
  border: 1px solid #2b3640; background: #121a23; color: inherit; outline: none;
}
.row input:focus { border-color: #3d7fb8; }
button {
  padding: 10px 16px; border-radius: 8px; cursor: pointer;
  border: 1px solid #2b3640; background: #16202b; color: inherit; font-size: 14px;
}
button:hover { border-color: #3d4d5c; }
.summary { color: #8b98a5; font-size: 13px; min-height: 18px; margin: 12px 0 4px; }
.filters { display: flex; gap: 6px; margin: 6px 0 12px; }
.chip { padding: 4px 12px; font-size: 12px; border-radius: 999px; }
.chip.active { background: #1d4ed8; border-color: #1d4ed8; color: #fff; }
.list { list-style: none; padding: 0; margin: 0; display: flex; flex-direction: column; gap: 8px; }
.list li {
  display: flex; align-items: center; gap: 10px; padding: 10px 12px;
  border: 1px solid #223040; border-radius: 10px; background: #101822;
}
.list li .text { flex: 1; }
.list li.done .text { text-decoration: line-through; color: #6e7b89; }
.list li.empty { justify-content: center; color: #6e7b89; font-size: 13px; }
.list .del { padding: 4px 10px; font-size: 12px; }
```

要点：

- 使用生成绑定时不需要写 `window.zilt.invoke(...)` 字符串与参数对象，函数名/参数/返回值都有类型检查；
- 也可继续直接调用 `window.zilt.store` 等内置能力（如上面的持久化）；内置能力没有生成绑定、保持原生 Promise API；
- `useEffect` 的 `loaded` 守卫是关键：避免首次渲染用空数组覆盖掉从 `store` 里读出的旧数据。

## 6. 构建并运行

```sh
zig build frontend    # React 改动后重新打包到 frontend/dist
zig build run         # 内嵌资产运行
```

验证清单：

1. 添加几条待办，勾选完成 / 删除 / 切换过滤 → 列表与统计文案（Zig `todoSummary` 返回）实时更新；
2. 关闭应用再启动 → 待办仍在；
3. 修改 `src/commands.zig` 里的文案后重新 `zig build gen && zig build run` → 前端统计同步变化。

## 7. 热更新开发模式（HMR）

开发 React 页面时不用每次都 `zig build frontend && zig build run`：

```sh
zig build dev
```

它会：

1. 启动 `frontend.dev_command`（本模板是 `npm run dev`，Vite 默认监听 `http://localhost:1420`）；
2. 等待 `frontend.dev_url` 就绪后拉起应用并注入 `ZILT_DEV_URL`；
3. 修改 `src/App.tsx` / `styles.css` → 页面即时热更新；修改 `src/commands.zig` 需要重新 `zig build gen` 并重启 `dev`（后端是编译进二进制的）。

三桌面平台都支持：Windows 使用内置 `zilt-dev`，Linux / macOS 使用项目内随脚手架拷贝的 `scripts/dev.sh`（需系统有 `bash`，macOS 自带）。若前端依赖同源 Cookie / Service Worker，可在 `src/project.zig` 把 `frontend.dev_proxy = true` 开启反代模式。

## 8. 收紧 ACL 与打包

把 `src/app_config.zig` 的 `base_security` 收敛为显式白名单（模板自带的 `greet` / `pickFile` 等示例命令不再使用，无需放行）：

```zig
const base_security: zilt.security.Options = .{ .capabilities = &.{.{
    .name = "main-local",
    .windows = &.{"main"},
    .commands = &.{
        "todoSummary",
        "notifyMe",
        "__zilt.store",
    },
    .events = &.{},
    .receive_events = &.{},
}} };
```

重新 `zig build frontend && zig build run` 验证功能不变，然后打包：

```sh
zig build bundle     # Windows：dist/ 下 zip + NSIS 安装器
zig build pack       # Linux：dist/ 下 deb / AppDir / rpm spec / AppImage 构建脚本
```

## 9. 与 Vanilla 教程的区别 & 下一步

| | [待办清单（Vanilla）](/zh-tw/guide/first-app) | 本教程（React + TypeScript） |
|---|---|---|
| 前端构建 | 无（`frontend/` 即资产目录） | Vite（`zig build frontend` 产出 `frontend/dist`） |
| 调用 Zig 命令 | `window.zilt.invoke('todoSummary', { total, done })` | `todoSummary(total, done)`（`zig build gen` 类型化绑定） |
| 开发热更 | `zig build run` 重跑 | `zig build dev`（Vite HMR） |
| 适合 | 理解全流程 / 零构建 | 真实前端框架项目 / 类型安全 |

下一步可以：

- 换成 Vue / Svelte / Solid / Preact / Angular 模板：概念与绑定调用完全一致（见 [教程总览](/zh-tw/guide/tutorials)）；
- 学原生对话框与自动保存：[笔记应用（Vanilla 模板）](/zh-tw/guide/tutorial-notes)；
- 加托盘 / 全局快捷键 / 多窗口：[托盘、菜单、快捷键与深链接](/zh-tw/guide/menus-tray-hotkeys)、[多窗口与子 WebView](/zh-tw/guide/windows-webviews)；
- 查生成绑定与事件清单：[API 速查与配置手册](/zh-tw/guide/api-cheatsheet) · 遇到问题查 [常见问题与故障排查](/zh-tw/guide/faq)。
