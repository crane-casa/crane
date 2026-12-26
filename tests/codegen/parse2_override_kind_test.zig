//! A supplementary file may make another kind of member of one that it replaces (member_overrides.zig): the CSS Working Group made an operation of
//! HTMLElement's scrollParent, and webref still has the attribute (GitHub #223). Both were generated, one beside the other.
const std = @import("std");
const codegen = @import("codegen");
const testing = std.testing;

const fixture = "tests/codegen/fixtures/parse2_override_kind/";

test "parse2_override_kind: an operation takes the place of the attribute that it replaces" {
    const overrides = [_]codegen.member_overrides.Override{
        .{ .interface = "Thing", .member = "holder", .file = "thing-holder.idl", .reason = "fixture: the attribute became an operation" },
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);
    var cfg = codegen.config.CodegenConfig{ .allocator = testing.allocator, .dest_root = root, .member_overrides = &overrides };
    defer cfg.deinit();
    try codegen.processSources(testing.allocator, &.{ fixture ++ "webref", fixture ++ "supplementary" }, &cfg);
    const path = try std.fs.path.join(testing.allocator, &.{ root, "interfaces/Thing.zig" });
    defer testing.allocator.free(path);
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1024 * 1024));
    defer testing.allocator.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "call_holder") != null);
    try testing.expectEqual(null, std.mem.indexOf(u8, text, "get_holder"));
    // The others stay.
    try testing.expect(std.mem.indexOf(u8, text, "get_first") != null and std.mem.indexOf(u8, text, "get_last") != null);
}
