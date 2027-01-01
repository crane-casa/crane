//! Makes a display list, command after command (root.zig). What it makes is good (`check`): it asks of who uses it that each index be one it gave, that what is
//! opened be closed. The numbers it holds itself (`held`): they come from a page's style, which may say any.

const std = @import("std");
const builtin = @import("builtin");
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
    kept: ?*Kept = null,
    /// What it took of a budget that it shares with others, who have that again once it is let go of.
    budget: ?*Budget = null,
    taken: Budget.Part = .{},

    pub fn deinit(self: *Owned) void {
        const allocator = self.allocator;
        if (self.budget) |budget| budget.give(self.taken);
        free(allocator, self.kept);
        if (self.bytes) |bytes| allocator.free(bytes) else inline for (@typeInfo(root.Tables).@"struct".field_names) |name| allocator.free(@field(self.list.tables, name));
        allocator.free(self.list.images);
        allocator.free(self.list.fonts);
        self.* = undefined;
    }
};

fn free(allocator: Allocator, kept: ?*Kept) void {
    const own = kept orelse return;
    own.arena.deinit();
    if (own.budget) |budget| budget.give(.{ .bytes = own.bytes });
    allocator.destroy(own);
}

/// How much lists may take together: so many commands, and so many bytes of all that belongs to them, letters, points and pixels too. Nobody looks at a page of more, and a machine has no room for it.
pub const Budget = struct {
    commands: usize = 8_000_000,
    bytes: usize = 1 << 30,
    /// How many bytes all of them may have that were ever made, those too that were let go of.
    ever: u64 = std.math.maxInt(u64),
    /// Somebody asked for more than was left: what the lists were to be made for is too large.
    is_spent: bool = false,
    /// True from the moment on that nobody waits for the lists any more; then nothing is left either.
    given_up: ?*const std.atomic.Value(bool) = null,

    pub const Part = struct { commands: usize = 0, bytes: usize = 0 };

    pub fn take(self: *Budget, part: Part) error{TooLarge}!void {
        if (part.commands > self.commands or part.bytes > self.bytes or part.bytes > self.ever) self.is_spent = true;
        if (self.given_up) |given_up| if (given_up.load(.monotonic)) {
            self.is_spent = true;
        };
        if (self.is_spent) return error.TooLarge;
        self.commands -= part.commands;
        self.ever -= part.bytes;
        self.bytes -= part.bytes;
    }

    pub fn give(self: *Budget, part: Part) void {
        self.commands += part.commands;
        self.bytes += part.bytes;
    }
};

/// The memory of `Builder.keeping`, which is a part of the list's budget where others share that.
const Kept = struct {
    arena: std.heap.ArenaAllocator,
    under: Allocator,
    budget: ?*Budget,
    bytes: usize = 0,

    fn allocator(self: *Kept) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = freed } };
    }

    /// Whether there is room for `more`, which is counted then.
    fn grows(self: *Kept, more: usize) bool {
        if (self.budget) |budget| budget.take(.{ .bytes = more }) catch return false;
        self.bytes += more;
        return true;
    }

    fn shrinks(self: *Kept, by: usize) void {
        if (self.budget) |budget| budget.give(.{ .bytes = by });
        self.bytes -= by;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, from: usize) ?[*]u8 {
        const self: *Kept = @ptrCast(@alignCast(context));
        if (!self.grows(len)) return null;
        return self.under.rawAlloc(len, alignment, from) orelse {
            self.shrinks(len);
            return null;
        };
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, from: usize) bool {
        const self: *Kept = @ptrCast(@alignCast(context));
        if (len > memory.len and !self.grows(len - memory.len)) return false;
        const is_done = self.under.rawResize(memory, alignment, len, from);
        if (is_done and len < memory.len) self.shrinks(memory.len - len);
        if (!is_done and len > memory.len) self.shrinks(len - memory.len);
        return is_done;
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, from: usize) ?[*]u8 {
        return if (resize(context, memory, alignment, len, from)) memory.ptr else null;
    }

    fn freed(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, from: usize) void {
        const self: *Kept = @ptrCast(@alignCast(context));
        self.under.rawFree(memory, alignment, from);
        self.shrinks(memory.len);
    }
};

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
    kept: ?*Kept = null,
    /// What the list may still have. What is added after that is `error.TooLarge`, and the list is none.
    own: Budget = .{},
    /// The same of several lists, in its place: it stands longer than they do.
    budget: ?*Budget = null,
    taken: Budget.Part = .{},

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
        if (self.budget) |budget| budget.give(self.taken);
        self.* = undefined;
    }

    /// Whether something had no room in it: there is no list of all that was to be in it.
    pub fn isFull(self: *const Builder) bool {
        return if (self.budget) |budget| budget.is_spent else self.own.is_spent;
    }

    /// Memory that stands as long as the list does, for pixels that nobody else has: a list borrows those of its pictures.
    pub fn keeping(self: *Builder) Allocator.Error!Allocator {
        if (self.kept) |kept| return kept.arena.allocator();
        const kept = try self.allocator.create(Kept);
        kept.* = .{ .arena = undefined, .under = self.allocator, .budget = self.budget };
        kept.arena = .init(kept.allocator());
        self.kept = kept;
        return kept.arena.allocator();
    }

    /// The list of all that was added, for a picture of `size`. Nothing is in the builder after it.
    ///
    /// error.BadList: something in it is not as its readers count on. That is a fault of who made it, and a test ends with it; but a page may have brought it about, and a browser without one picture is
    /// better than none.
    pub fn finish(self: *Builder, size: root.Point) (Error || error{BadList})!Owned {
        return self.finishOr(size, if (builtin.is_test or builtin.mode == .debug) .fail else .refuse);
    }

    fn finishOr(self: *Builder, size: root.Point, when_bad: enum { fail, refuse }) (Error || error{BadList})!Owned {
        invariant.assert(self.depth == 0 and self.outer.items.len == 0, @src());
        const allocator = self.allocator;
        const main: root.Range = .{ .start = try count(self.done.items.len), .len = try count(self.commands.items.len) };
        // (Mostly there is no pattern, and they are all that there is.)
        if (self.done.items.len == 0) std.mem.swap(std.ArrayList(root.Command), &self.done, &self.commands) else {
            try self.room(&self.done, self.commands.items.len);
            self.done.appendSliceAssumeCapacity(self.commands.items);
        }
        self.give(.{ .bytes = self.commands.capacity * @sizeOf(root.Command) });
        self.commands.clearAndFree(allocator);
        var out: Owned = .{ .allocator = allocator, .list = .{ .size = .{ .x = @max(1, held(f32, size.x)), .y = @max(1, held(f32, size.y)) }, .main = main, .title = self.title, .language = self.language } };
        errdefer out.deinit();
        out.kept = self.kept;
        self.kept = null;
        out.list.tables.commands = try self.whole(&self.done);
        inline for (@typeInfo(Growing).@"struct".field_names) |name| @field(out.list.tables, name) = try self.whole(&@field(self.tables, name));
        out.list.images = try self.whole(&self.images);
        out.list.fonts = try self.whole(&self.fonts);
        // (Until here it is the builder's, which gives it back where one of these has no room.)
        out.budget, out.taken = .{ self.budget, self.taken };
        self.taken = .{};
        if (std.debug.runtime_safety) if (@import("check.zig").faultOf(&out.list)) |fault| {
            if (when_bad == .fail) {
                std.log.scoped(.display_list).err("{s}", .{fault});
                invariant.fail(@src(), "the builder made no good list");
            }
            std.log.scoped(.display_list).warn("no list: {s}", .{fault});
            return error.BadList;
        };
        return out;
    }

    fn left(self: *Builder) *Budget {
        return self.budget orelse &self.own;
    }

    fn take(self: *Builder, part: Budget.Part) error{TooLarge}!void {
        try self.left().take(part);
        self.taken.commands += part.commands;
        self.taken.bytes += part.bytes;
    }

    fn give(self: *Builder, part: Budget.Part) void {
        self.left().give(part);
        self.taken.commands -= part.commands;
        self.taken.bytes -= part.bytes;
    }

    /// Room for `more` in `list`, a table or another list of its own. The memory is taken from what the list may have: while it grows the old one and the new one are there.
    fn room(self: *Builder, list: anytype, more: usize) Error!void {
        const need = std.math.add(usize, list.items.len, more) catch return error.TooLarge;
        if (need > list.capacity) try self.grow(list, need);
    }

    noinline fn grow(self: *Builder, list: anytype, need: usize) Error!void {
        const size = @sizeOf(std.meta.Elem(@TypeOf(list.items)));
        const before = list.capacity;
        // (A large one grows by less, for what it does not use.)
        const wanted = @max(need, before + (if (before * size < 32 << 20) before / 2 else before / 4) + 8);
        const bytes = std.math.mul(usize, wanted, size) catch std.math.maxInt(usize);
        try self.take(.{ .bytes = bytes });
        list.ensureTotalCapacityPrecise(self.allocator, wanted) catch |err| {
            self.give(.{ .bytes = bytes });
            return err;
        };
        self.give(.{ .bytes = before * size });
    }

    /// What is in `list`, as long as that is, and nothing in the list.
    fn whole(self: *Builder, list: anytype) Error![]std.meta.Elem(@TypeOf(list.items)) {
        const size = @sizeOf(std.meta.Elem(@TypeOf(list.items)));
        const before = list.capacity * size;
        try self.take(.{ .bytes = list.items.len * size });
        const out = try list.toOwnedSlice(self.allocator);
        self.give(.{ .bytes = before });
        return out;
    }

    /// One command more. What it opens, `pop` closes.
    pub fn add(self: *Builder, comptime op: root.Op, entry: Entry(op)) Error!void {
        const table = &@field(self.tables, @tagName(op));
        const index = std.math.cast(u24, table.items.len) orelse {
            self.left().is_spent = true;
            return error.TooLarge;
        };
        try self.room(&self.commands, 1);
        try self.room(table, 1);
        try self.take(.{ .commands = 1 });
        table.appendAssumeCapacity(if (op == .transform or op == .projection) moved: {
            const numbers: *const [@divExact(@sizeOf(Entry(op)), @sizeOf(f32))]f32 = @ptrCast(&entry);
            break :moved if (isWhole(numbers)) held(Entry(op), entry) else std.mem.zeroes(Entry(op));
        } else held(Entry(op), entry));
        self.commands.appendAssumeCapacity(.{ .op = op, .index = index });
        if (op.holds()) self.depth += 1;
        if (@hasField(Entry(op), "paint")) self.uses(&entry.paint);
    }

    pub fn pop(self: *Builder) Error!void {
        invariant.assert(self.depth != 0, @src());
        try self.room(&self.commands, 1);
        try self.take(.{ .commands = 1 });
        self.commands.appendAssumeCapacity(.{ .op = .pop });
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
        try self.room(&self.tables.points, points.len);
        try self.room(&self.tables.verbs, 1);
        self.tables.verbs.appendAssumeCapacity(verb);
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
        try self.room(&self.outer, 1);
        self.outer.appendAssumeCapacity(.{ .commands = self.commands, .depth = self.depth, .level = self.level });
        self.commands = .empty;
        self.depth = 0;
        self.level = 0;
    }

    pub fn endPattern(self: *Builder, like: struct { tile: root.Rect, step: root.Point = .{}, matrix: root.Matrix = .identity }, alpha: f32) Error!root.Paint {
        invariant.assert(self.depth == 0, @src());
        const start = try count(self.done.items.len);
        try self.room(&self.done, self.commands.items.len);
        self.done.appendSliceAssumeCapacity(self.commands.items);
        const level = self.level + 1;
        if (level > root.max_pattern_level) return error.TooLarge;
        const index = try self.put("patterns", .{
            .commands = .{ .start = start, .len = try count(self.commands.items.len) },
            .tile = like.tile,
            .step = like.step,
            .matrix = like.matrix,
            .level = level,
        });
        self.give(.{ .bytes = self.commands.capacity * @sizeOf(root.Command) });
        self.commands.deinit(self.allocator);
        const around = self.outer.pop().?;
        self.commands = around.commands;
        self.depth = around.depth;
        self.level = around.level;
        return .{ .kind = .pattern, .index = index, .color = .withAlpha(.black, alpha) };
    }

    /// All that `list`, a good one, draws, as if its commands were added here one by one. Its pictures and its fonts stay their owner's, as those that are added by themselves do. `others` has for some
    /// of its pictures what stands in their place: another index of this list, or none, and then nothing is drawn of that one.
    pub fn insert(self: *Builder, list: *const root.List, others: []const Other) Error!void {
        const t = &list.tables;
        // Where the entries of each table begin here.
        var from: Places = .{};
        inline for (@typeInfo(Growing).@"struct".field_names) |name| @field(from, name) = try count(@field(self.tables, name).items.len);
        const fonts = try count(self.fonts.items.len);
        const images = try count(self.images.items.len);
        try self.room(&self.fonts, list.fonts.len);
        for (list.fonts) |font_| {
            var own = font_;
            own.axes.start += from.axes;
            self.fonts.appendAssumeCapacity(own);
        }
        try self.room(&self.images, list.images.len);
        self.images.appendSliceAssumeCapacity(list.images);
        const Moved = struct {
            from: @TypeOf(from),
            images: u32,
            fonts: u32,
            others: []const Other,

            fn range(by: u32, own: *root.Range) void {
                own.start += by;
            }

            fn paint(moved: *const @This(), own: *root.Paint) void {
                switch (own.kind) {
                    .gradient => own.index += moved.from.gradients,
                    .pattern => own.index += moved.from.patterns,
                    else => {},
                }
            }

            fn image(moved: *const @This(), index: u32) ?u32 {
                for (moved.others) |*other| if (other.image == index) return other.by;
                return moved.images + index;
            }
        };
        const moved: Moved = .{ .from = from, .images = images, .fonts = fonts, .others = others };
        inline for (@typeInfo(Growing).@"struct".field_names) |name| {
            const theirs = @field(t, name);
            const mine = &@field(self.tables, name);
            try self.room(mine, theirs.len);
            mine.appendSliceAssumeCapacity(theirs);
            const added = mine.items[mine.items.len - theirs.len ..];
            for (added) |*one| switch (comptime tableOf(name)) {
                .clip_path => one.path += from.paths,
                .layer => {
                    Moved.range(from.filters, &one.filters);
                    Moved.range(from.filters, &one.backdrop_filters);
                },
                .fill_rect, .fill_round_rect, .fill_ring => moved.paint(&one.paint),
                .fill_path => {
                    one.path += from.paths;
                    moved.paint(&one.paint);
                },
                .stroke_path => {
                    one.path += from.paths;
                    moved.paint(&one.paint);
                    Moved.range(from.numbers, &one.dashes);
                },
                .image => if (moved.image(one.image)) |own| {
                    one.image = own;
                } else {
                    // (Nothing of it: as large as nothing.)
                    one.image = images;
                    one.target.width, one.target.height = .{ 0, 0 };
                },
                .glyphs => {
                    one.font += fonts;
                    moved.paint(&one.paint);
                    Moved.range(from.glyph_ids, &one.glyphs);
                    Moved.range(from.text, &one.text);
                },
                .link => Moved.range(from.text, &one.target),
                .paths => {
                    Moved.range(from.verbs, &one.verbs);
                    Moved.range(from.points, &one.points);
                },
                .gradients => Moved.range(from.stops, &one.stops),
                .filters => Moved.range(from.steps, &one.steps),
                .steps => {
                    Moved.range(from.numbers, &one.more);
                    switch (one.op) {
                        .image => one.numbers[0] = @floatFromInt(moved.image(@intFromFloat(one.numbers[0])) orelse images),
                        .pattern => one.numbers[0] += @floatFromInt(from.patterns),
                        else => {},
                    }
                },
                .places => Moved.range(from.text, &one.name),
                .patterns => Moved.range(@intCast(self.done.items.len), &one.commands),
                else => {},
            };
        }
        // Those of its patterns stand with the ones that are done, in their order, and its own where it is put.
        try self.take(.{ .commands = t.commands.len });
        const of_patterns = t.commands[0..list.main.start];
        try self.room(&self.done, of_patterns.len);
        self.done.appendSliceAssumeCapacity(of_patterns);
        for (self.done.items[self.done.items.len - of_patterns.len ..]) |*command| try moveCommand(command, from);
        const main = root.some(t.commands, list.main);
        try self.room(&self.commands, main.len);
        self.commands.appendSliceAssumeCapacity(main);
        for (self.commands.items[self.commands.items.len - main.len ..]) |*command| try moveCommand(command, from);
        for (self.tables.patterns.items[from.patterns..]) |*pattern| self.level = @max(self.level, pattern.level);
    }

    /// A number for each table.
    const Places = places: {
        @setEvalBranchQuota(20_000);
        break :places std.enums.EnumFieldStruct(std.meta.FieldEnum(root.Tables), u32, 0);
    };

    pub const Other = struct { image: u32, by: ?u32 };

    fn tableOf(comptime name: []const u8) std.meta.FieldEnum(root.Tables) {
        @setEvalBranchQuota(20_000);
        return @field(std.meta.FieldEnum(root.Tables), name);
    }

    fn moveCommand(command: *root.Command, from: anytype) error{TooLarge}!void {
        switch (command.op) {
            .pop, _ => {},
            inline else => |op| command.index = std.math.cast(u24, @as(u32, command.index) + @field(from, @tagName(op))) orelse return error.TooLarge,
        }
    }

    /// `image`, whose bytes stay its owner's: the index that a `DrawImage` has. Who adds one again gets another number: the sender knows which it has added.
    pub fn picture(self: *Builder, image: root.Image) Error!u32 {
        const index = try count(self.images.items.len);
        try self.room(&self.images, 1);
        self.images.appendAssumeCapacity(image);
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
        const settings = try self.putAll("axes", axes);
        try self.room(&self.fonts, 1);
        self.fonts.appendAssumeCapacity(.{ .data = of.data, .face = of.face, .key = of.key, .axes = settings });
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
        inline for (.{ "glyph_ids", "glyph_places", "glyph_text" }) |name| try self.room(&@field(self.tables, name), letters.len);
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
        try self.room(list, 1);
        list.appendAssumeCapacity(held(@TypeOf(one), one));
        return index;
    }

    fn putAll(self: *Builder, comptime table: []const u8, some: []const std.meta.Elem(@FieldType(root.Tables, table))) Error!root.Range {
        const list = &@field(self.tables, table);
        const start = try count(list.items.len);
        const len = try count(some.len);
        try self.room(list, some.len);
        list.appendSliceAssumeCapacity(some);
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
        if (n < 2) b.own.commands = 50 else b.own.bytes = 4096;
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
        try std.testing.expect(b.isFull());
        try std.testing.expectError(error.TooLarge, b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) }));
        try std.testing.expectError(error.TooLarge, b.numbersOf(&.{1}));
    }
}

test "lists that share a budget have its end together, with the pixels that they keep, and give back what they took" {
    const allocator = std.testing.allocator;
    var budget: Budget = .{ .commands = 100, .bytes = 1 << 20 };
    const whole: Budget.Part = .{ .commands = budget.commands, .bytes = budget.bytes };
    var lists: [2]Owned = undefined;
    for (&lists) |*list| {
        var b: Builder = .init(allocator);
        defer b.deinit();
        b.budget = &budget;
        for (0..40) |_| try b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) });
        const pixels = try (try b.keeping()).alloc(u8, 100_000);
        @memset(pixels, 0);
        _ = try b.picture(.{ .width = 100, .height = 250, .pixels = pixels });
        list.* = try b.finish(.{ .x = 1, .y = 1 });
    }
    try std.testing.expectEqual(20, budget.commands);
    try std.testing.expect(budget.bytes < whole.bytes - 200_000);
    // One without an end of its own, that is let go of before it is a list.
    {
        var b: Builder = .init(allocator);
        defer b.deinit();
        b.budget = &budget;
        for (0..20) |_| try b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) });
        try std.testing.expect(!b.isFull());
    }
    lists[0].deinit();
    try std.testing.expectEqual(60, budget.commands);
    lists[1].deinit();
    try std.testing.expectEqual(whole, Budget.Part{ .commands = budget.commands, .bytes = budget.bytes });
    // Pixels that have no room.
    var b: Builder = .init(allocator);
    defer b.deinit();
    b.budget = &budget;
    try std.testing.expectError(error.OutOfMemory, (try b.keeping()).alloc(u8, 2 << 20));
    try std.testing.expect(b.isFull());
    try std.testing.expectError(error.TooLarge, b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) }));
}

test "a list with a picture that is not there is refused, and its memory is given back" {
    const allocator = std.testing.allocator;
    var budget: Budget = .{};
    const whole = budget;
    {
        var b: Builder = .init(allocator);
        defer b.deinit();
        b.budget = &budget;
        try b.add(.image, .{ .image = 3, .source = .of(0, 0, 1, 1), .target = .of(0, 0, 1, 1) });
        try std.testing.expectError(error.BadList, b.finishOr(.{ .x = 1, .y = 1 }, .refuse));
    }
    try std.testing.expectEqual(whole.commands, budget.commands);
    try std.testing.expectEqual(whole.bytes, budget.bytes);
}
