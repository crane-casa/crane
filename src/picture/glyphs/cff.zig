//! Outlines of PostScript: `CFF ` and `CFF2` (Adobe's Technical Notes 5176 and 5177, and OpenType 1.9.1's "CFF2" with "CFF2 CharString Overview"). A letter is a program: it
//! pushes numbers and says what to draw of them, by steps from where it is. Parts that letters share are programs too, called by number.

const std = @import("std");
const bytes = @import("bytes.zig");
const outlines = @import("outline.zig");
const variations = @import("variations.zig");
const Allocator = std.mem.Allocator;
const Point = @import("display_list").Point;
const Error = bytes.Error || Allocator.Error;
const Cursor = bytes.Cursor;

pub const Table = struct {
    data: []const u8,
    is_second: bool,
    letters: Index,
    global: Index,
    /// What the letters of a font for ideographs are drawn with is one of several, which `select` says of each; of any other font it is the one in `own`.
    parts: Index = .{},
    select: []const u8 = &.{},
    own: Private = .{},
    /// Which names the letters have, for one that is made of two by their names.
    names: usize = 0,
    /// From the letters' numbers to units of the font, where they are others.
    matrix: ?[6]f32 = null,
    has_matrix: bool = false,
    store: ?variations.Store = null,

    const Private = struct { local: Index = .{}, region: usize = 0, matrix: ?[6]f32 = null };

    pub fn of(data: []const u8, units_per_em: f32, axes: usize) bytes.Error!Table {
        const is_second = try bytes.u8At(data, 0) == 2;
        const head = try bytes.u8At(data, 2);
        var top: []const u8 = undefined;
        var self: Table = .{ .data = data, .is_second = is_second, .letters = undefined, .global = undefined };
        if (is_second) {
            const size = try bytes.u16At(data, 3);
            top = try bytes.some(data, head, size);
            self.global = try .at(data, @as(usize, head) + size, true);
        } else {
            const names: Index = try .at(data, head, false);
            const tops: Index = try .at(data, names.end, false);
            const strings: Index = try .at(data, tops.end, false);
            self.global = try .at(data, strings.end, false);
            top = try tops.get(0);
        }
        var letters: ?usize = null;
        var parts: usize = 0;
        var select: usize = 0;
        var store: usize = 0;
        var private: [2]usize = .{ 0, 0 };
        var dict: Dict = .{ .c = .{ .data = top } };
        while (try dict.next()) |entry| switch (entry) {
            15 => self.names = try dict.place(0),
            17 => letters = try dict.place(0),
            18 => private = .{ try dict.place(0), try dict.place(1) },
            24 => store = try dict.place(0),
            escaped + 7 => {
                self.matrix = try dict.matrix(units_per_em);
                self.has_matrix = true;
            },
            escaped + 36 => parts = try dict.place(0),
            escaped + 37 => select = try dict.place(0),
            // The programs of Type 1, which no font of this format has.
            escaped + 6 => if (dict.last(0) == 1) return error.BadFont,
            else => {},
        };
        self.letters = try .at(data, letters orelse return error.BadFont, is_second);
        if (parts != 0) {
            self.parts = try .at(data, parts, is_second);
            if (select != 0) self.select = try bytes.from(data, select);
            if (self.parts.count == 1) self.own = try self.part(0, units_per_em);
        } else self.own = try self.privateAt(private[0], private[1]);
        // (Its first two bytes say how long it is.)
        if (is_second and store != 0 and axes != 0) self.store = variations.Store.of(data, store + 2, axes) catch null;
        return self;
    }

    fn part(self: *const Table, i: usize, units_per_em: f32) bytes.Error!Private {
        var dict: Dict = .{ .c = .{ .data = try self.parts.get(i) } };
        var its: Private = .{};
        var matrix: ?[6]f32 = null;
        while (try dict.next()) |entry| switch (entry) {
            18 => its = try self.privateAt(try dict.place(0), try dict.place(1)),
            // (Over the font's own one it counts by itself, and 0.001 is what the two together come to when it has none.)
            escaped + 7 => matrix = try dict.matrix(if (self.has_matrix) 1 else units_per_em),
            else => {},
        };
        its.matrix = matrix;
        return its;
    }

    fn privateAt(self: *const Table, size: usize, at: usize) bytes.Error!Private {
        if (size == 0) return .{};
        var its: Private = .{};
        var dict: Dict = .{ .c = .{ .data = try bytes.some(self.data, at, size) } };
        while (try dict.next()) |entry| switch (entry) {
            19 => its.local = try .at(self.data, at +| try dict.place(0), self.is_second),
            22 => its.region = try dict.place(0),
            else => {},
        };
        return its;
    }

    fn partOf(self: *const Table, glyph: u32) bytes.Error!usize {
        const data = self.select;
        switch (try bytes.u8At(data, 0)) {
            0 => return try bytes.u8At(data, 1 + @as(usize, glyph)),
            3, 4 => |format| {
                // Runs of letters: the first of each and its part.
                const is_long = format == 4;
                const size: usize = if (is_long) 6 else 3;
                const head: usize = if (is_long) 5 else 3;
                var least: usize = 0;
                var most: usize = if (is_long) try bytes.u32At(data, 1) else try bytes.u16At(data, 1);
                while (least + 1 < most) {
                    const middle = (least + most) / 2;
                    const first = if (is_long) try bytes.u32At(data, head + size * middle) else try bytes.u16At(data, head + size * middle);
                    if (first <= glyph) least = middle else most = middle;
                }
                const at = head + size * least + size / 2 + @intFromBool(!is_long);
                return if (is_long) try bytes.u16At(data, at) else try bytes.u8At(data, at);
            },
            else => return error.BadFont,
        }
    }

    /// Adds the letter to `out`, as it is at `place`.
    pub fn outline(self: *const Table, allocator: Allocator, glyph: u32, units_per_em: f32, place: *const variations.Place, placing: *const outlines.Placing, out: *outlines.Outline) Error!void {
        const its = if (self.parts.count > 1) try self.part(try self.partOf(glyph), units_per_em) else self.own;
        var program: Program = .{ .table = self, .its = &its, .place = place, .placing = placing, .allocator = allocator, .out = out };
        if (self.is_second) try program.turnTo(its.region);
        try program.letter(glyph);
    }

    /// The letter whose name has the number `name`.
    fn named(self: *const Table, name: u16) bytes.Error!u32 {
        // (Of the three lists that a number under 3 stands for, the first one has the names in their order, and the others no font of this format.)
        if (self.names < 3) return name;
        var c: Cursor = .{ .data = self.data, .at = self.names };
        const format = try c.next(u8);
        var glyph: u32 = 1;
        while (glyph < self.letters.count) {
            const first = try c.next(u16);
            const more: u32 = switch (format) {
                0 => 0,
                1 => try c.next(u8),
                2 => try c.next(u16),
                else => return error.BadFont,
            };
            if (name >= first and name - first <= more) return glyph + name - first;
            glyph += 1 + more;
        }
        return error.BadFont;
    }
};

/// Pieces of data one after the other.
const Index = struct {
    count: usize = 0,
    size: usize = 1,
    /// Where each begins, from the byte before the first one.
    places: []const u8 = &.{},
    data: []const u8 = &.{},
    end: usize = 0,

    fn at(data: []const u8, from: usize, is_second: bool) bytes.Error!Index {
        const count: usize = if (is_second) try bytes.u32At(data, from) else try bytes.u16At(data, from);
        const head: usize = if (is_second) 4 else 2;
        if (count == 0) return .{ .end = from + head };
        const size = try bytes.u8At(data, from + head);
        if (size < 1 or size > 4) return error.BadFont;
        var self: Index = .{ .count = count, .size = size, .places = try bytes.some(data, from + head + 1, (count + 1) * size) };
        const base = from + head + 1 + (count + 1) * size - 1;
        self.end = base + self.placeOf(count);
        self.data = try bytes.some(data, base, self.placeOf(count));
        return self;
    }

    fn placeOf(self: *const Index, i: usize) usize {
        var place: usize = 0;
        for (self.places[i * self.size ..][0..self.size]) |byte| place = place << 8 | byte;
        return place;
    }

    fn get(self: *const Index, i: usize) bytes.Error![]const u8 {
        if (i >= self.count) return error.BadFont;
        const first = self.placeOf(i);
        const last = self.placeOf(i + 1);
        if (first == 0 or last < first) return error.BadFont;
        return bytes.some(self.data, first, last - first);
    }
};

/// What the first byte 12 is before.
const escaped = 256;

/// Entries of a font's description: numbers, and then what they are.
const Dict = struct {
    c: Cursor,
    numbers: [64]f64 = undefined,
    count: usize = 0,

    /// The next entry, whose numbers are there until this is asked again.
    fn next(self: *Dict) bytes.Error!?u16 {
        self.count = 0;
        while (self.c.at < self.c.data.len) {
            const b = try self.c.next(u8);
            const number: f64 = switch (b) {
                12 => return escaped + @as(u16, try self.c.next(u8)),
                0...11, 13...22, 24 => return b,
                // (`blend`, in the second format: it changes no number that is asked for here.)
                23 => {
                    self.count = 0;
                    continue;
                },
                28 => @floatFromInt(try self.c.next(i16)),
                29 => @floatFromInt(try self.c.next(i32)),
                30 => try self.real(),
                32...254 => @floatFromInt(try small(&self.c, b)),
                else => return error.BadFont,
            };
            // (More than any entry has that is asked for: numbers for hints of many weights.)
            if (self.count < self.numbers.len) {
                self.numbers[self.count] = number;
                self.count += 1;
            }
        }
        return null;
    }

    fn real(self: *Dict) bytes.Error!f64 {
        var text: [40]u8 = undefined;
        var len: usize = 0;
        while (true) {
            const b = try self.c.next(u8);
            for ([_]u8{ b >> 4, b & 15 }) |half| {
                const part = switch (half) {
                    0...9 => "0123456789"[half..][0..1],
                    10 => ".",
                    11 => "E",
                    12 => "E-",
                    14 => "-",
                    15 => return std.fmt.parseFloat(f64, text[0..len]) catch error.BadFont,
                    else => return error.BadFont,
                };
                if (len + part.len > text.len) return error.BadFont;
                @memcpy(text[len..][0..part.len], part);
                len += part.len;
            }
        }
    }

    fn last(self: *const Dict, i: usize) f64 {
        return if (i < self.count) self.numbers[i] else 0;
    }

    fn place(self: *const Dict, i: usize) bytes.Error!usize {
        const number = self.last(i);
        return if (number >= 0 and number < 1 << 31) @intFromFloat(number) else error.BadFont;
    }

    /// Null for one that changes nothing.
    fn matrix(self: *const Dict, scale: f32) bytes.Error!?[6]f32 {
        if (self.count < 6) return null;
        var m: [6]f32 = undefined;
        var is_one = true;
        for (&m, self.numbers[0..6], [_]f64{ 1, 0, 0, 1, 0, 0 }) |*to, number, one| {
            const value = number * scale;
            if (!(@abs(value) < 1e6)) return error.BadFont;
            if (@abs(value - one) > 1e-4) is_one = false;
            to.* = @floatCast(value);
        }
        return if (is_one) null else m;
    }
};

/// A number of one byte or two, whose first is `b`, 32 to 254.
fn small(c: *Cursor, b: u8) bytes.Error!i32 {
    return switch (b) {
        32...246 => @as(i32, b) - 139,
        247...250 => (@as(i32, b) - 247) * 256 + try c.next(u8) + 108,
        else => -(@as(i32, b) - 251) * 256 - try c.next(u8) - 108,
    };
}

/// A letter that is being drawn.
const Program = struct {
    table: *const Table,
    its: *const Table.Private,
    place: *const variations.Place,
    placing: *const outlines.Placing,
    allocator: Allocator,
    out: *outlines.Outline,
    stack: [most_numbers]f32 = undefined,
    count: usize = 0,
    x: f32 = 0,
    y: f32 = 0,
    /// Something has been drawn since the last move.
    is_open: bool = false,
    /// The first operator may have the letter's width before its numbers.
    is_width_past: bool = false,
    hints: usize = 0,
    is_over: bool = false,
    steps: usize = 0,
    /// How much each region counts.
    shares: []const f32 = &.{},
    shares_room: [128]f32 = undefined,
    kept: [32]f32 = @splat(0),

    /// The second format's; the first one's is 48.
    const most_numbers = 513;
    const most_depth = 16;
    /// What a letter may take, whatever it says: operators and numbers. (The longest of Noto Sans CJK takes 3,000.)
    const most_steps = 1 << 18;

    fn letter(self: *Program, glyph: u32) Error!void {
        try self.run(try self.table.letters.get(glyph), 0);
        try self.close();
    }

    fn turnTo(self: *Program, region: usize) bytes.Error!void {
        const store = self.table.store orelse return;
        self.shares = try store.shares(self.place, region, &self.shares_room);
    }

    fn at(self: *const Program, x: f32, y: f32) Point {
        var to: Point = .{ .x = x, .y = y };
        for ([_]?[6]f32{ self.its.matrix, self.table.matrix }) |one| if (one) |m| {
            const p = to;
            to = .{ .x = m[0] * p.x + m[2] * p.y + m[4], .y = m[1] * p.x + m[3] * p.y + m[5] };
        };
        return self.placing.at(to.x, to.y);
    }

    fn close(self: *Program) Error!void {
        if (self.is_open) try self.out.add(self.allocator, .close, &.{});
        self.is_open = false;
    }

    fn move(self: *Program, x: f32, y: f32) Error!void {
        try self.close();
        self.x += x;
        self.y += y;
    }

    /// (A move with nothing after it is not told, and what is drawn before any begins at the origin.)
    fn begin(self: *Program) Error!void {
        if (self.is_open) return;
        try self.out.add(self.allocator, .move, &.{self.at(self.x, self.y)});
        self.is_open = true;
    }

    fn line(self: *Program, x: f32, y: f32) Error!void {
        try self.begin();
        self.x += x;
        self.y += y;
        try self.out.add(self.allocator, .line, &.{self.at(self.x, self.y)});
    }

    fn curve(self: *Program, steps: [6]f32) Error!void {
        try self.begin();
        var points: [3]Point = undefined;
        for (&points, 0..) |*p, i| {
            self.x += steps[2 * i];
            self.y += steps[2 * i + 1];
            p.* = self.at(self.x, self.y);
        }
        try self.out.add(self.allocator, .cubic, &points);
    }

    fn push(self: *Program, number: f32) bytes.Error!void {
        if (self.count == self.stack.len) return error.BadFont;
        self.stack[self.count] = number;
        self.count += 1;
    }

    fn pop(self: *Program) bytes.Error!f32 {
        if (self.count == 0) return error.BadFont;
        self.count -= 1;
        return self.stack[self.count];
    }

    /// `number` where it stands for how many or which: null for one that is none of `below`.
    fn whole(number: f32, below: usize) ?usize {
        return if (number >= 0 and number < @as(f32, @floatFromInt(below))) @intFromFloat(number) else null;
    }

    /// The operator's numbers, without a width in front of them. `wants`: how many it has itself, or that they are pairs.
    fn numbers(self: *Program, wants: union(enum) { count: usize, pairs }) []f32 {
        var all = self.stack[0..self.count];
        if (!self.is_width_past and !self.table.is_second) {
            const has_width = switch (wants) {
                .count => |count| all.len > count,
                .pairs => all.len % 2 != 0,
            };
            if (has_width) all = all[1..];
        }
        self.is_width_past = true;
        return all;
    }

    fn call(self: *Program, of: *const Index, depth: usize) Error!void {
        const bias: f32 = if (of.count < 1240) 107 else if (of.count < 33900) 1131 else 32768;
        const which = whole(try self.pop() + bias, of.count) orelse return error.BadFont;
        if (depth == most_depth) return error.BadFont;
        try self.run(try of.get(which), depth + 1);
    }

    fn run(self: *Program, data: []const u8, depth: usize) Error!void {
        var c: Cursor = .{ .data = data };
        while (c.at < data.len and !self.is_over) {
            self.steps += 1;
            if (self.steps > most_steps) return error.BadFont;
            const b = try c.next(u8);
            switch (b) {
                28 => try self.push(@floatFromInt(try c.next(i16))),
                32...254 => try self.push(@floatFromInt(try small(&c, b))),
                255 => try self.push(@as(f32, @floatFromInt(try c.next(i32))) / 65536),
                10 => try self.call(&self.its.local, depth),
                29 => try self.call(&self.table.global, depth),
                11 => return,
                16 => try self.blend(),
                15 => {
                    self.is_width_past = true;
                    try self.turnTo(whole(try self.pop(), 1 << 16) orelse return error.BadFont);
                },
                12 => try self.escape(try c.next(u8)),
                else => {
                    try self.draw(b, &c);
                    self.count = 0;
                },
            }
        }
    }

    /// Numbers that change with the place: each is behind it what each region adds to it.
    fn blend(self: *Program) Error!void {
        const count = whole(try self.pop(), most_numbers + 1) orelse return error.BadFont;
        const each = self.shares.len;
        if (count * (each + 1) > self.count) return error.BadFont;
        self.steps += count * each;
        const all = self.stack[self.count - count * (each + 1) .. self.count];
        for (all[0..count], 0..) |*number, i| for (self.shares, all[count + i * each ..][0..each]) |part, more| {
            number.* += part * more;
        };
        self.count -= count * each;
    }

    fn draw(self: *Program, operator: u8, c: *Cursor) Error!void {
        switch (operator) {
            // Stems, for hints, which are counted alone.
            1, 3, 18, 23 => self.hints += self.numbers(.pairs).len / 2,
            19, 20 => {
                self.hints += self.numbers(.pairs).len / 2;
                try c.skip((self.hints + 7) / 8);
            },
            21 => {
                const n = self.numbers(.{ .count = 2 });
                if (n.len < 2) return error.BadFont;
                try self.move(n[0], n[1]);
            },
            22, 4 => {
                const n = self.numbers(.{ .count = 1 });
                if (n.len < 1) return error.BadFont;
                if (operator == 22) try self.move(n[0], 0) else try self.move(0, n[0]);
            },
            14 => {
                const n = self.numbers(.{ .count = if (self.count >= 4) 4 else 0 });
                self.is_over = true;
                if (n.len >= 4) return self.accented(n[0], n[1], n[2], n[3]);
            },
            5 => {
                const n = self.stack[0..self.count];
                for (0..n.len / 2) |i| try self.line(n[2 * i], n[2 * i + 1]);
            },
            6, 7 => for (self.stack[0..self.count], 0..) |by, i| {
                if ((i % 2 == 0) == (operator == 6)) try self.line(by, 0) else try self.line(0, by);
            },
            8, 24, 25 => {
                var n = self.stack[0..self.count];
                // Curves, and a line behind them; or lines, and a curve.
                if (operator == 25) while (n.len >= 8) : (n = n[2..]) try self.line(n[0], n[1]);
                while (n.len >= 6) : (n = n[6..]) try self.curve(n[0..6].*);
                if (operator == 24 and n.len >= 2) try self.line(n[0], n[1]);
            },
            26, 27 => {
                var n = self.stack[0..self.count];
                var aside: f32 = 0;
                if (n.len % 4 != 0 and n.len != 0) {
                    aside = n[0];
                    n = n[1..];
                }
                while (n.len >= 4) : (n = n[4..]) {
                    try self.curve(if (operator == 26) .{ aside, n[0], n[1], n[2], 0, n[3] } else .{ n[0], aside, n[1], n[2], n[3], 0 });
                    aside = 0;
                }
            },
            30, 31 => {
                var n = self.stack[0..self.count];
                var is_across = operator == 31;
                while (n.len >= 4) : (n = n[4..]) {
                    const last = if (n.len == 5) n[4] else 0;
                    try self.curve(if (is_across) .{ n[0], 0, n[1], n[2], last, n[3] } else .{ 0, n[0], n[1], n[2], n[3], last });
                    is_across = !is_across;
                }
            },
            // (What no version has said anything about.)
            else => {},
        }
    }

    /// A letter with an accent, each by its number in Adobe's standard encoding: what is left of Type 1.
    fn accented(self: *Program, x: f32, y: f32, letter_code: f32, accent_code: f32) Error!void {
        if (self.table.is_second or self.steps > most_steps / 2) return error.BadFont;
        for ([_]f32{ letter_code, accent_code }, [_][2]f32{ .{ 0, 0 }, .{ x, y } }) |code, from| {
            const glyph = try self.table.named(standard[whole(code, 256) orelse return error.BadFont]);
            try self.close();
            self.count = 0;
            self.hints = 0;
            self.is_width_past = false;
            self.is_over = false;
            self.x = from[0];
            self.y = from[1];
            // (Twice as many steps as there may be for one of these: neither can be made of two itself.)
            self.steps = @max(self.steps, most_steps / 2 + 1);
            try self.run(try self.table.letters.get(glyph), 0);
        }
        self.is_over = true;
    }

    fn escape(self: *Program, operator: u8) Error!void {
        switch (operator) {
            34...37 => {
                const n = self.stack[0..self.count];
                const steps: [12]f32 = switch (operator) {
                    34 => if (n.len < 7) return error.BadFont else .{ n[0], 0, n[1], n[2], n[3], 0, n[4], 0, n[5], -n[2], n[6], 0 },
                    35 => if (n.len < 12) return error.BadFont else n[0..12].*,
                    36 => if (n.len < 9) return error.BadFont else .{ n[0], n[1], n[2], n[3], n[4], 0, n[5], 0, n[6], n[7], n[8], -(n[1] + n[3] + n[7]) },
                    else => flex: {
                        if (n.len < 11) return error.BadFont;
                        const x = n[0] + n[2] + n[4] + n[6] + n[8];
                        const y = n[1] + n[3] + n[5] + n[7] + n[9];
                        break :flex n[0..10].* ++ @as([2]f32, if (@abs(x) > @abs(y)) .{ n[10], -y } else .{ -x, n[10] });
                    },
                };
                try self.curve(steps[0..6].*);
                try self.curve(steps[6..12].*);
                self.count = 0;
            },
            3, 4, 10, 11, 12, 15, 24 => {
                const b = try self.pop();
                const a = try self.pop();
                try self.push(switch (operator) {
                    3 => @floatFromInt(@intFromBool(a != 0 and b != 0)),
                    4 => @floatFromInt(@intFromBool(a != 0 or b != 0)),
                    10 => a + b,
                    11 => a - b,
                    12 => if (b == 0) return error.BadFont else a / b,
                    15 => @floatFromInt(@intFromBool(a == b)),
                    else => a * b,
                });
            },
            5, 9, 14, 26 => {
                const a = try self.pop();
                try self.push(switch (operator) {
                    5 => @floatFromInt(@intFromBool(a == 0)),
                    9 => @abs(a),
                    14 => -a,
                    else => @sqrt(@max(a, 0)),
                });
            },
            18 => _ = try self.pop(),
            20 => {
                const i = whole(try self.pop(), self.kept.len) orelse return error.BadFont;
                self.kept[i] = try self.pop();
            },
            21 => try self.push(self.kept[whole(try self.pop(), self.kept.len) orelse return error.BadFont]),
            22 => {
                const most = try self.pop();
                const least = try self.pop();
                const other = try self.pop();
                const one = try self.pop();
                try self.push(if (least <= most) one else other);
            },
            // (Any number over 0 and up to 1, and the same letter each time.)
            23 => try self.push(0.5),
            27 => {
                const a = try self.pop();
                try self.push(a);
                try self.push(a);
            },
            28 => {
                const b = try self.pop();
                const a = try self.pop();
                try self.push(b);
                try self.push(a);
            },
            29 => {
                const i = whole(@max(try self.pop(), 0), self.count) orelse return error.BadFont;
                try self.push(self.stack[self.count - 1 - i]);
            },
            30 => {
                const by = try self.pop();
                const count = whole(try self.pop(), self.count + 1) orelse return error.BadFont;
                if (count == 0 or !(@abs(by) < 1e6)) return;
                self.steps += count;
                std.mem.rotate(f32, self.stack[self.count - count .. self.count], @intFromFloat(@mod(-by, @as(f32, @floatFromInt(count)))));
            },
            else => self.count = 0,
        }
    }
};

/// The names, by their numbers in CFF, of Adobe's standard encoding (Technical Note 5176, appendix B).
const standard: [256]u16 = names: {
    var all: [256]u16 = @splat(0);
    // The first code of a run, the last, and the name of the first.
    for ([_][3]u16{
        .{ 32, 126, 1 },    .{ 161, 175, 96 },  .{ 177, 180, 111 }, .{ 182, 189, 115 }, .{ 191, 191, 123 }, .{ 193, 200, 124 }, .{ 202, 203, 132 }, .{ 205, 208, 134 },
        .{ 225, 225, 138 }, .{ 227, 227, 139 }, .{ 232, 235, 140 }, .{ 241, 241, 144 }, .{ 245, 245, 145 }, .{ 248, 251, 146 },
    }) |run| for (run[0]..run[1] + 1, run[2]..) |code, name| {
        all[code] = name;
    };
    break :names all;
};
