//! A static operation's overloads are resolved as any other operation's.
//!
//! WebIDL 3.6 makes no difference between the two. Codegen wrote no table for a static set: the binding ran its first overload whatever it
//! was called with, and the [EnforceRange] of an argument was lost with it. `SubtleCrypto.supports(operation, algorithm, additionalAlgorithm)`,
//! the one static set of the IDL, was never reached (GitHub #223).

const std = @import("std");
const codegen = @import("codegen");
const types = codegen.types;
const writer = codegen.writer;
const testing = std.testing;

const idl =
    \\interface Gadget {
    \\  static boolean supports(DOMString what, optional [EnforceRange] unsigned long? length = null);
    \\  static boolean supports(DOMString what, object more);
    \\  boolean supports(double other);
    \\  static undefined alone(long number);
    \\};
;

test "the overloads of a static operation have a table and functions of their own (GitHub #223)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = try codegen.idl_parser.Parser.parse(a, idl);
    var model = try codegen.ir.IR.init(a);
    for (file.interfaces) |interface| try model.addInterface(interface, "test.idl");
    var every: std.ArrayList(types.Operation) = .empty;
    var first: std.ArrayList(types.Operation) = .empty;
    for (file.interfaces[0].members, 0..) |member, i| if (member.asOperation()) |operation| {
        try every.append(a, operation);
        if (i != 1) try first.append(a, operation);
    };

    var buffer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buffer.deinit();
    try writer.writeDelegateFunctions(&buffer.writer, "GadgetImpl", &model.type_registry, &.{}, first.items, every.items, .{ .model = &model });
    const out = buffer.written();
    errdefer std.debug.print("{s}\n", .{out});

    // The further overload has a function, which asks the impl's of the same name.
    try testing.expect(contains(out, "pub fn call_static_supports__1(instance: *runtime.Instance, what: runtime.DOMString, more: "));
    try testing.expect(contains(out, "GadgetImpl.call_static_supports__1(instance, what, more)"));
    // The table names both, and the operation of the same name that is not static is in none.
    const table = out[std.mem.indexOf(u8, out, "pub const overloads = .{") orelse return error.NoTable ..];
    const set = table[0..std.mem.indexOf(u8, table, "\n    };").?];
    try testing.expect(contains(set, ".{ .function = \"call_static_supports\", .args = "));
    try testing.expect(contains(set, ".{ .function = \"call_static_supports__1\", .implemented = @hasDecl(GadgetImpl, \"call_static_supports__1\"), .args = "));
    try testing.expect(!contains(set, "\"call_supports") and !contains(set, "alone"));
    // The conversion of the first one's number is the one that its type says.
    const ranges = out[std.mem.indexOf(u8, out, "pub const enforce_range = .{") orelse return error.NoRange ..];
    try testing.expect(contains(ranges[0..std.mem.indexOf(u8, ranges, "};").?], ".{ \"call_static_supports\", 0b10 }"));
    // It is exposed by its first overload.
    try testing.expect(contains(out, ".call_static_supports = webidl.exposure.overloadSet(\"Gadget\", \"supports\", .{ @hasDecl(GadgetImpl, \"call_static_supports\"), @hasDecl(GadgetImpl, \"call_static_supports__1\") })"));
}

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}
