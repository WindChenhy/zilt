# 参与贡献 Zilt（CONTRIBUTING）

感谢你愿意关注或参与 Zilt！Zilt 是一个基于 Zig + 系统 WebView 的桌面与移动应用框架（Windows / macOS / Linux / iOS / Android）。无论你是来提问、报 Bug、晒作品，还是提交代码，下面的路由能帮你最快得到回应。

## 1. 去哪里说什么事

| 你想做的事 | 去哪里 | 说明 |
|---|---|---|
| 环境搭建、API 怎么用、运行报错排查 | [Discussions → Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | 支持「标记最佳答案」，方便后来的人搜到 |
| 还没定型的想法、API 设计讨论、提案 | [Discussions → Ideas](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | 讨论收敛成明确任务后，维护者会一键转为 Issue |
| 展示你用 Zilt 做的应用 | [Discussions → Show and tell](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | 非常欢迎贴下载链接、截图和源码仓库 |
| 版本公告与社区动态 | [Discussions → Announcements](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | 版本发布说明、破坏性变更预告 |
| 确定的 Bug / 边界清晰的功能开发任务 | [GitHub Issues](https://github.com/WindChenhy/zilt/issues) | 请使用对应的 YAML 表单提交 |
| 新手第一次贡献 | [Issues 标签 `good first issue`](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) | 适合入门熟悉代码结构与测试流程 |
| **未修复的安全漏洞** | **[私有 Security Advisory](https://github.com/WindChenhy/zilt/security/advisories/new)** | **严禁发公开 Issue、Discussion 或 PR**，详见 `SECURITY.md` |

当前由个人维护者（solo）业余时间维护，响应目标是尽力而为；Issue 若长时间未回，可以在原帖礼貌补充信息或到 Q&A 提问，不要开重复 Issue。

## 2. 开发环境与本地验证

- **Zig 版本**：以 `build.zig.zon` 中 `minimum_zig_version` 为准（当前为 `0.17.1`，Zig 0.x 跨 minor 版本不保证语法兼容）。
- **系统依赖**：各桌面平台与 WebView 开发依赖请参考 README 的「环境要求」章节（Windows WebView2、macOS Xcode Command Line Tools、Linux GTK4/WebKitGTK 6.0 或 GTK3 legacy）。

提交 PR 前，请根据改动范围运行：

```sh
zig build test                  # 单元测试；若存在本机权限相关既有失败（如非管理员下 AppContainer ACL），请在 PR 中如实说明
zig build check-docs            # 校验能力清单计数与 README / docs 一致性
zig build check-governance      # 校验 API 冻结清单、弃用矩阵与治理文档
node scripts/audit-selfcheck.mjs
node scripts/test-release-assets.mjs
node scripts/test-release-signing.mjs
```

## 3. 仓库的几条硬约定（PR 审核必查）

1. **能力清单是唯一事实源**：平台支持的能力由 `src/zilt/platform/interface.zig` 中的各平台 `*_target_capabilities` 定义，且 `zig build check-docs` 会强制校验 README、`docs/ZILT.md` 等处的数字。新增/移除平台能力时必须同步更新它们。
2. **诚实边界，不夸大验证结论**：交叉编译通过 ≠ 目标平台运行通过，模拟器通过 ≠ 真机验证通过。文档和 PR 描述里请写清楚验证到了哪一步。未实现的平台能力放进 `must_not_have` 或在「已知边界」如实说明，不要虚报支持。
3. **API 冻结与弃用纪律**：已冻结 API 变更需符合 `docs/API_FREEZE.md` 的兼容承诺（弃用提前通知并至少跨 2 个 minor 版本）。修改插件公开 API 后运行 `zig build gen-plugin-api` 更新 `docs/PLUGIN_API.md`。
4. **模板与脚手架改动**：修改 `templates/` 或初始化脚手架逻辑后，运行 `node scripts/check-templates.mjs` 并确认新项目能 `zig build`。
5. **Commit 风格**：使用简短的 Conventional Commits 前缀（如 `fix(linux): ...`、`feat(macos): ...`、`docs: ...`、`ci: ...`），一个 PR 聚焦一件事，避免混入无关格式化改动。

## 4. PR 流程

1. Fork 仓库并从最新 `main` 拉分支。
2. 小步提交，补充对应测试（核心逻辑优先加 `test` 块）。
3. 在本地跑通上面的验证命令后推送，提交 PR 并填写模板（尤其是未验证平台的说明）。
4. CI 全绿后维护者会 review；涉及平台特定行为时，可能会请有对应设备的同学协助验证。

## 5. 网站与多语言翻译贡献

官网源码在 `website/`（VitePress，GitHub Pages 自动部署，配置见 `website/.vitepress/config.mts`）。目前支持 11 种语言（root 简中、`en`、`zh-tw`、`ja`、`ko`、`es`、`fr`、`de`、`pt`、`ru`、`id`）。

- **规范页面集合共 24 个文件**（`index.md`、`community/index.md` 和 22 个 `guide/*.md`）。**每个语言目录下这 24 个文件都存在**（保证 VitePress 默认语言切换器按当前路径换 locale 前缀时绝不 404）。
- **全量翻译语言（`root` / `en` / `zh-tw` / `ja`）**：`root`/`en`/`zh-tw` 24 个文件为本语言正文；`ja` 目前 16 页完整翻译 + 8 篇较新页面（教程 `tutorials` / `tutorial-notes` / `tutorial-react-todo`、操作指南 `testing-debugging` / `performance` / `integration-patterns` 与插件文档 `plugin-authoring` / `official-plugins`）为带横幅的英文兜底，欢迎补日文正文。修改中文或英文源页时，请尽量同步 `zh-tw`（OpenCC 辅助后人工校对）或其他语种。
- **新增一个指南页面时的硬规则**：必须同时补齐 `root` 和 `en` 的完整正文、`zh-tw` 的正文；其余语言（含 `ja` 暂未翻译的页面）放入带 `i18nFallback: true` 的英文兜底文件（可复制英文页并加顶部提示横幅，内部链接前缀改为对应 locale），并在 `config.mts` 侧栏 `guideGroup` 注册 slug。漏任何一个语言目录都会导致从该页切换语言 404。
- **部分翻译语言（`ko` / `es` / `fr` / `de` / `pt` / `ru` / `id`）**：核心 4 页（`index.md`、`guide/getting-started.md`、`guide/platform-matrix.md`、`community/index.md`）已是该语言正文；其余 20 篇进阶与新增页（含 `learning-path` / `first-app` / `faq` / `api-cheatsheet` / 三篇教程 / 三篇新操作指南 / 两篇插件文档）目前是「英文原文 + 本地语言顶部提示横幅」，frontmatter 带有 `i18nFallback: true`，侧栏会自动标注 `(English)`。
  - **补翻方法（不需要改任何配置文件）**：直接编辑 `website/<locale>/guide/<slug>.md` 翻译正文（代码块保持原样），删掉顶部的提示横幅块和 frontmatter 里的 `i18nFallback: true` 行。重新构建时侧栏会自动去掉 `(English)` 标记并显示该语言的标题。
- 本地验证：在 `website/` 下运行 `npm ci && npm run build`，构建内置死链检查，必须 0 错误。

再次感谢你的贡献！
