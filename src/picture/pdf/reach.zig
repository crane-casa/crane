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

    pub fn take(self: *Reach, other: Reach) void {
        self.* = .{ .left = @min(self.left, other.left), .top = @min(self.top, other.top), .right = @max(self.right, other.right), .bottom = @max(self.bottom, other.bottom) };
    }

    /// Whether nothing of it is in `seen`, as `matrix` has it. `more` is how far it may be moved on its way to whole pixels.
    pub fn isBeside(self: *const Reach, matrix: shapes.Matrix, seen: shapes.Box, more: f64) bool {
        if (self.left > self.right) return true;
        // (A number that is none is anywhere too.)
        if (!(self.top > -inf and self.bottom < inf and self.left > -inf and self.right < inf)) return false;
        return !shapes.Box.around(matrix, .of(self.left, self.top, self.right - self.left, self.bottom - self.top)).larger(more).meets(seen);
    }
};

/// Those of all commands of a list. One that holds others until its `pop` goes as far as any of these is seen.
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
        for (commands, each, 0..) |command, *to, i| {
            to.* = try one(doc, list, command);
            rows[i / row].take(if (command.op.holds() or command.op == .pop) .anywhere else to.*);
        }
        return .{ .each = each, .rows = rows };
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
