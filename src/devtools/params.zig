//! A command's parameters, read as Chrome's generated parsers read them (third_party/inspector_protocol/crdtp, BSD-3; the rule, not the code):
//!
//! - what the command does not name is ignored;
//! - an `integer` of the protocol is an int32. One that is not refuses the command (crdtp protocol_core.cc: "int32 value expected").
//!   The protocol's types here (protocol/*.zig) have 64 bits for one, for what the server answers with;
//! - a number that a double has no room for (`1e400`) is no number (crdtp json.cc: "JSON: invalid number").
//!
//! So an `integer` of a client's fits every type that has an int32's range, and a `number` is any double that is finite: it becomes a whole number with
//! `std.math.lossyCast`, which stops at the type's ends, and never with `@intFromFloat` (GitHub #1860; `zig build lint-client-numbers`).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// `value`, a command's `params`, as the type `T` of them. What it points to is in `arena`, or in `value`.
pub fn read(comptime T: type, arena: Allocator, value: std.json.Value) std.json.ParseFromValueError!T {
    const params = try std.json.parseFromValueLeaky(T, arena, value, .{ .ignore_unknown_fields = true });
    if (!numbersFit(T, &params)) return error.Overflow;
    return params;
}

/// `read` for a command of Crane's own (`_crane...`), whose integers are what their types hold: a number of bytes has 64 bits.
pub fn readOwn(comptime T: type, arena: Allocator, value: std.json.Value) std.json.ParseFromValueError!T {
    return std.json.parseFromValueLeaky(T, arena, value, .{ .ignore_unknown_fields = true });
}

fn numbersFit(comptime T: type, value: *const T) bool {
    switch (@typeInfo(T)) {
        .int => return value.* >= std.math.minInt(i32) and value.* <= std.math.maxInt(i32),
        .float => return std.math.isFinite(value.*),
        .optional => |optional| return if (value.*) |*its| numbersFit(optional.child, its) else true,
        .pointer => |pointer| {
            if (pointer.child == u8) return true;
            switch (pointer.size) {
                .one => return numbersFit(pointer.child, value.*),
                .slice => {
                    for (value.*) |*one| if (!numbersFit(pointer.child, one)) return false;
                    return true;
                },
                else => return true,
            }
        },
        .@"struct" => |structure| {
            // An object of any members is the command's own to read.
            if (T == std.json.ObjectMap) return true;
            inline for (structure.field_names, structure.field_types) |name, Field| {
                if (!numbersFit(Field, &@field(value.*, name))) return false;
            }
            return true;
        },
        else => return true,
    }
}

test "an integer is an int32, wherever it is in the parameters; a number is any double" {
    const Inner = struct { count: ?i64 = null, share: f64 = 0, more: []const i64 = &.{} };
    const Outer = struct { id: i64, name: []const u8 = "", inner: ?Inner = null, list: []const Inner = &.{} };
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const readText = struct {
        fn readText(a: Allocator, text: []const u8) !Outer {
            return read(Outer, a, try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}));
        }
    }.readText;
    const good = try readText(arena, "{\"id\":-2147483648,\"name\":\"n\",\"unknown\":4294967296,\"inner\":{\"count\":2147483647,\"share\":1e308,\"more\":[1,-1]},\"list\":[{\"share\":4294967296}]}");
    try std.testing.expectEqual(std.math.minInt(i32), good.id);
    try std.testing.expectEqual(1e308, good.inner.?.share);
    try std.testing.expectEqual(4294967296, good.list[0].share);
    for ([_][]const u8{
        "{\"id\":2147483648}",
        "{\"id\":-2147483649}",
        "{\"id\":18446744073709551616}",
        "{\"id\":1e300}",
        "{\"id\":1,\"inner\":{\"share\":1e400}}",
        "{\"id\":1,\"inner\":{\"share\":-1e400}}",
        // std.json reads a text as a number, and these are a double's.
        "{\"id\":1,\"inner\":{\"share\":\"nan\"}}",
        "{\"id\":1,\"inner\":{\"share\":\"-inf\"}}",
        "{\"id\":1,\"inner\":{\"count\":4294967295}}",
        "{\"id\":1,\"inner\":{\"more\":[1,4294967295]}}",
        "{\"id\":1,\"list\":[{},{\"count\":-4294967295}]}",
    }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expect(if (readText(arena, text)) |_| false else |err| err != error.OutOfMemory);
    }
}
