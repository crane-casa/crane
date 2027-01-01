//! What stands between two letters of a face: the feature `kern` of its `GPOS` (lookup types 2 and 9), or its table `kern` where that has none, as HarfBuzz takes
//! them (OpenType 1.9.1; GitHub #514).
//!
//! Most first letters have the rules of another one, as "a" and "\u{e0}" do. So the rules of each are looked for, and what they say of every second letter is read
//! once for all that have the same; and of that no more than what is not 0, since a class of letters that stands beside another as it is says so for hundreds.
//!
//! In a variable font a pair's number may go by the axes too, by a row of the deltas in `GDEF`. The pairs are noted once, as the font is drawn itself, with the row
//! of each; what a row comes to where the axes stand is counted for each instance of the font (`Moves`), and there are few: 417 for Inter's 13,000 pairs.
//!
//! The file is a stranger's, and letters.zig says how it is read: each number within its table or not at all. What it can cost has an end (`most_steps`,
//! `most_rules`), and so has what is kept of it (`most_bytes`, `most_moves`).

const std = @import("std");
const hot = @import("invariant").hot;
const platform = @import("platform");
const bytes = @import("bytes.zig");
const sfnt = @import("sfnt.zig");
const lookups = @import("lookups.zig");
const variation = @import("variation.zig");

const Allocator = std.mem.Allocator;
const Pairs = platform.FontPairs;
const tag = bytes.tag;
const u16At = bytes.u16At;
const i16At = bytes.i16At;
const u32At = bytes.u32At;
const from = bytes.from;

/// Of the kerning of one face, where it is that of all its characters. (That of all characters of Exo 2 has 78 KB, Lato's 320 KB, and that of Lato's European letters 55 KB; the European ones of Spotify's
/// titles have 109 KB, and 141 KB with the pairs that are there at another weight alone.)
pub const most_bytes = 160 << 10;
/// Of that of its European letters alone, where all take more. There are 402 of them at most, so none has more than this, and no font is set without its kerning for having much of it
/// (GitHub #2386). (The font of one start page's headings has 249 KB: 62,179 pairs of 316 letters, and half as much again for what moves with its axes.)
pub const most_european_bytes = 640 << 10;
/// What the kerning of one face may take to read, in looks at a pair or at a glyph.
const most_steps = 6_000_000;
/// How many rules the first letters of a face may have together. (24 bytes each, as long as they are read.)
const most_rules = 200_000;
/// How many deltas the kerning of a variable font may go by; a pair that asks for one more stays as the font is drawn itself. (Spotify's titles have 8,743.)
const most_moves = 16_384;

const units_per_em = 2048;

const Error = bytes.Error || error{ OutOfMemory, TooMuch };

pub const Character = struct { character: u16, glyph: u16 };

/// The scripts whose features a text of that script has (OpenType 1.9.1, "Script tags"): a page's letters are of one of them, and what no script has to itself -
/// digits, spaces, marks of punctuation - is of the letters around it.
const Script = enum {
    latin,
    greek,
    cyrillic,
    /// Hiragana's and katakana's.
    kana,
    common,

    const all = [_]Script{ .latin, .greek, .cyrillic, .kana };

    fn of(character: u16) Script {
        return switch (character) {
            0x0370...0x03FF, 0x1F00...0x1FFF => .greek,
            0x0400...0x052F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF => .cyrillic,
            'A'...'Z', 'a'...'z', 0xAA, 0xBA, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x02B8, 0x1D00...0x1EFF, 0x2C60...0x2C7F => .latin,
            0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FD...0x30FF, 0x31F0...0x31FF => .kana,
            else => .common,
        };
    }

    fn name(self: Script) u32 {
        return switch (self) {
            .latin, .common => tag("latn"),
            .greek => tag("grek"),
            .cyrillic => tag("cyrl"),
            .kana => tag("kana"),
        };
    }
};

/// The kerning of a face as the font is drawn itself, and what the axes of a variable font do to it.
pub const Kerning = struct { pairs: Pairs = .{}, moves: ?Moves = null };

/// Which deltas are added to the pairs of a variable font: `GDEF`'s item variation store, and the rows of it that the pairs go by (OpenType 1.9.1, "Device and
/// VariationIndex tables"). `FontPairs.moves` counts `list`.
pub const Moves = struct {
    /// `GDEF` from the store on.
    store: []const u8,
    axes: usize,
    units: u16,
    list: []const Move,

    /// A row of the store, by its part and its place there; or the sum of two that stand before it in the list, where two lookups have the same pair.
    const Move = struct { parts: [2]u16, is_sum: bool = false };

    /// `FontPairs.moved` at `place`, the axes' places between -1 and 1 in 1/16384; none where nothing moves. `steps`: what is left of `Variation.most_steps`.
    pub fn at(self: *const Moves, arena: Allocator, gpa: Allocator, place: []const i16, steps: *usize) error{OutOfMemory}![]const i16 {
        const store: variation.Store = .{ .rows = self.store, .map = null, .axes = self.axes };
        const regions = store.regions() catch return &.{};
        const counted = try gpa.alloc(f32, regions.len / (6 * self.axes));
        defer gpa.free(counted);
        var is_moved = false;
        for (counted, 0..) |*its, region| {
            its.* = store.shareOf(regions, region, place) catch return &.{};
            is_moved = is_moved or its.* != 0;
        }
        if (!is_moved) return &.{};
        const counts: struct {
            counted: []const f32,

            pub fn of(its: @This(), region: usize) error{Corrupt}!f32 {
                return if (region < its.counted.len) its.counted[region] else error.Corrupt;
            }
        } = .{ .counted = counted };
        const em = units_per_em / @as(f32, @floatFromInt(self.units));
        const moved = try arena.alloc(i16, self.list.len);
        for (moved, self.list) |*out, move| {
            const a, const b = move.parts;
            out.* = if (move.is_sum) moved[a] +| moved[b] else @intFromFloat(@round(std.math.clamp((store.deltaOf(a, b, counts, steps) catch 0) * em, -32768, 32767)));
        }
        return moved;
    }
};

/// The kerning of `face`, whose `characters` are those that may make a pair, in their order: of all of them, or of the European ones, where all would take too
/// much. None of a face that says of it what cannot be. `axes`: how many a variable font has, 0 for none.
pub fn read(arena: Allocator, gpa: Allocator, face: sfnt.Face, units: u16, num_glyphs: u16, characters: []const Character, axes: usize, language: u32) error{OutOfMemory}!Kerning {
    if (characters.len == 0 or face.find(tag("GPOS")) == null and face.find(tag("kern")) == null) return .{};
    if (readOf(arena, gpa, face, units, num_glyphs, characters, axes, language, most_bytes)) |kerning| return kerning else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Corrupt => return .{},
        error.TooMuch => {},
    }
    var european: std.ArrayList(Character) = .empty;
    defer european.deinit(gpa);
    for (characters) |one| switch (one.character) {
        0...0x017F, 0x2010...0x203F, 0x20AC, 0x2122 => try european.append(gpa, one),
        else => {},
    };
    // Where these take too much to read with what the axes do to them, they are taken as the font is drawn itself.
    for ([_]usize{ axes, 0 }, 0..) |by_axes, i| {
        if (i == 1 and axes == 0) break;
        if (readOf(arena, gpa, face, units, num_glyphs, european.items, by_axes, language, most_european_bytes)) |kerning| return kerning else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Corrupt => break,
            error.TooMuch => {},
        }
    }
    return .{};
}

/// The deltas that `GPOS` goes by, of a variable font that has some: `GDEF`'s from the store on (the table's version 1.3).
fn storeOf(face: sfnt.Face, axes: usize) ?[]const u8 {
    if (axes == 0) return null;
    const table = face.find(tag("GDEF")) orelse return null;
    if ((u32At(table, 0) catch 0) < 0x00010003) return null;
    const at = u32At(table, 14) catch return null;
    return if (at == 0) null else from(table, at) catch null;
}

fn readOf(arena: Allocator, gpa: Allocator, face: sfnt.Face, units: u16, num_glyphs: u16, characters: []const Character, axes: usize, language: u32, most: usize) Error!Kerning {
    var room: std.heap.ArenaAllocator = .init(gpa);
    defer room.deinit();
    var reader: Reader = try .init(room.allocator(), units, num_glyphs, characters, most);
    if (face.find(tag("GPOS"))) |table| {
        const store = storeOf(face, axes);
        if (store != null) {
            reader.moves_of = try room.allocator().alloc(u16, characters.len);
            @memset(reader.moves_of, 0);
        }
        if (reader.readGpos(table, language)) |found| {
            if (found) {
                const pairs = try reader.finish(arena);
                if (pairs.moves.len == 0) return .{ .pairs = pairs };
                return .{ .pairs = pairs, .moves = .{ .store = try arena.dupe(u8, store.?), .axes = axes, .units = units, .list = try arena.dupe(Moves.Move, reader.list.items) } };
            }
        } else |err| switch (err) {
            error.OutOfMemory, error.TooMuch => |its| return its,
            // Its table `kern` may be sound.
            error.Corrupt => reader = try .init(room.allocator(), units, num_glyphs, characters, most),
        }
    }
    if (face.find(tag("kern"))) |table| try reader.readKern(table);
    return .{ .pairs = try reader.finish(arena) };
}

fn scaledTo(units_of_font: u16, units: i32) i16 {
    return @intCast(std.math.clamp(@divFloor(@as(i64, units) * units_per_em * 2 + units_of_font, @as(i64, units_of_font) * 2), -32768, 32767));
}

/// (Everything of it is in one arena, which goes when the face is read.)
const Reader = struct {
    room: Allocator,
    units: u16,
    characters: []const Character,
    /// Of what script each is, by its place.
    scripts: []const Script,
    /// The characters of each glyph by their places in `characters`, one behind the other: the first by the glyph, the next by the place. One more, 0 for none.
    first_of: []u16,
    next_of: []u16,
    steps: usize = most_steps,
    /// How many bytes may be kept (`bytesKept`).
    most: usize,
    /// Of the first letter that is read, by the place of the second: what is between the two; which of these are not 0; and for which lookup that was said.
    between: []i32,
    is_between: []u64,
    said: []u32,
    lookup: u32 = 0,
    /// Of a variable font: which of `list` is added to `between`, by its number and one more, 0 for none; empty for another font.
    moves_of: []u16 = &.{},

    rows: std.ArrayList(Row) = .empty,
    starts: std.ArrayList(u32) = .empty,
    seconds: std.ArrayList(u16) = .empty,
    values: std.ArrayList(i16) = .empty,
    moves: std.ArrayList(u16) = .empty,
    list: std.ArrayList(Moves.Move) = .empty,
    // tombstones: nothing is taken out, and it lives as long as one font is read.
    numbers: std.AutoHashMapUnmanaged(u64, u16) = .empty,

    const Row = struct { first: u16, row: u16 };
    const none = std.math.maxInt(u16);

    fn init(room: Allocator, units: u16, num_glyphs: u16, characters: []const Character, most: usize) error{OutOfMemory}!Reader {
        const scripts = try room.alloc(Script, characters.len);
        for (scripts, characters) |*its, one| its.* = .of(one.character);
        var self: Reader = .{
            .room = room,
            .units = units,
            .most = most,
            .characters = characters,
            .scripts = scripts,
            .first_of = try room.alloc(u16, num_glyphs),
            .next_of = try room.alloc(u16, characters.len),
            .between = try room.alloc(i32, characters.len),
            .is_between = try room.alloc(u64, (characters.len + 63) / 64),
            .said = try room.alloc(u32, characters.len),
        };
        @memset(self.first_of, 0);
        @memset(self.between, 0);
        @memset(self.is_between, 0);
        @memset(self.said, 0);
        var place = characters.len;
        while (place != 0) {
            place -= 1;
            const glyph = characters[place].glyph;
            self.next_of[place] = if (glyph < num_glyphs) self.first_of[glyph] else 0;
            if (glyph < num_glyphs) self.first_of[glyph] = @intCast(place + 1);
        }
        try self.starts.append(room, 0);
        return self;
    }

    fn spend(self: *Reader, steps: usize) error{TooMuch}!void {
        if (self.steps < steps) return error.TooMuch;
        self.steps -= steps;
    }

    /// The first character of `glyph`, by its place and one more; 0 for none.
    fn placeOf(self: *const Reader, glyph: u16) callconv(hot) u16 {
        return if (glyph < self.first_of.len) self.first_of[glyph] else 0;
    }

    /// `units` are between the first letter and the character at `place`, and `move` with them, which the lookup that is read says once.
    fn say(self: *Reader, place: usize, units: i32, move: u16) callconv(hot) Error!void {
        if (self.said[place] == self.lookup) return;
        self.said[place] = self.lookup;
        if (units != 0 or move != 0) try self.add(place, units, move);
    }

    fn add(self: *Reader, place: usize, units: i32, move: u16) callconv(hot) Error!void {
        self.between[place] +|= units;
        self.is_between[place / 64] |= @as(u64, 1) << @intCast(place % 64);
        if (move == 0) return;
        const before = self.moves_of[place];
        self.moves_of[place] = if (before == 0) move else try self.numberOf(.{ .parts = .{ before - 1, move - 1 }, .is_sum = true });
    }

    /// The delta that the table at `at` of `parent` names, by its number and one more; 0 for none. (Another table there is for one size in px each, and is of the
    /// time before the axes: no browser goes by it.)
    fn moveOf(self: *Reader, parent: []const u8, at: u16) Error!u16 {
        if (at == 0) return 0;
        const table = bytes.slice(parent, at, 6) catch return 0;
        if (try u16At(table, 4) != 0x8000) return 0;
        return self.numberOf(.{ .parts = .{ try u16At(table, 0), try u16At(table, 2) } });
    }

    fn numberOf(self: *Reader, move: Moves.Move) Error!u16 {
        const name = @as(u64, @intFromBool(move.is_sum)) << 32 | @as(u64, move.parts[0]) << 16 | move.parts[1];
        if (self.list.items.len == most_moves) return self.numbers.get(name) orelse 0;
        const entry = try self.numbers.getOrPut(self.room, name);
        if (!entry.found_existing) {
            try self.list.append(self.room, move);
            entry.value_ptr.* = @intCast(self.list.items.len);
        }
        return entry.value_ptr.*;
    }

    /// The row of what was said since the last one, by its number; `none` where that is nothing.
    fn addRow(self: *Reader) Error!u16 {
        const start = self.seconds.items.len;
        var most: usize = 0;
        for (self.is_between) |word| most += @popCount(word);
        try self.seconds.ensureUnusedCapacity(self.room, most);
        try self.values.ensureUnusedCapacity(self.room, most);
        if (self.moves_of.len != 0) try self.moves.ensureUnusedCapacity(self.room, most);
        // (The letters of a class stand as far from the first one.)
        var last: struct { units: i32 = 0, scaled: i16 = 0 } = .{};
        for (self.is_between, 0..) |*word, i| while (word.* != 0) {
            const place = i * 64 + @ctz(word.*);
            word.* &= word.* - 1;
            const units = self.between[place];
            self.between[place] = 0;
            if (units != last.units) last = .{ .units = units, .scaled = scaledTo(self.units, units) };
            const move = if (self.moves_of.len == 0) 0 else self.moves_of[place];
            if (move != 0) self.moves_of[place] = 0;
            if (last.scaled == 0 and move == 0) continue;
            self.seconds.appendAssumeCapacity(self.characters[place].character);
            self.values.appendAssumeCapacity(last.scaled);
            if (self.moves_of.len != 0) self.moves.appendAssumeCapacity(move);
        };
        if (self.seconds.items.len == start) return none;
        if (self.bytesKept() > self.most) return error.TooMuch;
        const row = std.math.cast(u16, self.starts.items.len - 1) orelse return error.TooMuch;
        if (row == none) return error.TooMuch;
        try self.starts.append(self.room, @intCast(self.seconds.items.len));
        return row;
    }

    /// (The pairs' alone: their moves have half as much, and `most_moves`.)
    fn bytesKept(self: *const Reader) usize {
        return 4 * (self.seconds.items.len + self.rows.items.len + self.starts.items.len);
    }

    fn finish(self: *Reader, arena: Allocator) Error!Pairs {
        if (self.bytesKept() > self.most) return error.TooMuch;
        if (self.rows.items.len == 0) return .{};
        const firsts = try arena.alloc(u16, self.rows.items.len);
        const rows = try arena.alloc(u16, self.rows.items.len);
        for (firsts, rows, self.rows.items) |*first, *row, its| {
            first.* = its.first;
            row.* = its.row;
        }
        return .{
            .firsts = firsts,
            .rows = rows,
            .starts = try arena.dupe(u32, self.starts.items),
            .seconds = try arena.dupe(u16, self.seconds.items),
            .units = try arena.dupe(i16, self.values.items),
            .moves = if (self.list.items.len == 0) &.{} else try arena.dupe(u16, self.moves.items),
        };
    }

    // ---- GPOS

    /// A subtable for pairs: by the two glyphs, or by a class of the first and one of the second.
    const Subtable = struct {
        data: []const u8,
        /// The lookup that it is of, counted through the ones that are read.
        lookup: u16,
        by_class: bool,
        /// Where a record says what is added to the first letter's advance, if it does, and which table moves that; and how large the records are.
        advance_at: ?usize,
        device_at: ?usize,
        record: usize,
        /// By class: how many there are of the second.
        classes: usize = 0,
        /// By class: the places of the characters that have it as a second one, and where those of each class begin. Made when a letter asks for the first time.
        members: []u16 = &.{},
        member_starts: []u16 = &.{},
        /// Each character has a class that the subtable knows: none asks the next subtable of the lookup then.
        is_last: bool = false,
    };

    /// What a subtable says of a first letter: where in it the row of the letter's class begins, or its pairs.
    const Rule = struct {
        subtable: *Subtable,
        at: u32,
        /// It is for the second letters of this script alone, those that no script has to itself among Latin's; null: for all.
        script: ?Script,
        /// The one behind it, by its place in the list and one more.
        next: u32 = 0,
    };

    /// The rules of a first letter, in their order.
    const Rules = struct { first: u32 = 0, last: u32 = 0, name: u64 = 0 };

    /// Whether the font has the feature at all.
    fn readGpos(self: *Reader, table: []const u8, language: u32) Error!bool {
        if (try u16At(table, 0) != 1) return false;
        var of_script: std.EnumArray(Script, std.ArrayList(u16)) = .initFill(.empty);
        var any = false;
        for (Script.all) |script| {
            try lookups.ofFeature(self.room, table, script.name(), language, tag("kern"), of_script.getPtr(script));
            any = any or of_script.get(script).items.len != 0;
        }
        if (!any) return false;
        const same = for (Script.all) |script| {
            if (!std.mem.eql(u16, of_script.get(.latin).items, of_script.get(script).items)) break false;
        } else true;

        const rules_of = try self.room.alloc(Rules, self.characters.len);
        @memset(rules_of, .{});
        const classes = try self.room.alloc(u16, self.characters.len);
        var rules: std.ArrayList(Rule) = .empty;
        for (Script.all) |script| {
            if (same and script != .latin) break;
            for (of_script.get(script).items, 0..) |number, nth| {
                var subtables: lookups.Subtables = try .of(table, number, 9);
                while (try subtables.next()) |its| {
                    try self.spend(16);
                    // (Other kinds put a mark or a cursive letter in its place.)
                    if (its.kind != 2) continue;
                    try self.rulesOf(its.data, @intCast(nth), if (same) null else script, classes, rules_of, &rules);
                }
            }
        }

        // tombstones: nothing is taken out, and it lives as long as one font is read.
        var known: std.AutoHashMapUnmanaged(u64, u16) = .empty;
        for (self.characters, rules_of) |first, its| {
            if (its.first == 0) continue;
            const entry = try known.getOrPut(self.room, its.name);
            if (!entry.found_existing) {
                try self.readRules(rules.items, its.first);
                entry.value_ptr.* = try self.addRow();
            }
            if (entry.value_ptr.* != none) try self.rows.append(self.room, .{ .first = first.character, .row = entry.value_ptr.* });
        }
        return true;
    }

    /// What the subtable `data` says of each first letter, onto `rules`. `classes` is room for a class of each character.
    fn rulesOf(self: *Reader, data: []const u8, lookup: u16, script: ?Script, classes: []u16, rules_of: []Rules, rules: *std.ArrayList(Rule)) Error!void {
        const format = try u16At(data, 0);
        if (format != 1 and format != 2) return;
        const first = try u16At(data, 4);
        const second = try u16At(data, 6);
        const subtable = try self.room.create(Subtable);
        subtable.* = .{
            .data = data,
            .lookup = lookup,
            .by_class = format == 2,
            // The third of the numbers that a record can have.
            .advance_at = if (first & 4 != 0) 2 * @as(usize, @popCount(first & 3)) else null,
            .device_at = if (first & 0x40 != 0 and self.moves_of.len != 0) 2 * @as(usize, @popCount(first & 0x3F)) else null,
            .record = 2 * (@as(usize, @popCount(first)) + @popCount(second)),
        };
        const count: usize = try u16At(data, if (format == 1) 8 else 12);
        if (subtable.by_class) {
            subtable.classes = try u16At(data, 14);
            try self.classesOf(try from(data, try u16At(data, 8)), classes);
        }
        var covered: lookups.Runs = try .ofCoverage(data);
        while (try covered.next()) |run| {
            if (run.last < run.first) continue;
            try self.spend(1 + @as(usize, run.last - run.first));
            for (run.first..@as(usize, run.last) + 1) |glyph| {
                var next = self.placeOf(@intCast(glyph));
                if (next == 0) continue;
                const nth = @as(usize, run.value) + (glyph - run.first);
                const at: usize = if (subtable.by_class) 0 else at: {
                    if (nth >= count) return error.Corrupt;
                    const at = try u16At(data, 10 + 2 * nth);
                    if (try u16At(try from(data, at), 0) == 0) continue;
                    break :at at;
                };
                while (next != 0) : (next = self.next_of[next - 1]) {
                    const place = next - 1;
                    var its: Rule = .{ .subtable = subtable, .at = @intCast(at), .script = null };
                    if (script) |of| {
                        const own = self.scripts[place];
                        // What is common goes by the letter behind it.
                        if (own == .common) its.script = of else if (own != of) continue;
                    }
                    if (subtable.by_class) {
                        if (classes[place] >= count) continue;
                        its.at = std.math.cast(u32, 16 + classes[place] * subtable.classes * subtable.record) orelse return error.Corrupt;
                    }
                    try self.addRule(&rules_of[place], its, rules);
                }
            }
        }
    }

    fn addRule(self: *Reader, of: *Rules, rule: Rule, rules: *std.ArrayList(Rule)) Error!void {
        // (A table that covers a glyph twice: the first one counts.)
        if (of.last != 0 and rules.items[of.last - 1].subtable == rule.subtable) return;
        if (rules.items.len == most_rules) return error.TooMuch;
        try rules.append(self.room, rule);
        const number: u32 = @intCast(rules.items.len);
        if (of.last == 0) of.first = number else rules.items[of.last - 1].next = number;
        of.last = number;
        of.name = std.hash.Wyhash.hash(of.name, std.mem.asBytes(&[_]usize{ @intFromPtr(rule.subtable), rule.at, if (rule.script) |its| @backingInt(its) else 0xFF }));
    }

    /// The class of each character by the class definition `table`.
    fn classesOf(self: *Reader, table: []const u8, classes: []u16) Error!void {
        try self.spend(classes.len / 8);
        @memset(classes, 0);
        var runs: lookups.Runs = try .ofClasses(table);
        while (try runs.next()) |run| {
            if (run.last < run.first) continue;
            try self.spend(1 + @as(usize, run.last - run.first));
            for (run.first..@as(usize, run.last) + 1) |glyph| {
                var next = self.placeOf(@intCast(glyph));
                while (next != 0) : (next = self.next_of[next - 1]) classes[next - 1] = run.value;
            }
        }
    }

    /// Which characters have each class of `subtable` as a second letter.
    fn gather(self: *Reader, subtable: *Subtable) Error!void {
        const count = self.characters.len;
        try self.spend(4 * count + subtable.classes);
        const classes = try self.room.alloc(u16, count);
        try self.classesOf(try from(subtable.data, try u16At(subtable.data, 10)), classes);
        const starts = try self.room.alloc(u16, subtable.classes + 1);
        @memset(starts, 0);
        subtable.is_last = true;
        for (classes) |class| if (class < subtable.classes) {
            starts[class + 1] += 1;
        } else {
            subtable.is_last = false;
        };
        for (1..starts.len) |i| starts[i] += starts[i - 1];
        const members = try self.room.alloc(u16, count);
        // (Each start goes on to the end of its class, and all of them are one place too far then.)
        for (classes, 0..) |class, place| if (class < subtable.classes) {
            members[starts[class]] = @intCast(place);
            starts[class] += 1;
        };
        var i = starts.len;
        while (i > 1) : (i -= 1) starts[i - 1] = starts[i - 2];
        if (starts.len != 0) starts[0] = 0;
        subtable.members = members;
        subtable.member_starts = starts;
    }

    /// What the rules from `first` on add between their letter and each other one.
    fn readRules(self: *Reader, rules: []const Rule, first: u32) Error!void {
        var last: ?*const Rule = null;
        var is_over = false;
        var number = first;
        while (number != 0) {
            const rule = &rules[number - 1];
            number = rule.next;
            const subtable = rule.subtable;
            const is_first = last == null or last.?.script != rule.script or last.?.subtable.lookup != subtable.lookup;
            if (is_first) {
                self.lookup += 1;
                is_over = false;
            }
            last = rule;
            // The first subtable that has both letters ends the lookup, whatever it says of them.
            if (is_over) continue;
            if (subtable.by_class) {
                if (subtable.member_starts.len == 0) try self.gather(subtable);
                try self.spend(1 + subtable.classes);
                const row = try bytes.slice(subtable.data, rule.at, subtable.classes * subtable.record);
                for (0..subtable.classes) |class| {
                    const units = if (subtable.advance_at) |at| try i16At(row, class * subtable.record + at) else 0;
                    const move = if (subtable.device_at) |at| try self.moveOf(subtable.data, try u16At(row, class * subtable.record + at)) else 0;
                    if (units == 0 and move == 0 and subtable.is_last) continue;
                    const members = subtable.members[subtable.member_starts[class]..subtable.member_starts[class + 1]];
                    try self.spend(members.len);
                    // (Mostly one subtable alone says all of a letter, and each second one is in one class.)
                    if (is_first and subtable.is_last) {
                        for (members) |place| if (self.isOf(place, rule.script)) try self.add(place, units, move);
                    } else for (members) |place| if (self.isOf(place, rule.script)) try self.say(place, units, move);
                }
                is_over = subtable.is_last;
            } else {
                const pairs = try from(subtable.data, rule.at);
                const count = try u16At(pairs, 0);
                try self.spend(@as(usize, count));
                const size = 2 + subtable.record;
                const records = try bytes.slice(pairs, 2, count * size);
                for (0..count) |i| {
                    var next = self.placeOf(try u16At(records, i * size));
                    if (next == 0) continue;
                    const units = if (subtable.advance_at) |at| try i16At(records, i * size + 2 + at) else 0;
                    const move = if (subtable.device_at) |at| try self.moveOf(pairs, try u16At(records, i * size + 2 + at)) else 0;
                    while (next != 0) : (next = self.next_of[next - 1]) if (self.isOf(next - 1, rule.script)) try self.say(next - 1, units, move);
                }
            }
        }
    }

    fn isOf(self: *const Reader, place: usize, script: ?Script) callconv(hot) bool {
        const only = script orelse return true;
        const its = self.scripts[place];
        return its == only or its == .common and only == .latin;
    }

    // ---- kern (OpenType 1.9.1, "kern - Kerning"; the first subtable of format 0 for horizontal text)

    fn readKern(self: *Reader, table: []const u8) Error!void {
        // (Apple's own version of the table begins with 1.0.)
        if (try u16At(table, 0) != 0) return;
        var at: usize = 4;
        for (0..try u16At(table, 2)) |_| {
            const length = try u16At(table, at + 2);
            const coverage = try u16At(table, at + 4);
            // Of a line that runs across, and what is added: neither the least nor what lies above or below.
            if (coverage & 0xFF07 != 1) {
                at += length;
                continue;
            }
            // (The length of a table of more than 64 KiB does not say it: HarfBuzz goes by the number of the pairs.)
            const count: usize = try u16At(table, at + 6);
            const pairs = try bytes.slice(table, at + 14, count * 6);
            try self.spend(count);
            const row_of = try self.room.alloc(u16, self.characters.len);
            @memset(row_of, none);
            // The pairs are in the order of their first glyphs.
            var i: usize = 0;
            while (i < count) {
                const first = try u16At(pairs, 6 * i);
                const place = self.placeOf(first);
                self.lookup += 1;
                while (i < count and try u16At(pairs, 6 * i) == first) : (i += 1) if (place != 0) {
                    var next = self.placeOf(try u16At(pairs, 6 * i + 2));
                    while (next != 0) : (next = self.next_of[next - 1]) try self.say(next - 1, try i16At(pairs, 6 * i + 4), 0);
                };
                if (place == 0) continue;
                const row = try self.addRow();
                var next = place;
                while (next != 0) : (next = self.next_of[next - 1]) row_of[next - 1] = row;
            }
            for (self.characters, row_of) |one, row| if (row != none) try self.rows.append(self.room, .{ .first = one.character, .row = row });
            // (A font has one such table.)
            return;
        }
    }
};
