//! parse2 (GitHub #651): the nodes of a fragment the fast parser scanned are born with the answers
//! "create an element", "create a text node", "append an attribute" and "append" would look up for
//! each of them: the interface and the name record by the tag's id, the node document, the
//! registry's place, the uncustomized state. They are linked by a clone's own append
//! (dom.mutation.DetachedCopies), and an attribute runs the change steps that can act on a new
//! element alone (attribute_change_steps.actsOnCopy).
//!
//! - innerHTML of the perf suite's list links every node so. Red before: none.
//! - Each kind the scan makes is, field for field, what createElement and appendChild make of its
//!   name, and the Browser's and the document's figures move by the same.
//! - A step an attribute has runs once, with a null old value; one that has none is not called.
//! - A sink's fragment with one child inserts that child itself: no DocumentFragment is made. Red
//!   before: one a call.
//! - innerHTML of plain text into an element whose only child is a Text nobody holds writes that
//!   Text's data (WebKit's canUseSetDataOptimization), and makes a new one where somebody could tell.
//! - An allocation that fails anywhere in an innerHTML leaves every figure as it was.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const fast = html.parser.fast_fragment;

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,
    html: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.html = try self.element("html");
        _ = try interfaces.Node.call_appendChild(self.document, self.html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Page, name: []const u8) !Node {
        return interfaces.Document.call_createElement(self.document, str(name), .notPassed());
    }

    fn add(self: *Page, parent: Node, name: []const u8) !Node {
        return interfaces.Node.call_appendChild(parent, try self.element(name));
    }

    fn addText(self: *Page, parent: Node, data: []const u8) !Node {
        return interfaces.Node.call_appendChild(parent, try interfaces.Document.call_createTextNode(self.document, str(data)));
    }
};

fn set(element: Node, markup: []const u8) !void {
    try interfaces.Element.set_innerHTML(element, .{ .domstring = str(markup) });
}

fn setAttribute(element: Node, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(element, str(name), .{ .domstring = str(value) });
}

fn drop(node: Node) void {
    dom.node_creation.destroyUninserted(node);
}

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

fn nextIn(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |first| return first;
    var at = node;
    while (at != root) {
        if (at.next_sibling) |next| return next;
        at = at.parent_node.?;
    }
    return null;
}

/// A node's links and its own places in memory, which two nodes that are otherwise the same differ in.
const own_places = [_][]const u8{ "parent_node", "child_or_leaf", "next_sibling", "previous_or_last", "owner", "wrapper" };

/// `born` is what `made`, made one step at a time, is.
fn expectSameNode(made: *NodeBase, born: *NodeBase) !void {
    try testing.expectEqual(made.instance().vtable, born.instance().vtable);
    inline for (@typeInfo(NodeBase).@"struct".field_names) |name| {
        const place = comptime for (own_places) |own| {
            if (std.mem.eql(u8, own, name)) break true;
        } else false;
        if (!place and !std.meta.eql(@field(made, name), @field(born, name))) {
            std.log.err("a born {s} differs from a created one in NodeBase.{s}: {any}, not {any}", .{ made.instance().vtable.name, name, @field(born, name), @field(made, name) });
            return error.BornDiffers;
        }
    }
    if (made.node_type == NodeBase.ELEMENT_NODE) {
        const a = dom.element_data.of(made.instance()).?;
        const b = dom.element_data.of(born.instance()).?;
        try testing.expectEqual(a.name, b.name);
        try testing.expectEqual(a.getAttributeCount(), b.getAttributeCount());
        for (0..a.getAttributeCount()) |i| {
            try testing.expectEqualStrings(a.attributeAt(i).?.local_name, b.attributeAt(i).?.local_name);
            try testing.expectEqualStrings(a.attributeAt(i).?.value, b.attributeAt(i).?.value);
        }
    } else if (made.child_facts.leaf) {
        try testing.expectEqualStrings(dom.character_data.dataOf(made.instance()).?, dom.character_data.dataOf(born.instance()).?);
        try testing.expectEqual(dom.character_data.Data.ofLeaf(made).getLength(), dom.character_data.Data.ofLeaf(born).getLength());
    }
}

/// The trees under `made` and `born`, in tree order. The number of nodes.
fn expectSameTree(made: Node, born: Node) !usize {
    var from: ?*NodeBase = base(made);
    var to: ?*NodeBase = base(born);
    var nodes: usize = 0;
    while (from) |a| : (nodes += 1) {
        const b = to orelse return error.BornMissesANode;
        try expectSameNode(a, b);
        from = nextIn(a, base(made));
        to = nextIn(b, base(born));
    }
    try testing.expect(to == null);
    return nodes;
}

const Figures = struct {
    nodes: usize,
    memory: usize,
    referencing: u32,
    foreign_roots: u32,
    foreign_holds: u32,

    fn of(page: *Page) Figures {
        const counts = dom.refcount.documentCounts(page.document).?;
        return .{
            .nodes = dom.instance_bridge.entryCount(&page.scope),
            .memory = page.scope.dom_memory.held(),
            .referencing = counts.referencing_nodes,
            .foreign_roots = counts.foreign_roots,
            .foreign_holds = counts.foreign_holds,
        };
    }

    fn since(now: Figures, before: Figures) Figures {
        return .{
            .nodes = now.nodes - before.nodes,
            .memory = now.memory - before.memory,
            .referencing = now.referencing - before.referencing,
            .foreign_roots = now.foreign_roots - before.foreign_roots,
            .foreign_holds = now.foreign_holds - before.foreign_holds,
        };
    }
};

const rows = 12;

const Attributes = enum { with_attributes, without };

/// The perf suite's list (dom.inner-html-set), by its text.
fn listMarkup(out: *std.ArrayList(u8), comptime attributes: Attributes) !void {
    const allocator = testing.allocator;
    try out.appendSlice(allocator, "<ul>");
    for (0..rows) |i| switch (attributes) {
        .with_attributes => try out.print(allocator, "<li class=\"row r{d}\" data-id=\"{d}\"><a href=\"/item/{d}\">Item {d}</a> <span class=\"price\">{d}.25</span> <b>&amp; more</b></li>", .{ i % 5, i, i, i, i }),
        .without => try out.print(allocator, "<li><a>Item {d}</a> <span>{d}.25</span> <b>&amp; more</b></li>", .{ i, i }),
    };
    try out.appendSlice(allocator, "</ul>");
}

/// The same list, a node at a time.
fn listByHand(page: *Page, host: Node, comptime attributes: Attributes) !void {
    var buffer: [32]u8 = undefined;
    const ul = try page.add(host, "ul");
    for (0..rows) |i| {
        const li = try page.element("li");
        if (attributes == .with_attributes) {
            try setAttribute(li, "class", try std.fmt.bufPrint(&buffer, "row r{d}", .{i % 5}));
            try setAttribute(li, "data-id", try std.fmt.bufPrint(&buffer, "{d}", .{i}));
        }
        _ = try interfaces.Node.call_appendChild(ul, li);
        const a = try page.element("a");
        if (attributes == .with_attributes) try setAttribute(a, "href", try std.fmt.bufPrint(&buffer, "/item/{d}", .{i}));
        _ = try interfaces.Node.call_appendChild(li, a);
        _ = try page.addText(a, try std.fmt.bufPrint(&buffer, "Item {d}", .{i}));
        _ = try page.addText(li, " ");
        const span = try page.element("span");
        if (attributes == .with_attributes) try setAttribute(span, "class", "price");
        _ = try interfaces.Node.call_appendChild(li, span);
        _ = try page.addText(span, try std.fmt.bufPrint(&buffer, "{d}.25", .{i}));
        _ = try page.addText(li, " ");
        _ = try page.addText(try page.add(li, "b"), "& more");
    }
}

test "innerHTML of a list links every node with a clone's append, and is the list made a node at a time" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(testing.allocator);
    try listMarkup(&markup, .with_attributes);

    const host = try page.element("div");
    defer drop(host);
    var links: u64 = 0;
    {
        const counting = dom.mutation.cloned_appends.overrideForTest(&links);
        defer counting.restore();
        try set(host, markup.items);
    }
    const by_hand = try page.element("div");
    defer drop(by_hand);
    try listByHand(&page, by_hand, .with_attributes);
    const nodes = try expectSameTree(by_hand, host);
    try testing.expectEqual(@as(usize, 2 + rows * 9), nodes);
    // All but the host: the list too, which is made in it (dom_parser.Into.context).
    try testing.expectEqual(@as(u64, nodes - 1), links);
}

fn contextOf(name: []const u8) []const u8 {
    const places = [_][2][]const u8{
        .{ "li", "ul" },       .{ "dt", "dl" },    .{ "dd", "dl" }, .{ "tbody", "table" }, .{ "thead", "table" },
        .{ "tfoot", "table" }, .{ "tr", "tbody" }, .{ "td", "tr" }, .{ "th", "tr" },
    };
    for (places) |place| if (std.mem.eql(u8, place[0], name)) return place[1];
    return "div";
}

test "each kind the scan makes is, field for field, what createElement and appendChild make of its name" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    var buffer: [64]u8 = undefined;
    for (fast.supported_names) |name| {
        const born = try page.element(contextOf(name));
        defer drop(born);
        var links: u64 = 0;
        {
            const counting = dom.mutation.cloned_appends.overrideForTest(&links);
            defer counting.restore();
            const is_void = fast.specOf(html.parser.tag_name_intern.tagId(name)).?.is_void;
            // Twice, so that the second is linked under a fragment.
            try set(born, if (is_void)
                try std.fmt.bufPrint(&buffer, "<{0s}><{0s}>", .{name})
            else
                try std.fmt.bufPrint(&buffer, "<{0s}></{0s}><{0s}></{0s}>", .{name}));
        }
        try testing.expectEqual(@as(u64, 2), links);
        const made = try page.element(contextOf(name));
        defer drop(made);
        _ = try page.add(made, name);
        _ = try page.add(made, name);
        try testing.expectEqual(@as(usize, 3), try expectSameTree(made, born));
    }
}

test "the figures move by what one node at a time gives, and go back with the tree" {
    try expectFiguresOf(.without);
    try expectFiguresOf(.with_attributes);
}

fn expectFiguresOf(comptime attributes: Attributes) !void {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(testing.allocator);
    try listMarkup(&markup, attributes);
    // What the first of each makes once.
    for (0..2) |_| {
        const warm = try page.element("div");
        defer drop(warm);
        try set(warm, markup.items);
        const other = try page.element("div");
        defer drop(other);
        try listByHand(&page, other, attributes);
    }
    const start = Figures.of(&page);
    const host = try page.element("div");
    try set(host, markup.items);
    const born = Figures.of(&page);
    const other = try page.element("div");
    try listByHand(&page, other, attributes);
    var by_hand = Figures.of(&page).since(born);
    // setAttribute's lists grow by steps: they hold more than the parser's, made at their size.
    if (attributes == .with_attributes) {
        try testing.expect(by_hand.memory >= born.since(start).memory);
        by_hand.memory = born.since(start).memory;
    }
    try testing.expectEqual(by_hand, born.since(start));
    drop(other);
    drop(host);
    try testing.expectEqual(start, Figures.of(&page));
}

// GitHub #2251: an input's type, value and checked have steps of its type, and nobody can have asked anything of a node that was just
// made: the document's version, which says that what was asked of its tree may be another, stands until the list goes in.
test "the attributes of a list's controls move the document's version no more than those of its other elements" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    var plain_rows: std.ArrayList(u8) = .empty;
    defer plain_rows.deinit(testing.allocator);
    var control_rows: std.ArrayList(u8) = .empty;
    defer control_rows.deinit(testing.allocator);
    for (0..20) |_| {
        try plain_rows.appendSlice(testing.allocator, "<li><b></b></li>");
        try control_rows.appendSlice(testing.allocator, "<li><input class=\"toggle\" type=\"checkbox\" checked><input class=\"edit\" value=\"milk\" required><input type=\"text\" value=\" a\nb \"></li>");
    }
    const host = try page.element("ul");
    defer drop(host);
    try set(host, plain_rows.items);
    const start = dom.live_collections.treeVersion(page.document).?;
    try set(host, plain_rows.items);
    const plain = dom.live_collections.treeVersion(page.document).? - start;
    // As many children go out and come.
    try set(host, control_rows.items);
    const with_controls = dom.live_collections.treeVersion(page.document).? - start - plain;
    try testing.expectEqual(plain, with_controls);
    // Their steps ran.
    const toggle = base(host).firstChild().?.firstChild().?.instance();
    try testing.expect(try interfaces.HTMLInputElement.get_checked(toggle));
    const last = base(host).firstChild().?.lastChild().?.instance();
    var value = try interfaces.HTMLInputElement.get_value(last);
    defer value.deinit(testing.allocator);
    try testing.expectEqualStrings(" ab ", value.asSlice());
}

const LangSteps = struct {
    var calls: usize = 0;
    var with_old: usize = 0;
    fn step(_: Node, _: []const u8, old_value: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
        calls += 1;
        with_old += @intFromBool(old_value != null);
    }
};

test "a scanned attribute runs the steps its name has, once, with a null old value" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const override = dom.attribute_change_steps.overrideForTest();
    defer override.restore();
    dom.attribute_change_steps.installForAttribute("http://www.w3.org/1999/xhtml", "lang", .{ .change = &LangSteps.step });
    LangSteps.calls = 0;
    LangSteps.with_old = 0;
    const host = try page.element("div");
    defer drop(host);
    try set(host, "<p lang=\"en-GB\" title=\"t\" data-one=\"1\">a</p><p title=\"t\">b</p>");
    try testing.expectEqual(@as(usize, 1), LangSteps.calls);
    try testing.expectEqual(@as(usize, 0), LangSteps.with_old);
}

test "a scanned attribute has what Crane keeps beside it: the inline style, the nonce, the id's element" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const body = try page.add(page.html, "body");
    try set(body, "<div id=\"one\" style=\"color: red\" nonce=\"abc\">x</div><p id=\"two\">y</p>");
    const one = (try interfaces.Document.call_getElementById(page.document, str("one"))) orelse return error.NoElementForId;
    try testing.expectEqual(base(body).firstChild().?.instance(), one);
    try testing.expect(try interfaces.Document.call_getElementById(page.document, str("two")) != null);
    var nonce = try interfaces.HTMLElement.get_nonce(one);
    defer nonce.deinit(one.ctx.allocator);
    try testing.expectEqualStrings("abc", nonce.asSlice());
    var css = try interfaces.CSSStyleDeclaration.get_cssText(try interfaces.HTMLElement.get_style(one));
    defer css.deinit(one.ctx.allocator);
    try testing.expectEqualStrings("color: red;", css.asSlice());
}

test "a sink's fragment of one child is that child: each sink has the result a fragment gives" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const box = try page.element("div");
    defer drop(box);
    try set(box, "<p>old</p>");
    const start = Figures.of(&page);
    const old = base(box).firstChild().?.instance();
    for ([_][]const u8{ "beforebegin", "afterbegin", "beforeend", "afterend" }) |where| {
        const before = Figures.of(&page);
        try interfaces.Element.call_insertAdjacentHTML(old, str(where), .{ .domstring = str("<i>new <b>one</b></i>") });
        // i, two Texts and b: nothing else was made and is waiting to go.
        try testing.expectEqual(before.nodes + 4, Figures.of(&page).nodes);
        try testing.expectEqual(before.foreign_roots, Figures.of(&page).foreign_roots);
    }
    var markup = try interfaces.Element.get_innerHTML(box);
    defer markup.deinit(box.ctx.allocator);
    try testing.expectEqualStrings("<i>new <b>one</b></i><p><i>new <b>one</b></i>old<i>new <b>one</b></i></p><i>new <b>one</b></i>", markup.asSlice());
    try testing.expectEqual(start.nodes + 16, Figures.of(&page).nodes);
    // The tree has it: its maker's reference went with the link.
    try testing.expect(!base(box).firstChild().?.rc_flags.creator);
}

test "innerHTML of plain text writes the only Text nobody holds, and makes a new one where somebody could tell" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const box = try page.element("div");
    defer drop(box);
    try set(box, "one");
    const text = base(box).firstChild().?;
    try set(box, "two, and longer than the node's own word");
    try testing.expectEqual(text, base(box).firstChild().?);
    try testing.expectEqualStrings("two, and longer than the node's own word", dom.character_data.dataOf(text.instance()).?);
    try testing.expect(text.next_sibling == null);
    // A character that is not itself in the tree: the parser's.
    try set(box, "a &amp; b");
    try testing.expectEqualStrings("a & b", dom.character_data.dataOf(base(box).firstChild().?.instance()).?);
    // Somebody holds the Text.
    try set(box, "three");
    const held = base(box).firstChild().?;
    dom.refcount.holderRef(held);
    try set(box, "four");
    try testing.expect(base(box).firstChild().? != held);
    try testing.expectEqualStrings("three", dom.character_data.dataOf(held.instance()).?);
    try testing.expectEqualStrings("four", dom.character_data.dataOf(base(box).firstChild().?.instance()).?);
    dom.refcount.holderDeref(held);
}

test "an allocation that fails anywhere in an innerHTML leaves every figure as it was" {
    // p, b, i and four Texts.
    try expectFailuresLeaveNothing("<p>a text longer than the node's own word<b>x</b></p>and another one after it<i>y</i>", 7);
    // A control's own state is made with what its attributes say, before the control is in the tree: div, label, button, two
    // inputs and two Texts (GitHub #1972).
    try expectFailuresLeaveNothing("<div><input type=\"checkbox\" checked><label>a text longer than the node's own word</label><button>x</button></div><input value=\"v\">", 7);
}

fn expectFailuresLeaveNothing(markup: []const u8, made: usize) !void {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(failing.allocator());
    defer page.close();
    for (0..2) |_| {
        const warm = try page.element("div");
        defer drop(warm);
        try set(warm, markup);
    }
    const before = Figures.of(&page);
    var failed: usize = 0;
    var hosts: std.ArrayList(Node) = .empty;
    defer hosts.deinit(testing.allocator);
    while (hosts.items.len < 100) {
        const host = try page.element("div");
        const now = Figures.of(&page);
        var skip: usize = 0;
        while (true) : (skip += 1) {
            failing.fail_index = failing.alloc_index + skip;
            failing.resize_fail_index = failing.resize_index + skip;
            const result = set(host, markup);
            failing.fail_index = std.math.maxInt(usize);
            failing.resize_fail_index = std.math.maxInt(usize);
            if (result) |_| break else |_| {
                failed += 1;
                try testing.expect(base(host).firstChild() == null);
                try testing.expectEqual(now, Figures.of(&page));
            }
        }
        try testing.expectEqual(now.nodes + made, Figures.of(&page).nodes);
        try hosts.append(testing.allocator, host);
    }
    try testing.expect(failed > 0);
    for (hosts.items) |host| drop(host);
    try testing.expectEqual(before, Figures.of(&page));
}

test "an element whose attributes cannot be kept stands without them, and the next ones have theirs" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(failing.allocator());
    defer page.close();
    // Names no other attribute of the page has, and values made anew each time: a record each.
    const Pair = struct { name: []const u8, value: usize };
    const wanted = [_][]const Pair{ &.{ .{ .name = "data-one", .value = 0 }, .{ .name = "data-two", .value = 1 } }, &.{.{ .name = "data-one", .value = 0 }}, &.{ .{ .name = "data-two", .value = 1 }, .{ .name = "data-one", .value = 2 } } };
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(testing.allocator);
    var buffer: [32]u8 = undefined;
    const start = Figures.of(&page);
    var without: usize = 0;
    var round: usize = 0;
    for (0..20) |_| {
        var skip: usize = 0;
        while (true) : (skip += 1) {
            round += 1;
            markup.clearRetainingCapacity();
            for (wanted) |pairs| {
                try markup.appendSlice(testing.allocator, "<p");
                for (pairs) |pair| try markup.print(testing.allocator, " {s}=\"{d} of {d}\"", .{ pair.name, pair.value, round });
                try markup.appendSlice(testing.allocator, ">x</p>");
            }
            const host = try page.element("div");
            defer drop(host);
            failing.fail_index = failing.alloc_index + skip;
            failing.resize_fail_index = failing.resize_index + skip;
            const result = set(host, markup.items);
            failing.fail_index = std.math.maxInt(usize);
            failing.resize_fail_index = std.math.maxInt(usize);
            result catch {
                try testing.expect(base(host).firstChild() == null);
                continue;
            };
            var whole = true;
            var at = base(host).firstChild();
            for (wanted) |pairs| {
                const child = at.?;
                at = child.next_sibling;
                const data = dom.element_data.of(child.instance()).?;
                if (data.getAttributeCount() == 0) {
                    without += 1;
                    whole = false;
                    continue;
                }
                try testing.expectEqual(pairs.len, data.getAttributeCount());
                for (pairs, 0..) |pair, i| {
                    try testing.expectEqualStrings(pair.name, data.attributeAt(i).?.local_name);
                    try testing.expectEqualStrings(try std.fmt.bufPrint(&buffer, "{d} of {d}", .{ pair.value, round }), data.attributeAt(i).?.value);
                }
            }
            try testing.expect(at == null);
            if (whole) break;
        }
    }
    try testing.expect(without > 0);
    try testing.expectEqual(start.nodes, Figures.of(&page).nodes);
    // Nothing names it any more: the table may keep the record of one of the last such names for a moment.
    const names = dom.attribute_names;
    if (names.find(&page.scope, null, null, "data-one")) |id| try testing.expectEqual(@as(u32, 0), names.record(names.tableOf(&page.scope), id).references);
}

/// Names and values of a list's attributes whose words meet in the memory of the last ones
/// (dom.element_attributes.ScannedIds): of every length round the word's eight bytes, and more than
/// it keeps.
const attribute_names = [_][]const u8{ "id", "class", "title", "a", "ab", "abc", "abcd", "abcdefg", "abcdefgh", "abcdefghi", "abcd-efgh", "data-n", "data-m", "data-nn", "href", "lang", "dir", "x:y", "x.y", "x_y" };
const attribute_values = [_][]const u8{ "", "v", "vw", "vwx", "vwxy", "vwxyzab", "vwxyzabc", "vwxyzabcd", "vwxyzabc-1", "vwxyzabc-2", "1-vwxyzabc", "2-vwxyzabc", "row r1", "row r2", "/item/1", "/item/2", "a value longer than two words", "a value longer than two wordS", "caf\u{e9}", "price" };

test "the attributes of a list are the ones setAttribute gives, whatever names and values repeat" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const start = Figures.of(&page);
    var random_state = std.Random.DefaultPrng.init(0x5ca_ab1e);
    const random = random_state.random();
    for (0..40) |_| {
        const by_hand = try page.element("div");
        defer drop(by_hand);
        var markup: std.ArrayList(u8) = .empty;
        defer markup.deinit(testing.allocator);
        for (0..60) |_| {
            const child = try page.add(by_hand, "b");
            try markup.appendSlice(testing.allocator, "<b");
            // No name twice: a tag drops the second.
            const first = random.uintLessThan(usize, attribute_names.len);
            for (0..random.uintLessThan(usize, 5)) |i| {
                const name = attribute_names[(first + 3 * i) % attribute_names.len];
                const value = attribute_values[random.uintLessThan(usize, attribute_values.len)];
                try setAttribute(child, name, value);
                try markup.print(testing.allocator, " {s}=\"{s}\"", .{ name, value });
            }
            try markup.appendSlice(testing.allocator, "></b>");
        }
        const born = try page.element("div");
        defer drop(born);
        try set(born, markup.items);
        try testing.expectEqual(@as(usize, 61), try expectSameTree(by_hand, born));
    }
    try testing.expectEqual(start.nodes, Figures.of(&page).nodes);
}

test "an id a list kept is not handed out once its record was let go of, whoever has its slot since" {
    // An element's attributes are let go of while its list is still being built when an allocation
    // fails half way through them, and when the parser has inserted it and its nonce was hidden.
    if (comptime !@hasDecl(dom.element_attributes, "ScannedIds")) return error.NoIdKept;
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const scope = &page.scope;
    const names = dom.attribute_names;
    const values = dom.attribute_values;
    var ids: dom.element_attributes.ScannedIds = .{};
    // Nobody names the record: it rests in the table, or has gone, or has gone and its slot is another's.
    const State = enum { rests, gone, reused };
    for ([_]State{ .rests, .gone, .reused }) |state| {
        const name = try ids.name(scope, "data-x");
        names.release(scope, name);
        if (state != .rests) try passNames(scope);
        const other = if (state == .reused) try names.intern(scope, null, null, "data-z") else null;
        const again = try ids.name(scope, "data-x");
        try testing.expect(names.find(scope, null, null, "data-x").? == again);
        try testing.expect(other == null or other.? != again);
        // Its own reference: another holder's goes and comes without it.
        const second = try ids.name(scope, "data-x");
        names.release(scope, second);
        try testing.expect(names.find(scope, null, null, "data-x").? == again);
        names.release(scope, again);
        try passNames(scope);
        try testing.expect(names.find(scope, null, null, "data-x") == null);
        if (other) |id| names.release(scope, id);
    }
    for ([_]bool{ false, true }) |reused| {
        const value = try ids.value(scope, "a value");
        values.release(scope, value);
        // More than the table keeps of the values nobody has: the first is gone, its slot another's.
        if (reused) try passValues(scope);
        const again = try ids.value(scope, "a value");
        try testing.expect(values.tableOf(scope).?.find("a value").? == again);
        // Held, it stays while they pass, and is let go of once.
        try passValues(scope);
        try testing.expectEqualStrings("a value", values.bytesIn(values.tableOf(scope), again));
        values.release(scope, again);
        try passValues(scope);
        try testing.expect(values.tableOf(scope).?.find("a value") == null);
    }
}

/// As many names made and let go of as the table keeps of the ones that nobody has.
fn passNames(scope: *runtime.BrowserScope) !void {
    var buffer: [16]u8 = undefined;
    for (0..dom.attribute_names.Table.most_resting) |i| dom.attribute_names.release(scope, try dom.attribute_names.intern(scope, null, null, try std.fmt.bufPrint(&buffer, "data-pass-{d}", .{i})));
}

/// 300 values made and let go of.
fn passValues(scope: *runtime.BrowserScope) !void {
    var buffer: [32]u8 = undefined;
    for (0..300) |i| dom.attribute_values.release(scope, try dom.attribute_values.intern(scope, try std.fmt.bufPrint(&buffer, "passing {d}", .{i})));
}

test "each reference found by its word is the table's" {
    const entities = html.parser.entities;
    if (comptime !@hasDecl(entities, "commonCodePoint")) return error.NoneFoundByItsWord;
    var found: usize = 0;
    for (entities.entities) |entity| {
        const code_point = entities.commonCodePoint(entity.name) orelse continue;
        found += 1;
        try testing.expectEqualSlices(u21, entity.codepoints, &.{code_point});
        try testing.expect(entity.name[entity.name.len - 1] == ';');
    }
    try testing.expectEqual(@as(usize, 18), found);
    for ([_][]const u8{ "", ";", "amp", "Amp;", "ampp;", "nbsp", "hellips;", "middot;;" }) |name| try testing.expect(entities.commonCodePoint(name) == null);
}
