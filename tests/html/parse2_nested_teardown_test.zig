//! parse2 (GitHub #836): shadow trees inside one another, and templates inside one another, are freed in constant stack.
//!
//! A tree's nodes are freed in one loop at any depth (dom.tree_teardown), but what a host holds outside its child list was
//! left to the host's own teardown: that freed its shadow tree, whose teardown freed the next host. 32,768 of either in one
//! another overflowed the stack and ended the process. The loop goes into a host's shadow tree and a template's contents
//! now before it frees the host or the template.
//!
//! - 16,384 of each, and of the two by turns, go: while the page lives, and with the page, on a stack that has 128 bytes for each. Red before: the stack overflows. Nothing is left of them.
//! - A tree that script holds, or holds a node of, keeps all of it when the hosts around it go.
//!
//! The pages are real Browsers' (edges_node_holders_helpers.zig). The deep trees are made by native calls, which wrap no
//! node: the engine looks for the root of each wrapped node's tree, and each wrapper climbs to it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const engine = @import("engine");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Node = *runtime.Instance;
const Page = helpers.Page;

const Kind = enum { shadow_trees, templates, both };
const kinds = std.enums.values(Kind);
/// A power of two.
const deep = 16_384;

/// The least any thread of Crane's has (the network's), 128 bytes for each level: as much as 65,536 levels have on the 8 MB of a process's first thread on macOS
/// and Linux. A step that calls itself for each fills it in a fourth of the work. (A thread-checked build's frames are larger: sel667_deep_page.zig.)
const least_stack = 2 * 1024 * 1024 * (if (@import("builtin").sanitize_thread) 4 else 1);

fn onStackOf(bytes: usize, comptime exercise: fn () anyerror!void) !void {
    const Run = struct {
        fn thread(failure: *?anyerror) void {
            exercise() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                failure.* = err;
            };
        }
    };
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{ .stack_size = bytes }, Run.thread, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

fn documentOf(page: Page) !Node {
    return (page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
}

fn nodesOf(page: Page) !usize {
    return dom.instance_bridge.entryCount(runtime.BrowserScope.ofInstance(try documentOf(page)));
}

/// Puts `deep` hosts of `kind`, each in the last one's tree, into the page's body.
const Nest = struct {
    document: Node,
    kind: Kind,
    failure: ?anyerror = null,

    fn into(page: Page, kind: Kind) !void {
        var self: Nest = .{ .document = try documentOf(page), .kind = kind };
        try engine.runInRealm(page.browser.getRealm() orelse return error.NoRealm, steps, &self);
        if (self.failure) |err| return err;
    }

    fn steps(data: ?*anyopaque) void {
        const self: *Nest = @ptrCast(@alignCast(data.?));
        self.make() catch |err| {
            self.failure = err;
        };
    }

    fn make(self: *Nest) !void {
        const body = (try interfaces.Document.get_body(self.document)) orelse return error.NoBody;
        const top = if (self.kind == .shadow_trees) try self.byCopies() else try self.insideOut();
        _ = try interfaces.Node.call_appendChild(body, top);
    }

    fn host(self: *Nest, name: []const u8) !Node {
        const element = try interfaces.Document.call_createElement(self.document, runtime.DOMString.initInterned(name), .notPassed());
        if (!std.mem.eql(u8, name, "template")) _ = try interfaces.Element.call_attachShadow(element, .{ .mode = ._open_, .clonable = true });
        return element;
    }

    fn inside(of: Node) !Node {
        if (dom.shadow_hosts.rootForHost(of)) |root| return root;
        return if (of.stateAs(interfaces.HTMLTemplateElement.State) != null) interfaces.HTMLTemplateElement.get_content(of) else error.NoTreeInside;
    }

    /// A copy put into the innermost, twice as deep each time: a host put around a tree has the insertion look at all of it.
    fn byCopies(self: *Nest) !Node {
        const top = try self.host("div");
        var end = top;
        var depth: usize = 1;
        while (depth < deep) : (depth *= 2) {
            const copy = try interfaces.Node.call_cloneNode(top, .passed(true));
            var innermost = copy;
            while (try interfaces.Node.get_firstChild(try inside(innermost))) |next| innermost = next;
            _ = try interfaces.Node.call_appendChild(try inside(end), copy);
            end = innermost;
        }
        return top;
    }

    /// Each host around all there is: a template's contents are a tree of their own, which the insertion does not look at.
    fn insideOut(self: *Nest) !Node {
        var top = try self.host("template");
        // Its contents are made when they are asked for.
        _ = try inside(top);
        for (1..deep) |i| {
            const outer = try self.host(if (self.kind == .both and i % 2 == 1) "div" else "template");
            _ = try interfaces.Node.call_appendChild(try inside(outer), top);
            top = outer;
        }
        return top;
    }
};

fn whileThePageLives() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("collectNow()");
    try page.settle();
    for (kinds) |kind| {
        errdefer std.debug.print("{s}, while the page lives\n", .{@tagName(kind)});
        const start = try nodesOf(page);
        try Nest.into(page, kind);
        try testing.expect(try nodesOf(page) - start >= 2 * deep);
        try page.run("document.body.textContent = ''");
        try page.settle();
        // The document's own inert one, which the first template made, stays.
        try testing.expect(try nodesOf(page) <= start + 1);
    }
}

test "16,384 shadow trees in one another, as many templates, and as many of both by turns, are freed while their page lives" {
    try onStackOf(least_stack, whileThePageLives);
}

fn withThePage() !void {
    for (kinds) |kind| {
        errdefer std.debug.print("{s}, with the page\n", .{@tagName(kind)});
        const page = try Page.open();
        defer page.close();
        try Nest.into(page, kind);
        try testing.expect(try nodesOf(page) >= 2 * deep);
    }
}

test "16,384 shadow trees in one another, as many templates, and as many of both by turns, are freed with their page" {
    try onStackOf(least_stack, withThePage);
}

fn whatScriptHolds() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.inside = (host) => host.localName === 'template' ? host.content : host.shadowRoot;
        \\const nest = (kind, n) => {
        \\  const one = (i) => {
        \\    const host = document.createElement(kind === 'both' ? i & 1 ? 'template' : 'div' : kind);
        \\    if (host.localName === 'div') host.attachShadow({ mode: 'open' });
        \\    return host;
        \\  };
        \\  const top = one(0);
        \\  for (let i = 1, at = top; i < n; i++) at = inside(at).appendChild(one(i));
        \\  return top;
        \\};
        \\const at = (top, depth) => { let host = top; for (let i = 0; i < depth; i++) host = inside(host).firstChild; return host; };
        \\// Twenty deep in each: a tree whose root script holds, and one of whose elements it holds.
        \\globalThis.held = {};
        \\for (const kind of ['div', 'template', 'both']) {
        \\  const one = nest(kind, 40), other = nest(kind, 40);
        \\  held[kind] = inside(at(one, 20)); held[kind].append(document.createElement('b'), 'text');
        \\  held[kind + ' node'] = inside(at(other, 20)).appendChild(document.createElement('i')); held[kind + ' node'].append('word');
        \\  document.body.append(one, other);
        \\}
        \\document.body.replaceChildren();
    );
    for (0..2) |_| {
        try page.run("collectNow()");
        try page.settle();
    }
    try page.run(
        \\const seen = [];
        \\for (const kind of ['div', 'template', 'both']) {
        \\  const tree = held[kind], node = held[kind + ' node'];
        \\  let deep = 0; for (let host = tree.firstChild; host; host = inside(host).firstChild) deep++;
        \\  seen.push([tree.nodeType, tree.childNodes.length, deep, tree.lastChild.data, node.textContent, node.isConnected, node.getRootNode().nodeType, node.previousSibling !== null].join());
        \\  tree.firstChild.remove(); tree.append(node);
        \\  seen.push([tree.childNodes.length, node.parentNode === tree].join());
        \\}
        \\const one = '11,3,19,text,word,false,11,true 3,true';
        \\if (seen.join(' ') !== [one, one, one].join(' ')) throw new Error(seen.join(' '));
    );
}

test "a nested tree that script holds, or holds a node of, stays when the hosts around it go" {
    try helpers.onFreshThread(whatScriptHolds);
}
