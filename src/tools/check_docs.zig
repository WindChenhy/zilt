//! v0.10.13：文档数字自动校验（`zig build check-docs`）。
//!
//! 唯一来源是 `src/zilt/platform/interface.zig`：
//!   - `Capability` 枚举项数 = 总能力数；
//!   - 五份平台清单长度 = 各平台能力数 / 移动端对等数；
//!   - `docs/ZILT.md` §2 的枚举行（能力名必须是枚举成员、不重不漏）逐节
//!     推导出各节行数、§2.1 / §2.7 标题计数、各平台 ✅ 数量；
//!   - `README.md` 的能力总数、平台表能力项、移动端对等计数、能力矩阵每格
//!     计数（按 §2.1–§2.7 顺序）都与上述结果比对。
//!
//! 任何数字对不上（例如故意把 76 改成 77）都会打印具体文件/字段并以非 0 退出，
//! 使 CI 变红。校验逻辑是纯文本函数，单测直接对真实文档做「改错一个数字」验证。

const std = @import("std");
const zilt = @import("zilt");
const iface = zilt.platform_interface;

const Allocator = std.mem.Allocator;

const max_platforms = 5;
const max_sections = 7;

/// 平台列顺序（与 `interface.zig` 的五份清单一致）。
const PlatformCounts = struct {
    total: usize,
    platform_count: usize,
    windows: usize,
    linux: usize,
    macos: usize,
    ios: usize,
    android: usize,
};

fn expectedCounts() PlatformCounts {
    return .{
        .total = @typeInfo(iface.Capability).@"enum".field_names.len,
        .platform_count = 5,
        .windows = iface.windows_capabilities.len,
        .linux = iface.linux_target_capabilities.len,
        .macos = iface.macos_target_capabilities.len,
        .ios = iface.ios_capabilities.len,
        .android = iface.android_capabilities.len,
    };
}

pub const Errors = std.ArrayListUnmanaged([]const u8);

fn addError(alloc: Allocator, errors: *Errors, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(alloc, fmt, args) catch return;
    errors.append(alloc, msg) catch alloc.free(msg);
}

fn trimLine(line: []const u8) []const u8 {
    return std.mem.trim(u8, line, " \t\r");
}

fn parseIntPrefix(text: []const u8) ?usize {
    var i: usize = 0;
    while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
    const start = i;
    while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    if (i == start) return null;
    return std.fmt.parseInt(usize, text[start..i], 10) catch null;
}

/// `end` 指向数字串之后（允许中间有空格）；向前取连续数字。
fn parseIntSuffixEndingAt(text: []const u8, end: usize) ?usize {
    if (end == 0) return null;
    var start = end;
    while (start > 0 and (text[start - 1] == ' ' or text[start - 1] == '\t')) start -= 1;
    const digits_end = start;
    while (start > 0 and std.ascii.isDigit(text[start - 1])) start -= 1;
    if (start == digits_end) return null;
    return std.fmt.parseInt(usize, text[start..digits_end], 10) catch null;
}

fn isEnumCapability(name: []const u8) bool {
    inline for (@typeInfo(iface.Capability).@"enum".field_names) |field_name| {
        if (std.mem.eql(u8, name, field_name)) return true;
    }
    return false;
}

const SectionStats = struct {
    found: bool = false,
    declared: usize = 0,
    rows: usize = 0,
    /// ZILT 表列顺序：Win / macOS / Linux / iOS / Android
    plat: [max_platforms]usize = @splat(0),
};

const ParsedZilt = struct {
    sections: [max_sections]SectionStats = @splat(.{}),
    /// §2 表格里出现的能力名（按出现顺序）
    names: std.ArrayListUnmanaged([]const u8) = .empty,
    errors: Errors = .empty,
};

fn splitCells(line: []const u8, out: *[12][]const u8) usize {
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, line, '|');
    _ = it.next(); // 行首 `|` 之前的空串
    var saw_any = false;
    while (it.next()) |tok_raw| {
        if (n >= out.len) break;
        const tok = std.mem.trim(u8, tok_raw, " \t\r");
        if (!saw_any) {
            if (tok.len == 0) continue;
            saw_any = true;
        }
        out[n] = tok;
        n += 1;
    }
    // 行尾 `|` 后的空 token
    if (n > 0 and out[n - 1].len == 0) n -= 1;
    return n;
}

fn parseDeclaredCount(cell: []const u8) ?usize {
    // 支持 "（11）" 与 "（5 + 3）" 两种写法：括号内数字求和。
    const open_tok = "（";
    const close_tok = "）";
    const open = std.mem.indexOf(u8, cell, open_tok) orelse return null;
    const inner_start = open + open_tok.len;
    const close_rel = std.mem.indexOf(u8, cell[inner_start..], close_tok) orelse return null;
    const inner = cell[inner_start .. inner_start + close_rel];
    var sum: usize = 0;
    var found = false;
    var i: usize = 0;
    while (i < inner.len) {
        if (std.ascii.isDigit(inner[i])) {
            const start = i;
            while (i < inner.len and std.ascii.isDigit(inner[i])) i += 1;
            sum += std.fmt.parseInt(usize, inner[start..i], 10) catch return null;
            found = true;
        } else {
            i += 1;
        }
    }
    if (!found) return null;
    return sum;
}

fn parseZilt(alloc: Allocator, zilt_text: []const u8) ParsedZilt {
    var parsed: ParsedZilt = .{};

    const sec_start = std.mem.indexOf(u8, zilt_text, "## 2. 平台能力矩阵") orelse {
        addError(alloc, &parsed.errors, "docs/ZILT.md：缺少「## 2. 平台能力矩阵」", .{});
        return parsed;
    };
    const sec_rest = zilt_text[sec_start..];
    const sec_end_rel = std.mem.indexOf(u8, sec_rest[1..], "\n## 3.") orelse sec_rest.len - 1;
    const sec2 = sec_rest[0 .. sec_end_rel + 1];

    var current_section: ?usize = null;
    var lines = std.mem.splitScalar(u8, sec2, '\n');
    while (lines.next()) |raw_line| {
        const line = trimLine(raw_line);
        if (line.len == 0) continue;

        if (std.mem.startsWith(u8, line, "### ")) {
            current_section = null;
            // "### 2.1 窗口与外观（11）"
            const rest = line[4..];
            if (rest.len >= 4 and rest[0] == '2' and rest[1] == '.' and rest[2] >= '1' and rest[2] <= '7' and rest[3] == ' ') {
                const idx: usize = rest[2] - '1';
                current_section = idx;
                const declared = parseDeclaredCount(line);
                if (declared == null) {
                    addError(alloc, &parsed.errors, "docs/ZILT.md §2.{d}：标题缺少可解析的（项数）", .{idx + 1});
                } else {
                    parsed.sections[idx].declared = declared.?;
                    parsed.sections[idx].found = true;
                }
            }
            continue;
        }

        if (current_section == null) continue;
        const sec = current_section.?;
        if (!std.mem.startsWith(u8, line, "| `")) continue;

        var cells: [12][]const u8 = undefined;
        const cell_count = splitCells(line, &cells);
        if (cell_count < 2) continue;

        const first = cells[0];
        const tick1 = std.mem.indexOfScalar(u8, first, '`') orelse continue;
        const tick2_rel = std.mem.indexOfScalar(u8, first[tick1 + 1 ..], '`') orelse continue;
        const name = std.mem.trim(u8, first[tick1 + 1 .. tick1 + 1 + tick2_rel], " \t");
        if (name.len == 0) continue;

        parsed.names.append(alloc, name) catch {};
        parsed.sections[sec].rows += 1;

        if (!isEnumCapability(name)) {
            addError(alloc, &parsed.errors, "docs/ZILT.md §2.{d}：能力 '{s}' 不在 interface.zig 的 Capability 枚举中", .{ sec + 1, name });
        }

        const plat_cells = cells[1..cell_count];
        if (sec + 1 == 7) {
            // §2.7 表只有 iOS / Android 两列
            if (plat_cells.len != 2) {
                addError(alloc, &parsed.errors, "docs/ZILT.md §2.7 行 '{s}'：应为 2 个平台列，实际 {d}", .{ name, plat_cells.len });
            } else {
                parsePlatformFlags(&parsed.sections[sec].plat, plat_cells, 3); // iOS=3, Android=4
            }
        } else {
            if (plat_cells.len != max_platforms) {
                addError(alloc, &parsed.errors, "docs/ZILT.md §2.{d} 行 '{s}'：应为 5 个平台列，实际 {d}", .{ sec + 1, name, plat_cells.len });
            } else {
                parsePlatformFlags(&parsed.sections[sec].plat, plat_cells, 0);
            }
        }
    }

    return parsed;
}

/// `first_col` = 平台 cell 在 plat[0..5] 中的起始下标（§2.7 从 iOS=3 开始）。
fn parsePlatformFlags(plat: *[max_platforms]usize, cells: []const []const u8, first_col: usize) void {
    for (cells, 0..) |cell, i| {
        const idx = first_col + i;
        if (idx >= max_platforms) break;
        if (std.mem.indexOf(u8, cell, "✅") != null) plat[idx] += 1;
    }
}

fn findLine(lines: anytype, needle: []const u8) ?[]const u8 {
    var it = lines.*;
    while (it.next()) |raw| {
        const line = trimLine(raw);
        if (std.mem.indexOf(u8, line, needle) != null) return line;
    }
    return null;
}

fn checkZilt(alloc: Allocator, expected: PlatformCounts, zilt_text: []const u8, errors: *Errors) void {
    const parsed = parseZilt(alloc, zilt_text);
    for (parsed.errors.items) |e| errors.append(alloc, e) catch {};

    // §2 开头说明行：（76 项 × 5 平台；Windows 63 / macOS 41 / Linux 54 / iOS 25 / Android 25）
    const sec_start = std.mem.indexOf(u8, zilt_text, "## 2. 平台能力矩阵") orelse return;
    const sec_rest = zilt_text[sec_start..];
    const first_lines = std.mem.splitScalar(u8, sec_rest, '\n');
    var intro: ?[]const u8 = null;
    var it = first_lines;
    _ = it.next(); // heading
    while (it.next()) |raw| {
        const line = trimLine(raw);
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "### ")) break;
        if (std.mem.indexOf(u8, line, "项 × ") != null and std.mem.indexOf(u8, line, "Windows") != null) {
            intro = line;
            break;
        }
    }
    if (intro) |line| {
        const marker = "项 × ";
        const pos = std.mem.indexOf(u8, line, marker) orelse unreachable;
        const total = parseIntSuffixEndingAt(line, pos);
        const after = line[pos + marker.len ..];
        const platforms = parseIntPrefix(after);
        if (total == null or total.? != expected.total) {
            addError(alloc, errors, "docs/ZILT.md §2 标题说明：能力总数写作 {?d}，interface.zig 为 {d}", .{ total, expected.total });
        }
        if (platforms == null or platforms.? != expected.platform_count) {
            addError(alloc, errors, "docs/ZILT.md §2 标题说明：平台数写作 {?d}，interface.zig 为 {d}", .{ platforms, expected.platform_count });
        }
        const checks = [_]struct { label: []const u8, want: usize }{
            .{ .label = "Windows ", .want = expected.windows },
            .{ .label = "macOS ", .want = expected.macos },
            .{ .label = "Linux ", .want = expected.linux },
            .{ .label = "iOS ", .want = expected.ios },
            .{ .label = "Android ", .want = expected.android },
        };
        for (checks) |c| {
            if (std.mem.indexOf(u8, line, c.label)) |lp| {
                const got = parseIntPrefix(line[lp + c.label.len ..]);
                if (got == null or got.? != c.want) {
                    addError(alloc, errors, "docs/ZILT.md §2 标题说明：{s} 平台能力数写作 {?d}，interface.zig 为 {d}", .{ c.label[0 .. c.label.len - 1], got, c.want });
                }
            } else {
                addError(alloc, errors, "docs/ZILT.md §2 标题说明：缺少 {s} 平台计数", .{c.label[0 .. c.label.len - 1]});
            }
        }
    } else {
        addError(alloc, errors, "docs/ZILT.md §2：缺少「（N 项 × 5 平台；Windows …）」说明行", .{});
    }

    // 逐节：标题计数 = 表行数
    for (parsed.sections, 0..) |sec, idx| {
        if (!sec.found) {
            addError(alloc, errors, "docs/ZILT.md §2.{d}：缺少小节标题", .{idx + 1});
            continue;
        }
        if (sec.declared != sec.rows) {
            addError(alloc, errors, "docs/ZILT.md §2.{d} 标题计数为 {d}，表中实际 {d} 项", .{ idx + 1, sec.declared, sec.rows });
        }
    }

    // §2.1 / §2.7 的显式数字校验（任务验收重点，单独报错更易定位）
    for ([_]usize{ 0, 6 }) |idx| {
        const sec = parsed.sections[idx];
        if (sec.found and sec.declared != sec.rows) {
            addError(alloc, errors, "docs/ZILT.md §2.{d} 数字漂移：标题（{d}）≠ 表行（{d}）", .{ idx + 1, sec.declared, sec.rows });
        }
    }

    // 枚举覆盖：每个枚举成员在 §2 表格中恰好出现一次
    inline for (@typeInfo(iface.Capability).@"enum".field_names) |field_name| {
        var count: usize = 0;
        for (parsed.names.items) |name| {
            if (std.mem.eql(u8, name, field_name)) count += 1;
        }
        if (count == 0) {
            addError(alloc, errors, "docs/ZILT.md §2 表格缺少能力 '{s}'", .{field_name});
        } else if (count > 1) {
            addError(alloc, errors, "docs/ZILT.md §2 表格重复登记能力 '{s}'（{d} 次）", .{ field_name, count });
        }
    }
    if (parsed.names.items.len != expected.total) {
        addError(alloc, errors, "docs/ZILT.md §2 表格总行数 {d}，interface.zig 枚举 {d} 项", .{ parsed.names.items.len, expected.total });
    }
}

const MatRow = struct {
    label: []const u8,
    count: usize,
    ratios: [max_platforms]struct { num: usize, den: usize },
};

/// README 矩阵列顺序：Win / Linux / macOS / iOS / Android。
/// 映射到 ZILT 表列顺序（Win / macOS / Linux / iOS / Android）的下标。
const readme_to_zilt = [max_platforms]usize{ 0, 2, 1, 3, 4 };

fn checkReadme(alloc: Allocator, expected: PlatformCounts, zilt_text: []const u8, readme_text: []const u8, errors: *Errors) void {
    // 1) 总数 × 平台数
    if (std.mem.indexOf(u8, readme_text, "项 × ")) |pos| {
        const total = parseIntSuffixEndingAt(readme_text, pos);
        const after = readme_text[pos + "项 × ".len ..];
        const platforms = parseIntPrefix(after);
        if (total == null or total.? != expected.total) {
            addError(alloc, errors, "README.md：能力总数写作 {?d}，interface.zig 为 {d}", .{ total, expected.total });
        }
        if (platforms == null or platforms.? != expected.platform_count) {
            addError(alloc, errors, "README.md：平台数写作 {?d}，interface.zig 为 {d}", .{ platforms, expected.platform_count });
        }
    } else {
        addError(alloc, errors, "README.md：缺少「N 项 × 5 平台」能力总数说明", .{});
    }

    // 2) 平台表「能力项」列
    const platform_rows = [_]struct { prefix: []const u8, label: []const u8, want: usize }{
        .{ .prefix = "| Windows |", .label = "Windows", .want = expected.windows },
        .{ .prefix = "| Linux |", .label = "Linux", .want = expected.linux },
        .{ .prefix = "| macOS |", .label = "macOS", .want = expected.macos },
        .{ .prefix = "| iOS / iPadOS |", .label = "iOS", .want = expected.ios },
        .{ .prefix = "| Android |", .label = "Android", .want = expected.android },
    };
    const readme_lines = std.mem.splitScalar(u8, readme_text, '\n');
    for (platform_rows) |row| {
        var it = readme_lines;
        var found: ?usize = null;
        var in_table = false;
        while (it.next()) |raw| {
            const line = trimLine(raw);
            if (!in_table) {
                if (std.mem.startsWith(u8, line, "| 平台 |") and std.mem.indexOf(u8, line, "能力项") != null) in_table = true;
                continue;
            }
            if (!std.mem.startsWith(u8, line, "|")) break;
            if (!std.mem.startsWith(u8, line, row.prefix)) continue;
            var cells: [12][]const u8 = undefined;
            const n = splitCells(line, &cells);
            if (n >= 4) found = parseIntPrefix(cells[n - 1]);
            break;
        }
        if (found == null or found.? != row.want) {
            addError(alloc, errors, "README.md 平台表 {s} 能力项写作 {?d}，interface.zig 为 {d}", .{ row.label, found, row.want });
        }
    }

    // 3) 移动端对等计数
    // v1.0.1-e：移动端允许平台独占项导致清单长度不同（如 iOS 的 data_partition /
    // incognito 在 Android WebView 无对等 API）；不同时必须如实写出两端数字与
    // 共有项数，否则仍判漂移。相等时沿用「两端对等 N 项」的严格检查。
    if (expected.ios == expected.android) {
        if (std.mem.indexOf(u8, readme_text, "移动端（两端对等 ")) |pos| {
            const got = parseIntPrefix(readme_text[pos + "移动端（两端对等 ".len ..]);
            if (got == null or got.? != expected.ios) {
                addError(alloc, errors, "README.md：移动端对等计数写作 {?d}，interface.zig iOS/Android 为 {d}", .{ got, expected.ios });
            }
        } else {
            addError(alloc, errors, "README.md：缺少「移动端（两端对等 N 项）」说明", .{});
        }
    } else {
        var common: usize = 0;
        for (iface.ios_capabilities) |cap| {
            for (iface.android_capabilities) |a| {
                if (cap == a) {
                    common += 1;
                    break;
                }
            }
        }
        var buf: [96]u8 = undefined;
        const prefix = std.fmt.bufPrint(&buf, "移动端（iOS {d} / Android {d}，对等 {d} 项", .{ expected.ios, expected.android, common }) catch "移动端（";
        if (std.mem.indexOf(u8, readme_text, prefix) == null) {
            addError(alloc, errors, "README.md：iOS({d})/Android({d}) 清单不同，缺少如实说明「{s}…」", .{ expected.ios, expected.android, prefix });
        }
    }

    // 4) 能力矩阵：项数 + 各平台 x/y 与 ZILT §2 表逐节比对
    const parsed = parseZilt(alloc, zilt_text);
    // 复用已解析结果（不重复收集错误）
    var matrix_seen = false;
    var line_it = std.mem.splitScalar(u8, readme_text, '\n');
    var row_index: usize = 0;
    var count_sum: usize = 0;
    while (line_it.next()) |raw| {
        const line = trimLine(raw);
        if (!matrix_seen) {
            if (std.mem.startsWith(u8, line, "| 能力组 | 项数 |")) matrix_seen = true;
            continue;
        }
        if (!std.mem.startsWith(u8, line, "|")) {
            if (row_index > 0) break;
            continue;
        }
        // 跳过分隔行 |---|...
        if (std.mem.indexOf(u8, line, "---") != null and std.mem.indexOf(u8, line, "项") == null) continue;
        var cells: [12][]const u8 = undefined;
        const n = splitCells(line, &cells);
        if (n != 7) {
            addError(alloc, errors, "README.md 能力矩阵第 {d} 行：应有 7 列（能力组 + 项数 + 5 平台），实际 {d}", .{ row_index + 1, n });
            break;
        }
        if (row_index >= max_sections) {
            addError(alloc, errors, "README.md 能力矩阵行数超过 {d}", .{max_sections});
            break;
        }
        const sec = parsed.sections[row_index];
        const label = cells[0];
        const count = parseIntPrefix(cells[1]);
        if (count == null) {
            addError(alloc, errors, "README.md 能力矩阵「{s}」项数不可解析：'{s}'", .{ label, cells[1] });
            row_index += 1;
            continue;
        }
        count_sum += count.?;
        if (sec.found and count.? != sec.rows) {
            addError(alloc, errors, "README.md 能力矩阵「{s}」项数 {d} 与 docs/ZILT.md §2.{d} 表行数 {d} 不一致", .{ label, count.?, row_index + 1, sec.rows });
        }
        const plat_labels = [_][]const u8{ "Win", "Linux", "macOS", "iOS", "Android" };
        for (0..max_platforms) |j| {
            const ratio = cells[2 + j];
            const slash = std.mem.indexOfScalar(u8, ratio, '/') orelse {
                addError(alloc, errors, "README.md 能力矩阵「{s}」{s} 列不是 x/y：'{s}'", .{ label, plat_labels[j], ratio });
                continue;
            };
            const num = parseIntPrefix(ratio[0..slash]);
            const den = parseIntPrefix(ratio[slash + 1 ..]);
            if (num == null or den == null) {
                addError(alloc, errors, "README.md 能力矩阵「{s}」{s} 列不可解析：'{s}'", .{ label, plat_labels[j], ratio });
                continue;
            }
            if (den.? != count.?) {
                addError(alloc, errors, "README.md 能力矩阵「{s}」{s} 列分母 {d} ≠ 项数 {d}", .{ label, plat_labels[j], den.?, count.? });
            }
            if (sec.found) {
                const want = sec.plat[readme_to_zilt[j]];
                if (num.? != want) {
                    addError(alloc, errors, "README.md 能力矩阵「{s}」{s} 列 {d} 与 docs/ZILT.md §2.{d} ✅ 数 {d} 不一致", .{ label, plat_labels[j], num.?, row_index + 1, want });
                }
            }
        }
        row_index += 1;
    }
    if (!matrix_seen) {
        addError(alloc, errors, "README.md：缺少「| 能力组 | 项数 | ...」能力矩阵", .{});
    } else if (row_index != max_sections) {
        addError(alloc, errors, "README.md 能力矩阵应有 {d} 行，实际 {d} 行", .{ max_sections, row_index });
    }
    if (count_sum != expected.total) {
        addError(alloc, errors, "README.md 能力矩阵项数合计 {d}，interface.zig 枚举 {d} 项", .{ count_sum, expected.total });
    }
}

/// 纯文本校验入口：向 `errors` 追加所有不一致项（调用方用 arena 释放）。
pub fn checkTexts(alloc: Allocator, readme_text: []const u8, zilt_text: []const u8, errors: *Errors) void {
    const expected = expectedCounts();
    checkZilt(alloc, expected, zilt_text, errors);
    checkReadme(alloc, expected, zilt_text, readme_text, errors);
}

fn reportErrors(errors: []const []const u8) void {
    if (errors.len == 0) return;
    std.debug.print("check-docs: 发现 {d} 处文档数字/能力清单漂移：\n", .{errors.len});
    for (errors) |e| std.debug.print("  - {s}\n", .{e});
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var threaded: std.Io.Threaded = .init(alloc, .{});
    const io = threaded.io();

    const readme = std.Io.Dir.cwd().readFileAlloc(io, "README.md", alloc, .limited(4 << 20)) catch |err| {
        std.debug.print("check-docs: 读取 README.md 失败：{s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    const zilt_md = std.Io.Dir.cwd().readFileAlloc(io, "docs/ZILT.md", alloc, .limited(4 << 20)) catch |err| {
        std.debug.print("check-docs: 读取 docs/ZILT.md 失败：{s}\n", .{@errorName(err)});
        std.process.exit(1);
    };

    var errors: Errors = .empty;
    checkTexts(alloc, readme, zilt_md, &errors);
    if (errors.items.len != 0) {
        reportErrors(errors.items);
        std.process.exit(1);
    }
    const expected = expectedCounts();
    std.debug.print(
        "check-docs: OK — interface.zig {d} 项 × {d} 平台（Win {d} / Linux {d} / macOS {d} / iOS {d} / Android {d}）；README.md 与 docs/ZILT.md §2.1 / §2.7 一致\n",
        .{ expected.total, expected.platform_count, expected.windows, expected.linux, expected.macos, expected.ios, expected.android },
    );
}

const testing = std.testing;

fn readDocs(alloc: Allocator) !struct { readme: []u8, zilt: []u8 } {
    const io = testing.io;
    const readme = try std.Io.Dir.cwd().readFileAlloc(io, "README.md", alloc, .limited(4 << 20));
    const zilt_md = try std.Io.Dir.cwd().readFileAlloc(io, "docs/ZILT.md", alloc, .limited(4 << 20));
    return .{ .readme = readme, .zilt = zilt_md };
}

test "v0.10.13: README / docs/ZILT.md 数字与 interface.zig 一致" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const docs = try readDocs(alloc);
    var errors: Errors = .empty;
    checkTexts(alloc, docs.readme, docs.zilt, &errors);
    if (errors.items.len != 0) {
        for (errors.items) |e| std.debug.print("doc drift: {s}\n", .{e});
        return error.DocNumbersDrift;
    }
}

test "v0.10.13: 故意改错 README 能力总数 → 校验报错" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const docs = try readDocs(alloc);

    // 找 README 第一处「N 项 × 5 平台」，把 N 的末位 +1
    const pos = std.mem.indexOf(u8, docs.readme, "项 × ") orelse return error.TestUnexpectedResult;
    var last = pos;
    while (last > 0 and (docs.readme[last - 1] == ' ' or docs.readme[last - 1] == '\t')) last -= 1;
    try testing.expect(last > 0 and std.ascii.isDigit(docs.readme[last - 1]));
    last -= 1;
    var digit_idx = last;
    while (digit_idx > 0 and std.ascii.isDigit(docs.readme[digit_idx - 1])) digit_idx -= 1;
    try testing.expect(digit_idx <= last);
    const mutated = try alloc.dupe(u8, docs.readme);
    mutated[last] = if (mutated[last] == '9') '0' else mutated[last] + 1;

    var errors: Errors = .empty;
    checkTexts(alloc, mutated, docs.zilt, &errors);
    try testing.expect(errors.items.len > 0);
    var hit = false;
    for (errors.items) |e| {
        if (std.mem.indexOf(u8, e, "README.md：能力总数") != null) hit = true;
    }
    try testing.expect(hit);
}

test "v0.10.13: 故意改错 ZILT §2.7 标题数字 → 校验报错" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const docs = try readDocs(alloc);

    const heading = "### 2.7 移动端专属（";
    const at = std.mem.indexOf(u8, docs.zilt, heading) orelse return error.TestUnexpectedResult;
    const num_at = at + heading.len;
    try testing.expect(num_at < docs.zilt.len and std.ascii.isDigit(docs.zilt[num_at]));
    const mutated = try alloc.dupe(u8, docs.zilt);
    mutated[num_at] = if (mutated[num_at] == '9') '0' else mutated[num_at] + 1;

    var errors: Errors = .empty;
    checkTexts(alloc, docs.readme, mutated, &errors);
    try testing.expect(errors.items.len > 0);
    var hit = false;
    for (errors.items) |e| {
        if (std.mem.indexOf(u8, e, "2.7 数字漂移") != null) hit = true;
    }
    try testing.expect(hit);
}
