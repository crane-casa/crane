//! How far what a list draws reaches. A document is cut from one list for all of its pages, and what is on the others is passed over for each: a row of commands at a time.

const std = @import("std");
const dl = @import("display_list");
const shapes = @import("shapes.zig");
const documents = @import("document.zig");
const Error = @import("file.zig").Error;

/// Where something is, in the numbers of the commands around it: nothing of it is outside.
pub const Reach = struct {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,

    const inf = std.math.inf(f32);
    pub const nowhere: Reach = .{ .left = inf, .top = inf, .right = -inf, .bottom = -inf };
    /// Nobody knows.
    pub const anywhere: Reach = .{ .left = -inf, .top = -inf, .right = inf, .bottom = inf };

    pub fn around(rect: dl.Rect, more: f32) Reach {
        return .{ .left = rect.x - more, .top = rect.y - more, .right = rect.x + rect.width + more, .bottom = rect.y + rect.height + more };
    }

    fn isNowhere(self: *const Reach) bool {
        return !(self.left <= self.right and self.top <= self.bottom);
    }

    fn within(self: Reach, other: Reach) Reach {
        const out: Reach = .{ .left = @max(self.left, other.left), .top = @max(self.top, other.top), .right = @min(self.right, other.right), .bottom = @min(self.bottom, other.bottom) };
        return if (out.isNowhere()) .nowhere else out;
    }

    /// So much farther on each side.
    fn wider(self: Reach, across: f32, down: f32) Reach {
        return if (self.isNowhere()) self else .{ .left = self.left - across, .top = self.top - down, .right = self.right + across, .bottom = self.bottom + down };
    }

    fn moved(self: Reach, right: f32, down: f32) Reach {
        return .{ .left = self.left + right, .top = self.top + down, .right = self.right + right, .bottom = self.bottom + down };
    }

    /// Where it is for who sees it through `m`, row by row for x, y and what divides them. Anywhere, where a part of it is behind who looks.
    fn through(self: Reach, m: *const [9]f32) Reach {
        if (self.isNowhere()) return self;
        var out: Reach = .nowhere;
        for ([_]f32{ self.left, self.right }) |x| for ([_]f32{ self.top, self.bottom }) |y| {
            const depth = m[6] * x + m[7] * y + m[8];
            const at = [2]f32{ (m[0] * x + m[1] * y + m[2]) / depth, (m[3] * x + m[4] * y + m[5]) / depth };
            if (!(depth > 1e-3 and @abs(at[0]) < inf and @abs(at[1]) < inf)) return .anywhere;
            out.take(.{ .left = at[0], .top = at[1], .right = at[0], .bottom = at[1] });
        };
        return out;
    }

    pub fn take(self: *Reach, other: Reach) void {
        self.* = .{ .left = @min(self.left, other.left), .top = @min(self.top, other.top), .right = @max(self.right, other.right), .bottom = @max(self.bottom, other.bottom) };
    }

    /// Whether `other` goes over it. (A letter may go a hair into the room of the next one.)
    pub fn isUnder(self: *const Reach, other: *const Reach) bool {
        return @min(self.right, other.right) - @max(self.left, other.left) > 2 and self.top < other.bottom and other.top < self.bottom;
    }

    /// Whether nothing of it is in `seen`, as `matrix` has it. `more` is how far it may be moved on its way to whole pixels.
    pub fn isBeside(self: *const Reach, matrix: shapes.Matrix, seen: shapes.Box, more: f64) bool {
        if (self.left > self.right) return true;
        // (A number that is none is anywhere too.)
        if (!(self.top > -inf and self.bottom < inf and self.left > -inf and self.right < inf)) return false;
        return !shapes.Box.around(matrix, .of(self.left, self.top, self.right - self.left, self.bottom - self.top)).larger(more).meets(seen);
    }
};

/// Those of all commands of a list. One that holds others until its `pop` goes as far as any of these is seen: a box that is broken over the sheets has a group, a clip or a mask for each piece, and the
/// others' are passed over with all that is in them.
pub const Reaches = struct {
    each: []const Reach,
    /// Of each `row` of them together: anywhere, where something begins in it or ends that others are in.
    rows: []const Reach,

    pub const row = 64;

    pub fn of(allocator: std.mem.Allocator, doc: *documents.Document, list: *const dl.List) Error!Reaches {
        const commands = list.tables.commands;
        const each = try allocator.alloc(Reach, commands.len);
        const rows = try allocator.alloc(Reach, (commands.len + row - 1) / row);
        @memset(rows, .nowhere);
        // Those that hold what comes, and how far that reaches in their own numbers.
        const Open = struct { at: usize, inner: Reach = .nowhere };
        var open: std.ArrayList(Open) = .empty;
        defer open.deinit(allocator);
        for (commands, each, 0..) |command, *to, i| {
            to.* = try one(doc, list, command);
            rows[i / row].take(if (command.op.holds() or command.op == .pop) .anywhere else to.*);
            if (command.op.holds()) {
                try open.append(allocator, .{ .at = i });
            } else if (command.op != .pop) {
                if (open.items.len != 0) open.items[open.items.len - 1].inner.take(to.*);
            } else if (open.pop()) |last| {
                const own, const seen = heldBy(list, commands[last.at], each[last.at], last.inner);
                each[last.at] = own;
                if (open.items.len != 0) open.items[open.items.len - 1].inner.take(seen);
            }
        }
        return .{ .each = each, .rows = rows };
    }

    /// Of a command that holds others, which reach as far as `inner`: where it changes anything, and where there is something because of it. `own` is what is known of the command itself.
    fn heldBy(list: *const dl.List, command: dl.Command, own: Reach, inner: Reach) [2]Reach {
        const out: Reach = switch (list.item(command)) {
            .transform => |m| inner.through(&.{ m.a, m.c, m.e, m.b, m.d, m.f, 0, 0, 1 }),
            .projection => |p| inner.through(&p.m),
            .clip_rect, .clip_path => inner.within(own),
            .layer => |layer| {
                var is = inner.within(.around(layer.bounds, 1));
                for (dl.some(list.tables.filters, layer.filters)) |*filter| {
                    const n = &filter.numbers;
                    switch (filter.kind) {
                        // (Three times its deviation is as far as a blur of three boxes goes, and two pixels more what whole ones make of that.)
                        .blur => is = is.wider(3 * n[0] + 2, 3 * n[1] + 2),
                        .drop_shadow => is.take(is.moved(n[0], n[1]).wider(3 * n[2] + 2, 3 * n[2] + 2)),
                        .color_matrix => if (n[19] > 0) {
                            is = .anywhere;
                        },
                        // Steps make something of nothing, but not outside of what there is of them.
                        .steps => is = .around(.of(n[0], n[1], n[2], n[3]), 1),
                        else => is = .anywhere,
                    }
                }
                if (layer.backdrop_filters.len != 0) is.take(.around(layer.behind.rect, 1));
                return switch (layer.mode) {
                    // What these leave of what is there is no more than that was.
                    .clear, .destination_in => .{ .anywhere, .nowhere },
                    .copy, .source_in, .source_out, .destination_atop => .{ .anywhere, is },
                    else => .{ is, is },
                };
            },
            else => own,
        };
        return .{ out, out };
    }

    fn one(doc: *documents.Document, list: *const dl.List, command: dl.Command) Error!Reach {
        return switch (list.item(command)) {
            .fill_rect => |fill| .around(fill.rect, 0),
            .fill_round_rect => |fill| .around(fill.shape.rect, 0),
            .fill_ring => |ring| .around(ring.outer.rect, 0),
            .fill_path => |fill| ofPath(list, fill.path, 0),
            // (A corner of 45 degrees goes as far as the square root of 2, and a pointed one as its limit says.)
            .stroke_path => |stroke| ofPath(list, stroke.path, stroke.width / 2 * @max(std.math.sqrt2, if (stroke.join == .miter) stroke.miter_limit else 1) * std.math.sqrt2),
            .image => |image| .around(image.target, 0),
            .glyphs => |glyphs| doc.fonts.reachOf(list, glyphs),
            .link => |link| .around(link.rect, 0),
            .frame => |frame| .around(frame.rect, 0),
            .shadow => |shadow| of: {
                var out: Reach = .around(shadow.shape.rect, 3 * @max(0, shadow.sigma));
                out.take(.around(shadow.box.rect, 0));
                break :of out;
            },
            .clip_rect => |clip| .around(clip.shape.rect, 0),
            .clip_path => |clip| ofPath(list, clip.path, 0),
            .transform, .projection, .layer, .pop => .anywhere,
        };
    }

    fn ofPath(list: *const dl.List, index: u32, more: f32) Reach {
        var out: Reach = .nowhere;
        for (dl.some(list.tables.points, list.tables.paths[index].points)) |p| out.take(.{ .left = p.x - more, .top = p.y - more, .right = p.x + more, .bottom = p.y + more });
        return out;
    }
};
