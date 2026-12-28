//! Generate what the letters of a text are found by: what each character is to its neighbors in Unicode 18.0.0's extended grapheme clusters (UAX #29, 3.1),
//! one class of the three properties that the rules ask for; and the rows of Unicode's own test, for the test of grapheme.zig.
//! Fetch the hash-pinned inputs below into scratch, all into one directory, then run:
//! zig build grapheme-tables -j2 -- <input-directory> src/intl/segmenter/grapheme_classes.zig src/intl/segmenter/grapheme_rows.zig
//! The generator never downloads files. Normal tests use inline fixtures.
const std = @import("std");
const Allocator = std.mem.Allocator;

const last_code_point = 0x10FFFF;
const Input = struct { path: []const u8, name: []const u8, sha256: []const u8 };
const inputs = [_]Input{
    .{ .path = "auxiliary/GraphemeBreakProperty.txt", .name = "GraphemeBreakProperty.txt", .sha256 = "0839dcb79e4ac639ecd538b1abf7c9d22e3f9dd265b7e182d33627aa4d75b45a" },
    .{ .path = "emoji/emoji-data.txt", .name = "emoji-data.txt", .sha256 = "80d00f8e616a0ef27fd6b8de3b758c06383b5d917e2977709578e68baf733bf1" },
    .{ .path = "DerivedCoreProperties.txt", .name = "DerivedCoreProperties.txt", .sha256 = "09c928886a178fcafd93c29e4bd59073a058e5a100b716d425cb563ab50f68c9" },
    .{ .path = "auxiliary/GraphemeBreakTest.txt", .name = "GraphemeBreakTest.txt", .sha256 = "b0cf047ee94485bbdc846de2b902f5f8a815f6b674f9d04223cddadd91c9df31" },
};
const rows_input = inputs.len - 1;

/// The values of Grapheme_Cluster_Break by the file's own names, with what the two other properties say of a character beside: `Linker` and `Aside` are
/// values of Extend, `Lone_Linker`, `Consonant` and `Extended_Pictographic` of Other.
const Class = enum(u8) { Other, CR, LF, Control, Extend, Linker, Lone_Linker, Aside, ZWJ, Regional_Indicator, Prepend, SpacingMark, L, V, T, LV, LVT, Extended_Pictographic, Consonant };

const Conjunct = enum { None, Linker, Consonant, Extend };

/// What the files say of a code point.
const Raw = struct { grapheme_break: Class = .Other, pictographic: bool = false, conjunct: Conjunct = .None };

/// The one class of `raw`. An error where Unicode says two things of a character that the rules do not allow for.
fn classOf(raw: Raw) !Class {
    if (raw.pictographic) return if (raw.grapheme_break == .Other and raw.conjunct == .None) .Extended_Pictographic else error.TwoClasses;
    return switch (raw.conjunct) {
        .Consonant => if (raw.grapheme_break == .Other) .Consonant else error.TwoClasses,
        // Three link the consonant behind them, and begin a letter: the signs of Vedic for a visarga before k and p, and one of Zanabazar's square script.
        .Linker => if (raw.grapheme_break == .Extend) .Linker else if (raw.grapheme_break == .Other) .Lone_Linker else error.TwoClasses,
        .Extend => if (raw.grapheme_break == .Extend or raw.grapheme_break == .ZWJ) raw.grapheme_break else error.TwoClasses,
        // ZERO WIDTH NON-JOINER, which holds two consonants apart.
        .None => if (raw.grapheme_break == .Extend) .Aside else if (raw.grapheme_break == .ZWJ) error.TwoClasses else raw.grapheme_break,
    };
}

const Entry = struct { first: u21, last: u21, value: []const u8, second: []const u8 };

/// `094D ; InCB; Linker # comment`; null for a line that says nothing.
fn parse(line: []const u8) !?Entry {
    const content = std.mem.trim(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], " \t\r");
    if (content.len == 0) return null;
    var fields = std.mem.splitScalar(u8, content, ';');
    const codes = std.mem.trim(u8, fields.next().?, " \t");
    const value = std.mem.trim(u8, fields.next() orelse return error.InvalidProperty, " \t");
    const second = std.mem.trim(u8, fields.next() orelse "", " \t");
    if (fields.next() != null) return error.InvalidProperty;
    const split = std.mem.indexOf(u8, codes, "..");
    const first = try std.fmt.parseInt(u21, if (split) |i| codes[0..i] else codes, 16);
    const last = if (split) |i| try std.fmt.parseInt(u21, codes[i + 2 ..], 16) else first;
    if (last < first or last > last_code_point) return error.InvalidRange;
    return .{ .first = first, .last = last, .value = value, .second = second };
}

/// Every line of the three files of properties into `raws`, one for each code point.
fn read(raws: []Raw, texts: *const [inputs.len][]const u8) !void {
    for (texts[0..rows_input], 0..) |text, file| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const entry = try parse(line) orelse continue;
            const at = raws[entry.first .. @as(usize, entry.last) + 1];
            switch (file) {
                0 => for (at) |*raw| {
                    raw.grapheme_break = std.meta.stringToEnum(Class, entry.value) orelse return error.UnknownClass;
                },
                1 => if (std.mem.eql(u8, entry.value, "Extended_Pictographic")) for (at) |*raw| {
                    raw.pictographic = true;
                },
                else => if (std.mem.eql(u8, entry.value, "InCB")) for (at) |*raw| {
                    raw.conjunct = std.meta.stringToEnum(Conjunct, entry.second) orelse return error.UnknownClass;
                },
            }
        }
    }
}

/// A table of three steps, of the code points below `end`: `blocks` of 16 classes, `middle` of 8 numbers of a block, and `first`, which `middle` 128 of them have.
const Table = struct {
    const end = 0x20000;
    const block = 16;
    const group = 8;

    first: std.ArrayList(u8) = .empty,
    middle: std.ArrayList([group]u16) = .empty,
    blocks: std.ArrayList([block]Class) = .empty,

    fn deinit(self: *Table, allocator: Allocator) void {
        self.first.deinit(allocator);
        self.middle.deinit(allocator);
        self.blocks.deinit(allocator);
    }

    fn of(allocator: Allocator, classes: []const Class) !Table {
        var self: Table = .{};
        errdefer self.deinit(allocator);
        var cp: usize = 0;
        while (cp < classes.len) {
            var numbers: [group]u16 = undefined;
            for (&numbers) |*number| {
                number.* = @intCast(try numberOf([block]Class, allocator, &self.blocks, classes[cp..][0..block].*));
                cp += block;
            }
            try self.first.append(allocator, std.math.cast(u8, try numberOf([group]u16, allocator, &self.middle, numbers)) orelse return error.TooManyGroups);
        }
        return self;
    }

    fn at(self: *const Table, cp: usize) Class {
        return self.blocks.items[self.middle.items[self.first.items[cp / (block * group)]][cp / block % group]][cp % block];
    }
};

fn numberOf(comptime T: type, allocator: Allocator, list: *std.ArrayList(T), item: T) !usize {
    for (list.items, 0..) |known, i| if (std.mem.eql(std.meta.Child(T), &known, &item)) return i;
    try list.append(allocator, item);
    return list.items.len - 1;
}

/// A row of GraphemeBreakTest.txt, `÷ 0061 × 0308 ÷ 0061 ÷ # ...`, without what every row has: `61 +308 61`. False for a line that is none.
fn rowOf(line: []const u8, out: *std.Io.Writer) !bool {
    const content = std.mem.trim(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], " \t\r");
    var words = std.mem.tokenizeAny(u8, content, " \t");
    var joined = false;
    var is_first = true;
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "÷") or std.mem.eql(u8, word, "×")) {
            joined = std.mem.eql(u8, word, "×");
            continue;
        }
        const cp = try std.fmt.parseInt(u21, word, 16);
        if (!is_first) try out.writeByte(' ');
        try out.print("{s}{X}", .{ if (joined) "+" else "", cp });
        is_first = false;
    }
    return !is_first;
}

const header =
    \\// Copyright © 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries.
    \\// The tables are Data Files under the Unicode License V3 (THIRD_PARTY_NOTICES.md, "Unicode data").
    \\
    \\
;

const runtime_source =
    \\
    \\const hot = @import("invariant").hot;
    \\
    \\/// The class of `cp`: of three steps, none of them a search.
    \\pub fn of(cp: u21) callconv(hot) Class {
    \\    if (cp >= 0x20000) return beyond(cp);
    \\    return blocks[middle[first[cp >> 7]][cp >> 4 & 7]][cp & 15];
    \\}
    \\
    \\/// The tags and variation selectors beyond the first two planes.
    \\noinline fn beyond(cp: u21) Class {
    \\    for (far) |range| if (cp >= range[0] and cp <= range[1]) return range[2];
    \\    return .Other;
    \\}
    \\
    \\
;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next();
    const input_dir = args.next() orelse return error.InputDirectoryRequired;
    const output_path = args.next() orelse return error.OutputPathRequired;
    const rows_path = args.next() orelse return error.RowsPathRequired;
    if (args.next() != null) return error.TooManyArguments;
    var texts: [inputs.len][]u8 = undefined;
    var count: usize = 0;
    defer for (texts[0..count]) |text| allocator.free(text);
    for (inputs, 0..) |input, i| {
        const path = try std.fs.path.join(allocator, &.{ input_dir, input.name });
        defer allocator.free(path);
        const file = try std.Io.Dir.cwd().openFile(init.io, path, .{});
        defer file.close(init.io);
        var reader = file.reader(init.io, &.{});
        texts[i] = try reader.interface.allocRemaining(allocator, .limited(8 * 1024 * 1024));
        count += 1;
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(texts[i], &hash, .{});
        if (!std.mem.eql(u8, &std.fmt.bytesToHex(hash, .lower), input.sha256)) return error.InputHashMismatch;
    }
    const raws = try allocator.alloc(Raw, last_code_point + 1);
    defer allocator.free(raws);
    @memset(raws, .{});
    try read(raws, &texts);
    const classes = try allocator.alloc(Class, raws.len);
    defer allocator.free(classes);
    for (raws, classes) |raw, *class| class.* = try classOf(raw);
    var table: Table = try .of(allocator, classes[0..Table.end]);
    defer table.deinit(allocator);
    for (classes[0..Table.end], 0..) |class, cp| if (table.at(cp) != class) return error.TableDiffers;

    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! Generated by tools/unicode/generate_grapheme_tables.zig; DO NOT EDIT.\n//! What a character is in a letter, by Unicode 18.0.0 (UAX #29, extended grapheme clusters).\n");
    try head(w, inputs[0..rows_input]);
    try w.writeAll("/// The values of Grapheme_Cluster_Break, with what Indic_Conjunct_Break and Extended_Pictographic say beside: `Linker` and `Aside` are values of Extend (the\n/// second is no part of a conjunct: ZERO WIDTH NON-JOINER), `Lone_Linker`, `Consonant` and `Extended_Pictographic` of Other.\npub const Class = enum(u8) {");
    for (std.enums.values(Class), 0..) |class, i| try w.print("{s}{s}", .{ if (i == 0) " " else ", ", @tagName(class) });
    try w.writeAll(" };\n");
    try w.writeAll(runtime_source);
    try w.writeAll("const far = [_]struct { u21, u21, Class }{\n");
    var from: usize = Table.end;
    while (from < classes.len) {
        var to = from;
        while (to + 1 < classes.len and classes[to + 1] == classes[from]) to += 1;
        if (classes[from] != .Other) try w.print(".{{ 0x{X}, 0x{X}, .{s} }},\n", .{ from, to, @tagName(classes[from]) });
        from = to + 1;
    }
    try w.print("}};\n\nconst first = [_]u8{{\n", .{});
    for (table.first.items, 0..) |number, i| try w.print("{d},{s}", .{ number, if (i % 32 == 31) "\n" else " " });
    try w.writeAll("};\n\nconst middle = [_][8]u16{\n");
    for (table.middle.items, 0..) |numbers, i| {
        try w.writeAll(".{");
        for (numbers, 0..) |number, k| try w.print("{s}{d}", .{ if (k == 0) " " else ", ", number });
        try w.print(" }},{s}", .{if (i % 4 == 3) "\n" else " "});
    }
    try w.writeAll("\n};\n\nconst blocks: [block_bytes.len / 16][16]Class = @bitCast(@as([block_bytes.len]u8, block_bytes.*));\n\nconst block_bytes =\n");
    for (table.blocks.items) |classes_of| {
        try w.writeAll("\"");
        for (classes_of) |class| try w.print("\\x{x:0>2}", .{@backingInt(class)});
        try w.writeAll("\" ++\n");
    }
    try w.writeAll("\"\";\n");
    try write(init.io, allocator, output.written(), output_path);

    output.clearRetainingCapacity();
    try w.writeAll("//! Generated by tools/unicode/generate_grapheme_tables.zig; DO NOT EDIT.\n//! The rows of Unicode 18.0.0's own test of its letters, for grapheme.zig's: the characters of a text, in hexadecimal, with a `+` for one that no letter ends before.\n");
    try head(w, inputs[rows_input..]);
    try w.writeAll("pub const rows =\n");
    var lines = std.mem.splitScalar(u8, texts[rows_input], '\n');
    var line_buffer: [512]u8 = undefined;
    while (lines.next()) |line| {
        var row: std.Io.Writer = .fixed(&line_buffer);
        if (try rowOf(line, &row)) try w.print("\\\\{s}\n", .{row.buffered()});
    }
    try w.writeAll(";\n");
    try write(init.io, allocator, output.written(), rows_path);
}

fn head(w: *std.Io.Writer, from: []const Input) !void {
    try w.writeAll("//! Regenerate: zig build grapheme-tables -j2 -- <inputs> src/intl/segmenter/grapheme_classes.zig src/intl/segmenter/grapheme_rows.zig\n");
    for (from) |input| try w.print("//! https://www.unicode.org/Public/18.0.0/ucd/{s}\n//! SHA256: {s}\n", .{ input.path, input.sha256 });
    try w.writeAll(header);
}

fn write(io: std.Io, allocator: Allocator, written: []const u8, path: []const u8) !void {
    const source = try allocator.dupeSentinel(u8, written, 0);
    defer allocator.free(source);
    var tree = try std.zig.Ast.parse(allocator, source, .{ .mode = .zig });
    defer tree.deinit(allocator);
    if (tree.errors.len != 0) return error.InvalidGeneratedZig;
    const formatted = try tree.renderAlloc(allocator);
    defer allocator.free(formatted);
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, formatted);
}

test "a line of a property file, with one value or two, and one that says nothing" {
    const some = (try parse("0600..0605    ; Prepend # Cf   [6] ARABIC NUMBER SIGN..ARABIC NUMBER MARK ABOVE")).?;
    try std.testing.expectEqual(@as(u21, 0x600), some.first);
    try std.testing.expectEqual(@as(u21, 0x605), some.last);
    try std.testing.expectEqualStrings("Prepend", some.value);
    const linker = (try parse("094D          ; InCB; Linker # Mn       DEVANAGARI SIGN VIRAMA")).?;
    try std.testing.expectEqualStrings("InCB", linker.value);
    try std.testing.expectEqualStrings("Linker", linker.second);
    try std.testing.expectEqual(@as(?Entry, null), try parse("# @missing: 0000..10FFFF; InCB; None"));
    try std.testing.expectError(error.InvalidRange, parse("0041..0040 ; Extend"));
}

test "a character has one class of what three properties say" {
    const Case = struct { Raw, Class };
    for ([_]Case{
        .{ .{}, .Other },
        .{ .{ .grapheme_break = .SpacingMark }, .SpacingMark },
        .{ .{ .grapheme_break = .Extend, .conjunct = .Extend }, .Extend },
        .{ .{ .grapheme_break = .ZWJ, .conjunct = .Extend }, .ZWJ },
        .{ .{ .grapheme_break = .Extend, .conjunct = .Linker }, .Linker },
        .{ .{ .conjunct = .Linker }, .Lone_Linker },
        .{ .{ .grapheme_break = .Extend }, .Aside },
        .{ .{ .conjunct = .Consonant }, .Consonant },
        .{ .{ .pictographic = true }, .Extended_Pictographic },
    }) |case| try std.testing.expectEqual(case[1], try classOf(case[0]));
    try std.testing.expectError(error.TwoClasses, classOf(.{ .grapheme_break = .Extend, .pictographic = true }));
    try std.testing.expectError(error.TwoClasses, classOf(.{ .grapheme_break = .Control, .conjunct = .Consonant }));
}

test "equal blocks of the table are there once, and each class is where it is asked" {
    var classes: [2 * Table.block * Table.group]Class = @splat(.Other);
    classes[3] = .Extend;
    classes[Table.block + 3] = .Extend;
    var table: Table = try .of(std.testing.allocator, &classes);
    defer table.deinit(std.testing.allocator);
    try std.testing.expectEqual(2, table.blocks.items.len);
    try std.testing.expectEqual(2, table.middle.items.len);
    for (classes, 0..) |class, cp| try std.testing.expectEqual(class, table.at(cp));
}

test "a row of the test file" {
    var buffer: [64]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try std.testing.expect(try rowOf("÷ 0061 × 0308 ÷ 0061 ÷\t#  ÷ [0.2]", &out));
    try std.testing.expectEqualStrings("61 +308 61", out.buffered());
    try std.testing.expect(!try rowOf("# a comment", &out));
}
