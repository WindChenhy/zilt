# create-zilt-app

Zilt 桌面应用脚手架（Zig + 系统 WebView）。

```bash
npm create zilt-app my-app
npm create zilt-app my-app -- --template solid
```

可用模板（12 套，与 `zilt new --list` 一致——清单漂移由 `scripts/check-templates.mjs` 门禁）：

- 基础：`vanilla` / `vue` / `react` / `svelte` / `solid` / `preact` / `htmx` / `angular`
- TypeScript 变体：`vue-ts` / `react-ts` / `svelte-ts` / `preact-ts`（typecheck 进 build 脚本）

## 工作方式

1. 优先调用 `zilt new <dir> -t <template>`（PATH 中的 `zilt`，或 `ZILT_BIN` 指定）
2. 找不到 `zilt` 且当前目录是 Zilt 框架仓库根 → 回退 `zig build init`

脚手架产出是**完全自包含**的项目：`src/zilt`（框架源码）与 `src/tools` 一并 vendored，
之后用 `zig build run` / `zig build dev` / `zig build bundle` 即可。

### 升级已有项目（v0.6.5）

框架新版本发布后，项目内的 vendored 源码可用 `zilt upgrade` 刷新（应用自有文件不动）：

```bash
zilt upgrade my-app --check   # 只报告版本差
zilt upgrade my-app           # 应用升级；旧树备份到 my-app/.zilt-upgrade-backup/
```

版本号三处同步：`src/project.zig`（框架单源）→ `zilt upgrade` 报告的 from/to、
`npm/create-zilt-app/package.json`（随框架发版）、模板 `{{VERSION}}` 占位符。

## 环境要求

- [Zig 0.17.1+](https://ziglang.org/download/)
- Windows 10/11（WebView2 运行时，Win11 自带）
- 前端模板（vue/react/svelte/solid/preact/angular）需要 Node.js 18+ 与 npm
