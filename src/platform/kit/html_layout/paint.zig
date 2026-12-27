//! What there is to be seen of a layout, written as a display list (protocol 6.9 `displayList`; GitHub #717).
//!
//! In the order that a click is answered in (hit_test.zig `paintOrder`), each box where it is, seen through what is around it: that is all that a layout knows of a picture. What is seen of the
//! box itself - its colours, backgrounds, borders, the picture in it - the source writes, which has the styles (LayoutSource.paint), as an SVG drawing's shapes are the source's too. The letters are
//! written here: which one stands where is the layout's to know, and nobody kept it, so each text is gone over once more (page_text.zig).
//!
//! WHAT HOLDS WHAT. A list has a stack of transforms, clips and layers, and a box is painted under those of the boxes around it. The order of painting is not the tree's, so for each box in it is
//! worked out what it is to be under (`under`), and what is open is closed as far as the two are different (`open`). What is seen through one opacity or one filter comes without a break in the
//! order, for it is a stacking context's, and so nothing of the kind is closed and opened again.
//!
//! Nothing of this is kept: a picture is made when somebody asks for one.

const std = @import("std");
const platform = @import("platform");
const glyphs = @import("glyphs");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const moved = @import("moved.zig");
const page_text = @import("page_text.zig");
const scroll_mod = @import("scroll.zig");
const text_metrics = @import("text_metrics.zig");
const Corners = @import("corners.zig").Corners;
const Reader = @import("source.zig").Reader;

const dl = platform.display_list;
const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Rect = platform.Rect;
const Tree = box_tree.Tree;
const Error = error{ OutOfMemory, TooLarge };

pub const Painter = struct {
    tree: *Tree,
    frame: fragments.Frame,
    reader: Reader,
    to: *dl.Builder,
    /// All of the page that the picture may show, in the viewport's coordinates.
    canvas: Rect,
    corners: Corners,
    /// What the commands that come are under now, the outermost first.
    held: std.ArrayList(Held) = .empty,
    /// Outlines come after everything (CSS UI 4 3: "above all other boxes" is allowed, and what every browser does within a stacking context).
    outlines: std.ArrayList(Index) = .empty,
    /// The fonts of the list, by the page's font that they are.
    fonts: std.AutoArrayHashMapUnmanaged(*const anyopaque, ?Font) = .empty,

    const Font = struct { index: u32, file: glyphs.Font };

    const Held = struct {
        kind: Kind,
        box: Index,
        /// How many commands it opened.
        opened: u32 = 1,

        const Kind = enum {
            /// The box's own transform.
            transform,
            /// What its contents are seen through: a perspective.
            perspective,
            /// An opacity, a filter, a clip path.
            group,
            /// Its overflow.
            clip,
        };

        fn is(a: *const Held, b: *const Held) bool {
            return a.kind == b.kind and a.box == b.box;
        }
    };

    fn scratch(self: *const Painter) Allocator {
        return self.reader.scratch;
    }

    /// The page, whose boxes are painted in `order`.
    pub fn page(self: *Painter, order: []const Index) Error!void {
        if (self.tree.root == box_tree.none) return;
        const root = self.tree.root;
        _ = try self.ask(root, .canvas, self.canvas, .{ .whole = try self.placeOf(root) });
        for (order) |index| try self.one(index);
        for (self.outlines.items) |index| {
            try self.open(try self.under(index));
            try self.decorate(index, .outline);
        }
        try self.close(0);
    }

    fn one(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        if (self.tree.isSuppressed(index)) return;
        // (What is not seen itself may have something in it that is, which is another box.)
        const is_group = box.kind != .text and box.style.stacks;
        if (box.style.visibility != .visible and !is_group) return;
        if (self.tree.any_moved and self.matrices().isTurnedAway(index)) return;
        try self.open(try self.under(index));
        if (box.style.visibility != .visible) return;
        if (box.kind == .text) return self.letters(index);
        // (An anonymous box is no element: nothing is seen of it.)
        if (box.node.id == 0) return;
        try self.decorate(index, .box);
        if (box.replaced != .no) try self.decorate(index, .contents);
        try self.outlines.append(self.scratch(), index);
    }

    // Where it is.

    fn matrices(self: *const Painter) moved.Matrices {
        return .{ .tree = self.tree, .frame = self.frame };
    }

    /// The border box of `index`, without the captions of a table.
    fn placeOf(self: *const Painter, index: Index) Allocator.Error!Rect {
        const x, const y = self.tree.absolute(index);
        const by = self.frame.scrolledBy(self.tree, index);
        const size = self.tree.sizeOf(index);
        const above, const below = self.tree.captionsOf(index);
        return .{ .x = x - by.x, .y = y - by.y + above, .width = size.width, .height = size.height - above - below };
    }

    // What the source writes.

    /// `part` of box `index`, piece after piece.
    fn decorate(self: *Painter, index: Index, part: platform.BoxToPaint.Part) Error!void {
        const box = self.tree.get(index);
        if (box.kind != .inline_box and self.tree.piecesOf(index) == null) {
            const place = try self.placeOf(index);
            _ = try self.ask(index, part, place, .{ .whole = place });
            return;
        }
        const on_lines = box.kind == .inline_box;
        const pieces = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        const shown = if (on_lines) self.tree.shownFragments(index).len else pieces.len;
        var length: f64 = 0;
        for (pieces) |piece| length += if (on_lines) piece.width else piece.height;
        var before: f64 = 0;
        for (pieces, 0..) |piece, i| {
            // All of them in one row, of which this piece is where it stands.
            const whole: Rect = if (on_lines) .{ .x = piece.x - before, .y = piece.y, .width = length, .height = piece.height } else .{ .x = piece.x, .y = piece.y - before, .width = piece.width, .height = length };
            before += if (on_lines) piece.width else piece.height;
            if (i >= shown) continue;
            _ = try self.ask(index, part, piece, .{ .whole = whole, .begins = i == 0, .ends = i + 1 == pieces.len, .on_lines = on_lines });
        }
    }

    const Piece = struct { whole: Rect, begins: bool = true, ends: bool = true, on_lines: bool = false };

    /// How many commands the source left open.
    fn ask(self: *Painter, index: Index, part: platform.BoxToPaint.Part, place: Rect, piece: Piece) Error!u32 {
        const paint = self.reader.source.paint orelse return 0;
        const box = self.tree.get(index);
        if (box.node.id == 0) return 0;
        const what: platform.BoxToPaint = .{
            .part = part,
            .box = place,
            .border = box.border(),
            .padding = box.padding,
            .whole = piece.whole,
            .begins = piece.begins,
            .ends = piece.ends,
            .on_lines = piece.on_lines,
            .viewport = .{ .width = self.frame.viewport.width, .height = self.frame.viewport.height },
        };
        const opened = paint(self.reader.source.context, box.node, &what, self.to);
        return if (opened < 0) error.OutOfMemory else @intCast(opened);
    }

    // What it is under.

    /// What the commands of box `index` are to be under, the outermost first.
    ///
    /// Each box around it has its transform outside of what it is seen through as a group, as CSS has them (Filter Effects 1 5: a filter is done before the box is moved), and its clip in both. A clip
    /// holds what is in it by containing blocks and a group by the tree, so an absolutely positioned box may be in a group and not in a clip that the rest of that group is in: such a clip is
    /// moved into the group, where each box has its own. (A group that holds positioned boxes, by a filter or a transform, has all in it that the clip has, and stays in it.)
    fn under(self: *Painter, index: Index) Error![]const Held {
        const tree = self.tree;
        const allocator = self.scratch();
        var around: std.ArrayList(Index) = .empty;
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            try around.append(allocator, at);
            // Nothing around what is in the top layer moves it or clips it.
            if (tree.get(at).style.top_layer and tree.get(at).kind != .text) break;
        }
        var clips: std.ArrayList(Index) = .empty;
        at = tree.scrolledIn(index);
        while (at != box_tree.none) : (at = tree.scrolledIn(at)) {
            const box = tree.get(at);
            if (box.parent == box_tree.none and !box.style.paint_containment) break;
            if (scroll_mod.shows(tree, at, tree.sizeOf(at)) != null) try clips.append(allocator, at);
        }
        var out: std.ArrayList(Held) = .empty;
        var loose: std.ArrayList(Held) = .empty;
        while (around.pop()) |outer| {
            const box = tree.get(outer);
            // (A text has the style of its element, which is around it.)
            if (box.kind == .text) continue;
            if (tree.any_moved and self.matrices().around(outer, .own) != null) {
                try out.appendSlice(allocator, loose.items);
                loose.clearRetainingCapacity();
                try out.append(allocator, .{ .kind = .transform, .box = outer });
            }
            if (box.style.stacks and box.node.id != 0) {
                if (box.holdsFixed()) {
                    try out.appendSlice(allocator, loose.items);
                    loose.clearRetainingCapacity();
                }
                try out.append(allocator, .{ .kind = .group, .box = outer });
            }
            if (outer == index) continue;
            if (tree.any_moved and self.matrices().around(outer, .contents) != null) {
                try out.appendSlice(allocator, loose.items);
                loose.clearRetainingCapacity();
                try out.append(allocator, .{ .kind = .perspective, .box = outer });
            }
            if (std.mem.indexOfScalar(Index, clips.items, outer) != null) try loose.append(allocator, .{ .kind = .clip, .box = outer });
        }
        try out.appendSlice(allocator, loose.items);
        return out.items;
    }

    /// Closes what is open and not wanted, and opens the rest of what is.
    fn open(self: *Painter, wanted: []const Held) Error!void {
        var same: usize = 0;
        while (same < wanted.len and same < self.held.items.len and self.held.items[same].is(&wanted[same])) same += 1;
        try self.close(same);
        for (wanted[same..]) |one_of_them| {
            var held = one_of_them;
            const index = held.box;
            switch (held.kind) {
                .transform, .perspective => try self.addMatrix(&(self.matrices().around(index, if (held.kind == .transform) .own else .contents).?)),
                .group => {
                    const place = try self.placeOf(index);
                    held.opened = try self.ask(index, .group, place, .{ .whole = place });
                },
                .clip => try self.addClip(index),
            }
            try self.held.append(self.scratch(), held);
        }
    }

    fn close(self: *Painter, count: usize) Error!void {
        while (self.held.items.len > count) {
            const held = self.held.pop().?;
            if (held.opened == 0) continue;
            if (held.kind == .group) {
                const place = try self.placeOf(held.box);
                _ = try self.ask(held.box, .group_end, place, .{ .whole = place });
            }
            for (0..held.opened) |_| try self.to.pop();
        }
    }

    fn addMatrix(self: *Painter, matrix: *const [16]f64) Error!void {
        const m = moved.seenOf(matrix);
        if (m[6] == 0 and m[7] == 0 and m[8] == 1) return self.to.add(.transform, .{ .a = number(m[0]), .b = number(m[3]), .c = number(m[1]), .d = number(m[4]), .e = number(m[2]), .f = number(m[5]) });
        var out: dl.Projection = undefined;
        for (&out.m, m) |*to, n| to.* = number(n);
        return self.to.add(.projection, out);
    }

    fn addClip(self: *Painter, index: Index) Error!void {
        const size = self.tree.sizeOf(index);
        const shows = scroll_mod.shows(self.tree, index, size).?;
        const place = try self.placeOf(index);
        const above, _ = self.tree.captionsOf(index);
        // An axis on which it clips nothing ends where the canvas does.
        const left = @max(place.x + shows.edges.left, self.canvas.x - 1);
        const top = @max(place.y - above + shows.edges.top, self.canvas.y - 1);
        const right = @min(place.x + shows.edges.right, self.canvas.x + self.canvas.width + 1);
        const bottom = @min(place.y - above + shows.edges.bottom, self.canvas.y + self.canvas.height + 1);
        var clip: dl.ClipRect = .{ .shape = .{ .rect = rectOf(.{ .x = left, .y = top, .width = @max(0, right - left), .height = @max(0, bottom - top) }) } };
        if (self.corners.inside(index, shows)) |own| for (own.radii, &clip.shape.radii) |radius, *to| {
            to.* = .{ .x = number(radius[0]), .y = number(radius[1]) };
        };
        return self.to.add(.clip_rect, clip);
    }

    // Its letters.

    fn letters(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        var look: platform.TextLook = .{};
        const node = if (box.node.id != 0) box.node else self.tree.elementOf(index);
        if (self.reader.source.textLook) |ask_look| if (!ask_look(self.reader.source.context, node, &look)) return;
        if (look.color.alpha == 0 and look.stroke == 0) return;
        const asked: page_text.Asked = .{ .tree = self.tree, .frame = self.frame, .reader = self.reader };
        var run: Run = .{ .painter = self, .look = look, .size = box.style.font_size };
        const font: text_metrics.Font = .of(box.style);
        var lines: page_text.Drawn = try .of(asked, index);
        while (lines.next()) |letter| {
            if (letter.begins_line) try run.end();
            const owner = ownerOf(font.face, letter.character);
            const its = try self.fontOf(owner) orelse {
                try run.end();
                continue;
            };
            const glyph = its.file.glyphOf(letter.character);
            try run.add(its.index, owner.scale, .{ .id = glyph, .x = number(letter.x), .y = number(letter.y) }, letter.shown);
        }
        try run.end();
    }

    const Owner = struct {
        /// A page's font (`LayoutFace.font`), or a built-in face of text_metrics.zig.
        font: union(enum) { page: *const anyopaque, installed: *const text_metrics.Face },
        /// How large its letters are beside the font size.
        scale: f64 = 1,
    };

    /// In which font a character is shown that is measured in `face`.
    fn ownerOf(face: *const text_metrics.Face, character: u21) Owner {
        const its = if (face.page) |fonts| switch (fonts.fontOf(character)) {
            .page => |own| return .{ .font = .{ .page = own.font }, .scale = own.scale },
            .installed => |installed| installed,
        } else face;
        return .{ .font = .{ .installed = its } };
    }

    /// The font as the list has it, which it has once; null for one whose letters nobody can draw.
    fn fontOf(self: *Painter, owner: Owner) Error!?Font {
        const key: *const anyopaque = switch (owner.font) {
            .page => |font| font,
            // (The built-in faces are to come: glyphs.builtin.)
            .installed => return null,
        };
        const entry = try self.fonts.getOrPut(self.scratch(), key);
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = null;
        const ask_file = self.reader.source.fontFile orelse return null;
        var file: platform.FontFile = .{ .data = "" };
        if (!ask_file(self.reader.source.context, key, &file)) return null;
        const own = glyphs.Font.open(self.scratch(), file.data, file.face, &.{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => return null,
        };
        entry.value_ptr.* = .{ .index = try self.to.font(.{ .data = file.data, .face = file.face, .key = file.key }, &.{}), .file = own };
        return entry.value_ptr.*;
    }

    /// Letters beside one another that are one command: of one font, on one line.
    const Run = struct {
        painter: *Painter,
        look: platform.TextLook,
        size: f64,
        font: u32 = 0,
        scale: f64 = 1,
        letters: std.ArrayList(dl.Builder.Glyph) = .empty,
        text: std.ArrayList(u8) = .empty,

        fn add(self: *Run, font: u32, scale: f64, glyph: dl.Builder.Glyph, shown: []const u8) Error!void {
            if (self.letters.items.len != 0 and (font != self.font or scale != self.scale)) try self.end();
            self.font = font;
            self.scale = scale;
            var own = glyph;
            own.text = @intCast(self.text.items.len);
            try self.letters.append(self.painter.scratch(), own);
            try self.text.appendSlice(self.painter.scratch(), shown);
        }

        fn end(self: *Run) Error!void {
            defer {
                self.letters.clearRetainingCapacity();
                self.text.clearRetainingCapacity();
            }
            if (self.letters.items.len == 0) return;
            const to = self.painter.to;
            const run: dl.GlyphRun = .{
                .font = self.font,
                .size = number(self.size * self.scale),
                .glyphs = try to.glyphsOf(self.letters.items),
                .text = try to.textOf(self.text.items),
                .paint = .of(self.look.color),
            };
            if (self.look.color.alpha != 0) try to.add(.glyphs, run);
            if (self.look.stroke > 0) {
                var line = run;
                line.outline = number(self.look.stroke);
                line.paint = .of(self.look.stroke_color);
                try to.add(.glyphs, line);
            }
        }
    };
};

/// A number that a list may have: none that is infinite.
fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}

fn rectOf(rect: Rect) dl.Rect {
    return .of(number(rect.x), number(rect.y), number(@max(0, rect.width)), number(@max(0, rect.height)));
}
