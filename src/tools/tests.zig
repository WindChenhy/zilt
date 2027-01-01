//! 工具层单测聚合（zig build test 一并运行）。
//!
//! v0.2.8：`init.zig` 已移植 std.Io（跨平台）→ 测试两平台同跑；
//! `win_env` / `win_res` 仍为 Windows 专用（Win32 API），仅 Windows 编译。

const builtin = @import("builtin");

test {
    _ = @import("frontend_codegen.zig");
    _ = @import("capability_codegen.zig");
    _ = @import("gen_capabilities.zig");
    _ = @import("init.zig");
    // 测试补齐（v0.3.18 审计）：driver.zig 跨平台化（v0.2.9）后其单测未进入任何测试根
    _ = @import("driver.zig");
    // v0.6.5：doctor 检查结果模型（纯逻辑——状态/退出码/JSON 渲染/gtk 包名切换）
    _ = @import("doctor_report.zig");
    // v0.6.5：upgrade 计划/vendored 集合契约（纯逻辑；执行路径由模板 E2E 覆盖）
    _ = @import("upgrade.zig");
    // v0.7.1：插件工具链（manifestText 产物回 parse / shim 形态）
    _ = @import("plugin_cli.zig");
    _ = @import("plugin_sdk_templates.zig");
    // v0.7.7：lockfile 树哈希 + 静态 registry（v1）/ ed25519 验签
    _ = @import("plugin_lock.zig");
    _ = @import("plugin_registry.zig");
    // v0.13.0：semver 版本约束范围解析
    _ = @import("plugin_semver.zig");
    // v0.13.4：热重载状态保留 schema / 合并契约
    _ = @import("dev_state.zig");
    // v0.7.8：插件 TS 绑定生成（schema → TS 子集映射 + 确定性）
    _ = @import("plugin_tsgen.zig");
    // v0.7.8：plugin dev/test（测试文件解析 + MCP 行匹配 + 结果提取）
    _ = @import("plugin_dev.zig");
    // v0.8.4：PLUGIN_API 文档生成（确定性 + 官方插件索引排序）
    _ = @import("gen_plugin_api.zig");
    _ = @import("zip_unpack.zig");
    // v0.10.13：README / docs/ZILT.md 能力数字校验
    _ = @import("check_docs.zig");
    // v0.11.5：zilt shot CLI 参数 / PNG 校验
    _ = @import("shot.zig");
    // v0.11.6：治理门禁（API 冻结清单 / 弃用矩阵 / 安全归档）
    _ = @import("check_governance.zig");

    if (builtin.os.tag == .windows) {
        _ = @import("win_env.zig");
        _ = @import("win_res.zig");
    }
}

test "v0.13.6: registry 插件名规则与 plugin_manifest 保持一致（防重复实现漂移）" {
    const zilt = @import("zilt");
    const registry = @import("plugin_registry.zig");
    const names = [_][]const u8{
        "a",                                "alpha",                             "my-plugin-1",
        "",                                 "A",                                 "Bad_Name",
        "../evil",                          "a/b",                               "a.b",
        "1abc",                             "-a",                                "a-",
        "插件",
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    };
    for (names) |n| {
        try @import("std").testing.expectEqual(
            zilt.plugin_manifest.validPluginName(n),
            registry.validPluginName(n),
        );
    }
}
