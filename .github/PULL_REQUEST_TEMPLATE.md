## 变更概述

<!-- 用 2~5 条说明改了什么、为什么改；如有对应 Issue / Discussion，写 Closes #编号 或关联链接 -->

## 变更类型

- [ ] Bug 修复（不破坏已冻结 API）
- [ ] 新功能 / 平台能力扩展
- [ ] 文档 / 发布与 CI 流水线
- [ ] 重构 / 测试（无行为变更）

## 验证清单

- [ ] 本地 `zig build test` 已运行（如有环境相关的既有失败，已在下方说明，未伪报全绿）
- [ ] `zig build check-docs` 与 `zig build check-governance` 通过
- [ ] 涉及平台能力变更时，已同步 `src/zilt/platform/interface.zig`、README / `docs/ZILT.md` 计数与已知边界
- [ ] 涉及插件 API 变更时，已运行 `zig build gen-plugin-api` 并提交生成的 `docs/PLUGIN_API.md`
- [ ] 未在文档或代码注释中夸大验证结论（模拟器/交叉编译通过 ≠ 真机已验证）

## 测试与影响说明

<!-- 列出新增的测试用例、跨平台影响、是否需要真机复核，以及未覆盖的边界 -->
