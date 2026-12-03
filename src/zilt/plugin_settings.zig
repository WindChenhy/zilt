//! Host-independent plugin settings schema validation and atomic persistence.
//!
//! Values are deliberately limited to the JSON-Schema subset consumed by the
//! plugin settings RPCs. The module owns no Host state and performs no locking;
//! callers serialize operations for a given plugin.

const std = @import("std");
const json = std.json;

pub const Error = error{
    OutOfMemory,
    InvalidPluginName,
    InvalidSettingsSchema,
    UnknownSettingType,
    InvalidSettingDefault,
    InvalidSettingsFile,
    SettingsTooLarge,
    UnknownSettingKey,
    MissingRequiredSetting,
    SettingNotFound,
    InvalidSettingValue,
    SettingsIo,
};

pub const Limits = struct {
    max_file_bytes: usize = 64 * 1024,
    max_value_bytes: usize = 16 * 1024,
    max_keys: usize = 128,
    max_array_items: usize = 256,
    max_depth: u8 = 8,
};

const Kind = enum {
    string,
    integer,
    number,
    boolean,
    array,
};

const Property = struct {
    name: []const u8,
    kind: Kind,
    nullable: bool = false,
    enum_values: []const json.Value = &.{},
    default_value: ?json.Value = null,
    items: ?*const Property = null,
    required: bool = false,
};

const CompiledSchema = struct {
    root: json.Value,
    properties: []Property,
};

pub fn validateSchema(alloc: std.mem.Allocator, schema_json: []const u8) Error!void {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    _ = try compileSchema(arena.allocator(), schema_json, .{});
}

pub fn loadValues(
    alloc: std.mem.Allocator,
    app_data_root: ?[]const u8,
    plugin_name: []const u8,
    schema_json: []const u8,
    limits: Limits,
) Error!json.Value {
    try validatePluginName(plugin_name);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const schema = try compileSchema(arena.allocator(), schema_json, limits);
    const merged = try loadMerged(arena.allocator(), app_data_root, plugin_name, &schema, limits, true);
    return cloneValue(alloc, merged);
}

pub fn getValue(
    alloc: std.mem.Allocator,
    app_data_root: ?[]const u8,
    plugin_name: []const u8,
    schema_json: []const u8,
    key: []const u8,
    limits: Limits,
) Error![]u8 {
    try validatePluginName(plugin_name);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const schema = try compileSchema(arena.allocator(), schema_json, limits);
    if (findProperty(&schema, key) == null) return error.UnknownSettingKey;
    const values = try loadMerged(arena.allocator(), app_data_root, plugin_name, &schema, limits, true);
    const value = values.object.get(key) orelse .null;
    return stringifyCompact(alloc, value);
}

pub fn getAllValues(
    alloc: std.mem.Allocator,
    app_data_root: ?[]const u8,
    plugin_name: []const u8,
    schema_json: []const u8,
    limits: Limits,
) Error![]u8 {
    const values = try loadValues(alloc, app_data_root, plugin_name, schema_json, limits);
    defer freeValue(alloc, values);
    // 反向 zilt/settings 走单行 JSON-RPC 分帧——必须紧凑输出。
    return stringifyCompact(alloc, values);
}

pub fn setValue(
    alloc: std.mem.Allocator,
    app_data_root: ?[]const u8,
    plugin_name: []const u8,
    schema_json: []const u8,
    key: []const u8,
    value_json: []const u8,
    limits: Limits,
) Error![]u8 {
    try validatePluginName(plugin_name);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const arena_alloc = arena.allocator();
    const schema = try compileSchema(arena_alloc, schema_json, limits);

    // Load first so corrupt user data is never hidden by a new write.
    const merged = try loadMerged(arena_alloc, app_data_root, plugin_name, &schema, limits, false);
    const property = findProperty(&schema, key) orelse return error.UnknownSettingKey;
    const new_value = try parseJson(arena_alloc, value_json, limits.max_value_bytes, error.InvalidSettingValue);
    try validateValue(property, new_value, 2, limits);

    var updated: json.ObjectMap = .empty;
    try updated.ensureTotalCapacity(arena_alloc, schema.properties.len);
    for (schema.properties) |candidate| {
        if (std.mem.eql(u8, candidate.name, key)) {
            updated.putAssumeCapacity(candidate.name, new_value);
        } else if (merged.object.get(candidate.name)) |value| {
            updated.putAssumeCapacity(candidate.name, value);
        }
    }
    try requireRequired(&schema, &updated);
    if (updated.count() > limits.max_keys) return error.SettingsTooLarge;

    const result = try stringifyCompact(alloc, new_value);
    errdefer alloc.free(result);
    if (app_data_root) |root| {
        const persisted = try stringifyPretty(arena_alloc, @as(json.Value, .{ .object = updated }));
        if (persisted.len > limits.max_file_bytes) return error.SettingsTooLarge;
        try writeAtomically(arena_alloc, root, plugin_name, persisted);
    }
    return result;
}

pub fn readSettings(
    alloc: std.mem.Allocator,
    app_data_root: ?[]const u8,
    plugin_name: []const u8,
    schema_json: []const u8,
    limits: Limits,
) Error![]u8 {
    try validatePluginName(plugin_name);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const schema = try compileSchema(arena.allocator(), schema_json, limits);
    const merged = try loadMerged(arena.allocator(), app_data_root, plugin_name, &schema, limits, true);

    const Response = struct { schema: json.Value, values: json.Value };
    return stringifyPretty(alloc, Response{ .schema = schema.root, .values = merged });
}

fn compileSchema(arena: std.mem.Allocator, schema_json: []const u8, limits: Limits) Error!CompiledSchema {
    if (limits.max_depth == 0) return error.InvalidSettingsSchema;
    const root = try parseJson(arena, schema_json, null, error.InvalidSettingsSchema);
    if (root != .object) return error.InvalidSettingsSchema;
    const root_type = root.object.get("type") orelse return error.InvalidSettingsSchema;
    if (root_type != .string) return error.InvalidSettingsSchema;
    if (!std.mem.eql(u8, root_type.string, "object")) {
        if (kindFromString(root_type.string) == null) return error.UnknownSettingType;
        return error.InvalidSettingsSchema;
    }
    const properties_value = root.object.get("properties") orelse return error.InvalidSettingsSchema;
    if (properties_value != .object) return error.InvalidSettingsSchema;

    const properties = try arena.alloc(Property, properties_value.object.count());
    var iterator = properties_value.object.iterator();
    var index: usize = 0;
    while (iterator.next()) |entry| {
        const name = entry.key_ptr.*;
        if (name.len == 0 or name.len > 128) return error.InvalidSettingsSchema;
        properties[index] = try compileProperty(arena, name, entry.value_ptr.*, 2, limits);
        index += 1;
    }
    std.mem.sort(Property, properties, {}, struct {
        fn lessThan(_: void, a: Property, b: Property) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lessThan);

    if (root.object.get("required")) |required_value| {
        if (required_value != .array) return error.InvalidSettingsSchema;
        for (required_value.array.items) |required_name| {
            if (required_name != .string) return error.InvalidSettingsSchema;
            var found = false;
            for (properties) |*property| {
                if (std.mem.eql(u8, property.name, required_name.string)) {
                    if (property.required) return error.InvalidSettingsSchema;
                    property.required = true;
                    found = true;
                    break;
                }
            }
            if (!found) return error.InvalidSettingsSchema;
        }
    }
    return .{ .root = root, .properties = properties };
}

fn compileProperty(
    arena: std.mem.Allocator,
    name: []const u8,
    value: json.Value,
    depth: u8,
    limits: Limits,
) Error!Property {
    if (depth > limits.max_depth or value != .object) return error.InvalidSettingsSchema;
    const type_value = value.object.get("type") orelse return error.InvalidSettingsSchema;
    if (type_value != .string) return error.InvalidSettingsSchema;
    const kind = kindFromString(type_value.string) orelse return error.UnknownSettingType;

    var property: Property = .{ .name = name, .kind = kind };
    if (value.object.get("nullable")) |nullable| {
        if (nullable != .bool) return error.InvalidSettingsSchema;
        property.nullable = nullable.bool;
    }
    if (value.object.get("description")) |description| {
        if (description != .string) return error.InvalidSettingsSchema;
    }

    if (kind == .array) {
        if (depth == std.math.maxInt(u8)) return error.InvalidSettingsSchema;
        const items = value.object.get("items") orelse return error.InvalidSettingsSchema;
        const compiled_items = try arena.create(Property);
        compiled_items.* = try compileProperty(arena, "", items, depth + 1, limits);
        property.items = compiled_items;
    }

    if (value.object.get("enum")) |enum_value| {
        if (enum_value != .array or enum_value.array.items.len == 0) return error.InvalidSettingsSchema;
        const enum_values = try arena.alloc(json.Value, enum_value.array.items.len);
        for (enum_value.array.items, 0..) |member, i| {
            validateValue(&property, member, depth, limits) catch |err| switch (err) {
                error.InvalidSettingValue, error.SettingsTooLarge => return error.InvalidSettingsSchema,
                else => |e| return e,
            };
            enum_values[i] = member;
        }
        property.enum_values = enum_values;
    }

    if (value.object.get("default")) |default_value| {
        validateValue(&property, default_value, depth, limits) catch |err| switch (err) {
            error.InvalidSettingValue, error.SettingsTooLarge => return error.InvalidSettingDefault,
            else => |e| return e,
        };
        property.default_value = default_value;
    }
    return property;
}

fn kindFromString(value: []const u8) ?Kind {
    inline for (@typeInfo(Kind).@"enum".field_names) |name| {
        if (std.mem.eql(u8, name, value)) return @fromBackingInt(@intCast(@backingInt(@field(Kind, name))));
    }
    return null;
}

fn loadMerged(
    arena: std.mem.Allocator,
    app_data_root: ?[]const u8,
    plugin_name: []const u8,
    schema: *const CompiledSchema,
    limits: Limits,
    check_required: bool,
) Error!json.Value {
    var merged: json.ObjectMap = .empty;
    try merged.ensureTotalCapacity(arena, schema.properties.len);

    if (app_data_root) |root| {
        if (try readStored(arena, root, plugin_name, limits)) |text| {
            const stored = try parseJson(arena, text, null, error.InvalidSettingsFile);
            if (stored != .object) return error.InvalidSettingsFile;
            if (stored.object.count() > limits.max_keys) return error.SettingsTooLarge;
            var iterator = stored.object.iterator();
            while (iterator.next()) |entry| {
                const property = findProperty(schema, entry.key_ptr.*) orelse return error.InvalidSettingsFile;
                validateValue(property, entry.value_ptr.*, 2, limits) catch |err| switch (err) {
                    error.InvalidSettingValue => return error.InvalidSettingsFile,
                    else => |e| return e,
                };
                merged.putAssumeCapacity(entry.key_ptr.*, entry.value_ptr.*);
            }
        }
    }

    for (schema.properties) |property| {
        if (property.default_value) |default_value| {
            if (!merged.contains(property.name)) merged.putAssumeCapacity(property.name, default_value);
        }
    }
    if (check_required) try requireRequired(schema, &merged);
    if (merged.count() > limits.max_keys) return error.SettingsTooLarge;

    var sorted: json.ObjectMap = .empty;
    try sorted.ensureTotalCapacity(arena, merged.count());
    for (schema.properties) |property| {
        if (merged.get(property.name)) |value| sorted.putAssumeCapacity(property.name, value);
    }
    return .{ .object = sorted };
}

fn requireRequired(schema: *const CompiledSchema, values: *const json.ObjectMap) Error!void {
    for (schema.properties) |property| {
        if (property.required and !values.contains(property.name)) return error.MissingRequiredSetting;
    }
}

fn validateValue(property: *const Property, value: json.Value, depth: u8, limits: Limits) Error!void {
    if (depth > limits.max_depth) return error.SettingsTooLarge;
    if (value == .null) {
        if (!property.nullable) return error.InvalidSettingValue;
    } else switch (property.kind) {
        .string => {
            if (value != .string) return error.InvalidSettingValue;
            if (value.string.len > limits.max_value_bytes) return error.SettingsTooLarge;
        },
        .integer => switch (value) {
            .integer => {},
            .float => |number| if (!isI64Float(number)) return error.InvalidSettingValue,
            .number_string => |raw| {
                if (parseIntegerNumberString(raw) == null) return error.InvalidSettingValue;
            },
            else => return error.InvalidSettingValue,
        },
        .number => {
            switch (value) {
                .integer => {},
                .float => |number| if (!std.math.isFinite(number)) return error.InvalidSettingValue,
                .number_string => |raw| {
                    const number = std.fmt.parseFloat(f64, raw) catch return error.InvalidSettingValue;
                    if (!std.math.isFinite(number)) return error.InvalidSettingValue;
                },
                else => return error.InvalidSettingValue,
            }
        },
        .boolean => {
            if (value != .bool) return error.InvalidSettingValue;
        },
        .array => {
            if (value != .array) return error.InvalidSettingValue;
            if (value.array.items.len > limits.max_array_items) return error.SettingsTooLarge;
            if (value.array.items.len != 0 and depth == std.math.maxInt(u8)) return error.SettingsTooLarge;
            const items = property.items orelse return error.InvalidSettingValue;
            for (value.array.items) |item| try validateValue(items, item, depth + 1, limits);
        },
    }

    if (property.enum_values.len != 0) {
        for (property.enum_values) |allowed| {
            if (jsonValuesEqual(value, allowed)) return;
        }
        return error.InvalidSettingValue;
    }
}

fn jsonValuesEqual(a: json.Value, b: json.Value) bool {
    return switch (a) {
        .null => b == .null,
        .bool => switch (b) {
            .bool => |other| a.bool == other,
            else => false,
        },
        .string => switch (b) {
            .string => |other| std.mem.eql(u8, a.string, other),
            else => false,
        },
        .integer => switch (b) {
            .integer => |other| a.integer == other,
            .float => |other| floatEqualsInteger(other, a.integer),
            .number_string => |other| blk: {
                const parsed = parseIntegerNumberString(other) orelse break :blk false;
                break :blk parsed == a.integer;
            },
            else => false,
        },
        .float => switch (b) {
            .float => |other| std.math.isFinite(a.float) and std.math.isFinite(other) and a.float == other,
            .integer => |other| floatEqualsInteger(a.float, other),
            .number_string => |other| blk: {
                const parsed = std.fmt.parseFloat(f64, other) catch break :blk false;
                break :blk std.math.isFinite(a.float) and std.math.isFinite(parsed) and a.float == parsed;
            },
            else => false,
        },
        .number_string => switch (b) {
            .number_string => |other| blk: {
                const left = std.fmt.parseFloat(f64, a.number_string) catch break :blk false;
                const right = std.fmt.parseFloat(f64, other) catch break :blk false;
                break :blk std.math.isFinite(left) and std.math.isFinite(right) and left == right;
            },
            .integer => |other| blk: {
                const parsed = parseIntegerNumberString(a.number_string) orelse break :blk false;
                break :blk parsed == other;
            },
            .float => |other| blk: {
                const parsed = std.fmt.parseFloat(f64, a.number_string) catch break :blk false;
                break :blk std.math.isFinite(parsed) and std.math.isFinite(other) and parsed == other;
            },
            else => false,
        },
        .array => switch (b) {
            .array => |other| blk: {
                if (a.array.items.len != other.items.len) break :blk false;
                for (a.array.items, other.items) |left, right| {
                    if (!jsonValuesEqual(left, right)) break :blk false;
                }
                break :blk true;
            },
            else => false,
        },
        .object => switch (b) {
            .object => |other| blk: {
                if (a.object.count() != other.count()) break :blk false;
                var iterator = a.object.iterator();
                while (iterator.next()) |entry| {
                    const right = other.get(entry.key_ptr.*) orelse break :blk false;
                    if (!jsonValuesEqual(entry.value_ptr.*, right)) break :blk false;
                }
                break :blk true;
            },
            else => false,
        },
    };
}

fn isI64Float(number: f64) bool {
    const i64_limit: f64 = 9223372036854775808.0;
    return std.math.isFinite(number) and
        @trunc(number) == number and
        number >= -i64_limit and
        number < i64_limit;
}

fn floatEqualsInteger(number: f64, integer: i64) bool {
    if (!isI64Float(number)) return false;
    return @as(i64, @intFromFloat(number)) == integer;
}

fn parseIntegerNumberString(raw: []const u8) ?i64 {
    if (raw.len == 0) return null;
    var index: usize = 0;
    const negative = raw[index] == '-';
    if (negative) index += 1;
    if (index == raw.len) return null;

    var seen_point = false;
    var fraction_digits: usize = 0;
    var first_nonzero: ?usize = null;
    var last_nonzero: ?usize = null;
    var trailing_zeros: usize = 0;
    while (index < raw.len) : (index += 1) {
        const byte = raw[index];
        if (byte == 'e' or byte == 'E') break;
        if (byte == '.') {
            seen_point = true;
            continue;
        }
        if (seen_point) fraction_digits += 1;
        if (byte == '0') {
            if (first_nonzero != null) trailing_zeros += 1;
        } else {
            if (first_nonzero == null) first_nonzero = index;
            last_nonzero = index;
            trailing_zeros = 0;
        }
    }

    const first = first_nonzero orelse return 0;
    const last = last_nonzero.?;
    var exponent: i64 = 0;
    if (index < raw.len) {
        index += 1;
        if (index == raw.len) return null;
        exponent = std.fmt.parseInt(i64, raw[index..], 10) catch return null;
    }

    const fraction = std.math.cast(i64, fraction_digits) orelse return null;
    const trailing = std.math.cast(i64, trailing_zeros) orelse return null;
    const unscaled = std.math.sub(i64, exponent, fraction) catch return null;
    const scale = std.math.add(i64, unscaled, trailing) catch return null;
    if (scale < 0) return null;
    const zero_count = std.math.cast(usize, scale) orelse return null;

    var significant_digits: usize = 0;
    for (raw[first .. last + 1]) |byte| {
        if (byte != '.') significant_digits += 1;
    }
    const total_digits = std.math.add(usize, significant_digits, zero_count) catch return null;
    if (total_digits > 19) return null;

    var digits: [19]u8 = undefined;
    var output: usize = 0;
    for (raw[first .. last + 1]) |byte| {
        if (byte != '.') {
            digits[output] = byte;
            output += 1;
        }
    }
    @memset(digits[output..total_digits], '0');

    const magnitude = std.fmt.parseInt(u64, digits[0..total_digits], 10) catch return null;
    if (negative) {
        if (magnitude > 9223372036854775808) return null;
        if (magnitude == 9223372036854775808) return std.math.minInt(i64);
        return -@as(i64, @intCast(magnitude));
    }
    if (magnitude > std.math.maxInt(i64)) return null;
    return @intCast(magnitude);
}

fn parseJson(arena: std.mem.Allocator, text: []const u8, max_value_len: ?usize, invalid_error: Error) Error!json.Value {
    return std.json.parseFromSliceLeaky(json.Value, arena, text, .{ .max_value_len = max_value_len }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ValueTooLong => return error.SettingsTooLarge,
        else => return invalid_error,
    };
}

fn findProperty(schema: *const CompiledSchema, name: []const u8) ?*const Property {
    return findPropertyInSlice(schema.properties, name);
}

fn findPropertyInSlice(properties: []const Property, name: []const u8) ?*const Property {
    for (properties) |*property| {
        if (std.mem.eql(u8, property.name, name)) return property;
    }
    return null;
}

fn validatePluginName(name: []const u8) Error!void {
    if (name.len == 0 or name.len > 64) return error.InvalidPluginName;
    for (name) |byte| {
        const valid = (byte >= 'a' and byte <= 'z') or
            (byte >= 'A' and byte <= 'Z') or
            (byte >= '0' and byte <= '9') or
            byte == '-' or byte == '_';
        if (!valid) return error.InvalidPluginName;
    }
}

fn settingsPath(alloc: std.mem.Allocator, root: []const u8, plugin_name: []const u8) Error![]u8 {
    return std.fs.path.join(alloc, &.{ root, "plugins", plugin_name, "settings.json" }) catch return error.OutOfMemory;
}

fn readStored(arena: std.mem.Allocator, root: []const u8, plugin_name: []const u8, limits: Limits) Error!?[]const u8 {
    var io = std.Io.Threaded.init(arena, .{});
    defer io.deinit();
    const path = try settingsPath(arena, root, plugin_name);
    const stat = std.Io.Dir.cwd().statFile(io.io(), path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return error.SettingsIo,
    };
    if (stat.size > limits.max_file_bytes) return error.SettingsTooLarge;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io.io(), path, arena, .limited(limits.max_file_bytes)) catch |err| switch (err) {
        error.FileNotFound => return null,
        error.StreamTooLong => return error.SettingsTooLarge,
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.SettingsIo,
    };
    return bytes;
}

fn writeAtomically(arena: std.mem.Allocator, root: []const u8, plugin_name: []const u8, text: []const u8) Error!void {
    var io = std.Io.Threaded.init(arena, .{});
    defer io.deinit();
    const path = try settingsPath(arena, root, plugin_name);
    const temp_path = try std.fmt.allocPrint(arena, "{s}.tmp", .{path});
    const parent = std.fs.path.dirname(path) orelse return error.SettingsIo;

    std.Io.Dir.cwd().createDirPath(io.io(), parent) catch {
        removeTempFile(io.io(), temp_path);
        return error.SettingsIo;
    };
    var file = std.Io.Dir.cwd().createFile(io.io(), temp_path, .{}) catch {
        removeTempFile(io.io(), temp_path);
        return error.SettingsIo;
    };
    file.writeStreamingAll(io.io(), text) catch {
        file.close(io.io());
        removeTempFile(io.io(), temp_path);
        return error.SettingsIo;
    };
    file.close(io.io());
    std.Io.Dir.cwd().rename(temp_path, std.Io.Dir.cwd(), path, io.io()) catch {
        removeTempFile(io.io(), temp_path);
        return error.SettingsIo;
    };
}

fn removeTempFile(io: std.Io, path: []const u8) void {
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
}

fn stringifyCompact(alloc: std.mem.Allocator, value: anytype) Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    json.Stringify.value(value, .{}, &out.writer) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn stringifyPretty(alloc: std.mem.Allocator, value: anytype) Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    json.Stringify.value(value, .{ .whitespace = .indent_2 }, &out.writer) catch return error.OutOfMemory;
    out.writer.writeByte('\n') catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn cloneValue(alloc: std.mem.Allocator, value: json.Value) Error!json.Value {
    return switch (value) {
        .null => .null,
        .bool => |inner| .{ .bool = inner },
        .integer => |inner| .{ .integer = inner },
        .float => |inner| .{ .float = inner },
        .number_string => |inner| .{ .number_string = try alloc.dupe(u8, inner) },
        .string => |inner| .{ .string = try alloc.dupe(u8, inner) },
        .array => |inner| blk: {
            var copied: json.Array = .init(alloc);
            errdefer {
                for (copied.items) |item| freeValue(alloc, item);
                copied.deinit();
            }
            try copied.ensureTotalCapacity(inner.items.len);
            for (inner.items) |item| copied.appendAssumeCapacity(try cloneValue(alloc, item));
            break :blk .{ .array = copied };
        },
        .object => |inner| blk: {
            var copied: json.ObjectMap = .empty;
            errdefer {
                var iterator = copied.iterator();
                while (iterator.next()) |entry| {
                    alloc.free(entry.key_ptr.*);
                    freeValue(alloc, entry.value_ptr.*);
                }
                copied.deinit(alloc);
            }
            try copied.ensureTotalCapacity(alloc, inner.count());
            var iterator = inner.iterator();
            while (iterator.next()) |entry| {
                const key = try alloc.dupe(u8, entry.key_ptr.*);
                errdefer alloc.free(key);
                const copied_value = try cloneValue(alloc, entry.value_ptr.*);
                copied.putAssumeCapacity(key, copied_value);
            }
            break :blk .{ .object = copied };
        },
    };
}

fn freeValue(alloc: std.mem.Allocator, value: json.Value) void {
    switch (value) {
        .null, .bool, .integer, .float => {},
        .number_string => |inner| alloc.free(inner),
        .string => |inner| alloc.free(inner),
        .array => |inner| {
            for (inner.items) |item| freeValue(alloc, item);
            inner.deinit();
        },
        .object => |inner| {
            var object = inner;
            var iterator = object.iterator();
            while (iterator.next()) |entry| {
                alloc.free(entry.key_ptr.*);
                freeValue(alloc, entry.value_ptr.*);
            }
            object.deinit(alloc);
        },
    }
}

const testing = std.testing;

const full_schema =
    \\{
    \\  "type": "object",
    \\  "required": ["name", "matrix"],
    \\  "futureRootKeyword": {"ignored": true},
    \\  "properties": {
    \\    "name": {"type": "string", "default": "demo", "description": "Display name"},
    \\    "count": {"type": "integer", "default": 3},
    \\    "ratio": {"type": "number", "default": 1.5},
    \\    "enabled": {"type": "boolean", "default": true},
    \\    "mode": {"type": "string", "enum": ["fast", "safe"], "default": "fast"},
    \\    "optional": {"type": "string", "nullable": true, "default": null},
    \\    "matrix": {
    \\      "type": "array",
    \\      "items": {"type": "array", "items": {"type": "integer"}},
    \\      "default": [[1, 2], []]
    \\    },
    \\    "tags": {"type": "array", "items": {"type": "string"}, "futurePropertyKeyword": 1}
    \\  }
    \\}
;

test "plugin settings: valid schema covers types enum nullable default nested array and required" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try validateSchema(a, full_schema);
    const values = try loadValues(a, null, "demo", full_schema, .{});
    try testing.expect(values == .object);
    try testing.expectEqualStrings("demo", values.object.get("name").?.string);
    try testing.expectEqual(@as(i64, 3), values.object.get("count").?.integer);
    try testing.expectEqual(@as(f64, 1.5), values.object.get("ratio").?.float);
    try testing.expect(values.object.get("enabled").?.bool);
    try testing.expectEqualStrings("fast", values.object.get("mode").?.string);
    try testing.expect(values.object.get("optional").? == .null);
    try testing.expectEqual(@as(usize, 2), values.object.get("matrix").?.array.items.len);
    try testing.expect(values.object.get("tags") == null);

    const optional = try getValue(a, null, "demo", full_schema, "optional", .{});
    try testing.expectEqualStrings("null", optional);
    const missing_optional = try getValue(a, null, "demo", full_schema, "tags", .{});
    try testing.expectEqualStrings("null", missing_optional);
    try testing.expectError(error.UnknownSettingKey, getValue(a, null, "demo", full_schema, "unknown", .{}));
}

test "plugin settings: invalid schemas report structural type and default errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const cases = [_]struct { text: []const u8, err: anyerror }{
        .{ .text = "[]", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"date\",\"properties\":{}}", .err = error.UnknownSettingType },
        .{ .text = "{\"type\":\"array\",\"properties\":{}}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":[]}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"date\"}}}", .err = error.UnknownSettingType },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\"}},\"required\":\"x\"}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\"}},\"required\":[\"x\",\"x\"]}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\"}},\"required\":[\"y\"]}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\",\"default\":\"bad\"}}}", .err = error.InvalidSettingDefault },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"array\"}}}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\",\"enum\":[]}}}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\",\"enum\":[\"bad\"]}}}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\",\"nullable\":1}}}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"\":{\"type\":\"string\"}}}", .err = error.InvalidSettingsSchema },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\",\"default\":null}}}", .err = error.InvalidSettingDefault },
        .{ .text = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\",\"enum\":[\"a\",\"b\"],\"default\":\"c\"}}}", .err = error.InvalidSettingDefault },
    };
    for (cases) |case| try testing.expectError(case.err, validateSchema(a, case.text));

    const too_deep = try nestedArraySchema(a, 8);
    try testing.expectError(error.InvalidSettingsSchema, validateSchema(a, too_deep));
}

test "plugin settings: defaults merge on read without creating settings.json" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root_buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});

    const all = try getAllValues(a, root, "demo", full_schema, .{});
    // 单行 JSON-RPC 分帧：不允许多行输出
    try testing.expect(std.mem.indexOfScalar(u8, all, '\n') == null);
    try testing.expect(std.mem.startsWith(u8, all, "{\"count\":3,"));
    try testing.expect(std.mem.endsWith(u8, all, "}"));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "plugins/demo/settings.json", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "plugins", .{}));
}

test "plugin settings: setValue persists merged values atomically with deterministic keys" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root_buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const schema =
        \\{"type":"object","properties":{"zeta":{"type":"integer"},"alpha":{"type":"string","default":"default"}}}
    ;

    const zeta = try setValue(a, root, "demo", schema, "zeta", "7", .{});
    try testing.expectEqualStrings("7", zeta);
    const alpha = try setValue(a, root, "demo", schema, "alpha", "\"saved\"", .{});
    try testing.expectEqualStrings("\"saved\"", alpha);

    const fresh = try getAllValues(a, root, "demo", schema, .{});
    try testing.expectEqualStrings("{\"alpha\":\"saved\",\"zeta\":7}", fresh);
    // 落盘仍是便于人工检查的 2 空格缩进
    const disk = try tmp.dir.readFileAlloc(testing.io, "plugins/demo/settings.json", a, .limited(4096));
    try testing.expectEqualStrings(
        "{\n  \"alpha\": \"saved\",\n  \"zeta\": 7\n}\n",
        disk,
    );
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "plugins/demo/settings.json.tmp", .{}));
}

test "plugin settings: unknown wrong enum null array-item and missing-required errors" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectError(error.UnknownSettingKey, setValue(a, null, "demo", full_schema, "unknown", "1", .{}));
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", full_schema, "count", "\"bad\"", .{}));
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", full_schema, "count", "1.5", .{}));
    const integral_float = try setValue(a, null, "demo", full_schema, "count", "1e2", .{});
    defer a.free(integral_float);
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", full_schema, "mode", "\"other\"", .{}));
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", full_schema, "name", "null", .{}));
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", full_schema, "matrix", "[[1,\"bad\"]]", .{}));
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", full_schema, "ratio", "1e400", .{}));
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", full_schema, "count", "not-json", .{}));
    const large_number = try setValue(a, null, "demo", full_schema, "ratio", "9223372036854775808", .{});
    try testing.expectEqualStrings("9223372036854775808", large_number);

    const required_schema =
        \\{"type":"object","properties":{"token":{"type":"string"}},"required":["token"]}
    ;
    try testing.expectError(error.MissingRequiredSetting, loadValues(a, null, "demo", required_schema, .{}));
    try testing.expectError(error.MissingRequiredSetting, getValue(a, null, "demo", required_schema, "token", .{}));
    try testing.expectError(error.MissingRequiredSetting, getAllValues(a, null, "demo", required_schema, .{}));
    const token = try setValue(a, null, "demo", required_schema, "token", "\"secret\"", .{});
    try testing.expectEqualStrings("\"secret\"", token);
}

test "plugin settings: number enum equality ignores numeric representation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const cases = [_]struct { schema: []const u8, value: []const u8 }{
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[9223372036854775808]}}}", .value = "9223372036854775808.0" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[9223372036854775808.0]}}}", .value = "9223372036854775808" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[9223372036854775808]}}}", .value = "9223372036854775809" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[1]}}}", .value = "1.0" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[1.0]}}}", .value = "1" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[1.0]}}}", .value = "1.00" },
    };
    for (cases) |case| {
        const result = try setValue(a, null, "demo", case.schema, "x", case.value, .{});
        defer a.free(result);
    }
}

test "plugin settings: numeric enum defaults accept equivalent representations" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const schemas = [_][]const u8{
        "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[1],\"default\":1.0}}}",
        "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[9223372036854775808],\"default\":9223372036854775808.0}}}",
    };
    for (schemas) |schema| try validateSchema(a, schema);
}

test "plugin settings: integer accepts integral numeric representations and enforces i64 range" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema =
        \\{"type":"object","properties":{"count":{"type":"integer"}}}
    ;

    const accepted = [_][]const u8{
        "-0",
        "1.0",
        "1e3",
        "-9223372036854775808",
        "9223372036854775807",
    };
    for (accepted) |value| {
        const result = try setValue(a, null, "demo", schema, "count", value, .{});
        defer a.free(result);
    }

    const rejected = [_][]const u8{
        "1.5",
        "-1.5",
        "9223372036854775808",
        "-9223372036854775809",
        "9223372036854775808.0",
        "1e400",
    };
    for (rejected) |value| {
        try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", schema, "count", value, .{}));
    }
}

test "plugin settings: integer enum equality preserves i64 precision" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const rejected = [_]struct { schema: []const u8, value: []const u8 }{
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[9007199254740993]}}}", .value = "9007199254740993.0" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[9223372036854775807]}}}", .value = "9223372036854775808.0" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[9223372036854775807]}}}", .value = "9223372036854775808" },
        .{ .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\",\"enum\":[-9223372036854775808]}}}", .value = "-9223372036854775809" },
    };
    for (rejected) |case| {
        try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", case.schema, "x", case.value, .{}));
    }

    const exact_schema =
        \\{"type":"object","properties":{"x":{"type":"number","enum":[9007199254740992]}}}
    ;
    const exact = try setValue(a, null, "demo", exact_schema, "x", "9007199254740992.0", .{});
    defer a.free(exact);
}

test "plugin settings: malformed existing file is preserved and reported" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root_buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const schema =
        \\{"type":"object","properties":{"name":{"type":"string"}}}
    ;
    const malformed = "{\"name\":";
    try tmp.dir.createDirPath(testing.io, "plugins/demo");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "plugins/demo/settings.json", .data = malformed });

    try testing.expectError(error.InvalidSettingsFile, getAllValues(a, root, "demo", schema, .{}));
    const preserved = try tmp.dir.readFileAlloc(testing.io, "plugins/demo/settings.json", a, .limited(4096));
    try testing.expectEqualStrings(malformed, preserved);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "plugins/demo/settings.json.tmp", .{}));
}

test "plugin settings: invalid stored object values are not reset" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root_buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const schema =
        \\{"type":"object","properties":{"count":{"type":"integer"}}}
    ;
    try tmp.dir.createDirPath(testing.io, "plugins/demo");

    const cases = [_][]const u8{
        "[]",
        "{\"unknown\":1}",
        "{\"count\":\"bad\"}",
    };
    for (cases) |stored| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "plugins/demo/settings.json", .data = stored });
        try testing.expectError(error.InvalidSettingsFile, getAllValues(a, root, "demo", schema, .{}));
        const preserved = try tmp.dir.readFileAlloc(testing.io, "plugins/demo/settings.json", a, .limited(4096));
        try testing.expectEqualStrings(stored, preserved);
    }

    const long_key = try a.alloc(u8, (Limits{}).max_value_bytes + 1);
    @memset(long_key, 'x');
    const oversized_unknown_key = try std.fmt.allocPrint(a, "{{\"{s}\":1}}", .{long_key});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "plugins/demo/settings.json", .data = oversized_unknown_key });
    try testing.expectError(error.InvalidSettingsFile, getAllValues(a, root, "demo", schema, .{}));
}

test "plugin settings: oversized file and value are rejected" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root_buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const schema =
        \\{"type":"object","properties":{"name":{"type":"string"}}}
    ;
    try tmp.dir.createDirPath(testing.io, "plugins/demo");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "plugins/demo/settings.json", .data = "{\"name\":\"far too large for the limit\"}" });
    try testing.expectError(error.SettingsTooLarge, getAllValues(a, root, "demo", schema, .{ .max_file_bytes = 16 }));

    try testing.expectError(error.SettingsTooLarge, setValue(a, null, "demo", schema, "name", "\"12345\"", .{ .max_value_bytes = 4 }));
    const exact = try setValue(a, null, "demo", schema, "name", "\"1234\"", .{ .max_value_bytes = 4 });
    try testing.expectEqualStrings("\"1234\"", exact);
}

test "plugin settings: value key and array limits are enforced" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const two_defaults =
        \\{"type":"object","properties":{"a":{"type":"integer","default":1},"b":{"type":"integer","default":2}}}
    ;
    try testing.expectError(error.SettingsTooLarge, loadValues(a, null, "demo", two_defaults, .{ .max_keys = 1 }));

    const array_schema =
        \\{"type":"object","properties":{"items":{"type":"array","items":{"type":"integer"}}}}
    ;
    try testing.expectError(error.SettingsTooLarge, setValue(a, null, "demo", array_schema, "items", "[1,2]", .{ .max_array_items = 1 }));
    const nested_array_schema =
        \\{"type":"object","properties":{"items":{"type":"array","items":{"type":"array","items":{"type":"integer"}}}}}
    ;
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", nested_array_schema, "items", "[[[1]]]", .{ .max_depth = 4 }));
}

test "plugin settings: path traversal and invalid plugin names are rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema =
        \\{"type":"object","properties":{}}
    ;
    const invalid_names = [_][]const u8{ "", "../evil", "a/b", "a\\b", "bad.name", "é", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" };
    for (invalid_names) |name| {
        try testing.expectError(error.InvalidPluginName, loadValues(a, null, name, schema, .{}));
        try testing.expectError(error.InvalidPluginName, setValue(a, null, name, schema, "x", "1", .{}));
    }
}

test "plugin settings: readSettings returns original schema object and merged values" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try readSettings(a, null, "demo", full_schema, .{});
    const parsed = try json.parseFromSlice(json.Value, a, text, .{});
    try testing.expect(parsed.value == .object);
    const schema = parsed.value.object.get("schema").?;
    const values = parsed.value.object.get("values").?;
    try testing.expect(schema == .object);
    try testing.expect(schema.object.get("futureRootKeyword") != null);
    try testing.expectEqualStrings("object", schema.object.get("type").?.string);
    try testing.expectEqualStrings("demo", values.object.get("name").?.string);
    try testing.expectEqual(@as(i64, 3), values.object.get("count").?.integer);
}

test "plugin settings: null appData root performs no persistence and still validates" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema =
        \\{"type":"object","properties":{"count":{"type":"integer","default":1},"enabled":{"type":"boolean"}}}
    ;
    const first = try setValue(a, null, "demo", schema, "enabled", "true", .{});
    try testing.expectEqualStrings("true", first);
    const second = try setValue(a, null, "demo", schema, "count", "2", .{});
    try testing.expectEqualStrings("2", second);
    try testing.expectError(error.InvalidSettingValue, setValue(a, null, "demo", schema, "enabled", "1", .{}));
}

test "plugin settings: caller-owned results release cleanly" {
    const alloc = testing.allocator;
    const schema =
        \\{"type":"object","properties":{"name":{"type":"string","default":"demo"}}}
    ;

    const values = try loadValues(alloc, null, "demo", schema, .{});
    defer freeValue(alloc, values);
    const all = try getAllValues(alloc, null, "demo", schema, .{});
    defer alloc.free(all);
    const one = try getValue(alloc, null, "demo", schema, "name", .{});
    defer alloc.free(one);
    const updated = try setValue(alloc, null, "demo", schema, "name", "\"saved\"", .{});
    defer alloc.free(updated);
    const settings = try readSettings(alloc, null, "demo", schema, .{});
    defer alloc.free(settings);
    try testing.expect(std.mem.indexOf(u8, settings, "\"demo\"") != null);
}

fn nestedArraySchema(alloc: std.mem.Allocator, array_count: usize) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("{\"type\":\"object\",\"properties\":{\"x\":");
    for (0..array_count) |_| try w.writeAll("{\"type\":\"array\",\"items\":");
    try w.writeAll("{\"type\":\"string\"}");
    for (0..array_count) |_| try w.writeByte('}');
    try w.writeAll("}}");
    return out.toOwnedSlice();
}
