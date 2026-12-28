//! The view of a drawing that the fragment of its document's URL names (SVG 2 16.3, "Linking into SVG content: URL fragments and SVG views"; Media Fragments URI 1.0 4.2.2, the space segment):
//! which part of it its viewport shows, instead of what its root says. A picture of a page is a document of its own, whose URL has the fragment of the picture's (box_paint.zig `DrawingFile`).
//!
//! Chrome 160, Firefox 162 and Safari 27.3 have `svgView()` and the `view` element; the space segment, `#xywh=`, only Firefox has.

const std = @import("std");
const NodeBase = @import("node_base.zig").NodeBase;
const canvas_path = @import("canvas_path.zig");
const document_internals = @import("document_internals.zig");
const element_data = @import("element_data.zig");
const svg_fragments = @import("svg_fragments.zig");
const svg_reflection = @import("svg_reflection.zig");
const svg_values = @import("svg_values.zig");

const Allocator = std.mem.Allocator;

pub const View = struct {
    /// Null: the root's own, as with the two others.
    box: ?svg_values.Rect = null,
    ratio: ?svg_values.PreserveAspectRatio = null,
    /// "SVG view is transformed as defined in ViewBoxParams, then as defined in TransformParams."
    transform: ?canvas_path.Transform = null,
    /// The numbers of `box` are percentages of the size that the root has.
    in_percent: bool = false,

    /// What the document that `svg` is the root of is asked for; null for a root of none, and where the fragment names no view.
    pub fn of(svg: *NodeBase) ?View {
        const parent = svg.parent_node orelse return null;
        if (parent.node_type != NodeBase.DOCUMENT_NODE) return null;
        const url = document_internals.documentURL(parent.instance()) orelse return null;
        const mark = std.mem.indexOfScalar(u8, url, '#') orelse return null;
        if (mark + 1 == url.len) return null;
        const allocator = parent.instance().ctx.allocator;
        const fragment = allocator.dupe(u8, url[mark + 1 ..]) catch return null;
        defer allocator.free(fragment);
        // "BareName": an element of any other kind is no view.
        if (named(svg, fragment)) |view| return view;
        const decoded = std.Uri.percentDecodeInPlace(fragment);
        return named(svg, decoded) orelse (parse(allocator, decoded) catch null);
    }

    fn named(svg: *NodeBase, fragment: []const u8) ?View {
        const id = std.mem.sliceTo(fragment, '&');
        const node = svg_fragments.elementById(svg, fragment) orelse svg_fragments.elementById(svg, id) orelse return null;
        const data = element_data.ofNode(node) orelse return null;
        if (!data.name.is(.svg, "view")) return null;
        const element = node.instance();
        // (An invalid one is as none.)
        return .{
            .box = if (svg_reflection.text(element, "viewBox", .animated)) |text| svg_values.parseViewBox(text) else null,
            .ratio = if (svg_reflection.text(element, "preserveAspectRatio", .animated)) |text| svg_values.parsePreserveAspectRatio(text) else null,
        };
    }
};

/// `SVGViewSpec *( "&" timesegment )`, or `spacesegment *( "&" timesegment )` and the other way round: null for anything else.
fn parse(allocator: Allocator, fragment: []const u8) Allocator.Error!?View {
    const begin = "svgView(";
    if (!std.mem.startsWith(u8, fragment, begin)) return spaceIn(fragment);
    const end = closing(fragment, begin.len) orelse return null;
    // (It goes with a time alone.)
    var after = std.mem.splitScalar(u8, fragment[end + 1 ..], '&');
    if (after.first().len != 0) return null;
    while (after.next()) |segment| if (!std.mem.startsWith(u8, segment, "t=")) return null;
    var view: View = .{};
    var rest = std.mem.splitScalar(u8, fragment[begin.len..end], ';');
    while (rest.next()) |given| {
        const attribute = std.mem.trim(u8, given, " ");
        const open = std.mem.indexOfScalar(u8, attribute, '(') orelse return null;
        if (attribute[attribute.len - 1] != ')') return null;
        const name = std.mem.trimEnd(u8, attribute[0..open], " ");
        const value = attribute[open + 1 .. attribute.len - 1];
        // "Each type may only occur at most one time in a correctly formed SVGViewSpec."
        if (std.mem.eql(u8, name, "viewBox")) {
            if (view.box != null) return null;
            view.box = svg_values.parseViewBox(value) orelse return null;
        } else if (std.mem.eql(u8, name, "preserveAspectRatio")) {
            if (view.ratio != null) return null;
            view.ratio = svg_values.parsePreserveAspectRatio(value) orelse return null;
        } else if (std.mem.eql(u8, name, "transform")) {
            if (view.transform != null) return null;
            const list = try svg_values.parseTransformList(allocator, value) orelse return null;
            defer allocator.free(list);
            var all: canvas_path.Transform = .identity;
            for (list) |one| {
                const m = one.components();
                all = all.multiply(.{ .a = m[0], .b = m[1], .c = m[2], .d = m[3], .e = m[4], .f = m[5] });
            }
            view.transform = all;
        } else if (!std.mem.eql(u8, name, "zoomAndPan")) return null; // SVG 1.1 17.3.2 has that one too, for a viewer that zooms.
    }
    return view;
}

/// Where the parenthesis is that closes the one before `from`.
fn closing(text: []const u8, from: usize) ?usize {
    var depth: usize = 1;
    for (text[from..], from..) |c, at| switch (c) {
        '(' => depth += 1,
        ')' => {
            depth -= 1;
            if (depth == 0) return at;
        },
        else => {},
    };
    return null;
}

/// Media Fragments 4.2.2: `xywh=[pixel:|percent:]x,y,w,h`. "The last valid occurrence of any dimension is interpreted" (5.1.1); one without a width or a height is none (6.2.3).
fn spaceIn(fragment: []const u8) ?View {
    var view: ?View = null;
    var segments = std.mem.splitScalar(u8, fragment, '&');
    segment: while (segments.next()) |segment| {
        var value = if (std.mem.startsWith(u8, segment, "xywh=")) segment["xywh=".len..] else continue;
        var in_percent = false;
        if (std.mem.startsWith(u8, value, "pixel:")) value = value["pixel:".len..] else if (std.mem.startsWith(u8, value, "percent:")) {
            value = value["percent:".len..];
            in_percent = true;
        }
        var numbers: [4]f32 = undefined;
        var given = std.mem.splitScalar(u8, value, ',');
        for (&numbers) |*number| {
            const text = given.next() orelse continue :segment;
            for (text) |c| if (!std.ascii.isDigit(c) and c != '.') continue :segment;
            number.* = std.fmt.parseFloat(f32, text) catch continue :segment;
        }
        if (given.next() != null or !(numbers[2] > 0 and numbers[3] > 0)) continue;
        if (in_percent and (numbers[0] + numbers[2] > 100 or numbers[1] + numbers[3] > 100)) continue;
        view = .{ .box = .{ .x = numbers[0], .y = numbers[1], .width = numbers[2], .height = numbers[3] }, .in_percent = in_percent };
    }
    return view;
}

test "the views that a fragment may name" {
    const allocator = std.testing.allocator;
    const Rect = svg_values.Rect;
    const both = (try parse(allocator, "svgView( viewBox(100,0,100,50) ; preserveAspectRatio(xMinYMin slice))&t=3")).?;
    try std.testing.expectEqual(Rect{ .x = 100, .y = 0, .width = 100, .height = 50 }, both.box.?);
    try std.testing.expectEqual(svg_values.PreserveAspectRatio{ .@"align" = .xMinYMin, .meet_or_slice = .slice }, both.ratio.?);
    const moved = (try parse(allocator, "svgView(transform(translate(3 4) scale(2)))")).?;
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
    }) |none| try std.testing.expectEqual(null, try parse(allocator, none));
    // One that shows nothing is a view.
    try std.testing.expectEqual(Rect{ .width = 0, .height = 5 }, (try parse(allocator, "svgView(viewBox(0,0,0,5))")).?.box.?);
    const last = (try parse(allocator, "xywh=0,0,1,1&t=1&xywh=percent:10,20,30.5,40&xywh=1,1")).?;
    try std.testing.expectEqual(Rect{ .x = 10, .y = 20, .width = 30.5, .height = 40 }, last.box.?);
    try std.testing.expect(last.in_percent);
}
