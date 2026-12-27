//! The Unicode Bidirectional Algorithm (UAX #9, Unicode 18.0.0): the level of each character of a paragraph - an even one runs from left to right, an odd
//! one from right to left - and the order in which what has those levels stands on a line. line_order.zig puts a line's boxes in it.
//!
//! The rules are the annex's, one after the other as it has them, for a paragraph is short and few pages have one that comes here. What it removes (X9)
//! stays, with the level of what is before it (5.2 "Retaining BNs and Explicit Formatting Characters").

const std = @import("std");
const sorting = @import("sorting");
const classes = @import("bidi_classes.zig");

const Allocator = std.mem.Allocator;

pub const Class = classes.Class;
pub const Level = u8;

/// The deepest level that an embedding has (BD2).
const max_depth = 125;

/// What stands in a paragraph: a character, or what stands for one - a control that the markup makes, a picture - with no `cp`.
pub const Character = packed struct(u32) {
    cp: u21 = 0,
    class: Class,
    _: u6 = 0,

    pub fn of(cp: u21) Character {
        return .{ .cp = cp, .class = classes.of(cp) };
    }
};

/// Whether a line with `cp` on it may be in another order than its text: the letter runs from right to left, or is a control that has others do so.
pub fn turns(cp: u21) bool {
    // Hebrew, Arabic and what is beside them, the controls, the letters' forms, and the scripts of old.
    const near = (cp >= 0x590 and cp < 0x900) or (cp >= 0x200F and cp < 0x2070) or (cp >= 0xFB1D and cp < 0x10000) or cp >= 0x10800;
    if (!near) return false;
    return switch (classes.of(cp)) {
        .r, .al, .an, .rle, .rlo, .rli => true,
        else => false,
    };
}

/// The paragraph's level by its first strong character, but for those in an isolate (P2, P3); null where it has none.
pub fn firstStrong(text: []const Character) ?Level {
    var isolates: usize = 0;
    for (text) |character| switch (character.class) {
        .lri, .rli, .fsi => isolates += 1,
        .pdi => isolates -|= 1,
        .l, .r, .al => if (isolates == 0) return @intFromBool(character.class != .l),
        else => {},
    };
    return null;
}

const none = std.math.maxInt(u32);

/// The level of each character of the paragraph `text`, whose own is `base`: what the lines of it are ordered by, but for the spaces that end each (`isTrailing`).
/// What it allocates in `scratch` is garbage then.
pub fn resolve(scratch: Allocator, text: []const Character, base: Level, levels: []Level) Allocator.Error!void {
    if (text.len == 0) return;
    const types = try scratch.alloc(Class, text.len);
    for (types, text) |*class, character| class.* = character.class;
    const matches = try scratch.alloc(u32, text.len);
    try matchIsolates(scratch, text, matches, levels);
    explicitLevels(text, base, types, levels);
    try resolveRuns(scratch, text, base, matches, types, levels);
    var before = base;
    for (types, levels) |class, *level| {
        if (class == .bn) level.* = before else before = level.*;
    }
    // L1, but for the end of a line: a tab has the paragraph's level, and the spaces before it.
    var i = text.len;
    var trailing = false;
    while (i > 0) {
        i -= 1;
        trailing = switch (text[i].class) {
            .s, .b => true,
            else => |class| trailing and isTrailing(class),
        };
        if (trailing) levels[i] = base;
    }
}

/// Whether a character of `class` that ends a line has the level of the paragraph there (L1), with all of those before it.
pub fn isTrailing(class: Class) bool {
    return switch (class) {
        .ws, .lri, .rli, .fsi, .pdi, .bn, .lre, .rle, .lro, .rlo, .pdf => true,
        else => false,
    };
}

fn isInitiator(class: Class) bool {
    return class == .lri or class == .rli or class == .fsi;
}

/// BD9: `matches` has for an isolate initiator where its PDI is, for a PDI its initiator, and `none` else. `levels` has 1 for each FSI that is an RLI: whose
/// first strong character, by P2 and P3, runs from right to left (X5c).
fn matchIsolates(scratch: Allocator, text: []const Character, matches: []u32, levels: []Level) Allocator.Error!void {
    const Open = struct { at: u32, decided: bool = false };
    var open: std.ArrayList(Open) = .empty;
    @memset(matches, none);
    for (text, levels, 0..) |character, *level, i| {
        level.* = 0;
        switch (character.class) {
            .lri, .rli, .fsi => try open.append(scratch, .{ .at = @intCast(i) }),
            .pdi => if (open.pop()) |initiator| {
                matches[initiator.at] = @intCast(i);
                matches[i] = initiator.at;
            },
            .l, .r, .al => if (open.items.len != 0) {
                const last = &open.items[open.items.len - 1];
                if (last.decided) continue;
                last.decided = true;
                levels[last.at] = @intFromBool(character.class != .l);
            },
            else => {},
        }
    }
}

/// X1 to X8, and X9: what is removed is `.bn` in `types`.
fn explicitLevels(text: []const Character, base: Level, types: []Class, levels: []Level) void {
    const Status = struct { level: Level, override: ?Class = null, isolate: bool = false };
    var stack: [max_depth + 2]Status = undefined;
    stack[0] = .{ .level = base };
    var depth: usize = 1;
    var overflow_isolates: usize = 0;
    var overflow_embeddings: usize = 0;
    var valid_isolates: usize = 0;
    for (text, types, levels) |character, *class, *level| {
        const last = stack[depth - 1];
        switch (character.class) {
            .rle, .lre, .rlo, .lro => |initiator| {
                class.* = .bn;
                level.* = last.level;
                const rtl = initiator == .rle or initiator == .rlo;
                const deeper = nextLevel(last.level, rtl);
                if (deeper <= max_depth and overflow_isolates == 0 and overflow_embeddings == 0) {
                    stack[depth] = .{ .level = deeper, .override = switch (initiator) {
                        .rlo => .r,
                        .lro => .l,
                        else => null,
                    } };
                    depth += 1;
                } else if (overflow_isolates == 0) overflow_embeddings += 1;
            },
            .rli, .lri, .fsi => |initiator| {
                const rtl = initiator == .rli or (initiator == .fsi and level.* == 1);
                level.* = last.level;
                if (last.override) |override| class.* = override;
                const deeper = nextLevel(last.level, rtl);
                if (deeper <= max_depth and overflow_isolates == 0 and overflow_embeddings == 0) {
                    valid_isolates += 1;
                    stack[depth] = .{ .level = deeper, .isolate = true };
                    depth += 1;
                } else overflow_isolates += 1;
            },
            .pdi => {
                if (overflow_isolates > 0) {
                    overflow_isolates -= 1;
                } else if (valid_isolates > 0) {
                    overflow_embeddings = 0;
                    while (!stack[depth - 1].isolate) depth -= 1;
                    depth -= 1;
                    valid_isolates -= 1;
                }
                level.* = stack[depth - 1].level;
                if (stack[depth - 1].override) |override| class.* = override;
            },
            .pdf => {
                class.* = .bn;
                level.* = last.level;
                if (overflow_isolates > 0) continue;
                if (overflow_embeddings > 0) {
                    overflow_embeddings -= 1;
                } else if (!last.isolate and depth >= 2) depth -= 1;
            },
            .b => level.* = base,
            .bn => level.* = last.level,
            else => {
                level.* = last.level;
                if (last.override) |override| class.* = override;
            },
        }
    }
}

/// "The least odd embedding level greater than" `level`, or the least even one.
fn nextLevel(level: Level, rtl: bool) Level {
    return if (rtl) (level + 1) | 1 else (level + 2) & ~@as(Level, 1);
}

/// A level run (BD7): from its first character to its last one, neither of them removed.
const Run = struct { first: u32, last: u32, level: Level };

/// X10: the isolating run sequences (BD13), each resolved by itself.
fn resolveRuns(scratch: Allocator, text: []const Character, base: Level, matches: []u32, types: []Class, levels: []Level) Allocator.Error!void {
    var runs: std.ArrayList(Run) = .empty;
    for (types, levels, 0..) |class, level, i| {
        if (class == .bn) continue;
        if (runs.items.len != 0 and runs.items[runs.items.len - 1].level == level) {
            runs.items[runs.items.len - 1].last = @intCast(i);
        } else try runs.append(scratch, .{ .first = @intCast(i), .last = @intCast(i), .level = level });
    }
    // One that begins with the PDI of an isolate goes on with the sequence that its initiator ends a run of: a PDI's match is from here on its run.
    for (runs.items, 0..) |run, r| {
        if (text[run.first].class == .pdi and matches[run.first] != none) matches[run.first] = @intCast(r);
    }
    var sequence: std.ArrayList(u32) = .empty;
    for (runs.items, 0..) |begin, r| {
        if (text[begin.first].class == .pdi and matches[begin.first] != none) continue;
        sequence.clearRetainingCapacity();
        var at = r;
        const ends_open = while (true) {
            const run = runs.items[at];
            for (types[run.first .. run.last + 1], run.first..) |class, i| {
                if (class != .bn) try sequence.append(scratch, @intCast(i));
            }
            if (!isInitiator(text[run.last].class)) break false;
            if (matches[run.last] == none) break true;
            at = matches[matches[run.last]];
        };
        const before = if (r == 0) base else runs.items[r - 1].level;
        const after = if (ends_open or at + 1 == runs.items.len) base else runs.items[at + 1].level;
        const context: Sequence = .{
            .text = text,
            .types = types,
            .items = sequence.items,
            .level = begin.level,
            .sos = directionOf(@max(begin.level, before)),
            .eos = directionOf(@max(begin.level, after)),
        };
        context.resolveWeak();
        try context.resolveBrackets(scratch);
        context.resolveNeutral();
        for (sequence.items) |i| levels[i] += switch (types[i]) {
            // I1, I2.
            .l => begin.level & 1,
            .r => 1 - (begin.level & 1),
            .en, .an => 2 - (begin.level & 1),
            else => 0,
        };
    }
}

fn directionOf(level: Level) Class {
    return if (level & 1 == 1) .r else .l;
}

const Sequence = struct {
    text: []const Character,
    types: []Class,
    /// Its characters.
    items: []const u32,
    level: Level,
    sos: Class,
    eos: Class,

    fn at(self: *const Sequence, place: usize) *Class {
        return &self.types[self.items[place]];
    }

    /// W1 to W7.
    fn resolveWeak(self: *const Sequence) void {
        const count = self.items.len;
        var before = self.sos;
        for (0..count) |i| {
            const class = self.at(i);
            if (class.* == .nsm) class.* = if (isInitiator(before) or before == .pdi) .on else before;
            before = class.*;
        }
        var strong = self.sos;
        for (0..count) |i| switch (self.at(i).*) {
            .l, .r, .al => |class| strong = class,
            .en => if (strong == .al) {
                self.at(i).* = .an;
            },
            else => {},
        };
        for (0..count) |i| if (self.at(i).* == .al) {
            self.at(i).* = .r;
        };
        for (1..@max(count, 2) - 1) |i| {
            const class = self.at(i).*;
            if (class != .es and class != .cs) continue;
            const number = self.at(i - 1).*;
            if (self.at(i + 1).* == number and (number == .en or (number == .an and class == .cs))) self.at(i).* = number;
        }
        var i: usize = 0;
        while (i < count) {
            var end = i;
            while (end < count and self.at(end).* == .et) end += 1;
            if (end == i) {
                i += 1;
                continue;
            }
            if ((i > 0 and self.at(i - 1).* == .en) or (end < count and self.at(end).* == .en)) for (i..end) |k| {
                self.at(k).* = .en;
            };
            i = end;
        }
        strong = self.sos;
        for (0..count) |k| switch (self.at(k).*) {
            .es, .et, .cs => self.at(k).* = .on,
            .l, .r => |class| strong = class,
            .en => if (strong == .l) {
                self.at(k).* = .l;
            },
            else => {},
        };
    }

    const Pair = struct { open: u32, close: u32 };

    /// N0, of the pairs that BD16 finds.
    fn resolveBrackets(self: *const Sequence, scratch: Allocator) Allocator.Error!void {
        var open: [63]struct { closer: u21, place: u32 } = undefined;
        var depth: usize = 0;
        var pairs: std.ArrayList(Pair) = .empty;
        for (self.items, 0..) |item, place| {
            if (self.types[item] != .on or self.text[item].cp == 0) continue;
            const bracket = classes.bracketOf(self.text[item].cp) orelse continue;
            if (bracket.opens) {
                if (depth == open.len) return;
                open[depth] = .{ .closer = canonical(bracket.pair), .place = @intCast(place) };
                depth += 1;
                continue;
            }
            var below = depth;
            while (below > 0) {
                below -= 1;
                if (open[below].closer != canonical(bracket.cp)) continue;
                try pairs.append(scratch, .{ .open = open[below].place, .close = @intCast(place) });
                depth = below;
                break;
            }
        }
        if (pairs.items.len == 0) return;
        sorting.unstable(Pair, pairs.items, {}, struct {
            fn lessThan(_: void, a: Pair, b: Pair) bool {
                return a.open < b.open;
            }
        }.lessThan);
        const embedding = directionOf(self.level);
        for (pairs.items) |pair| {
            var found: ?Class = null;
            for (pair.open + 1..pair.close) |place| {
                const strong = asStrong(self.at(place).*) orelse continue;
                found = strong;
                if (strong == embedding) break;
            }
            // d: there is no strong type in it.
            const inside = found orelse continue;
            // b, or c: by what is before it, where that has the other direction too.
            const direction = if (inside == embedding) embedding else before: {
                var place: usize = pair.open;
                while (place > 0) {
                    place -= 1;
                    if (asStrong(self.at(place).*)) |strong| break :before strong;
                }
                break :before self.sos;
            };
            for ([_]u32{ pair.open, pair.close }) |bracket| {
                self.at(bracket).* = direction;
                // What was a mark on it goes with it.
                for (bracket + 1..self.items.len) |place| {
                    if (self.text[self.items[place]].class != .nsm) break;
                    self.at(place).* = direction;
                }
            }
        }
    }

    /// N1, N2.
    fn resolveNeutral(self: *const Sequence) void {
        const count = self.items.len;
        var before = self.sos;
        var i: usize = 0;
        while (i < count) {
            if (asStrong(self.at(i).*)) |strong| {
                before = strong;
                i += 1;
                continue;
            }
            var end = i;
            const after = while (end < count) : (end += 1) {
                if (asStrong(self.at(end).*)) |strong| break strong;
            } else self.eos;
            const direction = if (before == after) before else directionOf(self.level);
            for (i..end) |place| self.at(place).* = direction;
            i = end;
        }
    }
};

/// What a type counts as beside neutral ones; null for one of those.
fn asStrong(class: Class) ?Class {
    return switch (class) {
        .l => .l,
        .r, .en, .an => .r,
        else => null,
    };
}

/// The two that are one another's canonical equivalents (BD16).
fn canonical(bracket: u21) u21 {
    return switch (bracket) {
        0x2329 => 0x3008,
        0x232A => 0x3009,
        else => bracket,
    };
}

/// L2: from the left, which of the things of `levels`, in the order of the text, is where.
pub fn reorder(levels: []const Level, order: []u32) void {
    var highest: Level = 0;
    var lowest_odd: Level = std.math.maxInt(Level);
    for (levels, order, 0..) |level, *place, i| {
        place.* = @intCast(i);
        highest = @max(highest, level);
        if (level & 1 == 1) lowest_odd = @min(lowest_odd, level);
    }
    var level = highest;
    while (level >= lowest_odd) : (level -= 1) {
        var i: usize = 0;
        while (i < levels.len) {
            var end = i;
            while (end < levels.len and levels[end] >= level) end += 1;
            if (end > i) std.mem.reverse(u32, order[i..end]);
            i = @max(end, i + 1);
        }
    }
}

/// Lines of Unicode 18.0.0's BidiCharacterTest.txt: the characters, the paragraph's direction (2: by its first strong letter), its level, those of the
/// characters, and which of them is where. All 91,707 of that file were run once, and the 770,241 cases of BidiTest.txt.
const some_lines = [_][]const u8{
    // The examples of the annex for brackets.
    "05D0 05D1 0028 05D2 05D3 005B 0026 0065 0066 005D 002E 0029 0067 0068;1;1;1 1 1 1 1 1 1 2 2 1 1 1 2 2;12 13 11 10 9 7 8 6 5 4 3 2 1 0",
    "0061 0062 0063 0020 0028 0064 0065 0066 0020 0627 0628 062C 0029 0020 05D0 05D1 05D2;1;1;2 2 2 1 1 2 2 2 1 1 1 1 1 1 1 1 1;16 15 14 13 12 11 10 9 8 5 6 7 4 3 0 1 2",
    "0627 0628 062C 0020 0062 006F 006F 006B 0028 0073 0029;0;0;1 1 1 0 0 0 0 0 0 0 0;2 1 0 3 4 5 6 7 8 9 10",
    "0627 0628 062C 0020 0062 006F 006F 006B 0028 0073 0029;1;1;1 1 1 1 2 2 2 2 2 2 2;4 5 6 7 8 9 10 3 2 1 0",
    // Marks on them, and the two that are written in two ways.
    "0661 0028 0332 0662 0029 0333;0;0;2 1 1 2 1 1;5 4 3 2 1 0",
    "0061 0020 2329 0062 002E 0031 3009;1;1;2 2 2 2 2 2 2;0 1 2 3 4 5 6",
    "05D0 0020 2329 05D1 002E 0031 3009;0;0;1 1 1 1 1 2 1;6 5 4 3 2 1 0",
    // Numbers, and a tab.
    "062A 0031 002F 0032;2;1;1 2 2 2;1 2 3 0",
    "0627 202B 202C 0020 0031 002D 0032;0;0;1 x x 1 2 1 2;6 5 4 3 0",
    "0661 0009 0028 0662 0029;2;0;2 0 1 2 1;0 1 4 3 2",
    // Embeddings, overrides and isolates, by themselves and in one another.
    "202E 0028 202C 202B 0061 0029 0062;2;0;x 1 x x 2 2 2;4 5 6 1",
    "202A 05D0 0028 05D1 202C 202D 0029 202C;2;1;x 3 3 3 x x 2 x;3 2 1 6",
    "05D0 2066 202E 2069 05D1;0;0;1 1 x 1 1;4 3 1 0",
    "0061 2067 202C 202E 2069 0062;1;1;2 2 x x 2 2;0 1 4 5",
    "202D 05D0 202B 05D1 202C 2068 05D2 2069 202B 05D3 202C 05D4 202C;2;1;x 2 x 3 x 2 3 2 x 3 x 2 x;1 3 5 6 7 9 11",
    "0061 0028 0062 2067 05D0 005B 05D1 2066 0063 05D3 2069 0065 005D 0066 2069 05D4 0029 05D5;0;0;0 0 0 0 1 1 1 1 2 3 1 2 1 2 0 1 0 1;0 1 2 3 13 12 11 10 8 9 7 6 5 4 14 15 16 17",
};

/// What is drawn for `cp` where the text goes to the left (UAX #9 L4): the character that looks as it does in a mirror.
///
/// APPROXIMATION: of BidiMirroring.txt the brackets are here, and of the other signs those that a text has: of the operators of mathematics the most are missing.
pub fn mirrored(cp: u21) u21 {
    if (cp < 0x28) return cp;
    if (classes.bracketOf(cp)) |bracket| return bracket.pair;
    const pairs = [_][2]u21{
        .{ '<', '>' },       .{ 0xAB, 0xBB },     .{ 0x2039, 0x203A }, .{ 0x2208, 0x220B }, .{ 0x2209, 0x220C }, .{ 0x223C, 0x223D }, .{ 0x2243, 0x22CD },
        .{ 0x2264, 0x2265 }, .{ 0x2266, 0x2267 }, .{ 0x226A, 0x226B }, .{ 0x226E, 0x226F }, .{ 0x2270, 0x2271 }, .{ 0x2282, 0x2283 }, .{ 0x2284, 0x2285 },
        .{ 0x2286, 0x2287 }, .{ 0x22A2, 0x22A3 }, .{ 0x22D6, 0x22D7 }, .{ 0x2A7D, 0x2A7E },
    };
    for (pairs) |pair| {
        if (pair[0] == cp) return pair[1];
        if (pair[1] == cp) return pair[0];
    }
    return cp;
}

test "the levels and the order of a paragraph are those of Unicode's test file" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (some_lines) |line| {
        errdefer std.debug.print("{s}\n", .{line});
        var fields = std.mem.splitScalar(u8, line, ';');
        var text: std.ArrayList(Character) = .empty;
        var cps = std.mem.splitScalar(u8, fields.next().?, ' ');
        while (cps.next()) |cp| try text.append(arena.allocator(), .of(try std.fmt.parseInt(u21, cp, 16)));
        const given = try std.fmt.parseInt(Level, fields.next().?, 10);
        const base = if (given == 2) firstStrong(text.items) orelse 0 else given;
        try std.testing.expectEqual(try std.fmt.parseInt(Level, fields.next().?, 10), base);
        const levels = try arena.allocator().alloc(Level, text.items.len);
        try resolve(arena.allocator(), text.items, base, levels);
        // The end of the line (L1).
        var end = levels.len;
        while (end > 0 and isTrailing(text.items[end - 1].class)) : (end -= 1) levels[end - 1] = base;
        const order = try arena.allocator().alloc(u32, levels.len);
        reorder(levels, order);
        var said: std.ArrayList(u8) = .empty;
        // ("x": the annex removes it, X9.)
        for (levels, text.items) |level, character| if (isRemoved(character.class)) try said.appendSlice(arena.allocator(), "x ") else try said.print(arena.allocator(), "{d} ", .{level});
        try std.testing.expectEqualStrings(fields.next().?, std.mem.trimEnd(u8, said.items, " "));
        said.clearRetainingCapacity();
        for (order) |i| if (!isRemoved(text.items[i].class)) try said.print(arena.allocator(), "{d} ", .{i});
        try std.testing.expectEqualStrings(fields.next().?, std.mem.trimEnd(u8, said.items, " "));
    }
}

fn isRemoved(class: Class) bool {
    return switch (class) {
        .rle, .lre, .rlo, .lro, .pdf, .bn => true,
        else => false,
    };
}

test "embeddings and isolates beyond the deepest level leave what is in them as it is, and end where they do" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][2]Class{ .{ .rle, .pdf }, .{ .rli, .pdi }, .{ .lro, .pdf }, .{ .fsi, .pdi } }) |controls| {
        const deep = 300;
        var text: [2 * deep + 3]Character = undefined;
        text[0] = .of('a');
        for (text[1..][0..deep]) |*character| character.* = .{ .class = controls[0] };
        text[deep + 1] = .of('b');
        for (text[deep + 2 ..][0..deep]) |*character| character.* = .{ .class = controls[1] };
        text[2 * deep + 2] = .of('c');
        var levels: [text.len]Level = undefined;
        try resolve(arena.allocator(), &text, 0, &levels);
        try std.testing.expectEqual(0, levels[0]);
        try std.testing.expect(levels[deep + 1] >= max_depth - 1 and levels[deep + 1] <= max_depth + 1);
        try std.testing.expectEqual(0, levels[2 * deep + 2]);
    }
}
