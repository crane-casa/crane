//! Plays a display list on a canvas: each command is one of the canvas's, but for fonts, which are opened once, and patterns, whose tiles are drawn here.

const std = @import("std");
const dl = @import("display_list");
const glyphs = @import("glyphs");
const geometry = @import("geometry.zig");
const canvases = @import("canvas.zig");
const pictures = @import("pictures.zig");
const shapes = @import("shapes.zig");
const pixels = @import("pixels.zig");
const sheets = @import("sheets.zig");
const changesBeside = @import("modes.zig").changesBeside;
const Allocator = std.mem.Allocator;
const Box = geometry.Box;
const Matrix = geometry.Matrix;
const Canvas = canvases.Canvas;
const Tiles = canvases.Tiles;

pub const Player = struct {
    allocator: Allocator,
    list: *const dl.List,
    canvas: *Canvas,
    masks: *glyphs.Masks,
    /// As many as the list has.
    fonts: []Font,
    /// Of each command what it has to be as a sheet for what is in it.
    held: []Held,

    const Held = packed struct(u8) {
        /// It has to be one, though it is put down as it is: something in it mixes with what is on it (`Layer.mode`); or a backdrop filter in it, however deep, sees what is on it and nothing beyond
        /// (`Layer.BackdropRoot`).
        is_apart: bool = false,
        /// Such a filter looks at what is on it, and around what is seen of it.
        is_looked_at: bool = false,
        _: u6 = 0,
    };

    const Font = union(enum) { unread, bad, open: glyphs.Font };

    /// Its memory is the canvas's: what the canvas makes for a pattern (`Canvas.endSheet`) is given back here.
    pub fn init(list: *const dl.List, canvas: *Canvas, masks: *glyphs.Masks) Allocator.Error!Player {
        const allocator = canvas.allocator;
        const fonts = try allocator.alloc(Font, list.fonts.len);
        errdefer allocator.free(fonts);
        @memset(fonts, .unread);
        return .{ .allocator = allocator, .list = list, .canvas = canvas, .masks = masks, .fonts = fonts, .held = try heldOf(allocator, list) };
    }

    fn heldOf(allocator: Allocator, list: *const dl.List) Allocator.Error![]Held {
        const out = try allocator.alloc(Held, list.tables.commands.len);
        errdefer allocator.free(out);
        @memset(out, .{});
        for (list.tables.patterns) |*pattern| try markHeld(allocator, list, pattern.commands, out);
        // (A picture may be of some of a list's commands alone.)
        try markHeld(allocator, list, list.main, out);
        return out;
    }

    fn markHeld(allocator: Allocator, list: *const dl.List, range: dl.Range, out: []Held) Allocator.Error!void {
        // The sheets that are open, and of each command that is whether it is one.
        var open: std.ArrayList(u32) = .empty;
        defer open.deinit(allocator);
        var is_sheet: std.ArrayList(bool) = .empty;
        defer is_sheet.deinit(allocator);
        for (list.commandsOf(range), range.start..) |command, i| {
            if (command.op == .layer) {
                const layer = &list.tables.layer[command.index];
                if (layer.mode != .normal and open.items.len != 0) out[open.items[open.items.len - 1]].is_apart = true;
                if (layer.backdrop_filters.len != 0) for (0..open.items.len) |k| {
                    const at = open.items[open.items.len - 1 - k];
                    out[at].is_looked_at = true;
                    if (list.tables.layer[list.tables.commands[at].index].root == .passes) continue;
                    out[at].is_apart = true;
                    break;
                };
                try open.append(allocator, @intCast(i));
            }
            if (command.op.holds()) try is_sheet.append(allocator, command.op == .layer);
            if (command.op == .pop and is_sheet.pop().?) _ = open.pop();
        }
    }

    pub fn deinit(self: *Player) void {
        for (self.fonts) |*font| switch (font.*) {
            .open => |*open| open.deinit(self.allocator),
            else => {},
        };
        self.allocator.free(self.fonts);
        self.allocator.free(self.held);
        self.* = undefined;
    }

    pub fn fontOf(self: *Player, index: u32) Allocator.Error!?*const glyphs.Font {
        const font = &self.fonts[index];
        if (font.* == .unread) {
            const of = &self.list.fonts[index];
            font.* = if (glyphs.Font.open(self.allocator, of.data, of.face, dl.some(self.list.tables.axes, of.axes))) |open| .{ .open = open } else |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.BadFont => .bad,
            };
        }
        return switch (font.*) {
            .open => |*open| open,
            else => null,
        };
    }

    pub fn play(self: *Player, range: dl.Range) Allocator.Error!void {
        const canvas = self.canvas;
        const t = &self.list.tables;
        // How many commands that hold are open in one that lets nothing through: nothing is done until that ends.
        var hidden: u32 = 0;
        for (self.list.commandsOf(range), self.held[range.start..][0..range.len]) |command, held| {
            if (hidden != 0) {
                if (command.op.holds()) hidden += 1 else if (command.op == .pop) hidden -= 1;
                if (hidden != 0) continue;
                try canvas.restore();
                continue;
            }
            switch (self.list.item(command)) {
                .transform => |m| {
                    try canvas.save();
                    canvas.transform(&.of(m.*));
                },
                .projection => |p| {
                    try canvas.save();
                    canvas.transform(&.projection(p));
                },
                .clip_rect => |clip| {
                    try canvas.save();
                    try canvas.clipRect(&clip.shape, clip.edges);
                    if (canvas.isAllClipped()) hidden = 1;
                },
                .clip_path => |clip| {
                    try canvas.save();
                    try canvas.clipPath(self.pathOf(clip.path), clip.rule);
                    if (canvas.isAllClipped()) hidden = 1;
                },
                .layer => |layer| {
                    if (layer.opacity == 1 and layer.mode == .normal and layer.filters.len == 0 and layer.backdrop_filters.len == 0 and !held.is_apart and canvas.now.clip.mask == null) {
                        // What is on it may as well be drawn where it goes. (Not where a clip lets a part of a pixel through: each thing on it would be seen through that by itself.)
                        try canvas.save();
                        continue;
                    }
                    if (layer.opacity == 0 and !changesBeside(layer.mode)) {
                        // An overlay that waits to be seen.
                        try canvas.save();
                        hidden = 1;
                        continue;
                    }
                    try canvas.beginLayer(&.{ .bounds = layer.bounds, .opacity = layer.opacity, .mode = layer.mode, .filters = dl.some(t.filters, layer.filters), .backdrop = dl.some(t.filters, layer.backdrop_filters), .behind = layer.behind, .root = layer.root, .is_looked_at = held.is_looked_at, .list = self.list, .drawer = self.drawer() });
                    if (canvas.isAllClipped()) hidden = 1;
                },
                .pop => try canvas.restore(),
                .fill_rect => |fill| {
                    var paint = try self.paintOf(&fill.paint, canvas.seen(&fill.rect)) orelse continue;
                    defer paint.deinit(self.allocator);
                    try canvas.fillRect(&fill.rect, fill.edges, paint.ready());
                },
                .fill_round_rect => |fill| {
                    var paint = try self.paintOf(&fill.paint, canvas.seen(&fill.shape.rect)) orelse continue;
                    defer paint.deinit(self.allocator);
                    try canvas.fillRoundRect(&fill.shape, .snapped, paint.ready());
                },
                .fill_ring => |fill| {
                    var paint = try self.paintOf(&fill.paint, canvas.seen(&fill.outer.rect).with(canvas.seen(&fill.inner.rect))) orelse continue;
                    defer paint.deinit(self.allocator);
                    try canvas.fillRing(&fill.outer, &fill.inner, paint.ready());
                },
                .fill_path => |fill| {
                    const path = self.pathOf(fill.path);
                    const box = canvas.seen(&(path.bounds() orelse continue));
                    var paint = try self.paintOf(&fill.paint, box) orelse continue;
                    defer paint.deinit(self.allocator);
                    try canvas.fillPath(path, fill.rule, paint.ready());
                },
                .stroke_path => |stroke| {
                    const path = self.pathOf(stroke.path);
                    const line: shapes.Line = .{
                        .width = stroke.width,
                        .cap = stroke.cap,
                        .join = stroke.join,
                        .miter_limit = stroke.miter_limit,
                        .dashes = dl.some(t.numbers, stroke.dashes),
                        .dash_offset = stroke.dash_offset,
                    };
                    var paint = try self.paintOf(&stroke.paint, canvas.seenLine(path, &line)) orelse continue;
                    defer paint.deinit(self.allocator);
                    try canvas.strokePath(path, &line, paint.ready());
                },
                .image => |image| try canvas.drawImage(&.of(&self.list.images[image.image], image.source), &image.target, image.sampling, image.edges, image.opacity),
                .glyphs => |run| {
                    const font = try self.fontOf(run.font) orelse continue;
                    var paint = try self.paintOf(&run.paint, canvas.now.clip.box) orelse continue;
                    defer paint.deinit(self.allocator);
                    try canvas.drawLetters(font, self.list.fonts[run.font].key, self.masks, &.{
                        .ids = dl.some(t.glyph_ids, run.glyphs),
                        .places = dl.some(t.glyph_places, run.glyphs),
                        .size = run.size,
                        .embolden = run.embolden,
                        .slant = run.slant,
                        .outline = run.outline,
                    }, paint.ready());
                },
                .shadow => |shadow| try canvas.drawShadow(shadow),
                .link, .frame => {},
            }
        }
    }

    fn pathOf(self: *const Player, index: u32) shapes.Path {
        const t = &self.list.tables;
        return .{ .verbs = dl.some(t.verbs, t.paths[index].verbs), .points = dl.some(t.points, t.paths[index].points) };
    }

    /// A paint, with its tiles where it has such, or the one that it is a picture of.
    const Paint = struct {
        paint: canvases.Paint,
        tiles: ?Tiles = null,
        tile: pixels.Pixels = &.{},
        alpha: f32 = 1,

        fn deinit(self: *Paint, allocator: Allocator) void {
            if (self.tiles) |tiles| allocator.free(tiles.pixels);
            allocator.free(self.tile);
        }

        fn ready(self: *const Paint) canvases.Paint {
            return if (self.tiles) |*tiles| .{ .tiles = .{ .of = tiles, .alpha = self.alpha } } else self.paint;
        }
    };

    /// `of` for what is drawn in `box`. Null: nothing is to be seen of it.
    fn paintOf(self: *Player, of: *const dl.Paint, box: Box) Allocator.Error!?Paint {
        const t = &self.list.tables;
        if (box.isEmpty() or !(of.color.alpha > 0)) return null;
        switch (of.kind) {
            .color => return .{ .paint = .{ .color = of.color } },
            .gradient => {
                const gradient = &t.gradients[of.index];
                return .{ .paint = .{ .gradient = .{ .of = gradient, .stops = dl.some(t.stops, gradient.stops), .alpha = of.color.alpha } } };
            },
            .pattern => {
                const pattern = &t.patterns[of.index];
                const matrix = self.canvas.now.matrix.multiply(&.of(pattern.matrix));
                // (A picture is asked only where the shape is, which may be little of the box that is around it.)
                if (self.asPicture(pattern, &matrix)) |picture| return .{ .paint = seenThrough(picture, &pattern.matrix, of.color.alpha) };
                if (!(matrix.keepsRectangles() and matrix.m[1] == 0) and isOfMany(pattern, &matrix, box)) {
                    const own = try self.asTile(pattern, &matrix, box);
                    return .{ .paint = seenThrough(own.paint, &pattern.matrix, of.color.alpha), .tile = own.tile };
                }
                const tiles = try self.tilesOf(pattern, box);
                return .{ .paint = undefined, .tiles = tiles, .alpha = of.color.alpha };
            },
            _ => return null,
        }
    }

    // Patterns.

    /// `paint`, a picture in the space of a pattern, on what that is a paint of.
    fn seenThrough(paint: canvases.Paint, matrix: *const dl.Matrix, alpha: f32) canvases.Paint {
        var out = paint;
        out.picture.matrix = matrix.multiply(paint.picture.matrix);
        out.picture.alpha *= alpha;
        return out;
    }

    /// More tiles than that are not each drawn by itself.
    const most_tiles = 4096;
    /// So many tiles are drawn as one that begins again, where they together are as long as whole pixels.
    const most_together = 16;

    /// Who draws the patterns of this list that a filter's step names.
    pub fn drawer(self: *Player) sheets.Drawer {
        return .{ .context = self, .allocator = self.allocator, .draw = drawPattern };
    }

    /// sheets.zig `Drawer`: the pattern once, whatever its step is.
    fn drawPattern(context: *anyopaque, index: u32, matrix: *const Matrix, box: Box) Allocator.Error!pixels.Pixels {
        const self: *Player = @ptrCast(@alignCast(context));
        var pattern = self.list.tables.patterns[index];
        pattern.step = .{};
        return self.eachTile(&pattern, &matrix.multiply(&.of(pattern.matrix)), box);
    }

    /// The pixels that a pattern has in `box`.
    fn tilesOf(self: *Player, pattern: *const dl.Pattern, box: Box) Allocator.Error!Tiles {
        const matrix = self.canvas.now.matrix.multiply(&.of(pattern.matrix));
        if (self.asPicture(pattern, &matrix)) |picture| {
            try self.canvas.beginSheet(box, &matrix);
            try self.canvas.fillAll(box, picture);
            return .{ .pixels = self.canvas.endSheet(), .box = box, .repeats = false };
        }
        if (matrix.keepsRectangles() and matrix.m[1] == 0) {
            const grain = if (self.canvas.grid) |grid| grid.grain else 1;
            const across: ?Period = .of(@abs(matrix.m[0]) * pattern.step.x, box.width(), grain);
            const down: ?Period = .of(@abs(matrix.m[4]) * pattern.step.y, box.height(), grain);
            if (across != null and down != null and (across.?.pixels < box.width() or down.?.pixels < box.height())) {
                // Drawn once as large as it is until it begins again, and then the same over and over.
                const all: Box = .{
                    .left = box.left,
                    .top = box.top,
                    .right = box.left + @min(across.?.pixels, box.right - box.left),
                    .bottom = box.top + @min(down.?.pixels, box.bottom - box.top),
                };
                const own = try self.eachTile(pattern, &matrix, all);
                return .{ .pixels = own, .box = all, .repeats = true };
            }
        }
        return .{ .pixels = try self.eachTile(pattern, &matrix, box), .box = box, .repeats = false };
    }

    /// A pattern of nothing but a picture that stands beside itself, where its edges are between the pixels: it is read there as if it went on, so that no edge is seen. Null: it is another one,
    /// or on whole pixels, where each by itself is the same.
    fn asPicture(self: *const Player, pattern: *const dl.Pattern, matrix: *const Matrix) ?canvases.Paint {
        const tile = &pattern.tile;
        const step = &pattern.step;
        const commands = self.list.commandsOf(pattern.commands);
        if (commands.len != 1 or !(tile.width > 0 and tile.height > 0) or (step.x == 0 and step.y == 0)) return null;
        const image = switch (self.list.item(commands[0])) {
            .image => |image| image,
            else => return null,
        };
        const near = struct {
            fn near(a: f64, b: f64) bool {
                return @abs(a - b) <= 1e-4 * @max(1, @abs(b));
            }
        }.near;
        if (!near(image.target.x, tile.x) or !near(image.target.y, tile.y) or !near(image.target.width, tile.width) or !near(image.target.height, tile.height)) return null;
        if ((step.x != 0 and !near(step.x, tile.width)) or (step.y != 0 and !near(step.y, tile.height))) return null;
        const first = matrix.apply(.{ .x = tile.x, .y = tile.y });
        const last = matrix.apply(.{ .x = @as(f64, tile.x) + tile.width, .y = @as(f64, tile.y) + tile.height });
        if (matrix.keepsRectangles()) for ([_]f64{ first.x, first.y, last.x, last.y }) |edge| {
            if (@abs(edge - @round(edge)) > 1.0 / 256.0) break;
        } else return null;
        const source: pictures.Source = .of(&self.list.images[image.image], image.source);
        if (!(source.part.width > 0 and source.part.height > 0)) return null;
        const across = tile.width / source.part.width;
        const down = tile.height / source.part.height;
        return .{ .picture = .{
            .of = source,
            .matrix = .{ .a = across, .b = 0, .c = 0, .d = down, .e = tile.x - source.part.x * across, .f = tile.y - source.part.y * down },
            .repeats = .{ step.x != 0, step.y != 0 },
            .sampling = image.sampling,
            .alpha = image.opacity,
        } };
    }

    /// After how many pixels, all of them whole, tiles stand on the pixels as they did.
    const Period = struct {
        pixels: i32,

        /// `step` is that of one tile, in pixels, and `length` how long they are to go on. `grain`: how long one of the pixels that the sides of boxes are on is (`geometry.Grid`),
        /// of which it is to be so many too. Null: never, or so late that it is the same to draw them all.
        fn of(step: f64, length: usize, grain: f64) ?Period {
            // (One alone, which does not begin again: as if the next one were beyond the end.)
            if (step == 0) return .{ .pixels = std.math.maxInt(i32) };
            if (!(step > 1.0 / 64.0 and step < 1 << 24)) return null;
            for (1..most_together + 1) |n| {
                const all = step * @as(f64, @floatFromInt(n));
                const whole = @round(all);
                // At the far end they are off by so little that no side of a box goes to another pixel for it.
                const off = @abs(all - whole) * @as(f64, @floatFromInt(length)) / @max(1, all);
                if (grain != 1 and !(@abs(all / grain - @round(all / grain)) < 1.0 / 4096.0)) continue;
                if (whole >= 1 and off < 1.0 / 4096.0) return .{ .pixels = @intFromFloat(@min(whole, 1 << 28)) };
            }
            return null;
        }
    };

    /// Which numbers the tiles have that touch what is between `least` and `most`, both in the pattern's space.
    fn numbersOf(least: f64, most: f64, tile: f64, length: f64, step: f64) [2]f64 {
        if (step == 0) return .{ 0, 0 };
        return .{ @ceil((least - tile - length) / step), @floor((most - tile) / step) };
    }

    /// Which tiles touch `box`: the first and the last, across and down. Null: a corner of it is where nothing of the pattern is, and there are more before that than anybody could draw.
    fn tilesIn(pattern: *const dl.Pattern, matrix: *const Matrix, box: Box) ?[2][2]f64 {
        const back = matrix.inverse() orelse return .{ .{ 0, -1 }, .{ 0, -1 } };
        const seen = rectOf(&back, box) orelse return null;
        return .{ numbersOf(seen[0], seen[2], pattern.tile.x, pattern.tile.width, pattern.step.x), numbersOf(seen[1], seen[3], pattern.tile.y, pattern.tile.height, pattern.step.y) };
    }

    /// Whether they are too many to be drawn one after the other.
    fn isOfMany(pattern: *const dl.Pattern, matrix: *const Matrix, box: Box) bool {
        const all = tilesIn(pattern, matrix, box) orelse return true;
        const columns = all[0][1] - all[0][0] + 1;
        const rows = all[1][1] - all[1][0] + 1;
        return columns >= 1 and rows >= 1 and columns * rows > most_tiles;
    }

    /// All tiles that touch `box`, one after the other.
    fn eachTile(self: *Player, pattern: *const dl.Pattern, matrix: *const Matrix, box: Box) Allocator.Error!pixels.Pixels {
        const canvas = self.canvas;
        try canvas.beginSheet(box, matrix);
        if (isOfMany(pattern, matrix, box)) {
            const own = try self.asTile(pattern, matrix, box);
            defer self.allocator.free(own.tile);
            canvas.setMatrix(matrix);
            try canvas.fillAll(box, own.paint);
            return canvas.endSheet();
        }
        const across, const down = tilesIn(pattern, matrix, box).?;
        const columns = across[1] - across[0] + 1;
        const rows = down[1] - down[0] + 1;
        if (!(columns >= 1 and rows >= 1)) return canvas.endSheet();
        // (Counted, not compared: far away a number and the next one are the same.)
        for (0..@intFromFloat(rows)) |j| {
            const row = down[0] + @as(f64, @floatFromInt(j));
            for (0..@intFromFloat(columns)) |i| {
                const column = across[0] + @as(f64, @floatFromInt(i));
                try canvas.save();
                canvas.setMatrix(&matrix.moved(column * pattern.step.x, row * pattern.step.y));
                try canvas.clipRect(&.{ .rect = pattern.tile }, .exact);
                if (!canvas.isAllClipped()) try self.play(pattern.commands);
                try canvas.restore();
            }
        }
        return canvas.endSheet();
    }

    /// Null: a corner of the box is where nothing of that space is.
    fn rectOf(back: *const Matrix, box: Box) ?[4]f64 {
        var out: [4]f64 = .{ std.math.inf(f64), std.math.inf(f64), -std.math.inf(f64), -std.math.inf(f64) };
        for ([_]i32{ box.left, box.right }) |x| for ([_]i32{ box.top, box.bottom }) |y| {
            const corner: geometry.P = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
            if (back.depthOf(corner) <= 0) return null;
            const p = back.apply(corner);
            out = .{ @min(out[0], p.x), @min(out[1], p.y), @max(out[2], p.x), @max(out[3], p.y) };
        };
        return out;
    }

    /// How long a step of 1 across and one down are where they are longest in `box`.
    fn scalesIn(matrix: *const Matrix, box: Box) geometry.P {
        if (matrix.isAffine()) return matrix.scales();
        var out: geometry.P = .{};
        const back = matrix.inverse() orelse return out;
        for ([_]i32{ box.left, box.right }) |x| for ([_]i32{ box.top, box.bottom }) |y| {
            const corner: geometry.P = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
            if (back.depthOf(corner) <= 0) continue;
            const scales = matrix.near(back.apply(corner)).scales();
            out = .{ .x = @max(out.x, scales.x), .y = @max(out.y, scales.y) };
        };
        return out;
    }

    const Tile = struct { paint: canvases.Paint, tile: pixels.Pixels };

    /// Very many small tiles: one of them is drawn as a picture as large as it is to be seen, and that is put down again and again, between its pixels. The caller frees it, when all is painted.
    fn asTile(self: *Player, pattern: *const dl.Pattern, matrix: *const Matrix, box: Box) Allocator.Error!Tile {
        const canvas = self.canvas;
        const scales = scalesIn(matrix, box);
        const step_x = if (pattern.step.x > 0) pattern.step.x else pattern.tile.width;
        const step_y = if (pattern.step.y > 0) pattern.step.y else pattern.tile.height;
        const width = @max(1, @min(2048, @ceil(step_x * scales.x)));
        const height = @max(1, @min(2048, @ceil(step_y * scales.y)));
        const small: Box = .{ .right = @intFromFloat(width), .bottom = @intFromFloat(height) };
        const own: Matrix = .{ .m = .{ width / step_x, 0, -pattern.tile.x * width / step_x, 0, height / step_y, -pattern.tile.y * height / step_y, 0, 0, 1 } };
        // (On pixels of its own.)
        const grid = canvas.grid;
        canvas.grid = null;
        defer canvas.grid = grid;
        try canvas.beginSheet(small, &own);
        try canvas.clipRect(&.{ .rect = pattern.tile }, .exact);
        try self.play(pattern.commands);
        const tile = canvas.endSheet();
        const source: pictures.Source = .{ .bytes = std.mem.sliceAsBytes(tile), .width = @intFromFloat(width), .height = @intFromFloat(height), .is_multiplied = true, .part = .of(0, 0, @floatCast(width), @floatCast(height)) };
        return .{ .tile = tile, .paint = .{ .picture = .{
            .of = source,
            .matrix = .{ .a = @floatCast(step_x / width), .d = @floatCast(step_y / height), .e = pattern.tile.x, .f = pattern.tile.y },
            .repeats = .{ pattern.step.x > 0, pattern.step.y > 0 },
        } } };
    }
};
