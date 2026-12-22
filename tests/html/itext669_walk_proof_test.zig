//! GitHub #669 B1: a walk's proof that its subtree's cached styles hold
//! (a root of dom.style.engine.ReadProof; [ruling itext669-4]).
//!
//! A walk of an element's subtree whose every style read came from a cache
//! that held leaves a proof on the document's style engine: the stamp of
//! every input those checks read (the DOM tree version, the style key, the
//! focused element, the handled state changes, the realm's style serial
//! and its animations). The next walk of the same root that finds the same
//! stamp reads each style by pointer, as Blink reads its layout objects'
//! styles once its document is clean. These tests hold:
//! - a third read of an unchanged form is proven, and answers as the
//!   others did; so is a select's, whose drop-down children inherit from
//!   its ::picker(select) (the bug-finding run of getter.html, ae3c56e60);
//! - each kind of change between two reads - a class, an attribute above
//!   the root (lang, dir, inert), a Text, :focus, :hover from the pointer,
//!   :checked, validity, an inserted rule, adoptedStyleSheets, a media
//!   feature the host emulates, the window's size (a media query and a
//!   container query), a shadow root attached, a modal dialog, a Web
//!   Animation, a font face added - gives the answer an unproven walk
//!   gives. Debug builds also validate every proven read in full and fail
//!   naming the check a stale cache fails;
//! - a proof ends with its document: a navigation's next document starts
//!   with none, and a removed iframe's document takes its own.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");

const base_url = "https://itext669-proof.test/page.html";

/// The media query list gives the document's style engine its Rare state,
/// where the proof and the debug counters live.
const rare_state = "<script>window.mql = matchMedia('all');</script>";

const Page = struct {
    browser: *Browser,

    fn open(markup: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(markup, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: *Page) void {
        self.browser.deinit();
    }

    fn document(self: *Page) *runtime.Instance {
        return self.browser.current_context.?.document_instance.?;
    }

    fn rare(self: *Page) !*dom.style.engine.StyleEngine.Rare {
        const engine = dom.style.engine.engineOf(self.document()) orelse return error.NoStyleEngine;
        return engine.rare orelse error.NoRareState;
    }

    fn eval(self: *Page, source: []const u8) ![]u8 {
        const context = self.browser.current_context orelse return error.NoContext;
        return context.evaluateScriptToString(source, testing.allocator);
    }

    fn expectText(self: *Page, source: []const u8, expected: []const u8) !void {
        const text = try self.eval(source);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }

    fn run(self: *Page, source: []const u8) !void {
        const text = try self.eval(source);
        testing.allocator.free(text);
    }

    /// Reads `t.innerText` three times: the first may resolve, the second
    /// makes the proof, the third takes it (the first test counts it).
    fn prove(self: *Page) !void {
        try self.run("t.innerText; t.innerText; t.innerText");
    }

    /// After `change`: the next read (proven, if the proof still held)
    /// answers `expected`, and so does a walk no proof can serve (an
    /// attribute moved the DOM tree version first).
    fn expectAfter(self: *Page, change: []const u8, expected: []const u8) !void {
        try self.prove();
        try self.run(change);
        try self.expectText("t.innerText", expected);
        try self.expectText("document.documentElement.dataset.n = (+(document.documentElement.dataset.n || 0) + 1); t.innerText", expected);
    }
};

const page_markup = "<!doctype html><head><style>" ++
    ".gone { display: none } .up { text-transform: uppercase } #f:focus-within .ff { display: none }" ++
    "#hv:hover + .hh { display: none } #cb:checked + .cc { display: none } #req:invalid + .ii { display: none }" ++
    "@media (prefers-color-scheme: dark) { .dark { display: none } } @media (max-width: 500px) { .narrow { display: none } }" ++
    ".box { container-type: inline-size } @container (max-width: 300px) { .cq { display: none } }" ++
    "</style>" ++ rare_state ++ "</head><body><div id=anc><div id=t></div></div><button id=out>out</button></body>";

test "a third read of an unchanged tree takes the walk's proof and answers as the others" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.run("t.innerHTML = '<div>a <span>b</span></div><p>c</p>'");
    const made = if (builtin.mode == .debug) (try p.rare()).proofs_made else 0;
    try p.expectText("[t.innerText, t.innerText, t.innerText].join('|')", "a b\n\nc|a b\n\nc|a b\n\nc");
    if (builtin.mode == .debug) {
        const rare = try p.rare();
        try testing.expect(rare.proofs_made > made);
        try testing.expect(rare.proven_walks >= 1);
    }
}

test "a drop-down select's children, which inherit from its picker, are read by a proven walk as by the others" {
    var p = try Page.open(page_markup);
    defer p.close();
    // getter.html's selects (main's answers): a drop-down's options and
    // optgroups inherit from its ::picker(select), a list box's from the
    // select itself, and a select button from the select (HTML 15.5.16).
    const cases = [_]struct { markup: []const u8, expected: []const u8 }{
        .{ .markup = "<select><option>abc</option><option>def</option></select>", .expected = "abc\\ndef" },
        .{ .markup = "<select size=2><option>abc</option><option>def</option></select>", .expected = "abc\\ndef" },
        .{ .markup = "<select><optgroup><option>abc</option></optgroup></select>", .expected = "abc" },
    };
    for (cases) |case| {
        const set = try std.fmt.allocPrint(testing.allocator, "t.innerHTML = '{s}'", .{case.markup});
        defer testing.allocator.free(set);
        try p.run(set);
        const proven = if (builtin.mode == .debug) (try p.rare()).proven_walks else 0;
        const reads = try std.fmt.allocPrint(testing.allocator, "[t.firstChild.innerText, t.firstChild.innerText, t.firstChild.innerText].join('|') == '{s}|{s}|{s}'", .{ case.expected, case.expected, case.expected });
        defer testing.allocator.free(reads);
        try p.expectText(reads, "true");
        if (builtin.mode == .debug) try testing.expect((try p.rare()).proven_walks > proven);
    }
    // A select button inherits from the select, its options from the
    // picker: the proven read answers as a walk no proof can serve.
    try p.run("t.innerHTML = '<select><button>b</button><option>o</option></select>'");
    const first = try p.eval("t.firstChild.innerText");
    defer testing.allocator.free(first);
    try p.expectText("t.firstChild.innerText; t.firstChild.innerText", first);
    try p.expectText("document.documentElement.dataset.s = 1; t.firstChild.innerText", first);
}

test "a change of a class, an attribute above the root or a Text between two reads is read by the second" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.run("t.innerHTML = '<div id=a>a</div><div id=i class=up>i</div><span id=x>x</span>'");
    try p.expectAfter("a.className = 'gone'", "I\nx");
    try p.expectAfter("anc.lang = 'tr'", "\u{130}\nx");
    try p.expectAfter("anc.dir = 'rtl'", "\u{130}\nx");
    try p.expectAfter("anc.inert = true", "\u{130}\nx");
    try p.expectAfter("x.firstChild.data = 'y'", "\u{130}\ny");
}

test "a state change between two reads is read by the second: focus, hover, checked, validity" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.run("t.innerHTML = '<div id=f><input id=in><span class=ff>F</span></div><span id=hv>h</span><span class=hh>H</span>" ++
        "<input type=checkbox id=cb><span class=cc>C</span><input id=req required><span class=ii>I</span>'");
    try p.expectAfter("0", "F\nhHC");
    try p.expectAfter("document.getElementById('in').focus()", "hHC");
    try p.expectAfter("out.focus()", "F\nhHC");
    try p.expectAfter("cb.checked = true", "F\nhH");
    try p.expectAfter("req.value = 'x'", "F\nhHI");
    // :hover from the pointer's own state (the host's input path).
    try p.prove();
    var pointer = html.user_input.Pointer{};
    const hv = (try interfaces.Document.call_getElementById(p.document(), runtime.DOMString.initInterned("hv"))) orelse return error.NoElement;
    html.user_input.pointerMove(&pointer, hv, .{});
    try p.expectText("t.innerText", "F\nhI");
    try p.expectText("document.documentElement.dataset.h = 1; t.innerText", "F\nhI");
}

test "a sheet, adoptedStyleSheets, a host media feature, the window's size or a container's between two reads is read by the second" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.run("t.innerHTML = '<span class=r>r</span><span class=dark>d</span><span class=narrow>n</span><div class=box><span class=cq>q</span></div>'");
    try p.expectAfter("document.styleSheets[0].insertRule('.r { display: none }')", "dn\nq");
    try p.expectAfter("const s = new CSSStyleSheet(); s.replaceSync('.r { display: inline } .dark { text-transform: uppercase }'); document.adoptedStyleSheets = [s]", "rDn\nq");
    try p.expectAfter("document.adoptedStyleSheets = []", "dn\nq");
    // The host's emulated media (CDP Emulation.setEmulatedMedia's path).
    try p.prove();
    const tab = p.browser.hostTraversableId() orelse return error.NoTab;
    const navigables = dom.browser_state.existingNavigablesIn(p.browser.scope) orelse return error.NoNavigables;
    const top = navigables.byId(tab) orelse return error.NoTab;
    top.host_overrides.setMedia(1, .{ .color_scheme = .dark });
    try p.expectText("t.innerText", "n\nq");
    try p.expectText("document.documentElement.dataset.m = 1; t.innerText", "n\nq");
    top.host_overrides.setMedia(1, null);
    try p.expectText("t.innerText", "dn\nq");
    // The window's size: a media query, and a container query on a box
    // as wide as the window.
    try p.prove();
    try browser_mod.viewport.setWindowBounds(p.browser.scope, tab, .{ .width = 280, .height = 400 });
    const narrow = try p.eval("t.innerText");
    defer testing.allocator.free(narrow);
    try p.expectText("document.documentElement.dataset.w = 1; t.innerText", narrow);
    try browser_mod.viewport.setWindowBounds(p.browser.scope, tab, .{ .width = 1024, .height = 768 });
    const wide = try p.eval("t.innerText");
    defer testing.allocator.free(wide);
    try p.expectText("document.documentElement.dataset.w = 2; t.innerText", wide);
}

test "a shadow root, a modal dialog, a Web Animation or a font face between two reads is read by the second" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.run("t.innerHTML = '<div id=host><span>l</span></div><dialog id=dlg>m</dialog><span id=an>v</span>'");
    try p.expectAfter("host.attachShadow({mode: 'open'}).innerHTML = '<b>s</b>'", "v");
    try p.expectAfter("dlg.showModal()", "m\nv");
    try p.expectAfter("dlg.close()", "v");
    // A Web Animation: whatever its effect reads at once, the proven
    // walk's answer is the unproven walk's.
    try p.prove();
    try p.run("globalThis.a = an.animate([{visibility: 'hidden'}, {visibility: 'hidden'}], {duration: 100000})");
    const animated = try p.eval("t.innerText");
    defer testing.allocator.free(animated);
    try p.expectText("document.documentElement.dataset.a = 1; t.innerText", animated);
    try p.expectAfter("a.cancel()", "v");
    // innerText reads no value a font decides; adding a face moves the
    // fonts' state only, and the answer stays.
    try p.expectAfter("document.fonts.add(new FontFace('itext669', 'local(itext669)'))", "v");
}

test "a proof ends with its document: a navigation's document and a removed iframe's take none of it" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.run("t.innerHTML = '<div>a</div>'");
    try p.prove();
    // A navigation's next document starts with no proof.
    const context = p.browser.current_context.?;
    try context.loadHTML(page_markup, .{ .base_url = base_url });
    if (builtin.mode == .debug) {
        const rare = try p.rare();
        try testing.expectEqual(@as(usize, 0), rare.proven_walks);
        try testing.expect(rare.read_proof == null);
    }
    try p.run("t.innerHTML = '<div>b</div>'");
    try p.expectText("[t.innerText, t.innerText, t.innerText].join('|')", "b|b|b");
    // An iframe's document proves its own walks; removing the iframe takes
    // its document and its proof, and the page's reads are as before.
    try p.expectText("const g = document.createElement('iframe'); document.body.appendChild(g); g.contentDocument.body.innerHTML = '<p id=q>x</p>';" ++
        "const q = g.contentDocument.getElementById('q'); const read = [q.innerText, q.innerText, q.innerText].join('|'); g.remove(); read", "x|x|x");
    try p.expectAfter("0", "b");
}
