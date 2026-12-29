//! `<meta name="viewport">` and the phone that a host has a tab emulate (CDP Emulation.setDeviceMetricsOverride with `mobile`).
//!
//! A browser on a desk lays a page out as wide as its window. One on a phone lays it out as wide as the page's viewport tag says, or 980
//! pixels wide when it says nothing, for a page of that kind was made for a desk; and it shows the whole width of the page on its small
//! screen. The one size is the page's layout viewport, which its containing block, its media queries and its `innerWidth` are of; the
//! other is the visual viewport, whose scale says how much larger or smaller the page's pixels are shown.
//!
//! How a tag is read is CSS Viewport 1, 3.2 (specs/w3c/css-viewport-1.md). What its properties come to is no longer in there; it was in
//! CSS Device Adaptation 1 (W3C Working Draft, 29 March 2016), 10.4 "Translation into @viewport descriptors" and 7 "Constraining
//! procedure", which Chromium has to this day (HTMLMetaElement::GetViewportDescriptionFromContentAttribute, ViewportDescription::Resolve)
//! and which this is. The bounds of the scale where a tag has none, 0.25 and 5, and 980 pixels are Chromium's and WebKit's.
//!
//! `innerWidth` and `innerHeight` are the layout viewport's (CSSOM View 4). In Chromium they are of what the screen shows of the page at
//! its least scale, which is another size where a tag has a height, a least scale of its own or more than 1,600 pixels, and on a page
//! with something wider than its viewport: a width that moves with what is on the page is none that a page can lay itself out by.
//!
//! The tag that counts is the one that was put into the document, or changed, last, wherever it stands, and one that is taken away takes
//! nothing with it, as in Chromium and in WebKit (Gecko goes back to the one before). A tab that begins to emulate a phone, and a
//! document that history brings back, take the last one of the tree.
const std = @import("std");
const dom = @import("dom");
const infra = @import("infra");
const browsing_context = @import("browsing_context.zig");
const BrowsingContext = browsing_context.BrowsingContext;
const ViewportSize = browsing_context.ViewportSize;
const InstancePtr = browsing_context.InstancePtr;
const NodeBase = dom.NodeBase;

pub const Size = struct { width: f64, height: f64 };

/// What a page is laid out at, and how much larger than its own its pixels are shown at first.
pub const Layout = struct { width: f64, height: f64, scale: f64 };

/// The width of a page that has no tag, on a device that is not wider.
const fallback_width: f64 = 980;
const least_scale: f64 = 0.25;
const most_scale: f64 = 5;

const Length = union(enum) {
    pixels: f64,
    device_width,
    device_height,

    /// 10.4: a number is as many pixels, from 1 to 10,000; a negative one, and what is neither a number nor the device's, is none.
    fn parse(value: []const u8) ?Length {
        if (std.ascii.eqlIgnoreCase(value, "device-width")) return .device_width;
        if (std.ascii.eqlIgnoreCase(value, "device-height")) return .device_height;
        const number = numberOf(value) orelse return null;
        return if (number < 0) null else .{ .pixels = std.math.clamp(number, 1, 10_000) };
    }

    fn of(self: Length, device: Size) f64 {
        return switch (self) {
            .pixels => |pixels| pixels,
            .device_width => device.width,
            .device_height => device.height,
        };
    }
};

/// What a viewport tag says; all of it nothing for a page that has none.
pub const Tag = struct {
    width: ?Length = null,
    height: ?Length = null,
    initial_scale: ?f64 = null,
    minimum_scale: ?f64 = null,
    maximum_scale: ?f64 = null,
    user_scalable: bool = true,

    /// CSS Viewport 1, 3.2 "Parse-Content(S)", of a tag's `content`.
    pub fn parse(content: []const u8) Tag {
        var tag: Tag = .{};
        var i: usize = 0;
        while (true) {
            while (i < content.len and isBetween(content[i])) i += 1;
            if (i == content.len) return tag;
            i = tag.parseProperty(content, i);
        }
    }

    /// "Parse-Property(S, i)": where it ends.
    fn parseProperty(self: *Tag, content: []const u8, start: usize) usize {
        var i = start;
        while (i < content.len and !isBetween(content[i])) i += 1;
        const name = content[start..i];
        while (i < content.len and !isSeparator(content[i]) and content[i] != '=') i += 1;
        while (i < content.len and (isWhitespace(content[i]) or content[i] == '=')) i += 1;
        if (i == content.len or isSeparator(content[i])) return i;
        const value_start = i;
        while (i < content.len and !isBetween(content[i])) i += 1;
        self.set(name, content[value_start..i]);
        return i;
    }

    /// "Set-Property", with what 10.4 makes of each value.
    fn set(self: *Tag, name: []const u8, value: []const u8) void {
        const Property = enum { width, height, @"initial-scale", @"minimum-scale", @"maximum-scale", @"user-scalable" };
        var buffer: [16]u8 = undefined;
        if (name.len > buffer.len) return;
        switch (std.meta.stringToEnum(Property, std.ascii.lowerString(&buffer, name)) orelse return) {
            // One that says nothing leaves what an earlier one said.
            .width => self.width = Length.parse(value) orelse self.width,
            .height => self.height = Length.parse(value) orelse self.height,
            .@"initial-scale" => self.initial_scale = scaleOf(value),
            .@"minimum-scale" => self.minimum_scale = scaleOf(value),
            .@"maximum-scale" => self.maximum_scale = scaleOf(value),
            .@"user-scalable" => self.user_scalable = std.ascii.eqlIgnoreCase(value, "yes") or std.ascii.startsWithIgnoreCase(value, "device-") or @abs(numberOf(value) orelse 0) >= 1,
        }
    }

    /// 10.4 "initial-scale, minimum-scale, maximum-scale": from 0.1 to 10; null for a negative number.
    fn scaleOf(value: []const u8) ?f64 {
        if (std.ascii.eqlIgnoreCase(value, "yes")) return 1;
        if (std.ascii.startsWithIgnoreCase(value, "device-")) return 10;
        const number = numberOf(value) orelse 0;
        return if (number < 0) null else std.math.clamp(number, 0.1, 10);
    }

    /// 7 "Constraining procedure", on a device of the size `device`. `contents`: how wide the page is that is laid out so, 0 while it is not.
    pub fn layout(self: Tag, device: Size, contents: f64) Layout {
        // The largest scale is never less than the least; but a least one that is said is no more than the usual largest where none is.
        const said_least = self.minimum_scale orelse least_scale;
        const most = if (self.maximum_scale) |said| @max(said, said_least) else most_scale;
        const least = @min(said_least, most);
        const given: ?f64 = if (self.initial_scale) |scale| std.math.clamp(scale, least, most) else null;
        // "extend-to-zoom": as much of the page as the device shows at its largest scale.
        const extend = @min(given orelse most, most);
        const extended: Size = .{ .width = device.width / extend, .height = device.height / extend };

        const width: ?f64 = if (self.width) |said|
            @max(extended.width, said.of(device))
        else if (given == null)
            @max(extended.width, fallback_width, device.width)
        else if (self.height == null)
            extended.width
        else
            null;
        const height: ?f64 = if (self.height) |said| @max(extended.height, said.of(device)) else null;
        const ratio = if (device.height > 0 and device.width > 0) device.width / device.height else 1;
        const laid: Size = if (width) |w|
            .{ .width = w, .height = height orelse w / ratio }
        else if (height) |h|
            .{ .width = h * ratio, .height = h }
        else
            device;

        // The scale that shows the page's whole width, where the tag gives none, with what is on it beside what it is laid out at; and where the user may not change it, the height of that
        // alone. So Chrome 160 answers (tests/devtools/sel667_phone_contents_test.zig).
        const whole = if (self.user_scalable) @max(laid.width, contents) else laid.width;
        const fits = if (whole > 0) device.width / whole else 1;
        const fits_all = @max(fits, if (laid.height > 0) device.height / laid.height else 1);
        const scale = given orelse std.math.clamp(if (self.user_scalable) fits else fits_all, least, most);
        return .{ .width = laid.width, .height = laid.height, .scale = scale };
    }
};

/// A phone, or another device whose browser goes by the tag, that a top-level traversable emulates: `BrowsingContext.phone`, with the
/// size that its page is laid out at as the traversable's `viewport_override`.
pub const Phone = struct {
    device: ViewportSize,
    tag: Tag = .{},
    /// The scale that the page is shown at: VisualViewport's `scale`.
    scale: f64 = 1,
    /// How wide the page is as far as a frame has laid it out (`contentsMoved`).
    contents: f64 = 0,

    /// The visual viewport's size, in the page's pixels.
    pub fn visual(self: Phone) Size {
        return .{ .width = @as(f64, @floatFromInt(self.device.width)) / self.scale, .height = @as(f64, @floatFromInt(self.device.height)) / self.scale };
    }

    fn layOut(self: *Phone) ViewportSize {
        const layout = self.tag.layout(.{ .width = @floatFromInt(self.device.width), .height = @floatFromInt(self.device.height) }, self.contents);
        self.scale = layout.scale;
        return .{ .width = @intFromFloat(@min(layout.width, max_side)), .height = @intFromFloat(@min(layout.height, max_side)) };
    }

    const max_side: f64 = 1 << 30;
};

/// The top-level traversable `traversable` emulates a phone of the size `device` from now on.
pub fn emulate(traversable: *BrowsingContext, device: ViewportSize) void {
    traversable.phone = .{ .device = device };
    shows(traversable, traversable.getActiveDocument());
}

/// `traversable` shows `document` now, a new one or one that history brings back.
pub fn shows(traversable: *BrowsingContext, document: ?InstancePtr) void {
    const phone = if (traversable.phone) |*phone| phone else return;
    phone.tag = if (document) |shown| lastOf(shown) else .{};
    phone.contents = 0;
    traversable.viewport_override = phone.layOut();
}

/// `content` is what a viewport tag of `document` says that was put into it, or changed, just now. `traversable` is the navigable whose
/// active window is the document's: nothing but in a tab that emulates a phone.
pub fn processed(traversable: *BrowsingContext, document: InstancePtr, content: []const u8) void {
    const phone = if (traversable.phone) |*phone| phone else return;
    if (traversable.getActiveDocument() != document) return;
    phone.tag = .parse(content);
    const before = traversable.viewport_override;
    // (How wide the contents are is known of the page as it was laid out: of another width they are looked at with the next frame.)
    const contents = phone.contents;
    phone.contents = 0;
    var after = phone.layOut();
    if (before) |b| if (b.width == after.width) {
        phone.contents = contents;
        after = phone.layOut();
    };
    traversable.viewport_override = after;
    // The layout's, the media queries' and the style's answers are of another size, and the page hears of it with its next frame.
    traversable.layoutInputsMoved();
    if (before) |b| if (b.width == after.width and b.height == after.height) return;
    dom.update_the_rendering.requestFrame(@ptrCast(@alignCast(document)));
}

/// The phone that `traversable` emulates, where the scale that it shows its page at goes by how wide the contents of that are: it is as small as makes all of them fit, which may be wider than
/// what the page is laid out at - one for a desk without a tag, or a menu that waits beside the page. A tag that says a scale, or that nobody may change it, says all.
pub fn goesByContents(traversable: *BrowsingContext) ?*Phone {
    const phone = if (traversable.phone) |*phone| phone else return null;
    return if (traversable.parent == null and phone.tag.initial_scale == null and phone.tag.user_scalable) phone else null;
}

/// Its page, laid out for a frame, is `contents` pixels wide. Whether it is shown at another scale from now on, which the visual viewport hears of with the next frame.
pub fn contentsMoved(phone: *Phone, contents: f64) bool {
    if (contents == phone.contents) return false;
    phone.contents = contents;
    const before = phone.scale;
    _ = phone.layOut();
    return phone.scale != before;
}

/// What the last viewport tag of `document`, in the order of the tree, says.
fn lastOf(document: InstancePtr) Tag {
    const root = dom.instance_bridge.getNodeBase(@ptrCast(@alignCast(document))) orelse return .{};
    var last: ?[]const u8 = null;
    var next: ?*NodeBase = root.firstChild();
    while (next) |node| {
        if (node.node_type == NodeBase.ELEMENT_NODE) if (dom.instance_bridge.getInstance(node)) |element| {
            if (contentOf(@ptrCast(element))) |content| last = content;
        };
        if (node.firstChild()) |child| {
            next = child;
            continue;
        }
        var current = node;
        next = while (true) {
            if (current.next_sibling) |sibling| break sibling;
            const parent = current.parent_node orelse break null;
            if (parent == root) break null;
            current = parent;
        };
    }
    return if (last) |content| .parse(content) else .{};
}

/// The `content` of `element` if that is an HTML viewport tag: one with no content says nothing.
pub fn contentOf(element: InstancePtr) ?[]const u8 {
    const data = dom.element_data.of(@ptrCast(@alignCast(element))) orelse return null;
    if (!std.mem.eql(u8, data.namespaceSlice() orelse return null, infra.namespaces.HTML_NAMESPACE) or !std.mem.eql(u8, data.localName(), "meta")) return null;
    const name = data.findAttribute(null, "name") orelse return null;
    if (!std.ascii.eqlIgnoreCase(name.value, "viewport")) return null;
    return (data.findAttribute(null, "content") orelse return null).value;
}

fn isWhitespace(byte: u8) bool {
    return byte == '\t' or byte == '\n' or byte == '\r' or byte == ' ';
}

fn isSeparator(byte: u8) bool {
    return byte == ',' or byte == ';';
}

fn isBetween(byte: u8) bool {
    return isWhitespace(byte) or isSeparator(byte) or byte == '=';
}

/// 3.2, step 1 of a value: the number that a prefix of it is, as `strtod` reads one (but for its words, `inf` and `nan`).
fn numberOf(value: []const u8) ?f64 {
    var i: usize = 0;
    if (i < value.len and (value[i] == '+' or value[i] == '-')) i += 1;
    const whole = i;
    while (i < value.len and std.ascii.isDigit(value[i])) i += 1;
    var digits = i - whole;
    if (i < value.len and value[i] == '.') {
        const point = i;
        i += 1;
        while (i < value.len and std.ascii.isDigit(value[i])) i += 1;
        digits += i - point - 1;
        // The point alone after digits is no part of a number that std reads.
        if (i == point + 1) i = point;
    }
    if (digits == 0) return null;
    if (i < value.len and (value[i] == 'e' or value[i] == 'E')) {
        var j = i + 1;
        if (j < value.len and (value[j] == '+' or value[j] == '-')) j += 1;
        const exponent = j;
        while (j < value.len and std.ascii.isDigit(value[j])) j += 1;
        if (j > exponent) i = j;
    }
    return std.fmt.parseFloat(f64, value[0..i]) catch null;
}
