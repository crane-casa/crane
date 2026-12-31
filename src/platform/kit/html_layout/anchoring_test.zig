//! What a scrolled place is held by when its contents change (anchoring.zig; CSS Scroll Anchoring 1; GitHub #2249).

const std = @import("std");
const platform = @import("platform");
const test_page = @import("test_page.zig");
const test_tree = @import("test_tree.zig");

const testing = std.testing;
const LayoutNode = platform.LayoutNode;
const Page = test_page.Page;
const TestTree = test_tree.TestTree;

const box = "<div t=s style=\"height: 200px; width: 300px; overflow: auto\">";
const above = "<div t=a style=\"height: 50px\"></div><div t=b style=\"height: 50px\"></div>";
const seen = "<div t=p1 style=\"height: 100px\">1</div><div t=p2 style=\"height: 100px\">2</div><div t=p3 style=\"height: 100px\">3</div>";
const below = "<div t=p4 style=\"height: 100px\"></div><div t=p5 style=\"height: 100px\"></div><div t=p6 style=\"height: 100px\"></div>";
const plain = box ++ above ++ seen ++ below ++ "</div>";
const grows: []const Says = &.{.{ "a", "height: 90px" }};

/// An element's name, and what its style says more.
const Says = struct { []const u8, []const u8 };

const Case = struct {
    what: []const u8,
    page: []const u8 = plain,
    /// How far `s` is scrolled, and to where what comes then moves that.
    from: f64 = 170,
    to: f64,
    says: []const Says,
    /// A second change, once the first was read.
    then: []const Says = &.{},
    /// How often the page is told that a layout scrolled something.
    told: u64 = 1,
};

fn say(page: *Page, says: []const Says) !void {
    for (says) |one| {
        const node = page.node(one[0]);
        const n = page.tree.at(node);
        try test_page.Style.read(page.grids.allocator(), &n.style, one[1], &page.tree.at(n.parent).style);
        _ = page.layout.invalidate(TestTree.document, .{ .id = node }, .style, .none);
    }
}

fn expectHeld(cases: []const Case) !void {
    var failed: usize = 0;
    for (cases) |case| {
        var page = try Page.init(case.page, "");
        defer page.deinit();
        const s: LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(s.id);
        page.layout.setScrollPosition(TestTree.document, s, .{ .x = 0, .y = case.from }, .instant);
        page.tree.scrolled_by_layout = 0;
        try say(&page, case.says);
        if (case.then.len != 0) {
            _ = page.layout.scrollPosition(TestTree.document, s);
            try say(&page, case.then);
        }
        const at = page.layout.scrollPosition(TestTree.document, s).y;
        if (at == case.to and page.tree.scrolled_by_layout == case.told) continue;
        failed += 1;
        std.debug.print("{s}: at {d}, told {d}; want {d}, {d}\n", .{ case.what, at, page.tree.scrolled_by_layout, case.to, case.told });
    }
    try testing.expectEqual(@as(usize, 0), failed);
}

test "what is seen in a scroll container stays where it is when something above it has another size, comes or goes (CSS Scroll Anchoring 1 2.2; as Chrome 160, Firefox 162 and Safari 27.3)" {
    try expectHeld(&.{
        .{ .what = "grows above", .says = grows, .to = 210 },
        .{ .what = "shrinks above", .says = &.{.{ "a", "height: 20px" }}, .to = 140 },
        .{ .what = "goes above", .says = &.{.{ "a", "display: none" }}, .to = 120 },
        .{ .what = "comes above", .page = box ++ "<div t=a style=\"height: 25px; display: none\"></div>" ++ above ++ seen ++ below ++ "</div>", .says = &.{.{ "a", "display: block" }}, .to = 195 },
        .{ .what = "a margin above", .says = &.{.{ "b", "margin-bottom: 15px" }}, .to = 185 },
        .{ .what = "grows in view", .says = &.{.{ "p2", "height: 130px" }}, .to = 170, .told = 0 },
        .{ .what = "the first in part grows", .says = &.{.{ "p1", "height: 130px" }}, .to = 170, .told = 0 },
        .{ .what = "grows below", .says = &.{.{ "p5", "height: 130px" }}, .to = 170, .told = 0 },
        // The first of what is left is the anchor then. (Where that takes the container past its beginning it is told of twice, and the page hears of it once.)
        .{ .what = "the first that is seen goes", .says = &.{.{ "p1", "display: none" }}, .to = 70 },
        .{ .what = "the first that is seen goes, and one above grows", .says = &.{ .{ "a", "height: 90px" }, .{ "p1", "display: none" } }, .to = 110 },
        .{ .what = "the first two that are seen go", .says = &.{ .{ "p1", "display: none" }, .{ "p2", "display: none" } }, .to = 0, .told = 2 },
        .{ .what = "what it is in goes, once one above grew", .page = box ++ "<div t=o>" ++ above ++ "<div style=\"height: 100px\"></div></div><div style=\"height: 100px\"></div>" ++ below ++ "</div>", .says = grows, .then = &.{.{ "o", "display: none" }}, .to = 0, .told = 3 },
        .{ .what = "grows, is read, and grows more", .says = grows, .then = &.{.{ "a", "height: 100px" }}, .to = 220, .told = 2 },
        .{ .what = "grows, and is as it was", .says = grows, .then = &.{.{ "a", "height: 50px" }}, .to = 170, .told = 2 },
        .{ .what = "at its beginning", .from = 0, .says = grows, .to = 0, .told = 0 },
        .{ .what = "less than that is there to scroll", .says = &.{ .{ "a", "height: 0" }, .{ "p6", "display: none" }, .{ "p5", "display: none" }, .{ "p4", "display: none" } }, .to = 120 },
        .{ .what = "the first of what is seen is a float", .page = box ++ above ++ "<div style=\"float: left; height: 100px; width: 9px\"></div><div style=\"height: 500px\"></div></div>", .says = grows, .to = 210 },
        .{ .what = "a line of a text", .page = box ++ above ++ "<div style=\"font-size: 40px; line-height: 1\">aaaaaa aaaaaa aaaaaa aaaaaa aaaaaa aaaaaa aaaaaa aaaaaa aaaaaa aaaaaa</div></div>", .says = grows, .to = 210 },
    });
}

test "what is seen first leaves the tree, and is elsewhere in it by the next layout or nowhere: the next that is seen stays where it is (GitHub #2249; as Chrome 160, Firefox 162 and Safari 27.3)" {
    for ([_]enum { nowhere, elsewhere, first_of_two }{ .nowhere, .elsewhere, .first_of_two }) |way| {
        var page = try Page.init(plain, "");
        defer page.deinit();
        const s: LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(s.id);
        page.layout.setScrollPosition(TestTree.document, s, .{ .x = 0, .y = 170 }, .instant);
        const child = page.node("p1");
        page.tree.remove(child);
        _ = page.layout.invalidate(TestTree.document, s, .removed, .{ .id = child });
        if (way == .elsewhere) {
            try page.tree.insertBefore(s.id, child, 0);
            _ = page.layout.invalidate(TestTree.document, s, .inserted, .{ .id = child });
        }
        if (way == .first_of_two) try say(&page, grows);
        try testing.expectEqual(@as(f64, if (way == .first_of_two) 110 else 70), page.layout.scrollPosition(TestTree.document, s).y);
    }
}

test "nothing follows where what moved is moved by a style of its own or of what is around it, or where a box left the flow (CSS Scroll Anchoring 1 2.2.2)" {
    try expectHeld(&.{
        .{ .what = "its margin", .says = &.{ .{ "a", "height: 90px" }, .{ "p1", "margin-top: 4px" }, .{ "p2", "margin-top: 4px" } }, .to = 170, .told = 0 },
        .{ .what = "its position", .says = &.{ .{ "a", "height: 90px" }, .{ "p1", "position: relative" }, .{ "p2", "position: relative" } }, .to = 170, .told = 0 },
        .{ .what = "its height", .says = &.{ .{ "a", "height: 90px" }, .{ "p1", "height: 101px" }, .{ "p2", "height: 101px" } }, .to = 170, .told = 0 },
        .{ .what = "a padding of the container", .says = &.{ .{ "a", "height: 90px" }, .{ "s", "padding-top: 10px" } }, .to = 170, .told = 0 },
        .{ .what = "one above leaves the flow", .says = &.{ .{ "a", "height: 90px" }, .{ "b", "position: absolute" } }, .to = 170, .told = 0 },
        .{ .what = "one below leaves the flow", .says = &.{ .{ "a", "height: 90px" }, .{ "p6", "position: absolute" } }, .to = 170, .told = 0 },
        .{ .what = "one comes back to it", .page = box ++ above ++ seen ++ "<div t=o style=\"position: absolute; height: 9px\"></div>" ++ below ++ "</div>", .says = &.{ .{ "a", "height: 90px" }, .{ "o", "position: static" } }, .to = 170, .told = 0 },
        .{ .what = "one of another container leaves the flow", .page = plain ++ "<div t=o></div>", .says = &.{ .{ "a", "height: 90px" }, .{ "o", "position: absolute" } }, .to = 210 },
        .{ .what = "one above is moved from its place", .says = &.{ .{ "a", "height: 90px" }, .{ "b", "position: relative; top: 5px" } }, .to = 210 },
        .{ .what = "the container says none", .says = &.{ .{ "a", "height: 90px" }, .{ "s", "overflow-anchor: none" } }, .to = 170, .told = 0 },
        .{ .what = "the next change is followed again", .says = &.{ .{ "a", "height: 90px" }, .{ "p1", "margin-top: 4px" }, .{ "p2", "margin-top: 4px" } }, .then = &.{.{ "a", "height: 100px" }}, .to = 180 },
    });
}

test "the anchor is the first that is seen as a whole, or in one that is seen in part, among what is not left out (CSS Scroll Anchoring 1 2.1)" {
    // Which box that is, is seen by what grows before it. (Those that grow are none themselves.)
    const x = "<div t=x style=\"height: 10px; overflow-anchor: none\"></div>";
    const y = "<div t=y style=\"height: 10px; overflow-anchor: none\"></div>";
    const both: []const Says = &.{ .{ "x", "height: 30px" }, .{ "y", "height: 60px" } };
    const small = "<div style=\"height: 40px\"></div>";
    const positioned = "<div t=s style=\"height: 200px; width: 300px; overflow: auto; position: relative\">" ++ above;
    const in_view = "<div style=\"position: absolute; top: 200px; height: 9px; width: 9px\"></div>";
    try expectHeld(&.{
        .{ .what = "in one seen in part, what is seen as a whole", .page = box ++ above ++ "<div style=\"height: 300px\">" ++ x ++ small ++ small ++ y ++ "</div>" ++ below ++ "</div>", .from = 145, .says = both, .to = 165 },
        .{ .what = "in one seen in part, with nothing in it", .page = box ++ above ++ x ++ "<div style=\"height: 300px\"></div>" ++ y ++ below ++ "</div>", .from = 145, .says = both, .to = 165 },
        .{ .what = "one that says none is passed", .page = box ++ above ++ x ++ "<div style=\"height: 300px; overflow-anchor: none\">" ++ small ++ "</div>" ++ y ++ below ++ "</div>", .from = 345, .says = both, .to = 415 },
        .{ .what = "what is in one that says none is passed too", .page = box ++ above ++ "<div style=\"overflow-anchor: none\">" ++ x ++ "<div style=\"height: 300px; overflow-anchor: auto\"></div></div>" ++ y ++ below ++ "</div>", .from = 345, .says = both, .to = 415 },
        .{ .what = "one that sticks is passed", .page = box ++ above ++ "<div style=\"height: 20px; position: sticky; top: 0\"></div>" ++ x ++ small ++ y ++ below ++ "</div>", .from = 125, .says = both, .to = 145 },
        .{ .what = "one positioned by what is around the container is passed", .page = box ++ above ++ "<div style=\"position: absolute; top: 110px; height: 40px; width: 40px\"></div>" ++ x ++ small ++ y ++ below ++ "</div>", .from = 105, .says = both, .to = 125 },
        .{ .what = "one that is positioned in the container is looked at, wherever it stands among its boxes", .page = positioned ++ "<div>" ++ in_view ++ "</div>" ++ x ++ small ++ y ++ below ++ "</div>", .from = 125, .says = both, .to = 125, .told = 0 },
        .{ .what = "but in one that clips, out of view", .page = positioned ++ "<div style=\"overflow: hidden\">" ++ in_view ++ "</div>" ++ x ++ small ++ y ++ below ++ "</div>", .from = 125, .says = both, .to = 145 },
        .{ .what = "what an inner container has is its own", .page = box ++ above ++ x ++ "<div style=\"height: 300px; overflow: auto\">" ++ y ++ "<div style=\"height: 900px\"></div></div>" ++ below ++ "</div>", .from = 145, .says = both, .to = 165 },
        .{ .what = "what one has that scrolls nothing is looked at", .page = box ++ above ++ "<div style=\"overflow: auto\">" ++ x ++ "<div style=\"height: 300px\"></div>" ++ y ++ "</div>" ++ below ++ "</div>", .from = 145, .says = both, .to = 165 },
    });
}

test "a page is held by what is seen of it, a vertical one along its blocks; one that nobody scrolled asks nothing" {
    var page = try Page.init(above ++ seen ++ below ++ "<div style=\"height: 900px\"></div>", "");
    defer page.deinit();
    const document = TestTree.document;
    _ = try page.bounds(page.node("p1"));
    try say(&page, grows);
    _ = try page.bounds(page.node("p1"));
    try testing.expectEqual(@as(u64, 0), page.tree.hints_asked);
    try testing.expectEqual(@as(usize, 0), page.layout.documents.get(document.id).?.anchors.were_out.count());
    page.layout.setScrollPosition(document, document, .{ .x = 0, .y = 170 }, .instant);
    const before = try page.bounds(page.node("p2"));
    try say(&page, &.{.{ "a", "height: 20px" }});
    // Whoever is asked first says it as it is then.
    try testing.expectEqual(before, try page.bounds(page.node("p2")));
    try testing.expectEqual(platform.Point{ .x = 0, .y = 100 }, page.layout.scrollPosition(document, document));
    try testing.expectEqual(@as(u64, 1), page.tree.hints_asked);
    try testing.expectEqual(@as(u64, 1), page.tree.scrolled_by_layout);
    // It stays the anchor until somebody scrolls.
    try say(&page, &.{.{ "a", "height: 30px" }});
    try testing.expectEqual(platform.Point{ .x = 0, .y = 110 }, page.layout.scrollPosition(document, document));
    try testing.expectEqual(@as(u64, 1), page.tree.hints_asked);
    page.layout.setScrollPosition(document, document, .{ .x = 0, .y = 200 }, .instant);
    try say(&page, &.{.{ "p1", "height: 50px" }});
    try testing.expectEqual(platform.Point{ .x = 0, .y = 150 }, page.layout.scrollPosition(document, document));
    try testing.expectEqual(@as(u64, 2), page.tree.hints_asked);
    // A question for the position lays nothing out that is as it was.
    const passes = page.layout.passes;
    _ = page.layout.scrollPosition(document, document);
    try testing.expectEqual(passes, page.layout.passes);
}

test "all that a page has goes and comes anew, and the next that comes above it is followed (WPT css-scroll-anchoring/dirty-contents-reselect-anchor)" {
    var page = try Page.init("<div t=c><div t=a style=\"height: 1000px\"></div><div t=b style=\"height: 50px\"></div><div t=d style=\"height: 1000px\"></div></div><div t=l style=\"height: 9px\"></div>", "");
    defer page.deinit();
    const document = TestTree.document;
    _ = try page.bounds(page.node("a"));
    page.layout.setScrollPosition(document, document, .{ .x = 0, .y = 1000 }, .instant);
    const c = page.node("c");
    for ([_][]const u8{ "a", "b", "d" }) |name| {
        page.tree.remove(page.node(name));
        _ = page.layout.invalidate(document, .{ .id = c }, .removed, .{ .id = page.node(name) });
    }
    var style = test_tree.block();
    for ([_]f64{ 1000, 50, 1000 }) |height| {
        style.height = .fixed(height);
        _ = page.layout.invalidate(document, .{ .id = c }, .inserted, .{ .id = try page.tree.element(c, "div", style) });
    }
    try testing.expectEqual(platform.Point{ .x = 0, .y = 1000 }, page.layout.scrollPosition(document, document));
    const above_all = try page.tree.element(c, "div", style);
    page.tree.remove(above_all);
    try page.tree.insertBefore(c, above_all, page.tree.at(c).children.items[0]);
    _ = page.layout.invalidate(document, .{ .id = c }, .inserted, .{ .id = above_all });
    try testing.expectEqual(platform.Point{ .x = 0, .y = 2000 }, page.layout.scrollPosition(document, document));
}

test "a page whose frame is not displayed is where it was when the frame is displayed again, and one whose root is not is at its beginning" {
    for ([_]bool{ true, false }) |is_frame| {
        var page = try Page.init(plain ++ "<div t=z style=\"height: 3000px\"></div>", "");
        defer page.deinit();
        const document = TestTree.document;
        _ = try page.bounds(page.node("z"));
        page.layout.setScrollPosition(document, document, .{ .x = 0, .y = 700 }, .instant);
        const html = page.tree.at(document.id).children.items[0];
        const viewport = page.tree.viewport;
        const shown = page.tree.at(html).style.display;
        for ([_]bool{ true, false }) |hides| {
            page.tree.at(html).style.display = if (hides) .{ .box = .none } else shown;
            page.tree.viewport = if (hides and is_frame) .{} else viewport;
            page.tree.document_revision += 1;
            page.layout.makeCurrent(document);
        }
        try testing.expectEqual(platform.Point{ .x = 0, .y = if (is_frame) 700 else 0 }, page.layout.scrollPosition(document, document));
    }
}

test "what is under a scroll-padding is not looked at, and what is edited is the anchor before all else (CSS Scroll Anchoring 1 2.1)" {
    const html = box ++ above ++ "<div t=p1 style=\"height: 40px\"></div><div t=x style=\"height: 10px; overflow-anchor: none\"></div><div t=p2 style=\"height: 40px\"></div>" ++
        "<div t=y style=\"height: 10px; overflow-anchor: none\"></div><div t=e style=\"height: 40px\"></div>" ++ below ++ "</div>";
    for ([_]struct { platform.AnchorHints, f64 }{
        .{ .{}, 100 },
        .{ .{ .padding = .{ 45, 0, 0, 0 } }, 130 },
        .{ .{ .preferred = .{ .id = 1 } }, 180 },
    }) |case| {
        var page = try Page.init(html, "");
        defer page.deinit();
        page.tree.hints = case[0];
        if (case[0].preferred.id != 0) page.tree.hints.preferred = .{ .id = page.node("e") };
        const s: LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(s.id);
        page.layout.setScrollPosition(TestTree.document, s, .{ .x = 0, .y = 100 }, .instant);
        try say(&page, &.{ .{ "x", "height: 40px" }, .{ "y", "height: 60px" } });
        try testing.expectEqual(case[1], page.layout.scrollPosition(TestTree.document, s).y);
    }
}

test "with the blocks from right to left, from left to right or from below, a container is held along them" {
    for ([_]struct { []const u8, platform.Point, platform.Point }{
        .{ "writing-mode: vertical-lr", .{ .x = 170 }, .{ .x = 210 } },
        .{ "writing-mode: vertical-rl", .{ .x = -170 }, .{ .x = -210 } },
        // Not along its lines.
        .{ "display: flex", .{ .x = 170 }, .{ .x = 170 } },
        .{ "display: flex; flex-direction: column-reverse", .{ .y = -170 }, .{ .y = -210 } },
    }) |case| {
        const html = try std.mem.concat(testing.allocator, u8, &.{
            "<div t=s style=\"height: 200px; width: 200px; overflow: auto; ",  case[0],                                                               "\"><div t=a style=\"flex: none; height: 50px; width: 50px\"></div>",
            "<div t=b style=\"flex: none; height: 50px; width: 50px\"></div>", "<div t=p1 style=\"flex: none; height: 100px; width: 100px\"></div>",  "<div style=\"flex: none; height: 100px; width: 100px\"></div>",
            "<div style=\"flex: none; height: 100px; width: 100px\"></div>",   "<div style=\"flex: none; height: 900px; width: 900px\"></div></div>",
        });
        defer testing.allocator.free(html);
        var page = try Page.init(html, "");
        defer page.deinit();
        const s: LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(s.id);
        page.layout.setScrollPosition(TestTree.document, s, case[1], .instant);
        try testing.expectEqual(case[1], page.layout.scrollPosition(TestTree.document, s));
        try say(&page, &.{.{ "a", "width: 90px; height: 90px" }});
        try testing.expectEqual(case[2], page.layout.scrollPosition(TestTree.document, s));
    }
}

test "a line of a text in vertical lines holds its container when lines come before it (WPT css-scroll-anchoring/text-anchor-in-vertical-rl)" {
    for ([_]struct { []const u8, f64 }{ .{ "vertical-rl", -1 }, .{ "vertical-lr", 1 } }) |case| {
        const html = try std.mem.concat(testing.allocator, u8, &.{
            "<div t=s style=\"writing-mode: ",                                                                                                                           case[0],                                                       "; overflow: auto; width: 300px; height: 300px\"><div style=\"width: 300px\"></div>",
            "<div style=\"width: 400px; font-size: 16px; line-height: 25px\"> <span t=a style=\"display: none\">FAIL<br>FAIL<br>FAIL<br>FAIL<br></span> line<br></div>", "<div t=b style=\"display: none; width: 300px\"></div></div>",
        });
        defer testing.allocator.free(html);
        var page = try Page.init(html, "");
        defer page.deinit();
        const s: LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(s.id);
        page.layout.setScrollPosition(TestTree.document, s, .{ .x = 300 * case[1], .y = 0 }, .instant);
        try testing.expectEqual(300 * case[1], page.layout.scrollPosition(TestTree.document, s).x);
        try say(&page, &.{ .{ "a", "display: inline" }, .{ "b", "display: block" } });
        try testing.expectEqual(400 * case[1], page.layout.scrollPosition(TestTree.document, s).x);
    }
}

test "without the memory for an anchor a container stays where it was scrolled to, and nothing is kept" {
    var at: usize = 0;
    var stayed: usize = 0;
    while (true) : (at += 1) {
        errdefer std.debug.print("allocation {d}\n", .{at});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var page = try Page.init(plain, "");
        defer page.deinit();
        page.layout.allocator = failing.allocator();
        const s: LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(s.id);
        page.layout.setScrollPosition(TestTree.document, s, .{ .x = 0, .y = 170 }, .instant);
        try say(&page, grows);
        failing.fail_index = failing.alloc_index + at;
        _ = page.layout.scrollPosition(TestTree.document, s);
        failing.fail_index = std.math.maxInt(usize);
        const y = page.layout.scrollPosition(TestTree.document, s).y;
        if (y == 170) stayed += 1 else try testing.expectEqual(@as(f64, 210), y);
        if (!failing.has_induced_failure) break;
    }
    try testing.expect(stayed != 0 and stayed < at);
}

test "a container that gets another size keeps what is seen by the side where its blocks begin, the right one with `writing-mode: vertical-rl` (GitHub #2360; Chrome 159, Firefox 162 and Safari 27.3)" {
    const Row = struct { style: []const u8, from: f64, to: f64, was: platform.Point, now: platform.Point };
    for ([_]Row{
        .{ .style = "writing-mode: vertical-lr", .from = 300, .to = 100, .was = .{ .x = 100, .y = 0 }, .now = .{ .x = 100, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 100, .to = 300, .was = .{ .x = 100, .y = 0 }, .now = .{ .x = 100, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 300, .to = 240, .was = .{ .x = 100, .y = 0 }, .now = .{ .x = 100, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 300, .to = 100, .was = .{ .x = 130, .y = 0 }, .now = .{ .x = 130, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 100, .to = 300, .was = .{ .x = 130, .y = 0 }, .now = .{ .x = 130, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 300, .to = 240, .was = .{ .x = 130, .y = 0 }, .now = .{ .x = 130, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 300, .to = 100, .was = .{ .x = 330, .y = 0 }, .now = .{ .x = 330, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 100, .to = 300, .was = .{ .x = 330, .y = 0 }, .now = .{ .x = 330, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr", .from = 300, .to = 240, .was = .{ .x = 330, .y = 0 }, .now = .{ .x = 330, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 300, .to = 100, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -100, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 100, .to = 300, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -100, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 300, .to = 240, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -100, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 300, .to = 100, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -130, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 100, .to = 300, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -130, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 300, .to = 240, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -130, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 300, .to = 100, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -330, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 100, .to = 300, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -330, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl", .from = 300, .to = 240, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -330, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 300, .to = 100, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -100, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 100, .to = 300, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -100, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 300, .to = 240, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -100, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 300, .to = 100, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -130, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 100, .to = 300, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -130, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 300, .to = 240, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -130, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 300, .to = 100, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -330, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 100, .to = 300, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -330, .y = 0 } },
        .{ .style = "writing-mode: sideways-rl", .from = 300, .to = 240, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -330, .y = 0 } },
        .{ .style = "", .from = 300, .to = 100, .was = .{ .x = 0, .y = 100 }, .now = .{ .x = 0, .y = 100 } },
        .{ .style = "", .from = 100, .to = 300, .was = .{ .x = 0, .y = 100 }, .now = .{ .x = 0, .y = 100 } },
        .{ .style = "", .from = 300, .to = 240, .was = .{ .x = 0, .y = 100 }, .now = .{ .x = 0, .y = 100 } },
        .{ .style = "", .from = 300, .to = 100, .was = .{ .x = 0, .y = 130 }, .now = .{ .x = 0, .y = 130 } },
        .{ .style = "", .from = 100, .to = 300, .was = .{ .x = 0, .y = 130 }, .now = .{ .x = 0, .y = 130 } },
        .{ .style = "", .from = 300, .to = 240, .was = .{ .x = 0, .y = 130 }, .now = .{ .x = 0, .y = 130 } },
        .{ .style = "", .from = 300, .to = 100, .was = .{ .x = 0, .y = 330 }, .now = .{ .x = 0, .y = 330 } },
        .{ .style = "", .from = 100, .to = 300, .was = .{ .x = 0, .y = 330 }, .now = .{ .x = 0, .y = 330 } },
        .{ .style = "", .from = 300, .to = 240, .was = .{ .x = 0, .y = 330 }, .now = .{ .x = 0, .y = 330 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = 0, .y = -100 }, .now = .{ .x = 0, .y = -300 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = 0, .y = -100 }, .now = .{ .x = 0, .y = 0 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = 0, .y = -100 }, .now = .{ .x = 0, .y = -160 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = 0, .y = -130 }, .now = .{ .x = 0, .y = -330 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = 0, .y = -130 }, .now = .{ .x = 0, .y = 0 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = 0, .y = -130 }, .now = .{ .x = 0, .y = -190 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = 0, .y = -330 }, .now = .{ .x = 0, .y = -530 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = 0, .y = -330 }, .now = .{ .x = 0, .y = -130 } },
        .{ .style = "display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = 0, .y = -330 }, .now = .{ .x = 0, .y = -390 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = 100, .y = 0 }, .now = .{ .x = 300, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = 100, .y = 0 }, .now = .{ .x = 0, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = 100, .y = 0 }, .now = .{ .x = 160, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = 130, .y = 0 }, .now = .{ .x = 330, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = 130, .y = 0 }, .now = .{ .x = 0, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = 130, .y = 0 }, .now = .{ .x = 190, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = 330, .y = 0 }, .now = .{ .x = 530, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = 330, .y = 0 }, .now = .{ .x = 130, .y = 0 } },
        .{ .style = "writing-mode: vertical-rl; display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = 330, .y = 0 }, .now = .{ .x = 390, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -300, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = 0, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = -100, .y = 0 }, .now = .{ .x = -160, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -330, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = 0, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = -130, .y = 0 }, .now = .{ .x = -190, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 300, .to = 100, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -530, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 100, .to = 300, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -130, .y = 0 } },
        .{ .style = "writing-mode: vertical-lr; display: flex; flex-direction: column-reverse", .from = 300, .to = 240, .was = .{ .x = -330, .y = 0 }, .now = .{ .x = -390, .y = 0 } },
    }) |row| {
        errdefer std.debug.print("{s}: {d} px wide and high, and then {d}, scrolled to {d}, {d}\n", .{ row.style, row.from, row.to, row.was.x, row.was.y });
        const one = "<div style=\"flex: none; width: 100px; height: 100px\"></div>";
        const html = try std.mem.concat(testing.allocator, u8, &.{ "<div t=w style=\"width: 0; height: 0\"><div t=s style=\"overflow: auto; width: 100%; height: 100%; ", row.style, "\">", one ++ one ++ one ++ one ++ one, "<div style=\"flex: none; width: 900px; height: 900px\"></div></div></div>" });
        defer testing.allocator.free(html);
        var page = try Page.init(html, "");
        defer page.deinit();
        const w = page.tree.at(page.node("w"));
        w.style.width = .fixed(row.from);
        w.style.height = .fixed(row.from);
        const s: LayoutNode = .{ .id = page.node("s") };
        _ = try page.bounds(s.id);
        page.layout.setScrollPosition(TestTree.document, s, row.was, .instant);
        w.style.width = .fixed(row.to);
        w.style.height = .fixed(row.to);
        _ = page.layout.invalidate(TestTree.document, .{ .id = page.node("w") }, .style, .none);
        try testing.expectEqual(row.now, page.layout.scrollPosition(TestTree.document, s));
    }
}

test "a page whose blocks go from right to left shows the same in a narrower window (GitHub #2360, WPT css-scroll-anchoring/vertical-rl-viewport-size-change)" {
    for ([_]platform.LayoutStyle.WritingMode{ .vertical_rl, .vertical_lr }) |mode| {
        var page = try Page.init("<div style=\"width: 100px\"></div><div t=b style=\"width: 100px\"></div><div style=\"width: 1000px\"></div>", "position: static; width: auto");
        defer page.deinit();
        const document = TestTree.document;
        const html = page.tree.at(document.id).children.items[0];
        page.tree.viewport = .{ .width = 300, .height = 100 };
        for ([_]u64{ html, page.tree.at(page.host).parent, page.host, page.node("b") }) |node| page.tree.at(node).style.writing_mode = mode;
        _ = try page.bounds(page.node("b"));
        const at: platform.Point = .{ .x = if (mode == .vertical_rl) -100 else 100 };
        page.layout.setScrollPosition(document, document, at, .instant);
        try testing.expectEqual(@as(f64, if (mode == .vertical_rl) 200 else 0), (try page.bounds(page.node("b"))).x);
        page.tree.viewport.width = 100;
        page.tree.document_revision += 1;
        try testing.expectEqual(at, page.layout.scrollPosition(document, document));
        try testing.expectEqual(@as(f64, 0), (try page.bounds(page.node("b"))).x);
    }
}
