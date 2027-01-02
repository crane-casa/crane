//! What a font does with letters that stand beside one another: which others it shows for them (`GSUB`), and where it moves them (`GPOS`), lookup by lookup (OpenType 1.9.1, "OpenType Layout common
//! table formats", "Glyph Substitution Table", "Glyph Positioning Table"). For the scripts whose syllables are drawn as one (syllables.zig); a text of letters that stand for themselves asks the
//! small tables of ligatures.zig and marks.zig.
//!
//! How letters are matched past marks and joiners, and which part of a ligature a mark belongs to, is as HarfBuzz has it, whose code this is translated from, with changes (src/hb-ot-layout-gsubgpos.hh and
//! src/OT/Layout of https://github.com/harfbuzz/harfbuzz at 15.2.0; THIRD_PARTY_NOTICES.md, "HarfBuzz's shapers"). No device tables.
//!
//! A font is a stranger's: a table that says something else than it can does nothing, and what one text can make of a font has an end (`Buffer.steps`).

const std = @import("std");
const bytes = @import("bytes.zig");
const Ligatures = @import("ligatures.zig").Ligatures;
const Moved = @import("marks.zig").Moved;
const Error = bytes.Error;
const u16At = bytes.u16At;
const i16At = bytes.i16At;
const u32At = bytes.u32At;
const covered = Ligatures.covered;

/// One letter of the font on its way.
pub const Item = struct {
    glyph: u16,
    /// What it is for who puts it here (syllables.zig), and stays through all that becomes of it.
    kind: u8 = 0,
    place: u8 = 0,
    /// The number of its syllable in the text.
    syllable: u8 = 0,
    /// Which lookups it takes part in: those that have one of these.
    mask: u32 = everywhere,
    joiner: enum { no, joiner, non_joiner } = .no,
    is_substituted: bool = false,
    is_ligated: bool = false,
    is_multiplied: bool = false,
    class: Class = .none,
    mark_class: u8 = 0,
    /// The ligature that it is, or that it stands on, by a number of the text's own; 0 for none.
    ligature: u8 = 0,
    /// Which part of it a mark is of, from 1 on; of the ligature itself how many it has (`is_whole`).
    part: u8 = 0,
    is_whole: bool = false,
    /// How far it is moved to the right and up, and how far it takes the line on, in the font's units.
    x: i32 = 0,
    y: i32 = 0,
    advance: i32 = 0,
    /// How much farther it takes a line on that goes down.
    down: i32 = 0,
    /// The one before it that it stands on.
    under: ?u8 = null,
    /// The one before it or behind it on whose height it is, where the two are one stroke.
    tied: ?u8 = null,

    /// How many letters it is made of.
    fn parts(self: *const Item) u8 {
        return if (self.is_whole and self.class == .ligature) self.part else 1;
    }

    /// The part of a ligature that a mark is of; 0 for what is none.
    pub fn partOf(self: *const Item) u8 {
        return if (self.is_whole) 0 else self.part;
    }
};

/// The mask of a lookup that is for every letter.
pub const everywhere: u32 = 1;

pub const Class = enum(u8) { none, base, ligature, mark };

/// Room for a syllable and all that its letters may become.
pub const Buffer = struct {
    pub const most = 96;

    items: [most]Item = undefined,
    len: usize = 0,
    /// How many things may still be looked at.
    steps: u32 = 60_000,
    ligatures: u8 = 0,

    pub fn all(self: *Buffer) []Item {
        return self.items[0..self.len];
    }

    pub fn append(self: *Buffer, item: Item) void {
        if (self.len == most) return;
        self.items[self.len] = item;
        self.len += 1;
    }

    fn insert(self: *Buffer, at: usize, item: Item) Error!void {
        if (self.len == most) return error.BadFont;
        std.mem.copyBackwards(Item, self.items[at + 1 .. self.len + 1], self.items[at..self.len]);
        self.items[at] = item;
        self.len += 1;
    }

    pub fn remove(self: *Buffer, at: usize) void {
        std.mem.copyForwards(Item, self.items[at .. self.len - 1], self.items[at + 1 .. self.len]);
        self.len -= 1;
    }

    fn step(self: *Buffer, count: usize) Error!void {
        self.steps = std.math.sub(u32, self.steps, std.math.cast(u32, count) orelse return error.BadFont) catch return error.BadFont;
    }

    fn newLigature(self: *Buffer) u8 {
        self.ligatures = if (self.ligatures == 255) 1 else self.ligatures + 1;
        return self.ligatures;
    }
};

/// What a font says of its letters (`GDEF`).
pub const Classes = struct {
    gdef: []const u8 = &.{},

    pub fn hasClasses(self: *const Classes) bool {
        return (u16At(self.gdef, 4) catch 0) != 0;
    }

    pub fn of(self: *const Classes, glyph: u16) Class {
        const at = u16At(self.gdef, 4) catch return .none;
        if (at == 0) return .none;
        return switch (classIn(bytes.from(self.gdef, at) catch return .none, glyph) catch 0) {
            1 => .base,
            2 => .ligature,
            3 => .mark,
            else => .none,
        };
    }

    fn markClass(self: *const Classes, glyph: u16) u8 {
        const at = u16At(self.gdef, 10) catch return 0;
        if (at == 0) return 0;
        return std.math.cast(u8, classIn(bytes.from(self.gdef, at) catch return 0, glyph) catch 0) orelse 0;
    }

    /// Tells `item` what its letter is.
    pub fn tell(self: *const Classes, item: *Item) void {
        item.class = self.of(item.glyph);
        item.mark_class = if (item.class == .mark) self.markClass(item.glyph) else 0;
    }

    fn isInSet(self: *const Classes, set: u16, glyph: u16) Error!bool {
        if (try u32At(self.gdef, 0) < 0x10002) return false;
        const at = try u16At(self.gdef, 12);
        if (at == 0) return false;
        const sets = try bytes.from(self.gdef, at);
        if (set >= try u16At(sets, 2)) return false;
        return try covered(try bytes.from(sets, try u32At(sets, 4 + 4 * @as(usize, set))), glyph) != null;
    }
};

/// Class 0 for a letter that the table does not have.
fn classIn(table: []const u8, glyph: u16) Error!u16 {
    switch (try u16At(table, 0)) {
        1 => {
            const first = try u16At(table, 2);
            if (glyph < first or glyph - first >= try u16At(table, 4)) return 0;
            return u16At(table, 6 + 2 * @as(usize, glyph - first));
        },
        2 => {
            var least: usize = 0;
            var most: usize = try u16At(table, 2);
            while (least < most) {
                const middle = (least + most) / 2;
                const row = try bytes.some(table, 4 + 6 * middle, 6);
                if (glyph < try u16At(row, 0)) most = middle else if (glyph > try u16At(row, 2)) least = middle + 1 else return u16At(row, 4);
            }
            return 0;
        },
        else => return error.BadFont,
    }
}

pub const Lookup = struct {
    number: u16,
    mask: u32,
    /// Joiners in the text are seen through: by all features but those of a syllable's own.
    past_joiners: bool,
    /// And non-joiners, in what stands around a rule's letters.
    past_non_joiners: bool = false,
    /// The letters of other syllables are none for it.
    is_within: bool = false,
};

/// `GSUB` or `GPOS` of a font.
pub const Rules = struct {
    table: []const u8,
    classes: Classes,
    kind: enum { shapes, places },
    /// Of a variable font: where the points stand that marks are put on.
    moved: ?*const Moved = null,
    /// The line goes to the left: a stroke leaves a letter at its left side, and enters the next one at its right.
    to_left: bool = false,

    /// The features of a script, by its number in the table; null for one that the font has not got.
    pub fn languageOf(self: *const Rules, script: *const [4]u8) ?[]const u8 {
        const has = Ligatures.hasScript(self.table, script) catch return null;
        return if (has) Ligatures.languageOf(self.table, script) catch null else null;
    }

    /// Calls `taker.take(number)` for each lookup of feature `tag`, or of the one that `language` cannot do without where `tag` is null.
    pub fn eachLookup(self: *const Rules, language: []const u8, tag: ?*const [4]u8, taker: anytype) !void {
        const features = bytes.from(self.table, u16At(self.table, 6) catch return) catch return;
        const count: usize = u16At(language, 4) catch return;
        for (0..if (tag == null) 1 else count) |i| {
            const which = (if (tag == null) u16At(language, 2) else u16At(language, 6 + 2 * i)) catch return;
            if (which == 0xFFFF) continue;
            const record = bytes.some(features, 2 + 6 * @as(usize, which), 6) catch return;
            if (tag) |name| if (!std.mem.eql(u8, record[0..4], name)) continue;
            const its = bytes.from(features, u16At(record, 4) catch return) catch return;
            for (0..u16At(its, 2) catch return) |j| try taker.take(u16At(its, 4 + 2 * j) catch return);
        }
    }

    fn lookupAt(self: *const Rules, number: u16) Error![]const u8 {
        const list = try bytes.from(self.table, try u16At(self.table, 8));
        if (number >= try u16At(list, 0)) return error.BadFont;
        return bytes.from(list, try u16At(list, 2 + 2 * @as(usize, number)));
    }

    /// Goes over `buffer` with `lookup` once.
    pub fn apply(self: *const Rules, lookup: Lookup, buffer: *Buffer) void {
        self.applyAll(lookup, buffer) catch {};
    }

    fn applyAll(self: *const Rules, lookup: Lookup, buffer: *Buffer) Error!void {
        const data = try self.lookupAt(lookup.number);
        var pass: Pass = .{ .rules = self, .buffer = buffer, .mask = lookup.mask, .past_joiners = lookup.past_joiners, .past_non_joiners = lookup.past_joiners or lookup.past_non_joiners };
        try pass.enter(data);
        if (self.kind == .shapes and try kindOf(data) == 8) {
            var at = buffer.len;
            while (at != 0) {
                at -= 1;
                if (lookup.is_within) pass.within = buffer.items[at].syllable;
                if (pass.takesPart(at)) _ = try pass.applyAt(data, at);
            }
            return;
        }
        var at: usize = 0;
        while (at < buffer.len) at = at: {
            if (lookup.is_within) pass.within = buffer.items[at].syllable;
            break :at (if (pass.takesPart(at)) try pass.applyAt(data, at) else null) orelse at + 1;
        };
    }

    /// The type of a lookup, behind an extension that of what is there.
    fn kindOf(data: []const u8) Error!u16 {
        const said = try u16At(data, 0);
        if (said != 7 or try u16At(data, 4) == 0) return said;
        return u16At(data, @as(usize, try u16At(data, 6)) + 2);
    }

    /// The type of lookup `number`; 0 for one that the font has not got.
    pub fn typeOf(self: *const Rules, number: u16) u16 {
        return kindOf(self.lookupAt(number) catch return 0) catch 0;
    }

    /// Whether `lookup` would make something of these letters, if they stood alone. `alone`: only where it asks for nothing around them.
    pub fn wouldApply(self: *const Rules, lookup: Lookup, glyphs: []const u16, alone: bool) bool {
        return self.would(lookup.number, glyphs, alone) catch false;
    }

    fn would(self: *const Rules, number: u16, glyphs: []const u16, alone: bool) Error!bool {
        const data = try self.lookupAt(number);
        for (0..try u16At(data, 4)) |i| {
            const kind, const table = try subtable(data, i, 7);
            if (try wouldBy(kind, table, glyphs, alone)) return true;
        }
        return false;
    }

    fn wouldBy(kind: u16, table: []const u8, glyphs: []const u16, alone: bool) Error!bool {
        const format = try u16At(table, 0);
        const place: usize = if (kind >= 5 and kind <= 6 and format == 3) 0 else try covered(try bytes.from(table, try u16At(table, 2)), glyphs[0]) orelse return false;
        switch (kind) {
            1, 2, 3, 8 => return glyphs.len == 1,
            4 => {
                const set = try bytes.from(table, try u16At(table, 6 + 2 * place));
                for (0..try u16At(set, 0)) |i| {
                    const ligature = try bytes.from(set, try u16At(set, 2 + 2 * i));
                    if (try u16At(ligature, 2) == glyphs.len and try areAll(.{ .glyphs = try bytes.from(ligature, 4) }, glyphs[1..], 0)) return true;
                }
                return false;
            },
            5, 6 => {
                const is_chained = kind == 6;
                if (format == 3) {
                    const rule = try Rule.of(table, 2, if (is_chained) .chained_coverages else .coverages);
                    return rule.input_count == glyphs.len and (!alone or rule.isAlone()) and try areAll(.{ .coverages = .{ .data = rule.input, .table = table } }, glyphs, 0);
                }
                const classes: ?[]const u8 = if (format == 2) try bytes.from(table, try u16At(table, if (is_chained) 6 else 4)) else null;
                const row: usize = if (classes) |own| try classIn(own, glyphs[0]) else place;
                const sets: usize = if (format != 2) 4 else if (is_chained) 10 else 6;
                if (row >= try u16At(table, sets)) return false;
                const at = try u16At(table, sets + 2 + 2 * row);
                if (at == 0) return false;
                const set = try bytes.from(table, at);
                for (0..try u16At(set, 0)) |i| {
                    const rule = try Rule.of(try bytes.from(set, try u16At(set, 2 + 2 * i)), 0, if (is_chained) .chained else .plain);
                    if (rule.input_count != glyphs.len or (alone and !rule.isAlone())) continue;
                    const values: Values = if (classes) |own| .{ .classes = .{ .data = rule.input, .table = own } } else .{ .glyphs = rule.input };
                    if (try areAll(values, glyphs[1..], 0)) return true;
                }
                return false;
            },
            else => return false,
        }
    }

    fn areAll(values: Values, glyphs: []const u16, first: usize) Error!bool {
        for (glyphs, first..) |glyph, i| if (!try values.fits(glyph, i)) return false;
        return true;
    }
};

/// Subtable `i` of a lookup and its type, behind the extension that it may be.
fn subtable(lookup: []const u8, i: usize, extension: u16) Error!struct { u16, []const u8 } {
    const table = try bytes.from(lookup, try u16At(lookup, 6 + 2 * i));
    const kind = try u16At(lookup, 0);
    if (kind != extension) return .{ kind, table };
    return .{ try u16At(table, 2), try bytes.from(table, try u32At(table, 4)) };
}

/// What a rule asks of the letters one after the other: 16 bits for each.
const Values = union(enum) {
    glyphs: []const u8,
    classes: struct { data: []const u8, table: []const u8 },
    /// By where their coverages begin in `table`.
    coverages: struct { data: []const u8, table: []const u8 },

    fn fits(self: Values, glyph: u16, i: usize) Error!bool {
        return switch (self) {
            .glyphs => |data| try u16At(data, 2 * i) == glyph,
            .classes => |own| try classIn(own.table, glyph) == try u16At(own.data, 2 * i),
            .coverages => |own| try covered(try bytes.from(own.table, try u16At(own.data, 2 * i)), glyph) != null,
        };
    }
};

/// One rule of a contextual lookup: what stands before the letters, what they are, what is behind them, and which lookups are for which of them.
const Rule = struct {
    before: []const u8 = &.{},
    before_count: usize = 0,
    /// Without the first letter where that was found by the table's coverage.
    input: []const u8,
    input_count: usize,
    after: []const u8 = &.{},
    after_count: usize = 0,
    actions: []const u8,
    action_count: usize,

    const Form = enum { plain, chained, coverages, chained_coverages };

    fn of(data: []const u8, start: usize, form: Form) Error!Rule {
        var at = start;
        var self: Rule = .{ .input = &.{}, .input_count = 0, .actions = &.{}, .action_count = 0 };
        const has_all = form == .coverages or form == .chained_coverages;
        if (form == .chained or form == .chained_coverages) {
            self.before_count = try u16At(data, at);
            self.before = try bytes.some(data, at + 2, 2 * self.before_count);
            at += 2 + self.before.len;
        }
        self.input_count = try u16At(data, at);
        if (self.input_count == 0) return error.BadFont;
        at += 2;
        if (form == .plain or form == .coverages) {
            self.action_count = try u16At(data, at);
            at += 2;
        }
        self.input = try bytes.some(data, at, 2 * (self.input_count - @intFromBool(!has_all)));
        at += self.input.len;
        if (form == .chained or form == .chained_coverages) {
            self.after_count = try u16At(data, at);
            self.after = try bytes.some(data, at + 2, 2 * self.after_count);
            at += 2 + self.after.len;
            self.action_count = try u16At(data, at);
            at += 2;
        }
        self.actions = try bytes.some(data, at, 4 * self.action_count);
        return self;
    }

    fn isAlone(self: *const Rule) bool {
        return self.before_count == 0 and self.after_count == 0;
    }
};

/// A lookup on its way over the letters.
const Pass = struct {
    rules: *const Rules,
    buffer: *Buffer,
    mask: u32,
    past_joiners: bool,
    past_non_joiners: bool,
    /// The one syllable that it looks at.
    within: ?u8 = null,
    flags: u16 = 0,
    mark_set: u16 = 0,
    depth: u8 = 0,

    const most_depth = 16;
    /// A rule for more letters than that is for none.
    const most_letters = 64;

    /// OpenType's lookup flags.
    const ignore_bases = 2;
    const ignore_ligatures = 4;
    const ignore_marks = 8;
    const uses_mark_set = 0x10;

    fn enter(self: *Pass, lookup: []const u8) Error!void {
        self.flags = try u16At(lookup, 2);
        self.mark_set = if (self.flags & uses_mark_set != 0) try u16At(lookup, 6 + 2 * @as(usize, try u16At(lookup, 4))) else 0;
    }

    fn takesPart(self: *const Pass, at: usize) bool {
        const item = &self.buffer.items[at];
        return item.mask & self.mask != 0 and self.isSeen(item, self.flags);
    }

    /// Whether the lookup looks at `item` at all.
    fn isSeen(self: *const Pass, item: *const Item, flags: u16) bool {
        return switch (item.class) {
            .none => true,
            .base => flags & ignore_bases == 0,
            .ligature => flags & ignore_ligatures == 0,
            .mark => {
                if (flags & ignore_marks != 0) return false;
                if (flags & uses_mark_set != 0) return self.rules.classes.isInSet(self.mark_set, item.glyph) catch false;
                return flags & 0xFF00 == 0 or flags >> 8 == item.mark_class;
            },
        };
    }

    const Around = enum { input, context };
    const Found = enum { yes, no, past };

    /// Whether `item` is the next one that a rule looks at, and `values`' `i`th (null: any).
    fn found(self: *const Pass, item: *const Item, flags: u16, around: Around, values: ?Values, i: usize) Error!Found {
        if (self.within) |own| if (item.syllable != own) return .no;
        if (!self.isSeen(item, flags)) return .past;
        const may_pass = item.joiner != .no and !item.is_substituted and switch (item.joiner) {
            .no => false,
            .joiner => around == .context or self.past_joiners,
            .non_joiner => self.rules.kind == .places or (around == .context and self.past_non_joiners),
        };
        const fits: enum { yes, no, maybe } = if (around == .input and item.mask & self.mask == 0) .no else if (values) |own| (if (try own.fits(item.glyph, i)) .yes else .no) else .maybe;
        if (fits == .yes or (fits == .maybe and !may_pass)) return .yes;
        return if (may_pass) .past else .no;
    }

    /// The next letter behind `at` that is the `i`th of `values`; null where another one stands there.
    fn next(self: *const Pass, at: usize, around: Around, values: ?Values, i: usize) Error!?usize {
        var there = at + 1;
        while (there < self.buffer.len) : (there += 1) {
            try self.buffer.step(1);
            switch (try self.found(&self.buffer.items[there], self.flags, around, values, i)) {
                .yes => return there,
                .no => return null,
                .past => {},
            }
        }
        return null;
    }

    fn before(self: *const Pass, at: usize, flags: u16, around: Around, values: ?Values, i: usize) Error!?usize {
        var there = at;
        while (there != 0) {
            there -= 1;
            try self.buffer.step(1);
            switch (try self.found(&self.buffer.items[there], flags, around, values, i)) {
                .yes => return there,
                .no => return null,
                .past => {},
            }
        }
        return null;
    }

    /// Where the lookup goes on where it did something at `at`; null where it did not.
    fn applyAt(self: *Pass, lookup: []const u8, at: usize) Error!?usize {
        const extension: u16 = if (self.rules.kind == .shapes) 7 else 9;
        for (0..try u16At(lookup, 4)) |i| {
            try self.buffer.step(1);
            const kind, const table = try subtable(lookup, i, extension);
            const after = (if (self.rules.kind == .shapes) self.shape(kind, table, at) else self.put(kind, table, at)) catch |err| {
                if (self.buffer.steps == 0) return err;
                continue;
            };
            if (after) |place| return place;
        }
        return null;
    }

    // ---- GSUB ----

    fn shape(self: *Pass, kind: u16, table: []const u8, at: usize) Error!?usize {
        if (kind == 5 or kind == 6) return self.inContext(table, at, kind == 6);
        const format = try u16At(table, 0);
        const glyph = self.buffer.items[at].glyph;
        const place = try covered(try bytes.from(table, try u16At(table, 2)), glyph) orelse return null;
        switch (kind) {
            1 => {
                const other = if (format == 1) glyph +% try u16At(table, 4) else other: {
                    if (place >= try u16At(table, 4)) return null;
                    break :other try u16At(table, 6 + 2 * place);
                };
                self.replace(at, other, .none, .{});
                return at + 1;
            },
            2 => {
                if (place >= try u16At(table, 4)) return null;
                return try self.multiply(try bytes.from(table, try u16At(table, 6 + 2 * place)), at);
            },
            3 => {
                if (place >= try u16At(table, 4)) return null;
                const set = try bytes.from(table, try u16At(table, 6 + 2 * place));
                if (try u16At(set, 0) == 0) return null;
                self.replace(at, try u16At(set, 2), .none, .{});
                return at + 1;
            },
            4 => {
                if (place >= try u16At(table, 4)) return null;
                const set = try bytes.from(table, try u16At(table, 6 + 2 * place));
                for (0..try u16At(set, 0)) |i| {
                    const ligature = try bytes.from(set, try u16At(set, 2 + 2 * i));
                    const count: usize = try u16At(ligature, 2);
                    if (count == 0) continue;
                    if (count == 1) {
                        self.replace(at, try u16At(ligature, 0), .none, .{});
                        return at + 1;
                    }
                    var places: [most_letters]usize = undefined;
                    if (try self.input(at, count, .{ .glyphs = try bytes.some(ligature, 4, 2 * (count - 1)) }, &places)) return self.ligate(try u16At(ligature, 0), places[0..count]);
                }
                return null;
            },
            8 => {
                // The one letter, by what is around it, from the last one on.
                if (self.depth != 0) return null;
                const before_count: usize = try u16At(table, 4);
                const after_at = 6 + 2 * before_count;
                const after_count: usize = try u16At(table, after_at);
                const others = after_at + 2 + 2 * after_count;
                if (place >= try u16At(table, others)) return null;
                if (!try self.isAround(at, at, .{
                    .before = .{ .coverages = .{ .data = try bytes.some(table, 6, 2 * before_count), .table = table } },
                    .before_count = before_count,
                    .after = .{ .coverages = .{ .data = try bytes.some(table, after_at + 2, 2 * after_count), .table = table } },
                    .after_count = after_count,
                })) return null;
                self.replace(at, try u16At(table, others + 2 + 2 * place), .none, .{});
                return at + 1;
            },
            else => return null,
        }
    }

    /// `guess`: what it is where the font says nothing of its letters.
    fn replace(self: *Pass, at: usize, glyph: u16, guess: Class, how: struct { ligated: bool = false, component: bool = false }) void {
        const item = &self.buffer.items[at];
        item.glyph = glyph;
        item.is_substituted = true;
        // (Of a ligature and a letter that was made of one the last one counts.)
        if (how.ligated) {
            item.is_ligated = true;
            item.is_multiplied = false;
        }
        if (how.component) item.is_multiplied = true;
        const classes = &self.rules.classes;
        if (classes.hasClasses()) classes.tell(item) else if (guess != .none) item.class = guess;
    }

    fn multiply(self: *Pass, sequence: []const u8, at: usize) Error!?usize {
        const count: usize = try u16At(sequence, 0);
        if (count == 0) {
            self.buffer.remove(at);
            return at;
        }
        if (count == 1) {
            self.replace(at, try u16At(sequence, 2), .none, .{});
            return at + 1;
        }
        const own = self.buffer.items[at];
        const others = try bytes.some(sequence, 2, 2 * count);
        for (0..count) |i| {
            if (i != 0) try self.buffer.insert(at + i, own);
            if (own.ligature == 0) {
                self.buffer.items[at + i].part = @intCast(@min(i, 255));
                self.buffer.items[at + i].is_whole = false;
            }
            self.replace(at + i, try u16At(others, 2 * i), if (own.class == .ligature) .base else .none, .{ .component = true });
        }
        return at + count;
    }

    /// Where the `count` letters of a rule stand whose first one is at `at`, and `values` the others.
    fn input(self: *Pass, at: usize, count: usize, values: Values, places: *[most_letters]usize) Error!bool {
        places[0] = at;
        if (count > most_letters) return false;
        const items = &self.buffer.items;
        const first = &items[at];
        var may_skip_base: ?bool = null;
        for (1..count) |i| {
            places[i] = try self.next(places[i - 1], .input, values, i - 1) orelse return false;
            const other = &items[places[i]];
            if (first.ligature != 0 and first.partOf() != 0) {
                // Letters on one part of a ligature may be joined, but not those of two parts, unless the ligature is one that is looked past.
                if (first.ligature == other.ligature and first.partOf() == other.partOf()) continue;
                if (may_skip_base == null) {
                    var j = at;
                    may_skip_base = while (j != 0 and items[j - 1].ligature == first.ligature) {
                        j -= 1;
                        if (items[j].partOf() == 0) break !self.isSeen(&items[j], self.flags);
                    } else false;
                }
                if (!may_skip_base.?) return false;
            } else if (other.ligature != 0 and other.partOf() != 0 and other.ligature != first.ligature) return false;
        }
        return true;
    }

    /// The letters at `places` are one from here on. Marks between them stay behind it, and it is known which part of it each is on.
    fn ligate(self: *Pass, glyph: u16, places: []const usize) usize {
        const items = &self.buffer.items;
        const first = &items[places[0]];
        var is_of_marks = first.class == .mark;
        var is_of_base = first.class == .base;
        var all_parts: usize = 0;
        for (places, 0..) |place, i| {
            all_parts += items[place].parts();
            if (i != 0 and items[place].class != .mark) {
                is_of_marks = false;
                is_of_base = false;
            }
        }
        const is_ligature = !is_of_marks and !is_of_base;
        const number: u8 = if (is_ligature) self.buffer.newLigature() else 0;
        var last = first.ligature;
        var last_parts: usize = first.parts();
        var so_far = last_parts;
        if (is_ligature) {
            first.ligature = number;
            first.part = @intCast(@min(all_parts, 255));
            first.is_whole = true;
        }
        self.replace(places[0], glyph, if (is_ligature) .ligature else .none, .{ .ligated = true });
        for (places[1..], places[0 .. places.len - 1]) |place, one_before| {
            if (is_ligature) for (items[one_before + 1 .. place]) |*between| belong(between, number, so_far, last_parts);
            last = items[place].ligature;
            last_parts = if (items[place].is_whole) items[place].part else 1;
            so_far += last_parts;
        }
        if (!is_of_marks and last != 0) for (items[places[places.len - 1] + 1 .. self.buffer.len]) |*behind| {
            if (behind.ligature != last or behind.partOf() == 0) break;
            belong(behind, number, so_far, last_parts);
        };
        var i = places.len;
        while (i > 1) {
            i -= 1;
            self.buffer.remove(places[i]);
        }
        return places[places.len - 1] + 1 - (places.len - 1);
    }

    /// `mark` is on the ligature `number` now: on the part that it was on of the last `parts` of the `so_far` that are read.
    fn belong(mark: *Item, number: u8, so_far: usize, parts: usize) void {
        const own: usize = if (mark.partOf() == 0) parts else mark.partOf();
        mark.ligature = number;
        mark.part = @intCast(@min(255, so_far - parts + @min(own, parts)));
        mark.is_whole = false;
    }

    // ---- Both ----

    const Surroundings = struct { before: Values, before_count: usize, after: Values, after_count: usize };

    /// Whether what a rule asks for stands before `first` and behind `last`.
    fn isAround(self: *Pass, first: usize, last: usize, asked: Surroundings) Error!bool {
        var at = first;
        for (0..asked.before_count) |i| at = try self.before(at, self.flags, .context, asked.before, i) orelse return false;
        at = last;
        for (0..asked.after_count) |i| at = try self.next(at, .context, asked.after, i) orelse return false;
        return true;
    }

    fn inContext(self: *Pass, table: []const u8, at: usize, is_chained: bool) Error!?usize {
        const glyph = self.buffer.items[at].glyph;
        var places: [most_letters]usize = undefined;
        const format = try u16At(table, 0);
        if (format == 3) {
            const rule = try Rule.of(table, 2, if (is_chained) .chained_coverages else .coverages);
            const all: Values = .{ .coverages = .{ .data = rule.input, .table = table } };
            if (!try all.fits(glyph, 0)) return null;
            if (!try self.input(at, rule.input_count, .{ .coverages = .{ .data = rule.input[2..], .table = table } }, &places)) return null;
            if (!try self.isAround(at, places[rule.input_count - 1], .{
                .before = .{ .coverages = .{ .data = rule.before, .table = table } },
                .before_count = rule.before_count,
                .after = .{ .coverages = .{ .data = rule.after, .table = table } },
                .after_count = rule.after_count,
            })) return null;
            return try self.act(&rule, &places);
        }
        if (format != 1 and format != 2) return null;
        const place = try covered(try bytes.from(table, try u16At(table, 2)), glyph) orelse return null;
        const by_class = format == 2;
        const own_classes = if (by_class) try bytes.from(table, try u16At(table, if (is_chained) 6 else 4)) else &.{};
        const row: usize = if (by_class) try classIn(own_classes, glyph) else place;
        const sets: usize = if (!by_class) 4 else if (is_chained) 10 else 6;
        if (row >= try u16At(table, sets)) return null;
        const set_at = try u16At(table, sets + 2 + 2 * row);
        if (set_at == 0) return null;
        const set = try bytes.from(table, set_at);
        const classes_before = if (by_class and is_chained) try bytes.from(table, try u16At(table, 4)) else &.{};
        const classes_after = if (by_class and is_chained) try bytes.from(table, try u16At(table, 8)) else &.{};
        for (0..try u16At(set, 0)) |i| {
            try self.buffer.step(1);
            const rule = try Rule.of(try bytes.from(set, try u16At(set, 2 + 2 * i)), 0, if (is_chained) .chained else .plain);
            if (!try self.input(at, rule.input_count, if (by_class) .{ .classes = .{ .data = rule.input, .table = own_classes } } else .{ .glyphs = rule.input }, &places)) continue;
            if (is_chained and !try self.isAround(at, places[rule.input_count - 1], .{
                .before = if (by_class) .{ .classes = .{ .data = rule.before, .table = classes_before } } else .{ .glyphs = rule.before },
                .before_count = rule.before_count,
                .after = if (by_class) .{ .classes = .{ .data = rule.after, .table = classes_after } } else .{ .glyphs = rule.after },
                .after_count = rule.after_count,
            })) continue;
            return try self.act(&rule, &places);
        }
        return null;
    }

    /// The lookups of `rule` for its letters at `places`, one after the other. Behind which letter it goes on.
    fn act(self: *Pass, rule: *const Rule, places: *[most_letters]usize) Error!usize {
        var count = rule.input_count;
        var end = places[count - 1] + 1;
        for (0..rule.action_count) |i| {
            const which: usize = try u16At(rule.actions, 4 * i);
            if (which >= count or places[which] >= self.buffer.len) continue;
            const before_len = self.buffer.len;
            if (!try self.recurse(try u16At(rule.actions, 4 * i + 2), places[which])) continue;
            if (self.buffer.len == before_len) continue;
            var more = @as(isize, @intCast(self.buffer.len)) - @as(isize, @intCast(before_len));
            end = @intCast(@max(@as(isize, @intCast(end)) + more, @as(isize, @intCast(places[which]))));
            var after = which + 1;
            if (more > 0) {
                if (count + @as(usize, @intCast(more)) > most_letters) break;
                std.mem.copyBackwards(usize, places[after + @as(usize, @intCast(more)) .. count + @as(usize, @intCast(more))], places[after..count]);
                count += @intCast(more);
                after += @intCast(more);
            } else {
                // (No more than are behind it.)
                more = @max(more, @as(isize, @intCast(after)) - @as(isize, @intCast(count)));
                const gone: usize = @intCast(-more);
                std.mem.copyForwards(usize, places[after .. count - gone], places[after + gone .. count]);
                count -= gone;
            }
            for (which + 1..after) |j| places[j] = places[j - 1] + 1;
            for (places[after..count]) |*place| place.* = @intCast(@max(0, @as(isize, @intCast(place.*)) + more));
        }
        return @min(end, self.buffer.len);
    }

    fn recurse(self: *Pass, number: u16, at: usize) Error!bool {
        if (self.depth == most_depth) return false;
        try self.buffer.step(1);
        const lookup = self.rules.lookupAt(number) catch return false;
        var inner = self.*;
        inner.depth += 1;
        inner.enter(lookup) catch return false;
        // (Which lookup asks for it says for which letters it is.)
        if (!inner.isSeen(&self.buffer.items[at], inner.flags)) return false;
        return try inner.applyAt(lookup, at) != null;
    }

    // ---- GPOS ----

    fn put(self: *Pass, kind: u16, table: []const u8, at: usize) Error!?usize {
        if (kind == 7 or kind == 8) return self.inContext(table, at, kind == 8);
        const items = &self.buffer.items;
        const format = try u16At(table, 0);
        const place = try covered(try bytes.from(table, try u16At(table, 2)), items[at].glyph) orelse return null;
        switch (kind) {
            1 => {
                const says = try u16At(table, 4);
                if (format == 2 and place >= try u16At(table, 6)) return null;
                try self.move(&items[at], says, table, if (format == 1) 6 else 8 + place * sizeOf(says));
                return at + 1;
            },
            2 => {
                const other = try self.next(at, .input, null, 0) orelse return null;
                const first = try u16At(table, 4);
                const second = try u16At(table, 6);
                const size = sizeOf(first) + sizeOf(second);
                var base = table;
                var record: usize = undefined;
                if (format == 1) {
                    if (place >= try u16At(table, 8)) return null;
                    base = try bytes.from(table, try u16At(table, 10 + 2 * place));
                    var least: usize = 0;
                    var most: usize = try u16At(base, 0);
                    record = while (least < most) {
                        const middle = (least + most) / 2;
                        const row = 2 + middle * (2 + size);
                        const glyph = try u16At(base, row);
                        if (glyph == items[other].glyph) break row + 2;
                        if (glyph < items[other].glyph) least = middle + 1 else most = middle;
                    } else return null;
                } else if (format == 2) {
                    const one = try classIn(try bytes.from(table, try u16At(table, 8)), items[at].glyph);
                    const two = try classIn(try bytes.from(table, try u16At(table, 10)), items[other].glyph);
                    const twos: usize = try u16At(table, 14);
                    if (one >= try u16At(table, 12) or two >= twos) return null;
                    record = 16 + (one * twos + two) * size;
                } else return null;
                try self.move(&items[at], first, base, record);
                try self.move(&items[other], second, base, record + sizeOf(first));
                return if (second != 0) other + 1 else other;
            },
            3 => {
                if (format != 1) return null;
                const enters = try u16At(table, 6 + 4 * place);
                if (enters == 0) return null;
                const other = try self.before(at, self.flags, .input, null, 0) orelse return null;
                const leaves = try u16At(table, 8 + 4 * @as(usize, try covered(try bytes.from(table, try u16At(table, 2)), items[other].glyph) orelse return null));
                if (leaves == 0) return null;
                self.tie(other, at, try self.pointAt(table, leaves), try self.pointAt(table, enters));
                return at + 1;
            },
            4, 5 => {
                if (format != 1) return null;
                const bases = try bytes.from(table, try u16At(table, 4));
                // The nearest letter before it that is no mark. (Of several that one letter became the first one, or one that the table has.)
                var there = at;
                const under = while (there != 0) {
                    there -= 1;
                    try self.buffer.step(1);
                    if (try self.found(&items[there], ignore_marks, .input, null, 0) != .yes) continue;
                    if (self.isFirstOfMany(there) or try covered(bases, items[there].glyph) != null) break there;
                } else return null;
                const row = try covered(bases, items[under].glyph) orelse return null;
                const rows = try bytes.from(table, try u16At(table, 10));
                if (row >= try u16At(rows, 0)) return null;
                if (kind == 4) return try self.stand(table, place, rows, row, under, at);
                const own = try bytes.from(rows, try u16At(rows, 2 + 2 * row));
                const count: usize = try u16At(own, 0);
                if (count == 0) return null;
                const is_its = items[under].ligature != 0 and items[under].ligature == items[at].ligature and items[at].partOf() > 0;
                return try self.stand(table, place, own, if (is_its) @min(count, items[at].partOf()) - 1 else count - 1, under, at);
            },
            6 => {
                if (format != 1) return null;
                const under = try self.before(at, self.flags & ~@as(u16, ignore_bases | ignore_ligatures | ignore_marks), .input, null, 0) orelse return null;
                const own = &items[at];
                const other = &items[under];
                if (other.class != .mark) return null;
                const is_good = if (own.ligature == other.ligature) own.ligature == 0 or own.partOf() == other.partOf() else (own.ligature != 0 and own.partOf() == 0) or (other.ligature != 0 and other.partOf() == 0);
                if (!is_good) return null;
                const row = try covered(try bytes.from(table, try u16At(table, 4)), other.glyph) orelse return null;
                const rows = try bytes.from(table, try u16At(table, 10));
                if (row >= try u16At(rows, 0)) return null;
                return try self.stand(table, place, rows, row, under, at);
            },
            else => return null,
        }
    }

    fn isFirstOfMany(self: *const Pass, at: usize) bool {
        const item = &self.buffer.items[at];
        if (!item.is_multiplied or item.partOf() == 0 or at == 0) return true;
        const other = &self.buffer.items[at - 1];
        return other.class == .mark or !other.is_multiplied or other.ligature != item.ligature or item.partOf() != other.partOf() +| 1;
    }

    /// The mark at `at`, the `place`th of `table`'s, stands with its point on that of row `row` in `rows`, which are of the letter at `under`.
    fn stand(self: *Pass, table: []const u8, place: usize, rows: []const u8, row: usize, under: usize, at: usize) Error!?usize {
        const classes: usize = try u16At(table, 6);
        const marks = try bytes.from(table, try u16At(table, 8));
        if (place >= try u16At(marks, 0)) return null;
        const class: usize = try u16At(marks, 2 + 4 * place);
        if (class >= classes) return null;
        const there = try u16At(rows, 2 + 2 * (row * classes + class));
        if (there == 0) return null;
        const a = try self.pointAt(rows, there);
        const b = try self.pointAt(marks, try u16At(marks, 4 + 4 * place));
        const item = &self.buffer.items[at];
        item.x = a[0] - b[0];
        // (As high as that one is now, and not where it goes later.)
        item.y = (a[1] - b[1]) +| self.heightOf(under);
        item.under = @intCast(under);
        item.tied = null;
        return at + 1;
    }

    fn heightOf(self: *const Pass, at: usize) i32 {
        const items = self.buffer.items[0..self.buffer.len];
        var all = items[at].y;
        var there = at;
        for (0..items.len) |_| {
            there = items[there].tied orelse break;
            all +|= items[there].y;
        }
        return all;
    }

    /// The stroke of the letter at `before` leaves it where that of the one at `at` begins.
    fn tie(self: *Pass, first: usize, second: usize, leaves: [2]i32, enters: [2]i32) void {
        const items = self.buffer.items[0..self.buffer.len];
        if (self.rules.to_left) {
            const by = leaves[0] +| items[first].x;
            items[first].advance -|= by;
            items[first].x -|= by;
            items[second].advance = enters[0] +| items[second].x;
        } else {
            items[first].advance = leaves[0] +| items[first].x;
            const by = enters[0] +| items[second].x;
            items[second].advance -|= by;
            items[second].x -|= by;
        }
        // (The one that keeps its height is the last, where the lookup says so, and else the first.)
        const is_last = self.flags & 1 != 0;
        const child, const parent = if (is_last) .{ first, second } else .{ second, first };
        turnTies(items, child, parent, 0);
        items[child].tied = @intCast(parent);
        items[child].under = null;
        items[child].y = if (is_last) enters[1] - leaves[1] else leaves[1] - enters[1];
        if (items[parent].tied == @as(u8, @intCast(child))) {
            items[parent].tied = null;
            items[parent].y = 0;
        }
    }

    /// What `at` was tied to hangs on it from now on.
    fn turnTies(items: []Item, at: usize, new: usize, depth: usize) void {
        const other = items[at].tied orelse return;
        items[at].tied = null;
        if (other == new or depth == most_letters) return;
        turnTies(items, other, new, depth + 1);
        items[other].y = 0 -| items[at].y;
        items[other].tied = @intCast(at);
    }

    fn pointAt(self: *const Pass, table: []const u8, at: usize) Error![2]i32 {
        var out: [2]i32 = .{ try i16At(table, at + 2), try i16At(table, at + 4) };
        if (try u16At(table, at) == 3) for (&out, [2]usize{ 6, 8 }) |*side, where| {
            const device = try u16At(table, at + where);
            if (device != 0) side.* += try self.delta(table, at + device);
        };
        return out;
    }

    /// What the axes of a variable font add to a number whose device table is at `at`.
    fn delta(self: *const Pass, table: []const u8, at: usize) Error!i32 {
        const moved = self.rules.moved orelse return 0;
        if (try u16At(table, at + 4) != 0x8000) return 0;
        return @intFromFloat(@round(std.math.clamp(moved.store.delta(moved.place, try u16At(table, at), try u16At(table, at + 2)) catch 0, -1e6, 1e6)));
    }

    /// How many bytes a value record has that says these.
    fn sizeOf(says: u16) usize {
        return 2 * @as(usize, @popCount(says & 0xFF));
    }

    /// The value record at `at`, whose device tables are counted from the beginning of `table`.
    fn move(self: *const Pass, item: *Item, says: u16, table: []const u8, at: usize) Error!void {
        var place = at;
        const sides = [4]*i32{ &item.x, &item.y, &item.advance, &item.down };
        for (sides, 0..) |side, i| if (says & @as(u16, 1) << @intCast(i) != 0) {
            const value = try i16At(table, place);
            side.* +|= value;
            place += 2;
        };
        for (sides, 4..) |side, i| if (says & @as(u16, 1) << @intCast(i) != 0) {
            const device = try u16At(table, place);
            if (device != 0) side.* +|= try self.delta(table, device);
            place += 2;
        };
    }
};

/// Where each letter is from the beginning of the line that they are, when all are put: a mark is where the one is that it stands on.
pub fn settle(items: []Item) void {
    for (items, 0..) |*item, at| {
        settleHeight(items, at, 0);
        const under = item.under orelse continue;
        // (That one stands before it, and has its place already.)
        item.x +|= items[under].x;
        for (items[under..at]) |*between| item.x -|= between.advance;
    }
}

fn settleHeight(items: []Item, at: usize, depth: usize) void {
    const other = items[at].tied orelse return;
    items[at].tied = null;
    if (depth == Buffer.most) return;
    settleHeight(items, other, depth + 1);
    items[at].y +|= items[other].y;
}
