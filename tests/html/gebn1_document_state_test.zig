//! Lane gebn1 (GitHub #595, #551): a Document keeps its state by value in its
//! own generated State block (document_state.Registry, a runtime.OwnState),
//! as an Element does, so reading it is reading a field of the Document. It
//! was a runtime.InstanceRegistry - a hash table keyed by the Document's
//! address - and every read a lookup: about 95 instructions, three in each
//! `document.getElementsByName(name)` and its `.length` and `[i]`, one in each
//! `getElementById` (Linux, branch-stack attribution).
//!
//! The first test checks where the state is - inside the Document's State
//! block - which only the change makes true. The others pin the lifetime the
//! table gave: a reader after a Document's teardown reads no state, and a
//! Document made later at the same address reads a state of its own, made
//! fresh with its block - never the one before it.
const std = @import("std");
const h = @import("refcount_holders_helpers.zig");
const testing = h.testing;
const runtime = h.runtime;
const engine = h.engine;
const dom = h.dom;
const interfaces = @import("interfaces");
const onFreshThread = h.onFreshThread;

/// The platform object `source` evaluates to (keep it in a global).
fn objectOf(page: h.Page, source: []const u8) !*runtime.Instance {
    const held = try page.browser.evaluateScript(source);
    defer held.release();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    return engine.convertToPlatformObject(realm, held.borrow()) orelse error.NotAPlatformObject;
}

/// Whether `internal` lies inside `document`'s own State block.
fn insideStateBlock(document: *runtime.Instance, internal: *const anyopaque) bool {
    const start = @intFromPtr(document.state);
    const at = @intFromPtr(internal);
    return at >= start and at < start + @sizeOf(interfaces.Document.State);
}

fn stateInsideTheDocument() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.made = document.implementation.createHTMLDocument('made');
        \\globalThis.parsed = new DOMParser().parseFromString('<p>a</p>', 'text/html');
        \\globalThis.xml = document.implementation.createDocument(null, 'root', null);
        \\globalThis.own = document;
        \\0;
    );
    inline for (.{ "made", "parsed", "xml", "own" }) |name| {
        const document = try objectOf(page, "globalThis." ++ name);
        const internal = dom.document_internals.getInternal(document) orelse return error.NoDocumentState;
        if (!insideStateBlock(document, internal)) {
            std.debug.print("the Document `{s}` keeps its state outside its State block\n", .{name});
            return error.StateNotInDocument;
        }
    }
}

test "a Document's state is kept in the Document's own State block: the page's, createHTMLDocument's, DOMParser's and createDocument's" {
    try onFreshThread(stateInsideTheDocument);
}

fn readersAfterTeardownAndAReusedAddress() !void {
    const page = try h.Page.open();
    defer page.close();
    // A quirks-mode Document (no doctype), its state set apart from a
    // no-quirks one's (`mode`).
    try page.run("globalThis.q = new DOMParser().parseFromString('<p>x', 'text/html'); if (q.compatMode !== 'BackCompat') throw new Error(q.compatMode); 0");
    const old = try objectOf(page, "globalThis.q");
    const old_generation = runtime.SlabAllocator.generationOf(old);
    const state = dom.document_internals.getInternal(old) orelse return error.NoDocumentState;
    try testing.expectEqual(dom.document_state.Mode.quirks, state.mode);
    // Dropped and collected: its teardown runs, and its slot is freed.
    try page.run("globalThis.q = null; 0");
    for (0..3) |_| try page.collect();
    const after = runtime.SlabAllocator.generationOf(old);
    try testing.expect(after != old_generation);
    // A reader after the teardown reads no state: none while the slot is
    // free, and never the quirks state if something took the slot already.
    if (after == runtime.SlabAllocator.dead_generation) {
        try testing.expect(dom.document_internals.getInternal(old) == null);
    } else if (dom.document_internals.getInternal(old)) |other| {
        try testing.expect(other.mode != .quirks);
    }
    // Documents made after it, until one takes its address: that one's
    // state is its own, made with its block - no-quirks, never the quirks
    // state of the Document before it.
    try page.run("globalThis.made = []; 0");
    var reused = false;
    for (0..400) |i| {
        var buf: [96]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buf, "made.push(document.implementation.createHTMLDocument('d{d}')); 0", .{i}));
        const made = try objectOf(page, "made[made.length - 1]");
        if (made != old) continue;
        reused = true;
        try testing.expect(runtime.SlabAllocator.generationOf(made) != old_generation);
        const fresh = dom.document_internals.getInternal(made) orelse return error.NoDocumentState;
        try testing.expectEqual(dom.document_state.Mode.no_quirks, fresh.mode);
        try page.run("if (made[made.length - 1].compatMode !== 'CSS1Compat') throw new Error('a reused address read the old mode'); 0");
        break;
    }
    if (!reused) std.debug.print("no Document took the freed address in 400: the reuse half was not exercised\n", .{});
}

test "a reader after a Document's teardown reads no state, and a Document made at its address later reads a fresh one" {
    try onFreshThread(readersAfterTeardownAndAReusedAddress);
}
