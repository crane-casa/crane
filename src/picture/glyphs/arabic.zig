//! Words of the scripts whose letters are joined - Arabic with Persian and Urdu, Syriac, N'Ko and Mandaic - in a font that has rules for them (GitHub #1588): which glyphs it has for a word, and where they stand.
//! Many fonts have more for a letter than one other glyph for each of its four shapes: a letter without its dots and the dots behind it, a shape for what stands two letters on, a whole word as one glyph,
//! and more or less room between two of them. joining.zig has the shapes that are one for one, and rules.zig what a rule does.
//!
//! The states that a letter is in between those beside it, the features and their order are translated from HarfBuzz, with changes (src/hb-ot-shaper-arabic.cc and src/hb-ot-shape.cc of
//! https://github.com/harfbuzz/harfbuzz at 15.2.0; THIRD_PARTY_NOTICES.md, "HarfBuzz's shapers"). Left out: the strokes that a font has to make a word longer (`stch`), the letters of one language alone (`locl`
//! of Urdu and its kin), and fonts without rules that have the shapes as characters of their own.

const std = @import("std");
const joining = @import("joining.zig");
const marks = @import("arabic_marks.zig");
const rules = @import("rules.zig");
const Moved = @import("marks.zig").Moved;
const Allocator = std.mem.Allocator;

pub const Buffer = rules.Buffer;

/// So many characters are shaped together at the most: each may become more than one glyph (`Buffer.most`), and words are shorter.
pub const most = 44;

/// The shapes of a letter, each a feature of the font, in the order that they are asked for.
const Shape = enum(u3) {
    isol,
    fina,
    fin2,
    fin3,
    medi,
    med2,
    init,

    fn mask(self: Shape) u32 {
        return @as(u32, 2) << @backingInt(self);
    }

    const all = blk: {
        var out: u32 = 0;
        for (std.enums.values(Shape)) |own| out |= own.mask();
        break :blk out;
    };
};

/// How a letter is joined, for the table below: an alaph and a dalath of Syriac have shapes of their own by what is beside them.
const Column = enum(u3) { none, before_it_not, behind_it_not, both, alaph, dalath };

/// By how the letters so far ended and what comes: the shape that the letter before gets now, that of the letter itself, and how it ends with it.
const states = [7][6]struct { ?Shape, ?Shape, u3 }{
    // What came before joins nothing.
    .{ .{ null, null, 0 }, .{ null, .isol, 2 }, .{ null, .isol, 1 }, .{ null, .isol, 2 }, .{ null, .isol, 1 }, .{ null, .isol, 6 } },
    // A letter that joins none behind it, or an alaph by itself.
    .{ .{ null, null, 0 }, .{ null, .isol, 2 }, .{ null, .isol, 1 }, .{ null, .isol, 2 }, .{ null, .fin2, 5 }, .{ null, .isol, 6 } },
    // One that would, and is joined to none before it.
    .{ .{ null, null, 0 }, .{ null, .isol, 2 }, .{ .init, .fina, 1 }, .{ .init, .fina, 3 }, .{ .init, .fina, 4 }, .{ .init, .fina, 6 } },
    // One that would, and is joined to the one before it.
    .{ .{ null, null, 0 }, .{ null, .isol, 2 }, .{ .medi, .fina, 1 }, .{ .medi, .fina, 3 }, .{ .medi, .fina, 4 }, .{ .medi, .fina, 6 } },
    // An alaph that is joined.
    .{ .{ null, null, 0 }, .{ null, .isol, 2 }, .{ .med2, .isol, 1 }, .{ .med2, .isol, 2 }, .{ .med2, .fin2, 5 }, .{ .med2, .isol, 6 } },
    // An alaph behind a letter that joins none.
    .{ .{ null, null, 0 }, .{ null, .isol, 2 }, .{ .isol, .isol, 1 }, .{ .isol, .isol, 2 }, .{ .isol, .fin2, 5 }, .{ .isol, .isol, 6 } },
    // A dalath or a rish.
    .{ .{ null, null, 0 }, .{ null, .isol, 2 }, .{ null, .isol, 1 }, .{ null, .isol, 2 }, .{ null, .fin3, 5 }, .{ null, .isol, 6 } },
};

fn columnOf(character: u21) Column {
    return switch (character) {
        0x710 => .alaph,
        0x715, 0x716, 0x72A, 0x72F => .dalath,
        else => switch (joining.typeOf(character)) {
            'L' => .before_it_not,
            'R' => .behind_it_not,
            'D', 'C' => .both,
            else => .none,
        },
    };
}

const scripts = [_]*const [4]u8{ "arab", "syrc", "nko ", "mand" };
pub const script_count = scripts.len;

/// A letter of each that no font for it is without.
pub const probes = [script_count]u21{ 0x628, 0x712, 0x7CC, 0x841 };

/// Which script `character`, one of joining.zig's, is of, by its number.
pub fn scriptOf(character: u21) usize {
    return switch (character) {
        0x700...0x74F, 0x860...0x86F => 1,
        0x7C0...0x7FF => 2,
        0x840...0x85F => 3,
        else => 0,
    };
}

/// The rules of a font for one of the scripts.
pub const Shaper = struct {
    shapes: rules.Rules,
    places: ?rules.Rules,
    /// Those that give letters others, in their order, and from `moves_from` on those that move them.
    lookups: []const rules.Lookup,
    moves_from: u16,

    pub const Tables = struct { gsub: []const u8 = &.{}, gpos: []const u8 = &.{}, gdef: []const u8 = &.{}, moved: ?*const Moved = null };

    /// Null for a font that has no rules for script number `script`. The tables are borrowed.
    pub fn of(allocator: Allocator, tables: Tables, script: usize) Allocator.Error!?Shaper {
        const classes: rules.Classes = .{ .gdef = tables.gdef };
        const shapes: rules.Rules = .{ .table = tables.gsub, .classes = classes, .kind = .shapes, .to_left = true };
        const language = shapes.languageOf(scripts[script]) orelse return null;
        var all: std.ArrayList(rules.Lookup) = .empty;
        errdefer all.deinit(allocator);
        // "We apply features according to the Arabic spec, with pauses in between most." What one of these lines has is applied together, by the numbers of the lookups.
        const has_rclt = has: {
            var found = false;
            const Finder = struct {
                found: *bool,

                pub fn take(finder: @This(), _: u16) Allocator.Error!void {
                    finder.found.* = true;
                }
            };
            try shapes.eachLookup(language, "rclt", Finder{ .found = &found });
            break :has found;
        };
        try stage(&shapes, language, allocator, &all, &.{ null, "rtla" }, rules.everywhere, true);
        try stage(&shapes, language, allocator, &all, &.{ "ccmp", "locl" }, rules.everywhere, false);
        for (std.enums.values(Shape)) |form| try stage(&shapes, language, allocator, &all, &.{@tagName(form)[0..4]}, form.mask(), false);
        try stage(&shapes, language, allocator, &all, &.{"rlig"}, rules.everywhere, false);
        // (https://github.com/harfbuzz/harfbuzz/issues/1573: a font that has contextual shapes that it cannot do without has them together with the others.)
        if (has_rclt) {
            try stage(&shapes, language, allocator, &all, &.{ "calt", "liga", "clig", "mset", "rclt" }, rules.everywhere, false);
        } else {
            try stage(&shapes, language, allocator, &all, &.{"calt"}, rules.everywhere, false);
            try stage(&shapes, language, allocator, &all, &.{ "liga", "clig", "mset" }, rules.everywhere, false);
        }
        var self: Shaper = .{ .shapes = shapes, .places = null, .lookups = &.{}, .moves_from = @intCast(all.items.len) };
        if (tables.gpos.len != 0) {
            const places: rules.Rules = .{ .table = tables.gpos, .classes = classes, .kind = .places, .moved = tables.moved, .to_left = true };
            if (places.languageOf(scripts[script]) orelse places.languageOf("DFLT")) |its| {
                try stage(&places, its, allocator, &all, &.{ null, "abvm", "blwm", "curs", "kern", "dist", "rclt", "calt" }, rules.everywhere, true);
                try stage(&places, its, allocator, &all, &.{ "mark", "mkmk" }, rules.everywhere, false);
                // (All of it is one stage, by the numbers of the lookups; those of marks see the joiners.)
                sortByNumber(all.items[self.moves_from..]);
                self.places = places;
            }
        }
        self.lookups = try all.toOwnedSlice(allocator);
        return self;
    }

    /// Whether each shape of a letter is one glyph for another, which joining.zig has.
    pub fn isPlain(self: *const Shaper) bool {
        return for (self.lookups[0..self.moves_from]) |lookup| {
            if (lookup.mask & Shape.all != 0 and self.shapes.typeOf(lookup.number) != 1) break false;
        } else true;
    }

    pub fn deinit(self: *Shaper, allocator: Allocator) void {
        allocator.free(self.lookups);
        self.* = undefined;
    }

    fn sortByNumber(items: []rules.Lookup) void {
        // (A font may name the script and have nothing for it.)
        if (items.len < 2) return;
        for (1..items.len) |i| {
            const own = items[i];
            var j = i;
            while (j != 0 and items[j - 1].number > own.number) : (j -= 1) items[j] = items[j - 1];
            items[j] = own;
        }
    }

    /// The lookups of the features `tags` go behind `all`, by their numbers; null is the one that the script cannot do without. One that two of them have is there once.
    fn stage(own: *const rules.Rules, language: []const u8, allocator: Allocator, all: *std.ArrayList(rules.Lookup), tags: []const ?*const [4]u8, mask: u32, past_joiners: bool) Allocator.Error!void {
        const Taker = struct {
            allocator: Allocator,
            all: *std.ArrayList(rules.Lookup),
            from: usize,
            mask: u32,
            past_joiners: bool,

            pub fn take(taker: @This(), number: u16) Allocator.Error!void {
                var at = taker.all.items.len;
                while (at > taker.from and taker.all.items[at - 1].number > number) at -= 1;
                if (at > taker.from and taker.all.items[at - 1].number == number) return;
                if (taker.all.items.len >= 512) return;
                try taker.all.insert(taker.allocator, at, .{ .number = number, .mask = taker.mask, .past_joiners = taker.past_joiners, .past_non_joiners = true });
            }
        };
        const taker: Taker = .{ .allocator = allocator, .all = all, .from = all.items.len, .mask = mask, .past_joiners = past_joiners };
        for (tags) |tag| try own.eachLookup(language, tag, taker);
    }

    /// The glyphs that the font has for `characters`, letters of its script and what stands among them, in the order of the text: each with how far it takes the line on (which goes to the left), and in
    /// `syllable` the number of the character that it is of - of a ligature that of its first one. A joiner at either end stands for a letter beyond it. `reader.glyphOf(character)` is 0 for one that the font
    /// has not got, `reader.advanceOf(glyph)` how wide one is, in the font's units.
    pub fn shape(self: *const Shaper, reader: anytype, characters: []const u21, buffer: *Buffer) void {
        buffer.len = 0;
        const text = characters[0..@min(characters.len, most)];
        var masks: [most]u32 = undefined;
        shapesOf(text, masks[0..text.len]);
        for (text, masks[0..text.len], 0..) |character, mask, i| {
            var item: rules.Item = .{ .glyph = reader.glyphOf(character), .syllable = @intCast(i), .mask = rules.everywhere | mask };
            switch (character) {
                joining.joiner => item.joiner = .joiner,
                joining.non_joiner => item.joiner = .non_joiner,
                else => {},
            }
            self.shapes.classes.tell(&item);
            if (!self.shapes.classes.hasClasses()) item.class = if (joining.isTransparent(character)) .mark else .base;
            buffer.append(item);
        }
        orderMarks(text, buffer);
        putTogether(reader, text, buffer);
        for (self.lookups[0..self.moves_from]) |lookup| self.shapes.apply(lookup, buffer);
        for (buffer.all()) |*item| item.advance = reader.advanceOf(item.glyph);
        if (self.places) |*places| for (self.lookups[self.moves_from..]) |lookup| places.apply(lookup, buffer);
        // A mark takes no room, whatever the font says.
        for (buffer.all()) |*item| if (item.class == .mark) {
            item.advance = 0;
        };
        settle(buffer.all());
        // Nothing is seen of a joiner that did its work.
        var i = buffer.len;
        while (i != 0) {
            i -= 1;
            const item = &buffer.items[i];
            if (item.joiner != .no and !item.is_substituted) buffer.remove(i);
        }
    }

    /// rules.zig `settle` for a line that goes to the left: a mark is where the glyph is that it stands on. Each glyph is drawn from as far to the left of where the word begins, at its right, as all of them up to
    /// itself take the line on, and `x` from there.
    fn settle(items: []rules.Item) void {
        // (What that adds for a line that goes to the right is taken out again: how far the two are apart on it.)
        for (items, 0..) |*item, at| if (item.under) |under| {
            for (items[under..at]) |*between| item.x +|= between.advance;
            for (items[under + 1 .. at + 1]) |*between| item.x +|= between.advance;
        };
        rules.settle(items);
    }

    /// The marks of each letter in the order that a font wants them in (arabic_marks.zig).
    fn orderMarks(text: []const u21, buffer: *Buffer) void {
        const items = buffer.all();
        if (items.len < 2) return;
        for (1..items.len) |i| {
            const own = items[i];
            const character = text[own.syllable];
            if (marks.classOf(character) == 0) continue;
            var j = i;
            while (j != 0) : (j -= 1) {
                const other = text[items[j - 1].syllable];
                if (marks.classOf(other) == 0 or marks.placeOf(other) <= marks.placeOf(character)) break;
                items[j] = items[j - 1];
            }
            items[j] = own;
        }
    }

    /// A letter and a hamza or a madda on it that are one character too, where the font has that (Unicode's canonical compositions; HarfBuzz's src/hb-ot-shape-normalize.cc puts them together).
    fn putTogether(reader: anytype, text: []const u21, buffer: *Buffer) void {
        var i: usize = 1;
        while (i < buffer.len) {
            const item = &buffer.items[i - 1];
            const one: u21 = one: for (compositions) |row| {
                if (text[item.syllable] == row[0] and text[buffer.items[i].syllable] == row[1]) break :one row[2];
            } else 0;
            const glyph = if (one != 0) reader.glyphOf(one) else 0;
            if (glyph == 0) {
                i += 1;
                continue;
            }
            item.glyph = glyph;
            buffer.remove(i);
        }
    }

    const compositions = [_][3]u21{
        .{ 0x627, 0x653, 0x622 }, .{ 0x627, 0x654, 0x623 }, .{ 0x648, 0x654, 0x624 }, .{ 0x627, 0x655, 0x625 }, .{ 0x64A, 0x654, 0x626 },
        .{ 0x6D5, 0x654, 0x6C0 }, .{ 0x6C1, 0x654, 0x6C2 }, .{ 0x6D2, 0x654, 0x6D3 },
    };

    /// Which shape each of `text` has between those beside it.
    fn shapesOf(text: []const u21, masks: []u32) void {
        @memset(masks, 0);
        var state: u3 = 0;
        var before: ?usize = null;
        for (text, 0..) |character, i| {
            if (joining.isTransparent(character)) continue;
            const its_before, const own, const next = states[state][@backingInt(columnOf(character))];
            if (before) |at| if (its_before) |shape_of| {
                masks[at] = shape_of.mask();
            };
            if (own) |shape_of| masks[i] = shape_of.mask();
            before = i;
            state = next;
        }
    }

    /// How far each of `characters` takes the line on, into `each`, in the font's units. Those that one glyph stands for have an equal part of it each, but for marks, which have none. (So Chrome 160, Firefox 162 and Safari 27.3
    /// have the letters of a ligature, where the font does not say where they end.)
    pub fn widthsOf(self: *const Shaper, reader: anytype, characters: []const u21, each: []i32) void {
        var buffer: Buffer = .{};
        self.shape(reader, characters, &buffer);
        @memset(each, 0);
        var has_own: [most]bool = @splat(false);
        for (buffer.all()) |*item| {
            each[item.syllable] +|= item.advance;
            if (item.class != .mark or !joining.isTransparent(characters[item.syllable])) has_own[item.syllable] = true;
        }
        var from: usize = 0;
        const count = @min(characters.len, most);
        while (from < count) {
            var end = from + 1;
            var letters: i32 = 1;
            while (end < count and !has_own[end]) : (end += 1) {
                const is_letter = !joining.isTransparent(characters[end]) and characters[end] != joining.joiner and characters[end] != joining.non_joiner;
                letters += @intFromBool(is_letter);
            }
            if (letters > 1) {
                const all: i64 = each[from];
                var nth: i64 = 0;
                for (characters[from..end], each[from..end], 0..) |character, *own, k| {
                    const is_letter = k == 0 or (!joining.isTransparent(character) and character != joining.joiner and character != joining.non_joiner);
                    // (What a font says of all of them is an i32, and so is a part of it, but not so many times that.)
                    own.* = if (is_letter) @intCast(@divFloor(all * (nth + 1), letters) - @divFloor(all * nth, letters)) else 0;
                    nth += @intFromBool(is_letter);
                }
            }
            from = end;
        }
    }
};

test "each letter has its shape between those beside it" {
    const testing = std.testing;
    const Row = struct { []const u21, []const ?Shape };
    for ([_]Row{
        // A beh by itself, two, three; one behind an alef; and one behind a mark.
        .{ &.{0x628}, &.{.isol} },
        .{ &.{ 0x628, 0x628 }, &.{ .init, .fina } },
        .{ &.{ 0x628, 0x628, 0x628 }, &.{ .init, .medi, .fina } },
        .{ &.{ 0x627, 0x628 }, &.{ .isol, .isol } },
        .{ &.{ 0x628, 0x64E, 0x628 }, &.{ .init, null, .fina } },
        // What a joiner and a non-joiner stand for.
        .{ &.{ joining.joiner, 0x628, joining.joiner }, &.{ .init, .medi, .fina } },
        .{ &.{ 0x628, joining.non_joiner, 0x628 }, &.{ .isol, null, .isol } },
        // Syriac: an alaph behind a beth, behind a dalath, and by itself.
        .{ &.{ 0x712, 0x710 }, &.{ .init, .fina } },
        .{ &.{ 0x715, 0x710 }, &.{ .isol, .fin3 } },
        .{ &.{ 0x712, 0x710, 0x712 }, &.{ .init, .med2, .isol } },
    }, 0..) |row, n| {
        errdefer std.debug.print("row {d}\n", .{n});
        var masks: [4]u32 = undefined;
        Shaper.shapesOf(row[0], masks[0..row[0].len]);
        for (row[1], masks[0..row[0].len]) |wanted, is| try testing.expectEqual(if (wanted) |own| own.mask() else 0, is);
    }
    try testing.expectEqual(0, Shape.all & rules.everywhere);
}

test "a font that names a script and has no lookup for it" {
    const testing = std.testing;
    // One script, Arabic, whose language has no feature; no feature and no lookup at all. (Behind the four numbers of the head: the list of scripts, that of features, that of lookups.)
    const table = "\x00\x01\x00\x00" ++ "\x00\x0A\x00\x1C\x00\x1E" ++ "\x00\x01arab\x00\x08" ++ "\x00\x04\x00\x00" ++ "\x00\x00\xFF\xFF\x00\x00" ++ "\x00\x00" ++ "\x00\x00";
    var shaper = (try Shaper.of(testing.allocator, .{ .gsub = table, .gpos = table }, 0)).?;
    defer shaper.deinit(testing.allocator);
    try testing.expectEqual(0, shaper.lookups.len);
    const Reader = struct {
        pub fn glyphOf(_: @This(), character: u21) u16 {
            return @truncate(character);
        }

        pub fn advanceOf(_: @This(), _: u16) i32 {
            return std.math.maxInt(i32);
        }
    };
    var buffer: Buffer = .{};
    shaper.shape(Reader{}, &.{}, &buffer);
    try testing.expectEqual(0, buffer.len);
    // (No font says so much of one glyph: what it says of all of them is added up here, and has a last number.)
    var each: [3]i32 = undefined;
    shaper.widthsOf(Reader{}, &.{ 0x628, 0x628, 0x64E }, &each);
    try testing.expectEqualSlices(i32, &.{ std.math.maxInt(i32), std.math.maxInt(i32), 0 }, &each);
}
