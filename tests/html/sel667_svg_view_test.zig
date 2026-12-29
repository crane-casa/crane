//! The view of a drawing that the fragment of its URL names (SVG 2 16.3.1 `svgView()`, Media Fragments 4.2 `xywh`).
const std = @import("std");
const dom = @import("dom");
const svg_view = dom.svg_view;

test "the views that a fragment may name" {
    const allocator = std.testing.allocator;
    const Rect = dom.svg_values.Rect;
    const both = (try svg_view.parse(allocator, "svgView( viewBox(100,0,100,50) ; preserveAspectRatio(xMinYMin slice))&t=3")).?;
    try std.testing.expectEqual(Rect{ .x = 100, .y = 0, .width = 100, .height = 50 }, both.box.?);
    try std.testing.expectEqual(dom.svg_values.PreserveAspectRatio{ .@"align" = .xMinYMin, .meet_or_slice = .slice }, both.ratio.?);
    const moved = (try svg_view.parse(allocator, "svgView(transform(translate(3 4) scale(2)))")).?;
    try std.testing.expectEqual(null, moved.box);
    try std.testing.expectEqual([_]f64{ 2, 2, 3, 4 }, [_]f64{ moved.transform.?.a, moved.transform.?.d, moved.transform.?.e, moved.transform.?.f });
    for ([_][]const u8{
        "svgView(viewBox(0,0,25))",
        "svgView(viewBox(0,0,-25,25))",
        "svgView(viewBox(0,0,2,2);viewBox(0,0,3,3))",
        "svgView(viewBox(0,0,2,2))&xywh=1,2,3,4",
        "svgView(viewBox(0,0,2,2)",
        "svgView()",
        "something",
        "xywh=1,2,3",
        "xywh=1,2,-3,4",
        "xywh=1,2,0,4",
        "xywh=percent:50,0,60,10",
    }) |none| try std.testing.expectEqual(null, try svg_view.parse(allocator, none));
    // One that shows nothing is a view.
    try std.testing.expectEqual(Rect{ .width = 0, .height = 5 }, (try svg_view.parse(allocator, "svgView(viewBox(0,0,0,5))")).?.box.?);
    const last = (try svg_view.parse(allocator, "xywh=0,0,1,1&t=1&xywh=percent:10,20,30.5,40&xywh=1,1")).?;
    try std.testing.expectEqual(Rect{ .x = 10, .y = 20, .width = 30.5, .height = 40 }, last.box.?);
    try std.testing.expect(last.in_percent);
}
