//! Lane sel667 (GitHub #667, [ruling sel667-1] B2): style rule collection.
//! - Bucket coverage (Blink's RuleData::ComputeEntirelyCoveredByBucketing,
//!   WebKit's RuleData::matchBasedOnRuleHash): a rule whose subject compound
//!   its bucket key proves is taken without matching that compound. Never
//!   where the key does not prove it: a class or ID in a quirks-mode
//!   document (every ID and class rule is a candidate there, matched ASCII
//!   case-insensitively), a type selector against an element whose local
//!   name has upper case (an HTML element made by createElementNS('...xhtml',
//!   'DIV'), an element in another namespace named 'FOO'), a namespace other
//!   than the one the sheet declares.
//! - The :heading bucket (WebKit's RuleSet heading bucket): a rule whose
//!   subject compound requires :heading is collected only for an HTML h1-h6.
//! Every answer is checked through getComputedStyle; Debug builds also
//! count the candidates coverage took (the engine's Rare `covered_rules`),
//! which must be above zero on a page built for it (lesson testing-a-fast-
//! reject-that-only-skips-work-needs-a-test-that-it-engaged).
const std = @import("std");
const builtin = @import("builtin");
const browser_mod = @import("browser");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// A page of `html` (no doctype: a quirks-mode document).
fn openWith(html: []const u8) !helpers.Page {
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(html, .{ .base_url = "about:blank" });
    return .{ .browser = browser };
}

const colors =
    \\const color = (e) => getComputedStyle(e).color;
    \\const expect = (e, want, what) => { const got = color(e); if (got !== want) throw new Error(what + ': ' + got + ', want ' + want); };
    \\const red = 'rgb(200, 0, 0)', plain = 'rgb(0, 0, 0)';
;

fn quirksClassesAndIds() !void {
    const page = try openWith("<html><body></body></html>");
    defer page.close();
    try page.run(colors ++
        \\if (document.compatMode !== 'BackCompat') throw new Error('not quirks: ' + document.compatMode);
        \\document.head.innerHTML = '<style>.Foo { color: rgb(200, 0, 0) } #Bar { color: rgb(200, 0, 0) } .lower { color: rgb(200, 0, 0) }</style>';
        \\document.body.innerHTML = '<span class="foo">a</span><span id="bar">b</span><span class="LOWER">c</span><span class="other">d</span>';
        \\const [a, b, c, d] = document.body.children;
        \\expect(a, red, 'quirks .Foo against class foo');
        \\expect(b, red, 'quirks #Bar against id bar');
        \\expect(c, red, 'quirks .lower against class LOWER');
        \\expect(d, plain, 'quirks .Foo against class other');
        \\a.className = 'other';
        \\expect(a, plain, 'quirks: the class changed');
    );
}

test "in quirks mode a class or ID rule matches whatever the case, and a class change follows" {
    try helpers.onFreshThread(quirksClassesAndIds);
}

fn standardsClassesAndIds() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(colors ++
        \\document.head.innerHTML = '<style>.Foo { color: rgb(200, 0, 0) } #Bar { color: rgb(200, 0, 0) } .x { color: rgb(200, 0, 0) } * { background-color: rgb(1, 2, 3) }</style>';
        \\document.body.innerHTML = '<span class="foo">a</span><span id="bar">b</span><span class="Foo">c</span><span id="Bar">d</span><span class="y x">e</span>';
        \\const [a, b, c, d, e] = document.body.children;
        \\expect(a, plain, '.Foo against class foo');
        \\expect(b, plain, '#Bar against id bar');
        \\expect(c, red, '.Foo against class Foo');
        \\expect(d, red, '#Bar against id Bar');
        \\expect(e, red, '.x against class "y x"');
        \\if (getComputedStyle(a).backgroundColor !== 'rgb(1, 2, 3)') throw new Error('* did not match');
        \\e.className = 'y';
        \\expect(e, plain, 'the class changed between two reads');
        \\e.className = 'x';
        \\expect(e, red, 'the class came back');
    );
}

test "in no-quirks mode class and ID rules match case-sensitively, and a class change follows" {
    try helpers.onFreshThread(standardsClassesAndIds);
}

fn typeSelectorsAndCase() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(colors ++
        \\document.head.innerHTML = '<style>foo { color: rgb(200, 0, 0) } div { color: rgb(200, 0, 0) } foreignObject { color: rgb(200, 0, 0) } circle { color: rgb(200, 0, 0) }</style>';
        \\const make = (ns, name) => document.body.appendChild(document.createElementNS(ns, name));
        \\expect(make('urn:x-sel667', 'foo'), red, 'foo against urn:x foo');
        \\expect(make('urn:x-sel667', 'FOO'), plain, 'foo against urn:x FOO');
        \\expect(make('http://www.w3.org/1999/xhtml', 'div'), red, 'div against an HTML div');
        \\expect(make('http://www.w3.org/1999/xhtml', 'DIV'), plain, 'div against an HTML element named DIV');
        \\const svg = make('http://www.w3.org/2000/svg', 'svg');
        \\const fo = svg.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'foreignObject'));
        \\expect(fo, red, 'foreignObject against an SVG foreignObject');
        \\const circle = svg.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'circle'));
        \\expect(circle, red, 'circle against an SVG circle');
    );
}

test "a type selector matches by the element's name and its case, in any namespace" {
    try helpers.onFreshThread(typeSelectorsAndCase);
}

fn lowercaseSelectorAgainstCamelCase() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(colors ++
        \\document.head.innerHTML = '<style>foreignobject { color: rgb(200, 0, 0) }</style>';
        \\const svg = document.body.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'svg'));
        \\const fo = svg.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'foreignObject'));
        \\expect(fo, plain, 'foreignobject against an SVG foreignObject');
    );
}

test "a lowercase type selector does not match an SVG element whose name has upper case" {
    try helpers.onFreshThread(lowercaseSelectorAgainstCamelCase);
}

fn namespacesInSheets() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(colors ++
        \\document.head.innerHTML = '<style>@namespace url(http://www.w3.org/1999/xhtml); @namespace svg url(http://www.w3.org/2000/svg); @namespace x url(urn:x-sel667); div { color: rgb(200, 0, 0) } * { background-color: rgb(1, 2, 3) } svg|circle { color: rgb(200, 0, 0) } x|p { color: rgb(200, 0, 0) } .k { color: rgb(200, 0, 0) }</style>';
        \\const make = (parent, ns, name, cls) => { const e = parent.appendChild(document.createElementNS(ns, name)); if (cls) e.setAttribute('class', cls); return e; };
        \\const html = 'http://www.w3.org/1999/xhtml', svgns = 'http://www.w3.org/2000/svg';
        \\expect(make(document.body, html, 'div'), red, 'default namespace div against an HTML div');
        \\const xdiv = make(document.body, 'urn:x-sel667', 'div');
        \\expect(xdiv, plain, 'default namespace div against urn:x div');
        \\if (getComputedStyle(xdiv).backgroundColor === 'rgb(1, 2, 3)') throw new Error('default-namespace * matched an urn:x element');
        \\const svg = make(document.body, svgns, 'svg');
        \\expect(make(svg, svgns, 'circle'), red, 'svg|circle against an SVG circle');
        \\expect(make(document.body, html, 'circle'), plain, 'svg|circle against an HTML circle');
        \\expect(make(document.body, 'urn:x-sel667', 'p'), red, 'x|p against urn:x p');
        \\expect(make(document.body, html, 'p'), plain, 'x|p against an HTML p');
        \\expect(make(document.body, html, 'span', 'k'), red, 'default namespace .k against an HTML span');
        \\expect(make(svg, svgns, 'g', 'k'), plain, 'default namespace .k against an SVG g');
    );
}

test "a sheet's namespaces decide which elements its rules match" {
    try helpers.onFreshThread(namespacesInSheets);
}

fn headingRules() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(colors ++
        \\document.head.innerHTML = '<style>:heading { color: rgb(200, 0, 0) } :heading(2) { background-color: rgb(1, 2, 3) }</style>';
        \\document.body.innerHTML = '<h1>a</h1><h2>b</h2><div>c</div><p>d</p>';
        \\const [h1, h2, div, p] = document.body.children;
        \\expect(h1, red, ':heading against h1');
        \\expect(h2, red, ':heading against h2');
        \\expect(div, plain, ':heading against div');
        \\if (getComputedStyle(h2).backgroundColor !== 'rgb(1, 2, 3)') throw new Error(':heading(2) did not match h2');
        \\if (getComputedStyle(h1).backgroundColor === 'rgb(1, 2, 3)') throw new Error(':heading(2) matched h1');
        \\const upper = document.body.appendChild(document.createElementNS('http://www.w3.org/1999/xhtml', 'H2'));
        \\expect(upper, plain, ':heading against an HTML element named H2');
        \\const other = document.body.appendChild(document.createElementNS('urn:x-sel667', 'h2'));
        \\expect(other, plain, ':heading against urn:x h2');
    );
}

test ":heading rules match the HTML h1-h6 elements and nothing else" {
    try helpers.onFreshThread(headingRules);
}

fn coveredRules(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return if (builtin.mode == .debug) rare.covered_rules else 0;
}

fn coverageEngages() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.card { color: rgb(1, 2, 3) } #only { margin-top: 1px } span { padding-top: 1px } .wrap * { margin-left: 1px }</style>';
        \\let html = '<div class="wrap" id="only">';
        \\for (let i = 0; i < 100; i++) html += '<span class="card">' + i + '</span>';
        \\document.body.innerHTML = html + '</div>';
        \\document.body.innerText;
    );
    // innerText reads every element's style through the document's tree
    // reader, whose scope makes the engine's Rare state first.
    const covered = try coveredRules(page);
    if (covered < 300) std.debug.print("bucket coverage took {d} candidates\n", .{covered});
    // Each of the 100 spans: .card (class), span (type) and `.wrap *` (`*`),
    // plus html.css's own type rules.
    try std.testing.expect(covered >= 300);
}

test "bucket coverage engages: covered candidates are counted on a page built for it" {
    try helpers.onFreshThread(coverageEngages);
}

test "the covered-rules counter is compiled out of every build but Debug" {
    const Counter = @FieldType(dom.style.engine.StyleEngine.Rare, "covered_rules");
    try std.testing.expect(Counter == (if (builtin.mode == .debug) usize else void));
    if (builtin.mode != .debug) try std.testing.expectEqual(@as(usize, 0), @sizeOf(Counter));
}

/// The kept class look-ups of `page`'s Browser's values table whose name
/// has `len` bytes and was found (attribute_values.Table.findForStyle).
fn keptLookups(page: helpers.Page, len: usize) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const scope = document.ctx.browser_scope orelse return error.NoBrowserScope;
    const table = dom.attribute_values.classTable(scope) orelse return error.NoValuesTable;
    var found: usize = 0;
    var it = table.style_lookups.valueIterator();
    while (it.next()) |kept| {
        if (kept.len == len and kept.id != null) found += 1;
    }
    return found;
}

fn readScopeKeepsClassLookups() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // One run, ending at the read: no style update between the sheet and
    // the read, nor after it, so a kept look-up of the 18-byte name can only
    // be the walk's own.
    try page.run(
        \\document.head.innerHTML = '<style>.sel667-kept-lookup span { color: rgb(1, 2, 3) }</style>';
        \\let html = '<div class="sel667-kept-lookup other">';
        \\for (let i = 0; i < 50; i++) html += '<p class="a b"><span class="c">' + i + '</span></p>';
        \\document.body.innerHTML = html + '</div>';
        \\const text = document.body.innerText;
        \\if (!text.includes('49')) throw new Error('innerText: ' + text.slice(0, 40));
    );
    // R3-2: innerText reads every element's style through the document's
    // tree reader; its scope keeps each selector class name's look-up in the
    // values table, as a style update does (beginClassLookups), instead of
    // hashing the name again at every check.
    try std.testing.expect(try keptLookups(page, "sel667-kept-lookup".len) >= 1);
}

test "a whole-tree read keeps its class look-ups for the walk, as a style update does" {
    try helpers.onFreshThread(readScopeKeepsClassLookups);
}
