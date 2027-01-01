//! 安全 ZIP 解包模块（用于插件预编译 targets 包安装）。
//!
//! 纯字节解析主 seam（`parseZipEntries`）与磁盘写出薄层（`writeEntriesToDir`）分离。
//! 安全边界：
//!   - 仅支持 ZIP32（拒绝分卷、Zip64、加密标志）、method 0(store) / 8(raw deflate)；
//!   - 严格防 Zip Slip：拒绝反斜杠、盘符 `:`、首尾 `/`（目录尾 `/` 除外）、`..`/`.`/空段、控制字符；
//!   - 拒绝 Unix 非普通文件/目录类型（符号链接、设备、FIFO 等）；
//!   - 文件数、单文件大小、累计解压大小硬上限；解压后精确比对字节数与 CRC32；
//!   - 中央目录大小必须与遍历消费字节完全一致（拒绝隐藏尾随伪造条目）；本地数据不得越过中央目录起点。
const std = @import("std");
const Io = std.Io;

pub const max_entries: usize = 10000;
pub const max_file_bytes: usize = 64 * 1024 * 1024; // 64 MiB
pub const max_total_bytes: usize = 256 * 1024 * 1024; // 256 MiB
pub const max_zip_bytes: usize = 128 * 1024 * 1024; // 128 MiB
pub const max_path_len: usize = 512;

pub const Error = error{
    InvalidZip,
    UnsafePath,
    DuplicatePath,
    UnsupportedEntryType,
    UnsupportedCompression,
    EncryptedEntry,
    SizeLimitExceeded,
    ChecksumMismatch,
    OutOfMemory,
};

pub const Entry = struct {
    path: []const u8, // 已规范化（无尾 `/`），Unix `/` 分隔
    mode: u32, // Unix permission bits（低 12 位有效）
    is_dir: bool,
    data: []const u8, // alloc 拥有；目录为空切片
};

fn readU16(b: []const u8) u16 {
    return @as(u16, b[0]) | (@as(u16, b[1]) << 8);
}

fn readU32(b: []const u8) u32 {
    return @as(u32, b[0]) | (@as(u32, b[1]) << 8) | (@as(u32, b[2]) << 16) | (@as(u32, b[3]) << 24);
}

fn appendU16(list: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, v: u16) !void {
    try list.append(alloc, @intCast(v & 0xff));
    try list.append(alloc, @intCast((v >> 8) & 0xff));
}

fn appendU32(list: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, v: u32) !void {
    try list.append(alloc, @intCast(v & 0xff));
    try list.append(alloc, @intCast((v >> 8) & 0xff));
    try list.append(alloc, @intCast((v >> 16) & 0xff));
    try list.append(alloc, @intCast((v >> 24) & 0xff));
}

/// 严格校验相对路径（不带首尾 `/` 的普通文件路径）：拒绝一切逃逸形式。
fn validateRelPath(p: []const u8) Error!void {
    if (p.len == 0 or p.len > max_path_len) return error.UnsafePath;
    if (p[0] == '/') return error.UnsafePath;
    if (p[p.len - 1] == '/') return error.UnsafePath;
    for (p) |c| {
        if (c < 0x20 or c == 0x7f or c == '\\' or c == ':') return error.UnsafePath;
    }
    var it = std.mem.splitScalar(u8, p, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return error.UnsafePath;
    }
}

fn inflateRaw(alloc: std.mem.Allocator, comp: []const u8, uncomp_size: usize) Error![]u8 {
    const out = alloc.alloc(u8, uncomp_size) catch return error.OutOfMemory;
    errdefer alloc.free(out);
    var in: std.Io.Reader = .fixed(comp);
    var dec = std.compress.flate.Decompress.init(&in, .raw, &.{});
    var out_writer: std.Io.Writer = .fixed(out);
    const written = dec.reader.streamRemaining(&out_writer) catch return error.ChecksumMismatch;
    if (written != uncomp_size or out_writer.end != uncomp_size) return error.ChecksumMismatch;
    return out;
}

/// 解析并完整校验 zip 字节，返回内存中的条目列表（解压数据由 alloc 拥有）。
pub fn parseZipEntries(alloc: std.mem.Allocator, zip_bytes: []const u8) Error![]Entry {
    if (zip_bytes.len < 22 or zip_bytes.len > max_zip_bytes) return error.InvalidZip;

    // 1. 从尾部窗口定位 EOCD（严格匹配 comment_len 到末尾，防尾部拼接）
    const min_pos: usize = if (zip_bytes.len > 22 + 65535) zip_bytes.len - (22 + 65535) else 0;
    var pos: usize = zip_bytes.len - 22;
    var eocd: ?usize = null;
    while (true) {
        if (readU32(zip_bytes[pos..]) == 0x06054b50) {
            const comment_len = readU16(zip_bytes[pos + 20 ..]);
            if (pos + 22 + comment_len == zip_bytes.len) {
                eocd = pos;
                break;
            }
        }
        if (pos == min_pos) break;
        pos -= 1;
    }
    const eocd_pos = eocd orelse return error.InvalidZip;

    const disk_no = readU16(zip_bytes[eocd_pos + 4 ..]);
    const cd_disk = readU16(zip_bytes[eocd_pos + 6 ..]);
    const entries_disk = readU16(zip_bytes[eocd_pos + 8 ..]);
    const entries_total = readU16(zip_bytes[eocd_pos + 10 ..]);
    const cd_size = readU32(zip_bytes[eocd_pos + 12 ..]);
    const cd_offset = readU32(zip_bytes[eocd_pos + 16 ..]);

    if (disk_no != 0 or cd_disk != 0 or entries_disk != entries_total) return error.InvalidZip;
    if (entries_total > max_entries) return error.SizeLimitExceeded;
    if (cd_offset == 0xffffffff or entries_total == 0xffff) {
        if (entries_total == 0xffff and entries_total != entries_disk) return error.InvalidZip;
    }
    const cd_end = @as(u64, cd_offset) + @as(u64, cd_size);
    if (cd_end > eocd_pos or cd_offset > zip_bytes.len) return error.InvalidZip;

    var out: std.ArrayListUnmanaged(Entry) = .empty;
    errdefer {
        for (out.items) |e| {
            alloc.free(e.path);
            if (!e.is_dir) alloc.free(e.data);
        }
        out.deinit(alloc);
    }

    var p: usize = cd_offset;
    var total_uncomp: usize = 0;

    var i: usize = 0;
    while (i < entries_total) : (i += 1) {
        if (p + 46 > zip_bytes.len or readU32(zip_bytes[p..]) != 0x02014b50) return error.InvalidZip;
        const flags = readU16(zip_bytes[p + 8 ..]);
        const method = readU16(zip_bytes[p + 10 ..]);
        const crc32 = readU32(zip_bytes[p + 16 ..]);
        const comp_size = readU32(zip_bytes[p + 20 ..]);
        const uncomp_size = readU32(zip_bytes[p + 24 ..]);
        const name_len = readU16(zip_bytes[p + 28 ..]);
        const extra_len = readU16(zip_bytes[p + 30 ..]);
        const comment_len = readU16(zip_bytes[p + 32 ..]);
        const external_attr = readU32(zip_bytes[p + 38 ..]);
        const local_offset = readU32(zip_bytes[p + 42 ..]);

        const next_p = p + 46 + @as(usize, name_len) + extra_len + comment_len;
        if (next_p > zip_bytes.len) return error.InvalidZip;
        const raw_name = zip_bytes[p + 46 .. p + 46 + name_len];

        if ((flags & 0x1) != 0) return error.EncryptedEntry;
        if (comp_size == 0xffffffff or uncomp_size == 0xffffffff or local_offset == 0xffffffff) return error.InvalidZip;

        const unix_mode = external_attr >> 16;
        const file_type = unix_mode & 0o170000;
        const is_dir = (raw_name.len > 0 and raw_name[raw_name.len - 1] == '/') or file_type == 0o040000;
        if (file_type != 0 and file_type != 0o100000 and file_type != 0o040000) return error.UnsupportedEntryType;

        // 规范化路径（去掉目录尾 `/`）并严格校验
        const norm = if (is_dir and raw_name.len > 0 and raw_name[raw_name.len - 1] == '/') raw_name[0 .. raw_name.len - 1] else raw_name;
        try validateRelPath(norm);

        // 重复路径拒绝（目录与文件同名也算冲突）
        for (out.items) |existing| {
            if (std.mem.eql(u8, existing.path, norm)) return error.DuplicatePath;
        }

        if (is_dir and uncomp_size != 0) return error.InvalidZip;
        if (!is_dir) {
            if (uncomp_size > max_file_bytes) return error.SizeLimitExceeded;
            total_uncomp += uncomp_size;
            if (total_uncomp > max_total_bytes) return error.SizeLimitExceeded;
        }

        // 本地文件头定位与边界
        if (local_offset + 30 > zip_bytes.len or readU32(zip_bytes[local_offset..]) != 0x04034b50) return error.InvalidZip;
        const l_name_len = readU16(zip_bytes[local_offset + 26 ..]);
        const l_extra_len = readU16(zip_bytes[local_offset + 28 ..]);
        const data_start = @as(u64, local_offset) + 30 + @as(u64, l_name_len) + l_extra_len;
        const data_end = data_start + comp_size;
        if (data_end > cd_offset or data_end > zip_bytes.len) return error.InvalidZip;
        const comp_slice = zip_bytes[@intCast(data_start)..@intCast(data_end)];

        var data: []const u8 = &.{};
        if (!is_dir) {
            const buf: []u8 = if (method == 0) blk: {
                if (comp_slice.len != uncomp_size) return error.ChecksumMismatch;
                break :blk alloc.dupe(u8, comp_slice) catch return error.OutOfMemory;
            } else if (method == 8) blk: {
                break :blk try inflateRaw(alloc, comp_slice, uncomp_size);
            } else return error.UnsupportedCompression;

            if (std.hash.Crc32.hash(buf) != crc32) {
                alloc.free(buf);
                return error.ChecksumMismatch;
            }
            data = buf;
        }

        const path_copy = alloc.dupe(u8, norm) catch {
            if (!is_dir) alloc.free(data);
            return error.OutOfMemory;
        };
        out.append(alloc, .{
            .path = path_copy,
            .mode = unix_mode & 0o7777,
            .is_dir = is_dir,
            .data = data,
        }) catch {
            alloc.free(path_copy);
            if (!is_dir) alloc.free(data);
            return error.OutOfMemory;
        };
        p = next_p;
    }

    if (p != cd_offset + cd_size) return error.InvalidZip;
    return out.toOwnedSlice(alloc) catch return error.OutOfMemory;
}

fn setModeZ(alloc: std.mem.Allocator, path: []const u8, mode: u32) void {
    if (@import("builtin").os.tag == .windows) return;
    const z = alloc.dupeZ(u8, path) catch return;
    defer alloc.free(z);
    _ = std.c.chmod(@ptrCast(z.ptr), @intCast(mode & 0o777));
}

/// 确保路径具有可执行权限（非 Windows 下 `0755`）。供安装器对入口二进制兜底 chmod。
pub fn ensureExecutable(io: Io, alloc: std.mem.Allocator, full_path: []const u8) void {
    _ = io;
    if (@import("builtin").os.tag == .windows) return;
    const z = alloc.dupeZ(u8, full_path) catch return;
    defer alloc.free(z);
    _ = std.c.chmod(@ptrCast(z.ptr), 0o755);
}

/// 将已验证的条目写入磁盘目录（目录先建、文件后写，恢复 Unix 权限位）。
pub fn writeEntriesToDir(io: Io, alloc: std.mem.Allocator, entries: []const Entry, dest_dir: []const u8) !void {
    Io.Dir.cwd().createDirPath(io, dest_dir) catch return error.OutOfMemory;
    // 第一遍先建目录
    for (entries) |e| {
        if (!e.is_dir) continue;
        const p = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ dest_dir, e.path });
        defer alloc.free(p);
        Io.Dir.cwd().createDirPath(io, p) catch return error.OutOfMemory;
        setModeZ(alloc, p, if (e.mode != 0) e.mode else 0o755);
    }
    // 第二遍写文件
    for (entries) |e| {
        if (e.is_dir) continue;
        const p = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ dest_dir, e.path });
        defer alloc.free(p);
        if (std.fs.path.dirname(p)) |parent| Io.Dir.cwd().createDirPath(io, parent) catch {};
        Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = e.data }) catch return error.OutOfMemory;
        setModeZ(alloc, p, if ((e.mode & 0o111) != 0) 0o755 else 0o644);
    }
}

// ---------------------------------------------------------------------------
// 纯内存单元测试（手工构造 store / deflate / 各类恶意 zip 字节）
// ---------------------------------------------------------------------------

const testing = std.testing;

const TestItem = struct {
    name: []const u8,
    data: []const u8 = "",
    is_dir: bool = false,
    method: u16 = 0,
    mode: u32 = 0,
    flags: u16 = 0,
    fake_uncomp: ?u32 = null,
    fake_crc: ?u32 = null,
    pre_comp: ?[]const u8 = null,
};

fn buildTestZip(alloc: std.mem.Allocator, items: []const TestItem) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    const offs = try alloc.alloc(u32, items.len);
    defer alloc.free(offs);
    const comp_bufs = try alloc.alloc([]const u8, items.len);
    defer alloc.free(comp_bufs);

    // 本地文件头
    for (items, 0..) |it, i| {
        offs[i] = @intCast(out.items.len);
        const comp: []const u8 = it.pre_comp orelse it.data;
        comp_bufs[i] = comp;
        try appendU32(&out, alloc, 0x04034b50);
        try appendU16(&out, alloc, 20); // version needed
        try appendU16(&out, alloc, it.flags);
        try appendU16(&out, alloc, it.method);
        try appendU16(&out, alloc, 0); // mod time
        try appendU16(&out, alloc, 0); // mod date
        try appendU32(&out, alloc, if (it.fake_crc) |c| c else std.hash.Crc32.hash(it.data));
        try appendU32(&out, alloc, @intCast(comp.len));
        try appendU32(&out, alloc, if (it.fake_uncomp) |u| u else @intCast(it.data.len));
        try appendU16(&out, alloc, @intCast(it.name.len));
        try appendU16(&out, alloc, 0); // extra
        try out.appendSlice(alloc, it.name);
        try out.appendSlice(alloc, comp);
    }

    const cd_start = out.items.len;
    for (items, 0..) |it, i| {
        const unix_type: u32 = if (it.mode != 0) (it.mode & 0o170000) else if (it.is_dir) 0o040000 else 0o100000;
        const mode_bits: u32 = if (it.mode != 0) (it.mode & 0o777) else if (it.is_dir) 0o755 else 0o644;
        const ext_attr = ((unix_type | mode_bits) << 16) | (if (it.is_dir) @as(u32, 16) else 0);
        try appendU32(&out, alloc, 0x02014b50);
        try appendU16(&out, alloc, 20); // version made by (20)
        try appendU16(&out, alloc, 20); // version needed
        try appendU16(&out, alloc, it.flags);
        try appendU16(&out, alloc, it.method);
        try appendU16(&out, alloc, 0);
        try appendU16(&out, alloc, 0);
        try appendU32(&out, alloc, if (it.fake_crc) |c| c else std.hash.Crc32.hash(it.data));
        try appendU32(&out, alloc, @intCast(comp_bufs[i].len));
        try appendU32(&out, alloc, if (it.fake_uncomp) |u| u else @intCast(it.data.len));
        try appendU16(&out, alloc, @intCast(it.name.len));
        try appendU16(&out, alloc, 0); // extra
        try appendU16(&out, alloc, 0); // comment
        try appendU16(&out, alloc, 0); // disk start
        try appendU16(&out, alloc, 0); // internal attr
        try appendU32(&out, alloc, ext_attr);
        try appendU32(&out, alloc, offs[i]);
        try out.appendSlice(alloc, it.name);
    }
    const cd_end = out.items.len;

    // EOCD
    try appendU32(&out, alloc, 0x06054b50);
    try appendU16(&out, alloc, 0);
    try appendU16(&out, alloc, 0);
    try appendU16(&out, alloc, @intCast(items.len));
    try appendU16(&out, alloc, @intCast(items.len));
    try appendU32(&out, alloc, @intCast(cd_end - cd_start));
    try appendU32(&out, alloc, @intCast(cd_start));
    try appendU16(&out, alloc, 0); // comment len

    return out.toOwnedSlice(alloc);
}

test "zip_unpack: store 与 raw deflate 正常解包（含目录 mode）" {
    const a = testing.allocator;
    // Node `zlib.deflateRawSync(Buffer.from("Zilt target zip deflate payload 1234567890"))` 固定向量
    const raw_deflate_hex = "8bcacc295128492c4a4f2d51a8ca2c5048494dcb492c49552848acccc94f4c5130343236313533b7b0340000";
    const expected = "Zilt target zip deflate payload 1234567890";
    const comp = try a.alloc(u8, raw_deflate_hex.len / 2);
    defer a.free(comp);
    _ = try std.fmt.hexToBytes(comp, raw_deflate_hex);

    const zip = try buildTestZip(a, &.{
        .{ .name = "zilt-plugin.json", .data = "{\"name\":\"x\"}", .mode = 0o644 },
        .{ .name = "bin/", .is_dir = true, .mode = 0o755 },
        .{ .name = "bin/tool", .data = "Zilt target zip deflate payload 1234567890", .method = 8, .mode = 0o755, .pre_comp = comp },
    });
    defer a.free(zip);

    const entries = try parseZipEntries(a, zip);
    defer {
        for (entries) |e| {
            a.free(e.path);
            if (!e.is_dir) a.free(e.data);
        }
        a.free(entries);
    }
    try testing.expectEqual(@as(usize, 3), entries.len);
    try testing.expect(entries[1].is_dir);
    try testing.expect(!entries[2].is_dir);
    try testing.expectEqualStrings(expected, entries[2].data);
    try testing.expectEqual(@as(u32, 0o755), entries[2].mode);
}

test "zip_unpack: Zip Slip 所有形态一律 UnsafePath" {
    const a = testing.allocator;
    const bad_names = [_][]const u8{
        "../evil.txt", "sub/../../evil.txt", "/abs.txt", "C:/win.txt", "C:evil.txt",
        "a\\b.txt", "a//b.txt", "./a.txt", "a/./b.txt", "sub/..", "dir//", "a\nb.txt",
    };
    for (bad_names) |n| {
        const zip = try buildTestZip(a, &.{.{ .name = n, .data = "x" }});
        defer a.free(zip);
        try testing.expectError(error.UnsafePath, parseZipEntries(a, zip));
    }
}

test "zip_unpack: 符号链接、特殊文件、加密与不支持的压缩方式拒绝" {
    const a = testing.allocator;
    {
        const z1 = try buildTestZip(a, &.{.{ .name = "link", .data = "/etc/passwd", .mode = 0o120777 }});
        defer a.free(z1);
        try testing.expectError(error.UnsupportedEntryType, parseZipEntries(a, z1));
    }
    {
        const z2 = try buildTestZip(a, &.{.{ .name = "x", .data = "x", .flags = 0x1 }});
        defer a.free(z2);
        try testing.expectError(error.EncryptedEntry, parseZipEntries(a, z2));
    }
    {
        const z3 = try buildTestZip(a, &.{.{ .name = "x", .data = "x", .method = 99 }});
        defer a.free(z3);
        try testing.expectError(error.UnsupportedCompression, parseZipEntries(a, z3));
    }
}

test "zip_unpack: 大小超限、CRC/长度伪造、重复路径与分卷拒绝" {
    const a = testing.allocator;
    {
        const z = try buildTestZip(a, &.{.{ .name = "big", .data = "x", .fake_uncomp = @intCast(max_file_bytes + 1) }});
        defer a.free(z);
        try testing.expectError(error.SizeLimitExceeded, parseZipEntries(a, z));
    }
    {
        const z = try buildTestZip(a, &.{.{ .name = "crc", .data = "hello", .fake_crc = 0x12345678 }});
        defer a.free(z);
        try testing.expectError(error.ChecksumMismatch, parseZipEntries(a, z));
    }
    {
        const z = try buildTestZip(a, &.{.{ .name = "len", .data = "hello", .fake_uncomp = 99 }});
        defer a.free(z);
        try testing.expectError(error.ChecksumMismatch, parseZipEntries(a, z));
    }
    {
        const z = try buildTestZip(a, &.{ .{ .name = "a.txt", .data = "1" }, .{ .name = "a.txt", .data = "2" } });
        defer a.free(z);
        try testing.expectError(error.DuplicatePath, parseZipEntries(a, z));
    }
    {
        var z = try buildTestZip(a, &.{.{ .name = "a", .data = "x" }});
        defer a.free(z);
        // 修改 EOCD 的 disk_number 为 1（偏移 len-22+4）
        const eo = z.len - 22;
        z[eo + 4] = 1;
        try testing.expectError(error.InvalidZip, parseZipEntries(a, z));
    }
}

test "zip_unpack: writeEntriesToDir 写盘且目录结构完整" {
    const a = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const zip = try buildTestZip(a, &.{
        .{ .name = "zilt-plugin.json", .data = "{\"name\":\"p\"}" },
        .{ .name = "bin/run", .data = "MZ-binary", .mode = 0o755 },
    });
    defer a.free(zip);
    const entries = try parseZipEntries(a, zip);
    defer {
        for (entries) |e| {
            a.free(e.path);
            if (!e.is_dir) a.free(e.data);
        }
        a.free(entries);
    }

    const dest = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/out", .{tmp.sub_path});
    defer a.free(dest);
    try writeEntriesToDir(testing.io, a, entries, dest);

    const run_path = try std.fmt.allocPrint(a, "{s}/bin/run", .{dest});
    defer a.free(run_path);
    const written = try Io.Dir.cwd().readFileAlloc(testing.io, run_path, a, .limited(1024));
    defer a.free(written);
    try testing.expectEqualStrings("MZ-binary", written);
}
