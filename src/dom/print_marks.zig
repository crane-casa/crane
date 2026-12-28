//! What a page on paper has besides its picture (protocol 6.9 `BoxToPaint.Part.link`; GitHub #717): where its links lead, the places in it that a link may lead to, and its headings, of which a
//! reader makes a table of contents. Asked of each box when a page is printed, and at no other time.

const std = @import("std");
const platform = @import("platform");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const accessibility = @import("accessibility.zig");
const accessibility_tree = @import("accessibility_tree.zig");
const element_data = @import("element_data.zig");
const fragment_scroll = @import("fragment_scroll.zig");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const dl = platform.display_list;

/// What is said of one printed page, as long as its list is there.
pub const Marks = struct {
    keep: Allocator,
    /// Whether the backgrounds are printed that a page does not insist on (`print-color-adjust`).
    has_backgrounds: bool,
    /// Whether this is of the page, whose places links lead to, and not of what is printed in the margins of a sheet (html.print_margins).
    is_page: bool = true,
    headings: std.ArrayList(Heading) = .empty,
    /// The address of the page without what is behind `#`; null until a link asks.
    address: ?[]const u8 = null,

    pub const Heading = struct { text: []const u8, level: u32, at: dl.Point };

    /// Piece `what` of the box of `element`, in the page itself or (`depth` more than 0) in a frame of it.
    pub fn of(self: *Marks, scratch: Allocator, element: *Instance, what: *const platform.BoxToPaint, to: *dl.Builder, depth: u32) (Allocator.Error || error{TooLarge})!void {
        const is_page = depth == 0 and self.is_page;
        const data = element_data.of(element) orelse return;
        const attribute = accessibility.attribute;
        const at: dl.Point = .{ .x = number(what.box.x), .y = number(what.box.y) };
        const box: dl.Rect = .of(at.x, at.y, number(what.box.width), number(what.box.height));
        if (what.begins and is_page) {
            if (attribute(element, "id")) |id| if (id.len != 0) try to.place(id, at);
            if (data.name.is(.html, "a")) if (attribute(element, "name")) |name| if (name.len != 0) try to.place(name, at);
            if (levelOf(data.name)) |level| try self.heading(element, level, at);
        }
        if (box.width <= 0 or box.height <= 0) return;
        const is_link = data.name.is(.html, "a") or data.name.is(.html, "area") or data.name.is(.svg, "a");
        if (!is_link) return;
        const url = (accessibility_tree.linkUrl(scratch, element) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else {}) orelse return;
        if (std.ascii.startsWithIgnoreCase(url, "javascript:")) return;
        try to.add(.link, .{ .rect = box, .target = try to.textOf(try self.inPage(scratch, element, url, is_page) orelse url) });
    }

    /// `#` and the name of the place that `url` leads to, if that is in the page itself.
    fn inPage(self: *Marks, scratch: Allocator, element: *Instance, url: []const u8, is_page: bool) Allocator.Error!?[]const u8 {
        if (!is_page) return null;
        const hash = std.mem.indexOfScalar(u8, url, '#') orelse return null;
        const own = self.address orelse own: {
            const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
            const all = interfaces.Document.get_URL(document) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
            defer element.ctx.allocator.free(all);
            self.address = try self.keep.dupe(u8, all[0 .. std.mem.indexOfScalar(u8, all, '#') orelse all.len]);
            break :own self.address.?;
        };
        if (!std.mem.eql(u8, url[0..hash], own)) return null;
        const name = try fragment_scroll.percentDecode(scratch, url[hash + 1 ..]);
        return try std.fmt.allocPrint(scratch, "#{s}", .{name});
    }

    fn heading(self: *Marks, element: *Instance, level: u32, at: dl.Point) Allocator.Error!void {
        var all = (interfaces.Node.get_textContent(element) catch return error.OutOfMemory) orelse return;
        defer all.deinit(element.ctx.allocator);
        var text: std.ArrayList(u8) = .empty;
        var words = std.mem.tokenizeAny(u8, all.asSlice(), " \t\n\r\x0c");
        while (words.next()) |word| {
            if (text.items.len != 0) try text.append(self.keep, ' ');
            try text.appendSlice(self.keep, word);
        }
        if (text.items.len != 0) try self.headings.append(self.keep, .{ .text = text.items, .level = level, .at = at });
    }
};

/// `color`, of a text whose background is not printed, as dark as a white sheet asks for: at least 4.5 times as dark as that by the contrast that a reader with low vision needs (WCAG 2.2 1.4.3), in its own
/// hue: where backgrounds are not printed "a user agent might [...] adjust text color to be sufficiently dark" (CSS Color Adjustment 1, `print-color-adjust: economy`). Chrome 160 and Safari 27.3 take the same amount off each colour that is near white, so
/// that `#ccc` is `#808080` and white is `#aaa`; Firefox 162 makes grey text black and leaves yellow as it is.
pub fn readable(color: dl.Color) dl.Color {
    const most = 1.05 / 4.5 - 0.05;
    var out = color;
    var luminance: f32 = 0;
    inline for (.{ "red", "green", "blue" }, .{ 0.2126, 0.7152, 0.0722 }) |name, share| luminance += share * linear(@field(color, name));
    if (luminance <= most) return color;
    inline for (.{ "red", "green", "blue" }) |name| @field(out, name) = encoded(linear(@field(color, name)) * most / luminance);
    return out;
}

/// sRGB's curve, and back.
fn linear(part: f32) f32 {
    return if (part <= 0.04045) part / 12.92 else std.math.pow(f32, (part + 0.055) / 1.055, 2.4);
}

fn encoded(part: f32) f32 {
    return if (part <= 0.0031308) part * 12.92 else 1.055 * std.math.pow(f32, part, 1.0 / 2.4) - 0.055;
}

test "a pale text is darker on paper, and a dark one is as it was" {
    for ([_]u24{ 0, 0x336699, 0xff0000, 0x767676 }) |dark| if (dark != 0xff0000) try std.testing.expectEqual(dl.Color.hex(dark), readable(.hex(dark)));
    const grey = readable(.white);
    try std.testing.expectApproxEqAbs(@as(f32, 0x76) / 255.0, grey.red, 0.005);
    const yellow = readable(.hex(0xffff00));
    try std.testing.expect(yellow.blue == 0 and yellow.red == yellow.green and yellow.red < 0.5);
}

fn levelOf(name: *const @import("element_name.zig").ElementName) ?u32 {
    inline for (.{ "h1", "h2", "h3", "h4", "h5", "h6" }, 1..) |own, level| if (name.is(.html, own)) return level;
    return null;
}

fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}
