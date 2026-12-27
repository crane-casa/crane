//! The Debug audit of dom.node_steps calls every step that a dispatch skipped, and fails when one acts (GitHub #1943).
//!
//! - It finds each: of every kind of step that an interface can declare, one that no kind of the node declares and that acts
//!   ends the process, and the log says which step it was and whose. In a child process each, whose end is what is asked.
//! - Its work: it is in every test of the DOM, for each node that comes and goes. It looked for each step's function through
//!   all interfaces that declare steps, for each of them again, and that was more than half of what the tests of this
//!   directory took.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const dom = @import("dom");
const runtime = @import("runtime");
const instruction_count = @import("instruction_count");
const real_nodes = @import("real_nodes.zig");

const NodeBase = dom.NodeBase;
const Steps = dom.node_steps.Steps;

/// An interface that no node has, which declares `declared`.
fn Stranger(comptime declared: Steps) type {
    return struct {
        pub const State = struct {
            pub const internal_state: ?type = struct {
                pub const node_steps: Steps = declared;
            };
            word: u8,
        };
        pub const vtable = {};
    };
}

/// Steps that act on whatever they are given.
const Acts = struct {
    fn node(_: *NodeBase) bool {
        return true;
    }
    fn nodeOf(_: *NodeBase, _: ?*NodeBase) bool {
        return true;
    }
    fn child(_: *NodeBase, _: *NodeBase) bool {
        return true;
    }
    fn children(_: *NodeBase, _: dom.mutation.ChildrenChange) bool {
        return true;
    }
    fn copy(_: *runtime.Instance, _: *runtime.Instance, _: bool) anyerror!bool {
        return true;
    }
};

const Change = enum { append, remove, move, clone };

/// One change of a page's tree, with a div in it.
fn make(change: Change) !void {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    try nodes.append(document, html);
    const child = try nodes.element(document, "div");
    const audited = dom.node_steps.overrideAuditForTest(false);
    if (change != .append) try nodes.append(html, child);
    audited.restore();
    switch (change) {
        .append => try nodes.append(html, child),
        .remove => _ = try interfaces.Node.call_removeChild(html, child),
        .move => try interfaces.ParentNode.call_moveBefore(html, child, null),
        .clone => _ = try interfaces.Node.call_cloneNode(child, .passed(true)),
    }
    nodes.close();
}

/// What the log of a child process says of a step that acted, where `Interfaces` are the ones whose steps are declared; empty
/// where the change was made and the process ended as it should.
fn said(comptime Interfaces: type, change: Change, buffer: []u8) ![]const u8 {
    var pipe: [2]std.c.fd_t = undefined;
    if (std.c.pipe(&pipe) != 0) return error.NoPipe;
    const pid = std.c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        _ = std.c.dup2(pipe[1], 2);
        _ = std.c.close(pipe[0]);
        interfaces.process_hooks.startHooksForTest();
        _ = dom.node_steps.overrideDeclaredForTest(Interfaces);
        make(change) catch std.c._exit(1);
        std.c._exit(0);
    }
    _ = std.c.close(pipe[1]);
    defer _ = std.c.close(pipe[0]);
    const before = "audit: a skipped ";
    const after = " acted";
    var len: usize = 0;
    const found: ?[]const u8 = while (len < buffer.len) {
        const n = std.c.read(pipe[0], buffer[len..].ptr, buffer.len - len);
        if (n <= 0) break null;
        len += @intCast(n);
        const from = std.mem.indexOf(u8, buffer[0..len], before) orelse continue;
        const to = std.mem.indexOfPos(u8, buffer[0..len], from, after) orelse continue;
        break buffer[from + before.len .. to];
    } else null;
    // It said it: what it does of its end, a stack with every name of the program, is not waited for.
    if (found != null) _ = std.c.kill(pid, .KILL);
    var status: c_int = 0;
    if (std.c.waitpid(pid, &status, 0) != pid) return error.WaitFailed;
    if (found) |text| return text;
    const s: u32 = @bitCast(status);
    if (!std.c.W.IFEXITED(s) or std.c.W.EXITSTATUS(s) != 0) return error.TheChangeFailed;
    return "";
}

fn expectSaid(expected: []const u8, comptime Interfaces: type, change: Change) !void {
    var buffer: [16 * 1024]u8 = undefined;
    try testing.expectEqualStrings(expected, try said(Interfaces, change, &buffer));
}

test "of every kind of step, one that the dispatch skipped and that acts is found and named" {
    if (!dom.node_steps.audits) return error.SkipZigTest;
    try expectSaid("insertion step (Own)", struct {
        pub const Own = Stranger(.{ .insertion = &Acts.node });
    }, .append);
    try expectSaid("child insertion step (Own)", struct {
        pub const Own = Stranger(.{ .child_insertion = &Acts.child });
    }, .append);
    try expectSaid("children changed step (Own)", struct {
        pub const Own = Stranger(.{ .children_changed = &Acts.children, .children_changed_in_clone = .once });
    }, .append);
    try expectSaid("post-connection step (Own)", struct {
        pub const Own = Stranger(.{ .post_connection = &Acts.node });
    }, .append);
    try expectSaid("removing step (Own)", struct {
        pub const Own = Stranger(.{ .removing = &Acts.nodeOf });
    }, .remove);
    try expectSaid("child removing step (Own)", struct {
        pub const Own = Stranger(.{ .child_removing = &Acts.child });
    }, .remove);
    try expectSaid("moving step (Own)", struct {
        pub const Own = Stranger(.{ .moving = &Acts.nodeOf });
    }, .move);
    try expectSaid("child moving step (Own)", struct {
        pub const Own = Stranger(.{ .child_moving = &Acts.nodeOf });
    }, .move);
    try expectSaid("cloning step (Own)", struct {
        pub const Own = Stranger(.{ .cloning = &Acts.copy });
    }, .clone);
}

test "a step that two interfaces share is found, and one that an interface declares beside others" {
    if (!dom.node_steps.audits) return error.SkipZigTest;
    const Quiet = struct {
        fn node(_: *NodeBase) bool {
            return false;
        }
    };
    // Named after the first of the two.
    try expectSaid("insertion step (First)", struct {
        pub const First = Stranger(.{ .insertion = &Acts.node });
        pub const Second = Stranger(.{ .insertion = &Acts.node, .post_connection = &Quiet.node });
    }, .append);
    try expectSaid("insertion step (Third)", struct {
        pub const First = Stranger(.{ .insertion = &Quiet.node });
        pub const Second = Stranger(.{ .insertion = &Quiet.node });
        pub const Third = Stranger(.{ .insertion = &Acts.node });
    }, .append);
    // And where none acts, the change is made.
    try expectSaid("", struct {
        pub const First = Stranger(.{ .insertion = &Quiet.node });
        pub const Second = Stranger(.{ .insertion = &Quiet.node, .removing = &Acts.nodeOf });
    }, .append);
}

test "a step that two interfaces share is not asked again of a node that has one of them" {
    if (!dom.node_steps.audits) return error.SkipZigTest;
    // The svg element and the animation elements have one insertion step, which acts for either: were it taken for one that the
    // dispatch skipped, this process ended here.
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    try nodes.append(document, html);
    const svg_namespace = "http://www.w3.org/2000/svg";
    const svg = try interfaces.Document.call_createElementNS(document, real_nodes.str(svg_namespace), real_nodes.str("svg"), .{ .was_passed = false, .value = undefined });
    const animate = try interfaces.Document.call_createElementNS(document, real_nodes.str(svg_namespace), real_nodes.str("animate"), .{ .was_passed = false, .value = undefined });
    try nodes.append(html, svg);
    try nodes.append(svg, animate);
    _ = try interfaces.Node.call_removeChild(svg, animate);
    _ = try interfaces.Node.call_removeChild(html, svg);
}

const rounds = 64;

fn comeAndGo(parent: *runtime.Instance, child: *runtime.Instance) !void {
    for (0..rounds) |_| {
        _ = try interfaces.Node.call_appendChild(parent, child);
        _ = try interfaces.Node.call_removeChild(parent, child);
    }
}

test "the audit of a child that comes and goes takes no more than a few times what the change takes" {
    if (!dom.node_steps.audits) return error.SkipZigTest;
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    try nodes.append(document, html);
    const child = try nodes.element(document, "div");
    try nodes.append(html, child);

    const audited = try instruction_count.of(comeAndGo, .{ html, child }) / rounds;
    const alone = alone: {
        const no_audit = dom.node_steps.overrideAuditForTest(false);
        defer no_audit.restore();
        break :alone try instruction_count.of(comeAndGo, .{ html, child }) / rounds;
    };
    errdefer std.debug.print("{d} instructions with the audit, {d} without\n", .{ audited, alone });
    try testing.expect(audited <= alone * 8);
}
