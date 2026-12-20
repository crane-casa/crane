//! GitHub #655: innerText over a tree whose styles are all cached.
//!
//! The rendered-text collection (HTML 3.2.7) reads the computed style of
//! every element it visits, through one TreeStyleReader
//! (dom.style.engine.TreeStyleReader). With nothing changed since the last
//! read, every one of those reads is answered by the element's cached style:
//! a browser reads it by pointer from the box its one style flush made
//! (Blink's element_inner_text.cc reads LayoutText::Style() after
//! UpdateStyleAndLayoutForNode; Gecko's Range::GetInnerTextNoFlush reads
//! frames after FlushPendingNotifications; WebKit's TextIterator reads
//! renderers after updateLayoutIgnorePendingStylesheets). These tests hold:
//! - a warm read takes the reader's pointer read for every element whose
//!   parent the reader read (`reader_fast_reads`, Debug builds; each such
//!   answer is checked against the full resolution there);
//! - innerText follows the per-element states a form's rules read -
//!   :invalid, :valid, :checked, :placeholder-shown, :focus-within, :has()
//!   of them, :autofill (never matched: Crane fills no form) - before and
//!   after each state flips, read warm and cold.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");

const base_url = "https://style2.test/page.html";

/// The media query list gives the document's style engine its Rare state,
/// where the debug counters live.
const rare_state = "<script>window.mql = matchMedia('all');</script>";

/// The perf suite's style.html form (tests/perf/workloads/style.html): 16
/// cards of six nested rows, each with a cell and a label holding a
/// required input - 160 elements under the form.
const cards_page = blk: {
    @setEvalBranchQuota(200_000);
    var form: []const u8 = "";
    for (0..16) |i| {
        const n = std.fmt.comptimePrint("{d}", .{i});
        var card: []const u8 = "<div class=\"card\" id=\"c" ++ n ++ "\">";
        for (0..6) |_| card = card ++ "<div class=\"row\">";
        card = card ++ "<span class=\"cell\" id=\"f" ++ n ++ "\">Cell " ++ n ++ "</span>";
        card = card ++ "<label>Name " ++ n ++ " <input class=\"field\" id=\"i" ++ n ++ "\" required value=\"v" ++ n ++ "\"></label>";
        for (0..6) |_| card = card ++ "</div>";
        form = form ++ card ++ "</div>";
    }
    break :blk "<!doctype html><head><style>" ++
        ".card { color: rgb(20, 30, 40); margin: 2px; } .card .row { padding: 1px; } .card .cell { font-weight: bold; }" ++
        ".field { border: 1px solid rgb(200, 200, 200); } input:invalid { outline: 1px solid red; }" ++
        "</style>" ++ rare_state ++ "</head><body><form id=\"form\">" ++ form ++ "</form></body>";
};

/// A form whose rendered text depends on its controls' states.
const states_page = "<!doctype html><head><style>" ++
    ".err, .on, .ph, .fw, .af { display: none } .ok { visibility: hidden }" ++
    "input:invalid + .err { display: inline } input:valid ~ .ok { visibility: visible }" ++
    "form:has(input:invalid) .summary { display: none }" ++
    "input:checked + .on { display: inline } input:placeholder-shown + .ph { display: inline }" ++
    "fieldset:focus-within .fw { display: block } input:autofill + .af { display: inline }" ++
    "</style>" ++ rare_state ++ "</head><body><form id=f>" ++
    "<p><input id=nm required><span class=err>Name required</span> <span class=ok>Name ok</span></p>" ++
    "<p class=summary>All good</p>" ++
    "<p><input type=checkbox id=cb><span class=on>Checked</span></p>" ++
    "<p><input id=ph placeholder=x><span class=ph>Empty</span></p>" ++
    "<p><input id=auto autocomplete=email><span class=af>Filled</span></p>" ++
    "<fieldset><input id=fi><div class=fw>Focused</div></fieldset>" ++
    "</form><button id=out>out</button></body>";

const Page = struct {
    browser: *Browser,

    fn open(comptime markup: []const u8) !Page {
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

    fn byId(self: *Page, comptime id: []const u8) !*runtime.Instance {
        return (try interfaces.Document.call_getElementById(self.document(), runtime.DOMString.initInterned(id))) orelse error.NoElement;
    }

    /// `element.innerText`, read natively, OWNED.
    fn innerText(self: *Page, element: *runtime.Instance) ![]u8 {
        _ = self;
        var text = try html.inner_text.getText(element);
        defer text.deinit(element.ctx.allocator);
        return testing.allocator.dupe(u8, text.asSlice());
    }

    /// Run `source` and return its completion value as a string, OWNED.
    fn eval(self: *Page, source: []const u8) ![]u8 {
        const context = self.browser.current_context orelse return error.NoContext;
        return context.evaluateScriptToString(source, testing.allocator);
    }

    fn expectText(self: *Page, source: []const u8, expected: []const u8) !void {
        const text = try self.eval(source);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }
};

test "a warm innerText answers every element below its root from the reader's pointer read" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var p = try Page.open(cards_page);
    defer p.close();
    const form = try p.byId("form");
    // Cold: the first read resolves every style.
    const cold = try p.innerText(form);
    defer testing.allocator.free(cold);
    const rare = try p.rare();
    const fast_before = rare.reader_fast_reads;
    const reads_before = rare.style_reads;
    // Warm: nothing changed, so every style is cached, and each element's
    // flat parent is the one the reader read just before it (tree order).
    const warm = try p.innerText(form);
    defer testing.allocator.free(warm);
    try testing.expectEqualStrings(cold, warm);
    const fast = rare.reader_fast_reads - fast_before;
    const reads = rare.style_reads - reads_before;
    // 160 elements below the form: 16 cards, 96 rows, 16 cells, 16 labels,
    // 16 inputs. The form itself, the reader's first read, walks its
    // lineage from the root.
    if (fast < 160) std.debug.print("warm innerText: {d} of {d} style reads took the reader's pointer read\n", .{ fast, reads });
    try testing.expect(fast >= 160);
    try testing.expect(reads - fast <= 4);
}

test "innerText follows the form states its rules read, before and after each flips" {
    var p = try Page.open(states_page);
    defer p.close();
    // Which messages the form's rendered text holds, by their first letters:
    // R(equired), O(k), A(ll good), C(hecked), E(mpty), F(ocused), I (autofIlled).
    try p.expectText(
        \\globalThis.shown = () => { const t = f.innerText; return [['Name required', 'R'], ['Name ok', 'O'], ['All good', 'A'], ['Checked', 'C'], ['Empty', 'E'], ['Focused', 'F'], ['Filled', 'I']].filter(([s]) => t.includes(s)).map(([, k]) => k).join(''); };
        \\'ready'
    , "ready");
    // Twice each: the cold read resolves, the warm one reads the cache.
    try p.expectText("shown()", "RE");
    try p.expectText("shown()", "RE");
    // :invalid -> :valid, and the :has() above it.
    try p.expectText("nm.value = 'x'; shown()", "OAE");
    try p.expectText("shown()", "OAE");
    // :checked.
    try p.expectText("cb.checked = true; shown()", "OACE");
    // :placeholder-shown.
    try p.expectText("ph.value = 'y'; shown()", "OAC");
    // :focus-within, and back.
    try p.expectText("fi.focus(); shown()", "OACF");
    try p.expectText("shown()", "OACF");
    try p.expectText("out.focus(); shown()", "OAC");
    // :invalid again: the cleared required field.
    try p.expectText("nm.value = ''; shown()", "RC");
    try p.expectText("shown()", "RC");
    // :autofill never matches: nothing fills a form here.
    try p.expectText("auto.value = 'a@b.c'; shown()", "RC");
}

test "innerText of a card read cold, and again after its siblings' and its form's reads, is the same text" {
    var p = try Page.open(cards_page);
    defer p.close();
    // One reader per innerText call; inside the form's call each card's
    // elements are read after the card before them, so each read starts at
    // an entry the reader holds and drops the deeper ones.
    try p.expectText(
        \\const cold = c4.innerText, before = c3.innerText, all = form.innerText, warm = c4.innerText;
        \\document.getElementById('i4').value = '';
        \\const changed = c4.innerText, again = form.innerText;
        \\[cold.length > 0, cold === warm, all.includes(cold), before !== cold, changed === cold, again === all].join('|')
    , "true|true|true|true|true|true");
}
