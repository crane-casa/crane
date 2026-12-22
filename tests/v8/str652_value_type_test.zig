//! Type(V) and IsCallable of an engine value (lane str652, GitHub #652): the
//! streams ask one of them for every member of an underlying source and every
//! chunk's view. Neither runs script, so neither enters a realm.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const Case = struct { source: []const u8, type: engine.ValueType, callable: bool = false };

const cases = [_]Case{
    .{ .source = "undefined", .type = .undefined },
    .{ .source = "null", .type = .null },
    .{ .source = "true", .type = .boolean },
    .{ .source = "'text'", .type = .string },
    .{ .source = "''", .type = .string },
    .{ .source = "Symbol()", .type = .symbol },
    .{ .source = "7", .type = .number },
    .{ .source = "1.5", .type = .number },
    .{ .source = "NaN", .type = .number },
    .{ .source = "10n", .type = .bigint },
    .{ .source = "({})", .type = .object },
    .{ .source = "[]", .type = .object },
    .{ .source = "document", .type = .object },
    .{ .source = "globalThis", .type = .object },
    .{ .source = "new String('text')", .type = .object },
    .{ .source = "(() => 1)", .type = .object, .callable = true },
    .{ .source = "class {}", .type = .object, .callable = true },
    .{ .source = "new Proxy(function () {}, {})", .type = .object, .callable = true },
    .{ .source = "new Proxy({}, {})", .type = .object },
};

test "a value's type and whether it is callable, asked with no realm entered" {
    var page = try fixture.Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.v = {s}; 'ok'", .{case.source});
        defer testing.allocator.free(source);
        try fixture.ok(page.realm, source);
        const handle = try fixture.global(page.realm, "v");
        defer ffi.v8_Global_Dispose(handle);
        const value = runtime.JSValue.fromHandle(@ptrCast(handle));
        // No script runs and no context is entered here, so an entry shows.
        const entered = ffi.v8_Debug_RealmContextsEntered(isolate);
        testing.expectEqual(case.type, engine.typeOf(page.realm, value)) catch |err| {
            std.debug.print("Type({s})\n", .{case.source});
            return err;
        };
        testing.expectEqual(case.callable, engine.isCallable(page.realm, value)) catch |err| {
            std.debug.print("IsCallable({s})\n", .{case.source});
            return err;
        };
        if (builtin.mode == .debug) try testing.expectEqual(entered, ffi.v8_Debug_RealmContextsEntered(isolate));
    }
}
