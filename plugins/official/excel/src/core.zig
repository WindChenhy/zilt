//! `excel` 官方插件核心：最小 XLSX（store-only zip + inlineStr/数字/布尔）读写（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidXlsx, TooLarge, UnsupportedZip, OutOfMemory };

pub const max_rows: usize = 10000;
pub const max_cols: usize = 200;
pub const max_cells: usize = 20000;
pub const max_xlsx_bytes: usize = 8 * 1024 * 1024;

pub const ReadResult = struct {
    sheet_name: []const u8,
    rows_json: []u8,
    row_count: usize,
    col_count: usize,
};

// ---------------------------------------------------------------------------
// 写：最小 XLSX（store-only ZIP）
// ---------------------------------------------------------------------------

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

const ZipInput = struct { name: []const u8, data: []const u8 };

fn buildZip(alloc: std.mem.Allocator, entries: []const ZipInput) Error![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var central: std.ArrayListUnmanaged(u8) = .empty;
    defer central.deinit(alloc);
    const dos_date: u16 = 0x0021; // 1980-01-01
    const dos_time: u16 = 0;
    for (entries) |e| {
        const offset: u32 = @intCast(out.items.len);
        const crc = std.hash.Crc32.hash(e.data);
        const name_len: u16 = @intCast(e.name.len);
        const size: u32 = @intCast(e.data.len);
        // local file header
        try appendU32(&out, alloc, 0x04034b50);
        try appendU16(&out, alloc, 20);
        try appendU16(&out, alloc, 0);
        try appendU16(&out, alloc, 0); // store
        try appendU16(&out, alloc, dos_time);
        try appendU16(&out, alloc, dos_date);
        try appendU32(&out, alloc, crc);
        try appendU32(&out, alloc, size);
        try appendU32(&out, alloc, size);
        try appendU16(&out, alloc, name_len);
        try appendU16(&out, alloc, 0);
        try out.appendSlice(alloc, e.name);
        try out.appendSlice(alloc, e.data);
        // central directory
        try appendU32(&central, alloc, 0x02014b50);
        try appendU16(&central, alloc, 20);
        try appendU16(&central, alloc, 20);
        try appendU16(&central, alloc, 0);
        try appendU16(&central, alloc, 0);
        try appendU16(&central, alloc, dos_time);
        try appendU16(&central, alloc, dos_date);
        try appendU32(&central, alloc, crc);
        try appendU32(&central, alloc, size);
        try appendU32(&central, alloc, size);
        try appendU16(&central, alloc, name_len);
        try appendU16(&central, alloc, 0);
        try appendU16(&central, alloc, 0);
        try appendU16(&central, alloc, 0);
        try appendU16(&central, alloc, 0);
        try appendU32(&central, alloc, 0o100644 << 16);
        try appendU32(&central, alloc, offset);
        try central.appendSlice(alloc, e.name);
    }
    const cd_offset: u32 = @intCast(out.items.len);
    const cd_size: u32 = @intCast(central.items.len);
    try out.appendSlice(alloc, central.items);
    // EOCD
    try appendU32(&out, alloc, 0x06054b50);
    try appendU16(&out, alloc, 0);
    try appendU16(&out, alloc, 0);
    try appendU16(&out, alloc, @intCast(entries.len));
    try appendU16(&out, alloc, @intCast(entries.len));
    try appendU32(&out, alloc, cd_size);
    try appendU32(&out, alloc, cd_offset);
    try appendU16(&out, alloc, 0);
    return out.toOwnedSlice(alloc);
}

fn appendXmlEscaped(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), text: []const u8) !void {
    for (text) |c| {
        switch (c) {
            '&' => try out.appendSlice(alloc, "&amp;"),
            '<' => try out.appendSlice(alloc, "&lt;"),
            '>' => try out.appendSlice(alloc, "&gt;"),
            '"' => try out.appendSlice(alloc, "&quot;"),
            '\'' => try out.appendSlice(alloc, "&apos;"),
            '\t', '\n', '\r' => try out.append(alloc, c),
            else => {
                if (c < 0x20) {
                    try out.append(alloc, ' ');
                } else {
                    try out.append(alloc, c);
                }
            },
        }
    }
}

fn colLetters(alloc: std.mem.Allocator, col_in: usize) ![]u8 {
    var col = col_in;
    var buf: [8]u8 = undefined;
    var n: usize = 0;
    while (true) {
        buf[n] = @intCast('A' + (col % 26));
        n += 1;
        if (col < 26) break;
        col = col / 26 - 1;
    }
    const out = alloc.alloc(u8, n) catch return error.OutOfMemory;
    for (0..n) |i| out[i] = buf[n - 1 - i];
    return out;
}

fn validSheetName(name: []const u8) bool {
    if (name.len == 0 or name.len > 31) return false;
    for (name) |c| {
        if (c < 0x20 or std.mem.indexOfScalar(u8, "[]:*?/\\", c) != null) return false;
    }
    return true;
}

/// 把 JSON 风格的二维数组（行 → 单元格）写成最小 XLSX 字节（字符串用 inlineStr）。
pub fn writeXlsx(alloc: std.mem.Allocator, rows: std.json.Value, sheet_name_in: ?[]const u8) Error![]u8 {
    if (rows != .array) return error.InvalidXlsx;
    if (rows.array.items.len > max_rows) return error.TooLarge;
    const sheet_name = sheet_name_in orelse "Sheet1";
    if (!validSheetName(sheet_name)) return error.InvalidXlsx;

    var sheet: std.ArrayListUnmanaged(u8) = .empty;
    errdefer sheet.deinit(alloc);
    try sheet.appendSlice(alloc, "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>");
    var total_cells: usize = 0;
    for (rows.array.items, 0..) |row_v, r_idx| {
        if (row_v != .array) return error.InvalidXlsx;
        if (row_v.array.items.len > max_cols) return error.TooLarge;
        try sheet.print(alloc, "<row r=\"{d}\">", .{r_idx + 1});
        for (row_v.array.items, 0..) |cell, c_idx| {
            total_cells += 1;
            if (total_cells > max_cells) return error.TooLarge;
            const col = try colLetters(alloc, c_idx);
            switch (cell) {
                .string => |s| {
                    if (s.len > 64 * 1024) return error.TooLarge;
                    try sheet.print(alloc, "<c r=\"{s}{d}\" t=\"inlineStr\"><is><t xml:space=\"preserve\">", .{ col, r_idx + 1 });
                    try appendXmlEscaped(alloc, &sheet, s);
                    try sheet.appendSlice(alloc, "</t></is></c>");
                },
                .integer => |i| try sheet.print(alloc, "<c r=\"{s}{d}\"><v>{d}</v></c>", .{ col, r_idx + 1, i }),
                .float => |f| {
                    if (!std.math.isFinite(f)) return error.InvalidXlsx;
                    try sheet.print(alloc, "<c r=\"{s}{d}\"><v>{d}</v></c>", .{ col, r_idx + 1, f });
                },
                .bool => |b| try sheet.print(alloc, "<c r=\"{s}{d}\" t=\"b\"><v>{d}</v></c>", .{ col, r_idx + 1, if (b) @as(u8, 1) else 0 }),
                .null => try sheet.print(alloc, "<c r=\"{s}{d}\"/>", .{ col, r_idx + 1 }),
                else => return error.InvalidXlsx,
            }
        }
        try sheet.appendSlice(alloc, "</row>");
    }
    try sheet.appendSlice(alloc, "</sheetData></worksheet>");

    var wb: std.ArrayListUnmanaged(u8) = .empty;
    errdefer wb.deinit(alloc);
    try wb.appendSlice(alloc, "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"");
    try appendXmlEscaped(alloc, &wb, sheet_name);
    try wb.appendSlice(alloc, "\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>");

    const content_types = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>";
    const root_rels = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>";
    const wb_rels = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>";

    const entries = [_]ZipInput{
        .{ .name = "[Content_Types].xml", .data = content_types },
        .{ .name = "_rels/.rels", .data = root_rels },
        .{ .name = "xl/workbook.xml", .data = wb.items },
        .{ .name = "xl/_rels/workbook.xml.rels", .data = wb_rels },
        .{ .name = "xl/worksheets/sheet1.xml", .data = sheet.items },
    };
    return buildZip(alloc, &entries);
}

// ---------------------------------------------------------------------------
// 读：最小 ZIP 解析（store / raw deflate）+ XML 取单元格
// ---------------------------------------------------------------------------

const ZipEntry = struct { name: []const u8, data: []const u8 };

fn readU16(b: []const u8, off: usize) u16 {
    return @as(u16, b[off]) | (@as(u16, b[off + 1]) << 8);
}

fn readU32(b: []const u8, off: usize) u32 {
    return @as(u32, b[off]) | (@as(u32, b[off + 1]) << 8) | (@as(u32, b[off + 2]) << 16) | (@as(u32, b[off + 3]) << 24);
}

fn inflateRaw(alloc: std.mem.Allocator, comp: []const u8, uncomp_size: usize) Error![]u8 {
    const out = alloc.alloc(u8, uncomp_size) catch return error.OutOfMemory;
    errdefer alloc.free(out);
    var in: std.Io.Reader = .fixed(comp);
    var dec = std.compress.flate.Decompress.init(&in, .raw, &.{});
    var ow: std.Io.Writer = .fixed(out);
    const written = dec.reader.streamRemaining(&ow) catch return error.InvalidXlsx;
    if (written != uncomp_size or ow.end != uncomp_size) return error.InvalidXlsx;
    return out;
}

fn safeZipName(name: []const u8) bool {
    if (name.len == 0 or name.len > 256) return false;
    if (name[0] == '/' or std.mem.indexOfScalar(u8, name, '\\') != null) return false;
    var it = std.mem.splitScalar(u8, name, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

fn parseZipEntries(alloc: std.mem.Allocator, zip: []const u8) Error![]ZipEntry {
    if (zip.len < 22 or zip.len > max_xlsx_bytes) return error.InvalidXlsx;
    const min_pos: usize = if (zip.len > 22 + 65535) zip.len - (22 + 65535) else 0;
    var eocd: ?usize = null;
    var pos: usize = zip.len - 22;
    while (true) {
        if (readU32(zip, pos) == 0x06054b50) {
            const comment_len = readU16(zip, pos + 20);
            if (pos + 22 + comment_len == zip.len) {
                eocd = pos;
                break;
            }
        }
        if (pos == min_pos) break;
        pos -= 1;
    }
    const eocd_pos = eocd orelse return error.InvalidXlsx;
    const entries_total = readU16(zip, eocd_pos + 10);
    if (entries_total == 0 or entries_total > 1000) return error.InvalidXlsx;
    if (readU16(zip, eocd_pos + 4) != 0 or readU16(zip, eocd_pos + 6) != 0) return error.InvalidXlsx;
    const cd_size = readU32(zip, eocd_pos + 12);
    const cd_offset = readU32(zip, eocd_pos + 16);
    if (@as(u64, cd_offset) + @as(u64, cd_size) > eocd_pos) return error.InvalidXlsx;

    var entries: std.ArrayListUnmanaged(ZipEntry) = .empty;
    var total_uncomp: usize = 0;
    var p: usize = cd_offset;
    var i: usize = 0;
    while (i < entries_total) : (i += 1) {
        if (p + 46 > zip.len or readU32(zip, p) != 0x02014b50) return error.InvalidXlsx;
        const flags = readU16(zip, p + 8);
        const method = readU16(zip, p + 10);
        const crc = readU32(zip, p + 16);
        const comp_size = readU32(zip, p + 20);
        const uncomp_size = readU32(zip, p + 24);
        const name_len = readU16(zip, p + 28);
        const extra_len = readU16(zip, p + 30);
        const comment_len = readU16(zip, p + 32);
        const local_off = readU32(zip, p + 42);
        const next_p = p + 46 + @as(usize, name_len) + extra_len + comment_len;
        if (next_p > zip.len) return error.InvalidXlsx;
        const name = zip[p + 46 .. p + 46 + name_len];
        if (!safeZipName(name)) return error.InvalidXlsx;
        if ((flags & 0x1) != 0) return error.UnsupportedZip;
        if (comp_size == 0xffffffff or uncomp_size == 0xffffffff or local_off == 0xffffffff) return error.InvalidXlsx;
        if (uncomp_size > max_xlsx_bytes or total_uncomp + uncomp_size > max_xlsx_bytes) return error.TooLarge;
        total_uncomp += uncomp_size;

        if (local_off + 30 > zip.len or readU32(zip, local_off) != 0x04034b50) return error.InvalidXlsx;
        const l_name_len = readU16(zip, local_off + 26);
        const l_extra_len = readU16(zip, local_off + 28);
        const data_start = @as(usize, local_off) + 30 + l_name_len + l_extra_len;
        if (data_start + @as(usize, comp_size) > zip.len) return error.InvalidXlsx;
        const comp_data = zip[data_start .. data_start + comp_size];
        var data: []const u8 = undefined;
        if (method == 0) {
            if (comp_size != uncomp_size) return error.InvalidXlsx;
            data = comp_data;
        } else if (method == 8) {
            data = try inflateRaw(alloc, comp_data, uncomp_size);
        } else return error.UnsupportedZip;
        if (std.hash.Crc32.hash(data) != crc) return error.InvalidXlsx;
        const name_copy = alloc.dupe(u8, name) catch return error.OutOfMemory;
        try entries.append(alloc, .{ .name = name_copy, .data = data });
        p = next_p;
    }
    return entries.toOwnedSlice(alloc);
}

fn findEntry(entries: []const ZipEntry, name: []const u8) ?[]const u8 {
    for (entries) |e| if (std.mem.eql(u8, e.name, name)) return e.data;
    return null;
}

fn decodeXmlEntities(alloc: std.mem.Allocator, text: []const u8) Error![]const u8 {
    if (std.mem.indexOfScalar(u8, text, '&') == null) return alloc.dupe(u8, text) catch return error.OutOfMemory;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '&') {
            if (std.mem.indexOfScalarPos(u8, text, i, ';')) |semi| {
                const ent = text[i + 1 .. semi];
                var mapped: ?[]const u8 = null;
                if (std.mem.eql(u8, ent, "amp")) mapped = "&" else if (std.mem.eql(u8, ent, "lt")) mapped = "<" else if (std.mem.eql(u8, ent, "gt")) mapped = ">" else if (std.mem.eql(u8, ent, "quot")) mapped = "\"" else if (std.mem.eql(u8, ent, "apos")) mapped = "'";
                if (mapped) |m| {
                    try out.appendSlice(alloc, m);
                    i = semi + 1;
                    continue;
                }
                if (ent.len >= 2 and ent[0] == '#') {
                    var cp: u21 = 0;
                    if (ent[1] == 'x' or ent[1] == 'X') {
                        cp = std.fmt.parseInt(u21, ent[2..], 16) catch 0;
                    } else {
                        cp = std.fmt.parseInt(u21, ent[1..], 10) catch 0;
                    }
                    if (cp > 0 and cp <= 0x10ffff) {
                        var ubuf: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(cp, &ubuf) catch 0;
                        try out.appendSlice(alloc, ubuf[0..n]);
                        i = semi + 1;
                        continue;
                    }
                }
            }
        }
        try out.append(alloc, text[i]);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

fn getAttr(attrs: []const u8, name: []const u8) ?[]const u8 {
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, attrs, pos, name)) |at| {
        const before_ok = at == 0 or attrs[at - 1] == ' ' or attrs[at - 1] == '\t';
        const after = at + name.len;
        if (!before_ok or after + 1 >= attrs.len) {
            pos = at + name.len;
            continue;
        }
        var j = after;
        while (j < attrs.len and (attrs[j] == ' ' or attrs[j] == '\t')) j += 1;
        if (j >= attrs.len or attrs[j] != '=') {
            pos = at + name.len;
            continue;
        }
        j += 1;
        while (j < attrs.len and (attrs[j] == ' ' or attrs[j] == '\t')) j += 1;
        if (j >= attrs.len or (attrs[j] != '"' and attrs[j] != '\'')) return null;
        const q = attrs[j];
        const start = j + 1;
        const end = std.mem.indexOfScalarPos(u8, attrs, start, q) orelse return null;
        return attrs[start..end];
    }
    return null;
}

fn extractTagTextInner(inner: []const u8, tag: []const u8) ?[]const u8 {
    var open_buf: [32]u8 = undefined;
    var close_buf: [32]u8 = undefined;
    const open = std.fmt.bufPrint(&open_buf, "<{s}", .{tag}) catch return null;
    const close = std.fmt.bufPrint(&close_buf, "</{s}>", .{tag}) catch return null;
    const start_tag = std.mem.indexOf(u8, inner, open) orelse return null;
    const gt = std.mem.indexOfScalarPos(u8, inner, start_tag + open.len, '>') orelse return null;
    const val_start = gt + 1;
    const end = std.mem.indexOfPos(u8, inner, val_start, close) orelse return null;
    return inner[val_start..end];
}

fn extractAllTagTexts(alloc: std.mem.Allocator, text: []const u8, tag: []const u8) Error![]const u8 {
    var open_buf: [32]u8 = undefined;
    var close_buf: [32]u8 = undefined;
    const open = std.fmt.bufPrint(&open_buf, "<{s}", .{tag}) catch return error.OutOfMemory;
    const close = std.fmt.bufPrint(&close_buf, "</{s}>", .{tag}) catch return error.OutOfMemory;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, text, pos, open)) |at| {
        const next_ch = if (at + open.len < text.len) text[at + open.len] else 0;
        if (!(next_ch == '>' or next_ch == ' ' or next_ch == '\t' or next_ch == '/')) {
            pos = at + open.len;
            continue;
        }
        const gt = std.mem.indexOfScalarPos(u8, text, at + open.len, '>') orelse break;
        if (gt > at and text[gt - 1] == '/') {
            pos = gt + 1;
            continue;
        }
        const val_start = gt + 1;
        const end = std.mem.indexOfPos(u8, text, val_start, close) orelse break;
        const decoded = try decodeXmlEntities(alloc, text[val_start..end]);
        try out.appendSlice(alloc, decoded);
        pos = end + close.len;
    }
    return out.toOwnedSlice(alloc);
}

const sharedStrings = struct {
    fn get(alloc: std.mem.Allocator, entries: []const ZipEntry) Error![]const []const u8 {
        const xml = findEntry(entries, "xl/sharedStrings.xml") orelse return alloc.alloc([]const u8, 0) catch error.OutOfMemory;
        var list: std.ArrayListUnmanaged([]const u8) = .empty;
        var pos: usize = 0;
        while (std.mem.indexOfPos(u8, xml, pos, "<si")) |at| {
            const next_ch = if (at + 3 < xml.len) xml[at + 3] else 0;
            if (!(next_ch == '>' or next_ch == ' ' or next_ch == '/')) {
                pos = at + 3;
                continue;
            }
            const start_end = std.mem.indexOfScalarPos(u8, xml, at, '>') orelse break;
            const end = std.mem.indexOfPos(u8, xml, start_end, "</si>") orelse break;
            const s = try extractAllTagTexts(alloc, xml[start_end + 1 .. end], "t");
            try list.append(alloc, s);
            pos = end + 5;
        }
        return list.toOwnedSlice(alloc);
    }
};

const CellVal = union(enum) {
    string: []const u8,
    int: i64,
    float: f64,
    boolean: bool,
    empty: void,
};

fn parseCellRef(ref: []const u8) ?struct { row: usize, col: usize } {
    if (ref.len < 2 or ref.len > 16) return null;
    var i: usize = 0;
    var col: usize = 0;
    while (i < ref.len and std.ascii.isUpper(ref[i])) : (i += 1) {
        col = col * 26 + (ref[i] - 'A' + 1);
        if (col > max_cols) return null;
    }
    if (i == 0 or i >= ref.len) return null;
    const row = std.fmt.parseInt(usize, ref[i..], 10) catch return null;
    if (row == 0 or row > max_rows) return null;
    return .{ .row = row - 1, .col = col - 1 };
}

fn parseSheet(alloc: std.mem.Allocator, xml: []const u8, shared: []const []const u8) Error!ReadResult {
    var cells: std.AutoHashMapUnmanaged(u64, CellVal) = .empty;
    var max_row: usize = 0;
    var max_col: usize = 0;
    var have_cell = false;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, xml, pos, "<c")) |at| {
        const next_ch = if (at + 2 < xml.len) xml[at + 2] else 0;
        if (!(next_ch == ' ' or next_ch == '>' or next_ch == '/')) {
            pos = at + 2;
            continue;
        }
        const gt = std.mem.indexOfScalarPos(u8, xml, at + 2, '>') orelse break;
        const start_tag = xml[at + 2 .. gt];
        const self_closing = gt > at + 2 and xml[gt - 1] == '/';
        var end_tag_pos = gt + 1;
        var inner: []const u8 = "";
        if (!self_closing) {
            const close = std.mem.indexOfPos(u8, xml, gt + 1, "</c>") orelse return error.InvalidXlsx;
            inner = xml[gt + 1 .. close];
            end_tag_pos = close + 4;
        }
        pos = end_tag_pos;
        const ref = getAttr(start_tag, "r") orelse return error.InvalidXlsx;
        const rc = parseCellRef(ref) orelse return error.InvalidXlsx;
        const t_attr = getAttr(start_tag, "t");
        var val: CellVal = .{ .empty = {} };
        if (!self_closing) {
            const v_text = extractTagTextInner(inner, "v");
            if (t_attr != null and std.mem.eql(u8, t_attr.?, "inlineStr")) {
                const s = try extractAllTagTexts(alloc, inner, "t");
                val = .{ .string = s };
            } else if (t_attr != null and std.mem.eql(u8, t_attr.?, "s")) {
                const vt = v_text orelse return error.InvalidXlsx;
                const idx = std.fmt.parseInt(usize, std.mem.trim(u8, vt, " \t\r\n"), 10) catch return error.InvalidXlsx;
                if (idx >= shared.len) return error.InvalidXlsx;
                val = .{ .string = shared[idx] };
            } else if (t_attr != null and std.mem.eql(u8, t_attr.?, "str")) {
                const vt = v_text orelse "";
                val = .{ .string = try decodeXmlEntities(alloc, vt) };
            } else if (t_attr != null and std.mem.eql(u8, t_attr.?, "b")) {
                const vt = v_text orelse return error.InvalidXlsx;
                const trim = std.mem.trim(u8, vt, " \t\r\n");
                val = .{ .boolean = std.mem.eql(u8, trim, "1") or std.ascii.eqlIgnoreCase(trim, "true") };
            } else if (v_text) |vt| {
                const trim = std.mem.trim(u8, vt, " \t\r\n");
                if (trim.len > 0) {
                    if (std.fmt.parseInt(i64, trim, 10)) |iv| {
                        val = .{ .int = iv };
                    } else |_| {
                        if (std.fmt.parseFloat(f64, trim)) |fv| {
                            if (!std.math.isFinite(fv)) return error.InvalidXlsx;
                            val = .{ .float = fv };
                        } else |_| {
                            val = .{ .string = try decodeXmlEntities(alloc, trim) };
                        }
                    }
                }
            }
        }
        const key: u64 = (@as(u64, rc.row) << 32) | rc.col;
        const gop = cells.getOrPut(alloc, key) catch return error.OutOfMemory;
        gop.value_ptr.* = val;
        if (cells.count() > max_cells) return error.TooLarge;
        if (rc.row > max_row) max_row = rc.row;
        if (rc.col > max_col) max_col = rc.col;
        have_cell = true;
    }

    var rows_json: std.ArrayListUnmanaged(u8) = .empty;
    try rows_json.append(alloc, '[');
    for (0..if (have_cell) max_row + 1 else 0) |r| {
        if (r != 0) try rows_json.append(alloc, ',');
        try rows_json.append(alloc, '[');
        for (0..if (have_cell) max_col + 1 else 0) |c| {
            if (c != 0) try rows_json.append(alloc, ',');
            const key: u64 = (@as(u64, r) << 32) | c;
            const v = cells.get(key);
            if (v == null) {
                try rows_json.appendSlice(alloc, "null");
                continue;
            }
            switch (v.?) {
                .string => |s| {
                    const q = std.json.Stringify.valueAlloc(alloc, s, .{}) catch return error.OutOfMemory;
                    try rows_json.appendSlice(alloc, q);
                },
                .int => |iv| try rows_json.print(alloc, "{d}", .{iv}),
                .float => |fv| {
                    const q = std.json.Stringify.valueAlloc(alloc, fv, .{}) catch return error.OutOfMemory;
                    try rows_json.appendSlice(alloc, q);
                },
                .boolean => |bv| try rows_json.appendSlice(alloc, if (bv) "true" else "false"),
                .empty => try rows_json.appendSlice(alloc, "null"),
            }
        }
        try rows_json.append(alloc, ']');
    }
    try rows_json.append(alloc, ']');

    // 工作表名由 readXlsx 从 workbook.xml 解析填充（缺省 Sheet1）
    return .{
        .sheet_name = "Sheet1",
        .rows_json = try rows_json.toOwnedSlice(alloc),
        .row_count = if (have_cell) max_row + 1 else 0,
        .col_count = if (have_cell) max_col + 1 else 0,
    };
}

pub fn readXlsx(alloc: std.mem.Allocator, bytes: []const u8) Error!ReadResult {
    if (bytes.len > max_xlsx_bytes) return error.TooLarge;
    const entries = try parseZipEntries(alloc, bytes);
    const sheet_xml = findEntry(entries, "xl/worksheets/sheet1.xml") orelse blk: {
        for (entries) |e| {
            if (std.mem.startsWith(u8, e.name, "xl/worksheets/") and std.mem.endsWith(u8, e.name, ".xml")) break :blk e.data;
        }
        return error.InvalidXlsx;
    };
    const shared = try sharedStrings.get(alloc, entries);
    var result = try parseSheet(alloc, sheet_xml, shared);
    if (findEntry(entries, "xl/workbook.xml")) |wb_xml| {
        if (std.mem.indexOf(u8, wb_xml, "<sheet ")) |at| {
            const gt = std.mem.indexOfScalarPos(u8, wb_xml, at, '>') orelse wb_xml.len;
            const start_tag = wb_xml[at..gt];
            if (getAttr(start_tag, "name")) |raw_name| {
                result.sheet_name = try decodeXmlEntities(alloc, raw_name);
            }
        }
    }
    return result;
}

const testing = std.testing;

fn parseRows(a: std.mem.Allocator, text: []const u8) !std.json.Value {
    const p = try std.json.parseFromSlice(std.json.Value, a, text, .{});
    return p.value;
}

test "excel core: 写入并回读 XLSX（字符串/数字/布尔/null/Unicode）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try parseRows(a, "[[\"名称\",\"数量\",\"flag\"],[\"Zilt & <插件>\",42,true],[null,3.5,false]]");
    const bytes = try writeXlsx(a, rows, "Demo");
    try testing.expect(bytes.len > 200);
    try testing.expectEqual(@as(u32, 0x04034b50), readU32(bytes, 0));
    const res = try readXlsx(a, bytes);
    try testing.expectEqualStrings("Demo", res.sheet_name);
    try testing.expectEqual(@as(usize, 3), res.row_count);
    try testing.expectEqual(@as(usize, 3), res.col_count);
    try testing.expectEqualStrings("[[\"名称\",\"数量\",\"flag\"],[\"Zilt & <插件>\",42,true],[null,3.5,false]]", res.rows_json);
}

test "excel core: 非法工作表名/嵌套值/坏字节拒绝" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try parseRows(a, "[[1]]");
    try testing.expectError(error.InvalidXlsx, writeXlsx(a, rows, "bad/name"));
    const nested = try parseRows(a, "[[{\"a\":1}]]");
    try testing.expectError(error.InvalidXlsx, writeXlsx(a, nested, "ok"));
    try testing.expectError(error.InvalidXlsx, readXlsx(a, "not a zip"));
    try testing.expectError(error.InvalidXlsx, readXlsx(a, ""));
}
