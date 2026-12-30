//! What the look for pictures after a frame reads of styles that the update before it has made (GitHub #1975): nothing for a class that changes a colour, with
//! a transition or without one, and the new elements alone where a component comes with a style sheet of its own.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

/// A page with a thousand elements and one picture, whose styles were read.
const page_start =
    \\document.head.insertAdjacentHTML('beforeend', '<style>.pictured { background-image: url(data:image/png;base64,AAAA) } .red { color: rgb(200, 0, 0) } .slow { transition: color 0.1s } .slow.red { color: rgb(200, 0, 0) }</style>');
    \\document.body.innerHTML = '<p class="pictured"></p>' + '<div><b>x</b></div>'.repeat(500);
    \\globalThis.one = document.querySelectorAll('div')[250];
    \\getComputedStyle(one).color;
;

/// How many styles the looks read for `change` until the page had nothing more to do.
fn readFor(page: Page, change: []const u8) !u64 {
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try page.run(change);
    try page.settle();
    return counts.picture_styles;
}

const changes = [_]struct { what: []const u8, change: []const u8, most: u64 }{
    .{ .what = "a class with another colour", .change = "one.className = 'red'", .most = 0 },
    .{ .what = "and without it", .change = "one.className = ''", .most = 0 },
    .{ .what = "a class with a transition of the colour", .change = "one.className = 'slow'; getComputedStyle(one).color; one.className = 'slow red'", .most = 0 },
    .{ .what = "a component with a sheet of its own", .change = "{ const host = document.body.appendChild(document.createElement('section')); host.attachShadow({ mode: 'open' }).innerHTML = '<style>i { color: rgb(0, 9, 0) } i.toggle { background-image: url(data:image/png;base64,BBBB) }</style><i>x</i><i class=toggle>y</i>'; }", .most = 8 },
    .{ .what = "another of its kind", .change = "{ const host = document.body.appendChild(document.createElement('section')); host.attachShadow({ mode: 'open' }).innerHTML = '<style>i { color: rgb(0, 9, 0) } i.toggle { background-image: url(data:image/png;base64,BBBB) }</style><i>x</i><i class=toggle>y</i>'; }", .most = 8 },
};

fn readsOfTheLook() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(page_start);
    try page.settle();
    var off: usize = 0;
    for (changes) |row| {
        const most = try readFor(page, row.change);
        if (most <= row.most) continue;
        std.debug.print("{s}: the looks read {d} styles\n", .{ row.what, most });
        off += 1;
    }
    try testing.expectEqual(0, off);
}

test "the look for pictures reads no style for a colour, and those of a new component alone" {
    try helpers.onFreshThread(readsOfTheLook);
}

/// The first picture of a page, brought by a component's own sheet: the thousand elements around it can have none by that.
fn firstPicture() !void {
    const adopted =
        \\{ const sheet = new CSSStyleSheet(); sheet.replaceSync('i.toggle { background-image: url(data:image/png;base64,BBBB) }');
        \\  const host = document.body.appendChild(document.createElement('section')); const root = host.attachShadow({ mode: 'open' }); root.innerHTML = '<i>x</i><i class=toggle>y</i>'; root.adoptedStyleSheets = [sheet]; }
    ;
    // A component in another, whose own tree is in place before its sheet is.
    const nested =
        \\{ const outer = document.body.appendChild(document.createElement('section')).attachShadow({ mode: 'open' }); outer.innerHTML = '<div><p><slot></slot></p></div>'; outer.host.append('light');
        \\  const inner = outer.querySelector('p').attachShadow({ mode: 'open' }); inner.innerHTML = '<ul><li>x</li></ul><slot></slot>'; getComputedStyle(inner.querySelector('li')).color;
        \\  inner.append(Object.assign(document.createElement('style'), { textContent: 'li { list-style-image: url(data:image/png;base64,BBBB) } ::slotted(slot) { background-image: url(data:image/png;base64,CCCC) }' })); }
    ;
    var off: usize = 0;
    for ([_][]const u8{ changes[3].change, adopted, nested }, [_]usize{ 1, 1, 2 }) |change, pictures| {
        const page = try Page.open();
        defer page.close();
        try page.run("document.body.innerHTML = '<div><b>x</b></div>'.repeat(500); getComputedStyle(document.body).color;");
        try page.settle();
        const read = try readFor(page, change);
        const state = dom.style.hooks.engineOf(page.browser.current_context.?.document_instance.?).?.resourceState() orelse return error.NoSelection;
        if (read <= 40 and state.cache.count() == pictures) continue;
        std.debug.print("{d} styles read, {d} pictures asked for by: {s}\n", .{ read, state.cache.count(), change });
        off += 1;
    }
    try testing.expectEqual(0, off);
}

test "a component's own sheet with the page's first picture has the component looked at, and not the page" {
    try helpers.onFreshThread(firstPicture);
}
