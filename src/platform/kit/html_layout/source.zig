//! Reading Crane's tree and computed values through the LayoutSource Crane
//! gave the platform (protocol 6.9, tmp/plans/geo-design.md 2.1) - and
//! nothing else: html_layout never sees a DOM node, only LayoutNode ids.
//! Every string a read answers is borrowed until the next read: a caller
//! uses it at once or copies it into the pass's scratch.

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");

const LayoutNode = platform.LayoutNode;
const Text = @import("text_metrics.zig").Text;
const Allocator = std.mem.Allocator;

pub const Reader = struct {
    /// Borrowed, of who made this one: it has a function for each thing that is asked, and every part of a pass has a reader.
    source: *const platform.LayoutSource,
    /// Where child lists and copies go: the layout pass's scratch arena,
    /// reset when the pass is done.
    scratch: Allocator,

    /// The flat-tree children of `node` (pseudo-elements' boxes included),
    /// in the scratch.
    pub fn children(self: Reader, node: LayoutNode) Allocator.Error![]const LayoutNode {
        // (The declaration alone, as in `block.layoutBlockLevel`: 512 bytes a call, where most nodes have a child or two. What is read of them the source wrote before: as many as it answers.)
        @setRuntimeSafety(builtin.mode == .debug);
        var buffer: [64]LayoutNode = undefined;
        return self.childrenWith(&buffer, node);
    }

    /// The body element whose overflow and writing mode the page has, by the children of its html element: "the first such child element" that is a `body` (CSS Overflow 3 3.1.4, CSS Writing Modes 4 8),
    /// whether it has a box or not; 0 without one. (A `<frameset>` before it is the document's body for a script, HTML 3.1.4, and none here.)
    pub fn bodyAmong(self: Reader, all: []const LayoutNode) u64 {
        for (all) |child| {
            if (self.kind(child) != .element) continue;
            const named, const space = self.name(child);
            if (space == .html and std.mem.eql(u8, named, "body")) return child.id;
        }
        return 0;
    }

    fn childrenWith(self: Reader, buffer: *[64]LayoutNode, node: LayoutNode) Allocator.Error![]const LayoutNode {
        const count = self.source.children(self.source.context, node, buffer, buffer.len);
        if (count <= buffer.len) return try self.scratch.dupe(LayoutNode, buffer[0..count]);
        const list = try self.scratch.alloc(LayoutNode, count);
        const again = self.source.children(self.source.context, node, list.ptr, count);
        // The tree cannot change during a 6.9 call; a source that answers a
        // different count is read as far as both agree.
        return list[0..@min(again, count)];
    }

    pub fn kind(self: Reader, node: LayoutNode) platform.LayoutNodeKind {
        return self.source.kind(self.source.context, node);
    }

    pub fn parent(self: Reader, node: LayoutNode) LayoutNode {
        return self.source.parent(self.source.context, node);
    }

    /// A Text node's data or a pseudo-element's generated text, borrowed
    /// until the next read.
    pub fn text(self: Reader, node: LayoutNode) []const u8 {
        return self.source.text(self.source.context, node).slice();
    }

    /// `text`, and what is shown for it: for a node whose style has a `text_transform`.
    pub fn shownText(self: Reader, node: LayoutNode, by: LayoutNode) Text {
        const ask = self.source.shownText orelse return .same(self.text(node));
        const read = ask(self.source.context, node, by);
        return .{ .own = read.text.slice(), .shown = read.shown.slice(), .starts = read.starts };
    }

    /// Whether the text of `node` is in Chinese or Japanese.
    pub fn isIdeographic(self: Reader, node: LayoutNode) bool {
        const ask = self.source.isIdeographic orelse return false;
        return ask(self.source.context, node);
    }

    /// The language of the ideographs in the text of `node`.
    pub fn hanOf(self: Reader, node: LayoutNode) platform.LayoutHan {
        const ask = self.source.hanOf orelse return .unsaid;
        return ask(self.source.context, node);
    }

    /// An element's local name (borrowed: compare it at once) and namespace.
    pub fn name(self: Reader, node: LayoutNode) struct { []const u8, platform.LayoutNamespace } {
        var namespace: platform.LayoutNamespace = .other;
        const local = self.source.name(self.source.context, node, &namespace);
        return .{ local.slice(), namespace };
    }

    /// An attribute's value, copied into the scratch; null when absent.
    pub fn attribute(self: Reader, node: LayoutNode, attribute_name: []const u8) Allocator.Error!?[]const u8 {
        var present = false;
        const value = self.source.attribute(self.source.context, node, platform.Str.from(attribute_name), &present);
        if (!present) return null;
        return try self.scratch.dupe(u8, value.slice());
    }

    /// The computed style of an element or pseudo-element box, into `out`;
    /// false when it has none. box_tree keeps one copy per distinct value
    /// (StyleStore). Its list of families is settled (text_metrics
    /// `settleFamilies`): two lists with one face are one value here.
    pub fn style(self: Reader, node: LayoutNode, out: *platform.LayoutStyle) bool {
        out.* = .{};
        if (!self.source.style(self.source.context, node, out)) return false;
        if (out.display.box == .contents) self.standsAlone(node, out);
        @import("text_metrics.zig").settleFamilies(out);
        return true;
    }

    /// What a ::before or an ::after with `display: contents` writes stands in its element, and it has no box itself: here it is one on a line of which nothing is seen.
    noinline fn standsAlone(self: Reader, node: LayoutNode, out: *platform.LayoutStyle) void {
        const own = self.kind(node);
        if (own != .before and own != .after) return;
        const was = out.*;
        out.* = @import("box_tree.zig").anonymousStyle(&was);
        out.display = was.display;
        out.display.outer = .inline_;
        out.pictures = was.pictures;
        out.picture_count = was.picture_count;
    }

    /// The style of the ::first-letter of `block` in `around`, and its node (LayoutSource.letterStyle); null for one without.
    pub fn letterStyle(self: Reader, block: LayoutNode, around: LayoutNode, out: *platform.LayoutStyle) ?LayoutNode {
        const ask = self.source.letterStyle orelse return null;
        out.* = .{};
        const node = ask(self.source.context, block, around, out);
        if (node.id == 0) return null;
        @import("text_metrics.zig").settleFamilies(out);
        return node;
    }

    /// What is asked from here on is of what stands on `line`, a first one, with the ::first-line of as many of its blocks as `count`, or anywhere if that is null (LayoutSource.onFirstLine).
    pub fn onFirstLine(self: Reader, line: ?*const @import("first_line.zig").Kept, count: usize) void {
        const tell = self.source.onFirstLine orelse return;
        const its = line orelse return tell(self.source.context, .none, null, 0);
        tell(self.source.context, its.holder, its.blocks.items.ptr, @intCast(@min(count, its.blocks.items.len)));
    }

    /// The same with all of them.
    pub fn onLine(self: Reader, line: ?*const @import("first_line.zig").Kept) void {
        self.onFirstLine(line, std.math.maxInt(usize));
    }

    /// The pass's number for what `style` would answer for `node`
    /// (LayoutSource.styleNumber; GitHub #847); 0 when there is none.
    pub fn styleNumber(self: Reader, node: LayoutNode) u32 {
        const ask = self.source.styleNumber orelse return 0;
        return ask(self.source.context, node);
    }

    /// The pass's boxes are made (LayoutSource.boxesMade).
    pub fn boxesMade(self: Reader, document: LayoutNode) void {
        const tell = self.source.boxesMade orelse return;
        tell(self.source.context, document);
    }

    /// Whether a value a layout reads of `node` may have changed since the
    /// source last answered it (LayoutSource.styleChanged; GitHub #637):
    /// true from a source that cannot tell.
    pub fn styleChanged(self: Reader, node: LayoutNode) bool {
        const ask = self.source.styleChanged orelse return true;
        return ask(self.source.context, node);
    }

    pub fn naturalSize(self: Reader, node: LayoutNode) platform.NaturalSize {
        return self.source.naturalSize(self.source.context, node);
    }

    /// The foreignObject elements that the drawing of svg element `svg` shows, whose
    /// content box is `size` large (LayoutSource.foreignObjects; GitHub #1117), in the
    /// scratch.
    pub fn foreignObjects(self: Reader, svg: LayoutNode, size: platform.Size) Allocator.Error![]const platform.ForeignBox {
        const ask = self.source.foreignObjects orelse return &.{};
        var buffer: [8]platform.ForeignBox = undefined;
        const count = ask(self.source.context, svg, size, &buffer, buffer.len);
        if (count <= buffer.len) return try self.scratch.dupe(platform.ForeignBox, buffer[0..count]);
        const list = try self.scratch.alloc(platform.ForeignBox, count);
        return list[0..@min(count, ask(self.source.context, svg, size, list.ptr, count))];
    }

    /// The rows of the shape of float `node` (LayoutSource.floatShape), in the scratch; null for one that lines go around as they do around any other.
    pub fn floatShape(self: Reader, node: LayoutNode, boxes: *const platform.ClipBoxes, width: f64, lines: platform.ShapeLines) Allocator.Error!?[]const platform.ShapeRow {
        const ask = self.source.floatShape orelse return null;
        // (As many as it is high.)
        const room = try self.scratch.alloc(platform.ShapeRow, @intFromFloat(std.math.clamp(@ceil(if (lines.crosses) boxes.margin.width else boxes.margin.height), 0, 1 << 16)));
        return room[0..@min(room.len, ask(self.source.context, node, boxes, width, lines, room.ptr, @intCast(room.len)))];
    }

    /// What `shown` covers in `look` (LayoutSource.lettersInk); null where nobody knows.
    pub fn lettersInk(self: Reader, look: *const platform.LayoutStyle, shown: []const u8) ?platform.Rect {
        const ask = self.source.lettersInk orelse return null;
        var out: platform.Rect = .{};
        return if (ask(self.source.context, look, .from(shown), &out)) out else null;
    }

    /// Where words begin in `letters` that another is right before (LayoutSource.wordsIn), into `out`, in the scratch; false where nobody knows the words of its language.
    pub fn wordsIn(self: Reader, letters: []const u8, out: *std.ArrayList(u32)) Allocator.Error!bool {
        const ask = self.source.wordsIn orelse return false;
        try out.ensureTotalCapacity(self.scratch, 16);
        var count = ask(self.source.context, .from(letters), out.allocatedSlice().ptr, @intCast(out.capacity));
        if (count == platform.LayoutSource.no_words) return false;
        if (count > out.capacity) {
            try out.ensureTotalCapacity(self.scratch, count);
            count = @min(count, ask(self.source.context, .from(letters), out.allocatedSlice().ptr, @intCast(out.capacity)));
        }
        out.items.len = count;
        return true;
    }

    /// Whether there may be any in `document`.
    pub fn hasForeignObjects(self: Reader, document: LayoutNode) bool {
        const ask = self.source.foreignObjects orelse return false;
        var none: [1]platform.ForeignBox = undefined;
        return ask(self.source.context, document, .{}, &none, 0) != 0;
    }

    /// What element `node` of a formula says of its layout (LayoutSource.math).
    pub fn math(self: Reader, node: LayoutNode) platform.LayoutMath {
        var out: platform.LayoutMath = .{};
        const ask = self.source.math orelse return out;
        return if (ask(self.source.context, node, &out)) out else .{};
    }

    pub fn viewportSize(self: Reader, document: LayoutNode) platform.Size {
        return self.source.viewportSize(self.source.context, document);
    }

    pub fn quirksMode(self: Reader, document: LayoutNode) platform.QuirksMode {
        return self.source.quirksMode(self.source.context, document);
    }
};

/// The source's revision of `document`, read once per 6.9 call.
pub fn revision(source: *const platform.LayoutSource, document: LayoutNode) platform.LayoutRevision {
    var out: platform.LayoutRevision = .{};
    source.revision(source.context, document, &out);
    return out;
}
