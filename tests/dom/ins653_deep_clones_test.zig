//! What a node has beside its children - a template its contents, a host its shadow tree - is copied in the walk that copies
//! its children (impls/Node.zig Clone), so a page may have them in one another as deep as it likes (GitHub #836). HTML's
//! cloning steps for a template were a call of "clone a node" for each child of its contents, which ran the next template's:
//! about 30,000 templates in one another overflowed the stack at `cloneNode(true)`.
//!
//! The same of a template's adopting steps, which adopt its contents: a deep nest of them that goes to another document.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const Node = *runtime.Instance;
const base = real_nodes.baseOf;

/// At this depth a call of 64 bytes for each level is more than a thread's stack.
const deep = 262_144;

/// What a nest is made of.
const Kind = enum {
    template,
    shadow_host,

    /// An element that has a fragment beside its children, with nothing in it.
    fn make(kind: Kind, nodes: *real_nodes.Nodes, document: Node) !Node {
        const element = try nodes.element(document, if (kind == .template) "template" else "div");
        if (kind == .shadow_host) _ = try interfaces.Element.call_attachShadow(element, .{ .mode = ._open_, .clonable = true });
        return element;
    }
};

/// The fragment `element` has beside its children: a template's contents are made when they are asked for.
fn inside(element: Node) !Node {
    if (element.stateAs(interfaces.HTMLTemplateElement.State) != null) return interfaces.HTMLTemplateElement.get_content(element);
    return (try interfaces.Element.get_shadowRoot(element)) orelse error.NoFragment;
}

fn cloned(node: Node) !Node {
    return interfaces.Node.call_cloneNode(node, .passed(true));
}

/// The one element in the fragment `element` has, or null at the innermost.
fn next(element: Node) !?Node {
    return interfaces.Node.get_firstChild(try inside(element));
}

/// A page with a nest of `kinds`, one in the other and over again, `levels` deep at least.
const Nest = struct {
    nodes: real_nodes.Nodes,
    document: Node,
    top: Node,
    levels: usize,

    fn open(self: *Nest, kinds: []const Kind, levels: usize) !void {
        try self.nodes.open(testing.allocator);
        errdefer self.nodes.close();
        self.document = try self.nodes.document();
        self.top = try kinds[0].make(&self.nodes, self.document);
        var bottom = self.top;
        for (kinds[1..]) |kind| {
            const inner = try kind.make(&self.nodes, self.document);
            try self.nodes.append(try inside(bottom), inner);
            bottom = inner;
        }
        // A copy of what there is goes in the innermost, and again.
        self.levels = kinds.len;
        while (self.levels < levels) : (self.levels *= 2) {
            try self.nodes.append(try inside(bottom), try cloned(self.top));
            while (try next(bottom)) |inner| bottom = inner;
        }
    }

    fn close(self: *Nest) void {
        self.nodes.close();
    }

    /// The nest has as many elements in one another as it had, each one's fragment in the document `owner`, and goes.
    fn endIn(self: *Nest, owner: Node) !void {
        var at: ?Node = self.top;
        var levels: usize = 0;
        while (at) |element| : (at = try next(element)) {
            const fragment = try inside(element);
            try testing.expect((try interfaces.Node.get_ownerDocument(fragment)).? == owner);
            levels += 1;
        }
        try testing.expectEqual(self.levels, levels);
        dom.node_creation.destroyUninserted(self.top);
    }

    /// The nest and `copy` have the same elements in one another, and go.
    fn endWith(self: *Nest, copy: Node) !void {
        var of: ?Node = self.top;
        var at: ?Node = copy;
        var levels: usize = 0;
        while (of) |source| {
            const made = at orelse return error.CopyTooShort;
            try testing.expect(made != source and made.vtable == source.vtable);
            of = try next(source);
            at = try next(made);
            levels += 1;
        }
        try testing.expect(at == null);
        try testing.expectEqual(self.levels, levels);
        dom.node_creation.destroyUninserted(copy);
        dom.node_creation.destroyUninserted(self.top);
    }
};

fn clonesNest(kinds: []const Kind, levels: usize) !void {
    var nest: Nest = undefined;
    try nest.open(kinds, levels);
    defer nest.close();
    try nest.endWith(try cloned(nest.top));
}

test "templates in one another's contents, 262,144 deep, are cloned" {
    try clonesNest(&.{.template}, deep);
}

test "shadow trees in one another, 262,144 deep, are cloned" {
    try clonesNest(&.{.shadow_host}, deep);
}

test "templates and shadow trees in one another, 262,144 deep, are cloned" {
    try clonesNest(&.{ .template, .shadow_host, .shadow_host, .template }, deep);
}

test "templates in one another's contents, 262,144 deep, go to another document" {
    var nest: Nest = undefined;
    try nest.open(&.{.template}, deep);
    defer nest.close();
    const other = try nest.nodes.document();
    _ = try interfaces.Document.call_adoptNode(other, nest.top);
    const owner = try dom.template_contents.ownerDocument(other);
    try testing.expect(owner != try dom.template_contents.ownerDocument(nest.document));
    try nest.endIn(owner);
}

test "a template's contents are cloned on a thread of the default stack" {
    const Run = struct {
        failure: ?anyerror = null,

        fn run(self: *@This()) void {
            clonesNest(&.{.template}, deep) catch |err| {
                self.failure = err;
            };
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.run, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}
