//! Lane evt657 round 14 (GitHub #665): "invoke a callback function" (WebIDL
//! 3.12) for a callback its caller knows, whose arguments are texts, null, a
//! boolean or a number - attributeChangedCallback's four are a name, two
//! values and a namespace.
//!
//! None of them needs a conversion that runs script, so the call that a
//! listener takes takes them too: each is made as the call's own local, and
//! nothing of it is held. The general way made each a handle of its own,
//! and V8 decoded each text anew.
//!
//! Every set of values here goes once with the promise
//! (engine.CallbackFunction.script_function, .this_rooted) and once without
//! it, and must arrive the same. Debug builds count which of the two calls
//! was made (ReadPathCounts.callback_known_calls).

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const fixture = @import("evt657_page.zig");

const JSValue = runtime.JSValue;

fn text(bytes: []const u8) JSValue {
    return .fromStringRef(bytes);
}

const Set = struct {
    /// What the script passes to `deliver` for it.
    name: []const u8,
    values: []const JSValue,
    /// What `show(...arguments)` makes of it.
    shown: []const u8,
    /// Whether the short call takes it.
    short: bool = true,
};

const long = "a long value that no table keeps: " ++ @as([300]u8, @splat('7'));

const sets = [_]Set{
    .{ .name = "attribute", .values = &.{ text("data-x"), .null, text("a"), .null }, .shown = "4 \"data-x\" null \"a\" null" },
    .{ .name = "empty", .values = &.{ text(""), text(""), text(" "), text("") }, .shown = "4 \"\" \"\" \" \" \"\"" },
    .{ .name = "same", .values = &.{ text("same"), text("same"), text("same") }, .shown = "3 \"same\" \"same\" \"same\"" },
    .{ .name = "latin", .values = &.{ text("caf\u{e9}"), text("\u{ff}\u{100}") }, .shown = "2 \"caf\u{e9}\" \"\u{ff}\u{100}\"" },
    .{ .name = "wide", .values = &.{ text("\u{6f22}\u{5b57}"), text("\u{1f600}!") }, .shown = "2 \"\u{6f22}\u{5b57}\" \"\u{1f600}!\"" },
    .{ .name = "zero", .values = &.{text("a\x00b")}, .shown = "1 \"a\\u0000b\"" },
    .{ .name = "long", .values = &.{ text(long), text("x") }, .shown = "2 \"" ++ long ++ "\" \"x\"" },
    .{ .name = "simple", .values = &.{ .undefined, .{ .boolean = true }, .{ .boolean = false }, .null }, .shown = "4 undefined true false null" },
    .{ .name = "numbers", .values = &.{ .{ .number = 1 }, .{ .number = -0.5 }, .{ .number = 4294967296 } }, .shown = "3 1 -0.5 4294967296" },
    // A lone surrogate is no UTF-8 (the engine's text is WTF-8), and five
    // values are more than the short call takes.
    .{ .name = "lone", .values = &.{ text("a\xed\xa0\xbdb"), text("x") }, .shown = "2 \"a\\ud83db\" \"x\"", .short = false },
    .{ .name = "five", .values = &.{ .null, .null, .null, .null, text("e") }, .shown = "5 null null null null \"e\"", .short = false },
};

/// `deliver(this, function, set)`: a native operation that invokes the
/// callback function with the set's values.
const Natives = struct {
    page: *fixture.Page,
    known: bool,
    deliver: runtime.BuiltinFunction = undefined,
    told: std.ArrayList(u8) = .empty,

    fn define(self: *Natives) !void {
        self.deliver = .{ .steps = steps, .data = self };
        try engine.defineBuiltinFunction(self.page.realm, "deliver", 3, &self.deliver);
    }

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Natives = @ptrCast(@alignCast(host.?));
        self.told.print(testing.allocator, "{s} at :{d}:{d}\n", .{ info.message, info.lineno, info.colno }) catch {};
    }

    fn call(self: *Natives, this: *runtime.Instance, function: JSValue, values: []const JSValue) !void {
        const held = try engine.retainValue(self.page.realm, function);
        defer held.release();
        var callback: engine.CallbackFunction = .{ .function = held, .context = engine.incumbentRealm(), .return_unread = true };
        if (self.known) {
            callback.realm = engine.functionRealm(function);
            callback.script_function = callback.realm != null and engine.isScriptFunction(function);
            callback.this_rooted = true;
        }
        const returned = try engine.invokeCallbackFunctionAs(JSValue, .{ .identifier = "Function" }, self.page.realm, &callback, .{ .value = .{ .instance = this } }, .{ .arguments = values }, .{
            .report = .{ .report = report, .host = self },
        }, testing.allocator);
        switch (returned) {
            .normal => |answer| answer.release(testing.allocator),
            .throw => |thrown| {
                thrown.release();
                self.told.appendSlice(testing.allocator, "thrown\n") catch {};
            },
        }
    }

    fn steps(data: ?*anyopaque, args: []const JSValue) runtime.EngineError!JSValue {
        const self: *Natives = @ptrCast(@alignCast(data.?));
        const this = engine.convertToPlatformObject(self.page.realm, args[0]) orelse return error.OperationFailed;
        const name = engine.convertToDOMString(self.page.realm, args[2], testing.allocator) catch return error.OperationFailed;
        defer testing.allocator.free(name);
        for (sets) |set| if (std.mem.eql(u8, set.name, name)) {
            self.call(this, args[1], set.values) catch |err| {
                self.told.print(testing.allocator, "error {t}\n", .{err}) catch {};
            };
        };
        return .undefined;
    }

    fn knownCalls(self: *Natives) !u64 {
        if (builtin.mode != .debug) return 0;
        return (try self.page.record()).read_path_counts.callback_known_calls;
    }
};

const library =
    \\globalThis.el = document.createElement('div');
    \\globalThis.log = [];
    \\globalThis.logged = () => log.splice(0).join(' | ');
    \\globalThis.show = (...values) => [values.length, ...values.map((v) => (typeof v === 'string' ? JSON.stringify(v) : String(v)))].join(' ');
    \\globalThis.f = function () { log.push(show(...arguments), this === el); };
;

fn withAndWithout(comptime body: fn (page: *fixture.Page, natives: *Natives) anyerror!void) !void {
    for ([_]bool{ false, true }) |known| {
        errdefer std.debug.print("with the promise: {}\n", .{known});
        var page = try fixture.Page.make();
        defer page.end();
        var natives: Natives = .{ .page = &page, .known = known };
        defer natives.told.deinit(testing.allocator);
        try natives.define();
        try fixture.ok(page.realm, library ++ "'ok'");
        try body(&page, &natives);
    }
}

fn arrive(page: *fixture.Page, natives: *Natives) !void {
    // Three times each: a text the engine meets again is not made again.
    for (0..3) |round| for (sets) |set| {
        errdefer std.debug.print("set: {s}, round {d}\n", .{ set.name, round });
        const before = try natives.knownCalls();
        var source: [64]u8 = undefined;
        var expected: [512]u8 = undefined;
        try fixture.expect(page.realm, try std.fmt.bufPrint(&source, "deliver(el, f, '{s}'); logged()", .{set.name}), try std.fmt.bufPrint(&expected, "{s} | true", .{set.shown}));
        if (builtin.mode == .debug) try testing.expectEqual(@as(u64, if (natives.known and set.short) 1 else 0), try natives.knownCalls() - before);
    };
    try testing.expectEqualStrings("", natives.told.items);
}

test "evt657 r14: a known callback is handed texts, null, booleans and numbers by the short call" {
    try withAndWithout(arrive);
}

fn collect(page: *fixture.Page, natives: *Natives) !void {
    // A callback that collects, and calls again from inside.
    try fixture.expect(page.realm,
        \\let depth = 0;
        \\const again = function (name, old, value) {
        \\  TestUtils.gc();
        \\  let junk; for (let i = 0; i < 200; i++) junk = new Array(1000).fill(name + i);
        \\  if (depth++ < 3) deliver(this, again, 'attribute');
        \\  log.push([name, String(old), value, this === el].join());
        \\};
        \\deliver(el, again, 'attribute'); logged()
    , "data-x,null,a,true | data-x,null,a,true | data-x,null,a,true | data-x,null,a,true");
    // What it throws is reported with its place, and the caller goes on.
    try fixture.expect(page.realm, "deliver(el, function (name) {\n  throw new Error(name);\n}, 'attribute'); log.push('after'); logged()", "after");
    try testing.expectEqualStrings("Error: data-x at :2:3\n", natives.told.items);
}

test "evt657 r14: a known callback with values may collect, call again and throw" {
    try withAndWithout(collect);
}
