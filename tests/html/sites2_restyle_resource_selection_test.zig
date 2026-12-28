//! GitHub #1928: a restyle of a page has no element looked at for the images and the fonts that its style names, but those whose images or fonts are others.
//!
//! A class on the body of a page, or a `:has()` that reads what an advertiser puts there, makes every style of the page again. The start page of a news site
//! has that a hundred times before its load event. Each time the next frame looked at every element for what its style uses of images and fonts, for more had
//! a new style than a list is kept of; and to look at one that is not displayed it made its style, and that of everything in it, which nobody else ever asked
//! for: 6,300 of 12,500 elements, the menus and the icons, a third of all styles that were made.
//!
//! No browser does either. Blink asks for an element's images where its style is made (StyleResolver::ResolveStyle), Gecko where a style is put in the place of
//! another one, which it compares (nsStyleBackground::TriggerImageLoads and its like, layout/style/nsStyleStruct.cpp), WebKit where a box is given its style
//! (Style::loadPendingResources, rendering/RenderElement.cpp); and none of the three makes a style below `display: none`.
//!
//! - Counted: the styles that are made, and those that are looked at, after a restyle of everything.
//! - Guarded: that each picture and each face that a restyle does bring is asked for, one that a pseudo-element has too, and what is in a menu once it opens.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const resource_loading = dom.style.engine.resource_loading;

const Page = helpers.Page;

/// `fill(shown, hidden)`: so many elements that are shown, and so many in a menu that is not; a picture, and a face for letters that no text has, so that the
/// page's styles are looked at for both. `.on *` names nothing of either.
const setup =
    \\document.head.innerHTML = `<style>
    \\  @font-face { font-family: Other; src: url(data:font/woff2;base64,AAAA); unicode-range: U+0400-04FF } body { font-family: Other, serif }
    \\  .pic { background-image: url(data:image/png;base64,AAAA) } .on * { outline-offset: 1px } .quote::before { content: "q" } .on .quote::before { color: red }
    \\  @font-face { font-family: Late; src: url(data:font/woff2;base64,AAAB) } @font-face { font-family: Menu; src: url(data:font/woff2;base64,AAAC) }
    \\  .on .p1 { background-image: url(data:image/png;base64,AAA1) } .on .p2::before { content: url(data:image/png;base64,AAA2) } .on .p3 { cursor: url(data:image/png;base64,AAA3), auto }
    \\  .on .late { font-family: Late } .m1 { background-image: url(data:image/png;base64,AAA5); font-family: Menu }
    \\</style>`;
    \\globalThis.fill = (shown, hidden) => { document.body.innerHTML = '<p class=pic>x</p><p class=quote>y</p><nav style="display: none"><p class=m1>menu</p>' + '<p><i>z</i></p>'.repeat(hidden / 2) + '</nav>' + '<p><i>z</i></p>'.repeat(shown / 2); };
    \\globalThis.faces = () => [...document.fonts].filter((f) => f.status !== 'unloaded').map((f) => f.family).join();
;

fn documentOf(page: Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

/// The styles that were looked at so far for what they use.
fn reads(page: Page) !usize {
    return resource_loading.selectionReadsForTest(documentOf(page)) orelse error.NoSelection;
}

/// How many images the page's styles asked for.
fn images(page: Page) !usize {
    const engine = dom.style.hooks.engineOf(documentOf(page)) orelse return error.NoStyleEngine;
    return (engine.resourceState() orelse return error.NoSelection).cache.count();
}

fn rest(page: Page) !void {
    for (0..3) |_| try page.settle();
}

fn expectFaces(page: Page, want: []const u8) !void {
    const got = try page.evaluate("faces()");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

/// The styles that are made, and those that are looked at, by a class on the body, a read of a size and the frames after it.
fn restyled(page: Page) ![2]usize {
    try rest(page);
    const looked = try reads(page);
    const made = dom.animations.effect_stack.nextStyleSerial(documentOf(page).ctx);
    try page.run("document.body.classList.toggle('on'); document.body.offsetWidth;");
    try rest(page);
    return .{ dom.animations.effect_stack.nextStyleSerial(documentOf(page).ctx) - made, try reads(page) - looked };
}

fn whatIsHidden() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(setup ++ " fill(200, 6000);");
    for (0..3) |i| {
        const made, _ = try restyled(page);
        // The body, what is shown in it, the menu itself, and a pseudo-element or two.
        if (made > 230) std.debug.print("restyle {d}: {d} styles made, with 200 elements shown and 6,000 in a menu that is not\n", .{ i, made });
        try testing.expect(made > 200 and made <= 230);
    }
}

test "a look for images and fonts makes no style of what is not shown" {
    try helpers.onFreshThread(whatIsHidden);
}

fn whatIsShown() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(setup ++ " fill(6000, 0);");
    for (0..3) |i| {
        const made, const looked = try restyled(page);
        if (looked > 20) std.debug.print("restyle {d}: {d} styles made, {d} looked at for images and fonts, and none names another one\n", .{ i, made, looked });
        try testing.expect(made > 6000 and looked <= 20);
    }
}

test "a restyle of a page that brings no image and no font has no element looked at for them" {
    try helpers.onFreshThread(whatIsShown);
}

/// In a small page, where a Debug build looks at every element after each look, and in one that is too large for that.
fn whatItBrings() !void {
    for ([_][]const u8{ "fill(200, 200);", "fill(6000, 400);" }) |filled| {
        errdefer std.debug.print("in {s}\n", .{filled});
        const page = try Page.open();
        defer page.close();
        try page.run(setup);
        // (A sheet that gives a ::first-line a picture has every block looked at: nobody makes the style of one because another rule is for it.)
        try page.run("document.head.insertAdjacentHTML('beforeend', '<style>.on .p4::first-line { background-image: url(data:image/png;base64,AAA4) }</style>');");
        try page.run(filled);
        try page.run("document.body.insertAdjacentHTML('beforeend', '<p class=p1>1</p><p class=p2>2</p><p class=p3>3</p><p class=p4>4</p><p class=late>5</p>');");
        try rest(page);
        try testing.expectEqual(@as(usize, 1), try images(page));
        try expectFaces(page, "");
        _ = try restyled(page);
        try testing.expectEqual(@as(usize, 5), try images(page));
        try expectFaces(page, "Late");
        // The menu opens, and what is in it is shown.
        try page.run("document.querySelector('nav').style.display = 'block';");
        try rest(page);
        try testing.expectEqual(@as(usize, 6), try images(page));
        try expectFaces(page, "Late,Menu");
    }
}

test "each image and each face that a restyle brings is asked for, and what is in a menu once it opens" {
    try helpers.onFreshThread(whatItBrings);
}

/// An image that is asked for once the element is shown, with the style that it had: a slot's own child, when nothing is in the slot any more, and a child of a
/// host, when a slot comes for it. (Texts and their fonts: bst598_shown_later_test.zig.)
fn whatIsShownLater() !void {
    for ([_]struct { before: []const u8, show: []const u8 }{
        .{ .before = "host.attachShadow({ mode: 'open' }).innerHTML = '<style>.own { background-image: url(data:image/png;base64,AAA6) }</style><slot><p class=own>1</p></slot>'; host.append('in the slot'); getComputedStyle(host.shadowRoot.querySelector('.own')).color;", .show = "host.textContent = '';" },
        .{ .before = "document.head.insertAdjacentHTML('beforeend', '<style>.own { background-image: url(data:image/png;base64,AAA6) }</style>'); host.innerHTML = '<p class=own>1</p>'; getComputedStyle(host.firstChild).color; host.attachShadow({ mode: 'open' });", .show = "host.shadowRoot.innerHTML = '<slot></slot>';" },
    }) |way| {
        errdefer std.debug.print("{s}\n", .{way.show});
        const page = try Page.open();
        defer page.close();
        try page.run(setup ++ " fill(20, 0); document.body.insertAdjacentHTML('beforeend', '<div id=host></div>');");
        try page.run(way.before);
        try rest(page);
        try testing.expectEqual(@as(usize, 1), try images(page));
        try page.run(way.show);
        try rest(page);
        try testing.expectEqual(@as(usize, 2), try images(page));
    }
}

test "an image is asked for once its element is shown with the style that it had" {
    try helpers.onFreshThread(whatIsShownLater);
}
