//! An impl function does its steps, or is a whole-body `return error.NotImplemented;` that codegen keeps off the object (GitHub #216).
//! A NotImplemented on one branch is neither: the member is on the object, and answers with an error that no specification has.
//! Codegen refuses the impl that has one, a helper's or a private function's too (GitHub #222).
const std = @import("std");
const testing = std.testing;
const stubs = @import("codegen").stubs;

const stub =
    \\pub fn get_a(instance: *runtime.Instance) anyerror!u32 {
    \\    _ = instance;
    \\    return error.NotImplemented;
    \\}
    \\
;

fn answerOf(rest: [:0]const u8) !bool {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "Gadget.zig", .data = rest });
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var index = stubs.Index.init(testing.allocator, testing.io, dir);
    defer index.deinit();
    return index.isStub("GadgetImpl", "get_a");
}

test "codegen refuses an impl that answers NotImplemented on one branch" {
    for ([_][:0]const u8{
        stub ++ "pub fn set_c(instance: *runtime.Instance, value: u32) anyerror!void {\n    if (value == 0) return error.NotImplemented;\n    _ = instance;\n}\n",
        stub ++ "pub fn get_d(instance: *runtime.Instance) anyerror!u32 {\n    const state = instance.own orelse return error.NotImplemented;\n    return state.d;\n}\n",
        stub ++ "fn stateOf(instance: *runtime.Instance) anyerror!u32 {\n    _ = instance;\n    return error.NotImplemented;\n}\n",
        "const missing = struct {\n    const answer = error.NotImplemented;\n};\n" ++ stub,
        "pub const get_e = error.NotImplemented;\n",
    }) |source| {
        testing.expectError(error.PartialStub, answerOf(source)) catch |err| {
            std.debug.print("taken:\n{s}\n", .{source});
            return err;
        };
    }
}

test "what codegen refuses is named: the member, and its line" {
    var found = try stubs.classify(testing.allocator, stub ++ "/// Its steps.\npub fn get_d(instance: *runtime.Instance) anyerror!u32 {\n    const state = instance.own orelse return error.NotImplemented;\n    return state.d;\n}\n");
    defer found.deinit(testing.allocator);
    const partial = found.partial orelse return error.NothingFound;
    try testing.expectEqualStrings("get_d", partial.name);
    try testing.expectEqual(@as(usize, 7), partial.line);
}

test "codegen takes an impl whose NotImplemented are whole-body stubs, a name in a comment, or an error set's" {
    try testing.expect(try answerOf(stub));
    try testing.expect(try answerOf("/// error.NotImplemented, on one branch.\nconst ImplError = error{ NotImplemented, OutOfMemory };\nconst text = \"error.NotImplemented\"; // error.NotImplemented\n" ++ stub));
    try testing.expect(!try answerOf("pub fn get_a(instance: *runtime.Instance) anyerror!u32 {\n    return instance.own.a; // not error.NotImplemented\n}\n"));
}
