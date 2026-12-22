//! Lane bst598 (GitHub #598): innerText of an unchanged element reads each
//! style from its element's cache with no reader opened and nothing prepared
//! (dom.style.engine.provenWalk), when the last walk of the same root
//! resolved nothing and everything its style reads read is where it left it.
//! Before, a proven walk (GitHub #669 B1) still opened a reader and prepared
//! to learn that nothing moved: 19,231 instructions for a cell of one word,
//! 799 of them its text.
//!
//! These tests hold that:
//! - repeated reads of an unchanged element prepare nothing (Debug count),
//!   several roots read in turn too, and in a frame;
//! - the inputs a walk's stamp does not carry - whether scripting is
//!   enabled, a frame's container, a closed window - are read by the next
//!   walk. The stamp's own inputs are itext669_walk_proof_test.zig's: its
//!   third read is one of these. Debug builds walk again prepared after
//!   every answer and fail when a style of it does not stand;
//! - a walk that asks for a slot's rendering is proven through its reader;
//! - a tree deeper and a text longer than the buffers the walk begins in
//!   answer as small ones do.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");

const base_url = "https://bst598-walk.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open(source: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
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

    fn expectText(self: *Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        const text = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }

    /// `source` answers `expected` until it is proven, and `after` once
    /// `write` has run.
    fn expectAfter(self: *Page, source: []const u8, expected: []const u8, write: []const u8, after: []const u8) !void {
        for (0..4) |_| try self.expectText(source, expected);
        const context = self.browser.current_context orelse return error.NoContext;
        const text = try context.evaluateScriptToString(write, testing.allocator);
        testing.allocator.free(text);
        try self.expectText(source, after);
    }
};

const Counts = struct {
    unprepared: usize = 0,
    proven: usize = 0,

    /// Debug builds: the walks `document`'s engine answered with nothing
    /// prepared, and the ones it answered through a reader (the check of an
    /// unprepared one is among them).
    fn of(document: *runtime.Instance) !Counts {
        if (builtin.mode != .debug) return .{};
        const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return .{};
        return .{ .unprepared = rare.unprepared_walks, .proven = rare.proven_walks };
    }
};

const markup =
    "<!doctype html><style>.up { text-transform: uppercase } .gone { display: none } @media (scripting: none) { #s { display: none } }</style>" ++
    "<div><p id=a>a <b>b</b></p><p id=b>two  words</p><p id=c class=up>c<span class=gone>d</span></p><p>x<span id=s>s</span></p></div>" ++
    "<div id=host><i slot=n>in</i><u>out</u></div>" ++
    "<script>const $ = (id) => document.getElementById(id);" ++
    "$('host').attachShadow({mode: 'open'}).innerHTML = '<slot name=n></slot>';</script>";

test "bst598: innerText of unchanged elements, read in turn, prepares nothing" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var p = try Page.open(markup);
    defer p.close();
    const source = "['a', 'b', 'c'].map((id) => $(id).innerText).join('|')";
    const expected = "a b|two words|C";
    for (0..3) |_| try p.expectText(source, expected);
    const before = try Counts.of(p.document());
    for (0..4) |_| try p.expectText(source, expected);
    try testing.expectEqual(@as(usize, 12), (try Counts.of(p.document())).unprepared - before.unprepared);
}

test "bst598: a walk's root read by script alone, or inside another's walk, keeps its proof" {
    var p = try Page.open(markup);
    defer p.close();
    for (0..4) |_| try p.expectText("$('a').innerText + getComputedStyle($('a')).display + $('a').firstElementChild.innerText", "a bblockb");
    const before = try Counts.of(p.document());
    try p.expectText("$('a').innerText + getComputedStyle($('a')).display + $('a').firstElementChild.innerText", "a bblockb");
    if (builtin.mode == .debug) try testing.expectEqual(@as(usize, 2), (try Counts.of(p.document())).unprepared - before.unprepared);
    // A root script read alone is no walk's: its first innerText is taken
    // in full, and a later one by proof.
    try p.expectText("getComputedStyle($('b')).display; getComputedStyle($('b')).display; getComputedStyle($('b')).display", "block");
    for (0..3) |_| try p.expectText("$('b').innerText", "two words");
}

test "bst598: a walk that asks for a slot's rendering is proven through a reader" {
    var p = try Page.open(markup);
    defer p.close();
    for (0..3) |_| try p.expectText("$('host').innerText", "in");
    const before = try Counts.of(p.document());
    for (0..4) |_| try p.expectText("$('host').innerText", "in");
    if (builtin.mode == .debug) {
        const after = try Counts.of(p.document());
        try testing.expectEqual(@as(usize, 0), after.unprepared - before.unprepared);
        try testing.expectEqual(@as(usize, 4), after.proven - before.proven);
    }
    try p.expectAfter("$('host').innerText", "in", "$('host').shadowRoot.firstChild.hidden = true; $('host').shadowRoot.firstChild.style.display = 'none'", "");
}

test "bst598: disabled scripting and a write anywhere above are read by the next walk" {
    var p = try Page.open(markup);
    defer p.close();
    const state = dom.document_internals.getInternal(p.document()) orelse return error.NoDocumentState;
    const source = "$('s').parentNode.innerText";
    for (0..4) |_| try p.expectText(source, "xs");
    state.scripting_enabled = false;
    try p.expectText(source, "x");
    for (0..3) |_| try p.expectText(source, "x");
    state.scripting_enabled = true;
    try p.expectText(source, "xs");
    try p.expectAfter("$('c').innerText", "C", "document.documentElement.style.display = 'none'", "cd");
    try p.expectAfter("$('c').innerText", "cd", "document.documentElement.style.display = ''", "C");
    // Removed: not rendered, so the text content.
    try p.expectText("globalThis.kept = $('b'); 0", "0");
    try p.expectAfter("kept.innerText", "two words", "kept.remove()", "two  words");
}

test "bst598: innerText in a frame prepares nothing in its document, and answers a write to its container" {
    var p = try Page.open("<!doctype html><style>.gone { display: none }</style><div id=box><iframe id=f width=300></iframe></div>" ++
        "<script>const $ = (id) => document.getElementById(id); const inner = $('f').contentDocument;" ++
        "inner.body.innerHTML = '<style>@media (min-width: 350px) { #w { display: none } }</style><p id=t>a <span id=w>narrow</span></p>';" ++
        "globalThis.t = inner.getElementById('t');</script>");
    defer p.close();
    const source = "t.innerText";
    for (0..4) |_| try p.expectText(source, "a narrow");
    const frame = (try interfaces.Document.call_getElementById(p.document(), runtime.DOMString.initInterned("f"))) orelse return error.NoFrame;
    const framed = (try interfaces.HTMLIFrameElement.get_contentDocument(frame)) orelse return error.NoFrame;
    const before = try Counts.of(framed);
    for (0..4) |_| try p.expectText(source, "a narrow");
    if (builtin.mode == .debug) try testing.expectEqual(@as(usize, 4), (try Counts.of(framed)).unprepared - before.unprepared);
    try p.expectAfter(source, "a narrow", "$('f').width = 400", "a");
    try p.expectAfter(source, "a", "$('f').width = 300", "a narrow");
    // Its document no longer rendered: the text content.
    try p.expectAfter(source, "a narrow", "$('f').className = 'gone'; t.querySelector('span').textContent = ' x '", "a  x ");
}

test "bst598: a walk deeper than its first buffer and a text longer than it answer as small ones" {
    var p = try Page.open(markup);
    defer p.close();
    // 60 open elements, 4,000 characters of words, breaks and a transform.
    try p.expectText(
        \\var deep = document.body.appendChild(document.createElement('section'));
        \\var at = deep;
        \\for (let i = 0; i < 60; i++) at = at.appendChild(document.createElement('span'));
        \\at.textContent = 'end';
        \\var long = document.body.appendChild(document.createElement('section'));
        \\var words = [];
        \\for (let i = 0; i < 40; i++) {
        \\  const d = long.appendChild(document.createElement('div'));
        \\  d.innerHTML = 'w' + i + '  <b class=up>' + 'x'.repeat(90) + '</b>\u{e9} ';
        \\  words.push('w' + i + ' ' + 'X'.repeat(90) + '\u{e9}');
        \\}
        \\words = words.join('\n'); words.length
    , "3829");
    for (0..5) |_| {
        try p.expectText("deep.innerText", "end");
        try p.expectText("long.innerText === words", "true");
        try p.expectText("$('a').innerText = 'p' + 'q'.repeat(255); $('a').innerText.length", "256");
        try p.expectText("$('a').innerText.length + $('a').innerText.length", "512");
    }
}

test "bst598: reads of more roots than a proof holds are answered in full" {
    var p = try Page.open(markup);
    defer p.close();
    try p.expectText(
        \\var many = [];
        \\for (let i = 0; i < 200; i++) { const e = document.body.appendChild(document.createElement('p')); e.textContent = 'n' + i; many.push(e); }
        \\var all = () => many.map((e) => e.innerText).join('');
        \\var first = all();
        \\[all(), all(), all()].every((t) => t === first) && first.length
    , "690");
}
