//! Lane sel667 (GitHub #667, [rulings sel667-9, sel667-10] R3-7, bst598's
//! (D)): a lone style read - getComputedStyle, no walk, no reader - of an
//! element whose cached style a full read validated under the document's
//! current inputs returns that style without walking its lineage from the
//! root. The document's style engine keeps the last stamp of its inputs a
//! read saw (engine.ProofStamp: the DOM tree version, the style key, the
//! focused element, the handled state changes, the rules epoch, the realm's
//! style serial and its animations - the walk proof's stamp) and a proof
//! epoch that moves whenever the stamp moved; each cached style keeps the
//! epoch under which a full read last validated its lineage. A read whose
//! stamp equals the kept one, of an element stamped with the current epoch,
//! takes its cached style. Debug builds read in full as well and fail on
//! another style. These tests hold:
//! - repeated reads of an unchanged element are proven (Debug count);
//! - each kind of change between two reads - a class on the element and on
//!   an ancestor, an insertion, a rule inserted, a sheet disabled, :focus,
//!   :target, a Web Animation's time, a slot assignment, the window's size,
//!   a style update - gives the answer a full read gives;
//! - an element adopted into another document, and one read after the
//!   document it came from was replaced (its style engine torn down and
//!   another made), answers by its new document's sheets.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");
const runtime = @import("runtime");

const base_url = "https://sel667-proof.test/page.html";

/// The media query list gives the document's style engine its Rare state.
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

    fn provenReads(self: *Page) !usize {
        const engine = dom.style.engine.engineOf(self.document()) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return error.NoRareState;
        return if (builtin.mode == .debug) rare.proven_reads else 0;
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

    /// Three reads: the first may resolve, the second validates and stamps,
    /// the third is proven.
    fn prove(self: *Page) !void {
        try self.run("probe(); probe(); probe()");
    }

    /// After `change`: the next read answers `expected`, and so does a read
    /// no proof can serve (an attribute moved the DOM tree version first).
    fn expectAfter(self: *Page, change: []const u8, expected: []const u8) !void {
        try self.prove();
        try self.run(change);
        try self.expectText("probe()", expected);
        try self.expectText("document.documentElement.dataset.n = (+(document.documentElement.dataset.n || 0) + 1); probe()", expected);
    }
};

const page_markup = "<!doctype html><head><style>" ++
    "div .c { color: rgb(1, 1, 1) } .on .c { color: rgb(2, 2, 2) } p:first-child .c { margin-left: 1px }" ++
    ".c:focus { outline-color: rgb(4, 4, 4) } .c:target { padding-top: 5px } @media (max-width: 500px) { .c { padding-left: 7px } }" ++
    "</style>" ++ rare_state ++ "<script>" ++
    "window.probe = () => { const s = getComputedStyle(c); return [s.color, s.marginLeft, s.outlineColor, s.paddingTop, s.paddingLeft, s.opacity].join('|'); };" ++
    "</script></head><body><div id=t><p><span class=c id=c tabindex=0>c</span></p></div></body>";

const plain = "rgb(1, 1, 1)|1px|rgb(1, 1, 1)|0px|0px|1";

test "repeated reads of an unchanged element are proven, and answer as a full read" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.expectText("probe()", plain);
    const before = try p.provenReads();
    try p.run("for (let i = 0; i < 10; i++) probe();");
    try p.expectText("probe()", plain);
    if (builtin.mode == .debug) {
        const proven = (try p.provenReads()) - before;
        if (proven < 20) std.debug.print("proven reads: {d}\n", .{proven});
        // Ten probes of six properties, each a read: all but the first
        // few proven.
        try testing.expect(proven >= 20);
    }
}

test "a class on the element or an ancestor, an insertion, a rule or a disabled sheet between two reads is read by the second" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.expectAfter("t.classList.add('on')", "rgb(2, 2, 2)|1px|rgb(2, 2, 2)|0px|0px|1");
    try p.expectAfter("t.classList.remove('on')", plain);
    try p.expectAfter("c.classList.remove('c')", "rgb(0, 0, 0)|0px|rgb(0, 0, 0)|0px|0px|1");
    try p.expectAfter("c.classList.add('c')", plain);
    try p.expectAfter("t.prepend(document.createElement('p'))", "rgb(1, 1, 1)|0px|rgb(1, 1, 1)|0px|0px|1");
    try p.expectAfter("t.firstElementChild.remove()", plain);
    try p.expectAfter("document.styleSheets[0].insertRule('#c { color: rgb(6, 6, 6) }', document.styleSheets[0].cssRules.length)", "rgb(6, 6, 6)|1px|rgb(6, 6, 6)|0px|0px|1");
    try p.expectAfter("document.styleSheets[0].disabled = true", "rgb(0, 0, 0)|0px|rgb(0, 0, 0)|0px|0px|1");
    try p.expectAfter("document.styleSheets[0].disabled = false", "rgb(6, 6, 6)|1px|rgb(6, 6, 6)|0px|0px|1");
}

test "focus, :target, a Web Animation's time, a slot assignment or a style update between two reads is read by the second" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.expectAfter("c.focus()", "rgb(1, 1, 1)|1px|rgb(4, 4, 4)|0px|0px|1");
    try p.expectAfter("c.blur()", plain);
    // A fragment gives its element the focus, where that can have it (GitHub #1019).
    try p.expectAfter("location.hash = '#c'", "rgb(1, 1, 1)|1px|rgb(4, 4, 4)|5px|0px|1");
    try p.expectAfter("location.hash = '#none'; c.blur()", plain);
    try p.run("window.anim = c.animate([{ opacity: 0 }, { opacity: 1 }], 1000); anim.pause(); anim.currentTime = 250;");
    try p.expectAfter("anim.currentTime = 750", "rgb(1, 1, 1)|1px|rgb(1, 1, 1)|0px|0px|0.75");
    try p.expectAfter("anim.cancel()", plain);
    // A slot assignment: the light child inherits from the slot it is in.
    try p.run(
        \\const host = t.appendChild(document.createElement('div'));
        \\host.attachShadow({ mode: 'open' }).innerHTML = '<div style="color: rgb(7, 0, 0)"><slot name=a></slot></div><div style="color: rgb(0, 7, 0)"><slot name=b></slot></div>';
        \\window.kid = host.appendChild(document.createElement('b'));
        \\kid.slot = 'a';
        \\window.probe = () => getComputedStyle(kid).color;
    );
    try p.expectAfter("kid.slot = 'b'", "rgb(0, 7, 0)");
    try p.expectAfter("kid.slot = 'a'", "rgb(7, 0, 0)");
    // A style update in between (the rendering update's step 16).
    try p.prove();
    try p.run("document.querySelector('style').textContent += ' b { color: rgb(8, 8, 8) !important }'");
    _ = try p.browser.runEventLoopBlocking(20);
    try p.expectText("probe()", "rgb(8, 8, 8)");
}

test "the window's size between two reads is read by the second" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.prove();
    const tab = p.browser.hostTraversableId() orelse return error.NoTab;
    try browser_mod.viewport.setWindowBounds(p.browser.scope, tab, .{ .width = 400, .height = 400 });
    try p.expectText("probe()", "rgb(1, 1, 1)|1px|rgb(1, 1, 1)|0px|7px|1");
    try p.prove();
    try browser_mod.viewport.setWindowBounds(p.browser.scope, tab, .{ .width = 1024, .height = 768 });
    try p.expectText("probe()", plain);
}

test "an element adopted into another document, or read after the document it came from was replaced, answers by its new document's sheets" {
    var p = try Page.open(page_markup);
    defer p.close();
    try p.run(
        \\window.frame = document.body.appendChild(document.createElement('iframe'));
        \\const fd = frame.contentDocument;
        \\fd.head.innerHTML = '<style>.m { color: rgb(9, 0, 0) }</style>';
        \\window.moved = fd.body.appendChild(fd.createElement('span'));
        \\moved.className = 'm c';
        \\window.inFrame = () => frame.contentWindow.getComputedStyle(moved).color;
    );
    try p.expectText("inFrame(); inFrame(); inFrame()", "rgb(9, 0, 0)");
    // Adopted into the top document, under #t: its sheets now (`div .c`).
    try p.run("t.appendChild(moved); window.probe = () => getComputedStyle(moved).color;");
    try p.expectText("probe()", "rgb(1, 1, 1)");
    try p.prove();
    try p.expectText("probe()", "rgb(1, 1, 1)");
    // Another element read in the frame, then the frame's document replaced
    // (its style engine torn down, a new document made) while the element
    // lives in the top document.
    try p.run(
        \\const fd2 = frame.contentDocument;
        \\window.second = fd2.body.appendChild(fd2.createElement('i'));
        \\second.className = 'm';
        \\frame.contentWindow.getComputedStyle(second).color;
        \\frame.contentWindow.getComputedStyle(second).color;
        \\t.appendChild(second);
        \\frame.srcdoc = '<style>.m { color: rgb(0, 0, 9) }</style><i class=m>n</i>';
    );
    _ = try p.browser.runEventLoopBlocking(50);
    try p.run("window.probe = () => getComputedStyle(second).color;");
    try p.expectText("probe()", "rgb(0, 0, 0)");
    try p.prove();
    try p.expectText("probe()", "rgb(0, 0, 0)");
    try p.expectAfter("second.className = 'c'", "rgb(1, 1, 1)");
}

test "with the proof's table full, a node removed and re-inserted or adopted never matches its old entry" {
    var p = try Page.open(page_markup);
    defer p.close();
    // 100 elements read until proven: more than the table's 64, so entries
    // are replaced while the test's elements are in it.
    try p.run(
        \\const box = document.body.appendChild(document.createElement('div'));
        \\box.innerHTML = '<style>.red > i { color: rgb(9, 0, 0) } .blue > i { color: rgb(0, 0, 9) }</style><section class=red></section><section class=blue></section>';
        \\window.red = box.children[1]; window.blue = box.children[2];
        \\window.items = [];
        \\for (let i = 0; i < 100; i++) items.push(red.appendChild(document.createElement('i')));
        \\window.readAll = () => items.map((e) => getComputedStyle(e).color).join(',');
        \\readAll(); readAll(); readAll();
        \\window.probe = () => getComputedStyle(items[39]).color;
    );
    try p.expectText("probe(); probe(); probe()", "rgb(9, 0, 0)");
    // Removed and re-inserted under another parent: its old entry must not
    // answer (the removal and the insertion move the DOM tree version).
    try p.expectText("blue.appendChild(items[39]); probe()", "rgb(0, 0, 9)");
    try p.expectText("readAll(); probe(); probe()", "rgb(0, 0, 9)");
    // Removed and re-inserted in the same place: the same answer, read in
    // full.
    try p.expectText("const e = items[39]; const parent = e.parentNode; e.remove(); parent.appendChild(e); probe()", "rgb(0, 0, 9)");
    // Adopted into a frame's document and back, the table full each time.
    try p.run(
        \\window.frame = document.body.appendChild(document.createElement('iframe'));
        \\const fd = frame.contentDocument;
        \\fd.head.innerHTML = '<style>i { color: rgb(0, 9, 0) }</style>';
        \\window.fitems = [];
        \\for (let i = 0; i < 100; i++) fitems.push(fd.body.appendChild(fd.createElement('b')));
        \\const fread = () => fitems.map((e) => frame.contentWindow.getComputedStyle(e).color).join(',');
        \\fread(); fread(); fread();
        \\fd.body.appendChild(items[39]);
        \\window.fprobe = () => frame.contentWindow.getComputedStyle(items[39]).color;
    );
    try p.expectText("fprobe(); fprobe(); fprobe()", "rgb(0, 9, 0)");
    try p.expectText("red.appendChild(items[39]); readAll(); probe(); probe()", "rgb(9, 0, 0)");
}

test "the proven-reads counter is compiled out of every build but Debug" {
    const Counter = @FieldType(dom.style.engine.StyleEngine.Rare, "proven_reads");
    try testing.expect(Counter == (if (builtin.mode == .debug) usize else void));
    if (builtin.mode != .debug) try testing.expectEqual(@as(usize, 0), @sizeOf(Counter));
}
