//! A page on sheets of paper (sheets.zig): where what is on it stands, and what of it is seen on which sheet. 100 px of a sheet are printed on, down, and 200 across; the next one is 20 px further
//! down. Chrome 160, Firefox 162 and Safari 27.3 say in no number where a box stands on paper; what is here in their name was seen in what they print.

const std = @import("std");
const platform = @import("platform");
const sorting = @import("sorting");
const test_page = @import("test_page.zig");
const TestTree = @import("test_tree.zig").TestTree;
const testing = std.testing;

const sheet: platform.PrintSheet = .{ .width = 200, .height = 100, .window = .{ .width = 200, .height = 100 }, .step = 120 };

/// Sheets of several heights: the first one's, and those of the pages called 1, 2 and so on; 0 is as any other.
const Heights = struct {
    first: f64 = 0,
    named: []const f64 = &.{},
    /// How much further the background goes.
    around: [4]f64 = @splat(0),

    fn on(self: *const Heights) platform.PrintSheet {
        var out = sheet;
        out.step = 200;
        out.context = @constCast(self);
        out.look = look;
        if (self.first != 0) out.window.height = self.first;
        return out;
    }

    fn look(context: ?*anyopaque, n: u32, printed: *const platform.PrintedSheet, out: *platform.PrintPage) callconv(.c) void {
        const self: *const Heights = @ptrCast(@alignCast(context));
        out.around = self.around;
        out.height = if (n == 0 and self.first != 0) self.first else if (printed.name != 0 and self.named[printed.name - 1] != 0) self.named[printed.name - 1] else sheet.height;
    }
};

/// A page whose source writes a rectangle for each box that has a name, in the colour of its place among them.
const Printed = struct {
    page: test_page.Page,
    asks_links: bool = false,
    /// The borders of tables that collapse are written in the place of boxes, each as one of the box whose it is.
    asks_edges: bool = false,
    begun: usize = 0,
    /// Where the box of each name begins on paper, for a link that leads there.
    begins: [8]platform.Rect = @splat(.{}),
    /// The gaps between columns are written in the place of boxes, of a named container.
    asks_gaps: bool = false,
    /// What is in a box with a clip path is seen so far from each of its sides.
    cuts: f64 = 0,

    fn init(html: []const u8, around: []const u8) !Printed {
        var out: Printed = .{ .page = try .init(html, around) };
        // (The page's own element is as wide as the sheet.)
        out.page.tree.at(out.page.host).style.width = .{};
        out.page.tree.at(out.page.host).style.position = .static;
        return out;
    }

    fn deinit(self: *Printed) void {
        self.page.deinit();
    }

    fn pageName(context: ?*anyopaque, node: platform.LayoutNode) callconv(.c) u32 {
        const tree: *TestTree = @ptrCast(@alignCast(context));
        for (tree.at(node.id).attributes.items) |own| if (std.mem.eql(u8, own[0], "page")) return std.fmt.parseInt(u32, own[1], 10) catch 0;
        return 0;
    }

    fn paint(context: ?*anyopaque, node: platform.LayoutNode, what: *const platform.BoxToPaint, to: *platform.display_list.Builder) callconv(.c) i32 {
        const its_page: *test_page.Page = @alignCast(@fieldParentPtr("tree", @as(*TestTree, @ptrCast(@alignCast(context)))));
        const self: *Printed = @alignCast(@fieldParentPtr("page", its_page));
        if (self.asks_gaps) {
            const gaps = what.gaps orelse return 0;
            for (self.page.names.items, 0..) |*one, n| if (one.node == node.id) for (gaps.lines[0..gaps.count]) |*line| for (gaps.parts[line.first_part..][0..line.part_count]) |*part| {
                to.add(.fill_rect, .{ .rect = .of(@floatCast(line.across[0]), @floatCast(part.from), @floatCast(line.across[1] - line.across[0]), @floatCast(part.to - part.from)), .paint = .of(.hex(@intCast(n))) }) catch return -1;
            };
            return 0;
        }
        if (self.cuts != 0 and what.part == .group and self.page.tree.at(node.id).style.clip_path) {
            const of = &what.whole;
            to.add(.clip_rect, .{ .shape = .{ .rect = .of(@floatCast(of.x + self.cuts), @floatCast(of.y + self.cuts), @floatCast(of.width - 2 * self.cuts), @floatCast(of.height - 2 * self.cuts)) } }) catch return -1;
            return 1;
        }
        // (Of a link its boxes are written in the same way, where a test asks for them, and nothing else is.)
        if (if (self.asks_edges) what.part != .edge else if (self.asks_links) what.part != .link else what.part != .box and what.part != .contents) return 0;
        if (self.asks_links and what.begins) {
            self.begun += 1;
            for (self.page.names.items, 0..) |*one, n| if (one.node == node.id) {
                self.begins[n] = what.whole;
            };
        }
        for (self.page.names.items, 0..) |*one, n| if (one.node == node.id) {
            to.add(.fill_rect, .{
                .rect = .of(@floatCast(what.box.x), @floatCast(what.box.y), @floatCast(what.box.width), @floatCast(what.box.height)),
                .paint = .of(.hex(@intCast(n))),
            }) catch return -1;
        };
        return 0;
    }

    /// What is seen of each box with a name, in the order of painting: `name=sheet:x,y,width,height`, and how many sheets there are at the end.
    fn say(self: *Printed, out: *std.Io.Writer, on: platform.PrintSheet) !void {
        const page = &self.page;
        var source = page.tree.source();
        source.paint = paint;
        source.pageName = pageName;
        page.layout.setSource(source);
        var builder: platform.display_list.Builder = .init(testing.allocator);
        defer builder.deinit();
        var taking: Taking = .{ .printed = self, .on = on, .builder = &builder, .out = out };
        var asked = on;
        asked.context, asked.written = .{ &taking, if (on.at_once == 0) null else Taking.written };
        if (on.look != null) asked.look = Taking.look;
        const made = try page.layout.printList(TestTree.document, asked, &builder);
        try taking.failure;
        if (on.at_once == 0) try taking.take(made.count);
        try out.print("{d}", .{made.count});
        if (made.times != 1) try out.print(" x{d}", .{made.times});
    }

    /// What takes the sheets, as many at a time as are written.
    const Taking = struct {
        printed: *Printed,
        on: platform.PrintSheet,
        builder: *platform.display_list.Builder,
        out: *std.Io.Writer,
        next: u32 = 0,
        /// The first ones are asked for twice.
        has_again: bool = false,
        failure: anyerror!void = {},

        fn written(context: ?*anyopaque, first: u32, count: u32) callconv(.c) platform.PrintSheet.Next {
            const self: *Taking = @ptrCast(@alignCast(context));
            self.check(first, count) catch |err| {
                self.failure = err;
                return .ends;
            };
            if (!self.has_again) {
                self.has_again = true;
                self.builder.deinit();
                self.builder.* = .init(testing.allocator);
                return .again;
            }
            self.next += count;
            self.take(first + count) catch |err| {
                self.failure = err;
                return .ends;
            };
            return .goes_on;
        }

        fn look(context: ?*anyopaque, n: u32, printed: *const platform.PrintedSheet, to: *platform.PrintPage) callconv(.c) void {
            const self: *Taking = @ptrCast(@alignCast(context));
            self.on.look.?(self.on.context, n, printed, to);
        }

        fn check(self: *Taking, first: u32, count: u32) !void {
            try testing.expectEqual(self.next, first);
            try testing.expect(count != 0 and count <= self.on.at_once);
        }

        /// `end`: the sheet behind the last one that is there.
        fn take(self: *Taking, end: u32) !void {
            var list = try self.builder.finish(.{ .x = 200, .y = @floatCast(self.on.step * @as(f64, @floatFromInt(end))) });
            defer list.deinit();
            self.builder.* = .init(testing.allocator);
            try platform.display_list.check(&list.list);
            var walk: Walk = .{ .list = &list.list, .out = self.out, .names = self.printed.page.names.items, .step = @floatCast(self.on.step) };
            try walk.all();
        }
    };

    const Walk = struct {
        list: *const platform.display_list.List,
        out: *std.Io.Writer,
        names: []const test_page.Page.Named,
        step: f32,

        fn all(self: *Walk) !void {
            const dl = platform.display_list;
            var by: [16]dl.Point = undefined;
            var clips: [16]dl.Rect = undefined;
            var deep: usize = 0;
            by[0] = .{};
            clips[0] = .of(-1e6, -1e6, 2e6, 2e6);
            for (self.list.commandsOf(self.list.main)) |command| switch (self.list.item(command)) {
                .transform => |m| {
                    deep += 1;
                    by[deep] = .{ .x = by[deep - 1].x + m.e, .y = by[deep - 1].y + m.f };
                    clips[deep] = clips[deep - 1];
                },
                .clip_rect => |clip| {
                    const rect = clip.shape.rect;
                    deep += 1;
                    by[deep] = by[deep - 1];
                    clips[deep] = inBoth(clips[deep - 1], moved(rect, by[deep]));
                },
                .projection, .clip_path, .layer => {
                    deep += 1;
                    by[deep], clips[deep] = .{ by[deep - 1], clips[deep - 1] };
                },
                .pop => deep -= 1,
                .fill_rect => |own| {
                    const seen = inBoth(clips[deep], moved(own.rect, by[deep]));
                    if (seen.width <= 0 or seen.height <= 0) continue;
                    const n: usize = @intFromFloat(@round(own.paint.color.blue * 255));
                    const on = @floor(seen.y / self.step);
                    try self.out.print("{s}={d}:{d},{d},{d},{d} ", .{ self.names[n].name, on, seen.x, seen.y - self.step * on, seen.width, seen.height });
                },
                else => {},
            };
        }

        fn moved(rect: platform.display_list.Rect, by: platform.display_list.Point) platform.display_list.Rect {
            return .of(rect.x + by.x, rect.y + by.y, rect.width, rect.height);
        }

        fn inBoth(a: platform.display_list.Rect, b: platform.display_list.Rect) platform.display_list.Rect {
            const x = @max(a.x, b.x);
            const y = @max(a.y, b.y);
            return .of(x, y, @min(a.x + a.width, b.x + b.width) - x, @min(a.y + a.height, b.y + b.height) - y);
        }
    };
};

fn expect(html: []const u8, wanted: []const u8) !void {
    return expectOn(sheet, html, wanted);
}

fn expectOn(on: platform.PrintSheet, html: []const u8, wanted: []const u8) !void {
    var printed: Printed = try .init(html, "");
    defer printed.deinit();
    return expectOf(&printed, on, html, wanted);
}

fn expectOf(printed: *Printed, on: platform.PrintSheet, html: []const u8, wanted: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try printed.say(&out, on);
    testing.expectEqualStrings(wanted, out.buffered()) catch |err| {
        std.debug.print("{s}\n", .{html});
        return err;
    };
    // The same is on the sheets where they are written one by one, or two at a time.
    for ([_]u32{ 1, 2 }) |at_once| {
        var few = on;
        few.at_once = at_once;
        var other_buffer: [4096]u8 = undefined;
        var other: std.Io.Writer = .fixed(&other_buffer);
        try printed.say(&other, few);
        var own: [2][256][]const u8 = undefined;
        var counts: [2]usize = .{ 0, 0 };
        for (&own, &counts, [_][]const u8{ wanted, other.buffered() }) |*words, *count, said| {
            var each = std.mem.tokenizeScalar(u8, said, ' ');
            while (each.next()) |word| : (count.* += 1) words[count.*] = word;
            sorting.unstable([]const u8, words[0..count.*], {}, struct {
                fn isBefore(_: void, a: []const u8, b: []const u8) bool {
                    return std.mem.lessThan(u8, a, b);
                }
            }.isBefore);
        }
        errdefer std.debug.print("{d} at a time: {s}\n{s}\nand not {s}\n", .{ at_once, html, other.buffered(), wanted });
        try testing.expectEqual(counts[0], counts[1]);
        for (own[0][0..counts[0]], own[1][0..counts[1]]) |a, b| try testing.expectEqualStrings(a, b);
    }
}

test "what has no room on a sheet goes on on the next one" {
    try expect("<div t=a style=\"height:30px\"></div><div t=b style=\"height:250px\"></div><div t=c style=\"height:10px\"></div>", "a=0:0,0,200,30 b=0:0,30,200,70 b=1:0,0,200,100 b=2:0,0,200,80 c=2:0,80,200,10 3");
    // One sheet, and one of nothing.
    try expect("<div t=a style=\"height:30px\"></div>", "a=0:0,0,200,30 1");
    try expect("", "1");
}

test "a break of pages is asked for on paper, and one of columns is not" {
    try expect("<div t=a style=\"height:10px\"></div><div t=b style=\"height:10px;break-before:page\"></div><div t=c style=\"height:10px;break-before:column\"></div><div t=d style=\"height:10px;break-before:always\"></div>", "a=0:0,0,200,10 b=1:0,0,200,10 c=1:0,10,200,10 d=2:0,0,200,10 3");
    try expect("<div t=a style=\"height:60px\"></div><div t=b style=\"height:60px;break-inside:avoid-page\"></div><div t=c style=\"height:60px;break-inside:avoid-column\"></div>", "a=0:0,0,200,60 b=1:0,0,200,60 c=1:0,60,200,40 c=2:0,0,200,20 3");
}

test "what the page holds is on the sheet that it comes to, and from below on the first one" {
    try expect("<div t=a style=\"position:absolute;top:250px;height:10px;width:10px\"></div><div t=b style=\"position:absolute;bottom:0;height:10px;width:10px\"></div><div t=c style=\"position:absolute;top:90px;height:30px;width:10px\"></div>", "a=2:0,50,10,10 b=0:0,90,10,10 c=0:0,90,10,10 c=1:0,0,10,20 3");
}

test "a box that is placed by an anchor stands beside it on whatever sheet that is" {
    const beside = "<div t=x style=\"position:absolute;position-anchor:--a;left:anchor(right);top:anchor(top);width:10px;height:10px\"></div>";
    const anchor = "anchor-name:--a;width:50px;height:40px";
    // Behind a margin that a break keeps, and behind a break that the page does not ask for.
    try expect("<div t=b style=\"height:30px;margin-bottom:10px\"></div><div t=a style=\"break-before:page;margin-top:15px;" ++ anchor ++ "\"></div>" ++ beside, "b=0:0,0,200,30 a=1:0,15,50,40 x=1:50,15,10,10 2");
    try expect("<div t=b style=\"height:80px\"></div><div t=a style=\"break-inside:avoid;" ++ anchor ++ "\"></div>" ++ beside, "b=0:0,0,200,80 a=1:0,0,50,40 x=1:50,0,10,10 2");
    // On the first one, and by its end.
    try expect("<div t=a style=\"" ++ anchor ++ "\"></div><div t=b style=\"height:80px\"></div><div t=x style=\"position:absolute;position-anchor:--a;left:anchor(left);top:anchor(bottom);width:10px;height:10px\"></div>", "a=0:0,0,50,40 b=0:0,40,200,60 b=1:0,0,200,20 x=0:0,40,10,10 2");
    // In a box that goes on as it is, whose second sheet has no gap above it.
    try expect("<div t=b style=\"display:inline-block;width:50px;height:250px;vertical-align:top\"><div style=\"height:150px\"></div><div t=a style=\"" ++ anchor ++ "\"></div></div>" ++ beside, "b=0:0,0,50,100 b=1:0,0,50,100 a=1:0,50,50,40 b=2:0,0,50,50 x=1:50,50,10,10 3");
    // What is said again on each sheet is said no oftener for it.
    const style = "style=\"padding:0;height:30px\"";
    try expect("<table style=\"border-spacing:0;width:100px\"><thead t=h><tr><td style=\"padding:0;height:20px\"></td></tr></thead><tbody><tr style=\"break-inside:avoid\"><td t=b " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=c " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=d " ++ style ++ "></td></tr></tbody></table><div t=a style=\"" ++ anchor ++ "\"></div>" ++ beside, "h=0:0,0,100,20 h=1:0,0,100,20 b=0:0,20,100,30 c=0:0,50,100,30 d=1:0,20,100,30 a=1:0,50,50,40 x=1:50,50,10,10 2");
}

test "a clip path is about the whole of a box that goes on on the next sheet, or in the next column (CSS Fragmentation 3 5.4, \"the box is sliced\"; GitHub #2701)" {
    for ([_]struct { []const u8, []const u8 }{
        .{ "<div style=\"height:50px\"></div><div t=a style=\"clip-path:x;height:130px\"><div t=b style=\"height:130px;width:50px\"></div></div>", "a=0:10,60,180,40 b=0:10,60,40,40 a=1:10,0,180,70 b=1:10,0,40,70 2" },
        .{ "<div t=a style=\"clip-path:x;height:250px\"></div>", "a=0:10,10,180,90 a=1:10,0,180,100 a=2:10,0,180,40 3" },
        // One in the other: of each its own.
        .{ "<div t=a style=\"clip-path:x;height:180px\"><div style=\"height:30px\"></div><div t=b style=\"clip-path:x;height:120px\"></div></div>", "a=0:10,10,180,90 b=0:10,40,180,60 a=1:10,0,180,70 b=1:10,0,180,40 2" },
        .{ "<div style=\"columns:2;column-gap:20px;column-fill:auto;height:60px;width:200px\"><div t=a style=\"clip-path:x;height:100px\"></div></div>", "a=0:10,10,70,50 a=0:120,0,70,30 1" },
        // What stands beside it, and the whole of one that is on one sheet.
        .{ "<div t=c style=\"height:120px\"></div><div t=a style=\"clip-path:x;height:50px\"></div>", "c=0:0,0,200,100 c=1:0,0,200,20 a=1:10,30,180,30 2" },
    }) |row| {
        var printed: Printed = try .init(row[0], "");
        defer printed.deinit();
        printed.cuts = 10;
        try expectOf(&printed, sheet, row[0], row[1]);
    }
}

test "a fixed box is on every sheet, and what is higher than one goes on from one to the next" {
    try expect("<div t=f style=\"position:fixed;top:5px;width:10px;height:10px\"><div t=g style=\"height:5px\"></div></div><div t=a style=\"height:150px\"></div>", "a=0:0,0,200,100 a=1:0,0,200,50 f=0:0,5,10,10 g=0:0,5,10,5 f=1:0,5,10,10 g=1:0,5,10,5 2");
    // Nothing is above it on its first one, and what is behind it stands below its end.
    try expect("<div t=a style=\"height:10px\"></div><div t=b style=\"display:inline-block;width:10px;height:250px;vertical-align:top\"></div><div t=c style=\"height:10px\"></div>", "a=0:0,0,200,10 c=3:0,50,200,10 b=1:0,0,10,100 b=2:0,0,10,100 b=3:0,0,10,50 4");
}

test "a positioned box goes on from sheet to sheet with what it is in, where that is parted by none (GitHub #2520)" {
    const high = "style=\"display:inline-block;position:relative;width:50px;height:250px;vertical-align:top\"";
    // Chrome 160, Firefox 162 and Safari 27.3 have the first one and the last two so, on sheets of 384 by 192 px.
    try expect("<div t=a " ++ high ++ "><div t=b style=\"position:absolute;top:0;left:0;width:10px;height:100%\"></div></div>", "a=0:0,0,50,100 b=0:0,0,10,100 a=1:0,0,50,100 b=1:0,0,10,100 a=2:0,0,50,50 b=2:0,0,10,50 3");
    try expect("<div t=a " ++ high ++ "><div t=b style=\"position:absolute;top:120px;left:0;width:10px;height:20px\"></div></div>", "a=0:0,0,50,100 a=1:0,0,50,100 b=1:0,20,10,20 a=2:0,0,50,50 3");
    try expect("<div t=a " ++ high ++ "><div t=b style=\"position:relative;height:200px\"><div t=c style=\"position:absolute;top:0;left:0;width:10px;height:100%\"></div></div></div>", "a=0:0,0,50,100 b=0:0,0,50,100 c=0:0,0,10,100 a=1:0,0,50,100 b=1:0,0,50,100 c=1:0,0,10,100 a=2:0,0,50,50 3");
    try expect("<div t=a " ++ high ++ "><div t=c style=\"height:110px\"></div><div t=b style=\"position:absolute;width:10px;height:120px\"></div></div>", "a=0:0,0,50,100 c=0:0,0,50,100 a=1:0,0,50,100 c=1:0,0,50,10 b=1:0,10,10,90 a=2:0,0,50,50 b=2:0,0,10,30 3");
    // One that the page holds is parted by itself, and once on each.
    try expect("<div t=a style=\"display:inline-block;width:50px;height:250px;vertical-align:top\"><div t=b style=\"position:absolute;width:10px;height:150px\"></div></div>", "a=0:0,0,50,100 a=1:0,0,50,100 a=2:0,0,50,50 b=0:0,0,10,100 b=1:0,0,10,50 3");
}

test "what is in the top layer is on its sheets once, whatever it stands in: what is behind a dialog, on every one (GitHub #2487)" {
    const long = "<div t=a style=\"height:250px\"></div>";
    for ([_]struct { []const u8, []const u8 }{
        // As a dialog has its ::backdrop, which is fixed as the dialog is.
        .{ "<div t=d style=\"position:fixed;top:5px;width:10px;height:10px\"><div t=b style=\"position:fixed;top:0;left:0;width:200px;height:100px\"></div></div>" ++ long, "a=0:0,0,200,100 a=1:0,0,200,100 a=2:0,0,200,50 d=0:0,5,10,10 d=1:0,5,10,10 d=2:0,5,10,10 b=0:0,0,200,100 b=1:0,0,200,100 b=2:0,0,200,100 3" },
        // One that is absolute is on the first sheet, though it stands in a box that is on all of them, or in one that is moved on each, by 3 px.
        .{ "<div t=d style=\"position:fixed;top:5px;width:10px;height:10px\"><div t=b style=\"position:absolute;top:20px;left:0;width:10px;height:10px\"></div></div>" ++ long, "a=0:0,0,200,100 a=1:0,0,200,100 a=2:0,0,200,50 d=0:0,5,10,10 d=1:0,5,10,10 d=2:0,5,10,10 b=0:0,20,10,10 3" },
        .{ "<div t=d style=\"transform:translate(0,0);height:250px\"><div t=b style=\"position:absolute;top:20px;left:0;width:10px;height:10px\"></div></div>", "d=0:3,0,200,100 d=1:3,0,200,100 d=2:3,0,200,50 b=0:0,20,10,10 3" },
        // One that has no box of its own, as a `<wbr>` has none, stands on its line, and is moved with that.
        .{ "<div t=d style=\"transform:translate(0,0);height:250px\"><div style=\"height:120px\"></div><span t=b style=\"padding:0 5px\"></span></div>", "d=0:3,0,200,100 d=1:3,0,200,100 b=1:3,20,10,10 d=2:3,0,200,50 3" },
    }) |row| {
        const html, const wanted = row;
        var printed: Printed = try .init(html, "");
        defer printed.deinit();
        const tree = &printed.page.tree;
        const top = printed.page.node("b");
        tree.at(top).style.top_layer = true;
        try tree.top_layer.append(tree.allocator, top);
        const around = printed.page.node("d");
        if (tree.at(around).style.position == .static) {
            tree.at(around).style.transformed = true;
            tree.at(around).moves.own[12] = 3;
        }
        var buffer: [4096]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buffer);
        try printed.say(&out, sheet);
        testing.expectEqualStrings(wanted, out.buffered()) catch |err| {
            std.debug.print("{s}\n", .{html});
            return err;
        };
    }
}

test "what is behind an element of the top layer is on every sheet once, where that is no box in it: of a picture, and where what is in it is skipped (GitHub #2487)" {
    const long = "<div t=a style=\"height:250px\"></div>";
    for ([_]struct { []const u8, []const u8 }{
        .{ "position:fixed", "d=0:0,5,10,10 d=1:0,5,10,10 d=2:0,5,10,10" },
        .{ "position:absolute", "d=0:0,5,10,10" },
    }) |row| {
        const position, const own = row;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var printed: Printed = try .init(try std.fmt.allocPrint(arena.allocator(), "<div t=d style=\"{s};top:5px;width:10px;height:10px\"></div>{s}", .{ position, long }), "");
        defer printed.deinit();
        const tree = &printed.page.tree;
        const top = printed.page.node("d");
        tree.at(top).style.top_layer = true;
        tree.at(top).style.content_visibility_hidden = true;
        try tree.top_layer.append(tree.allocator, top);
        const behind = try tree.create(.{ .kind = .backdrop, .style = .{ .display = .{ .outer = .block }, .position = .fixed, .top_layer = true } });
        try tree.insertBefore(top, behind, 0);
        try printed.page.names.append(testing.allocator, .{ .name = "b", .node = behind });
        var buffer: [4096]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buffer);
        try printed.say(&out, sheet);
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena.allocator(), "a=0:0,0,200,100 a=1:0,0,200,100 a=2:0,0,200,50 b=0:0,0,200,100 b=1:0,0,200,100 b=2:0,0,200,100 {s} 3", .{own}), out.buffered());
    }
}

test "the borders of a table that collapse are on each sheet once, where the last box in it is in a footer that is on all of them" {
    const row = "<tr style=\"break-inside:avoid\"><td style=\"padding:0;height:30px\"></td></tr>";
    const inner = "<table style=\"border-collapse:collapse;width:100px\"><tbody>" ++ row ++ row ++ row ++ "</tbody><tfoot><tr><td t=f style=\"padding:0;height:20px;border:2px solid\"></td></tr></tfoot></table>";
    for ([_]struct { []const u8, []const u8 }{
        .{ inner, "f=0:0,60,2,22 f=0:98,60,2,22 f=0:0,59,100,2 f=0:0,81,100,2 f=1:0,31,2,22 f=1:98,31,2,22 f=1:0,30,100,2 f=1:0,52,100,2 2" },
        // Those of a table around it, whose last box is the same one.
        .{ "<table style=\"border-collapse:collapse;width:100px\"><tr><td t=o style=\"padding:0;border:2px solid\">" ++ inner ++ "</td></tr></table>", "f=0:2,62,2,22 f=0:100,62,2,22 f=0:2,61,100,2 f=0:2,83,100,2 f=1:2,31,2,22 f=1:100,31,2,22 f=1:2,30,100,2 f=1:2,52,100,2 o=0:0,1,2,99 o=0:102,1,2,99 o=1:0,0,2,55 o=1:102,0,2,55 o=0:0,0,104,2 o=1:0,54,104,2 2" },
    }) |one| {
        const html, const wanted = one;
        var printed: Printed = try .init(html, "");
        defer printed.deinit();
        printed.asks_edges = true;
        var buffer: [4096]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buffer);
        try printed.say(&out, sheet);
        try testing.expectEqualStrings(wanted, out.buffered());
    }
}

test "what is in a drawing that is a size container has its size from that one on paper, and not from what the window has (GitHub #2487)" {
    var printed: Printed = try .init("<svg t=s width=100 height=50 style=\"display:block\"><div t=f><div t=d style=\"height:10px\"></div></div></svg>", "");
    defer printed.deinit();
    const tree = &printed.page.tree;
    tree.draws = true;
    tree.at(printed.page.node("s")).style.size_container = true;
    tree.at(printed.page.node("s")).style.size_containment = .inline_size;
    tree.at(printed.page.node("f")).foreign = .{ .width = 80, .height = 30, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    tree.at(printed.page.node("d")).of_container = 50;
    var buffer: [4096]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try printed.say(&out, sheet);
    // (The drawing is its contents, and a box too.)
    try testing.expectEqualStrings("s=0:0,0,100,50 s=0:0,0,100,50 f=0:0,0,80,30 d=0:0,0,50,10 1", out.buffered());
}

test "a margin of less than nothing behind a break that is asked for is kept: what it has over the top of its sheet is at the end of the one before (CSS Fragmentation 3 5.2, as in Chrome 160)" {
    const before = "<div t=e style=\"height:20px\"></div>";
    try expect(before ++ "<div t=a style=\"break-before:page;margin-top:-30px;height:10px\"></div>", "e=0:0,0,200,20 a=0:0,70,200,10 2");
    try expect(before ++ "<div t=a style=\"break-before:page;margin-top:-30px;height:50px\"></div><div t=b style=\"height:10px\"></div>", "e=0:0,0,200,20 a=0:0,70,200,30 a=1:0,0,200,20 b=1:0,20,200,10 2");
    try expect(before ++ "<div t=o style=\"break-before:page;margin-top:-30px\"><div t=a style=\"height:10px\"></div><div t=b style=\"height:30px\"></div></div>", "e=0:0,0,200,20 o=0:0,70,200,30 a=0:0,70,200,10 b=0:0,80,200,20 o=1:0,0,200,10 b=1:0,0,200,10 2");
    // In columns it is above its own.
    try expect("<div style=\"height:50px\"></div><div style=\"columns:2;column-gap:0;column-fill:auto;height:40px\"><div t=a style=\"height:20px\"></div><div t=b style=\"break-before:column;margin-top:-30px;height:10px\"></div></div>", "a=0:0,50,100,20 b=0:100,20,100,10 1");
}

/// A page on which box `d` is moved by `own` besides, and all that is printed of it.
fn expectMoved(own: [6]f64, html: []const u8, wanted: []const u8) !void {
    var printed: Printed = try .init(html, "");
    defer printed.deinit();
    const moved = printed.page.tree.at(printed.page.node("d"));
    moved.style.transformed = true;
    moved.moves.own[0], moved.moves.own[1], moved.moves.own[4], moved.moves.own[5], moved.moves.own[12], moved.moves.own[13] = own;
    return expectOf(&printed, sheet, html, wanted);
}

test "what is moved over an end of its sheet is on the sheets that it comes to, and there are as many as that takes (as in Chrome 160, Firefox 162 and Safari 27.3; GitHub #2658)" {
    const long = "<div t=e style=\"height:250px\"></div>";
    // By `position: relative`: to the second sheet, over the end of the first one, past the last one, and up.
    try expect("<div t=a style=\"position:relative;top:120px;height:20px\"><div t=b style=\"width:10px;height:10px\"></div></div>" ++ long, "e=0:0,20,200,80 e=1:0,0,200,100 e=2:0,0,200,70 a=1:0,20,200,20 b=1:0,20,10,10 3");
    try expect("<div t=a style=\"position:relative;top:90px;height:20px\"></div>" ++ long, "e=0:0,20,200,80 e=1:0,0,200,100 e=2:0,0,200,70 a=0:0,90,200,10 a=1:0,0,200,10 3");
    try expect("<div t=a style=\"position:relative;top:210px;height:20px\"></div>", "a=2:0,10,200,20 3");
    try expect(long ++ "<div t=a style=\"position:relative;top:-200px;height:20px\"></div>", "e=0:0,0,200,100 e=1:0,0,200,100 e=2:0,0,200,50 a=0:0,50,200,20 3");
    // One that goes over several sheets itself, with all that is in it: what each of them has no room for is on the next one.
    try expect("<div t=a style=\"position:relative;top:10px\"><div t=b style=\"height:95px\"></div><div t=c style=\"height:95px\"></div></div>", "a=0:0,10,200,90 a=1:0,0,200,10 a=1:0,10,200,90 b=0:0,10,200,90 b=1:0,0,200,5 c=1:0,5,200,5 c=1:0,10,200,90 2");
    // A table with a header on each sheet: the row that it has no room for is above the next sheet's header.
    const row = "<tr style=\"break-inside:avoid\"><td t=r style=\"padding:0;height:30px\"></td></tr>";
    try expect("<table style=\"position:relative;top:20px;border-spacing:0;width:100px\"><thead style=\"break-inside:avoid\"><tr><td t=h style=\"padding:0;height:10px\"></td></tr></thead><tbody>" ++ row ++ row ++ row ++ row ++ "</tbody></table>", "h=0:0,20,100,10 h=1:0,20,100,10 r=0:0,30,100,30 r=0:0,60,100,30 r=0:0,90,100,10 r=1:0,0,100,20 r=1:0,30,100,30 2");
    // What clips it has it there, and a box that is moved with what it is in goes by that.
    try expect("<div t=c style=\"overflow:hidden;height:30px\"><div t=a style=\"position:relative;top:120px;height:20px\"></div></div>" ++ long, "c=0:0,0,200,30 e=0:0,30,200,70 e=1:0,0,200,100 e=2:0,0,200,80 3");
    try expect("<div t=a style=\"position:relative;top:120px;height:20px\"><div t=b style=\"position:relative;top:100px;height:10px\"></div></div>", "a=1:0,20,200,20 b=2:0,20,200,10 3");
    // By a transform, and turned: a quarter to the right, about its corner. (What is turned is written as it was before, and so once: 200 px of it go down, over two sheets.)
    const plain = "<div t=d style=\"height:20px\"><div t=b style=\"width:10px;height:10px\"></div></div>";
    try expectMoved(.{ 1, 0, 0, 1, 0, 120 }, plain ++ long, "d=1:0,20,200,20 b=1:0,20,10,10 e=0:0,20,200,80 e=1:0,0,200,100 e=2:0,0,200,70 3");
    try expectMoved(.{ 0, 1, -1, 0, 50, 0 }, plain, "d=0:50,0,200,20 b=0:50,0,10,10 2");
}

test "the header of a table is on each sheet that the table goes on on" {
    const style = "style=\"padding:0;height:30px\"";
    const table = "<table t=t style=\"border-spacing:0;width:100px\"><thead t=h><tr><td style=\"padding:0;height:20px\"></td></tr></thead><tbody>" ++
        "<tr style=\"break-inside:avoid\"><td t=a " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=b " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=c " ++ style ++ "></td></tr></tbody></table><div t=d style=\"height:10px\"></div>";
    try expect(table, "t=0:0,0,100,100 t=1:0,0,100,50 h=0:0,0,100,20 h=1:0,0,100,20 a=0:0,20,100,30 b=0:0,50,100,30 c=1:0,20,100,30 d=1:0,50,200,10 2");
    // It is at the top there, wherever it was on the first one.
    try expect("<div t=e style=\"height:8px\"></div>" ++ table, "e=0:0,0,200,8 t=0:0,8,100,92 t=1:0,0,100,50 h=0:0,8,100,20 h=1:0,0,100,20 a=0:0,28,100,30 b=0:0,58,100,30 c=1:0,20,100,30 d=1:0,50,200,10 2");
    // None is alone at the end of a sheet.
    try expect("<div t=e style=\"height:75px\"></div>" ++ table, "e=0:0,0,200,75 t=1:0,0,100,100 t=2:0,0,100,50 h=1:0,0,100,20 h=2:0,0,100,20 a=1:0,20,100,30 b=1:0,50,100,30 c=2:0,20,100,30 d=2:0,50,200,10 3");
    // And a footer is below the rows of each sheet.
    const footer = "<table t=t style=\"border-spacing:0;width:100px\"><tbody><tr style=\"break-inside:avoid\"><td t=a " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=b " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=c " ++ style ++ "></td></tr></tbody>" ++
        "<tfoot t=f><tr><td style=\"padding:0;height:20px\"></td></tr></tfoot></table><div t=d style=\"height:10px\"></div>";
    try expect(footer, "t=0:0,0,100,100 t=1:0,0,100,50 a=0:0,0,100,30 b=0:0,30,100,30 c=1:0,0,100,30 f=1:0,30,100,20 f=0:0,60,100,20 d=1:0,50,200,10 2");
    // With the space between them that the table has between its rows.
    const rows = "<tr style=\"break-inside:avoid\"><td " ++ style ++ "></td></tr>";
    try expect("<table style=\"border-spacing:0 4px;width:100px\"><tbody>" ++ rows ++ rows ++ rows ++ "</tbody><tfoot t=f><tr><td style=\"padding:0;height:20px\"></td></tr></tfoot></table>", "f=1:0,34,100,20 f=0:0,72,100,20 2");
    // Where a row goes on on the next sheet, the foot is at the end of this one.
    try expect("<table style=\"border-spacing:0 4px;width:100px\"><tbody><tr><td style=\"padding:0;height:120px\"></td></tr></tbody><tfoot t=f><tr><td style=\"padding:0;height:20px\"></td></tr></tfoot></table>", "f=1:0,52,100,20 f=0:0,80,100,20 2");
    // Within the padding of a table that has it on every sheet (CSS Fragmentation 3 5.4, `clone`).
    try expect("<table style=\"box-decoration-break:clone;padding:10px 0;border-spacing:0 4px;width:100px\"><thead t=h><tr><td style=\"padding:0;height:10px\"></td></tr></thead><tbody><tr><td style=\"padding:0;height:120px\"></td></tr></tbody>" ++
        "<tfoot t=f><tr><td style=\"padding:0;height:10px\"></td></tr></tfoot></table>", "h=0:0,14,100,10 h=1:0,10,100,10 h=2:0,10,100,10 f=2:0,48,100,10 f=0:0,80,100,10 f=1:0,80,100,10 3");
    // Who reads it reads it there, though the page has it before the rows.
    try expect("<table style=\"border-spacing:0;width:100px\"><tfoot t=f><tr><td t=g style=\"padding:0;height:20px\"></td></tr></tfoot><tbody t=b><tr><td t=a style=\"padding:0;height:20px\"></td></tr></tbody></table>", "b=0:0,0,100,20 a=0:0,0,100,20 f=0:0,20,100,20 g=0:0,20,100,20 1");
    // One that takes more than a quarter of the sheet is there once.
    try expect("<table style=\"border-spacing:0;width:100px\"><thead t=h><tr><td style=\"padding:0;height:30px\"></td></tr></thead><tbody><tr><td t=a style=\"padding:0;height:50px\"></td></tr><tr style=\"break-inside:avoid\"><td t=b style=\"padding:0;height:50px\"></td></tr></tbody></table>", "h=0:0,0,100,30 a=0:0,30,100,50 b=1:0,0,100,50 2");
    // Both, with the footer before the rows, as HTML 4 had it.
    const both = "<table t=t style=\"border-spacing:0;width:100px\"><thead style=\"break-inside:avoid\"><tr><td t=h style=\"padding:0;height:10px\"></td></tr></thead><tfoot style=\"break-inside:avoid\"><tr><td t=f style=\"padding:0;height:20px\"></td></tr></tfoot>" ++
        "<tbody><tr style=\"break-inside:avoid\"><td t=a " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=b " ++ style ++ "></td></tr><tr style=\"break-inside:avoid\"><td t=c " ++ style ++ "></td></tr></tbody></table>";
    try expect(both, "t=0:0,0,100,100 t=1:0,0,100,60 h=0:0,0,100,10 h=1:0,0,100,10 a=0:0,10,100,30 b=0:0,40,100,30 c=1:0,10,100,30 f=1:0,40,100,20 f=0:0,70,100,20 2");
    // And where a row goes on from one to the next.
    const line = "<div t=x style=\"height:20px;break-inside:avoid\"></div>";
    try expect("<table style=\"border-spacing:0;width:100px\"><thead style=\"break-inside:avoid\"><tr><td t=h style=\"padding:0;height:10px\"></td></tr></thead><tfoot style=\"break-inside:avoid\"><tr><td t=f style=\"padding:0;height:20px\"></td></tr></tfoot>" ++
        "<tbody><tr><td style=\"padding:0\">" ++ line ++ line ++ "</td></tr><tr><td style=\"padding:0;height:40px\">" ++ line ++ line ++ "</td></tr></tbody></table>", "h=0:0,0,100,10 h=1:0,0,100,10 x=0:0,10,100,20 x=0:0,30,100,20 x=0:0,50,100,20 x=1:0,10,100,20 f=1:0,30,100,20 f=0:0,80,100,20 2");
}

test "a formula is on one sheet, with all that is in it, and one that is higher than a sheet goes on (GitHub #2435)" {
    const before = "<div t=d style=\"height:70px\"></div>";
    const space = "<mspace t=a width=10px height=20px depth=20px></mspace>";
    const after = "<div t=e style=\"height:10px\"></div>";
    // A block of its own, a row; then one that is a table, which has rows to part a table at.
    try expect(before ++ "<math t=m display=block><mrow>" ++ space ++ "<mspace t=b width=10px height=30px></mspace></mrow></math>" ++ after, "d=0:0,0,200,70 m=1:0,0,200,50 a=1:90,10,10,40 b=1:100,0,10,30 e=1:0,50,200,10 2");
    try expect(before ++ "<math display=block><mtable t=m rowspacing=0 columnspacing=0><mtr><mtd style=\"padding:0\"><mspace t=a width=10px height=30px></mspace></mtd></mtr><mtr><mtd style=\"padding:0\"><mspace t=b width=10px height=30px></mspace></mtd></mtr></mtable></math>" ++ after, "d=0:0,0,200,70 m=1:95,0,10,60 a=1:95,0,10,30 b=1:95,30,10,30 e=1:0,60,200,10 2");
    // On a line, whose other words go with it.
    try expect(before ++ "<div><i t=x style=\"display:inline-block;width:10px;height:10px\"></i><math t=m>" ++ space ++ "</math></div>" ++ after, "d=0:0,0,200,70 e=1:0,40,200,10 x=1:0,10,10,10 m=1:10,0,10,40 a=1:10,0,10,40 2");
    try expect(before ++ "<math t=m display=block><mspace t=a width=10px height=150px></mspace></math>" ++ after, "d=0:0,0,200,70 m=1:0,0,200,100 a=1:95,0,10,100 m=2:0,0,200,50 a=2:95,0,10,50 e=2:0,50,200,10 3");
}

test "a footer of a table that has no rows of its own is read behind what is in it, and is over what is too high for a sheet" {
    const before = "<div style=\"display:table;width:100px\"><div style=\"display:table-footer-group;break-inside:avoid\"><div t=f style=\"height:20px\"></div></div><div t=a style=\"contain:size;height:";
    try expect(before ++ "150px\"></div><div t=b style=\"height:10px\"></div></div>", "a=0:0,0,100,100 a=1:0,0,100,50 b=1:0,50,100,10 f=1:0,60,100,20 f=0:0,80,100,20 2");
    // What is behind it has no room above the footer.
    try expect(before ++ "185px\"></div><div t=b style=\"height:10px\"></div></div>", "a=0:0,0,100,100 a=1:0,0,100,85 b=2:0,0,100,10 f=2:0,10,100,20 f=0:0,80,100,20 f=1:0,80,100,20 3");
}

test "a link is all of its boxes, with what stands on its lines, and its place is the first of them" {
    // The one is high beside its letters, and the other is parted.
    var printed: Printed = try .init("<span t=a>X<div t=b style=\"display:inline-block;width:10px;height:30px\"></div></span><div t=c style=\"height:100px\"></div>", "");
    defer printed.deinit();
    printed.asks_links = true;
    var buffer: [1024]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try printed.say(&out, sheet);
    try testing.expectEqualStrings("c=0:0,32,200,68 c=1:0,0,200,32 a=0:0,22,20,10 a=0:0,22,10,10 b=0:10,0,10,30 a=0:10,0,10,30 2", out.buffered());
    // (The three, and the page's own three around them.)
    try testing.expectEqual(6, printed.begun);
    // One that a transform has on another sheet is there, and what is in it.
    var other: Printed = try .init("<div t=d style=\"height:20px\"><div style=\"height:5px\"></div><div t=b style=\"height:10px\"></div></div><div style=\"height:150px\"></div>", "");
    defer other.deinit();
    const moved = other.page.tree.at(other.page.node("d"));
    moved.style.transformed = true;
    moved.moves.own[13] = 120;
    other.asks_links = true;
    out = .fixed(&buffer);
    try other.say(&out, sheet);
    try testing.expectEqual(platform.Rect{ .x = 0, .y = 140, .width = 200, .height = 20 }, other.begins[0]);
    try testing.expectEqual(platform.Rect{ .x = 0, .y = 145, .width = 200, .height = 10 }, other.begins[1]);
}

test "a fixed box that goes over the end of a sheet is cut off there, and is on the next one from its own beginning alone" {
    try expect("<div t=f style=\"position:fixed;top:80px;width:10px;height:90px\"></div><div t=a style=\"height:150px\"></div>", "a=0:0,0,200,100 a=1:0,0,200,50 f=0:0,80,10,20 f=1:0,80,10,20 2");
}

test "a page that is wider than the paper is on larger sheets, if it may be" {
    const page = "<div t=a style=\"width:300px;height:10px\"></div><div t=b style=\"height:120px\"></div>";
    try expect(page, "a=0:0,0,300,10 b=0:0,10,200,90 b=1:0,0,200,30 2");
    // (The walk of this file knows the first sheet alone then.)
    var on = sheet;
    on.most = 2;
    try expectOn(on, page, "a=0:0,0,300,10 b=0:0,10,300,120 1 x1.5");
}

test "the first sheet has more room than the others, or less" {
    var on = (Heights{ .first = 60 }).on();
    const page = "<div t=a style=\"height:30px\"></div><div t=b style=\"height:150px\"></div>";
    try expectOn(on, page, "a=0:0,0,200,30 b=0:0,30,200,30 b=1:0,0,200,100 b=2:0,0,200,20 3");
    // What is parted by nobody goes on where it was left off.
    const tall = "<div t=a style=\"display:inline-block;vertical-align:top;width:10px;height:170px\"></div><div t=f style=\"position:fixed;top:5px;width:10px;height:10px\"></div>";
    try expectOn(on, tall, "a=0:0,0,10,60 a=1:0,0,10,100 a=2:0,0,10,10 f=0:0,5,10,10 f=1:0,5,10,10 f=2:0,5,10,10 3");
    on = (Heights{ .first = 150 }).on();
    try expectOn(on, page, "a=0:0,0,200,30 b=0:0,30,200,120 b=1:0,0,200,30 2");
    try expectOn(on, tall, "a=0:0,0,10,150 a=1:0,0,10,20 f=0:0,5,10,10 f=1:0,5,10,10 2");
    try expectOn(on, "<div t=a style=\"height:120px;break-inside:avoid\"></div><div t=b style=\"height:40px;break-inside:avoid\"></div>", "a=0:0,0,200,120 b=1:0,0,200,40 2");
}

test "a box of another page begins on a sheet of that, whatever it is in (CSS Paged Media 3 8.1)" {
    const heights: Heights = .{ .named = &.{ 60, 150 } };
    const on = heights.on();
    // What the first block in one says, and the last. (The letters are black, which is `a`'s colour here.)
    try expectOn(on, "<div page=1><div t=a style=\"height:10px\"></div></div><div t=b page=1 style=\"height:70px\"></div><div t=c style=\"height:10px\"></div>", "a=0:0,0,200,10 b=0:0,10,200,50 b=1:0,0,200,20 c=2:0,0,200,10 3");
    try expectOn(on, "<div page=1><div t=a page=2 style=\"height:10px\"></div>text<div t=b style=\"height:70px\"></div></div><div t=c page=1 style=\"height:10px\"></div>", "a=0:0,0,200,10 b=1:0,10,200,50 b=2:0,0,200,20 c=2:0,20,200,10 a=1:0,0,10,10 a=1:10,0,10,10 a=1:20,0,10,10 a=1:30,0,10,10 3");
    // Neither a float nor a positioned box is a page of its own, nor what is on a line or in a flex container.
    try expectOn(on, "<div t=a style=\"height:10px\"></div><div t=b page=1 style=\"float:left;width:10px;height:10px\"></div><div t=c page=1 style=\"position:absolute;top:50px;width:10px;height:10px\"></div><div style=\"display:flex;flex-direction:column\"><div t=d page=1 style=\"height:10px\"></div><div t=e page=2 style=\"height:10px\"></div></div>", "a=0:0,0,200,10 b=0:0,10,10,10 d=0:10,10,190,10 e=0:10,20,190,10 c=0:0,50,10,10 1");
    // One with nothing in it has a sheet of its own all the same.
    try expectOn(on, "<div t=a style=\"height:10px\"></div><div page=1></div><div t=b page=2 style=\"height:120px\"></div>", "a=0:0,0,200,10 b=2:0,0,200,120 3");
}

test "a chapter that begins on a right page has an empty one before it, if it has to" {
    const chapter = "<div t=a style=\"height:10px\"></div><div style=\"break-before:right\"><div t=b style=\"height:10px\"></div></div>";
    try expect(chapter ++ "<div t=c style=\"height:10px;break-before:left\"></div>", "a=0:0,0,200,10 b=2:0,0,200,10 c=3:0,0,200,10 4");
    try expect(chapter ++ "<div t=c style=\"height:120px;break-before:right\"></div><div t=d style=\"height:10px\"></div>", "a=0:0,0,200,10 b=2:0,0,200,10 c=4:0,0,200,100 c=5:0,0,200,20 d=5:0,20,200,10 6");
    try expect("<div t=a style=\"height:10px;break-after:left\"></div><div t=b style=\"height:10px\"></div>", "a=0:0,0,200,10 b=1:0,0,200,10 2");
}

test "an item with a margin of less than nothing below it goes over the end of its container, and what is below that stands where it did" {
    const row = "<div style=\"display:grid;grid-template-rows:50px\"><div style=\"display:flex;flex-direction:column\"><div t=a style=\"height:70px;margin-bottom:-40px\"></div></div></div>";
    try expect(row ++ "<div t=b style=\"height:10px\"></div>", "b=0:0,50,200,10 a=0:0,0,200,70 1");
    try expect("<div style=\"height:70px\"></div>" ++ row ++ "<div t=b style=\"height:10px\"></div>", "b=1:0,20,200,10 a=0:0,70,200,30 a=1:0,0,200,40 2");
}

test "a line that is higher than a sheet goes on on the next one, and the one below it begins where it ends (CSS Fragmentation 3 4.4, as in Chrome 160)" {
    // (The letters are black, which is `a`'s colour here.)
    const high = "font-size:60px;line-height:200px";
    try expect("<div t=a></div><div style=\"" ++ high ++ "\">X<br>X</div>", "a=0:0,70,60,30 a=1:0,0,60,30 a=2:0,70,60,30 a=3:0,0,60,30 4");
    try expect("<div t=a></div><div style=\"" ++ high ++ "\"><span>X<br>X</span></div>", "a=0:0,70,60,30 a=1:0,0,60,30 a=2:0,70,60,30 a=3:0,0,60,30 4");
    // What is beside a high box on its line, and what is on the lines below.
    try expect("<div t=a></div><div>X<span t=b style=\"display:inline-block;width:20px;height:150px\"></span><br>X</div>", "a=1:0,42,10,10 b=0:10,0,20,100 b=1:10,0,20,50 a=1:0,52,10,10 2");
    try expect("<div t=a></div><div style=\"line-height:30px\">X<br><span style=\"line-height:150px\">X</span><br>X</div>", "a=0:0,10,10,10 a=1:0,70,10,10 a=2:0,60,10,10 3");
}

test "what goes over the end of a box that nobody parts is on the sheets that it comes to, and nothing is there of what a box clips" {
    try expect("<div style=\"contain:size;height:50px\"><div t=a style=\"height:150px\"></div></div>", "a=0:0,0,200,100 a=1:0,0,200,50 2");
    try expect("<div style=\"position:absolute;overflow:clip;width:10px;height:10px\"><div t=a style=\"position:absolute;width:5px;height:350px\"></div></div>", "a=0:0,0,5,10 1");
}

test "a float is beside nothing of the next sheet" {
    try expect("<div t=f style=\"float:left;width:20px;height:60px\"></div><div t=a style=\"height:10px\"></div><div t=b style=\"height:10px;break-before:page;overflow:hidden\"></div>", "a=0:0,0,200,10 b=1:0,0,200,10 f=0:0,0,20,60 2");
    // What goes over the end of its own sheet goes on, beside that.
    try expect("<div t=f style=\"float:left;width:20px;height:130px\"></div><div t=a style=\"height:10px;break-after:page\"></div><div t=b style=\"height:10px;overflow:hidden\"></div>", "a=0:0,0,200,10 b=1:0,30,200,10 f=0:0,0,20,100 f=1:0,0,20,30 2");
}

test "a scroll container is parted" {
    try expect("<div t=a style=\"overflow:hidden\"><div t=b style=\"height:150px\"></div></div>", "a=0:0,0,200,100 a=1:0,0,200,50 b=0:0,0,200,100 b=1:0,0,200,50 2");
}

test "what is in a scroll container below its end makes no sheet (GitHub #2697)" {
    const lines = "<div t=x style=\"height:40px\"></div><div style=\"height:300px\"></div>";
    try expect("<div t=s style=\"overflow:auto;height:50px\">" ++ lines ++ "</div><div t=e style=\"height:10px\"></div>", "s=0:0,0,200,50 x=0:0,0,200,40 e=0:0,50,200,10 1");
    try expect("<div t=s style=\"overflow:auto;max-height:50px\">" ++ lines ++ "</div><div t=e style=\"height:10px\"></div>", "s=0:0,0,200,50 x=0:0,0,200,40 e=0:0,50,200,10 1");
    // One that is higher than what is left of the sheet has as many as it needs.
    try expect("<div t=d style=\"height:80px\"></div><div t=s style=\"overflow:auto;height:150px\">" ++ lines ++ "</div><div t=e style=\"height:10px\"></div>", "d=0:0,0,200,80 s=0:0,80,200,20 s=1:0,0,200,100 s=2:0,0,200,30 x=0:0,80,200,20 x=1:0,0,200,20 e=2:0,30,200,10 3");
    // Lines, and what is placed in it.
    try expect("<div t=s style=\"overflow:auto;max-height:25px\">" ++ comptime times("X<br>", 30) ++ "</div><div t=e style=\"height:10px\"></div>", "s=0:0,0,200,25 e=0:0,25,200,10 s=0:0,0,10,10 s=0:0,10,10,10 s=0:0,20,10,5 1");
    try expect("<div t=s style=\"overflow:hidden;position:relative;height:50px\"><div t=x style=\"position:absolute;top:0;width:10px;height:350px\"></div></div>", "s=0:0,0,200,50 x=0:0,0,10,50 1");
}

test "what is in a box that clips it is seen on whatever sheet that is" {
    try expect("<div t=a style=\"height:120px\"></div><div t=b style=\"overflow:hidden;height:30px\"><div t=c style=\"height:10px\"></div></div>", "a=0:0,0,200,100 a=1:0,0,200,20 b=1:0,20,200,30 c=1:0,20,200,10 2");
}

test "the gaps between columns are on each sheet as high as the columns there" {
    var printed: Printed = try .init("<div style=\"height:40px\"></div><div t=c style=\"column-count:2;column-gap:20px\"><div style=\"height:50px\"></div><div style=\"height:200px\"></div><div style=\"height:50px\"></div></div>", "");
    defer printed.deinit();
    printed.asks_gaps = true;
    var buffer: [1024]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try printed.say(&out, sheet);
    try testing.expectEqualStrings("c=0:90,40,20,60 c=1:90,0,20,90 2", out.buffered());
}

test "a sheet ends where it does before a box that clips what is below a float" {
    // (That is cut off by a path, which the walk of this file does not know: `b` is not seen.)
    try expect("<div t=p><div t=f style=\"float:left;width:10px;height:250px\"></div><div t=a style=\"height:100px\"></div><div t=o style=\"overflow-y:clip;height:0\"><div t=b style=\"clear:left;height:5px\"></div></div></div>", "p=0:0,0,200,100 a=0:0,0,200,100 b=2:0,50,200,5 f=0:0,0,10,100 f=1:0,0,10,100 f=2:0,0,10,50 3");
}

test "an inline box that is higher than its line stays on it, beside a block that has the next one" {
    // The middle of its first piece is where the block is, which goes on on the next sheet, and that does not. (The letters are black, which is `a`'s colour here.)
    try expect("<div style=\"height:20px\"></div><span t=a style=\"padding-bottom:20px\">X<div t=b style=\"height:150px\"></div>X</span>", "b=0:0,30,200,70 b=1:0,0,200,80 a=0:0,20,10,30 a=0:0,20,10,10 a=1:0,80,10,30 a=1:0,80,10,10 2");
}

fn times(comptime html: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ html;
    return out;
}

/// How often a line ends with "…" in what is drawn of a page, on paper or on a screen.
fn endsOfLines(html: []const u8, on: ?platform.PrintSheet) !usize {
    const Source = struct {
        fn paint(_: ?*anyopaque, _: platform.LayoutNode, _: *const platform.BoxToPaint, _: *platform.display_list.Builder) callconv(.c) i32 {
            return 0;
        }

        fn look(_: ?*anyopaque, _: platform.LayoutNode, out: *platform.TextLook) callconv(.c) bool {
            out.cut_end = .from("\u{2026}");
            return true;
        }
    };
    var printed: Printed = try .init(html, "");
    defer printed.deinit();
    const page = &printed.page;
    // (Ahem's squares are no letters of a list.)
    for (page.names.items) |*one| page.tree.at(one.node).style.font_family_len = 0;
    var source = page.tree.source();
    source.paint = Source.paint;
    source.textLook = Source.look;
    page.layout.setSource(source);
    var builder: platform.display_list.Builder = .init(testing.allocator);
    defer builder.deinit();
    if (on) |paper| _ = try page.layout.printList(TestTree.document, paper, &builder) else try testing.expect(try page.layout.displayList(TestTree.document, .{ .width = 800, .height = 600 }, &builder));
    var list = try builder.finish(.{ .x = 800, .y = 600 });
    defer list.deinit();
    var out: usize = 0;
    for (list.list.tables.glyphs) |*run| out += @intFromBool(std.mem.eql(u8, list.list.textOf(run.text), "\u{2026}"));
    return out;
}

test "a line that is cut off ends with its sign wherever it is drawn: on each sheet, and in each column that a header is in" {
    const cut = "<div t=a style=\"width:30px;overflow:hidden;white-space:nowrap\">abcdefghij</div>";
    try testing.expectEqual(1, try endsOfLines(cut, sheet));
    try testing.expectEqual(3, try endsOfLines("<div style=\"position:fixed;top:0\">" ++ cut ++ "</div><div style=\"height:250px\"></div>", sheet));
    const row = "<tr><td style=\"padding:0;height:30px\"></td></tr>";
    const table = "<table style=\"border-spacing:0\"><thead style=\"break-inside:avoid\"><tr><td style=\"padding:0;height:15px\">" ++ cut ++ "</td></tr></thead><tbody>" ++ comptime times(row, 6) ++ "</tbody></table>";
    try testing.expectEqual(3, try endsOfLines(table, sheet));
    try testing.expectEqual(3, try endsOfLines("<div style=\"columns:3;column-gap:0;width:300px;height:80px;column-fill:auto\">" ++ table ++ "</div>", null));
}

/// How much its memory is at the most.
const Peak = struct {
    live: usize = 0,
    most: usize = 0,

    const Alignment = std.mem.Alignment;
    const under = testing.allocator;

    fn allocator(self: *Peak) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn changed(self: *Peak, before: usize, after: usize) void {
        self.live = self.live + after -| before;
        self.most = @max(self.most, self.live);
    }

    fn of(context: *anyopaque) *Peak {
        return @ptrCast(@alignCast(context));
    }

    fn alloc(context: *anyopaque, len: usize, alignment: Alignment, from: usize) ?[*]u8 {
        const out = under.rawAlloc(len, alignment, from) orelse return null;
        of(context).changed(0, len);
        return out;
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: Alignment, len: usize, from: usize) bool {
        if (!under.rawResize(memory, alignment, len, from)) return false;
        of(context).changed(memory.len, len);
        return true;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: Alignment, len: usize, from: usize) ?[*]u8 {
        const out = under.rawRemap(memory, alignment, len, from) orelse return null;
        of(context).changed(memory.len, len);
        return out;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: Alignment, from: usize) void {
        under.rawFree(memory, alignment, from);
        of(context).changed(memory.len, 0);
    }
};

test "what is on each of many sheets takes no more memory while it is drawn than what is on one" {
    // Thirty boxes, each with a text, on 2,000 sheets of 100 px, and one text on all of them.
    const line = "<div style=\"height:3px\">abc</div>";
    var most: [2]usize = undefined;
    for (&most, [_][]const u8{ line, comptime times(line, 30) }) |*out, header| {
        var buffer: [2000]u8 = undefined;
        var printed: Printed = try .init(try std.fmt.bufPrint(&buffer, "<div style=\"position:fixed;top:0\">{s}</div><div style=\"height:200000px\"></div>", .{header}), "");
        defer printed.deinit();
        const page = &printed.page;
        var source = page.tree.source();
        source.paint = Printed.paint;
        page.layout.setSource(source);
        var peak: Peak = .{};
        const before = page.layout.allocator;
        page.layout.allocator = peak.allocator();
        defer page.layout.allocator = before;
        var builder: platform.display_list.Builder = .init(testing.allocator);
        defer builder.deinit();
        const made = try page.layout.printList(TestTree.document, sheet, &builder);
        try testing.expectEqual(2000, made.count);
        out.* = peak.most;
    }
    errdefer std.debug.print("{d} bytes with one box, {d} with thirty\n", .{ most[0], most[1] });
    try testing.expect(most[1] < most[0] + (1 << 20));
}
