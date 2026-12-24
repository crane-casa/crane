//! A document's prepared elements (dom.prepared_elements; GitHub #650): the next element of a name is a copy of the State
//! the first one was left with by "create an element".
//!
//! What this file pins:
//! - the copy is, byte for byte, what the steps make, for every name whose elements are their State alone, in a document
//!   of a window and in one with no browsing context; and it counts what they count, there and back;
//! - which elements are prepared: nothing done to an element after it was made can get into the next one, because an
//!   element anything was done to is not taken (plain_teardown.isAsMade), whatever it was;
//! - the document lets go of them with its registry's change and with itself, and every document of the Browser when its
//!   idle event loop has the allocator's free memory released - then, and not while a release is held off - and at a
//!   critical memory-pressure event.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const html = @import("html");
const core = @import("html_core");
const interfaces = @import("interfaces");
const platform = @import("platform");
const give_up = @import("give_up");
const memory_release = h.browser_mod.memory_release;

const NodeBase = dom.NodeBase;
const prepared_elements = dom.prepared_elements;
const names = core.tag_name_intern;
const creation = html.custom_element_creation;

/// The element interface of the HTML name `name` when a document prepares its elements, else null.
fn plainInterface(comptime name: []const u8) ?core.element_interface.ElementInterface {
    const which = comptime core.element_interface.forLocalName(name);
    if (which == .HTMLUnknownElement) return null;
    return if (prepared_elements.prepares(@field(interfaces, @tagName(which)))) which else null;
}

test "node650: the names a document prepares elements of are those whose State a copy can be made of" {
    @setEvalBranchQuota(1_000_000);
    var prepared: usize = 0;
    inline for (names.html_tag_names) |name| {
        if (comptime plainInterface(name) != null) prepared += 1 else std.debug.print("made by the steps each time: {s}\n", .{name});
    }
    // Every element with nothing of its own, and those with a [SameObject] child not made yet (an anchor's relList) or a
    // state made on first use, in the State (a table's rows) or a block of its own (a button's validity). Of a control, an
    // image, a style element, a link, a script and a template that is what was done to it: none has a value, a load, a sheet or contents
    // before (GitHub #963). A slot has its state from the start, with nothing in it: the same words for each.
    inline for (.{ "slot", "link", "script", "frameset", "input", "textarea", "option", "optgroup", "form", "fieldset", "output", "meter", "progress", "img", "source", "canvas", "template", "style", "meta", "base", "details", "dialog", "area" }) |name| {
        errdefer std.debug.print("not prepared: {s}\n", .{name});
        try testing.expect(comptime plainInterface(name) != null);
    }
    inline for (.{ "button", "select", "div", "span", "p", "a", "b", "i", "em", "strong", "ul", "ol", "li", "h1", "h6", "section", "article", "nav", "main", "header", "footer", "label", "pre", "code", "br", "hr", "table", "thead", "tbody", "tr", "td", "th", "dl", "dt", "dd", "time" }) |name| {
        try testing.expect(comptime plainInterface(name) != null);
    }
    // And none with an arena, a navigable or a state of its own from the start, nor one a document has one of.
    inline for (.{ "html", "head", "body", "title", "iframe", "frame", "video", "audio", "object", "embed", "track" }) |name| {
        try testing.expect(comptime plainInterface(name) == null);
    }
    try testing.expect(prepared >= 100);
}

/// Everything an element counts in.
const Figures = struct {
    nodes: usize,
    bytes: usize,
    referencing: u32,
    holds: u32,
    roots: u32,

    fn of(document: *runtime.Instance) Figures {
        const scope = runtime.BrowserScope.ofInstance(document);
        const counts = dom.refcount.documentCounts(document).?;
        return .{
            .nodes = dom.instance_bridge.entryCount(scope),
            .bytes = scope.dom_memory.held(),
            .referencing = counts.referencing_nodes,
            .holds = counts.foreign_holds,
            .roots = counts.foreign_roots,
        };
    }

    fn since(self: Figures, before: Figures) Figures {
        return .{
            .nodes = self.nodes - before.nodes,
            .bytes = self.bytes - before.bytes,
            .referencing = self.referencing - before.referencing,
            .holds = self.holds - before.holds,
            .roots = self.roots - before.roots,
        };
    }
};

fn stateOf(instance: *const runtime.Instance) []const u8 {
    return @as([*]const u8, @ptrCast(instance.state))[0..instance.vtable.state_size];
}

/// The two States are one but for the word that names each one's Instance.
fn expectSameState(comptime name: []const u8, made: *const runtime.Instance, by_steps: *const runtime.Instance) !void {
    const owner = dom.node_base.offset_in_state + @offsetOf(NodeBase, "owner");
    const a = stateOf(made);
    const b = stateOf(by_steps);
    try testing.expectEqual(b.len, a.len);
    for (a, b, 0..) |x, y, at| {
        if (at >= owner and at < owner + @sizeOf(usize)) continue;
        if (x == y) continue;
        std.debug.print("{s}: byte {d} of {d} is {x} and not {x}\n", .{ name, at, a.len, x, y });
        return error.StatesDiffer;
    }
    try testing.expectEqual(made, dom.node_base.ofState(made.state).registeredInstance().?);
    try testing.expectEqual(by_steps.vtable, made.vtable);
    try testing.expectEqual(by_steps.ctx, made.ctx);
}

fn everyName(document: *runtime.Instance) !usize {
    const node = dom.instance_bridge.getNodeBase(document).?;
    var seen: usize = 0;
    @setEvalBranchQuota(100_000);
    inline for (names.html_tag_names) |name| {
        const which = comptime plainInterface(name) orelse continue;
        seen += 1;
        const start = Figures.of(document);
        const by_steps = try creation.createKnownHtml(document, which, name);
        const by_steps_counts = Figures.of(document).since(start);
        const tag = comptime names.htmlTagPlace(name).?;
        const before = Figures.of(document);
        const made = prepared_elements.make(node, tag) orelse {
            std.debug.print("{s}: nothing prepared\n", .{name});
            return error.NothingPrepared;
        };
        try testing.expect(made.instance() != by_steps);
        try testing.expectEqual(by_steps_counts, Figures.of(document).since(before));
        try expectSameState(name, made.instance(), by_steps);
        try dom.refcount.verifyTree(made);
        dom.node_creation.destroyUninserted(made.instance());
        try testing.expectEqual(before, Figures.of(document));
        dom.node_creation.destroyUninserted(by_steps);
        try testing.expectEqual(start, Figures.of(document));
    }
    return seen;
}

fn copiesAreTheSteps() !void {
    const page = try h.Page.open();
    defer page.close();
    const seen = try everyName((try page.node("document")).instance());
    try testing.expect(seen > 105);
    // No browsing context, so no custom element registry: an element's place says none.
    try testing.expectEqual(seen, try everyName((try page.node("globalThis.inert = document.implementation.createHTMLDocument(''); inert")).instance()));
}

test "node650: an element made from the prepared State is, byte for byte, the one create an element's steps make, and counts the same" {
    try h.onFreshThread(copiesAreTheSteps);
}

/// What script may have done to an element, each enough that the element is no pattern for the next.
const changes = [_][]const u8{
    "node.id = 'a'",
    "node.setAttribute('data-x', '1'); node.removeAttribute('data-x'); node.className = 'b'",
    "node.appendChild(document.createElement('b'))",
    "document.createElement('b').appendChild(node)",
    "document.body.appendChild(node)",
    "node.style.color = 'red'",
    "node.addEventListener('click', () => {})",
    "node.onclick = () => {}",
    "node.attachShadow({ mode: 'open' })",
    "globalThis.io = new IntersectionObserver(() => {}); io.observe(node)",
    "globalThis.mo = new MutationObserver(() => {}); mo.observe(node, { attributes: true })",
    "globalThis.range = document.createRange(); range.selectNodeContents(node)",
    // Its wrapper alone: the reference it was born with is script's now.
    "",
};

fn onlyAsMade() !void {
    const page = try h.Page.open();
    defer page.close();
    const document = (try page.node("document")).instance();
    const div = comptime plainInterface("div").?;
    const fresh = try creation.createKnownHtml(document, div, "div");
    defer dom.node_creation.destroyUninserted(fresh);
    try testing.expect(dom.plain_teardown.isAsMade(dom.node_base.ofState(fresh.state)));
    var source: [256]u8 = undefined;
    for (changes) |change| {
        try page.run(try std.fmt.bufPrint(&source, "globalThis.node = document.createElement('div'); {s};", .{change}));
        const node = try page.node("node");
        errdefer std.debug.print("taken after: {s}\n", .{change});
        try testing.expect(!dom.plain_teardown.isAsMade(node));
    }
    // Nor one whose own state is made: a button as it is made is a pattern, and asked for its validity it is none.
    const button = comptime plainInterface("button").?;
    const control = try creation.createKnownHtml(document, button, "button");
    defer dom.node_creation.destroyUninserted(control);
    try testing.expect(dom.plain_teardown.isAsMade(dom.node_base.ofState(control.state)));
    for ([_][]const u8{ "validity", "labels" }) |attribute| for ([_][]const u8{ "button", "select" }) |name| {
        try page.run(try std.fmt.bufPrint(&source, "globalThis.node = document.createElement('{s}'); node.{s};", .{ name, attribute }));
        errdefer std.debug.print("a {s} taken after its {s}\n", .{ name, attribute });
        try testing.expect(!dom.plain_teardown.isAsMade(try page.node("node")));
    };
    // Neither a text nor a type with more than its State.
    try testing.expect(!dom.plain_teardown.isAsMade(try page.node("globalThis.node = document.createTextNode('x'); node")));
    try testing.expect(!dom.plain_teardown.isAsMade(try page.node("globalThis.node = document.createElement('template'); node")));
}

test "node650: an element anything was done to is no pattern for the next" {
    try h.onFreshThread(onlyAsMade);
}

fn letGoOf() !void {
    const page = try h.Page.open();
    defer page.close();
    const inert = (try page.node("globalThis.inert = document.implementation.createHTMLDocument(''); inert.createElement('p'); inert")).instance();
    const node = dom.instance_bridge.getNodeBase(inert).?;
    const p = comptime names.htmlTagPlace("p").?;
    const first = prepared_elements.make(node, p) orelse return error.NothingPrepared;
    dom.node_creation.destroyUninserted(first.instance());
    // One of no name this document made.
    try testing.expectEqual(@as(?*NodeBase, null), prepared_elements.make(node, comptime names.htmlTagPlace("q").?));
    // Its registry is another from here: every element made since names it.
    try page.run("new CustomElementRegistry().initialize(inert);");
    try testing.expectEqual(@as(?*NodeBase, null), prepared_elements.make(node, p));
    // Prepared again, and gone with the document, whatever the test's allocator finds at the end.
    try page.run("globalThis.other = document.implementation.createHTMLDocument(''); other.createElement('p'); globalThis.other = null; globalThis.inert = null;");
    try page.collect();
}

test "node650: a document lets go of its prepared elements when its registry changes, and with itself" {
    try h.onFreshThread(letGoOf);
}

/// Whether both of the page's documents have a paragraph prepared; one that differs from the other is an error.
fn bothPrepared(page: h.Page) !bool {
    const p = comptime names.htmlTagPlace("p").?;
    var prepared: usize = 0;
    for ([_][]const u8{ "document", "inert" }) |which| {
        const made = prepared_elements.make(try page.node(which), p) orelse continue;
        dom.node_creation.destroyUninserted(made.instance());
        prepared += 1;
    }
    if (prepared == 1) return error.OneOfTwo;
    return prepared == 2;
}

fn goesWithTheMemory() !void {
    const page = try h.Page.open();
    defer page.close();
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    // A gate of the test's own: no other test's release holds this one off.
    var hold: memory_release.HoldOff = .{};
    const gate: memory_release.Gate = .{ .hold = &hold };
    defer gate.settle();
    loop.memory_gate = gate;
    try page.run("globalThis.inert = document.implementation.createHTMLDocument('');");
    const prepare = "document.createElement('p'); inert.createElement('p');";

    try page.run(prepare);
    try testing.expect(try bothPrepared(page));
    const deadline: give_up.Deadline = .default();
    while (gate.count() == 0) {
        deadline.check("the idle loop's release") catch return error.NeverReleased;
        _ = loop.runOnceBlocking(5);
    }
    try testing.expect(!try bothPrepared(page));

    try page.run(prepare);
    try testing.expect(try bothPrepared(page));
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const event: platform.PlatformEvent = .{ .kind = .memory_pressure, .memory_pressure = .critical };
    platform.adapter.postEvent(html.platform_state.of(realm) orelse return error.NoBrowserPlatform, &event);
    _ = try page.browser.runEventLoopUntilIdle(give_up.hostCall(60_000));
    try testing.expect(!try bothPrepared(page));

    // And made again by the next element of the name.
    try page.run(prepare);
    try testing.expect(try bothPrepared(page));
}

test "node650: every document's prepared elements go when the event loop is idle, and at a critical memory-pressure event" {
    try h.onFreshThread(goesWithTheMemory);
}

/// A gate's source that answers one time and starts nothing: how often the gate was asked.
const Asked = struct {
    times: u32 = 0,

    fn now(context: ?*anyopaque) i64 {
        const self: *Asked = @ptrCast(@alignCast(context.?));
        self.times += 1;
        return 1;
    }

    fn start(_: ?*anyopaque, _: *memory_release.HoldOff) bool {
        return false;
    }
};

fn staysWithoutARelease() !void {
    const page = try h.Page.open();
    defer page.close();
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    // The hold-off after an earlier release is in force: the idle loop asks, and is refused.
    var hold: memory_release.HoldOff = .{};
    hold.not_before_ns.store(std.time.ns_per_hour, .release);
    var asked: Asked = .{};
    loop.memory_gate = .{ .hold = &hold, .source = .{ .context = &asked, .now = Asked.now, .start = Asked.start } };
    try page.run("globalThis.inert = document.implementation.createHTMLDocument('');");
    try page.run("document.createElement('p'); inert.createElement('p');");
    const deadline: give_up.Deadline = .default();
    while (asked.times < 3) {
        deadline.check("the idle loop to ask for a release") catch return error.NeverAsked;
        _ = loop.runOnceBlocking(5);
    }
    try testing.expect(try bothPrepared(page));
}

test "node650: an idle loop whose release is held off lets nothing go: a page that works every second prepares each name once" {
    try h.onFreshThread(staysWithoutARelease);
}
