//! GitHub #145: a member that no browser shows is in src/webidl/codegen/unshipped_members.zig, under a family, and a family that is off is on no
//! object: the member's functions are not `implemented`, as a stub's are not, so no Meta table has it. A run takes the table and the families
//! through CodegenConfig, so these hold with a table of their own, whatever the live one says.

const std = @import("std");
const codegen = @import("codegen");
const testing = std.testing;
const Choice = codegen.unshipped_members.Choice;
const Member = codegen.unshipped_members.Member;

const why = "fixture";
const table = [_]Member{
    .{ .interface = "Gadget", .member = "label", .family = .given_up, .why = why },
    .{ .interface = "Gadget", .member = "size", .family = .paper, .why = why },
    .{ .interface = "Gadget", .member = "spin", .family = .given_up, .why = why },
    .{ .interface = "Gadget", .member = "twist", .family = .given_up, .why = why },
    .{ .interface = "Gadget", .member = "reset", .family = .given_up, .why = why },
    .{ .interface = "Gadget", .member = "count", .family = .given_up, .why = why },
    .{ .interface = "Gadget", .member = "onping", .family = .touch, .why = why, .back = .touch },
    .{ .interface = "Pocket", .member = "depth", .family = .given_up, .why = why },
    .{ .interface = "Pocket", .member = "empty", .family = .paper, .why = why },
    .{ .interface = "Toolbox", .member = "hammer", .family = .given_up, .why = why },
};

/// The fixture of expose1_implemented_members_test.zig, generated with `choice`.
const Generated = struct {
    tmp: testing.TmpDir,
    root: [:0]u8,

    fn init(choice: Choice) !Generated {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const root = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        errdefer testing.allocator.free(root);
        var config = codegen.config.CodegenConfig{ .allocator = testing.allocator, .dest_root = root, .unshipped = choice };
        defer config.deinit();
        try codegen.processSources(testing.allocator, &.{"tests/codegen/fixtures/expose1_implemented_members"}, &config);
        return .{ .tmp = tmp, .root = root };
    }

    fn deinit(self: *Generated) void {
        testing.allocator.free(self.root);
        self.tmp.cleanup();
    }

    /// A generated file; the caller frees it.
    fn file(self: *const Generated, path: []const u8) ![]u8 {
        const whole = try std.fs.path.join(testing.allocator, &.{ self.root, path });
        defer testing.allocator.free(whole);
        return std.Io.Dir.cwd().readFileAlloc(testing.io, whole, testing.allocator, .limited(1024 * 1024));
    }

    /// Whether each of `lines` is in the file `path`, or the test fails and names the first that is not.
    fn expect(self: *const Generated, path: []const u8, lines: []const []const u8) !void {
        const text = try self.file(path);
        defer testing.allocator.free(text);
        for (lines) |line| {
            if (std.mem.indexOf(u8, text, line) != null) continue;
            std.debug.print("expected in {s}:\n{s}\n", .{ path, line });
            return error.TestExpectedEqual;
        }
    }
};

test "a member of a family that is off is not implemented, whatever kind of member it is" {
    var out = try Generated.init(.{ .table = &table, .off = .initMany(&.{.given_up}) });
    defer out.deinit();
    try out.expect("interfaces/Gadget.zig", &.{
        ".get_label = false, // off the objects (GitHub #145): given_up",
        ".set_label = false, // off the objects (GitHub #145): given_up",
        ".call_spin = false, // off the objects (GitHub #145): given_up",
        ".call_twist = false, // off the objects (GitHub #145): given_up",
        ".call_static_reset = false, // off the objects (GitHub #145): given_up",
        ".get_static_count = false, // off the objects (GitHub #145): given_up",
        // The families that are on, and what is in no table.
        ".get_size = @hasDecl(GadgetImpl, \"get_size\"),",
        ".get_onping = true,",
        ".serialize = @hasDecl(GadgetImpl, \"serialize\"),",
    });
    try out.expect("namespaces/Toolbox.zig", &.{".call_hammer = false, // off the objects (GitHub #145): given_up"});
    // It has its steps for Zig code: no gate closes its delegate, as one closes a stub's.
    const gadget = try out.file("interfaces/Gadget.zig");
    defer testing.allocator.free(gadget);
    for ([_][]const u8{ "get_label", "set_label", "call_spin" }) |function| {
        const gate = try std.fmt.allocPrint(testing.allocator, "if (comptime !implemented.{s})", .{function});
        defer testing.allocator.free(gate);
        try testing.expect(std.mem.indexOf(u8, gadget, gate) == null);
    }
    try testing.expect(std.mem.indexOf(u8, gadget, "if (comptime !implemented.get_size)") != null);
}

test "a mixin's member is off wherever the mixin is included" {
    var out = try Generated.init(.{ .table = &table, .off = .initMany(&.{.given_up}) });
    defer out.deinit();
    try out.expect("mixins/Pocket.zig", &.{
        ".get_depth = false, // off the objects (GitHub #145): given_up",
        ".call_empty = @hasDecl(PocketImpl, \"call_empty\"),",
    });
    try out.expect("interfaces/Gadget.zig", &.{".get_depth = mixins.Pocket.implemented.get_depth,"});
}

test "a handler that is off is in the table of what a page has while its tab emulates touch" {
    var out = try Generated.init(.{ .table = &table, .off = .initMany(&.{.touch}) });
    defer out.deinit();
    try out.expect("interfaces/Gadget.zig", &.{
        ".get_onping = false, // off the objects (GitHub #145): touch",
        ".set_onping = false, // off the objects (GitHub #145): touch",
        "pub const emulated_properties = .{.{ \"onping\", \"get_onping\", \"set_onping\", .touch }};",
        // Its steps are written all the same: the page with touch runs them.
        "pub fn get_onping(instance: *runtime.Instance)",
        ".get_label = @hasDecl(GadgetImpl, \"get_label\"),",
    });
}

test "with no family off the generated files are what they are without the table" {
    var with = try Generated.init(.{ .table = &table, .off = .empty });
    defer with.deinit();
    var without = try Generated.init(.{ .table = &.{}, .off = .full });
    defer without.deinit();
    for ([_][]const u8{ "interfaces/Gadget.zig", "mixins/Pocket.zig", "namespaces/Toolbox.zig" }) |path| {
        const a = try with.file(path);
        defer testing.allocator.free(a);
        const b = try without.file(path);
        defer testing.allocator.free(b);
        try testing.expectEqualStrings(b, a);
    }
}

test "an entry whose member the IDL no longer declares is stale" {
    const parsed = try codegen.parser.parseIDLFile(testing.allocator, "tests/codegen/fixtures/expose1_implemented_members/members.idl");
    defer parsed.deinit();
    var model = try codegen.ir.IR.init(testing.allocator);
    defer model.deinit();
    for (parsed.value.interfaces) |interface| try model.addInterface(interface, "members.idl");
    for (parsed.value.namespaces) |namespace| try model.addNamespace(namespace, "members.idl");
    model.unshipped = .{ .table = &table, .off = .empty };
    try model.checkUnshippedMembers();
    for ([_]Member{
        .{ .interface = "Gadget", .member = "lable", .family = .paper, .why = why },
        .{ .interface = "Pocket", .member = "width", .family = .paper, .why = why },
        .{ .interface = "Toolbox", .member = "saw", .family = .paper, .why = why },
        // The mixin declares it, not its includer.
        .{ .interface = "Gadget", .member = "depth", .family = .paper, .why = why },
    }) |stale| {
        model.unshipped = .{ .table = &.{stale}, .off = .empty };
        try testing.expectError(error.StaleUnshippedMember, model.checkUnshippedMembers());
    }
    // An interface that the sources have not says nothing. Nor does a run over a part of them, which has not every partial (pipeline.zig).
    model.unshipped = .{ .table = &.{.{ .interface = "Widget", .member = "saw", .family = .paper, .why = why }}, .off = .full };
    try model.checkUnshippedMembers();
    var out = try Generated.init(.{ .table = &.{.{ .interface = "Gadget", .member = "lable", .family = .paper, .why = why }}, .off = .full });
    out.deinit();
}
