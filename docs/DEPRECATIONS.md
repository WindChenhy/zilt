# 弃用策略与矩阵（v0.11.6）

> 策略定义见 [GOVERNANCE.md](GOVERNANCE.md)；数据源为 `src/zilt/governance.zig` 的 `deprecations`；
> `zig build check-governance` 强制校验版本窗口与本文档逐项一致。

## 1. 策略摘要

- **最短窗口 ≥ 2 个 minor**：在 minor 版本 `N` 宣告弃用后，该面必须继续可用且保持语义，
  最早可在 **第二个后续 minor** 移除：
  - 同 major：`removal.minor >= since.minor + 2`（例：1.0 宣告 → 最早 1.2 移除）；
  - 跨 major：最早为下一 major 的第二个 minor（`X.2.0`；例：0.11.6 宣告 → 最早 1.2.0）；
  - 移除版本必须严格晚于宣告版本；预发布/构建后缀不参与治理版本比较。
- **宣告内容**：编号、被弃用面、类型（runtime / cli / manifest / build / format）、宣告版本、
  最早移除版本、替代面、迁移提示。
- **行为要求**：弃用期内保持读取/执行兼容（不静默失效）；运行时/构建期能告警的给出告警；
  文档与迁移提示同 PR 更新；移除前必须在 release notes 再次声明。
- **例外**：安全漏洞修复（见 [SECURITY.md](../SECURITY.md)）可立即收紧或禁用不安全行为，
  但需在安全公告/修复说明中列出受影响面与迁移方式；常规移除仍遵守上述窗口。
- **校验**：`governance.deprecationWindowOk` 拒绝过短窗口、非法 semver 与重复编号；
  `check-governance` 对真实文档做「改错/缺失即红」校验，单测覆盖过短窗口用例。

## 2. 弃用矩阵（生效中）

| 编号 | 被弃用面 | 类型 | 宣告版本 | 最早移除版本 | 替代面 | 状态 / 迁移提示 |
|---|---|---|---|---|---|---|
| DEP-001 | 插件 manifest `provides.commands/events` 纯字符串形态 | manifest | 0.11.6 | 1.2.0 | 对象形态 `{name,input,output}` / `{name,payload}`（可带 JSON Schema 子集） | 已宣告（读取兼容保留）。字符串形态仍被解析与校验（读取兼容）；新插件应直接写对象形态以声明 schema。 |
| DEP-002 | 插件 registry v1 写入（publish / 输出产物） | format | 0.11.6 | 1.2.0 | registry v2（`checksum` / `min_zilt` / `sandbox` / 分类元数据；v1 读取仍兼容） | 已宣告（读取兼容保留）。`plugin publish` 已只输出 v2；读取路径保留 v1 兼容到最早移除版本。 |
| DEP-003 | Linux GTK3 legacy 构建变体（`-Dgtk=gtk3` + WebKit2GTK 4.1） | build | 0.11.6 | 1.2.0 | GTK4 + WebKitGTK 6.0 默认栈（`-Dgtk=gtk4`） | 已宣告（窗口内保留）。按 D7 保留至少一个发行版周期；本窗口内仍保持 CI GTK3 legacy 任务构建/冒烟。 |

## 3. 已移除项

当前无。历史移除项不删除本表（状态归档为 `removed`，保留原编号与替代路径可追溯）。

## 4. 审计与回归

- 每条弃用必须有替代路径；禁止无替代弃用。
- `check-governance` 同时检查：登记表非空字段、编号唯一、窗口 ≥2 minor、文档逐项出现。
- 迁移示例与行为测试随功能 PR 更新；移除前需有替代路径回归测试。

## 5. 兼容性追加记录（非弃用，不触发弃用窗口）

- **v1.x 插件 manifest `platformSupport` 与命令级 `platforms`**：纯追加可选字段，登记于
  `src/zilt/governance.zig` 的 `appended_optional_plugin_manifest_fields`（独立于 1.0 冻结 10 项列表）。
  未声明这些字段的旧插件解析、装载与运行行为完全不变（默认按进程外 `platforms` 推导有效支持等级）。
  无弃用项、无替代移除计划；迁移说明见 `docs/PLUGIN_API.md` 与 `docs/API_FREEZE.md` §6。
