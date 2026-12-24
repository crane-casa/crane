//! Lane bst598 (GitHub #598): a script's style read - getComputedStyle, the
//! computed Typed OM map - of an element whose cached style an earlier read
//! validated is answered before the read prepares anything, when every input
//! a prepared read would find is where that read left it
//! (dom.style.engine.provenRead). Before, a proven read (lane sel667's
//! ReadProof) still asked whether anything moved by preparing: 2,524
//! instructions of the 3,256 a kept declaration's read cost.
//!
//! The inputs are read where they live - the document's state, its Browser's
//! counters, the platform's answers - so no writer reports to the style
//! engine. These tests hold that:
//! - repeated reads of an unchanged element in a top-level document prepare
//!   nothing (Debug count), for the declaration, a kept one and the map;
//! - each input the walk's stamp does not carry - the quirks mode, whether
//!   scripting is enabled, the sandboxing flag - and a closed window answer
//!   by their new value at the next read. The stamp's own inputs are a table
//!   in sel667_read_stamp_moves_test.zig, the platform's in
//!   bst598_media_values_test.zig: both run through this path, and Debug
//!   builds read in full after every answer it gives and compare.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");

const base_url = "https://bst598-unprepared.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open(source: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(source, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: *Page) void {
        self.browser.deinit();
    }

    fn document(self: *Page) *runtime.Instance {
        return self.browser.current_context.?.document_instance.?;
    }

    fn state(self: *Page) !*dom.document_state.InternalState {
        return dom.document_internals.getInternal(self.document()) orelse error.NoDocumentState;
    }

    /// The style reads the document's engine answered with nothing prepared.
    fn unprepared(self: *Page) !usize {
        if (builtin.mode != .debug) return 0;
        const engine = dom.style.engine.engineOf(self.document()) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return 0;
        return rare.unprepared_reads;
    }

    fn expectText(self: *Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        const text = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }

    /// `source`, read until it is proven and then `count` times more: how
    /// many of those were answered with nothing prepared.
    fn answered(self: *Page, source: []const u8, expected: []const u8, count: usize) !usize {
        for (0..3) |_| try self.expectText(source, expected);
        const before = try self.unprepared();
        for (0..count) |_| try self.expectText(source, expected);
        return try self.unprepared() - before;
    }
};

const markup =
    "<!doctype html><style>div .c { color: rgb(1, 1, 1) } .ON { color: rgb(2, 2, 2) } @media (scripting: none) { #s { color: rgb(3, 3, 3) } }</style>" ++
    "<div><p><span class=c id=c></span><span class=on id=q></span><span id=s></span></p></div>" ++
    "<script>const $ = (id) => document.getElementById(id); var kept = getComputedStyle($('c')); var map = $('c').computedStyleMap();</script>";

test "bst598: a read of an unchanged element in a top-level document prepares nothing" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var p = try Page.open(markup);
    defer p.close();
    const color = "rgb(1, 1, 1)";
    try testing.expectEqual(@as(usize, 8), try p.answered("getComputedStyle($('c')).color", color, 8));
    try testing.expectEqual(@as(usize, 8), try p.answered("kept.getPropertyValue('color')", color, 8));
    try testing.expectEqual(@as(usize, 8), try p.answered("String(map.get('color'))", color, 8));
}

test "bst598: a document has a read proof, 1,952 bytes, only once script read an unchanged element's style twice" {
    var p = try Page.open("<!doctype html><style>b { color: rgb(1, 1, 1) }</style><b id=b></b><script>const $ = (id) => document.getElementById(id); matchMedia('all').onchange = () => {};</script>");
    defer p.close();
    const engine = dom.style.engine.engineOf(p.document()) orelse return error.NoStyleEngine;
    const read = "getComputedStyle($('b')).color";
    try testing.expect(engine.rare.?.read_proof == null);
    try p.expectText(read, "rgb(1, 1, 1)");
    try testing.expect(engine.rare.?.read_proof == null);
    try p.expectText(read, "rgb(1, 1, 1)");
    try testing.expect(engine.rare.?.read_proof != null);
    try testing.expectEqual(@as(usize, 1952), @sizeOf(dom.style.engine.ReadProof));
}

test "bst598: a script's reads of a hundred elements in turn prepare nothing for the sixteen it goes on reading" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var p = try Page.open(markup);
    defer p.close();
    try p.expectText(
        \\var items = [];
        \\for (let i = 0; i < 100; i++) items.push($('c').parentNode.appendChild(document.createElement('i')));
        \\var readAll = (list) => list.map((e) => getComputedStyle(e).display).join('').length;
        \\readAll(items); readAll(items); readAll(items);
    , "600");
    const some = "readAll(items.slice(20, 36))";
    for (0..3) |_| try p.expectText(some, "96");
    const before = try p.unprepared();
    try p.expectText(some, "96");
    try testing.expectEqual(@as(usize, 16), try p.unprepared() - before);
}

test "bst598: the sixteen elements that a script goes on reading prepare nothing wherever they lie in memory" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var p = try Page.open(markup);
    defer p.close();
    try p.expectText(
        \\var all = document.body.appendChild(document.createElement('div')), items = [];
        \\for (let i = 0; i < 2000; i++) items.push(all.appendChild(document.createElement('i')));
        \\all.id = 'all'; items.length
    , "2000");
    // Sixteen that the table of GitHub #902 had in one of its sets of four, by their addresses: each drove another out, and
    // was read in full at every turn.
    const all = (try interfaces.Document.call_getElementById(p.document(), runtime.DOMString.initInterned("all"))) orelse return error.NoElement;
    var chosen: std.ArrayList(u8) = .empty;
    defer chosen.deinit(testing.allocator);
    var set: ?u64 = null;
    var count: usize = 0;
    var index: usize = 0;
    var node = dom.instance_bridge.getNodeBase(all).?.firstChild();
    while (node) |item| : (node = item.next_sibling) {
        const of = (((@as(u64, @intFromPtr(item)) >> 4) *% 0x9E37_79B9_7F4A_7C15) >> 32) % 16;
        if (count < 16 and of == set orelse of) {
            set = of;
            count += 1;
            try chosen.print(testing.allocator, "{s}{d}", .{ if (count == 1) "" else ",", index });
        }
        index += 1;
    }
    try testing.expectEqual(@as(usize, 16), count);
    const read = try std.fmt.allocPrint(testing.allocator, "[{s}].map((i) => getComputedStyle(items[i]).display).join('').length", .{chosen.items});
    defer testing.allocator.free(read);
    try testing.expectEqual(@as(usize, 16), try p.answered(read, "96", 1));
}

test "bst598: an element another document has answered nothing for is read in full: adopted, removed, in no document" {
    var p = try Page.open(markup);
    defer p.close();
    _ = try p.answered("getComputedStyle($('c')).color", "rgb(1, 1, 1)", 2);
    try p.expectText("var e = $('c'); var at = e.parentNode; e.remove(); getComputedStyle(e).color", "");
    try p.expectText("at.append(e); getComputedStyle(e).color", "rgb(1, 1, 1)");
    _ = try p.answered("getComputedStyle(e).color", "rgb(1, 1, 1)", 2);
    try p.expectText("document.implementation.createHTMLDocument('').body.append(e); getComputedStyle(e).color", "");
    try p.expectText("document.body.append(e); getComputedStyle(e).color", "rgb(0, 0, 0)");
}

test "bst598: the quirks mode, disabled scripting and the sandboxed scripts flag are read by the next read" {
    var p = try Page.open(markup);
    defer p.close();
    const state = try p.state();
    const q = "getComputedStyle($('q')).color";
    _ = try p.answered(q, "rgb(0, 0, 0)", 2);
    // Written where document.open() and the initial about:blank write it,
    // past document_internals.setMode: class selectors match without case.
    state.mode = .quirks;
    try p.expectText(q, "rgb(2, 2, 2)");
    _ = try p.answered(q, "rgb(2, 2, 2)", 2);
    state.mode = .no_quirks;
    try p.expectText(q, "rgb(0, 0, 0)");
    const s = "getComputedStyle($('s')).color";
    _ = try p.answered(s, "rgb(0, 0, 0)", 2);
    state.scripting_enabled = false;
    try p.expectText(s, "rgb(3, 3, 3)");
    _ = try p.answered(s, "rgb(3, 3, 3)", 2);
    state.scripting_enabled = true;
    try p.expectText(s, "rgb(0, 0, 0)");
    _ = try p.answered(s, "rgb(0, 0, 0)", 2);
    state.active_sandboxing_flags.scripts = true;
    try p.expectText(s, "rgb(3, 3, 3)");
    state.active_sandboxing_flags.scripts = false;
    try p.expectText(s, "rgb(0, 0, 0)");
}

test "bst598: an element whose document outlives its window and its tab is read in full, and has no style" {
    var p = try Page.open(markup);
    defer p.close();
    try p.expectText("globalThis.w = open('about:blank'); w.document.body.style.color = 'rgb(4, 4, 4)'; globalThis.read = () => getComputedStyle(w.document.body).color; read()", "rgb(4, 4, 4)");
    for (0..6) |_| try p.expectText("read()", "rgb(4, 4, 4)");
    const popup, const tab = popup: {
        const navigables = dom.browser_state.existingNavigablesIn(p.browser.scope) orelse return error.NoNavigables;
        const main = p.browser.hostTraversableId() orelse return error.NoTab;
        for (navigables.live.items) |context| {
            if (context.parent != null or context.id == main) continue;
            const document: *runtime.Instance = @ptrCast(@alignCast(context.active_document orelse return error.NoDocument));
            // Held here so that its end can be read.
            break :popup .{ document, (context.tabScope() orelse return error.NoTab).retain() };
        }
        return error.NoPopup;
    };
    defer tab.release();
    // Held by count alone, as native code holds a node: nothing script
    // reaches keeps the popup's realm, and its document stays.
    const body = (try interfaces.Document.get_body(popup)) orelse return error.NoBody;
    var held: dom.node_holds.RefHold = .{};
    held.set(body);
    defer held.release();
    const generation = runtime.SlabAllocator.generationOf(popup);
    if (builtin.mode == .debug) {
        const rare = dom.style.engine.engineOf(popup).?.rare orelse return error.NoRareState;
        try testing.expect(rare.unprepared_reads > 0);
        try testing.expect(rare.read_proof.?.environment.?.tab == tab);
    }
    // Closed, its document still in its tab: no view, no style.
    try p.expectText("w.close(); 0", "0");
    _ = try p.browser.runEventLoopBlocking(50);
    try p.expectText("w.closed + '|' + read()", "true|");
    try p.expectText("delete globalThis.read && delete globalThis.w", "true");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("tab.closed")) {
        if (tab.closed) break;
        try p.expectText("TestUtils.gc(); TestUtils.gc(); 0", "0");
        _ = try p.browser.runEventLoopBlocking(20);
    }
    // The tab's slots - the animations the proof names among them - are
    // freed, and poisoned; the document, its style engine and its proof live.
    try testing.expect(tab.closed);
    try testing.expectEqual(generation, runtime.SlabAllocator.generationOf(popup));
    try testing.expect(dom.instance_bridge.getNodeBase(body).?.is_connected);
    try testing.expect(try dom.style.scriptStyle(body, null) == null);
    try testing.expect(try dom.style.isBeingRendered(body) == false);
}
