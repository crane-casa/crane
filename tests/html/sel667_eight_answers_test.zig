//! Small answers in which Crane differed from Chrome 160, Firefox 162 and Safari 27.3, each by itself (GitHub #1925).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, source: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(wanted, said);
}

/// The borders of a table with `rules`, and of its cells. (For two of them the browsers differ from one another: those with a `frame`.)
fn rulesOfTables() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.lines = (of) => { document.body.innerHTML = `<table ${of}><tr><td></td></tr></table>`; const [table, cell] = ['table', 'td'].map((name) => getComputedStyle(document.querySelector(name))); return [table.borderStyle, table.borderLeftWidth, cell.borderStyle].join('; '); };
    );
    for ([_][2][]const u8{
        .{ "border=5 rules=all", "outset; 5px; solid" },
        .{ "border rules=all", "outset; 1px; solid" },
        .{ "border=yes rules=all", "outset; 1px; solid" },
        .{ "border=5 rules=none", "outset; 5px; none" },
        .{ "border=5 rules=groups", "outset; 5px; none" },
        .{ "border=5 rules=cols", "outset; 5px; none solid" },
        .{ "border=0 rules=all", "hidden; 0px; solid" },
        .{ "rules=all", "hidden; 0px; solid" },
        .{ "rules=none", "hidden; 0px; none" },
        .{ "border=1 rules=all frame=void", "hidden; 0px; solid" },
        .{ "border=3 frame=void", "hidden; 0px; inset" },
        .{ "border=3", "outset; 3px; inset" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "lines('{s}')", .{row[0]});
        defer testing.allocator.free(ask);
        try expect(page, ask, row[1]);
    }
}

test "a table with a border and rules has its outset border" {
    try helpers.onFreshThread(rulesOfTables);
}

fn namesOfPseudos() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<style>#q::before { content: \"x\"; display: block; width: 50px }</style><div id=q></div>'; globalThis.w = (name) => getComputedStyle(q, name).width;");
    try expect(page, "['::before', ':before', '::BEFORE', '::before/**/', '::\\\\62 efore', '::befor\\\\65 '].map(w).join()", "50px,50px,50px,50px,50px,50px");
    try expect(page, "document.head.innerHTML = '<style>::highlight(name) { color: rgb(1, 2, 3) }</style>'; ['::highlight(name)', '::highlight( name ', '::highlight(name\\t', '::highlight(name) '].map((name) => getComputedStyle(q, name).color).join('|')", "rgb(1, 2, 3)|rgb(1, 2, 3)|rgb(1, 2, 3)|");
    try expect(page, "['::before ', ':before ', '::before\\n', '::before\\t ', '::before ,', '::before()', '::before:hover'].map(w).join('|')", "||||||");
}

test "getComputedStyle() knows no pseudo-element with a space behind its name" {
    try helpers.onFreshThread(namesOfPseudos);
}

/// What is clicked where an element without a box has a pseudo-element with one, or one whose content has it.
fn clicked() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.style.margin = 0; globalThis.at = (html, x, y) => { document.body.innerHTML = html; return document.elementsFromPoint(x || 5, y || 5).map((e) => e.id || e.localName).join(); };");
    try expect(page, "at('<style>a { display: contents } a::after { content: \"\"; position: absolute; inset: 0 }</style><div id=d style=\"position: relative; width: 100px; height: 100px\"><a id=a></a></div>')", "a,d,body,html");
    try expect(page, "at('<style>a { display: contents } a::before { content: \"link\"; display: block; width: 50px; height: 20px }</style><div id=d><a id=a></a></div>')", "a,d,body,html");
    try expect(page, "at('<style>a::before { content: \"linklink\"; display: contents; font: 20px/20px monospace }</style><div id=d><a id=a></a></div>')", "a,d,body,html");
    try expect(page, "at('<style>a, b { display: contents } b::before { content: \"linklink\"; font: 20px/20px monospace }</style><div id=d><a id=a><b id=b></b></a></div>')", "b,d,body,html");
    try expect(page, "at('<style>a::before { content: \"linklink\"; font: 20px/20px monospace }</style><div id=d><a id=a></a></div>')", "a,d,body,html");
}

test "a click on the pseudo-element of an element without a box is that element's" {
    try helpers.onFreshThread(clicked);
}

/// Crane alone has image() with a source. It reads back with the url() that its string stands for.
fn images() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.as = (value) => { document.body.style.backgroundImage = ''; document.body.style.backgroundImage = value; return document.body.style.backgroundImage; };");
    for ([_][2][]const u8{
        .{ "image(\"a.png\")", "image(url(\"a.png\"))" },
        .{ "image(rtl \"a.png\", red)", "image(rtl url(\"a.png\"), red)" },
        .{ "image(url(\"a.png\"))", "image(url(\"a.png\"))" },
        .{ "image(red)", "image(red)" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "as('{s}')", .{row[0]});
        defer testing.allocator.free(ask);
        try expect(page, ask, row[1]);
    }
    try expect(page, "as('image(\"https://a.test/b.png\")'); getComputedStyle(document.body).backgroundImage", "image(url(\"https://a.test/b.png\"))");
}

test "image() with a string reads back with a url()" {
    try helpers.onFreshThread(images);
}

fn turnedBack() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div style=\"transform: rotateY(-45deg); width: 200px\"><div id=a style=\"transform: rotateY(45deg); width: 200px; height: 20px\"></div></div>'");
    try expect(page, "String(a.getBoundingClientRect().width)", "100");
}

test "a rectangle that is turned has no hair of the sums that it is from" {
    try helpers.onFreshThread(turnedBack);
}
