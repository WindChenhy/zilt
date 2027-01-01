//! `calculator` 官方插件核心：算术表达式求值（+ - * / % ^、括号、常用函数；纯 std）。
const std = @import("std");

pub const Error = error{ InvalidExpression, DivisionByZero, NotFinite, OutOfMemory };

const Parser = struct {
    text: []const u8,
    pos: usize = 0,
    depth: usize = 0,

    fn skipWs(self: *Parser) void {
        while (self.pos < self.text.len and (self.text[self.pos] == ' ' or self.text[self.pos] == '\t' or self.text[self.pos] == '\r' or self.text[self.pos] == '\n')) self.pos += 1;
    }

    fn peek(self: *Parser) ?u8 {
        if (self.pos >= self.text.len) return null;
        return self.text[self.pos];
    }

    fn parseExpr(self: *Parser) Error!f64 {
        var v = try self.parseTerm();
        while (true) {
            self.skipWs();
            const c = self.peek() orelse break;
            if (c == '+') {
                self.pos += 1;
                v += try self.parseTerm();
            } else if (c == '-') {
                self.pos += 1;
                v -= try self.parseTerm();
            } else break;
        }
        return v;
    }

    fn parseTerm(self: *Parser) Error!f64 {
        var v = try self.parseUnary();
        while (true) {
            self.skipWs();
            const c = self.peek() orelse break;
            if (c == '*') {
                self.pos += 1;
                v *= try self.parseUnary();
            } else if (c == '/') {
                self.pos += 1;
                const rhs = try self.parseUnary();
                if (rhs == 0) return error.DivisionByZero;
                v /= rhs;
            } else if (c == '%') {
                self.pos += 1;
                const rhs = try self.parseUnary();
                if (rhs == 0) return error.DivisionByZero;
                v = @mod(v, rhs);
            } else break;
        }
        return v;
    }

    fn parseUnary(self: *Parser) Error!f64 {
        self.skipWs();
        const c = self.peek() orelse return error.InvalidExpression;
        if (c == '+') {
            self.pos += 1;
            return self.parseUnary();
        }
        if (c == '-') {
            self.pos += 1;
            return -(try self.parseUnary());
        }
        return self.parsePower();
    }

    fn parsePower(self: *Parser) Error!f64 {
        const base = try self.parsePrimary();
        self.skipWs();
        if (self.peek() == '^') {
            self.pos += 1;
            const exp = try self.parseUnary();
            return std.math.pow(f64, base, exp);
        }
        return base;
    }

    fn parseNumber(self: *Parser) Error!f64 {
        const start = self.pos;
        var saw_digit = false;
        while (self.pos < self.text.len and std.ascii.isDigit(self.text[self.pos])) {
            self.pos += 1;
            saw_digit = true;
        }
        if (self.pos < self.text.len and self.text[self.pos] == '.') {
            self.pos += 1;
            while (self.pos < self.text.len and std.ascii.isDigit(self.text[self.pos])) {
                self.pos += 1;
                saw_digit = true;
            }
        }
        if (!saw_digit) return error.InvalidExpression;
        if (self.pos < self.text.len and (self.text[self.pos] == 'e' or self.text[self.pos] == 'E')) {
            const save = self.pos;
            self.pos += 1;
            if (self.pos < self.text.len and (self.text[self.pos] == '+' or self.text[self.pos] == '-')) self.pos += 1;
            var exp_digits = false;
            while (self.pos < self.text.len and std.ascii.isDigit(self.text[self.pos])) {
                self.pos += 1;
                exp_digits = true;
            }
            if (!exp_digits) self.pos = save;
        }
        const slice = self.text[start..self.pos];
        return std.fmt.parseFloat(f64, slice) catch error.InvalidExpression;
    }

    fn parsePrimary(self: *Parser) Error!f64 {
        self.skipWs();
        const c = self.peek() orelse return error.InvalidExpression;
        if (c == '(') {
            self.depth += 1;
            if (self.depth > 64) return error.InvalidExpression;
            self.pos += 1;
            const v = try self.parseExpr();
            self.skipWs();
            if (self.peek() != ')') return error.InvalidExpression;
            self.pos += 1;
            self.depth -= 1;
            return v;
        }
        if (std.ascii.isDigit(c) or c == '.') return self.parseNumber();
        if (std.ascii.isAlphabetic(c)) {
            const start = self.pos;
            while (self.pos < self.text.len and (std.ascii.isAlphanumeric(self.text[self.pos]) or self.text[self.pos] == '_')) self.pos += 1;
            const name = self.text[start..self.pos];
            if (std.mem.eql(u8, name, "pi")) return std.math.pi;
            if (std.mem.eql(u8, name, "e")) return std.math.e;
            self.skipWs();
            if (self.peek() != '(') return error.InvalidExpression;
            self.pos += 1;
            var args: [8]f64 = undefined;
            var argc: usize = 0;
            self.skipWs();
            if (self.peek() == ')') {
                self.pos += 1;
            } else {
                while (true) {
                    if (argc >= args.len) return error.InvalidExpression;
                    args[argc] = try self.parseExpr();
                    argc += 1;
                    self.skipWs();
                    const sep = self.peek() orelse return error.InvalidExpression;
                    if (sep == ',') {
                        self.pos += 1;
                        continue;
                    }
                    if (sep == ')') {
                        self.pos += 1;
                        break;
                    }
                    return error.InvalidExpression;
                }
            }
            return evalFunc(name, args[0..argc]);
        }
        return error.InvalidExpression;
    }
};

fn evalFunc(name: []const u8, args: []const f64) Error!f64 {
    if (std.mem.eql(u8, name, "sqrt")) {
        if (args.len != 1 or args[0] < 0) return error.NotFinite;
        return @sqrt(args[0]);
    }
    if (std.mem.eql(u8, name, "abs")) {
        if (args.len != 1) return error.InvalidExpression;
        return @abs(args[0]);
    }
    if (std.mem.eql(u8, name, "floor")) {
        if (args.len != 1) return error.InvalidExpression;
        return @floor(args[0]);
    }
    if (std.mem.eql(u8, name, "ceil")) {
        if (args.len != 1) return error.InvalidExpression;
        return @ceil(args[0]);
    }
    if (std.mem.eql(u8, name, "round")) {
        if (args.len != 1) return error.InvalidExpression;
        return @round(args[0]);
    }
    if (std.mem.eql(u8, name, "sin")) {
        if (args.len != 1) return error.InvalidExpression;
        return @sin(args[0]);
    }
    if (std.mem.eql(u8, name, "cos")) {
        if (args.len != 1) return error.InvalidExpression;
        return @cos(args[0]);
    }
    if (std.mem.eql(u8, name, "tan")) {
        if (args.len != 1) return error.InvalidExpression;
        return @tan(args[0]);
    }
    if (std.mem.eql(u8, name, "ln")) {
        if (args.len != 1 or args[0] <= 0) return error.NotFinite;
        return @log(args[0]);
    }
    if (std.mem.eql(u8, name, "log")) {
        if (args.len != 1 or args[0] <= 0) return error.NotFinite;
        return @log(args[0]) / @log(10.0);
    }
    if (std.mem.eql(u8, name, "exp")) {
        if (args.len != 1) return error.InvalidExpression;
        return @exp(args[0]);
    }
    if (std.mem.eql(u8, name, "pow")) {
        if (args.len != 2) return error.InvalidExpression;
        return std.math.pow(f64, args[0], args[1]);
    }
    if (std.mem.eql(u8, name, "min")) {
        if (args.len != 2) return error.InvalidExpression;
        return @min(args[0], args[1]);
    }
    if (std.mem.eql(u8, name, "max")) {
        if (args.len != 2) return error.InvalidExpression;
        return @max(args[0], args[1]);
    }
    return error.InvalidExpression;
}

pub const Result = struct { value: f64, formatted: []u8 };

pub fn eval(alloc: std.mem.Allocator, expression: []const u8) Error!Result {
    if (expression.len == 0 or expression.len > 512) return error.InvalidExpression;
    var parser = Parser{ .text = expression };
    const v = try parser.parseExpr();
    parser.skipWs();
    if (parser.pos != expression.len) return error.InvalidExpression;
    if (!std.math.isFinite(v)) return error.NotFinite;
    const formatted = try formatValue(alloc, v);
    return .{ .value = v, .formatted = formatted };
}

pub fn formatValue(alloc: std.mem.Allocator, value: f64) Error![]u8 {
    if (!std.math.isFinite(value)) return error.NotFinite;
    var v = value;
    if (v == 0) v = 0;
    if (@abs(v) < 9.0e15 and @floor(v) == v) {
        const iv: i64 = @intFromFloat(v);
        return std.fmt.allocPrint(alloc, "{d}", .{iv}) catch error.OutOfMemory;
    }
    const rounded = @round(v * 1.0e12) / 1.0e12;
    return std.fmt.allocPrint(alloc, "{d}", .{rounded}) catch error.OutOfMemory;
}

const testing = std.testing;

test "calculator core: 优先级/括号/幂/一元运算" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r1 = try eval(a, "1+2*3");
    try testing.expectEqual(@as(f64, 7), r1.value);
    try testing.expectEqualStrings("7", r1.formatted);
    const r2 = try eval(a, "(1+2)*3");
    try testing.expectEqual(@as(f64, 9), r2.value);
    const r3 = try eval(a, "2^3^2");
    try testing.expectEqual(@as(f64, 512), r3.value);
    const r4 = try eval(a, "-2^2");
    try testing.expectEqual(@as(f64, -4), r4.value);
    const r5 = try eval(a, "10 % 3 + 2");
    try testing.expectEqual(@as(f64, 3), r5.value);
}

test "calculator core: 函数与错误" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r1 = try eval(a, "sqrt(16) + max(2, 5)");
    try testing.expectEqual(@as(f64, 9), r1.value);
    const r2 = try eval(a, "round(2.6)");
    try testing.expectEqual(@as(f64, 3), r2.value);
    try testing.expectError(error.DivisionByZero, eval(a, "1/0"));
    try testing.expectError(error.InvalidExpression, eval(a, "1+*2"));
    try testing.expectError(error.InvalidExpression, eval(a, "foo(1)"));
    try testing.expectError(error.NotFinite, eval(a, "sqrt(-1)"));
    try testing.expectError(error.InvalidExpression, eval(a, ""));
}
