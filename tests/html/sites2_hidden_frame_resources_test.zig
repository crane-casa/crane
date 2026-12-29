//! What the styles of a page in a frame use is asked for when the frame has a box, and not before (GitHub #2235).
//!
//! Nothing in a frame that is not displayed has a box, so nobody sees an image or a font there: an element that is not displayed itself has no image asked
//! for, and CSS Fonts 4, 4.8.1 has fonts "only downloaded when used". Crane asked for them in such a frame, but where its page declared a transition or an
//! animation: there nothing told of an element that came (engine.zig `observeFrame`), its image was asked for only if something else had every element looked
//! at, and the check of a Debug build ended the browser. A news page has such frames for its ads.
//!
//! Asked of the browsers on December 29, 2026: Chrome 160 and Firefox 162 ask for nothing until the frame is shown, and for all that is used then; the WebKit
//! of Safari 27 asks for everything at once.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

/// The document `depth` frames down.
fn documentIn(page: Page, depth: usize) !*runtime.Instance {
    const navigables = dom.browser_state.existingNavigablesIn(page.browser.scope) orelse return error.NoNavigables;
    for (navigables.live.items) |context| {
        var above: usize = 0;
        var parent = context.parent;
        while (parent) |p| : (parent = p.parent) above += 1;
        if (above == depth) return @ptrCast(@alignCast(context.active_document orelse return error.NoDocument));
    }
    return error.NoFrame;
}

/// The names of the images that the styles of the document `depth` frames down asked for, `url(data:image/gif,<name>)` each, by the alphabet. OWNED.
fn askedIn(page: Page, depth: usize) ![]u8 {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(testing.allocator);
    const engine = dom.style.hooks.engineOf(try documentIn(page, depth)) orelse return error.NoStyleEngine;
    if (engine.resourceState()) |state| {
        var entries = state.cache.entries.valueIterator();
        while (entries.next()) |entry| if (entry.*.status != .wanted) {
            const url = entry.*.key.url;
            try names.append(testing.allocator, url[(std.mem.lastIndexOfScalar(u8, url, ',') orelse return error.NoName) + 1 ..]);
        };
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn before(_: void, one: []const u8, other: []const u8) bool {
            return std.mem.order(u8, one, other) == .lt;
        }
    }.before);
    return std.mem.join(testing.allocator, " ", names.items);
}

fn expectAsked(page: Page, depth: usize, when: []const u8, expected: []const u8) !void {
    const got = try askedIn(page, depth);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(expected, got) catch |err| {
        std.debug.print("{s}\n", .{when});
        return err;
    };
}

fn expectSaid(page: Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(expected, got) catch |err| {
        std.debug.print("{s}\n", .{source});
        return err;
    };
}

/// `change` in a task of its own, with all that it brings.
fn after(page: Page, change: []const u8) !void {
    var buffer: [1024]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "setTimeout(() => {{ {s}; }}, 0);", .{change}));
    try page.settle();
}

/// A page with a frame in a box that is not displayed: each element of the frame's has the image of its name, `add(name)` makes one, and its texts may need a
/// face of the sheet's. `more`: what else is in its sheet.
fn open(comptime more: []const u8) !Page {
    const page = try Page.open();
    errdefer page.close();
    try page.run("document.head.innerHTML = '<style>.gone { display: none }</style>'; document.body.innerHTML = '<div id=box class=gone><iframe id=f></iframe></div>'; " ++
        "f.srcdoc = `<style>" ++ more ++ " @font-face { font-family: Mine; src: url(data:font/woff,mine) } body { font-family: Mine } " ++
        "@font-face { font-family: Mine; src: url(data:font/woff,other); unicode-range: U+0400-04FF } " ++
        "#early { background: url(data:image/gif,early) } #late::before { content: ''; background: url(data:image/gif,late) } #more { background: url(data:image/gif,more) } #last { background: url(data:image/gif,last) }</style><p id=early>x</p>`; " ++
        "globalThis.add = (name) => { const d = f.contentDocument, e = d.createElement('p'); e.id = name; e.textContent = name; d.body.append(e); }; " ++
        "globalThis.faces = () => [...f.contentDocument.fonts].map((face) => face.status).join();");
    try page.settle();
    try expectSaid(page, "f.contentDocument.readyState", "complete");
    return page;
}

fn asksWhenItIsShown(comptime more: []const u8) !void {
    const page = try open(more);
    defer page.close();
    try expectAsked(page, 1, "the frame is not displayed", "");
    try expectSaid(page, "faces()", "unloaded,unloaded");
    // An element comes, with a text for which its font may be looked for.
    try after(page, "add('late')");
    try expectAsked(page, 1, "an element came to it", "");
    try expectSaid(page, "faces()", "unloaded,unloaded");
    // The fonts that it uses are there: it uses none.
    try after(page, "f.contentDocument.fonts.ready.then(() => { globalThis.ready = true; })");
    try expectSaid(page, "globalThis.ready + ' ' + f.contentDocument.fonts.status", "true loaded");

    try after(page, "box.className = ''");
    try expectAsked(page, 1, "it is displayed", "early late");
    try expectSaid(page, "faces().startsWith('unloaded')", "false");
    try expectSaid(page, "faces().endsWith('unloaded')", "true");
    try after(page, "add('more')");
    try expectAsked(page, 1, "an element came while it is", "early late more");

    // And no more once it is not displayed again, until it is: by a sheet this time, and nothing else of the page changes.
    try after(page, "document.styleSheets[0].insertRule('#f { display: none }')");
    try after(page, "add('last')");
    try expectAsked(page, 1, "it is not displayed any more", "early late more");
    try after(page, "document.styleSheets[0].deleteRule(0)");
    try expectAsked(page, 1, "it is displayed again", "early last late more");
}

fn inAPageThatDeclaresNoTransition() !void {
    try asksWhenItIsShown("");
}

fn inAPageThatDeclaresATransition() !void {
    try asksWhenItIsShown("#nobody { transition: opacity 1s }");
}

test "a frame that is not displayed asks for no image and no font until it is (GitHub #2235)" {
    try helpers.onFreshThread(inAPageThatDeclaresNoTransition);
}

test "a frame that is not displayed asks for nothing where its page declares a transition (GitHub #2235)" {
    try helpers.onFreshThread(inAPageThatDeclaresATransition);
}

/// The frame of the frame has a box in its own page, and that page has none.
fn inAFrameOfAFrame() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div id=box style=\"display: none\"><iframe id=f></iframe></div>'; " ++
        "f.srcdoc = `<iframe srcdoc=\"<style>p { background: url(data:image/gif,deep) }</style><p>x</p>\"></iframe>`;");
    try page.settle();
    try expectAsked(page, 2, "the frame around it is not displayed", "");
    try after(page, "box.style.display = 'block'");
    try expectAsked(page, 2, "the frame around it is displayed", "deep");
}

test "what is in a frame of a frame that is not displayed is asked for with it (GitHub #2235)" {
    try helpers.onFreshThread(inAFrameOfAFrame);
}
