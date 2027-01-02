//! A display list as drawing: each command where the matrices around it put it on the paper, and nothing of what the clips around it leave nothing of. What a list has that PDF has
//! not is drawn as pixels by who can (`Options.draw`), and its texts are there unseen, so that they are found and copied all the same.

const std = @import("std");
const invariant = @import("invariant");
const dl = @import("display_list");
const root = @import("root.zig");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const gradients = @import("gradients.zig");
const tiles = @import("tiles.zig");
const lines = @import("lines.zig");
const sheets = @import("sheets.zig");
const contents = @import("content.zig");
const documents = @import("document.zig");
const Reaches = @import("reach.zig").Reaches;
const Content = contents.Content;
const Document = documents.Document;
const Allocator = std.mem.Allocator;
const Matrix = shapes.Matrix;
const Box = shapes.Box;
const Text = files.Text;
const Error = files.Error;

pub const Player = struct {
    doc: *Document,
    list: *const dl.List,
    content: *Content,
    now: Now,
    /// Where the list itself is on the paper, and the first of the commands that are played: for who has to draw all that is there so far once more.
    base: Matrix,
    first: u32 = 0,
    levels: std.ArrayList(Level) = .empty,
    /// The path that is being made.
    path: Text,
    /// Where links are written: null for what is no page's own.
    links: ?*const documents.Maker.Links = null,
    /// How texts are drawn: unseen where a picture shows them.
    is_unseen: bool = false,
    /// How deep frames are in one another.
    depth: u32 = 0,
    /// What the filters around this make of each colour, the one that comes last first (`sheets.openFilters`).
    tints: std.ArrayList(Tint) = .empty,

    pub const Now = struct {
        /// From the list to the paper.
        matrix: Matrix,
        /// Nothing outside of this is seen.
        clip: Box,
        /// So many of `tints` are of what is around this.
        tints: u32 = 0,
    };

    /// `dl.Filter.numbers` of a `color_matrix`.
    pub const Tint = [20]f32;

    const Level = struct {
        before: Now,
        opened: union(enum) { nothing, clip, sheet: *sheets.Sheet },
    };

    pub fn init(doc: *Document, list: *const dl.List, content: *Content, matrix: Matrix, clip: Box) Player {
        return .{ .doc = doc, .list = list, .content = content, .now = .{ .matrix = matrix, .clip = clip }, .base = matrix, .path = .init(doc.allocator) };
    }

    pub fn deinit(self: *Player) void {
        for (self.levels.items) |level| switch (level.opened) {
            .sheet => |sheet| sheet.destroy(),
            else => {},
        };
        self.levels.deinit(self.doc.allocator);
        self.tints.deinit(self.doc.allocator);
        self.path.deinit();
        self.* = undefined;
    }

    /// Whether the commands of `range` put something on what there is so far, not on a sheet, in a way that changes that where they have nothing.
    pub fn takesSoFar(list: *const dl.List, range: dl.Range) bool {
        for (list.commandsOf(range)) |command| if (command.op == .layer and sheets.blendOf(list.tables.layer[command.index].mode) == null) return true;
        return false;
    }

    /// (One that blends may cut out what is under it, whatever it shows itself.)
    fn isUnseenLayer(self: *const Player, command: dl.Command) bool {
        if (command.op != .layer) return false;
        const layer = &self.list.tables.layer[command.index];
        return layer.opacity <= 0 and layer.mode == .normal;
    }

    /// Where the `pop` is that ends command `from`.
    pub fn endOf(commands: []const dl.Command, from: usize) usize {
        var depth: usize = 0;
        for (commands[from..], from..) |command, i| {
            if (command.op.holds()) depth += 1;
            if (command.op == .pop) depth -= 1;
            if (depth == 0) return i;
        }
        invariant.fail(@src(), "what a list opens it closes");
    }

    pub fn play(self: *Player, range: dl.Range) Error!void {
        self.first = range.start;
        return self.playSome(range, false);
    }

    /// The same of what is on a sheet, whose larger parts may come again on other ones (`Document.putAgain`).
    pub fn playBlocks(self: *Player, range: dl.Range) Error!void {
        self.first = range.start;
        return self.playSome(range, true);
    }

    /// So many commands a part has to have to be looked for on other sheets.
    const least_block = 8;

    /// The commands of `range`, one with all that it holds.
    fn playBlock(self: *Player, range: dl.Range) Error!void {
        const content = self.content;
        defer self.content = content;
        var own: Content = .init(self.doc.allocator);
        defer own.deinit();
        own.outer = content.outer;
        self.content = &own;
        try self.playSome(range, false);
        if (!try self.doc.putAgain(content, &own)) try self.doc.put(content, &own);
    }

    fn playSome(self: *Player, range: dl.Range, has_blocks: bool) Error!void {
        const allocator = self.doc.allocator;
        const commands = self.list.commandsOf(range);
        const reaches = try self.doc.reachesOf(self.list);
        const more = 2 / self.doc.grid().per;
        // The texts up to there stand on their line in the order of the list.
        var ordered: usize = 0;
        var i: usize = 0;
        while (i < commands.len) : (i += 1) {
            const command = commands[i];
            const at = range.start + i;
            const row = Reaches.row;
            if (at % row == 0 and commands.len - i >= row and reaches.rows[at / row].isBeside(self.now.matrix, self.now.clip, more)) {
                i += row - 1;
                continue;
            }
            if (reaches.each[at].isBeside(self.now.matrix, self.now.clip, more)) {
                if (command.op.holds()) i = endOf(commands, i);
                continue;
            }
            if (command.op.holds()) {
                // What nobody sees is not in the document, where a search would find its letters: what is in a group with opacity 0 is in no PDF of Chrome 160, Firefox 162 and Safari 27.3.
                if (self.now.clip.isEmpty() or self.isUnseenLayer(command)) {
                    i = endOf(commands, i);
                    continue;
                }
                if (has_blocks and self.levels.items.len == 0) {
                    const end = endOf(commands, i);
                    const block: dl.Range = .{ .start = @intCast(at), .len = @intCast(end - i + 1) };
                    if (block.len >= least_block and !takesSoFar(self.list, block)) {
                        try self.playBlock(block);
                        i = end;
                        continue;
                    }
                }
                try self.levels.ensureUnusedCapacity(allocator, 1);
            } else if (command.op != .pop and self.now.clip.isEmpty()) continue;
            if (command.op == .glyphs and i >= ordered) {
                const line = try lines.of(allocator, self.list, commands, reaches.each[range.start..][0..commands.len], i);
                ordered = i + line.len;
                if (line.order) |order| {
                    defer allocator.free(order);
                    for (order) |own| if (!reaches.each[range.start + own].isBeside(self.now.matrix, self.now.clip, more)) try self.leaf(commands[own]);
                    i = ordered - 1;
                    continue;
                }
            }
            const before = self.now;
            switch (self.list.item(command)) {
                .transform => |m| {
                    self.now.matrix = self.now.matrix.multiply(.of(m));
                    if (self.now.matrix.inverse() == null) self.now.clip = .nothing;
                    self.levels.appendAssumeCapacity(.{ .before = before, .opened = .nothing });
                },
                .projection => |projection| {
                    const end = endOf(commands, i);
                    try sheets.projected(self, projection, .{ .start = @intCast(range.start + i), .len = @intCast(end - i + 1) });
                    i = end;
                },
                .clip_rect => |clip| {
                    self.path.clear();
                    const is = if (clip.shape.isRound()) try shapes.shape(&self.path, self.doc.grid(), before.matrix, &clip.shape, clip.edges) else try shapes.rectangle(&self.path, self.doc.grid(), before.matrix, clip.shape.rect, clip.edges, before.clip);
                    // (One around all that is seen anyway cuts nothing off.)
                    const cuts = clip.shape.isRound() or !before.matrix.keepsRectangles() or !is.has(before.clip);
                    try self.openClip(is, if (cuts) .nonzero else null);
                },
                .clip_path => |clip| try self.openClip(try self.pathOf(clip.path), ruleOf(clip.rule)),
                .layer => |layer| {
                    const end = endOf(commands, i);
                    const inner: dl.Range = .{ .start = @intCast(range.start + i + 1), .len = @intCast(end - i - 1) };
                    if (try sheets.drawn(self, layer, inner)) i = end else try sheets.open(self, layer, inner);
                },
                .pop => {
                    const level = self.levels.pop().?;
                    self.now = level.before;
                    switch (level.opened) {
                        .nothing => {},
                        .clip => try self.content.unclip(),
                        .sheet => |sheet| {
                            defer sheet.destroy();
                            try sheet.close(self);
                        },
                    }
                },
                else => try self.leaf(command),
            }
        }
    }

    /// One command that holds no others.
    fn leaf(self: *Player, command: dl.Command) Error!void {
        switch (self.list.item(command)) {
            .fill_rect => |fill| {
                self.path.clear();
                try self.fillPath(try shapes.rectangle(&self.path, self.doc.grid(), self.now.matrix, fill.rect, fill.edges, self.now.clip), .nonzero, &fill.paint);
            },
            .fill_round_rect => |fill| {
                self.path.clear();
                try self.fillPath(try shapes.shape(&self.path, self.doc.grid(), self.now.matrix, &fill.shape, .snapped), .nonzero, &fill.paint);
            },
            .fill_ring => |ring| {
                self.path.clear();
                try self.fillPath(try shapes.ring(&self.path, self.doc.grid(), self.now.matrix, &ring.outer, &ring.inner), .evenodd, &ring.paint);
            },
            .fill_path => |fill| try self.fillPath(try self.pathOf(fill.path), ruleOf(fill.rule), &fill.paint),
            .stroke_path => |stroke| try self.strokePath(stroke),
            .image => |image| try self.drawImage(image),
            .glyphs => |run| try @import("letters.zig").draw(self, run),
            .shadow => |shadow| try sheets.shadow(self, shadow),
            .link => |link| try self.addLink(link),
            .frame => |frame| try self.drawFrame(frame),
            else => invariant.fail(@src(), "what holds others is opened by `play`"),
        }
    }

    pub fn ruleOf(rule: dl.FillRule) Content.Rule {
        return if (rule == .evenodd) .evenodd else .nonzero;
    }

    fn pathOf(self: *Player, index: u32) Allocator.Error!Box {
        const t = &self.list.tables;
        const path = &t.paths[index];
        self.path.clear();
        return shapes.path(&self.path, self.now.matrix, dl.some(t.verbs, path.verbs), dl.some(t.points, path.points));
    }

    /// What comes is seen in `path` alone, which is within `is`. No rule: it cuts nothing off.
    fn openClip(self: *Player, is: Box, rule: ?Content.Rule) Error!void {
        const before = self.now;
        self.now.clip = before.clip.with(is);
        const opens = rule != null and !self.now.clip.isEmpty();
        if (opens) try self.content.clip(self.path.bytes.items, rule.?);
        self.levels.appendAssumeCapacity(.{ .before = before, .opened = if (opens) .clip else .nothing });
    }

    /// `color` as it is seen here.
    pub fn rgbOf(self: *const Player, color: dl.Color) contents.Rgb {
        var out: [3]f64 = .{ std.math.clamp(color.red, 0, 1), std.math.clamp(color.green, 0, 1), std.math.clamp(color.blue, 0, 1) };
        self.tintIt(&out);
        return .{ @floatCast(out[0]), @floatCast(out[1]), @floatCast(out[2]) };
    }

    /// The same of one that is in the range of colours already.
    pub fn tintIt(self: *const Player, color: *[3]f64) void {
        var i = self.now.tints;
        while (i > 0) {
            i -= 1;
            color.* = tinted(&self.tints.items[i], color.*);
        }
    }

    pub fn tinted(by: *const Tint, color: [3]f64) [3]f64 {
        var out: [3]f64 = undefined;
        for (&out, 0..) |*to, row| to.* = std.math.clamp(by[5 * row] * color[0] + by[5 * row + 1] * color[1] + by[5 * row + 2] * color[2] + by[5 * row + 4], 0, 1);
        return out;
    }

    /// This one draws something of `outer`, which is seen as what is there.
    pub fn takeTints(self: *Player, outer: *const Player) Allocator.Error!void {
        try self.tints.appendSlice(self.doc.allocator, outer.tints.items[0..outer.now.tints]);
        self.now.tints = outer.now.tints;
    }

    /// Fills the path that was made, which is within `is`.
    pub fn fillPath(self: *Player, is: Box, rule: Content.Rule, paint: *const dl.Paint) Error!void {
        if (self.is_unseen or paint.color.alpha <= 0 or !is.meets(self.now.clip)) return;
        const content = self.content;
        if (paint.kind == .color) {
            try self.doc.setState(content, paint.color.alpha, .Normal, null);
            try content.fillColor(self.rgbOf(paint.color));
            try content.text.add(self.path.bytes.items);
            try content.text.add(if (rule == .evenodd) "f*\n" else "f\n");
            return;
        }
        try content.clip(self.path.bytes.items, rule);
        try self.paintAll(is.with(self.now.clip), paint, null);
        try content.unclip();
    }

    /// Everything within `is` has `paint`, through `mask`.
    pub fn paintAll(self: *Player, is: Box, paint: *const dl.Paint, mask: ?documents.Mask) Error!void {
        const t = &self.list.tables;
        switch (paint.kind) {
            .color => {
                try self.doc.setState(self.content, paint.color.alpha, .Normal, mask);
                try self.content.fillColor(self.rgbOf(paint.color));
                try is.write(&self.content.text);
                try self.content.text.add("f\n");
            },
            .gradient => try gradients.paint(self, &t.gradients[paint.index], paint.color.alpha, is, mask),
            .pattern => try tiles.paint(self, &t.patterns[paint.index], paint.color.alpha, is, mask),
            _ => {},
        }
    }

    fn strokePath(self: *Player, stroke: *const dl.StrokePath) Error!void {
        // (A line of no width is the thinnest that there is in PDF, and none in a list.)
        if (self.is_unseen or stroke.width <= 0 or stroke.paint.color.alpha <= 0) return;
        const t = &self.list.tables;
        const path = &t.paths[stroke.path];
        const m = self.now.matrix;
        const even = m.evenScale();
        self.path.clear();
        const edge = try shapes.path(&self.path, m, dl.some(t.verbs, path.verbs), dl.some(t.points, path.points));
        const reach: f64 = @max(1, @as(f64, if (stroke.join == .miter) stroke.miter_limit else 1), @as(f64, if (stroke.cap == .square) std.math.sqrt2 else 1));
        const largest = @max(std.math.hypot(m.a, m.b), std.math.hypot(m.c, m.d));
        const is = edge.larger(@as(f64, stroke.width) / 2 * reach * largest * std.math.sqrt2);
        if (!is.meets(self.now.clip)) return;

        var line: Text = .init(self.doc.allocator);
        defer line.deinit();
        // Where the matrix stretches the line itself, it is drawn under the matrix.
        const scale = even orelse 1;
        try line.place(stroke.width * scale);
        try line.print("w {d} J {d} j ", .{ @min(2, @backingInt(stroke.cap)), @min(2, @backingInt(stroke.join)) });
        if (stroke.join == .miter) {
            try line.place(@max(1, stroke.miter_limit));
            try line.add("M ");
        }
        const dashes = dl.some(t.numbers, stroke.dashes);
        if (dashes.len != 0) {
            var sum: f64 = 0;
            for (dashes) |dash| sum += dash;
            try line.add("[");
            for (dashes) |dash| try line.place(dash * scale);
            try line.add("]");
            // (A phase is 0 or more: 8.4.3.6.)
            try line.place(@mod(@as(f64, stroke.dash_offset), sum) * scale);
            try line.add("d ");
        }
        if (even == null) {
            var matrix: Text = .init(self.doc.allocator);
            defer matrix.deinit();
            try m.write(&matrix);
            try matrix.add("cm\n");
            try line.bytes.insertSlice(line.allocator, 0, matrix.bytes.items);
            self.path.clear();
            _ = try shapes.path(&self.path, .identity, dl.some(t.verbs, path.verbs), dl.some(t.points, path.points));
        }
        try line.add("\n");
        try line.add(self.path.bytes.items);
        try line.add("S\n");
        try self.strokeWith(line.bytes.items, null, is, &stroke.paint);
    }

    /// Draws lines: `drawing` sets how wide they are and draws them, within `is`; around the letters of `font`, where it names one.
    pub fn strokeWith(self: *Player, drawing: []const u8, font: ?files.Ref, is: Box, paint: *const dl.Paint) Error!void {
        const content = self.content;
        try content.save();
        if (paint.kind == .color) {
            try self.doc.setState(content, paint.color.alpha, .Normal, null);
            try content.strokeColor(self.rgbOf(paint.color));
            if (font) |ref| try content.use(.font, ref);
            try content.text.add(drawing);
        } else {
            // What has more than one colour is all over the place, and the lines are a mask over it.
            const seen = is.with(self.now.clip);
            var mask: Content = .init(self.doc.allocator);
            defer mask.deinit();
            try mask.strokeColor(.{ 1, 1, 1 });
            if (font) |ref| try mask.use(.font, ref);
            try mask.text.add(drawing);
            try self.paintAll(seen, paint, try self.doc.lightMask(&mask, seen));
        }
        try content.restore();
    }

    fn drawImage(self: *Player, image: *const dl.DrawImage) Error!void {
        if (self.is_unseen or image.opacity <= 0 or image.source.width <= 0 or image.source.height <= 0) return;
        self.path.clear();
        const m = self.now.matrix;
        const is = try shapes.shape(&self.path, self.doc.grid(), m, &.{ .rect = image.target }, image.edges);
        if (!is.meets(self.now.clip)) return;
        // From the unit square with y down to where the picture's part goes: on whole pixels where that is to be.
        var to: Matrix = m.multiply(.{ .a = image.target.width, .d = image.target.height, .e = image.target.x, .f = image.target.y });
        if (image.edges == .snapped and m.keepsRectangles()) {
            const own = Box.around(m, image.target);
            if (own.isEmpty()) return;
            const put: Matrix = .{ .a = is.width() / own.width(), .d = is.height() / own.height(), .e = is.left - own.left * is.width() / own.width(), .f = is.top - own.top * is.height() / own.height() };
            to = put.multiply(to);
        }
        if (self.now.tints != 0 and try sheets.picture(self, image, is)) return;
        try self.doc.pictures.draw(self, image, to);
    }

    fn drawFrame(self: *Player, frame: *const dl.Frame) Error!void {
        // (Frames that are in themselves end here.)
        if (self.depth >= 16) return;
        for (self.doc.options.frames) |*framed| {
            if (!std.meta.eql(framed.id, frame.id)) continue;
            const matrix = self.now.matrix.multiply(.{ .e = frame.rect.x, .f = frame.rect.y });
            self.path.clear();
            const is = try shapes.shape(&self.path, self.doc.grid(), self.now.matrix, &.{ .rect = frame.rect }, .snapped);
            const seen = is.with(self.now.clip);
            if (seen.isEmpty()) return;
            try self.content.clip(self.path.bytes.items, .nonzero);
            var inner: Player = .init(self.doc, framed.list, self.content, matrix, seen);
            defer inner.deinit();
            inner.links = self.links;
            inner.is_unseen = self.is_unseen;
            inner.depth = self.depth + 1;
            try inner.takeTints(self);
            try inner.play(framed.list.main);
            return self.content.unclip();
        }
    }

    /// Where the document or another one can be gone to from (12.5.6.5).
    fn addLink(self: *Player, link: *const dl.Link) Error!void {
        const links = self.links orelse return;
        const m = self.now.matrix;
        const is = Box.around(m, link.rect).with(self.now.clip);
        const target = self.list.textOf(link.target);
        if (is.isEmpty() or target.len == 0) return;
        const is_own = target[0] == '#';
        // (No reader runs a script of an address, and those that are in a page of a browser should not be asked to.)
        if (std.ascii.startsWithIgnoreCase(target, "javascript:")) return;
        // Annotations are in the page's own space, whatever its content does.
        const base = documents.points_per_pixel;
        const height = self.doc.paper.bottom;
        var out: Text = .init(self.doc.allocator);
        defer out.deinit();
        try out.add("<</Type/Annot/Subtype/Link/F 4/Border[0 0 0]/Rect[");
        try out.point(is.left * base, (height - is.bottom) * base);
        try out.point(is.right * base, (height - is.top) * base);
        try out.add("]");
        if (!m.keepsRectangles()) {
            try out.add("/QuadPoints[");
            const right = @as(f64, link.rect.x) + link.rect.width;
            const bottom = @as(f64, link.rect.y) + link.rect.height;
            for ([_]shapes.Point{ m.apply(link.rect.x, bottom), m.apply(right, bottom), m.apply(right, link.rect.y), m.apply(link.rect.x, link.rect.y) }) |p| try out.point(p.x * base, (height - p.y) * base);
            try out.add("]");
        }
        if (!is_own) {
            // An address is ASCII (12.6.4.8): what is not is in its bytes, as in any address that is sent.
            var ascii: Text = .init(self.doc.allocator);
            defer ascii.deinit();
            for (target) |byte| if (byte <= 0x20 or byte >= 0x7F) try ascii.print("%{X:0>2}", .{byte}) else try ascii.add(&.{byte});
            try out.add("/A<</S/URI/URI");
            try out.string(ascii.bytes.items);
            try out.add(">>");
        }
        try links.add(out.bytes.items, if (is_own) target[1..] else null);
    }
};
