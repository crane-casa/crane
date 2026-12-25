//! The items of a flex or a grid container as getComputedStyle has them. What stands in a `display: contents` in the container is its
//! item, and its display is made block-level (CSS Display 4, 2.7 and 2.5; GitHub #1376). An automatic minimum size is told of an item
//! and of a box with an aspect ratio, and is 0px for every other (CSS Sizing 3, 3.2; GitHub #1377): scripts take the number of it.
//! Chrome 160 and Firefox 162 answer the same, but for a box with a ratio, where Firefox is the specification's.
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
        try page.runScript("const at = (id) => document.getElementById(id), cs = (id, pseudo) => getComputedStyle(at(id), pseudo), both = (id) => cs(id).display + ' ' + cs(id).minWidth;");
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        const got = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }
};

const style = "<!doctype html><style>.f { display: flex } .g { display: grid } .if { display: inline-flex } .c { display: contents } .n { display: none } .w::before { content: 'x' }</style>";

test "an element in a display: contents in a flex or a grid container is an item, however many are around it" {
    const page = try Page.open(style ++
        \\<div class=f><div class=c><button id=a>a</button><div class=c><span id=b>b</span></div><i id=out style="position:absolute">c</i><b id=float style="float:left">x</b></div></div>
        \\<div class=g><p class=c><span id=grid>d</span></p></div><div class=if><div class=c><span id=inline>x</span></div></div><div class=f><div class="c w" id=w></div></div>
        \\<div class=c><span id=none>e</span></div><div class=f><div class=n><span id=hidden>x</span></div></div><div class=n><div class=f><span id=unseen>x</span></div></div>
        \\<div class=f><div class=c><div><span id=deep>x</span></div></div></div>
    );
    defer page.close();
    try page.expect("['a', 'b', 'float', 'grid', 'inline'].map(both).join('; ')", "block auto; block auto; block auto; block auto; block auto");
    // Out of flow it is no item, though its display is block-level.
    try page.expect("both('out')", "block 0px");
    try page.expect("cs('w', '::before').display + ' ' + cs('w', '::before').minWidth", "block auto");
    try page.expect("['none', 'hidden', 'deep', 'unseen'].map(both).join('; ')", "inline 0px; inline 0px; inline 0px; block 0px");
}

test "what a slot shows in a flex container is an item" {
    const page = try Page.open(style ++ "<div id=flex><span id=a>a</span></div><div id=block><span id=b>b</span></div>");
    defer page.close();
    try page.expect("at('flex').attachShadow({ mode: 'open' }).innerHTML = '<div style=\"display: flex\"><slot></slot></div>', at('block').attachShadow({ mode: 'open' }).innerHTML = '<div><slot></slot></div>', both('a') + '; ' + both('b')", "block auto; inline 0px");
}

test "the items follow as the container around the display: contents changes, and as what is between does" {
    const page = try Page.open(style ++ "<div class=f id=box><div class=c><button id=a>a</button><div class=c id=mid><span id=b>b</span></div></div></div>");
    defer page.close();
    try page.expect("['block', 'grid', 'none', 'flex', 'contents', ''].map(d => { at('box').style.display = d; return ['a', 'b'].map(both).join('/'); }).join('; ')", "inline-block 0px/inline 0px; block auto/block auto; inline-block 0px/inline 0px; block auto/block auto; inline-block 0px/inline 0px; block auto/block auto");
    try page.expect("['block', ''].map(d => { at('mid').style.display = d; return cs('b').display; }).join('; ')", "inline; block");
}

test "an automatic minimum size is 0px but of an item and of a box with a ratio" {
    const page = try Page.open(style ++
        \\<div id=block>b</div><span id=inline>i</span><input id=input><div id=set style="min-width: auto"></div><div class=c id=contents></div><table id=table><tr><td id=cell>x</table>
        \\<div class=f id=flex><div id=item>f</div><table id=tableitem></table></div><div id=ratio style="aspect-ratio: 1/2"></div><div id=both style="aspect-ratio: auto 1/2"></div>
        \\<div id=noratio style="aspect-ratio: auto"></div><div id=given style="min-width: 5px; min-height: 10%"></div>
    );
    defer page.close();
    try page.expect("['block', 'inline', 'input', 'set', 'contents', 'table', 'cell', 'flex', 'noratio'].every(id => ['minWidth', 'minHeight', 'minInlineSize', 'minBlockSize'].every(p => cs(id)[p] === '0px'))", "true");
    try page.expect("['item', 'tableitem', 'ratio', 'both'].every(id => ['minWidth', 'minHeight', 'minInlineSize', 'minBlockSize'].every(p => cs(id)[p] === 'auto'))", "true");
    try page.expect("[cs('given').minWidth, cs('given').minHeight, parseFloat(cs('block').minHeight)].join()", "5px,10%,0");
    // The computed value is still auto: it is what an item inherits.
    try page.expect("(at('item').innerHTML = '<div style=\"min-width: inherit; display: flex\"><p id=in style=\"min-width: inherit\">', both('in'))", "block auto");
}
