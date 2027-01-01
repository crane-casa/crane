//! Layers, as groups (ISO 32000-2, 11.4); masks, as what lets some of a group through (11.5); and what PDF has no way to say, as a picture: a blur and other filters, and a projection.
//! Under such a picture its texts are there unseen, and its links are: they are found, copied and followed as if they were drawn.
//!
//! PDF puts a group on what is under it, by a mode (11.3.5), and never changes that where the group is empty. A list does so with the modes that a mask is made of: then all that is there
//! so far is made a group too, and the two are put together through one another's masks. For the ones that change both (`source_atop`, `xor`, `destination_atop`) that is right wherever
//! either is wholly there or not at all, and a little too light where both are there in part.
//!
//! What lies behind something and is filtered (`backdrop-filter`) is a picture of all that is there so far, as large as that is seen, over what it is made of; and what is on it is drawn. Within another
//! sheet it is left as it is: what is behind that one is not known there.

const std = @import("std");
const dropping = @import("dropping");
const dl = @import("display_list");
const root = @import("root.zig");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const documents = @import("document.zig");
const pictures = @import("pictures.zig");
const Content = @import("content.zig").Content;
const Player = @import("player.zig").Player;
const Allocator = std.mem.Allocator;
const Blend = documents.Blend;
const Matrix = shapes.Matrix;
const Box = shapes.Box;
const Text = files.Text;
const Error = files.Error;

/// PDF's mode for one of the list's; null for one that PDF has not got.
pub fn blendOf(mode: dl.Mode) ?Blend {
    return switch (mode) {
        .normal => .Normal,
        .multiply => .Multiply,
        .screen => .Screen,
        .overlay => .Overlay,
        .darken => .Darken,
        .lighten => .Lighten,
        .color_dodge => .ColorDodge,
        .color_burn => .ColorBurn,
        .hard_light => .HardLight,
        .soft_light => .SoftLight,
        .difference => .Difference,
        .exclusion => .Exclusion,
        .hue => .Hue,
        .saturation => .Saturation,
        .color => .Color,
        .luminosity => .Luminosity,
        else => null,
    };
}

/// A layer that is open: a stream of its own.
pub const Sheet = struct {
    content: Content,
    outer: *Content,
    opacity: f32,
    mode: dl.Mode,
    /// Nothing of it is outside.
    box: Box,

    pub fn destroy(self: *Sheet) void {
        const allocator = self.content.allocator;
        self.content.deinit();
        allocator.destroy(self);
    }

    /// Puts it on what is under it.
    pub fn close(self: *Sheet, player: *Player) Error!void {
        player.content = self.outer;
        const doc = player.doc;
        const content = self.outer;
        const own: ?files.Ref = if (self.content.isEmpty()) null else try doc.form(&self.content, self.box, .sheet);
        if (blendOf(self.mode)) |blend| {
            const ref = own orelse return;
            try doc.setState(content, self.opacity, blend, null);
            return use(content, ref);
        }
        try self.together(player, own);
    }

    /// The modes that change what is there already.
    fn together(self: *const Sheet, player: *Player, own: ?files.Ref) Error!void {
        const doc = player.doc;
        const content = self.outer;
        const alpha = self.opacity;
        var so_far = try content.takeSoFar();
        defer so_far.deinit();
        const under: ?files.Ref = if (so_far.content.isEmpty()) null else try doc.form(&so_far.content, doc.paper, .sheet);
        // Outside of the clips it stays as it was: outside of the first, outside of the second within the first, and so on.
        if (under) |ref| for (so_far.clips, 0..) |clip, i| {
            try content.save();
            for (so_far.clips[0..i]) |outer| try content.text.add(outer);
            try doc.paper.write(&content.text);
            try content.text.add(pathOf(clip));
            try content.text.add("W* n\n");
            try doc.setState(content, 1, .Normal, null);
            try use(content, ref);
            try content.restore();
        };
        try content.reopen(so_far.clips);
        const Step = struct { what: ?files.Ref, alpha: f32 = 1, by: ?documents.Mask.By = null, mask: ?files.Ref = null, blend: Blend = .Normal };
        const steps: [2]Step = switch (self.mode) {
            // The two together may be as light as they are both.
            .plus_lighter => .{ .{ .what = under }, .{ .what = own, .alpha = alpha, .blend = .Screen } },
            .source_atop => .{ .{ .what = under }, .{ .what = own, .alpha = alpha, .by = .alpha, .mask = under } },
            .destination_over => .{ .{ .what = own, .alpha = alpha }, .{ .what = under } },
            .xor => .{ .{ .what = under, .by = .not_alpha, .mask = own }, .{ .what = own, .alpha = alpha, .by = .not_alpha, .mask = under } },
            .clear => .{ .{ .what = null }, .{ .what = null } },
            .copy => .{ .{ .what = own, .alpha = alpha }, .{ .what = null } },
            .source_in => .{ .{ .what = own, .alpha = alpha, .by = .alpha, .mask = under }, .{ .what = null } },
            .source_out => .{ .{ .what = own, .alpha = alpha, .by = .not_alpha, .mask = under }, .{ .what = null } },
            .destination_in => .{ .{ .what = under, .by = .alpha, .mask = own }, .{ .what = null } },
            .destination_out => .{ .{ .what = under, .by = .not_alpha, .mask = own }, .{ .what = null } },
            .destination_atop => .{ .{ .what = own, .alpha = alpha }, .{ .what = under, .by = .alpha, .mask = own } },
            else => .{ .{ .what = under }, .{ .what = own, .alpha = alpha } },
        };
        for (steps) |step| {
            const ref = step.what orelse continue;
            const mask: ?documents.Mask = if (step.by) |by| made: {
                // A mask with nothing on it lets all through, or nothing.
                const form = step.mask orelse if (by == .not_alpha) break :made null else continue;
                // (How see-through the sheet is counts in its mask as well.)
                break :made try doc.sheetMask(if (form == own and alpha < 1) try faded(player, form, alpha, doc.paper) else form, doc.paper, by);
            } else null;
            try doc.setState(content, step.alpha, step.blend, mask);
            try use(content, ref);
        }
    }
};

/// `ref` as a sheet of which so much is there.
fn faded(player: *Player, ref: files.Ref, alpha: f32, box: Box) Error!files.Ref {
    var content: Content = .init(player.doc.allocator);
    defer content.deinit();
    try player.doc.setState(&content, alpha, .Normal, null);
    try use(&content, ref);
    return player.doc.form(&content, box, .sheet);
}

fn use(content: *Content, ref: files.Ref) Allocator.Error!void {
    try content.name(.object, ref);
    try content.text.add("Do\n");
}

/// A clip as it was written, without what makes one of it.
fn pathOf(clip: []const u8) []const u8 {
    const end = std.mem.findScalarLast(u8, clip, 'W') orelse return clip;
    return clip[0..end];
}

/// Whether the layers in `inner` look at what is under them: then `inner` is a sheet of its own.
fn looksUnder(list: *const dl.List, inner: dl.Range) bool {
    for (list.commandsOf(inner)) |command| if (command.op == .layer and list.tables.layer[command.index].mode != .normal) return true;
    return false;
}

/// Opens `layer`, which has `inner` in it.
pub fn open(self: *Player, layer: *const dl.Layer, inner: dl.Range) Error!void {
    const said: Said = if (self.is_unseen) .{} else saidOf(self.list, layer, inner) orelse .{};
    const depth = self.levels.items.len;
    const sees_behind = !self.is_unseen and layer.backdrop_filters.len != 0 and seesBehind(self);
    try openSheet(self, layer, inner, layer.opacity * said.opacity);
    if (sees_behind) try putBehind(self, layer, inner, depth);
    if (self.is_unseen or layer.filters.len == 0) return;
    const filters = dl.some(self.list.tables.filters, layer.filters);
    if (said.shadow) |i| try castShadow(self, layer, inner, &filters[i], filters[i + 1 ..]);
    dropping.from(&self.tints, self.now.tints);
    for (0..filters.len) |i| {
        const filter = &filters[filters.len - 1 - i];
        if (filter.kind == .color_matrix) try self.tints.append(self.doc.allocator, filter.numbers);
    }
    self.now.tints = @intCast(self.tints.items.len);
}

/// The filters of a layer that are in what PDF can say, for which nobody has to make pixels: each colour is another one, all is less there, and one shadow is under it.
const Said = struct {
    opacity: f32 = 1,
    /// Which of them.
    shadow: ?usize = null,
};

/// Null where some of them are not, or what they do to all of `inner` is not what they do to each thing in it.
fn saidOf(list: *const dl.List, layer: *const dl.Layer, inner: dl.Range) ?Said {
    if (layer.backdrop_filters.len != 0 and layer.filters.len != 0) return null;
    var out: Said = .{};
    var tints = false;
    for (dl.some(list.tables.filters, layer.filters), 0..) |*filter, i| switch (filter.kind) {
        .color_matrix => {
            const n = &filter.numbers;
            // (How much is there may not be of the colour, nor the colour of that.)
            if (n[3] != 0 or n[8] != 0 or n[13] != 0 or n[15] != 0 or n[16] != 0 or n[17] != 0 or n[19] != 0) return null;
            out.opacity *= std.math.clamp(n[18], 0, 1);
            tints = true;
        },
        .drop_shadow => {
            // (One that is seen through what casts it would be there where it is not.)
            if (out.shadow != null or out.opacity < 1) return null;
            out.shadow = i;
        },
        else => return null,
    };
    // A mix of colours by how much there is of each is the same before a matrix and behind it: any other mix is not.
    if (tints) for (list.commandsOf(inner)) |command| if (command.op == .layer) {
        const own = &list.tables.layer[command.index];
        if (own.backdrop_filters.len != 0 or own.mode == .plus_lighter or own.mode != .normal and blendOf(own.mode) != null) return null;
    };
    return out;
}

/// The shadow that `filter` puts under `inner`, a picture; `after`: the filters that are done to it as well.
fn castShadow(self: *Player, layer: *const dl.Layer, inner: dl.Range, filter: *const dl.Filter, after: []const dl.Filter) Error!void {
    const n = &filter.numbers;
    var color: [3]f64 = .{ n[4], n[5], n[6] };
    for (after) |*other| if (other.kind == .color_matrix) {
        color = Player.tinted(&other.numbers, color);
    };
    const m = &self.now.matrix;
    const box = Box.around(m.*, reached(layer.bounds, filter)).with(self.now.clip);
    if (box.isEmpty() or n[7] <= 0) return;
    var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var alone: Alone = try .init(arena, self, m, true);
    const t = &alone.list.tables;
    // All that is there in the colour of the shadow, blurred, and put elsewhere.
    var flat: Player.Tint = @splat(0);
    for (color, 0..) |part, row| flat[5 * row + 4] = @floatCast(part);
    flat[18] = n[7];
    const own = [2]dl.Filter{ .{ .kind = .color_matrix, .numbers = flat }, .{ .kind = .blur, .numbers = [2]f32{ n[2], n[2] } ++ @as([18]f32, @splat(0)) } };
    const count: u32 = if (n[2] > 0) 2 else 1;
    const cast: dl.Layer = .{ .bounds = layer.bounds, .filters = .{ .start = @intCast(t.filters.len), .len = count } };
    t.filters = try std.mem.concat(arena, dl.Filter, &.{ t.filters, own[0..count] });
    t.layer = try std.mem.concat(arena, dl.Layer, &.{ t.layer, &.{cast} });
    t.transform = try std.mem.concat(arena, dl.Matrix, &.{ t.transform, &.{.{ .e = n[0], .f = n[1] }} });
    try alone.add(.{ .op = .transform, .index = @intCast(t.transform.len - 1) });
    try alone.add(.{ .op = .layer, .index = @intCast(t.layer.len - 1) });
    try alone.commands.appendSlice(arena, self.list.commandsOf(inner));
    try alone.add(.{ .op = .pop });
    try alone.add(.{ .op = .pop });
    // (As few pixels as nobody sees a difference with: `shadow`.)
    const seen = @as(f64, n[2]) * @sqrt(@abs(m.determinant()));
    _ = try alone.draw(self, box, .Normal, if (seen > 0) std.math.clamp(3 / seen, 0.1, 1) else 1);
}

fn openSheet(self: *Player, layer: *const dl.Layer, inner: dl.Range, opacity: f32) Error!void {
    const before = self.now;
    var bounds = layer.bounds;
    for (dl.some(self.list.tables.filters, layer.filters)) |*filter| bounds = reached(bounds, filter);
    const box = Box.around(before.matrix, bounds).with(before.clip);
    if (self.is_unseen or (opacity >= 1 and layer.mode == .normal and !looksUnder(self.list, inner))) {
        return self.levels.appendAssumeCapacity(.{ .before = before, .opened = .nothing });
    }
    const sheet = try self.doc.allocator.create(Sheet);
    // (A mask with nothing on it is one too, so it is opened wherever it is.)
    self.now.clip = box;
    sheet.* = .{ .content = .init(self.doc.allocator), .outer = self.content, .opacity = std.math.clamp(opacity, 0, 1), .mode = layer.mode, .box = box };
    self.content = &sheet.content;
    self.levels.appendAssumeCapacity(.{ .before = before, .opened = .{ .sheet = sheet } });
}

/// Draws `layer` as a picture where PDF cannot say it. False: it can.
pub fn drawn(self: *Player, layer: *const dl.Layer, inner: dl.Range) Error!bool {
    if (self.is_unseen) return false;
    if (layer.backdrop_filters.len != 0 and layer.filters.len != 0 and seesBehind(self) and try withBehind(self, layer, inner)) return true;
    if (layer.filters.len == 0 or saidOf(self.list, layer, inner) != null) return false;
    const blend = blendOf(layer.mode) orelse .Normal;
    const list = self.list;
    var region = layer.bounds;
    for (dl.some(list.tables.filters, layer.filters)) |*filter| region = reached(region, filter);
    const box = Box.around(self.now.matrix, region).with(self.now.clip);
    if (box.isEmpty()) return true;
    var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The layer itself, put on nothing.
    var own = layer.*;
    own.mode = .normal;
    own.backdrop_filters = .{};
    var alone: Alone = try .init(arena, self, &self.now.matrix, true);
    const layers = try std.mem.concat(arena, dl.Layer, &.{ list.tables.layer, &.{own} });
    alone.list.tables.layer = layers;
    try alone.add(.{ .op = .layer, .index = @intCast(layers.len - 1) });
    try alone.commands.appendSlice(arena, list.commandsOf(inner));
    try alone.add(.{ .op = .pop });
    if (!try alone.draw(self, box, blend, 1)) return false;
    try unseen(self, inner);
    return true;
}

fn seesBehind(self: *const Player) bool {
    for (self.levels.items) |level| if (level.opened == .sheet) return false;
    return true;
}

/// What is behind `layer`, which is open and has nothing in it so far, as its filters make it: a picture. It is `depth` deep in others.
fn putBehind(self: *Player, layer: *const dl.Layer, inner: dl.Range, depth: usize) Error!void {
    self.path.clear();
    const is = (try shapes.shape(&self.path, self.doc.grid(), self.now.matrix, &layer.behind, .snapped)).with(self.now.clip);
    if (is.isEmpty()) return;
    var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var alone: Alone = try .init(arena, self, &self.base, true);
    // All commands before the layer, that itself with nothing in it, and the ends of those that are open around it.
    try alone.commands.appendSlice(arena, self.list.tables.commands[self.first..inner.start]);
    for (0..depth + 1) |_| try alone.add(.{ .op = .pop });
    const content = self.content;
    try content.clip(self.path.bytes.items, .nonzero);
    _ = try alone.draw(self, is, .Normal, 1);
    try content.unclip();
}

/// `layer`, which has filters of its own too, on what is behind it, with all of that. False: nobody makes pixels.
fn withBehind(self: *Player, layer: *const dl.Layer, inner: dl.Range) Error!bool {
    var box = Box.around(self.now.matrix, layer.behind.rect);
    box.takeBox(.around(self.now.matrix, layer.bounds));
    box = box.with(self.now.clip);
    if (box.isEmpty()) return true;
    var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var alone: Alone = try .init(arena, self, &self.base, true);
    // All commands up to the layer's last, and the ends of those that are open around it.
    try alone.commands.appendSlice(arena, self.list.tables.commands[self.first .. inner.start + inner.len + 1]);
    for (self.levels.items) |_| try alone.add(.{ .op = .pop });
    if (!try alone.draw(self, box, .Normal, 1)) return false;
    try unseen(self, inner);
    return true;
}

/// How many times all of the paper may be drawn again for what is behind some layers, a layer of it each time counted as one.
const most_behind = 64;

/// All of `range` as one picture, where it has very many layers with something behind them that is filtered, and a picture for each would have all of those before it drawn once more: forty of them
/// one on the other are eight hundred. False: it is not such a one, or nobody makes pixels.
pub fn asOne(self: *Player, range: dl.Range) Error!bool {
    const list = self.list;
    for (list.tables.layer) |*layer| {
        if (layer.backdrop_filters.len != 0) break;
    } else return false;
    const reaches = try self.doc.reachesOf(list);
    const commands = list.commandsOf(range);
    const paper = self.now.clip;
    var outer: std.ArrayList(Matrix) = .empty;
    defer outer.deinit(self.doc.allocator);
    var matrix = self.now.matrix;
    var layers: f64 = 0;
    var work: f64 = 0;
    var i: usize = 0;
    while (i < commands.len) : (i += 1) {
        const command = commands[i];
        if (command.op == .pop) {
            matrix = outer.pop().?;
            continue;
        }
        if (!command.op.holds()) continue;
        if (command.op == .projection or reaches.each[range.start + i].isBeside(matrix, paper, 1)) {
            i = Player.endOf(commands, i);
            continue;
        }
        try outer.append(self.doc.allocator, matrix);
        switch (list.item(command)) {
            .transform => |m| matrix = matrix.multiply(.of(m)),
            .layer => |layer| {
                layers += 1;
                const seen = Box.around(matrix, layer.behind.rect).with(paper);
                if (layer.backdrop_filters.len != 0 and !seen.isEmpty()) work += layers * seen.width() * seen.height() / (paper.width() * paper.height());
            },
            else => {},
        }
    }
    if (work <= most_behind) return false;
    var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var alone: Alone = try .init(arena, self, &self.base, true);
    try alone.commands.appendSlice(arena, commands);
    if (!try alone.draw(self, paper, .Normal, 1)) return false;
    try unseen(self, range);
    return true;
}

/// How far from `is` a filter puts something.
fn reached(is: dl.Rect, filter: *const dl.Filter) dl.Rect {
    const n = &filter.numbers;
    const more: [4]f32 = switch (filter.kind) {
        .blur => .{ 3 * n[0], 3 * n[1], 3 * n[0], 3 * n[1] },
        .drop_shadow => .{ @max(0, 3 * n[2] - n[0]), @max(0, 3 * n[2] - n[1]), @max(0, 3 * n[2] + n[0]), @max(0, 3 * n[2] + n[1]) },
        .steps => return .of(n[0], n[1], n[2], n[3]),
        else => @splat(0),
    };
    return .of(is.x - more[0], is.y - more[1], is.width + more[0] + more[2], is.height + more[1] + more[3]);
}

/// What is seen through a matrix with a depth: `range` begins with that and ends with its `pop`.
pub fn projected(self: *Player, _: *const dl.Projection, range: dl.Range) Error!void {
    if (!self.is_unseen) {
        var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
        defer arena_state.deinit();
        var alone: Alone = try .init(arena_state.allocator(), self, &self.now.matrix, true);
        try alone.commands.appendSlice(alone.arena, self.list.commandsOf(range));
        _ = try alone.draw(self, self.now.clip, .Normal, 1);
    }
    // (Where its texts are nobody who reads them can be told: they stand as if it lay flat.)
    try unseen(self, .{ .start = range.start + 1, .len = range.len - 2 });
}

/// The texts and the links of `inner`, and nothing that is seen.
fn unseen(self: *Player, inner: dl.Range) Error!void {
    var other: Player = .init(self.doc, self.list, self.content, self.now.matrix, self.now.clip);
    defer other.deinit();
    other.links = self.links;
    other.places = self.places;
    other.depth = self.depth;
    other.is_unseen = true;
    try other.play(inner);
}

/// The shadow of a box: PDF has no blur, so one that has some is a picture.
pub fn shadow(self: *Player, of: *const dl.Shadow) Error!void {
    if (self.is_unseen or of.color.alpha <= 0) return;
    const m = self.now.matrix;
    const reach: f32 = 3 * @max(0, of.sigma);
    const inside = if (of.inset == .yes) of.box.rect else of.shape.rect;
    const more = if (of.inset == .yes) 0 else reach;
    const box = Box.around(m, .of(inside.x - more, inside.y - more, inside.width + 2 * more, inside.height + 2 * more)).with(self.now.clip);
    if (box.isEmpty()) return;
    const grid = self.doc.grid();
    if (of.sigma > 0) {
        var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
        defer arena_state.deinit();
        var alone: Alone = try .init(arena_state.allocator(), self, &self.now.matrix, false);
        const shadows = try alone.arena.dupe(dl.Shadow, &.{of.*});
        alone.list.tables.shadow = shadows;
        try alone.add(.{ .op = .shadow });
        // (What is so soft needs no pixels between which nobody sees a difference.)
        const seen = @as(f64, of.sigma) * @sqrt(@abs(m.determinant()));
        if (try alone.draw(self, box, .Normal, std.math.clamp(3 / seen, 0.1, 1))) return;
    }
    const content = self.content;
    if (of.inset == .yes) {
        // In the box, and not in the light.
        self.path.clear();
        const is = try shapes.shape(&self.path, grid, m, &of.box, .snapped);
        if (is.isEmpty()) return;
        try content.clip(self.path.bytes.items, .nonzero);
        self.path.clear();
        // (Wider than the box, so that no line is between the two.)
        try is.larger(1).write(&self.path);
        _ = try shapes.shape(&self.path, grid, m, &of.shape, .snapped);
        try self.fillPath(is, .evenodd, &.of(of.color));
        return content.unclip();
    }
    // Beside the box.
    self.path.clear();
    try box.larger(1).write(&self.path);
    _ = try shapes.shape(&self.path, grid, m, &of.box, .snapped);
    try content.clip(self.path.bytes.items, .evenodd);
    self.path.clear();
    const is = try shapes.shape(&self.path, grid, m, &of.shape, .snapped);
    try self.fillPath(is, .nonzero, &.of(of.color));
    try content.unclip();
}

/// `image`, which is within `is`, where a filter is around it: false, where nobody makes pixels.
pub fn picture(self: *Player, image: *const dl.DrawImage, is: Box) Error!bool {
    var arena_state: std.heap.ArenaAllocator = .init(self.doc.allocator);
    defer arena_state.deinit();
    var alone: Alone = try .init(arena_state.allocator(), self, &self.now.matrix, false);
    alone.list.tables.image = image[0..1];
    try alone.add(.{ .op = .image });
    return alone.draw(self, is.with(self.now.clip), .Normal, 1);
}

/// Some commands of a list as one of their own, through the matrix that they are seen through, for who draws them as pixels.
const Alone = struct {
    arena: Allocator,
    list: dl.List,
    /// Those of the list, which its patterns name by their places, and then its own.
    commands: std.ArrayList(dl.Command),
    first: usize,

    /// `has_patterns`: some of what comes may be filled with one.
    fn init(arena: Allocator, player: *const Player, m: *const Matrix, has_patterns: bool) Allocator.Error!Alone {
        const list = player.list;
        const others = if (has_patterns) list.tables.commands else &.{};
        var self: Alone = .{ .arena = arena, .list = list.*, .commands = .empty, .first = others.len };
        try self.commands.appendSlice(arena, others);
        if (!has_patterns) self.list.tables.patterns = &.{};
        const own: dl.Matrix = .{ .a = @floatCast(m.a), .b = @floatCast(m.b), .c = @floatCast(m.c), .d = @floatCast(m.d), .e = @floatCast(m.e), .f = @floatCast(m.f) };
        self.list.tables.transform = try std.mem.concat(arena, dl.Matrix, &.{ list.tables.transform, &.{own} });
        try self.add(.{ .op = .transform, .index = @intCast(self.list.tables.transform.len - 1) });
        return self;
    }

    fn add(self: *Alone, command: dl.Command) Allocator.Error!void {
        try self.commands.append(self.arena, command);
    }

    /// Draws them within `box`, on the paper, by `by`; `finer` times as many pixels as a picture has. False: nobody makes pixels.
    fn draw(self: *Alone, player: *Player, box: Box, by: Blend, finer: f64) Error!bool {
        const doc = player.doc;
        const make = doc.options.draw orelse return false;
        try self.add(.{ .op = .pop });
        self.list.tables.commands = self.commands.items;
        self.list.main = .{ .start = @intCast(self.first), .len = @intCast(self.commands.items.len - self.first) };
        self.list.size = .{ .x = @floatCast(@max(1, box.right)), .y = @floatCast(@max(1, box.bottom)) };
        // A very large one has fewer pixels, not more memory than anybody has, and one behind many others too.
        const most = @max(1024, doc.pixels_left / 32);
        const wanted = @max(0.05, @as(f64, doc.options.density) * finer);
        // (Nor more in a row than anybody counts, of a paper that is as wide as a page's style says and an inch high.)
        const longest = @max(1, box.width(), box.height());
        const scale = @min(wanted, @sqrt(most / @max(1, box.width() * box.height())), 65536 / longest);
        const width: u32 = @intFromFloat(@ceil(box.width() * scale));
        const height: u32 = @intFromFloat(@ceil(box.height() * scale));
        doc.pixels_left -= @min(doc.pixels_left, @as(f64, @floatFromInt(width)) * @as(f64, @floatFromInt(height)));
        const pixels = try make(doc.allocator, &self.list, .{ .x = box.left, .y = box.top, .width = width, .height = height, .scale = scale });
        defer doc.allocator.free(pixels);
        const four = std.mem.bytesAsSlice([4]u8, pixels);
        // It is seen through the filters around it.
        if (player.now.tints != 0) for (four) |*p| if (p[3] != 0) {
            var color: [3]f64 = undefined;
            for (&color, p[0..3]) |*to, part| to.* = @as(f64, @floatFromInt(part)) / 255;
            player.tintIt(&color);
            for (p[0..3], color) |*to, part| to.* = @intFromFloat(@round(part * 255));
        };
        // What is empty at its edges goes.
        var used: struct { left: u32, top: u32, right: u32 = 0, bottom: u32 = 0 } = .{ .left = width, .top = height };
        for (0..height) |y| for (four[y * width ..][0..width], 0..) |p, x| if (p[3] != 0) {
            used = .{ .left = @min(used.left, @as(u32, @intCast(x))), .top = @min(used.top, @as(u32, @intCast(y))), .right = @max(used.right, @as(u32, @intCast(x + 1))), .bottom = @intCast(y + 1) };
        };
        if (used.right == 0) return true;
        const own_width = used.right - used.left;
        const own_height = used.bottom - used.top;
        for (0..own_height) |y| std.mem.copyForwards([4]u8, four[y * own_width ..][0..own_width], four[(y + used.top) * width + used.left ..][0..own_width]);
        const ref = try pictures.addPixels(doc, pixels[0 .. @as(usize, own_width) * own_height * 4], own_width, own_height, true);
        try doc.setState(player.content, 1, by, null);
        const left = box.left + @as(f64, @floatFromInt(used.left)) / scale;
        const bottom = box.top + @as(f64, @floatFromInt(used.bottom)) / scale;
        try pictures.Pictures.put(player, ref, .{ .a = @as(f64, @floatFromInt(own_width)) / scale, .d = -@as(f64, @floatFromInt(own_height)) / scale, .e = left, .f = bottom });
        return true;
    }
};
