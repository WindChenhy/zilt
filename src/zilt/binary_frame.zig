//! v1.0.1-i：跨平台二进制 IPC 帧化通道（macOS / Linux / WebKit evaluate 传输）。
//!
//! Windows 走 WebView2 `PostSharedBufferToScript` 零拷贝共享内存；WebKit 平台没有
//! SharedBuffer 等价 API，因此在 evaluate 文本通道上定义**帧化二进制协议**：
//!   magic "ZBF1"（4）
//!   flags u8（bit0 = final）
//!   seq u32 LE
//!   total u32 LE（完整载荷字节数）
//!   chunk_len u32 LE
//!   chunk bytes
//!   fnv1a32 u32 LE（覆盖 header[0..17] + chunk）
//! 每帧 ≤ `chunk_size`（32 KiB）；`encodeAll` 产生有序帧序列，JS 侧
//! `__ziltBinaryFrame` 逐帧校验/累积/总量核对后发射既有 `__zilt.sharedBuffer` 事件。
//! 旧的单次 base64 函数（`__ziltSharedBufferArrived`）保留为回退兼容路径。
//! **边界**：传输仍是 base64 文本（非零拷贝），收益是帧级校验、可背压/可定位错误。

const std = @import("std");

pub const magic = "ZBF1";
pub const header_len = 17;
pub const trailer_len = 4;
pub const chunk_size = 32 * 1024;
pub const flag_final: u8 = 1;

pub const EncodeError = error{OutOfMemory};
pub const DecodeError = error{ InvalidFrame, ChecksumMismatch };

/// FNV-1a 32 位（与 runtime JS `zilt.channel.fnv1a32` 同一算法）。
pub fn fnv1a32(bytes: []const u8) u32 {
    var h: u32 = 0x811c9dc5;
    for (bytes) |b| {
        h ^= b;
        h *%= 0x01000193;
    }
    return h;
}

/// 载荷需要的帧数（空载荷也占 1 帧 final=1）。
pub fn frameCount(total: usize) usize {
    if (total == 0) return 1;
    return (total + chunk_size - 1) / chunk_size;
}

/// 编码一帧：header + chunk + 尾校验。
pub fn encodeFrame(alloc: std.mem.Allocator, chunk: []const u8, seq: u32, total: u32, final: bool) EncodeError![]u8 {
    const frame = try alloc.alloc(u8, header_len + chunk.len + trailer_len);
    @memcpy(frame[0..4], magic);
    frame[4] = if (final) flag_final else 0;
    std.mem.writeInt(u32, frame[5..9], seq, .little);
    std.mem.writeInt(u32, frame[9..13], total, .little);
    std.mem.writeInt(u32, frame[13..17], @intCast(chunk.len), .little);
    @memcpy(frame[17 .. 17 + chunk.len], chunk);
    var h: u32 = 0x811c9dc5;
    for (frame[0 .. header_len + chunk.len]) |b| {
        h ^= b;
        h *%= 0x01000193;
    }
    std.mem.writeInt(u32, frame[header_len + chunk.len ..][0..4], h, .little);
    return frame;
}

pub const FrameView = struct {
    seq: u32,
    total: u32,
    final: bool,
    chunk: []const u8,
};

/// 解码 + 校验一帧（不做顺序/累积检查——那是接收方状态机的事）。
pub fn decodeFrame(frame: []const u8) DecodeError!FrameView {
    if (frame.len < header_len + trailer_len) return error.InvalidFrame;
    if (!std.mem.eql(u8, frame[0..4], magic)) return error.InvalidFrame;
    const flags = frame[4];
    if ((flags & ~flag_final) != 0) return error.InvalidFrame;
    const seq = std.mem.readInt(u32, frame[5..9], .little);
    const total = std.mem.readInt(u32, frame[9..13], .little);
    const clen = std.mem.readInt(u32, frame[13..17], .little);
    if (frame.len != header_len + clen + trailer_len) return error.InvalidFrame;
    if (clen > chunk_size) return error.InvalidFrame;
    const chunk = frame[header_len .. header_len + clen];
    var h: u32 = 0x811c9dc5;
    for (frame[0 .. header_len + clen]) |b| {
        h ^= b;
        h *%= 0x01000193;
    }
    const want = std.mem.readInt(u32, frame[header_len + clen ..][0..4], .little);
    if (h != want) return error.ChecksumMismatch;
    return .{ .seq = seq, .total = total, .final = (flags & flag_final) != 0, .chunk = chunk };
}

pub const Encoded = struct {
    frames: [][]u8,

    pub fn deinit(self: *Encoded, alloc: std.mem.Allocator) void {
        for (self.frames) |f| alloc.free(f);
        alloc.free(self.frames);
        self.frames = &.{};
    }
};

/// 把整个载荷编码为有序帧（每帧 ≤ 32 KiB；最后一帧 final=1）。
pub fn encodeAll(alloc: std.mem.Allocator, payload: []const u8) EncodeError!Encoded {
    const n = frameCount(payload.len);
    const frames = try alloc.alloc([]u8, n);
    var done: usize = 0;
    errdefer {
        for (frames[0..done]) |f| alloc.free(f);
        alloc.free(frames);
    }
    var off: usize = 0;
    var seq: u32 = 0;
    while (seq < n) : (seq += 1) {
        const end = @min(off + chunk_size, payload.len);
        const chunk = payload[off..end];
        frames[seq] = try encodeFrame(alloc, chunk, seq, @intCast(payload.len), seq + 1 == n);
        done = seq + 1;
        off = end;
    }
    return .{ .frames = frames };
}

const testing = std.testing;

test "binary_frame: fnv1a32 已知向量与帧数计算" {
    try testing.expectEqual(@as(u32, 0x811c9dc5), fnv1a32(""));
    try testing.expectEqual(@as(u32, 0xe40c292c), fnv1a32("a"));
    try testing.expectEqual(@as(u32, 0xbf9cf968), fnv1a32("foobar"));
    try testing.expectEqual(@as(usize, 1), frameCount(0));
    try testing.expectEqual(@as(usize, 1), frameCount(1));
    try testing.expectEqual(@as(usize, 1), frameCount(chunk_size));
    try testing.expectEqual(@as(usize, 2), frameCount(chunk_size + 1));
    try testing.expectEqual(@as(usize, 3), frameCount(3 * chunk_size));
}

test "binary_frame: encodeAll/decodeFrame 往返（空/单帧/多帧/跨块）" {
    const alloc = testing.allocator;
    const sizes = [_]usize{ 0, 1, 17, chunk_size - 1, chunk_size, chunk_size + 1, 3 * chunk_size + 123 };
    for (sizes) |n| {
        const payload = try alloc.alloc(u8, n);
        defer alloc.free(payload);
        for (payload, 0..) |*b, i| b.* = @truncate((i *% 37 +% 11) & 0xff);

        var enc = try encodeAll(alloc, payload);
        defer enc.deinit(alloc);
        try testing.expectEqual(frameCount(n), enc.frames.len);

        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(alloc);
        for (enc.frames, 0..) |frame, i| {
            const v = try decodeFrame(frame);
            try testing.expectEqual(@as(u32, @intCast(i)), v.seq);
            try testing.expectEqual(@as(u32, @intCast(n)), v.total);
            try testing.expectEqual(i + 1 == enc.frames.len, v.final);
            try testing.expect(v.chunk.len <= chunk_size);
            try out.appendSlice(alloc, v.chunk);
        }
        try testing.expectEqualSlices(u8, payload, out.items);
    }
}

test "binary_frame: 篡改与畸形帧被拒" {
    const alloc = testing.allocator;
    var enc = try encodeAll(alloc, "hello framed binary world");
    defer enc.deinit(alloc);
    const good = enc.frames[0];
    try testing.expect(good.len > header_len + trailer_len);

    // 载荷位翻转 → checksum mismatch
    var bad = try alloc.dupe(u8, good);
    defer alloc.free(bad);
    bad[header_len] ^= 0x01;
    try testing.expectError(error.ChecksumMismatch, decodeFrame(bad));
    // magic 破坏
    bad[header_len] ^= 0x01;
    bad[0] = 'X';
    try testing.expectError(error.InvalidFrame, decodeFrame(bad));
    // 截断
    try testing.expectError(error.InvalidFrame, decodeFrame(good[0 .. good.len - 1]));
    // 保留 flags 位非零
    var bad2 = try alloc.dupe(u8, good);
    defer alloc.free(bad2);
    bad2[4] = 0x02;
    try testing.expectError(error.InvalidFrame, decodeFrame(bad2));
}
