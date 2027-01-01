//! Boxes that are placed by others (CSS Anchor Positioning 1): `anchor()` and `anchor-size()` (GitHub #1749), and `position-area`, `anchor-center` and the fallbacks
//! (GitHub #643), as a page sees them. Each rectangle is that of Chrome 159 and Firefox 162, and of Safari 27.3 but where a line says otherwise. The layout's own
//! tests (src/platform/kit/html_layout/anchors_test.zig) have many more.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { []const u8, []const u8 };

const by_functions = [_]Row{
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;left:anchor(--a left);top:anchor(--a bottom);width:30px;height:10px;'></div></div>", "100,80,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;right:anchor(--a left);bottom:anchor(--a top);width:30px;height:10px;'></div></div>", "70,50,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;left:anchor(--a right);right:0px;top:anchor(--a top);bottom:anchor(--a bottom)'></div></div>", "150,60,150,20" },
    .{ "<div t=0 style='direction:rtl;position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;left:anchor(end);top:anchor(center);width:30px;height:10px;'></div></div>", "100,70,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;left:anchor(center);top:anchor(25%);width:30px;height:10px;'></div></div>", "125,65,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;left:anchor(top, 7px);top:anchor(--b bottom, 9px);width:30px;height:10px;'></div></div>", "7,9,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;left:calc(anchor(right) + 5px);top:max(anchor(top), 50%);width:30px;height:10px;'></div></div>", "155,100,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;left:0px;top:0px;width:anchor-size(--a height);height:anchor-size(--a width)'></div></div>", "0,0,20,50" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div style='anchor-scope:--a'><div t=a style='anchor-name:--a;height:15px;width:40px'></div><div t=x style='position:absolute;left:anchor(--a right);top:anchor(--a bottom);width:30px;height:10px;'></div></div><div t=b style='anchor-name:--a;height:5px;width:90px'></div></div>", "40,15,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=b style='anchor-name:--b;position:absolute;left:anchor(--a right);top:anchor(--a bottom);width:40px;height:30px'></div><div t=x style='position:absolute;left:anchor(--b right);top:anchor(--b bottom);width:30px;height:10px;'></div></div>", "190,110,30,10" },
};

// (The last one: Safari keeps the box below its anchor, for it has room there.)
const by_areas = [_]Row{
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;position-area:center'><div style='width:30px;height:10px'></div></div></div>", "110,65,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;position-area:bottom span-left'><div style='width:30px;height:10px'></div></div></div>", "120,80,30,10" },
    .{ "<div t=0 style='writing-mode:vertical-rl;position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;writing-mode:horizontal-tb;position-area:start'><div style='width:30px;height:10px'></div></div></div>", "150,50,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;position-area:bottom left;left:5px'><div style='width:30px;height:10px'></div></div></div>", "5,80,30,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;position-area:bottom span-right;width:290px;height:10px'><div style='width:30px;height:10px'></div></div></div>", "10,80,290,10" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:60px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;justify-self:anchor-center;width:220px;height:5px'><div style='width:30px;height:10px'></div></div></div>", "15,0,220,5" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:160px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;position-area:bottom right;width:30px;height:30px;position-try-fallbacks:flip-block'></div></div>", "150,130,30,30" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:240px;top:170px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;position-area:bottom right;width:30px;height:30px;position-try-fallbacks:flip-block, flip-inline, flip-block flip-inline'></div></div>", "210,140,30,30" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:200px;top:150px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;left:calc(anchor(end) + 2px);top:anchor(25%);width:anchor-size(width);height:60px;position-try-fallbacks:flip-start'></div></div>", "212.5,172,60,20" },
    .{ "<div t=0 style='position:relative;width:300px;height:200px'><div t=a style='anchor-name:--a;position:absolute;left:100px;top:120px;width:50px;height:20px'></div><div t=x style='position:absolute;position-anchor:--a;position-area:bottom;width:30px;height:30px;position-try-order:most-height;position-try-fallbacks:flip-block, left, right'></div></div>", "70,115,30,30" },
};

fn expect(page: helpers.Page, source: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(wanted, said);
}

fn eachOf(rows: []const Row) !void {
    // (Where nobody lays a page out nothing has a place.)
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.placed = (html) => { document.body.style.margin = 0; document.body.innerHTML = html; const x = document.querySelector('[t=x]').getBoundingClientRect(); return [x.x, x.y, x.width, x.height].map((n) => Math.round(n * 100) / 100).join(','); };
    );
    for (rows) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "placed(`{s}`)", .{row[0]});
        defer testing.allocator.free(ask);
        try expect(page, ask, row[1]);
    }
}

fn functions() !void {
    return eachOf(&by_functions);
}

fn areas() !void {
    return eachOf(&by_areas);
}

/// What the page of GitHub #1749 does: a fixed box over the middle of an element, whose scroller and page are scrolled afterwards.
fn scrolled() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<div id=s style="overflow:auto;width:300px;height:100px"><div style="height:60px"></div><div style="anchor-name:--a;width:80px;height:20px;margin-left:40px"></div><div style="height:900px"></div></div>
        \\  <div style="height:3000px"></div><div id=x style="position:fixed;position-anchor:--a;left:anchor(center);top:anchor(center);width:10px;height:10px;margin:-5px 0 0 -5px"></div>
        \\  <div id=y style="position:fixed;left:anchor(--a right);top:anchor(--a top);width:10px;height:10px"></div>`;
        \\document.body.style.margin = 0;
        \\globalThis.at = (e) => { const r = e.getBoundingClientRect(); return r.x + ' ' + r.y; };
    );
    try expect(page, "at(x) + ', ' + at(y)", "75 65, 120 60");
    // The one goes with its default anchor; the other one was placed by a name, and has none.
    try expect(page, "s.scrollTop = 20; at(x) + ', ' + at(y)", "75 45, 120 60");
    try expect(page, "scrollTo(0, 20); at(x) + ', ' + at(y)", "75 25, 120 60");
    try expect(page, "document.elementFromPoint(78, 28).id", "x");
    // As it is computed, and as an anchor of another size makes it.
    try expect(page, "x.style.minWidth = 'anchor-size(width)'; getComputedStyle(x).minWidth + ' ' + getComputedStyle(x).left", "80px 80px");
    try expect(page, "x.computedStyleMap().get('left') + ' ' + x.computedStyleMap().get('right')", "80px auto");
    try expect(page, "x.style.minWidth = 'anchor-size(--none width)'; getComputedStyle(x).minWidth", "0px");
}

/// What is between an anchor and the edges is another room after a scroll, and a box with a default anchor has that then (docs/deviations.md): Chrome 159 once the
/// scroll is over; Firefox 162 and Safari 27.3 move the box as it is.
fn resized() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\document.body.innerHTML = `<div style="position:relative;width:500px;height:300px"><div id=s style="overflow:hidden;width:500px;height:300px"><div style="display:flow-root;width:1000px;height:1000px">
        \\  <div style="anchor-name:--a;margin:100px 0 0 200px;width:100px;height:100px"></div></div></div><div id=x></div></div>`;
        \\globalThis.each = (style) => { x.style.cssText = 'position:absolute;' + style; const out = []; for (const to of [[0, 0], [40, 60], [0, 0]]) { s.scrollTo(...to); const r = x.getBoundingClientRect(); out.push([r.x, r.y, r.width, r.height].join(' ')); } return out.join(', '); };
    );
    for ([_]Row{
        .{ "position-anchor:--a;position-area:top left;width:50%;height:50%", "100 50 100 50, 80 20 80 20, 100 50 100 50" },
        .{ "position-anchor:--a;position-area:bottom;place-self:stretch", "0 200 500 100, 0 140 500 160, 0 200 500 100" },
        .{ "position-anchor:--a;position-area:top left;width:50%;height:50%;position-try-fallbacks:flip-block", "100 50 100 50, 80 20 80 20, 100 50 100 50" },
        .{ "position-anchor:--a;left:anchor(right);right:0;top:0;bottom:anchor(top)", "300 0 200 100, 260 0 240 40, 300 0 200 100" },
        .{ "left:anchor(--a right);right:0;top:0;bottom:anchor(--a top)", "300 0 200 100, 300 0 200 100, 300 0 200 100" },
        .{ "position-anchor:--a;justify-self:anchor-center;top:0;width:480px;height:10px", "10 0 480 10, 0 0 480 10, 10 0 480 10" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "each(`{s}`)", .{row[0]});
        defer testing.allocator.free(ask);
        try expect(page, ask, row[1]);
    }
}

/// A fixed box that goes with its anchor is scrolled to with that, on the axes that it goes on: Chrome 159. (Firefox 162 and Safari 27.3 scroll to no fixed box.)
fn scrolledTo() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\globalThis.shown = (style) => {
        \\  document.body.innerHTML = `<div style="position:absolute;left:100%;top:100%;width:100vw;height:100vh;anchor-name:--a"></div><div id=x tabindex=0 style="position:fixed;width:100px;height:100px;outline:none;${style}"></div>`;
        \\  scrollTo(0, 0); x.focus();
        \\  // (Its middle is in the middle of the window then, or nothing was scrolled.)
        \\  return [[scrollX, innerWidth], [scrollY, innerHeight]].map(([at, size]) => at === 0 ? 'stays' : at - size / 2).join(' ');
        \\};
    );
    for ([_]Row{
        .{ "position-anchor:--a;left:anchor(left);top:anchor(top)", "50 50" },
        .{ "position-anchor:--a;position-area:center;place-self:start", "50 50" },
        .{ "position-anchor:--a;left:calc(100% - 100px);top:anchor(top)", "stays 50" },
        .{ "position-anchor:--a;left:anchor(left);top:calc(100% - 100px)", "50 stays" },
        .{ "position-anchor:--a;left:100%;top:100%", "stays stays" },
        .{ "left:anchor(--a left);top:anchor(--a top)", "stays stays" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "shown(`{s}`)", .{row[0]});
        defer testing.allocator.free(ask);
        try expect(page, ask, row[1]);
    }
}

test "a positioned box has its insets and its sizes by an anchor (GitHub #1749)" {
    try helpers.onFreshThread(functions);
}

test "a box goes with its default anchor when that is scrolled, and one that asks for an anchor by its name alone stays (GitHub #1749)" {
    try helpers.onFreshThread(scrolled);
}

test "a positioned box is in the area that its anchor makes, over the middle of that, or where it has room (GitHub #643)" {
    try helpers.onFreshThread(areas);
}

test "a box with a default anchor has the room beside that as it is after a scroll (GitHub #1749)" {
    try helpers.onFreshThread(resized);
}

test "a fixed box that goes with its anchor is scrolled to (GitHub #1749)" {
    try helpers.onFreshThread(scrolledTo);
}

/// A list whose rows have no box, and of which each keeps the name of its anchor to itself: also once that comes, and goes (GitHub #2419). Chrome 160 and Firefox 162 pass what it is
/// from, WPT css/css-anchor-position/anchor-scope-display-contents.tentative.html.
fn scopesWithoutBox() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\document.body.innerHTML = '<style>.row { display: contents } .kept { anchor-scope: --a } .a { anchor-name: --a; height: 20px; width: 40px } .x { position: absolute; left: anchor(--a right); top: anchor(--a top); width: 5px; height: 5px }</style>' +
        \\  '<div style="position: relative">' + '<div class="row kept"><div class=a></div><div><div class=x></div></div></div>'.repeat(3) + '</div>';
        \\globalThis.rows = document.getElementsByClassName('row');
        \\globalThis.at = () => Array.from(document.getElementsByClassName('x'), (x) => x.getBoundingClientRect().top).join();
    );
    try expect(page, "at()", "0,20,40");
    try expect(page, "rows[0].classList.remove('kept'); rows[1].classList.remove('kept'); at()", "20,20,40");
    try expect(page, "rows[0].classList.add('kept'); at()", "0,20,40");
    try expect(page, "rows[2].style.anchorScope = 'none'; at()", "0,40,40");
    try expect(page, "for (const row of rows) { row.className = 'row'; row.style.anchorScope = 'all'; } at()", "0,20,40");
    try expect(page, "rows[1].style.display = 'block'; at()", "0,20,40");
    try expect(page, "rows[1].style.display = ''; rows[1].append(rows[2].lastChild); at()", "0,20,20");
}

test "what keeps the names of its anchors to itself does so without a box too" {
    try helpers.onFreshThread(scopesWithoutBox);
}
