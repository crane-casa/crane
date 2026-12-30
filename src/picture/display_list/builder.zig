//! Makes a display list, command after command (root.zig). What it makes is good (`check`): it asks of who uses it that each index be one it gave, that what is
//! opened be closed. The numbers it holds itself (`held`): they come from a page's style, which may say any.

const std = @import("std");
const invariant = @import("invariant");
const root = @import("root.zig");
const Allocator = std.mem.Allocator;

pub const Error = error{ OutOfMemory, TooLarge };

/// A list with the memory it stands in.
pub const Owned = struct {
    list: root.List,
    allocator: Allocator,
    /// The file that its tables are in, where it was read from one (file.zig).
    bytes: ?[]align(8) const u8 = null,
    /// What `Builder.keeping` gave.
    kept: ?*std.heap.ArenaAllocator = null,

    pub fn deinit(self: *Owned) void {
        const allocator = self.allocator;
        free(allocator, self.kept);
        if (self.bytes) |bytes| allocator.free(bytes) else inline for (@typeInfo(root.Tables).@"struct".field_names) |name| allocator.free(@field(self.list.tables, name));
        allocator.free(self.list.images);
        allocator.free(self.list.fonts);
        self.* = undefined;
    }
};

fn free(allocator: Allocator, kept: ?*std.heap.ArenaAllocator) void {
    const arena = kept orelse return;
    arena.deinit();
    allocator.destroy(arena);
}

/// Past this a number of a list is as good as this: far beyond any picture, and what is made of two of them is a number still.
const farthest = 1e18;
/// What is no less than 0, by its name in an entry.
const lengths = [_][]const u8{ "width", "height", "radii", "sigma", "size", "outline", "miter_limit", "from_radius", "to_radius", "step" };

/// `value` as a list has it: no number in it is none or too large to count with, no length is below 0, and no opacity is another than 0 to 1.
fn held(comptime T: type, value: T) T {
    return heldAs(T, value, -farthest, farthest);
}

fn heldAs(comptime T: type, value: T, comptime least: f32, comptime most: f32) T {
    switch (@typeInfo(T)) {
        // (`@max` and `@min` take the other one of a number that is none: it would be the least.)
        .float => return if (value != value) 0 else @min(@max(value, least), most),
        .array => |array| {
            var out = value;
            for (&out) |*one| one.* = heldAs(array.child, one.*, least, most);
            return out;
        },
        .@"struct" => {
            var out = value;
            inline for (@typeInfo(T).@"struct".field_names) |name| {
                const from = comptime for (lengths) |length| {
                    if (std.mem.eql(u8, length, name)) break @as(f32, 0);
                } else least;
                const to = comptime if (std.mem.eql(u8, name, "opacity")) @as(f32, 1) else most;
                @field(out, name) = heldAs(@FieldType(T, name), @field(value, name), if (to == 1) 0 else from, to);
            }
            return out;
        },
        else => return value,
    }
}

/// Whether every number of a matrix is one. Of what is moved by another nothing is seen, as of what is moved onto a line (CSS Transforms 1 8).
fn isWhole(matrix: []const f32) bool {
    for (matrix) |n| if (!std.math.isFinite(n)) return false;
    return true;
}

/// The type of the entries of an op's table.
pub fn Entry(comptime op: root.Op) type {
    return std.meta.Elem(@FieldType(root.Tables, @tagName(op)));
}

pub const Builder = struct {
    allocator: Allocator,
    /// The commands of what is being made now: the picture's, or a pattern's.
    commands: std.ArrayList(root.Command) = .empty,
    /// Those of what is around the pattern that is being made.
    outer: std.ArrayList(Making) = .empty,
    /// How many are open in it, and the highest level of the patterns that it has used.
    depth: u32 = 0,
    level: u32 = 0,
    /// Those of the patterns that are done; the picture's come after them.
    done: std.ArrayList(root.Command) = .empty,
    tables: Growing = .{},
    images: std.ArrayList(root.Image) = .empty,
    fonts: std.ArrayList(root.Font) = .empty,
    title: root.Range = .{},
    language: root.Range = .{},
    /// Where the path that is being made begins.
    path_verbs: u32 = 0,
    path_points: u32 = 0,
    /// `keeping`.
    kept: ?*std.heap.ArenaAllocator = null,
    /// How many commands and how many bytes in its tables a list may have: nobody looks at a page of so much. What is added after that is `error.TooLarge`, and the list is none.
    most_commands: usize = 8_000_000,
    most_bytes: usize = 1 << 30,
    bytes: usize = 0,
    is_full: bool = false,

    const Making = struct { commands: std.ArrayList(root.Command), depth: u32, level: u32 };

    /// `root.Tables` while they grow.
    const Growing = struct {
        transform: std.ArrayList(root.Matrix) = .empty,
        projection: std.ArrayList(root.Projection) = .empty,
        clip_rect: std.ArrayList(root.ClipRect) = .empty,
        clip_path: std.ArrayList(root.ClipPath) = .empty,
        layer: std.ArrayList(root.Layer) = .empty,
        fill_rect: std.ArrayList(root.FillRect) = .empty,
        fill_round_rect: std.ArrayList(root.FillRoundRect) = .empty,
        fill_ring: std.ArrayList(root.FillRing) = .empty,
        fill_path: std.ArrayList(root.FillPath) = .empty,
        stroke_path: std.ArrayList(root.StrokePath) = .empty,
        image: std.ArrayList(root.DrawImage) = .empty,
        glyphs: std.ArrayList(root.GlyphRun) = .empty,
        shadow: std.ArrayList(root.Shadow) = .empty,
        link: std.ArrayList(root.Link) = .empty,
        frame: std.ArrayList(root.Frame) = .empty,
        paths: std.ArrayList(root.Path) = .empty,
        points: std.ArrayList(root.Point) = .empty,
        gradients: std.ArrayList(root.Gradient) = .empty,
        stops: std.ArrayList(root.Stop) = .empty,
        patterns: std.ArrayList(root.Pattern) = .empty,
        filters: std.ArrayList(root.Filter) = .empty,
        steps: std.ArrayList(root.FilterStep) = .empty,
        numbers: std.ArrayList(f32) = .empty,
        axes: std.ArrayList(root.Axis) = .empty,
        places: std.ArrayList(root.Place) = .empty,
        glyph_places: std.ArrayList(root.Point) = .empty,
        glyph_text: std.ArrayList(u32) = .empty,
        glyph_ids: std.ArrayList(u16) = .empty,
        verbs: std.ArrayList(root.Verb) = .empty,
        text: std.ArrayList(u8) = .empty,
    };

    pub fn init(allocator: Allocator) Builder {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Builder) void {
        const allocator = self.allocator;
        inline for (@typeInfo(Growing).@"struct".field_names) |name| @field(self.tables, name).deinit(allocator);
        for (self.outer.items) |*making| making.commands.deinit(allocator);
        self.outer.deinit(allocator);
        self.commands.deinit(allocator);
        self.done.deinit(allocator);
        self.images.deinit(allocator);
        self.fonts.deinit(allocator);
        free(allocator, self.kept);
        self.* = undefined;
    }

    /// Memory that stands as long as the list does, for pixels that nobody else has: a list borrows those of its pictures.
    pub fn keeping(self: *Builder) Allocator.Error!Allocator {
        if (self.kept) |arena| return arena.allocator();
        const arena = try self.allocator.create(std.heap.ArenaAllocator);
        arena.* = .init(self.allocator);
        self.kept = arena;
        return arena.allocator();
    }

    /// The list of all that was added, for a picture of `size`. Nothing is in the builder after it.
    pub fn finish(self: *Builder, size: root.Point) Error!Owned {
        invariant.assert(self.depth == 0 and self.outer.items.len == 0, @src());
        const allocator = self.allocator;
        const main: root.Range = .{ .start = try count(self.done.items.len), .len = try count(self.commands.items.len) };
        try self.done.appendSlice(allocator, self.commands.items);
        var out: Owned = .{ .allocator = allocator, .list = .{ .size = .{ .x = @max(1, held(f32, size.x)), .y = @max(1, held(f32, size.y)) }, .main = main, .title = self.title, .language = self.language } };
        errdefer out.deinit();
        out.kept = self.kept;
        self.kept = null;
        out.list.tables.commands = try self.done.toOwnedSlice(allocator);
        inline for (@typeInfo(Growing).@"struct".field_names) |name| @field(out.list.tables, name) = try @field(self.tables, name).toOwnedSlice(allocator);
        out.list.images = try self.images.toOwnedSlice(allocator);
        out.list.fonts = try self.fonts.toOwnedSlice(allocator);
        self.commands.clearAndFree(allocator);
        if (std.debug.runtime_safety) if (@import("check.zig").faultOf(&out.list)) |fault| {
            std.log.scoped(.display_list).err("{s}", .{fault});
            invariant.fail(@src(), "the builder made no good list");
        };
        return out;
    }

    /// One command more. What it opens, `pop` closes.
    pub fn add(self: *Builder, comptime op: root.Op, entry: Entry(op)) Error!void {
        const table = &@field(self.tables, @tagName(op));
        const index = std.math.cast(u24, table.items.len) orelse return error.TooLarge;
        try self.commands.ensureUnusedCapacity(self.allocator, 1);
        try table.append(self.allocator, if (op == .transform or op == .projection) moved: {
            const numbers: *const [@divExact(@sizeOf(Entry(op)), @sizeOf(f32))]f32 = @ptrCast(&entry);
            break :moved if (isWhole(numbers)) held(Entry(op), entry) else std.mem.zeroes(Entry(op));
        } else held(Entry(op), entry));
        self.commands.appendAssumeCapacity(.{ .op = op, .index = index });
        if (op.holds()) self.depth += 1;
        if (@hasField(Entry(op), "paint")) self.uses(&entry.paint);
    }

    pub fn pop(self: *Builder) Error!void {
        invariant.assert(self.depth != 0, @src());
        try self.commands.append(self.allocator, .{ .op = .pop });
        self.depth -= 1;
    }

    /// The number of a pattern that a filter's step draws (`StepOp.pattern`), which is used by a layer of what is made now.
    pub fn drawn(self: *Builder, paint: *const root.Paint) f32 {
        self.uses(paint);
        return @floatFromInt(paint.index);
    }

    fn uses(self: *Builder, paint: *const root.Paint) void {
        if (paint.kind == .pattern) self.level = @max(self.level, self.tables.patterns.items[paint.index].level);
    }

    // What a command names.

    /// A path begins; its segments follow, and `endPath` says which one it is.
    pub fn beginPath(self: *Builder) Error!void {
        self.path_verbs = try count(self.tables.verbs.items.len);
        self.path_points = try count(self.tables.points.items.len);
    }

    pub fn moveTo(self: *Builder, to_x: f32, to_y: f32) Error!void {
        const x, const y = .{ held(f32, to_x), held(f32, to_y) };
        // (A part with no segment is nothing that is seen, but for its round cap: a line to itself.)
        const verbs = self.tables.verbs.items[self.path_verbs..];
        if (verbs.len != 0 and verbs[verbs.len - 1] == .move) {
            self.tables.points.items[self.tables.points.items.len - 1] = .{ .x = x, .y = y };
            return;
        }
        return self.segment(.move, &.{.{ .x = x, .y = y }});
    }

    pub fn lineTo(self: *Builder, x: f32, y: f32) Error!void {
        return self.segment(.line, &.{.{ .x = x, .y = y }});
    }

    pub fn quadTo(self: *Builder, control: root.Point, end: root.Point) Error!void {
        return self.segment(.quad, &.{ control, end });
    }

    pub fn cubicTo(self: *Builder, first: root.Point, second: root.Point, end: root.Point) Error!void {
        return self.segment(.cubic, &.{ first, second, end });
    }

    pub fn close(self: *Builder) Error!void {
        return self.segment(.close, &.{});
    }

    fn segment(self: *Builder, verb: root.Verb, points: []const root.Point) Error!void {
        const verbs = self.tables.verbs.items[self.path_verbs..];
        invariant.assert(verb == .move or (verbs.len != 0 and verbs[verbs.len - 1] != .close), @src());
        try self.tables.points.ensureUnusedCapacity(self.allocator, points.len);
        try self.tables.verbs.append(self.allocator, verb);
        for (points) |point| self.tables.points.appendAssumeCapacity(held(root.Point, point));
    }

    pub fn endPath(self: *Builder) Error!u32 {
        const verbs = try count(self.tables.verbs.items.len);
        const points = try count(self.tables.points.items.len);
        return self.put("paths", .{
            .verbs = .{ .start = self.path_verbs, .len = verbs - self.path_verbs },
            .points = .{ .start = self.path_points, .len = points - self.path_points },
        });
    }

    /// `gradient` with `stops`, as a paint of the opacity `alpha`.
    pub fn gradient(self: *Builder, like: struct {
        kind: root.GradientKind,
        spread: root.Spread = .pad,
        from: root.Point = .{},
        to: root.Point = .{},
        from_radius: f32 = 0,
        to_radius: f32 = 0,
        angle: f32 = 0,
        premultiplied: root.Truth = .yes,
        matrix: root.Matrix = .identity,
    }, stops: []const root.Stop, alpha: f32) Error!root.Paint {
        const index = try self.put("gradients", .{
            .kind = like.kind,
            .spread = like.spread,
            .from = like.from,
            .to = like.to,
            .from_radius = like.from_radius,
            .to_radius = like.to_radius,
            .angle = like.angle,
            .premultiplied = like.premultiplied,
            .stops = in_order: {
                const range = try self.putAll("stops", stops);
                var last: f32 = 0;
                for (self.tables.stops.items[range.start..]) |*stop| {
                    stop.offset = std.math.clamp(stop.offset, last, 1);
                    last = stop.offset;
                }
                break :in_order range;
            },
            .matrix = like.matrix,
        });
        return .{ .kind = .gradient, .index = index, .color = .withAlpha(.black, alpha) };
    }

    /// The commands that follow are those of a pattern's tile, until `endPattern`.
    pub fn beginPattern(self: *Builder) Error!void {
        try self.outer.append(self.allocator, .{ .commands = self.commands, .depth = self.depth, .level = self.level });
        self.commands = .empty;
        self.depth = 0;
        self.level = 0;
    }

    pub fn endPattern(self: *Builder, like: struct { tile: root.Rect, step: root.Point = .{}, matrix: root.Matrix = .identity }, alpha: f32) Error!root.Paint {
        invariant.assert(self.depth == 0, @src());
        const start = try count(self.done.items.len);
        try self.done.appendSlice(self.allocator, self.commands.items);
        const level = self.level + 1;
        if (level > root.max_pattern_level) return error.TooLarge;
        const index = try self.put("patterns", .{
            .commands = .{ .start = start, .len = try count(self.commands.items.len) },
            .tile = like.tile,
            .step = like.step,
            .matrix = like.matrix,
            .level = level,
        });
        self.commands.deinit(self.allocator);
        const around = self.outer.pop().?;
        self.commands = around.commands;
        self.depth = around.depth;
        self.level = around.level;
        return .{ .kind = .pattern, .index = index, .color = .withAlpha(.black, alpha) };
    }

    /// `image`, whose bytes stay its owner's: the index that a `DrawImage` has. Who adds one again gets another number: the sender knows which it has added.
    pub fn picture(self: *Builder, image: root.Image) Error!u32 {
        const index = try count(self.images.items.len);
        try self.images.append(self.allocator, image);
        return index;
    }

    /// The same for a font, with `axes` for its settings.
    pub fn font(self: *Builder, of: struct { data: []const u8, face: u32 = 0, key: u64 = 0 }, axes: []const root.Axis) Error!u32 {
        // (Many texts in a row, each written by itself, mostly have one font.)
        var i = self.fonts.items.len;
        while (i > self.fonts.items.len -| 4) {
            i -= 1;
            const known = &self.fonts.items[i];
            if (known.data.ptr != of.data.ptr or known.data.len != of.data.len or known.face != of.face or known.key != of.key) continue;
            const settings = root.some(self.tables.axes.items, known.axes);
            if (std.mem.eql(u8, std.mem.sliceAsBytes(settings), std.mem.sliceAsBytes(axes))) return @intCast(i);
        }
        const index = try count(self.fonts.items.len);
        try self.fonts.append(self.allocator, .{ .data = of.data, .face = of.face, .key = of.key, .axes = try self.putAll("axes", axes) });
        return index;
    }

    pub const Glyph = struct {
        id: u16,
        x: f32,
        y: f32 = 0,
        /// At which byte of the run's text what it shows begins.
        text: u32 = 0,
    };

    /// The letters of a `GlyphRun`.
    pub fn glyphsOf(self: *Builder, letters: []const Glyph) Error!root.Range {
        const start = try count(self.tables.glyph_ids.items.len);
        const len = try count(letters.len);
        inline for (.{ "glyph_ids", "glyph_places", "glyph_text" }) |name| try @field(self.tables, name).ensureUnusedCapacity(self.allocator, letters.len);
        for (letters) |letter| {
            self.tables.glyph_ids.appendAssumeCapacity(letter.id);
            self.tables.glyph_places.appendAssumeCapacity(held(root.Point, .{ .x = letter.x, .y = letter.y }));
            self.tables.glyph_text.appendAssumeCapacity(letter.text);
        }
        return .{ .start = start, .len = len };
    }

    /// (Half of a surrogate pair, which a page's text may have and no UTF-8 has, is a U+FFFD: as many bytes.)
    pub fn textOf(self: *Builder, text: []const u8) Error!root.Range {
        const range = try self.putAll("text", text);
        var at: usize = 0;
        while (std.mem.indexOfScalarPos(u8, text, at, 0xED)) |i| : (at = i + 1) {
            if (i + 2 < text.len and text[i + 1] >= 0xA0) self.tables.text.items[range.start + i ..][0..3].* = "\u{FFFD}".*;
        }
        return range;
    }

    pub fn numbersOf(self: *Builder, numbers: []const f32) Error!root.Range {
        return self.putAll("numbers", numbers);
    }

    pub fn filtersOf(self: *Builder, filters: []const root.Filter) Error!root.Range {
        return self.putAll("filters", filters);
    }

    pub fn stepsOf(self: *Builder, steps: []const root.FilterStep) Error!root.Range {
        return self.putAll("steps", steps);
    }

    pub fn place(self: *Builder, name: []const u8, at: root.Point) Error!void {
        _ = try self.put("places", .{ .name = try self.textOf(name), .at = at });
    }

    fn put(self: *Builder, comptime table: []const u8, one: std.meta.Elem(@FieldType(root.Tables, table))) Error!u32 {
        const list = &@field(self.tables, table);
        const index = try count(list.items.len);
        try list.append(self.allocator, held(@TypeOf(one), one));
        return index;
    }

    fn putAll(self: *Builder, comptime table: []const u8, some: []const std.meta.Elem(@FieldType(root.Tables, table))) Error!root.Range {
        const list = &@field(self.tables, table);
        const start = try count(list.items.len);
        const len = try count(some.len);
        try list.appendSlice(self.allocator, some);
        const Of = std.meta.Elem(@TypeOf(some));
        if (Of != u8) for (list.items[start..]) |*one| {
            one.* = held(Of, one.*);
        };
        return .{ .start = start, .len = len };
    }
};

fn count(n: usize) error{TooLarge}!u32 {
    return std.math.cast(u32, n) orelse error.TooLarge;
}

test "a list has what was added to it, in its order, and a pattern's commands are no part of the picture's" {
    const testing = std.testing;
    var b: Builder = .init(testing.allocator);
    defer b.deinit();
    try b.add(.transform, .translation(5, 6));
    try b.beginPattern();
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 2, 2), .paint = .of(.hex(0xFF0000)) });
    const paint = try b.endPattern(.{ .tile = .of(0, 0, 4, 4), .step = .{ .x = 4, .y = 4 } }, 0.5);
    try b.add(.fill_rect, .{ .rect = .of(1, 2, 30, 40), .paint = paint });
    try b.pop();
    var owned = try b.finish(.{ .x = 100, .y = 50 });
    defer owned.deinit();
    const list = &owned.list;
    const commands = list.commandsOf(list.main);
    try testing.expectEqual(@as(usize, 3), commands.len);
    try testing.expectEqual(@as(f32, 6), list.item(commands[0]).transform.f);
    const filled = list.item(commands[1]).fill_rect;
    try testing.expectEqual(@as(f32, 40), filled.rect.height);
    try testing.expectEqual(@as(f32, 0.5), filled.paint.color.alpha);
    try testing.expect(list.item(commands[2]) == .pop);
    const tile = list.commandsOf(list.tables.patterns[filled.paint.index].commands);
    try testing.expectEqual(@as(usize, 1), tile.len);
    try testing.expectEqual(@as(f32, 2), list.item(tile[0]).fill_rect.rect.width);
}

test "no number that is none gets into a list, no length below 0 and no opacity past 1" {
    const allocator = std.testing.allocator;
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    for ([_]f32{ nan, inf, -inf, -1, 3e38 }) |n| {
        var b: Builder = .init(allocator);
        defer b.deinit();
        const wild: root.Rect = .of(n, n, n, n);
        const shape: root.RoundRect = .{ .rect = wild, .radii = @splat(.{ .x = n, .y = n }) };
        const color: root.Color = .{ .red = n, .green = n, .blue = n, .alpha = n };
        const shades = try b.gradient(.{ .kind = .radial, .from = .{ .x = n, .y = n }, .to = .{ .x = n, .y = n }, .from_radius = n, .to_radius = n, .angle = n, .matrix = .{ .a = n } }, &.{ .{ .offset = n, .color = color }, .{ .offset = 0.5, .color = color }, .{ .offset = n, .color = color } }, n);
        try b.beginPattern();
        try b.add(.fill_rect, .{ .rect = wild, .paint = shades });
        const tiles = try b.endPattern(.{ .tile = wild, .step = .{ .x = n, .y = n }, .matrix = .{ .e = n } }, n);
        try b.add(.transform, .{ .a = n, .d = n, .e = n });
        try b.add(.projection, .{ .m = @splat(n) });
        try b.add(.clip_rect, .{ .shape = shape });
        try b.add(.layer, .{ .bounds = wild, .opacity = n, .behind = shape });
        try b.add(.fill_ring, .{ .outer = shape, .inner = shape, .paint = tiles });
        try b.add(.fill_round_rect, .{ .shape = shape, .paint = .of(color) });
        try b.beginPath();
        try b.moveTo(n, n);
        try b.moveTo(n, 0);
        try b.cubicTo(.{ .x = n }, .{ .y = n }, .{ .x = n, .y = n });
        try b.add(.stroke_path, .{ .path = try b.endPath(), .paint = .of(color), .width = n, .miter_limit = n, .dash_offset = n });
        try b.add(.shadow, .{ .shape = shape, .box = shape, .color = color, .sigma = n });
        try b.add(.link, .{ .rect = wild, .target = try b.textOf("a") });
        const letters = try b.font(.{ .data = "a font" }, &.{.{ .tag = "wght".*, .value = n }});
        try b.add(.glyphs, .{ .font = letters, .size = n, .glyphs = try b.glyphsOf(&.{.{ .id = 1, .x = n, .y = n }}), .paint = .of(color), .embolden = n, .slant = n });
        for (0..4) |_| try b.pop();
        var made = try b.finish(.{ .x = n, .y = n });
        defer made.deinit();
        try std.testing.expectEqual(null, @import("check.zig").faultOf(&made.list));
        // (Of a matrix with one of them nothing is seen.)
        if (!std.math.isFinite(n)) try std.testing.expectEqual(root.Matrix{ .a = 0, .b = 0, .c = 0, .d = 0, .e = 0, .f = 0 }, made.list.tables.transform[0]);
    }
}

test "no memory at any moment: the builder and what it made are let go of" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn make(allocator: Allocator) !void {
            for (root.samples.all) |sample| {
                var owned = try sample.make(allocator);
                owned.deinit();
            }
        }
    }.make, .{});
}

test "a list has an end: so many commands, or so many bytes in its tables, and nothing is added after that" {
    const allocator = std.testing.allocator;
    const letters: [100]Builder.Glyph = @splat(.{ .id = 1, .x = 0 });
    inline for (.{ "commands", "a pattern's commands", "bytes", "letters", "a path", "a text" }, 0..) |what, n| {
        errdefer std.debug.print("{s}\n", .{what});
        var b: Builder = .init(allocator);
        defer b.deinit();
        if (n < 2) b.most_commands = 50 else b.most_bytes = 4096;
        const made = for (0..200) |i| {
            (switch (n) {
                1 => if (i == 0) b.beginPattern() else b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) }),
                3 => if (b.glyphsOf(&letters)) |_| {} else |err| err,
                4 => if (i == 0) b.beginPath() else if (i == 1) b.moveTo(0, 0) else b.cubicTo(.{}, .{}, .{}),
                5 => if (b.textOf("a text of twenty-six bytes")) |_| {} else |err| err,
                else => b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) }),
            }) catch |err| {
                try std.testing.expectEqual(error.TooLarge, err);
                break i;
            };
        } else return error.NoEnd;
        try std.testing.expect(made > 20 or n == 3);
        try std.testing.expect(b.is_full);
        try std.testing.expectError(error.TooLarge, b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) }));
        try std.testing.expectError(error.TooLarge, b.numbersOf(&.{1}));
    }
}
