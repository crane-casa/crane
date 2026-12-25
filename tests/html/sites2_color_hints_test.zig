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

test "a body's link, vlink and alink are the document's LinkText, VisitedText and ActiveText (HTML 15.3.2; GitHub #1374)" {
    // Firefox 162 answers the same. (Chrome 160 gives the first to links alone, and keeps it when the attribute changes.)
    const page = try Page.open(
        \\<!doctype html><style>.sys { color: LinkText } .vis { color: VisitedText } .act { color: ActiveText } .red { color: red } .rev { color: revert } .uns { color: unset } @layer x { .lay { color: green } }</style>
        \\<body id=body link=#00ff00 vlink=112233 alink="#445566"><a id=a href=#x>x</a><p id=p class=sys>x</p><p id=v class=vis>x</p><p id=t class=act>x</p><a id=noh>x</a>
        \\<a id=red class=red href=#>x</a><a id=lay class=lay href=#>x</a><a id=rev class=rev href=#>x</a><a id=uns class=uns href=#>x</a><a id=dark href=# style="color-scheme: dark">x</a>
        \\<a href=#><b id=b>x</b></a><p id=border class=sys style="border: 1px solid">x</p><div id=host></div>
    );
    defer page.close();
    try page.expect("['a', 'p', 'rev', 'dark', 'b'].map(id => cs(id, 'color')).join(' ')", "rgb(0, 255, 0) rgb(0, 255, 0) rgb(0, 255, 0) rgb(0, 255, 0) rgb(0, 255, 0)");
    try page.expect("cs('v', 'color') + ' ' + cs('t', 'color') + ' ' + cs('border', 'borderTopColor')", "rgb(17, 34, 51) rgb(68, 85, 102) rgb(0, 255, 0)");
    // They are colors of the user agent's: any of the page's own stands over them.
    try page.expect("['noh', 'red', 'lay', 'uns'].map(id => cs(id, 'color')).join(' ')", "rgb(0, 0, 0) rgb(255, 0, 0) rgb(0, 128, 0) rgb(0, 0, 0)");
    try page.expect("(at('host').attachShadow({ mode: 'open' }).innerHTML = '<a href=#>x</a>', getComputedStyle(at('host').shadowRoot.firstChild).color)", "rgb(0, 255, 0)");
    // They follow the attribute, whoever writes it, and an error is no color.
    try page.expect("(at('body').setAttribute('link', 'blue1'), cs('a', 'color') + ' ' + cs('p', 'color'))", "rgb(176, 14, 16) rgb(176, 14, 16)");
    try page.expect("(at('body').removeAttribute('link'), cs('a', 'color') + ' ' + cs('v', 'color'))", "rgb(0, 0, 238) rgb(17, 34, 51)");
    try page.expect("(document.linkColor = '#010203', cs('a', 'color') + ' ' + at('body').getAttribute('link'))", "rgb(1, 2, 3) #010203");
    try page.expect("['transparent', ''].map(v => (at('body').setAttribute('link', v), cs('a', 'color'))).join(' ')", "rgb(0, 0, 238) rgb(0, 0, 238)");
    // Without the three the document has none, and an element that is made then has the user agent's.
    try page.expect("['link', 'vlink', 'alink'].forEach(n => at('body').removeAttribute(n)), at('p').innerHTML = '<a id=late href=#>x</a>', cs('late', 'color') + ' ' + cs('v', 'color')", "rgb(0, 0, 238) rgb(85, 26, 139)");
}

test "each document has the colors of its own body (HTML 15.3.2; GitHub #1374)" {
    const page = try Page.open("<!doctype html><body link=red><a id=a href=#>x</a><iframe id=f></iframe>");
    defer page.close();
    try page.expect("cs('a', 'color')", "rgb(255, 0, 0)");
    try page.run("globalThis.inner = id => { const d = at(id).contentDocument, a = d.createElement('a'); a.href = '#'; d.body.append(a); return d.defaultView.getComputedStyle(a).color; }");
    try page.expect("inner('f')", "rgb(0, 0, 238)");
    // A body that comes later than the document's first styles.
    try page.expect("{ const d = at('f').contentDocument, b = d.createElement('body'); b.setAttribute('link', '#0000ff'); d.body.replaceWith(b); inner('f') }", "rgb(0, 0, 255)");
    try page.expect("cs('a', 'color')", "rgb(255, 0, 0)");
}

test "the body element alone names them, wherever another one stands (HTML 15.3.2, whatwg/html#13306; GitHub #1374)" {
    const page = try Page.open(
        \\<!doctype html><style>html { color: LinkText }</style><script>const early = getComputedStyle(document.documentElement).color;</script>
        \\<body id=body link=red><a id=a href=#>x</a>
    );
    defer page.close();
    // A document's first style may be read before its body is there.
    try page.expect("early + ' ' + getComputedStyle(document.documentElement).color", "rgb(0, 0, 238) rgb(255, 0, 0)");
    try page.run("globalThis.add = (link, put) => { const b = document.createElement('body'); if (link) b.setAttribute('link', link); put(b); return b; }");
    // One that is in no document, one that is in the page and one behind the first have no say;
    try page.expect("add('lime', () => {}), add('lime', b => at('a').append(b)), globalThis.second = add('blue', b => document.documentElement.append(b)), cs('a', 'color')", "rgb(255, 0, 0)");
    // one before it has, and this one names none.
    try page.expect("globalThis.first = add(null, b => at('body').before(b)), cs('a', 'color')", "rgb(0, 0, 238)");
    try page.expect("first.remove(), cs('a', 'color')", "rgb(255, 0, 0)");
    try page.expect("document.documentElement.moveBefore(second, at('body')), cs('a', 'color')", "rgb(0, 0, 255)");
    try page.expect("second.remove(), at('body').remove(), getComputedStyle(document.documentElement).color", "rgb(0, 0, 238)");
}

test "the lines that rules and frame give a table have the color of the text beside them (GitHub #1456)" {
    // Chrome 160 and Firefox 162 agree. HTML's own sheet says black (15.3.8), which nobody sees on a dark page.
    const page = try Page.open(
        \\<!doctype html><body style="color: white"><table id=all rules=all><thead><tr id=r><td id=a style="color: rgb(1, 2, 3)">x</table><table id=frame frame=box><tr><td id=f>x</table>
        \\<table id=none rules=none><tr><th id=n>x</table><table id=red rules=all style="border-color: red"><tr><td id=own>x</table>
    );
    defer page.close();
    try page.expect("['all', 'r', 'frame', 'f', 'none', 'n', 'own'].map(i => cs(i, 'borderTopColor')).join(' ')", "rgb(255, 255, 255) rgb(255, 255, 255) rgb(255, 255, 255) rgb(255, 255, 255) rgb(255, 255, 255) rgb(255, 255, 255) rgb(255, 255, 255)");
    try page.expect("cs('a', 'borderTopColor') + ' ' + cs('a', 'borderTopStyle') + ' ' + cs('red', 'borderTopColor')", "rgb(1, 2, 3) solid rgb(255, 0, 0)");
}
