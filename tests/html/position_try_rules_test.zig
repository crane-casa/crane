//! `@position-try` (CSS Anchor Positioning 1 6.4; GitHub #2406): a box that has no room where it says it stands takes the first of the rules that
//! `position-try-fallbacks` names which has. Each rectangle is that of Chrome 159, of Firefox 162 and of Safari 27.3, but where a line says otherwise.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Case = struct { name: []const u8, rules: []const u8, style: []const u8, wanted: []const u8, around: []const u8 = "", area: []const u8 = "bottom" };

// (A box of 40 px by 40 px, whose anchor has 30 px below it, 100 px on the left of it and 150 px over it and on the right of it.)
const cases = [_]Case{
    .{ .name = "an area", .rules = "@position-try --p { position-area:top; width:200px }", .style = "position-try-fallbacks:--p", .wanted = "25,110,200,40" },
    .{ .name = "insets by the anchor", .rules = "@position-try --p { position-area:none; bottom:anchor(top); left:anchor(right); margin:1px 2px 3px 4px }", .style = "position-try-fallbacks:--p", .wanted = "154,107,40,40" },
    .{ .name = "a tactic beside the name", .rules = "@position-try --p { position-area:none; top:anchor(bottom); left:anchor(right); margin:1px 2px 3px 4px }", .style = "position-try-fallbacks:--p flip-block", .wanted = "154,109,40,40" },
    .{ .name = "both ways", .rules = "@position-try --p { position-area:bottom right; margin:1px 2px 3px 4px }", .style = "position-try-fallbacks:flip-inline flip-block --p", .wanted = "56,109,40,40" },
    .{ .name = "no such rule", .rules = "@position-try --p { position-area:top left }", .style = "position-try-fallbacks:--none, --p", .wanted = "60,110,40,40" },
    .{ .name = "the last one of a name", .rules = "@position-try --p { position-area:top left } @position-try --p { position-area:top; height:30px }", .style = "position-try-fallbacks:--p", .wanted = "105,120,40,30" },
    .{ .name = "of layers", .rules = "@layer one, two; @layer two { @position-try --p { position-area:top left } } @layer one { @position-try --p { position-area:top; height:30px } }", .style = "position-try-fallbacks:--p", .wanted = "60,110,40,40" },
    .{ .name = "another anchor", .rules = "@position-try --p { position-anchor:--b; position-area:right }", .style = "position-try-fallbacks:--p", .wanted = "40,5,40,40" },
    // (Safari has the `bottom` that the area made beside it: 130 px over the page.)
    .{ .name = "another anchor by its name", .rules = "@position-try --p { position-area:none; top:anchor(--b bottom); left:anchor(--b right); width:anchor-size(--b width) }", .style = "position-try-fallbacks:--p", .wanted = "40,40,30,40" },
    .{ .name = "over what is important", .rules = "@position-try --p { position-area:top; width:60px; height:30px } #x { height:35px!important }", .style = "position-try-fallbacks:--p", .wanted = "95,115,60,35" },
    .{ .name = "em and percent", .rules = "@position-try --p { position-area:top; width:2em; height:10%; margin-bottom:calc(1em + 5%) }", .style = "font-size:15px;position-try-fallbacks:--p", .wanted = "110,105,30,15" },
    .{ .name = "with a condition that holds", .rules = "@media (min-width:1px) { @position-try --p { position-area:top } }", .style = "position-try-fallbacks:--p", .wanted = "105,110,40,40" },
    // (Firefox takes none, for the first name is none.)
    .{ .name = "with one that does not", .rules = "@media (max-width:1px) { @position-try --p { position-area:top } }", .style = "position-try-fallbacks:--p, flip-block flip-inline", .wanted = "105,110,40,40" },
    .{ .name = "the second one has room", .rules = "@position-try --p { position-area:top; height:160px } @position-try --q { position-area:left }", .style = "position-try-fallbacks:--p, --q", .wanted = "60,140,40,40" },
    .{ .name = "the most room", .rules = "@position-try --p { position-area:right } @position-try --q { position-area:top }", .style = "position-try-fallbacks:--p, --q;position-try-order:most-height", .wanted = "150,140,40,40" },
    .{ .name = "self-alignment", .rules = "@position-try --p { position-area:none; justify-self:end; align-self:center; inset:0 }", .style = "position-try-fallbacks:--p", .wanted = "260,80,40,40" },
    .{ .name = "lines from above to below", .rules = "@position-try --p { position-area:block-start; justify-self:start; width:30px }", .style = "position-try-fallbacks:--p", .wanted = "70,0,30,40", .around = "writing-mode:vertical-lr", .area = "y-end" },
    .{ .name = "what a rule may not say", .rules = "@position-try --p { position-area:top; color:red; display:none; width:30px!important }", .style = "position-try-fallbacks:--p", .wanted = "105,110,40,40" },
};

const page_of_a_case =
    \\const st = document.head.appendChild(document.createElement('style'));
    \\document.body.style.margin = 0;
    \\const at = (e) => { const q = e.getBoundingClientRect(); return [q.x, q.y, q.width, q.height].map((n) => Math.round(n * 100) / 100).join(); };
    \\const put = (style, area = 'bottom', around = '') => `<div style="position:relative;width:300px;height:200px;${around}"><div style="anchor-name:--a;position:absolute;left:100px;top:150px;width:50px;height:20px"></div>
    \\  <div style="anchor-name:--b;position:absolute;left:10px;top:10px;width:30px;height:30px"></div><div id=x style="position:absolute;position-anchor:--a;width:40px;height:40px;position-area:${area};${style}"></div></div>`;
;

fn expect(page: helpers.Page, source: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(wanted, said);
}

fn eachCase() !void {
    // (Where nobody lays a page out nothing has a place.)
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_a_case);
    for (&cases) |*case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        const ask = try std.fmt.allocPrint(testing.allocator, "st.textContent = `{s}`; document.body.innerHTML = put(`{s}`, `{s}`, `{s}`); at(x)", .{ case.rules, case.style, case.area, case.around });
        defer testing.allocator.free(ask);
        try expect(page, ask, case.wanted);
    }
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_a_case);
    // What is used is what is computed (6.5).
    try expect(page, "st.textContent = '@position-try --p { position-area:top; width:60px; margin-bottom:7px }'; document.body.innerHTML = put('position-try-fallbacks:--p'); const c = getComputedStyle(x); c.width + ' ' + c.marginBottom", "60px 7px");
    try expect(page, "st.sheet.cssRules[0].style.width = '70px'; at(x)", "90,103,70,40");
    try expect(page, "st.sheet.insertRule('@position-try --p { position-area:left }', 1); at(x)", "60,140,40,40");
    try expect(page, "st.sheet.deleteRule(1); st.sheet.deleteRule(0); at(x)", "105,160,40,40");
    // The name is that of a tree of nodes; Firefox keeps the rule that is gone.
    try expect(page, "st.textContent = '@position-try --p { position-area:top; width:60px }'; document.body.innerHTML = '<div id=h></div>'; const tree = h.attachShadow({ mode: 'open' }); tree.innerHTML = '<style>@position-try --p { position-area:left }</style>' + put('position-try-fallbacks:--p'); at(tree.getElementById('x'))", "60,140,40,40");
    try expect(page, "tree.querySelector('style').remove(); at(tree.getElementById('x'))", "95,110,60,40");
    try expect(page, "st.textContent = `@position-try --p { position-area:top; width:60px } #y::before { content:''; position:absolute; position-anchor:--a; position-area:bottom; width:40px; height:40px; position-try-fallbacks:--p }`; document.body.innerHTML = put('').replace('id=x', 'id=z').replace('</div></div>', '</div><div id=y></div></div>'); getComputedStyle(y, '::before').width", "60px");
}

fn scrolled() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_a_case);
    try page.run(
        \\st.textContent = '@position-try --p { position-area:top; width:60px } @position-try --q { position-area:left; width:50px }';
        \\globalThis.each = (area) => {
        \\  document.body.innerHTML = `<div style="position:relative;width:300px;height:200px"><div id=s style="width:300px;height:200px;overflow:hidden"><div style="height:150px"></div><div style="anchor-name:--a;margin-left:100px;width:50px;height:20px"></div>
        \\    <div style="height:900px"></div></div><div id=x style="position:absolute;position-anchor:--a;width:40px;height:40px;position-area:${area};position-try-fallbacks:--p, --q"></div></div>`;
        \\};
    );
    // (Firefox leaves the first one below at the end, where it has no room.)
    for ([_]struct { []const u8, [4][]const u8 }{
        .{ "each('bottom')", .{ "95,110,60,40", "95,90,60,40", "105,50,40,40", "95,110,60,40" } },
        .{ "each('top')", .{ "105,110,40,40", "105,90,40,40", "50,20,50,40", "50,140,50,40" } },
    }) |one| {
        try page.run(one[0]);
        for ([_][]const u8{ "0", "20", "120", "0" }, one[1]) |to, wanted| {
            const ask = try std.fmt.allocPrint(testing.allocator, "s.scrollTop = {s}; at(x)", .{to});
            defer testing.allocator.free(ask);
            try expect(page, ask, wanted);
            // (A frame: "last successful" is what one had.)
            try page.settle();
        }
    }
    // What a script reads between two frames leaves nothing: above it has room for a moment, and is where it was before that again.
    try page.run("each('bottom'); s.scrollTop = 0;");
    try expect(page, "at(x)", "95,110,60,40");
    try page.settle();
    try expect(page, "s.scrollTop = 120; const between = at(x); s.scrollTop = 0; between + ' ' + at(x)", "105,50,40,40 95,110,60,40");
}

/// What a box stands by is what it had in the last frame, whether a script asked for any place by then or not
/// (css/css-anchor-position/last-successful-basic.html).
fn withoutARead() !void {
    for ([_][]const u8{ "position-try-fallbacks: flip-block", "position-try: flip-block", "position-try-fallbacks: --below" }) |way| for ([_]bool{ true, false }) |by_sheet| {
        errdefer std.debug.print("{s}, {s}\n", .{ way, if (by_sheet) "in a sheet" else "in a style attribute" });
        const page = try helpers.Page.open();
        defer page.close();
        const script = try std.fmt.allocPrint(testing.allocator,
            \\document.head.innerHTML = '<style>@position-try --below {{ position-area: bottom center }} #c {{ position: relative; width: 400px; height: 400px }} #a {{ position: absolute; top: 100px; left: 100px; width: 100px; height: 100px; anchor-name: --a }}' +
            \\  '#x {{ position: absolute; position-anchor: --a; position-area: top center; width: 100px; height: 200px; {s} }}</style>';
            \\document.body.innerHTML = '<div id=c><div id=a></div><div id=x style="{s}"></div></div>';
        , .{ if (by_sheet) way else "", if (by_sheet) "" else way });
        defer testing.allocator.free(script);
        try page.run(script);
        try page.settle();
        try page.settle();
        // Neither place has room now: it stays below.
        try page.run("a.style.top = '150px'");
        try page.settle();
        try page.settle();
        try expect(page, "String(x.offsetTop)", "200");
        try page.run("a.style.top = '200px'");
        try page.settle();
        try page.settle();
        try expect(page, "String(x.offsetTop)", "0");
    };
}

test "a box stands by what it had in the last frame, though nobody asked where it was (GitHub #2410)" {
    try helpers.onFreshThread(withoutARead);
}

test "a box without room takes the first named rule that has it (GitHub #2406)" {
    try helpers.onFreshThread(eachCase);
}

test "what a rule makes of a box is what is computed, and goes with the rule (GitHub #2406)" {
    try helpers.onFreshThread(changes);
}

test "a box that was placed by a rule takes another one after a scroll (GitHub #2406)" {
    try helpers.onFreshThread(scrolled);
}
