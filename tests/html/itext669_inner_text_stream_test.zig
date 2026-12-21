//! GitHub #669: innerText streams its rendered text.
//!
//! HTML 3.2.7's rendered text collection makes a list of strings and
//! required line break counts, then folds the counts. The three browsers
//! never keep that list: Blink's ElementInnerTextCollector
//! (core/editing/element_inner_text.cc) appends to a StringBuilder and keeps
//! one pending break count (Result::EmitRequiredLineBreak); Gecko's
//! nsRange::GetInnerTextNoFlush appends to an InnerTextAccumulator with
//! mRequiredLineBreakCount; WebKit's TextIterator emits as it walks, with one
//! pending collapsed space (m_lastTextNodeEndedWithCollapsedSpace). Crane's
//! collection streams the same way: its text goes into the result as the walk
//! reaches it, and only a table's separators - a tab after a cell, a newline
//! after a row, which a later sibling decides and which the browsers read
//! from their layout trees - wait in a short list until they are decided.
//!
//! These tests hold:
//! - a tree with no table materializes no list entry at all
//!   (`inner_text.Stats.tokens`), and a table's entries are its own;
//! - every answer of the cases a stream can get wrong - nested blocks and
//!   tables, each white-space mode, text-transform with a language and
//!   capitalize across inline boxes and hidden text, display: none, display:
//!   contents and visibility, generated content, shadow trees and slots, a
//!   style change and a Text edit between two reads. Each read is also the
//!   cross-check: a Debug build collects the list as well and fails if the
//!   two answers differ.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");

const base_url = "https://itext669.test/page.html";

/// The perf suite's style.html form (tests/perf/workloads/style.html): 16
/// cards of six nested rows, each with a cell and a label holding a
/// required input - 160 elements under the form, no table.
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
        "</style></head><body><form id=\"form\">" ++ form ++ "</form>" ++
        "<table id=\"table\"><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table></body>";
};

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

    fn byId(self: *Page, comptime id: []const u8) !*runtime.Instance {
        return (try interfaces.Document.call_getElementById(self.document(), runtime.DOMString.initInterned(id))) orelse error.NoElement;
    }

    /// `element.innerText`, read natively with its counts, OWNED.
    fn innerText(self: *Page, element: *runtime.Instance, stats: *html.inner_text.Stats) ![]u8 {
        _ = self;
        var text = try html.inner_text.getTextCounting(element, stats);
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

test "innerText of a tree with no table keeps no list of strings and breaks" {
    var p = try Page.open(cards_page);
    defer p.close();
    const form = try p.byId("form");
    // Cold, then warm: neither keeps a list.
    for (0..2) |_| {
        var stats: html.inner_text.Stats = .{};
        const text = try p.innerText(form, &stats);
        defer testing.allocator.free(text);
        try testing.expect(std.mem.startsWith(u8, text, "Cell 0Name 0 \nCell 1Name 1 \n"));
        if (stats.tokens != 0) std.debug.print("innerText of the form kept {d} list entries\n", .{stats.tokens});
        try testing.expectEqual(@as(usize, 0), stats.tokens);
    }
    // A table's separators wait for the cell or row after them: its
    // entries are the table's own, and the answer is the table's.
    var stats: html.inner_text.Stats = .{};
    const text = try p.innerText(try p.byId("table"), &stats);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("a\tb\nc\td", text);
    try testing.expect(stats.tokens > 0 and stats.tokens < 40);
}

/// A page whose #t the cases below fill.
const cases_page = "<!doctype html><head><style>" ++
    ".before::before { content: 'X' } .after::after { content: 'Y' } .table { display: table } .cell { display: table-cell }" ++
    ".row { display: table-row } .itable { display: inline-table }" ++
    "</style></head><body><div id=t></div><div id=h></div></body>";

/// `t.innerHTML = markup` and then `read` (an expression over `t`), checked.
fn expectCase(p: *Page, comptime markup: []const u8, comptime read: []const u8, expected: []const u8) !void {
    try p.expectText("t.removeAttribute('style'); t.innerHTML = `" ++ markup ++ "`; " ++ read, expected);
}

test "nested blocks and tables stream the answers the list gave" {
    var p = try Page.open(cases_page);
    defer p.close();
    try expectCase(&p, "<div>a<div>b</div>c</div><p>d</p>e", "t.innerText", "a\nb\nc\n\nd\n\ne");
    try expectCase(&p, "  a  <span> b </span>  c  <div> d </div>", "t.innerText", "a b c\nd");
    try expectCase(&p, "<div><div><p>a</p></div></div><div><p>b</p></div>", "t.innerText", "a\n\nb");
    // Tables: a tab between cells, a newline between rows, never after
    // the last; text between cells sits where its box does.
    try expectCase(&p, "<table><tr><td>a<td>b<tr><td>c<td>d</table>", "t.innerText", "a\tb\nc\td");
    try expectCase(&p, "<table><tr><td>a<td><td>b</table>", "t.innerText", "a\t\tb");
    try expectCase(&p, "<table><tr><td>a<td><td></table>", "t.innerText", "a\t\t");
    // A Text in a row (no parser puts one there: it fosters it out).
    try expectCase(&p, "x<table><tr><td>a</td><td>c</td></tr></table>y", "t.querySelector('tr').insertBefore(document.createTextNode('b'), t.querySelectorAll('td')[1]); t.innerText", "x\na\tbc\ny");
    // A table in a cell: the inner rows and cells, then the outer cell's tab.
    try expectCase(&p, "<table><tr><td>a<table><tr><td>b<td>c</table><td>d</table>", "t.innerText", "a\nb\tc\n\td");
    try expectCase(&p, "<table><tr><td>a<td>b</table><table><tr><td>c<td>d</table>", "t.innerText", "a\tb\nc\td");
    // Cells and rows by display, and cells with no table around them.
    try expectCase(&p, "<div class=table><span class=row><span class=cell>a</span><span class=cell>b</span></span>\n<span class=row><span class=cell>c</span></span></div>", "t.innerText", "a\tb\nc");
    try expectCase(&p, "<span class=cell>a</span><span class=cell>b</span>c", "t.innerText", "a\tbc");
    try expectCase(&p, "x<div class=itable><span class=row><span class=cell>a</span></span>\n<span class=row><span class=cell>b</span></span></div>y", "t.innerText", "xa\nby");
    // A hidden cell adds no tab of its own; a row display: none hides
    // takes no newline.
    try expectCase(&p, "<table><tr><td>a<td style='visibility:hidden'>h<td>b</table>", "t.innerText", "a\tb");
    try expectCase(&p, "<table><tr><td>a<tr style='display:none'><td>n<tr><td>b</table>", "t.innerText", "a\nb");
    try expectCase(&p, "<table><caption>c</caption><tr><td>a</table>", "t.innerText", "c\na");
    // br and the replaced elements.
    try expectCase(&p, "a<br>b<br><br>c<img alt=i>d<input value=v>e", "t.innerText", "a\nb\n\ncde");
    try expectCase(&p, "<select><option>o1<option>o2</select>z", "t.innerText", "o1\no2\nz");
}

test "each white-space mode streams the answers the list gave" {
    var p = try Page.open(cases_page);
    defer p.close();
    try expectCase(&p, "<div style='white-space:pre'>  a  \n  b  </div>", "t.innerText", "  a  \n  b  ");
    try expectCase(&p, "<div style='white-space:pre-wrap'>  a\tb  </div>", "t.innerText", "  a\tb  ");
    try expectCase(&p, "<div style='white-space:pre-line'>  a  \n  b  </div>", "t.innerText", "a\nb");
    try expectCase(&p, "<div style='white-space:nowrap'>  a  \n  b  </div>", "t.innerText", "a b");
    try expectCase(&p, "<div style='white-space:break-spaces'> a  b </div>", "t.innerText", " a  b ");
    try expectCase(&p, "<div style='white-space-collapse:preserve-spaces'>a\n b</div>", "t.innerText", "a  b");
    try expectCase(&p, "<div style='white-space-collapse:discard'> a \n b </div>", "t.innerText", "ab");
    // Collapsible space across inline boxes and between modes.
    try expectCase(&p, "a <b> b </b> <i> c</i>", "t.innerText", "a b c");
    try expectCase(&p, "a <span style='white-space:pre'> b </span> c", "t.innerText", "a  b  c");
    try expectCase(&p, "<span style='white-space:pre'>a\n</span>\n b", "t.innerText", "a\nb");
}

test "text-transform with a language and capitalize across inline boxes stream the answers the list gave" {
    var p = try Page.open(cases_page);
    defer p.close();
    try expectCase(&p, "<div lang=tr style='text-transform:uppercase'>i</div>", "t.innerText", "\u{130}");
    try expectCase(&p, "<div style='text-transform:uppercase'>stra\u{df}e</div>", "t.innerText", "STRASSE");
    try expectCase(&p, "<div style='text-transform:capitalize'>ab <span>cd</span>ef <b>g</b>h</div>", "t.innerText", "Ab Cdef Gh");
    // Hidden text and an element boundary are no word boundary; a block's
    // break is.
    try expectCase(&p, "<div style='text-transform:capitalize'>a<span style='visibility:hidden'>x</span>b</div>", "t.innerText", "Ab");
    try expectCase(&p, "<div style='text-transform:capitalize'>a<div>b</div>c</div>", "t.innerText", "A\nB\nC");
    try expectCase(&p, "<div style='text-transform:capitalize'>x <span style='text-transform:none'>y</span>z w</div>", "t.innerText", "X yz W");
    // The transform reads the text's language, inherited from its parent.
    try expectCase(&p, "<span lang=tr>i<span style='text-transform:uppercase'>i</span></span>", "t.innerText", "i\u{130}");
    try expectCase(&p, "<div style='text-transform:full-width'>a b</div>", "t.innerText", "\u{ff41} \u{ff42}");
}

test "display none, display contents and visibility stream the answers the list gave" {
    var p = try Page.open(cases_page);
    defer p.close();
    try expectCase(&p, "a<span style='display:none'>b</span>c<div style='visibility:hidden'>d<span style='visibility:visible'>e</span></div>f", "t.innerText", "acef");
    try expectCase(&p, "a <span style='visibility:hidden'>x</span> b", "t.innerText", "a  b");
    try expectCase(&p, "a<div style='display:contents'>b<div>c</div></div>d", "t.innerText", "ab\nc\nd");
    try expectCase(&p, "<p style='display:contents'>a</p><p>b</p>", "t.innerText", "a\n\nb");
    try expectCase(&p, "a<span style='display:none'><div>x</div></span>b", "t.innerText", "ab");
    try expectCase(&p, "<details><summary>s</summary>d</details>z", "t.innerText", "s\nz");
    // The root itself: display none falls back to its text content.
    try p.expectText("t.innerHTML = '<div>a</div>  b'; t.style.display = 'none'; t.innerText", "a  b");
    try p.expectText("t.style.display = 'contents'; t.innerText", "a\nb");
}

test "generated content is no part of innerText" {
    var p = try Page.open(cases_page);
    defer p.close();
    try expectCase(&p, "<div class=before>a<span class=after>b</span></div>", "t.innerText", "ab");
    try expectCase(&p, "<div class='before after'></div>c", "t.innerText", "c");
}

test "shadow trees and slots stream the answers the list gave" {
    var p = try Page.open(cases_page);
    defer p.close();
    // The host's own children, where a slot assigns them: never the
    // shadow tree's text.
    try p.expectText(
        \\const r = h.attachShadow({mode: 'open'});
        \\r.innerHTML = '<p>s</p><slot></slot><p>t</p>';
        \\h.innerHTML = '<span>l1</span> <span>l2</span>';
        \\h.innerText
    , "l1 l2");
    try p.expectText("r.innerHTML = '<p>s</p>'; h.innerText", "");
    try p.expectText("r.innerHTML = '<slot name=x></slot><slot></slot>'; h.innerHTML = '<b slot=x>x</b>y'; h.innerText", "xy");
    try p.expectText("r.innerHTML = '<slot style=\"text-transform:uppercase\"></slot>'; h.innerHTML = 'ab<i>c</i>'; h.innerText", "ABC");
    try p.expectText("r.innerHTML = '<div><slot></slot></div>'; h.innerHTML = 'a'; r.firstChild.innerText", "");
    try p.expectText("r.innerHTML = '<div>in <b>shadow</b></div>'; r.firstChild.innerText", "in shadow");
}

test "a style change between two reads is read by the second" {
    var p = try Page.open(cases_page);
    defer p.close();
    try expectCase(&p, "<div class=a>a</div><span class=b>b</span>", "t.innerText", "a\nb");
    try p.expectText("t.innerText", "a\nb");
    try p.expectText("document.querySelector('.b').className = 'gone'; document.head.insertAdjacentHTML('beforeend', '<style>.gone { display: none }</style>'); t.innerText", "a");
    try p.expectText("document.styleSheets[1].insertRule('.a { text-transform: uppercase; display: inline }'); t.innerText", "A");
    try p.expectText("document.styleSheets[1].deleteRule(0); t.innerText", "a");
    try p.expectText("t.style.whiteSpace = 'pre'; t.firstChild.textContent = ' a '; t.innerText", " a ");
    try p.expectText("t.innerHTML = '<input type=checkbox id=c><span>on</span>'; document.head.insertAdjacentHTML('beforeend', '<style>#c:not(:checked) + span { display: none }</style>'); t.innerText", "");
    try p.expectText("c.checked = true; t.innerText", "on");
    try p.expectText("c.checked = false; t.innerText", "");
}

test "a Text edit between two reads is read by the second" {
    var p = try Page.open(cases_page);
    defer p.close();
    try expectCase(&p, "a <b>b</b> c", "t.innerText", "a b c");
    try p.expectText("t.firstChild.data = 'x  '; t.innerText", "x b c");
    try p.expectText("t.lastChild.appendData(' d'); t.innerText", "x b c d");
    try p.expectText("t.firstChild.splitText(1); t.innerText", "x b c d");
    try p.expectText("t.querySelector('b').firstChild.data = ''; t.innerText", "x c d");
    try p.expectText("t.normalize(); t.firstChild.replaceData(0, 1, 'yy'); t.innerText", "yy c d");
}

test "a transition a cold read starts inside innerText's walk is read by the walk's later reads of that element" {
    // [ruling itext669-2]: the walk's reader finds the animation registry
    // once and reads each element's animation component from it live
    // (effect_stack.readerOn). The first read of #e after its class change
    // resolves it and starts its visibility transition, inside the walk's
    // scope; the Debug build's list walk reads #e again in the same scope,
    // through the reader's pointer read, and checks the component against a
    // fresh lookup. A negative delay puts the transition halfway at its
    // start: visibility interpolates to visible strictly between its ends.
    var p = try Page.open("<!doctype html><head><style>#e { transition: visibility 100s -50s linear } .h { visibility: hidden }</style></head>" ++
        "<body><div id=t><span id=e class=h>x</span>y</div></body>");
    defer p.close();
    try p.expectText("t.innerText", "y");
    try p.expectText(
        \\e.classList.remove('h');
        \\const during = t.innerText;
        \\[during, e.getAnimations().length, getComputedStyle(e).visibility, t.innerText].join('|')
    , "xy|1|visible|xy");
}

test "every kind the ordinary element's fast path leaves to the whole chain answers as before" {
    // [ruling itext669-3]: an element with a table role, a select, option
    // or optgroup, a br, a paragraph, details, a hidden or display: contents
    // box, an element inside a select, SVG text and audio without controls
    // take the whole chain; a replaced element, a float and an absolutely
    // positioned box take the ordinary path (Debug builds check, at each
    // element the ordinary path decides, that the chain would decide the
    // same). The expected text is main
    // eda79415a's answer for this page, read with its release crane.
    var p = try Page.open("<!doctype html><meta charset=\"utf-8\"><body><div id=t>a <span style=\"display:inline-block\"> b </span> <p>c</p>d<br>e <img alt=i> <input value=x> f" ++
        "<select><optgroup label=g><option>o1</option><optgroup><option>o2</option></optgroup></optgroup><option>o3</option><div>w<span>x</span></div></select>" ++
        "g <span style=\"visibility:hidden\">h<b>i</b></span> j<span style=\"display:contents\"> k <div>l</div></span>" ++
        "<table><caption>m</caption><tr><td>n</td><th>o</th></tr></table>p<details><summary>q</summary>r</details><details open><summary>s</summary>t</details>" ++
        "<svg><text>u<tspan>v</tspan></text><g>w</g></svg><audio>x</audio><audio controls>y</audio><canvas>z</canvas><textarea>ta</textarea>" ++
        "<ul><li>l1<li style=\"display:flex\">l2<span style=\"float:left\">f</span></ul><span style=\"position:absolute\">ab</span>end</div></body>");
    defer p.close();
    const expected = "a b\n\nc\n\nd\ne   f\no1\no2\no3\ng  j k\nl\nm\nn\to\np\nq\ns\nt\nuv\nl1\nl2\nf\nab\nend";
    try p.expectText("t.innerText", expected);
    // Warm: every style cached, the same answer.
    try p.expectText("t.innerText", expected);
}
