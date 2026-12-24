//! Three things that a WebIDL conversion asks V8 for one by one, asked at once where
//! nobody can hear the difference (GitHub #968): the names of an object that a page
//! wrote, the items of an Array that iterates as it was made to, and the text of a
//! String of one byte a character. Each is held to what a script's own `Object.keys`,
//! spread and `String()` give for the same object.
const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const engine = @import("engine");

const World = struct {
    agent: test_process.TestAgent = .{},
    realm: runtime.Context = undefined,
    isolate: *ffi.Isolate = undefined,
    context: *ffi.Context = undefined,

    fn open(self: *World) !void {
        self.isolate = try self.agent.open(.{ .realm_allocator = std.heap.page_allocator });
        self.context = self.agent.context.?;
        const data = try self.agent.contextData(std.heap.page_allocator, .{ .engine_ctx = self.context });
        data.agent = @ptrCast(self.isolate);
        self.realm = data;
    }

    fn eval(self: *World, code: []const u8) !*ffi.Value {
        errdefer std.debug.print("{s}\n", .{code});
        const text = ffi.v8_String_NewFromUtf8(self.isolate, code.ptr, @intCast(code.len)) orelse return error.StringFailed;
        defer ffi.v8_String_Dispose(text);
        const script = ffi.v8_Script_Compile(self.context, text) orelse return error.CompileFailed;
        defer ffi.v8_Script_Dispose(script);
        return ffi.v8_Script_Run(self.context, script) orelse error.RunFailed;
    }

    fn run(self: *World, code: []const u8) !void {
        ffi.v8_Value_Dispose(try self.eval(code));
    }

    fn number(self: *World, code: []const u8) !i32 {
        const value = try self.eval(code);
        defer ffi.v8_Value_Dispose(value);
        return ffi.v8_Value_Int32Value(value, self.context);
    }
};

/// The String `value` as V8 writes it in UTF-8. The caller's.
fn written(value: *ffi.Value) ![]u8 {
    const string: *ffi.String = @ptrCast(value);
    const length: usize = @intCast(ffi.v8_String_Utf8Length(string));
    const text = try testing.allocator.alloc(u8, length);
    _ = ffi.v8_String_WriteUtf8(string, text.ptr, @intCast(length));
    return text;
}

fn handleValue(value: *ffi.Value) runtime.JSValue {
    return .{ .handle = .{ .ptr = @ptrCast(value) } };
}

const objects = [_][]const u8{
    "({})",
    "({ opacity: 0 })",
    "({ b: 1, a: 2, 1: 3, 0: 4, [Symbol('s')]: 5, get g() { heard++; return 6; } })",
    "Object.create({ inherited: 1 }, { shown: { value: 1, enumerable: true }, hidden: { value: 2 } })",
    "Object.assign(Object.create(null), { x: 1, y: 2 })",
    "(() => { const o = {}; for (let i = 0; i < 300; i++) o['n' + i] = i; return o; })()",
    "(() => { const o = { a: 1, b: 2, c: 3 }; delete o.b; o.d = 4; o.b = 5; return o; })()",
    "Object.freeze({ one: 1, two: 2 })",
    "[1, , 3]",
    "Object.assign([1, 2], { name: 'x' })",
    "Object.assign(function f() {}, { of: 1 })",
    "new String('text')",
    "new Uint8Array(3)",
    "new (class A { field = 1; #own = 2; method() {} })()",
    "({ 'caf\\u00e9': 1, '\\u4e2d\\u6587': 2, '': 3, 'with space': 4, 'lone\\ud800': 5 })",
    "(function () { return arguments; })(1, 2)",
    "new Proxy({ a: 1, b: 2 }, {})",
    "new Proxy({ a: 1, b: 2 }, { ownKeys: () => ['b', 'a'] })",
};

test "bst598 own names: an object's names are those that Object.keys lists, whatever its shape" {
    var world: World = .{};
    defer world.agent.close();
    try world.open();
    try world.run("globalThis.heard = 0; globalThis.keys = null; 0");
    for (objects) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        var code: [400]u8 = undefined;
        const object = try world.eval(try std.fmt.bufPrint(&code, "globalThis.o = {s}; keys = Object.keys(o); o", .{source}));
        defer ffi.v8_Value_Dispose(object);
        const names = try engine.enumerableOwnPropertyKeys(world.realm, handleValue(object), testing.allocator);
        defer {
            for (names) |name| testing.allocator.free(name);
            testing.allocator.free(names);
        }
        try testing.expectEqual(try world.number("keys.length"), @as(i32, @intCast(names.len)));
        for (names, 0..) |name, i| {
            const key = try world.eval(try std.fmt.bufPrint(&code, "keys[{d}]", .{i}));
            defer ffi.v8_Value_Dispose(key);
            const text = try written(key);
            defer testing.allocator.free(text);
            try testing.expectEqualStrings(text, name);
        }
    }
    try testing.expectEqual(@as(i32, 0), try world.number("heard"));
}

/// The names of the object that `source` makes, with a space behind each.
fn expectNames(world: *World, source: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const object = try world.eval(source);
    defer ffi.v8_Value_Dispose(object);
    const names = try engine.enumerableOwnPropertyKeys(world.realm, handleValue(object), testing.allocator);
    defer {
        for (names) |name| testing.allocator.free(name);
        testing.allocator.free(names);
    }
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(testing.allocator);
    for (names) |name| {
        try joined.appendSlice(testing.allocator, name);
        try joined.append(testing.allocator, ' ');
    }
    try testing.expectEqualStrings(expected, joined.items);
}

test "bst598 own names: the names of objects that a page makes alike are asked for once, and an object has its own beside them" {
    var world: World = .{};
    defer world.agent.close();
    try world.open();
    try world.run("globalThis.make = (i) => ({ opacity: i, left: i + 'px' }); class A { constructor() { this.one = 1; this.two = 2; } } globalThis.A = A; 0");
    try expectNames(&world, "make(0)", "opacity left ");
    const learned = ffi.v8_Debug_NamesLearned(world.isolate);
    for (0..50) |i| {
        var code: [40]u8 = undefined;
        try expectNames(&world, try std.fmt.bufPrint(&code, "make({d})", .{i}), "opacity left ");
    }
    try testing.expectEqual(learned, ffi.v8_Debug_NamesLearned(world.isolate));
    // What an object of that shape has by index is not in its shape; what is hidden, taken away or put to it is.
    for (0..2) |_| {
        try expectNames(&world, "Object.assign(make(1), { 3: 1, 0: 2 })", "0 3 opacity left ");
        try expectNames(&world, "(() => { const o = make(1); o[7] = 1; delete o[7]; return o; })()", "opacity left ");
        try expectNames(&world, "Object.defineProperty(make(1), 'left', { enumerable: false })", "opacity ");
        try expectNames(&world, "Object.assign(make(1), { top: 1 })", "opacity left top ");
        try expectNames(&world, "(() => { const o = make(1); delete o.opacity; return o; })()", "left ");
        try expectNames(&world, "(() => { const o = make(1); o[Symbol('s')] = 1; return o; })()", "opacity left ");
        try expectNames(&world, "new A()", "one two ");
        try expectNames(&world, "Object.setPrototypeOf(make(1), { above: 1 })", "opacity left ");
        try expectNames(&world, "({ 'caf\\u00e9': 1, a: 2 })", "caf\u{e9} a ");
        try expectNames(&world, "({})", "");
        try expectNames(&world, "make(2)", "opacity left ");
        // A shape's place may be another's after a collection.
        ffi.v8_Isolate_RequestGarbageCollection(world.isolate);
    }
    // More than is kept, by number and by length.
    var long: std.ArrayList(u8) = .empty;
    defer long.deinit(testing.allocator);
    for (10..20) |i| {
        try long.appendNTimes(testing.allocator, 'n', 60);
        try long.print(testing.allocator, "{d} ", .{i});
    }
    try expectNames(&world, "(() => { const o = {}; for (let i = 10; i < 20; i++) o['n'.repeat(60) + i] = i; return o; })()", long.items);
    try testing.expectEqual(@as(i32, 40), try world.number("globalThis.many = {}; for (let i = 0; i < 40; i++) many['m' + i] = i; Object.keys(many).length"));
    const many = try world.eval("many");
    defer ffi.v8_Value_Dispose(many);
    const names = try engine.enumerableOwnPropertyKeys(world.realm, handleValue(many), testing.allocator);
    defer {
        for (names) |name| testing.allocator.free(name);
        testing.allocator.free(names);
    }
    try testing.expectEqual(@as(usize, 40), names.len);
}

test "bst598 own names: a property is found by its name however often it is asked for, and whatever else is" {
    var world: World = .{};
    defer world.agent.close();
    try world.open();
    const object = try world.eval("globalThis.o = { '': -1, 'caf\\u00e9': -2 }; for (let i = 0; i < 300; i++) o['key-number-' + i] = i; for (let i = 0; i < 40; i++) o['x'.repeat(i + 1)] = 1000 + i; o");
    defer ffi.v8_Value_Dispose(object);
    for (0..4) |round| {
        for (0..340) |i| {
            var buffer: [80]u8 = undefined;
            const wide = i >= 300;
            const name = if (wide) blk: {
                @memset(buffer[0 .. i - 299], 'x');
                break :blk buffer[0 .. i - 299];
            } else try std.fmt.bufPrint(&buffer, "key-number-{d}", .{i});
            const value = try engine.getProperty(world.realm, handleValue(object), name);
            defer value.release();
            try testing.expectEqual(@as(f64, @floatFromInt(if (wide) 700 + i else i)), try engine.convertToUnrestrictedDouble(world.realm, value.borrow()));
        }
        for ([_][]const u8{ "", "caf\u{e9}", "none" }, [_]f64{ -1, -2, std.math.nan(f64) }) |name, expected| {
            const value = try engine.getProperty(world.realm, handleValue(object), name);
            defer value.release();
            const number = try engine.convertToUnrestrictedDouble(world.realm, value.borrow());
            try testing.expect(number == expected or std.math.isNan(number) and std.math.isNan(expected));
        }
        if (round == 1) ffi.v8_Isolate_RequestGarbageCollection(world.isolate);
    }
}

const Items = struct {
    world: *World,
    numbers: std.ArrayList(i32) = .empty,
    /// Script that runs at each item.
    at_each: ?[]const u8 = null,

    fn item(data: ?*anyopaque, value: runtime.JSValue) engine.Error!void {
        const self: *Items = @ptrCast(@alignCast(data.?));
        const handle: *ffi.Value = @ptrCast(@alignCast(value.handle.ptr));
        const number = if (ffi.v8_Value_IsUndefined(handle)) -1 else ffi.v8_Value_Int32Value(handle, self.world.context);
        self.numbers.append(testing.allocator, number) catch return error.OutOfMemory;
        if (self.at_each) |code| self.world.run(code) catch return error.OperationFailed;
    }
};

/// What makes an iterable anew each time.
const iterables = [_][]const u8{
    "[]",
    "[1, 2, 3]",
    "[1, , 3]",
    "[1.5, 2, 3]",
    "Object.freeze([4, 5])",
    "(() => { const a = [1, 2, 3]; Object.defineProperty(a, 1, { get() { a.push(9); return 5; } }); return a; })()",
    "(() => { const a = [1, 2, 3, 4]; Object.defineProperty(a, 0, { get() { a.length = 2; return 5; } }); return a; })()",
    "(() => { const a = [1, 2]; a[7] = 3; return a; })()",
    "new (class extends Array {})(7, 8, 9)",
    "Object.assign([1, 2], { [Symbol.iterator]: function* () { yield 7; } })",
    "new Set([1, 2, 2, 3])",
    "(function* () { yield 1; yield 2; })()",
    "Uint8Array.of(1, 2)",
    "new Proxy([1, 2], {})",
};

fn expectItems(world: *World) !void {
    for (iterables) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        var code: [400]u8 = undefined;
        const iterable = try world.eval(try std.fmt.bufPrint(&code, "globalThis.spread = [...{s}]; {s}", .{ source, source }));
        defer ffi.v8_Value_Dispose(iterable);
        var items: Items = .{ .world = world };
        defer items.numbers.deinit(testing.allocator);
        try testing.expect(try engine.iterate(world.realm, handleValue(iterable), Items.item, &items));
        try testing.expectEqual(try world.number("spread.length"), @as(i32, @intCast(items.numbers.items.len)));
        for (items.numbers.items, 0..) |number, i| {
            try testing.expectEqual(try world.number(try std.fmt.bufPrint(&code, "spread[{d}] === undefined ? -1 : spread[{d}]", .{ i, i })), number);
        }
    }
}

test "bst598 own names: the items of an iterable are those that a spread gives, also once a page has changed how Arrays iterate" {
    var world: World = .{};
    defer world.agent.close();
    try world.open();
    try expectItems(&world);
    // What a step does to the iteration of Arrays is of no matter to the one that is under way.
    const array = try world.eval("globalThis.original = Object.getPrototypeOf([][Symbol.iterator]()).next; [1, 2, 3]");
    defer ffi.v8_Value_Dispose(array);
    var items: Items = .{ .world = &world, .at_each = "Object.getPrototypeOf([][Symbol.iterator]()).next = function () { return { done: true }; }; 0" };
    defer items.numbers.deinit(testing.allocator);
    try testing.expect(try engine.iterate(world.realm, handleValue(array), Items.item, &items));
    try testing.expectEqualSlices(i32, &.{ 1, 2, 3 }, items.numbers.items);
    // The next one hears of it.
    items.numbers.clearRetainingCapacity();
    try testing.expect(try engine.iterate(world.realm, handleValue(array), Items.item, &items));
    try testing.expectEqualSlices(i32, &.{}, items.numbers.items);
    try world.run("Object.getPrototypeOf([][Symbol.iterator]()).next = function () { const r = original.call(this); if (!r.done && r.value > 0) r.value += 10; return r; }; 0");
    try expectItems(&world);
    // An object that is no iterable is none, and an item that throws ends it.
    const plain = try world.eval("({ length: 1, 0: 1 })");
    defer ffi.v8_Value_Dispose(plain);
    try testing.expect(!try engine.iterate(world.realm, handleValue(plain), Items.item, &items));
}

test "bst598 own names: a String is the text that V8 writes, of one byte a character or not" {
    var world: World = .{};
    defer world.agent.close();
    try world.open();
    for ([_][]const u8{ "''", "'plain'", "'caf\\u00e9'", "'\\u4e2d'", "'a'.repeat(5000)", "'a'.repeat(5000) + 'b'", "'x'.repeat(300) + '\\u00e9'", "'0123456789abcdefgh'.slice(2, 17)", "12.5", "0", "-0", "-7", "2147483647", "-2147483648", "4294967296", "1e21", "1e-7", "0.1 + 0.2", "NaN", "-Infinity", "123456789012345680000", "null", "undefined", "true", "({ toString: () => 'made' })", "['a', 'b']" }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        var code: [200]u8 = undefined;
        const value = try world.eval(try std.fmt.bufPrint(&code, "globalThis.v = {s}; v", .{source}));
        defer ffi.v8_Value_Dispose(value);
        const text = try engine.convertToDOMString(world.realm, handleValue(value), testing.allocator);
        defer testing.allocator.free(text);
        const string = try world.eval("String(v)");
        defer ffi.v8_Value_Dispose(string);
        const expected = try written(string);
        defer testing.allocator.free(expected);
        try testing.expectEqualStrings(expected, text);
    }
}
