//! HTML's color attributes as presentational hints, and a table's border=0
//! (HTML 15.3.2, 15.3.8, 15.3.11, 15.5.13; GitHub #1374, #1375), read
//! through getComputedStyle. Chrome 160 and Firefox 162 answer the same for
//! each of these pages (asked on December 25, 2026).
//!
//! RED before #1374 and #1375: every color is the initial one, and the cells
//! of a table with border=0 have a border of one pixel.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");

const Page = struct {
    browser: *browser_mod.Browser,

    fn open(html: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML(html, .{ .base_url = "about:blank" });
        try page.runScript("const cs = (id, p) => getComputedStyle(document.getElementById(id))[p], at = (id) => document.getElementById(id);");
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        try page.runScript(source);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        const got = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }
};

test "bgcolor and text color a page, and bgcolor each part of a table (HTML 15.3.2, 15.3.8; GitHub #1374)" {
    const page = try Page.open(
        \\<!doctype html><body id=body bgcolor="#ffeedd" text="#112233">
        \\<table id=t bgcolor="#f6f6ef"><thead id=head bgcolor=red><tr><td>x</thead><tbody id=body1 bgcolor="#0f0">
        \\<tr id=r bgcolor="#ff6600"><td id=d bgcolor="cc1010">x<th id=h bgcolor=chucknorris>y</tbody><tfoot id=foot bgcolor=blue><tr><td>x</tfoot></table>
        \\<p id=p>inherits</p>
    );
    defer page.close();
    try page.expect("[cs('body','backgroundColor'), cs('body','color'), cs('p','color')].join(' ')", "rgb(255, 238, 221) rgb(17, 34, 51) rgb(17, 34, 51)");
    try page.expect("cs('t','backgroundColor')", "rgb(246, 246, 239)");
    try page.expect("['head', 'body1', 'foot', 'r'].map((i) => cs(i, 'backgroundColor')).join(' ')", "rgb(255, 0, 0) rgb(0, 255, 0) rgb(0, 0, 255) rgb(255, 102, 0)");
    // The rules for parsing a legacy color value: no "#" is needed, and what is no color is one.
    try page.expect("[cs('d','backgroundColor'), cs('h','backgroundColor')].join(' ')", "rgb(204, 16, 16) rgb(192, 0, 0)");
}

test "bordercolor, an hr's color and a marquee's bgcolor (HTML 15.3.8, 15.3.11, 15.5.13; GitHub #1374)" {
    const page = try Page.open(
        \\<!doctype html><body>
        \\<table id=t border=3 bordercolor="#010203"><tr><td>x</table>
        \\<hr id=hr color=green><hr id=plain><marquee id=m bgcolor=yellow>m</marquee>
    );
    defer page.close();
    try page.expect("['Top', 'Right', 'Bottom', 'Left'].map((s) => cs('t', 'border' + s + 'Color')).join(' ')", "rgb(1, 2, 3) rgb(1, 2, 3) rgb(1, 2, 3) rgb(1, 2, 3)");
    // The hint is the rule's `color`, which its borders take (Firefox and HTML; Chrome sets the borders and the background).
    try page.expect("[cs('hr','borderTopColor'), cs('hr','borderTopStyle'), cs('plain','borderTopColor')].join(' ')", "rgb(0, 128, 0) solid rgb(128, 128, 128)");
    try page.expect("cs('m','backgroundColor')", "rgb(255, 255, 0)");
}

test "a color hint follows its attribute, gives nothing for a value that is none, and stands behind an author's rule (GitHub #1374)" {
    const page = try Page.open(
        \\<!doctype html><style>#ruled { background-color: rgb(1, 1, 1) }</style><body id=body>
        \\<table id=t bgcolor=red><tr><td id=d>x</table><table id=ruled bgcolor=red><tr><td>x</table>
        \\<table id=none bgcolor=transparent><tr><td>x</table><table id=empty bgcolor=""><tr><td>x</table><div id=div bgcolor=red text=red>x</div>
    );
    defer page.close();
    try page.expect("[cs('t','backgroundColor'), cs('ruled','backgroundColor')].join(' ')", "rgb(255, 0, 0) rgb(1, 1, 1)");
    try page.expect("['none', 'empty', 'div'].map((i) => cs(i, 'backgroundColor')).join(' ')", "rgba(0, 0, 0, 0) rgba(0, 0, 0, 0) rgba(0, 0, 0, 0)");
    try page.run("at('t').setAttribute('bgcolor', '#00f'); at('d').bgColor = 'lime'; at('body').text = 'navy';");
    try page.expect("[cs('t','backgroundColor'), cs('d','backgroundColor'), cs('div','color')].join(' ')", "rgb(0, 0, 255) rgb(0, 255, 0) rgb(0, 0, 128)");
    try page.run("at('t').removeAttribute('bgcolor'); at('d').removeAttribute('bgcolor'); at('body').removeAttribute('text');");
    try page.expect("[cs('t','backgroundColor'), cs('d','backgroundColor'), cs('div','color')].join(' ')", "rgba(0, 0, 0, 0) rgba(0, 0, 0, 0) rgb(0, 0, 0)");
}

test "two cells of one row that differ in their bgcolor alone keep their own (GitHub #1374)" {
    const page = try Page.open("<!doctype html><body><table><tr><td id=a bgcolor=red>x<td id=b bgcolor=blue>x<td id=c>x<td id=d bgcolor=red>x</table>");
    defer page.close();
    try page.expect("['a', 'b', 'c', 'd'].map((i) => cs(i, 'backgroundColor')).join(' ')", "rgb(255, 0, 0) rgb(0, 0, 255) rgba(0, 0, 0, 0) rgb(255, 0, 0)");
}

test "a table whose border is equivalent to zero has none, and its cells have none (HTML 15.3.8; GitHub #1375)" {
    const page = try Page.open(
        \\<!doctype html><body>
        \\<table id=t0 border=0><tr><td id=d0>x</table><table id=t1 border=00><tr><td id=d1>x</table>
        \\<table id=t2 border=0px><tr><td id=d2>x</table><table id=t3 border=" 0"><tbody><tr><th id=d3>x</table>
    );
    defer page.close();
    try page.expect("[0, 1, 2, 3].map((i) => cs('t' + i, 'borderTopStyle') + ' ' + cs('t' + i, 'borderTopWidth')).join()", "none 0px,none 0px,none 0px,none 0px");
    try page.expect("[0, 1, 2, 3].map((i) => cs('d' + i, 'borderLeftStyle') + ' ' + cs('d' + i, 'borderLeftWidth')).join()", "none 0px,none 0px,none 0px,none 0px");
}

test "a table's border that is not zero, or no number, gives the cells a border of one pixel, and the cells follow a change (GitHub #1375)" {
    const page = try Page.open(
        \\<!doctype html><body>
        \\<table id=t3 border=3><tr><td id=d3>x</table><table id=te border><tr><td id=de>x</table><table id=tx border=x><thead><tr><th id=dx>x</table>
        \\<table id=n><tr><td id=dn>x</table><table id=i border=3><tr><td><table><tr><td id=inner>x</table></table>
        \\<table id=ruled border=0 rules=all><tr><td id=dr>x</table>
    );
    defer page.close();
    try page.expect("['t3', 'te', 'tx', 'n'].map((i) => cs(i, 'borderTopStyle') + ' ' + cs(i, 'borderTopWidth')).join()", "outset 3px,outset 1px,outset 1px,none 0px");
    try page.expect("['d3', 'de', 'dx', 'dn', 'inner'].map((i) => cs(i, 'borderTopStyle') + ' ' + cs(i, 'borderTopWidth')).join()", "inset 1px,inset 1px,inset 1px,none 0px,none 0px");
    // The rules attribute has its own say about the cells.
    try page.expect("cs('dr','borderTopStyle') + ' ' + cs('dr','borderTopWidth')", "solid 1px");
    try page.run("at('t3').setAttribute('border', '0'); at('n').setAttribute('border', '1');");
    try page.expect("['t3', 'd3', 'n', 'dn'].map((i) => cs(i, 'borderTopStyle') + ' ' + cs(i, 'borderTopWidth')).join()", "none 0px,none 0px,outset 1px,inset 1px");
    try page.run("at('t3').setAttribute('border', '2'); at('n').removeAttribute('border');");
    try page.expect("['t3', 'd3', 'n', 'dn'].map((i) => cs(i, 'borderTopStyle') + ' ' + cs(i, 'borderTopWidth')).join()", "outset 2px,inset 1px,none 0px,none 0px");
}

test "a cell's border has the color of its table's bordercolor, and not the one that CSS gives the table ([ruling sites2-3]; GitHub #1374)" {
    const page = try Page.open(
        \\<!doctype html><style>td, th { color: rgb(7, 7, 7) }</style><body>
        \\<table id=t border=1 bordercolor="#010203"><tr><td id=c>x</table><table border=1 style="border-color: rgb(9, 9, 9)"><tr><td id=css>x</table>
        \\<table rules=all bordercolor="#010203"><tbody><tr><th id=r>x</table><table bordercolor="#010203"><tr><td id=alone>x</table>
        \\<table border=1 bordercolor=transparent><tr><td id=none>x</table>
    );
    defer page.close();
    try page.expect("['c', 'r', 'alone'].map((i) => cs(i, 'borderTopColor')).join(' ')", "rgb(1, 2, 3) rgb(1, 2, 3) rgb(1, 2, 3)");
    try page.expect("['css', 'none'].map((i) => cs(i, 'borderTopColor')).join(' ')", "rgb(7, 7, 7) rgb(7, 7, 7)");
    try page.run("at('t').setAttribute('bordercolor', 'lime');");
    try page.expect("cs('c','borderTopColor')", "rgb(0, 255, 0)");
    try page.run("at('t').removeAttribute('bordercolor');");
    try page.expect("cs('c','borderTopColor')", "rgb(7, 7, 7)");
}
