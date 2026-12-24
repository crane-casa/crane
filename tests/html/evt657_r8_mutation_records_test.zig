//! What a mutation record is made of, and what its delivery takes (GitHub
//! #662).
//!
//! A delivered record took three heap blocks of its own - its state, its
//! holds, its attribute's name - and five more round it: the observer's
//! queue, its set of pending targets, the notify step's list and its
//! generations, the old value's bytes. A block costs its allocator about 900
//! instructions over its life. A record is one object now: its names and its
//! value are counted references on the records the attribute itself names,
//! its nodes are held in place, and the notify step allocates nothing for the
//! few observers a page has.
//!
//! - The count: observed changes, each delivered before the next, ask for no
//!   block that the same changes do not ask for with nobody observing. A block
//!   now and then for many (a span of the heap's, a chunk of the wrappers'
//!   records) is none of a record's: blocks are counted by their size, and one
//!   that belonged to a record would be asked for at every delivery.
//! - What a record says stays, whatever becomes of the attribute, its value
//!   and its element after it: names known and unknown to the engine, a
//!   namespace, an empty and a missing old value, a text's old data.
//! - What it holds stays: a node nothing else names comes back from a
//!   delivered record with the page's own property on it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const Browser = @import("browser").Browser;
const AgentThreadOnly = @import("agent_thread_failures.zig").AgentThreadOnly;
const h = @import("refcount_holders_helpers.zig");

/// `source`'s completion value in the page, as a string, checked.
fn expectAnswer(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    const Reports = struct {
        fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
            std.debug.print("reported: {s}\n", .{info.message});
        }
    };
    const got = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = Reports.report });
    defer testing.allocator.free(got);
    testing.expectEqualStrings(expected, got) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

// ----------------------------------------------------------------------------
// The count
// ----------------------------------------------------------------------------

/// An allocator that counts, by their sizes, the blocks it is asked for.
const Sizes = struct {
    parent: std.mem.Allocator,
    counts: Counts = @splat(0),

    /// The last place is for every larger one.
    const Counts = [4097]i32;

    fn allocator(self: *Sizes) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const self: *Sizes = @ptrCast(@alignCast(ctx));
        self.counts[@min(len, self.counts.len - 1)] += 1;
        return self.parent.rawAlloc(len, alignment, ret);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) bool {
        const self: *Sizes = @ptrCast(@alignCast(ctx));
        return self.parent.rawResize(memory, alignment, new_len, ret);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) ?[*]u8 {
        const self: *Sizes = @ptrCast(@alignCast(ctx));
        return self.parent.rawRemap(memory, alignment, new_len, ret);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const self: *Sizes = @ptrCast(@alignCast(ctx));
        self.parent.rawFree(memory, alignment, ret);
    }
};

const Counted = struct {
    sizes: *Sizes,
    browser: *Browser,

    /// The blocks that the Browser's general memory was asked for on this
    /// thread while `source` ran, its microtask checkpoint included.
    fn blocks(self: Counted, source: []const u8) !Sizes.Counts {
        const page = self.browser.current_context orelse return error.NoPage;
        self.sizes.counts = @splat(0);
        try page.runScript(source);
        return self.sizes.counts;
    }

    /// The blocks of 200 more changes: a long run less a short one, each run
    /// once before so that what a first one makes is made.
    fn ofTwoHundred(self: Counted, long: []const u8, short: []const u8) !Sizes.Counts {
        _ = try self.blocks(long);
        _ = try self.blocks(short);
        var more = try self.blocks(long);
        for (&more, try self.blocks(short)) |*count, fewer| count.* -= fewer;
        return more;
    }
};

fn deliveriesAllocateNothing() !void {
    var debug: @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init;
    defer testing.expect(debug.deinit() == .ok) catch @panic("leak");
    var sizes: Sizes = .{ .parent = debug.allocator() };
    var memory: AgentThreadOnly = .init(sizes.allocator(), debug.allocator());
    const browser = try Browser.init(memory.allocator(), .{ .snapshot_path = "", .general_memory = .host });
    defer browser.deinit();
    try browser.navigateWithOptions("https://evt657.test/page.html", .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body><p id=target></p></body>", .{ .base_url = "https://evt657.test/page.html" });
    _ = try browser.runEventLoopBlocking(10);
    try page.runScript(
        \\globalThis.target = document.getElementById('target');
        \\globalThis.text = target.appendChild(document.createTextNode('zero'));
        \\globalThis.child = document.createElement('i');
        \\globalThis.steps = {
        \\  name: (i) => target.setAttribute('title', i & 1 ? 'one' : 'two'),
        \\  page: (i) => target.setAttribute('data-n', i & 1 ? 'one' : 'two'),
        \\  data: (i) => { text.data = i & 1 ? 'one' : 'two'; },
        \\  tree: (i) => { i & 1 ? child.remove() : target.appendChild(child); },
        \\};
        \\globalThis.delivered = 0;
        \\// `n` changes, and each delivered before the next.
        \\globalThis.heard = (n, step, options) => {
        \\  let i = 0;
        \\  const observer = new MutationObserver((records) => {
        \\    delivered += records.length;
        \\    if (++i < n) step(i); else observer.disconnect();
        \\  });
        \\  observer.observe(target, options);
        \\  step(0);
        \\};
        \\globalThis.unheard = (n, step) => { for (let i = 0; i < n; i++) step(i); };
    );
    const counted: Counted = .{ .sizes = &sizes, .browser = browser };
    // A change that an observer hears is the generic member's, whose arguments take a block; the binding's direct writer, which
    // makes the change nobody hears, takes none (GitHub #653). The two are compared as the generic member makes them.
    const generic = dom.node_steps.overrideDirectForTest(false);
    defer generic.restore();
    var wrong: usize = 0;
    inline for (.{
        .{ "an attribute", "steps.name", "{ attributes: true }" },
        .{ "an attribute and its old value", "steps.name", "{ attributes: true, attributeOldValue: true }" },
        .{ "an attribute of the page's and its old value", "steps.page", "{ attributes: true, attributeOldValue: true }" },
        .{ "a text's data", "steps.data", "{ characterData: true, subtree: true }" },
        .{ "a child", "steps.tree", "{ childList: true }" },
    }) |case| {
        const alone = try counted.ofTwoHundred("unheard(300, " ++ case[1] ++ ")", "unheard(100, " ++ case[1] ++ ")");
        const observed = try counted.ofTwoHundred("heard(300, " ++ case[1] ++ ", " ++ case[2] ++ ")", "heard(100, " ++ case[1] ++ ", " ++ case[2] ++ ")");
        // A block of a record's, of its name's or of its delivery's is asked for 200 times more; what many share, seldom,
        // whether a collection came before either run or not.
        for (observed, alone, 0..) |heard, unheard, size| if (heard - unheard >= 100) {
            std.debug.print("200 deliveries of {s} ask for {d} blocks of {d} bytes, the changes alone for {d}\n", .{ case[0], heard, size, unheard });
            wrong += 1;
        };
    }
    const realm = browser.getRealm() orelse return error.NoRealm;
    try expectAnswer(realm, "String(delivered)", "4000");
    if (wrong != 0) return error.DeliveriesAllocate;
}

test "evt657 r8: a mutation record and its delivery allocate nothing of their own" {
    try h.onFreshThread(deliveriesAllocateNothing);
}

// ----------------------------------------------------------------------------
// What a record says
// ----------------------------------------------------------------------------

const describe =
    \\globalThis.describe = (record) => [
    \\  record.type,
    \\  record.attributeName, record.attributeNamespace && record.attributeNamespace.split('/').pop(),
    \\  record.oldValue === null ? null : `"${record.oldValue}"`,
    \\  [...record.addedNodes].map((node) => node.nodeName).join('+') || '-',
    \\  [...record.removedNodes].map((node) => node.nodeName).join('+') || '-',
    \\  record.previousSibling && record.previousSibling.nodeName,
    \\  record.nextSibling && record.nextSibling.nodeName,
    \\].join(' ').trimEnd();
    \\0;
;

fn recordsKeepTheirNames() !void {
    const page = try h.Page.open();
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    try page.run(describe);
    // Everything a record names goes before it is read: the values are
    // replaced, the attributes removed, the element dropped.
    try page.run(
        \\{
        \\  const xlink = 'http://www.w3.org/1999/xlink';
        \\  const element = document.createElement('p');
        \\  const observer = new MutationObserver(() => {});
        \\  observer.observe(element, { attributes: true, attributeOldValue: true });
        \\  element.setAttribute('title', 'first');
        \\  element.setAttribute('title', 'second');
        \\  element.removeAttribute('title');
        \\  element.setAttribute('title', '');
        \\  element.setAttribute('title', 'last');
        \\  element.setAttribute('data-only-here', 'v1');
        \\  element.removeAttribute('data-only-here');
        \\  element.setAttributeNS(xlink, 'xlink:href', '#a');
        \\  element.setAttributeNS(xlink, 'x:only-here', '#b');
        \\  element.removeAttributeNS(xlink, 'href');
        \\  element.removeAttributeNS(xlink, 'only-here');
        \\  element.removeAttribute('title');
        \\  globalThis.taken = observer.takeRecords();
        \\}
        \\0;
    );
    try page.collect();
    // Other names and values since, in the places of the old ones.
    try page.run("{ const other = document.createElement('q'); for (let i = 0; i < 200; i++) other.setAttribute('data-other-' + i, 'other ' + i); } 0;");
    try expectAnswer(realm, "taken.map(describe).join('\\n')",
        \\attributes title   - -
        \\attributes title  "first" - -
        \\attributes title  "second" - -
        \\attributes title   - -
        \\attributes title  "" - -
        \\attributes data-only-here   - -
        \\attributes data-only-here  "v1" - -
        \\attributes href xlink  - -
        \\attributes only-here xlink  - -
        \\attributes href xlink "#a" - -
        \\attributes only-here xlink "#b" - -
        \\attributes title  "last" - -
    );
    // With no attributeOldValue the old value is null, not missing data.
    try page.run(
        \\{
        \\  const element = document.createElement('p');
        \\  const text = element.appendChild(document.createTextNode('zero'));
        \\  const quiet = new MutationObserver(() => {}), all = new MutationObserver(() => {});
        \\  quiet.observe(element, { attributes: true, characterData: true, subtree: true });
        \\  all.observe(element, { attributes: true, attributeOldValue: true, characterData: true, characterDataOldValue: true, subtree: true });
        \\  element.id = 'one'; element.id = 'two'; text.data = 'first'; text.data = ''; text.data = 'last';
        \\  globalThis.quietly = quiet.takeRecords(); globalThis.fully = all.takeRecords();
        \\  text.data = 'gone'; element.removeAttribute('id');
        \\}
        \\0;
    );
    try page.collect();
    try expectAnswer(realm, "quietly.map((record) => String(record.oldValue)).join()", "null,null,null,null,null");
    try expectAnswer(realm, "fully.map((record) => record.type + ':' + record.oldValue).join()", "attributes:null,attributes:one,characterData:zero,characterData:first,characterData:");
    try page.run("taken = quietly = fully = null; 0;");
    try page.collect();
}

test "evt657 r8: a mutation record's names and old value outlive the attribute, its value and its element" {
    try h.onFreshThread(recordsKeepTheirNames);
}

fn recordsKeepTheirNodes() !void {
    const page = try h.Page.open();
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    try page.run(describe);
    try page.run(
        \\{
        \\  const list = document.createElement('ul');
        \\  list.innerHTML = '<a></a><b></b><u></u>';
        \\  const observer = new MutationObserver(() => {});
        \\  observer.observe(list, { childList: true });
        \\  const one = document.createElement('i');
        \\  one.page = 'one';
        \\  list.insertBefore(one, list.childNodes[1]);
        \\  one.remove();
        \\  const many = document.createDocumentFragment();
        \\  for (const name of ['h1', 'h2', 'h3', 'h4', 'h5']) many.append(document.createElement(name));
        \\  many.firstChild.page = 'many';
        \\  list.append(many);
        \\  list.replaceChildren('text', document.createElement('s'));
        \\  list.textContent = '';
        \\  globalThis.taken = observer.takeRecords();
        \\}
        \\0;
    );
    try page.collect();
    try expectAnswer(realm, "taken.map(describe).join('\\n')",
        \\childList    I - A B
        \\childList    - I A B
        \\childList    H1+H2+H3+H4+H5 - U
        \\childList    #text+S A+B+U+H1+H2+H3+H4+H5
        \\childList    - #text+S
    );
    try expectAnswer(realm,
        \\const [inserted, removed, appended, replaced] = taken;
        \\[inserted.addedNodes[0].page, inserted.addedNodes[0] === removed.removedNodes[0], appended.addedNodes[0].page,
        \\ replaced.removedNodes[3] === appended.addedNodes[0], inserted.addedNodes === inserted.addedNodes, inserted.target === replaced.target,
        \\ inserted.addedNodes.length + inserted.removedNodes.length].join(' ')
    , "one true many true true true 1");
    try page.run("taken = null; 0;");
    try page.collect();
}

test "evt657 r8: a mutation record's nodes come back in order, with their wrappers, from one node or from many" {
    try h.onFreshThread(recordsKeepTheirNodes);
}

// ----------------------------------------------------------------------------
// What a waiting record holds
// ----------------------------------------------------------------------------

/// The page lets go of the target, of the node it took out and of the
/// observer inside the script that made the change, and collects there: until
/// that script ends the record waits, and only it names them.
fn waitingRecordKeepsItsNodes() !void {
    const page = try h.Page.open();
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    try page.run(
        \\globalThis.answers = [];
        \\const change = () => {
        \\  const host = document.createElement('div');
        \\  const child = host.appendChild(document.createElement('span'));
        \\  host.page = 'host'; child.page = 'child';
        \\  new MutationObserver((records) => {
        \\    for (const record of records) answers.push(record.target.page, record.removedNodes[0].page, record.target.childNodes.length);
        \\  }).observe(host, { childList: true });
        \\  child.remove();
        \\};
        \\change();
        \\TestUtils.gc(); TestUtils.gc();
        \\answers.push('waited');
        \\0;
    );
    try expectAnswer(realm, "answers.join(' ')", "waited host child 0");
}

test "evt657 r8: a record that waits keeps its target and its removed node, with the page's properties on them" {
    try h.onFreshThread(waitingRecordKeepsItsNodes);
}
