//! What a page on paper has besides its picture (protocol 6.9 `BoxToPaint.Part.link`; GitHub #717): where its links lead, the places in it that a link may lead to, and its headings, of which a
//! reader makes a table of contents. Asked of each box when a page is printed, and at no other time.

const std = @import("std");
const platform = @import("platform");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const accessibility = @import("accessibility.zig");
const accessibility_tree = @import("accessibility_tree.zig");
const document_scripts = @import("document_scripts.zig");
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
    headings: std.ArrayList(Heading) = .empty,
    /// The address of the page without what is behind `#`; null until a link asks.
    address: ?[]const u8 = null,

    pub const Heading = struct { text: []const u8, level: u32, at: dl.Point };

    /// Piece `what` of the box of `element`, in the page itself or (`depth` more than 0) in a frame of it.
    pub fn of(self: *Marks, scratch: Allocator, element: *Instance, what: *const platform.BoxToPaint, to: *dl.Builder, depth: u32) (Allocator.Error || error{TooLarge})!void {
        const data = element_data.of(element) orelse return;
        const attribute = accessibility.attribute;
        const at: dl.Point = .{ .x = number(what.box.x), .y = number(what.box.y) };
        const box: dl.Rect = .of(at.x, at.y, number(what.box.width), number(what.box.height));
        if (what.begins and depth == 0) {
            if (attribute(element, "id")) |id| if (id.len != 0) try to.place(id, at);
            if (data.name.is(.html, "a")) if (attribute(element, "name")) |name| if (name.len != 0) try to.place(name, at);
            if (levelOf(data.name)) |level| try self.heading(scratch, element, level, at);
        }
        if (box.width <= 0 or box.height <= 0) return;
        const is_link = data.name.is(.html, "a") or data.name.is(.html, "area") or data.name.is(.svg, "a");
        if (!is_link) return;
        const url = (accessibility_tree.linkUrl(scratch, element) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else {}) orelse return;
        if (std.ascii.startsWithIgnoreCase(url, "javascript:")) return;
        try to.add(.link, .{ .rect = box, .target = try to.textOf(try self.inPage(scratch, element, url, depth) orelse url) });
    }

    /// `#` and the name of the place that `url` leads to, if that is in the page itself.
    fn inPage(self: *Marks, scratch: Allocator, element: *Instance, url: []const u8, depth: u32) Allocator.Error!?[]const u8 {
        if (depth != 0) return null;
        const hash = std.mem.indexOfScalar(u8, url, '#') orelse return null;
        const own = self.address orelse own: {
            const all = document_scripts.urlOf((interfaces.Node.get_ownerDocument(element) catch null) orelse return null);
            self.address = try self.keep.dupe(u8, all[0 .. std.mem.indexOfScalar(u8, all, '#') orelse all.len]);
            break :own self.address.?;
        };
        if (!std.mem.eql(u8, url[0..hash], own)) return null;
        const name = try fragment_scroll.percentDecode(scratch, url[hash + 1 ..]);
        return try std.fmt.allocPrint(scratch, "#{s}", .{name});
    }

    fn heading(self: *Marks, scratch: Allocator, element: *Instance, level: u32, at: dl.Point) Allocator.Error!void {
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

fn levelOf(name: *const @import("element_name.zig").ElementName) ?u32 {
    inline for (.{ "h1", "h2", "h3", "h4", "h5", "h6" }, 1..) |own, level| if (name.is(.html, own)) return level;
    return null;
}

fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}
