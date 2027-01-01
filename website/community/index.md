# Zilt 社区门户

Zilt 的社区完全建立在 **GitHub** 上：不需要注册额外账号，不需要翻墙进封闭群，所有有价值的问答都会公开沉淀、可被搜索引擎找到。

👉 **直达社区广场**：[github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

## 0. 先学会用：新手学习入口

在提问之前，这几篇文档可以帮你更快上手 Zilt：

| 你现在的状态 | 从这里开始 |
|---|---|
| 第一次接触 Zilt，不知道从哪学起 | [学习路径与核心概念](/guide/learning-path) — 项目结构、核心概念与七步学习路线 |
| 想按模板跟着具体教程做出应用 | [教程总览](/guide/tutorials) — 笔记应用（Vanilla）、待办清单（Vanilla）、待办清单（React + TypeScript） |
| 想查某个 API / 配置字段 / 事件 | [API 速查与配置手册](/guide/api-cheatsheet) |
| 报错、环境问题或平台能力边界 | [常见问题与故障排查](/guide/faq)、[平台能力矩阵](/guide/platform-matrix) |

## 1. 去哪里聊什么事？

| 版块 | 链接 | 适合发布的内容 |
|---|---|---|
| 📣 Announcements | [版本公告](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | 新版本发布说明、路线图变更、社区规则（新人可从 [欢迎帖](https://github.com/WindChenhy/zilt/discussions/1) 开始） |
| 🙋 Q&A | [提问求助](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | 环境搭建失败、API 不会用、编译/运行报错。解决后请点击 **Mark as answer** 方便后来人 |
| 💡 Ideas | [功能与提案](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | 还没定型的功能点子、API 设计方案讨论、RFC |
| 🎨 Show and tell | [作品展示](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | 晒你用 Zilt 写的应用！截图、安装包、源码仓库都欢迎 |
| 🗳️ Polls | [社区投票](https://github.com/WindChenhy/zilt/discussions/categories/polls) | 投票决定下一个切片优先做哪个平台/插件 |
| 💬 General | [综合交流](https://github.com/WindChenhy/zilt/discussions/categories/general) | 自我介绍、技术闲聊、不确定发哪个分类的帖子 |

也欢迎直接用**英文**发帖，海外用户与 Zig 开发者可以直接参与。

## 2. 提问前看一眼：怎样得到最快解答？

社区目前由作者独立维护（solo），信息越完整，定位越快。建议在 Q&A 或 Bug Issue 中附上：

1. **Zig 版本**（`zig version`，当前要求 `0.17.1`）与 **Zilt 版本 / commit**。
2. **宿主操作系统**（如 Windows 11 x64、macOS 15 arm64、Ubuntu 24.04）与**目标运行平台**。
3. **环境自检输出**：运行 `zilt doctor`（或框架仓库内 `zig build doctor`）的完整输出。
4. **最小复现**：一个最小复现 GitHub 仓库链接（效果最好），或精简后的命令/配置片段。
5. **期望 vs 实际**：完整报错文本（不要只截半截），截图或 `zilt shot` 图片。

## 3. Issues 与贡献入口

- **Bug 表单**：[新建 Issue](https://github.com/WindChenhy/zilt/issues/new/choose) → 选择「Bug 报告」。已确认缺陷请用表单提交，方便打标签和追踪进度。
- **功能请求**：边界明确的需求用「功能请求」表单；模糊想法请先去 Ideas 讨论。
- **安全漏洞**：**严禁公开提交**，请走 [私有安全公告](https://github.com/WindChenhy/zilt/security/advisories/new)。
- **新手友好的代码任务**：[good first issue 列表](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)。
- **贡献指南**：[CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md)（含本地测试门禁、能力清单同步规则与 PR 流程）。

## 4. 公开路线图与治理文档

Zilt 的决策、API 冻结承诺与验收证据全部公开在仓库 `docs/` 目录（这些文档随 Git 版本演进，保证与代码一致）：

- 📅 [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md)：版本切片规划与当前进度
- 🧊 [API_FREEZE.md](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md)：1.0 冻结 API 清单（弃用承诺提前 ≥2 个 minor 版本）
- 🧪 [ACCEPTANCE_v1.0.1.md](https://github.com/WindChenhy/zilt/blob/main/docs/ACCEPTANCE_v1.0.1.md)：当前版本的测试与 CI 验收记录
- 📝 [RELEASE_NOTES_1.0.1.md](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_NOTES_1.0.1.md)：最新发布说明
- 🔐 [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)：安全策略与披露流程

## 5. 多语言与文档翻译

本网站支持 **11 种语言**（右上角语言切换器可直接切换）：简体中文（根路径）、English（`/en/`）、繁體中文（`/zh-tw/`）、日本語（`/ja/`）、한국어（`/ko/`）、Español（`/es/`）、Français（`/fr/`）、Deutsch（`/de/`）、Português BR（`/pt/`）、Русский（`/ru/`）、Bahasa Indonesia（`/id/`）。

- **全站 24 个页面（22 篇指南 + 首页 + 社区）**：简体中文、English、繁體中文为完整正文；日本語 16 页完整翻译，8 篇较新页面（3 篇教程：教程总览 / 笔记应用 / React 待办；3 篇操作指南：测试、日志与调试 / 性能优化 / 集成模式；2 篇插件文档：制作与导入插件 / 官方插件目录）以「英文原文 + 日文横幅」展示。
- **核心页面手写精翻 + 进阶页诚实英文兜底**：韩、西、法、德、巴葡、俄、印尼 7 种语言的核心页面已精翻，其余 20 篇在各自语言目录下以「英文原文 + 顶部本地语言提示横幅」展示，侧栏自动标注 `(English)`，不伪造翻译内容。
- 欢迎帮助补全翻译（无需改配置文件）：直接打开带横幅的 `website/<locale>/guide/<slug>.md` 翻译正文（代码块保持原样），删掉提示横幅和 frontmatter 里的 `i18nFallback: true` 标记，重新构建后侧栏会自动去掉 `(English)` 并换成该语言标题。

## 6. 改善文档就是最简单的第一次贡献

本网站托管于 GitHub Pages，所有页面源码都在仓库 `website/` 目录下：

- 点击任意文档页右下角的 **「在 GitHub 上编辑此页」** 链接可直接发起修改。
- 欢迎补教程、示例、常见问题条目，或从带「英文原文 + 横幅」的页面开始补翻译。
- 改完后 GitHub Actions 会自动构建并发布到 `https://windchenhy.github.io/zilt/`，无需手动部署。
