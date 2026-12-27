//! Generate what the words of a text are found by: the Word_Break property of each character in Unicode 18.0.0 (UAX #29, 4.1), with what CLDR and ICU say
//! otherwise and Chrome, Firefox and Safari have; and the rows of Unicode's own test, for the test of word.zig.
//! Fetch the hash-pinned inputs below into scratch, all into one directory, then run:
//! zig build word-break-tables -j2 -- <input-directory> src/intl/segmenter/word_break_classes.zig src/intl/segmenter/word_break_rows.zig
//! The generator never downloads files. Normal tests use inline fixtures.
const std = @import("std");
const Allocator = std.mem.Allocator;

const last_code_point = 0x10FFFF;
const Input = struct { path: []const u8, name: []const u8, sha256: []const u8 };
const inputs = [_]Input{
    .{ .path = "auxiliary/WordBreakProperty.txt", .name = "WordBreakProperty.txt", .sha256 = "8dbfa17063e11084201f33c3e76d485d3b9166930c71db8e39ed1c9234171aec" },
    .{ .path = "LineBreak.txt", .name = "LineBreak.txt", .sha256 = "ae8cf1970c73f3f1a12d77852df96c4b2b1723ca8b388e36bb5739250c6849de" },
    .{ .path = "Scripts.txt", .name = "Scripts.txt", .sha256 = "0071fd81b6aeae25f6e8bce8efec3066a6476a91b49bdb2f52dc76e817862a6a" },
    .{ .path = "emoji/emoji-data.txt", .name = "emoji-data.txt", .sha256 = "80d00f8e616a0ef27fd6b8de3b758c06383b5d917e2977709578e68baf733bf1" },
    .{ .path = "auxiliary/WordBreakTest.txt", .name = "WordBreakTest.txt", .sha256 = "3dd70c071781276067c680d87303f60434adce7b067bd063194af374edad86a5" },
};
const rows_input = inputs.len - 1;

/// The file's own names, and three classes more: the syllables of Hangul, and the letters of Chinese and Japanese.
const Class = enum(u8) { Other, CR, LF, Newline, Extend, ZWJ, Regional_Indicator, Format, Katakana, Hebrew_Letter, ALetter, Hangul_Syllable, Han, Hiragana, Single_Quote, Double_Quote, MidNumLet, MidLetter, MidNum, Numeric, ExtendNumLet, WSegSpace };

/// What the files say of a code point.
const Raw = struct { word_break: Class = .Other, script: enum { other, Han, Hiragana } = .other, complex: bool = false, pictographic: bool = false };

fn classOf(cp: u21, raw: Raw) Class {
    // ICU's word.txt chains the syllables of Hangul apart from every other letter.
    if (cp >= 0xAC00 and cp <= 0xD7A3) return .Hangul_Syllable;
    switch (cp) {
        // CLDR (and ICU's word.txt): the colons are no part of a word.
        ':', 0xFE55, 0xFF1A => return .Other,
        else => {},
    }
    if (raw.word_break != .Other and raw.word_break != .ALetter) return raw.word_break;
    return switch (raw.script) {
        .Han => .Han,
        .Hiragana => .Hiragana,
        // The letters of Thai, Khmer and others, which UAX #29 leaves to a dictionary and ICU's word.txt chains for one: nobody has it here, so what stands
        // between two spaces is a word.
        .other => if (raw.complex) .ALetter else raw.word_break,
    };
}

const Entry = struct { first: u21, last: u21, value: []const u8 };

/// `0041..005A ; ALetter # comment`; null for a line that says nothing.
fn parse(line: []const u8) !?Entry {
    const content = std.mem.trim(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], " \t\r");
    if (content.len == 0) return null;
    var fields = std.mem.splitScalar(u8, content, ';');
    const codes = std.mem.trim(u8, fields.next().?, " \t");
    const value = std.mem.trim(u8, fields.next() orelse return error.InvalidProperty, " \t");
    if (fields.next() != null) return error.InvalidProperty;
    const split = std.mem.indexOf(u8, codes, "..");
    const first = try std.fmt.parseInt(u21, if (split) |i| codes[0..i] else codes, 16);
    const last = if (split) |i| try std.fmt.parseInt(u21, codes[i + 2 ..], 16) else first;
    if (last < first or last > last_code_point) return error.InvalidRange;
    return .{ .first = first, .last = last, .value = value };
}

/// Every line of the four files of properties into `raws`, one for each code point.
fn read(raws: []Raw, texts: *const [inputs.len][]const u8) !void {
    for (texts[0..rows_input], 0..) |text, file| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const entry = try parse(line) orelse continue;
            const at = raws[entry.first .. @as(usize, entry.last) + 1];
            switch (file) {
                0 => for (at) |*raw| {
                    raw.word_break = std.meta.stringToEnum(Class, entry.value) orelse return error.UnknownClass;
                },
                1 => for (at) |*raw| {
                    raw.complex = std.mem.eql(u8, entry.value, "SA");
                },
                2 => for (at) |*raw| {
                    raw.script = if (std.mem.eql(u8, entry.value, "Han")) .Han else if (std.mem.eql(u8, entry.value, "Hiragana")) .Hiragana else .other;
                },
                else => if (std.mem.eql(u8, entry.value, "Extended_Pictographic")) for (at) |*raw| {
                    raw.pictographic = true;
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

/// A row of WordBreakTest.txt, `÷ 0061 × 0308 ÷ 0061 ÷ # ...`, without what every row has: `61 +308 61`. Null for one with a colon, of which CLDR says something
/// else, and for a line that is none.
fn rowOf(line: []const u8, out: *std.Io.Writer) !bool {
    const content = std.mem.trim(u8, line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len], " \t\r");
    if (content.len == 0) return false;
    var probe = std.mem.tokenizeAny(u8, content, " \t");
    while (probe.next()) |word| if (std.mem.eql(u8, word, "003A") or std.mem.eql(u8, word, "FE55") or std.mem.eql(u8, word, "FF1A")) return false;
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
    \\/// The ideographs beyond the first two planes, and the tags and variation selectors.
    \\noinline fn beyond(cp: u21) Class {
    \\    for (far) |range| if (cp >= range[0] and cp <= range[1]) return range[2];
    \\    return .Other;
    \\}
    \\
    \\/// Whether `cp` is an Extended_Pictographic, which WB3c asks behind a ZWJ.
    \\pub fn isPictographic(cp: u21) bool {
    \\    var from: usize = 0;
    \\    var to: usize = pictographs.len;
    \\    while (from < to) {
    \\        const at = (from + to) / 2;
    \\        if (cp > pictographs[at][1]) from = at + 1 else to = at;
    \\    }
    \\    return from < pictographs.len and cp >= pictographs[from][0];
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
    for (raws, classes, 0..) |raw, *class, cp| class.* = classOf(@intCast(cp), raw);
    var table: Table = try .of(allocator, classes[0..Table.end]);
    defer table.deinit(allocator);
    for (classes[0..Table.end], 0..) |class, cp| if (table.at(cp) != class) return error.TableDiffers;

    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! Generated by tools/unicode/generate_word_break_tables.zig; DO NOT EDIT.\n//! What a character is in a word, by Unicode 18.0.0 (UAX #29), CLDR and ICU.\n");
    try head(w, inputs[0..rows_input]);
    try w.writeAll("/// The values of Word_Break, and three classes more: the syllables of Hangul, and the letters of Chinese and Japanese, which ICU's word.txt chains apart from the\n/// other letters.\npub const Class = enum(u8) {");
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
    try w.writeAll("};\n\nconst pictographs = [_][2]u21{\n");
    from = 0;
    var written: usize = 0;
    while (from < raws.len) {
        var to = from;
        while (to + 1 < raws.len and raws[to + 1].pictographic == raws[from].pictographic) to += 1;
        if (raws[from].pictographic) {
            written += 1;
            try w.print(".{{ 0x{X}, 0x{X} }},{s}", .{ from, to, if (written % 8 == 0) "\n" else " " });
        }
        from = to + 1;
    }
    try w.print("\n}};\n\nconst first = [_]u8{{\n", .{});
    for (table.first.items, 0..) |number, i| try w.print("{d},{s}", .{ number, if (i % 32 == 31) "\n" else " " });
    try w.writeAll("};\n\nconst middle = [_][8]u16{\n");
    for (table.middle.items, 0..) |numbers, i| {
        try w.writeAll(".{");
        for (numbers, 0..) |number, k| try w.print("{s}{d}", .{ if (k == 0) " " else ", ", number });
        try w.print(" }},{s}", .{if (i % 4 == 3) "\n" else " "});
    }
    // (As bytes: the names of 6,500 classes would make a file of 80 KB.)
    try w.writeAll("\n};\n\nconst blocks: [block_bytes.len / 16][16]Class = @bitCast(@as([block_bytes.len]u8, block_bytes.*));\n\nconst block_bytes =\n");
    for (table.blocks.items) |classes_of| {
        try w.writeAll("\"");
        for (classes_of) |class| try w.print("\\x{x:0>2}", .{@backingInt(class)});
        try w.writeAll("\" ++\n");
    }
    try w.writeAll("\"\";\n");
    try write(init.io, allocator, output.written(), output_path);

    output.clearRetainingCapacity();
    try w.writeAll("//! Generated by tools/unicode/generate_word_break_tables.zig; DO NOT EDIT.\n//! The rows of Unicode 18.0.0's own test of its words, for word.zig's: the characters of a text, in hexadecimal, with a `+` for one that no word ends before. Those\n//! with a colon are not here, of which CLDR has another opinion.\n");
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
    try w.writeAll("//! Regenerate: zig build word-break-tables -j2 -- <inputs> src/intl/segmenter/word_break_classes.zig src/intl/segmenter/word_break_rows.zig\n");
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

test "a line of a property file, and one that says nothing" {
    const some = (try parse("0041..005A    ; ALetter # L&  [26] LATIN CAPITAL LETTER A..LATIN CAPITAL LETTER Z")).?;
    try std.testing.expectEqual(@as(u21, 0x41), some.first);
    try std.testing.expectEqual(@as(u21, 0x5A), some.last);
    try std.testing.expectEqualStrings("ALetter", some.value);
    try std.testing.expectEqual(@as(?Entry, null), try parse("# @missing: 0000..10FFFF; Other"));
    try std.testing.expectError(error.InvalidRange, parse("0041..0040 ; ALetter"));
}

test "a character is what its file says, but for the colons, Hangul, Chinese and Japanese, and the scripts that want a dictionary" {
    const Case = struct { u21, Raw, Class };
    for ([_]Case{
        .{ 'a', .{ .word_break = .ALetter }, .ALetter },
        .{ ':', .{ .word_break = .MidLetter }, .Other },
        .{ 0xB7, .{ .word_break = .MidLetter }, .MidLetter },
        .{ 0xAC01, .{ .word_break = .ALetter }, .Hangul_Syllable },
        .{ 0x4E00, .{ .script = .Han }, .Han },
        .{ 0x3005, .{ .word_break = .ALetter, .script = .Han }, .Han },
        .{ 0x3042, .{ .script = .Hiragana }, .Hiragana },
        .{ 0xE01, .{ .complex = true }, .ALetter },
        .{ 0xE31, .{ .word_break = .Extend, .complex = true }, .Extend },
        .{ '-', .{}, .Other },
    }) |case| try std.testing.expectEqual(case[2], classOf(case[0], case[1]));
}

test "equal blocks of the table are there once, and each class is where it is asked" {
    var classes: [2 * Table.block * Table.group]Class = @splat(.Other);
    classes[3] = .ALetter;
    classes[Table.block * Table.group + 3] = .ALetter;
    classes[200] = .Numeric;
    var table: Table = try .of(std.testing.allocator, &classes);
    defer table.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 3), table.blocks.items.len);
    try std.testing.expectEqual(@as(usize, 2), table.middle.items.len);
    for (classes, 0..) |class, cp| try std.testing.expectEqual(class, table.at(cp));
}

test "a row of Unicode's test, and one with a colon" {
    var buffer: [64]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try std.testing.expect(try rowOf("÷ 0061 × 0308 ÷ 0020 ÷\t#  ÷ [0.2] LATIN SMALL LETTER A", &out));
    try std.testing.expectEqualStrings("61 +308 20", out.buffered());
    try std.testing.expect(!try rowOf("÷ 0061 ÷ 003A ÷ 0061 ÷", &out));
    try std.testing.expect(!try rowOf("# a comment", &out));
}
