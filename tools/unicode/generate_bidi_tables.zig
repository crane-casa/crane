//! Generate what the order of a line asks of a character (UAX #9): its Bidi_Class in Unicode 18.0.0, and of a bracket which one it is a pair with.
//! Fetch the hash-pinned inputs below into scratch, all into one directory, then run:
//! zig build bidi-tables -j2 -- <input-directory> src/platform/kit/html_layout/bidi_classes.zig
//! The generator never downloads files. Normal tests use inline fixtures.
const std = @import("std");
const Allocator = std.mem.Allocator;

const last_code_point = 0x10FFFF;
const Input = struct { path: []const u8, name: []const u8, sha256: []const u8 };
const inputs = [_]Input{
    .{ .path = "extracted/DerivedBidiClass.txt", .name = "DerivedBidiClass.txt", .sha256 = "d9e23222522551348ea1ccfbb4f62efbf98982afb95840f8959c08ed992c5607" },
    .{ .path = "BidiBrackets.txt", .name = "BidiBrackets.txt", .sha256 = "4b3b62e4a14b84ee752808c810c602534921c09a4a1bf78cfbee566d66c125b3" },
};

/// The classes by the short names of the files' lines, lowercase, as `Class` of the file that is written has them.
const Class = enum(u5) { l, r, al, en, es, et, an, cs, nsm, bn, b, s, ws, on, lre, lro, rle, rlo, pdf, lri, rli, fsi, pdi };

/// Those of the `@missing` lines, which use the long ones: what a code point has that no line lists.
const defaults = [_]struct { []const u8, Class }{
    .{ "Left_To_Right", .l }, .{ "Right_To_Left", .r }, .{ "Arabic_Letter", .al }, .{ "European_Terminator", .et }, .{ "Boundary_Neutral", .bn },
};

fn classOf(name: []const u8) !Class {
    for (defaults) |default| if (std.mem.eql(u8, default[0], name)) return default[1];
    var buffer: [8]u8 = undefined;
    if (name.len > buffer.len) return error.UnknownClass;
    return std.meta.stringToEnum(Class, std.ascii.lowerString(&buffer, name)) orelse error.UnknownClass;
}

const Entry = struct { first: u21, last: u21, value: []const u8, missing: bool };

/// `0041..005A ; L # comment`, or `# @missing: 0590..05FF; Right_To_Left`; null for a line that says nothing.
fn parse(line: []const u8) !?Entry {
    const lead = "# @missing:";
    const missing = std.mem.startsWith(u8, line, lead);
    const rest = if (missing) line[lead.len..] else line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
    const content = std.mem.trim(u8, rest, " \t\r");
    if (content.len == 0) return null;
    const semicolon = std.mem.indexOfScalar(u8, content, ';') orelse return error.InvalidProperty;
    const codes = std.mem.trim(u8, content[0..semicolon], " \t");
    const split = std.mem.indexOf(u8, codes, "..");
    const first = try std.fmt.parseInt(u21, if (split) |i| codes[0..i] else codes, 16);
    const last = if (split) |i| try std.fmt.parseInt(u21, codes[i + 2 ..], 16) else first;
    if (last < first or last > last_code_point) return error.InvalidRange;
    return .{ .first = first, .last = last, .value = std.mem.trim(u8, content[semicolon + 1 ..], " \t"), .missing = missing };
}

/// The class of each code point: what the `@missing` lines say, a later one over an earlier one, and over those what lists it.
fn readClasses(classes: []Class, text: []const u8) !void {
    for ([_]bool{ true, false }) |missing| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const entry = try parse(line) orelse continue;
            if (entry.missing == missing) @memset(classes[entry.first .. @as(usize, entry.last) + 1], try classOf(entry.value));
        }
    }
}

const Bracket = struct { cp: u21, pair: u21, opens: bool };

/// `0028; 0029; o # LEFT PARENTHESIS`.
fn readBrackets(allocator: Allocator, text: []const u8) ![]Bracket {
    var out: std.ArrayList(Bracket) = .empty;
    errdefer out.deinit(allocator);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const entry = try parse(line) orelse continue;
        if (entry.missing) continue;
        var fields = std.mem.splitScalar(u8, entry.value, ';');
        const pair = try std.fmt.parseInt(u21, std.mem.trim(u8, fields.next().?, " \t"), 16);
        const kind = std.mem.trim(u8, fields.next() orelse return error.InvalidProperty, " \t");
        const opens = std.mem.eql(u8, kind, "o");
        if (!opens and !std.mem.eql(u8, kind, "c")) return error.InvalidProperty;
        if (out.items.len != 0 and out.items[out.items.len - 1].cp >= entry.first) return error.UnsortedBrackets;
        try out.append(allocator, .{ .cp = entry.first, .pair = pair, .opens = opens });
    }
    return out.toOwnedSlice(allocator);
}

/// Where another class begins, each with that above the 21 bits of its first code point.
fn ranges(allocator: Allocator, classes: []const Class) ![]u32 {
    var out: std.ArrayList(u32) = .empty;
    errdefer out.deinit(allocator);
    for (classes, 0..) |class, i| {
        if (i != 0 and classes[i - 1] == class) continue;
        try out.append(allocator, @as(u32, @backingInt(class)) << 21 | @as(u32, @intCast(i)));
    }
    return out.toOwnedSlice(allocator);
}

const runtime_source =
    \\
    \\pub fn of(cp: u21) Class {
    \\    if (cp < ascii.len) return ascii[cp];
    \\    return find(cp);
    \\}
    \\
    \\fn find(cp: u21) Class {
    \\    var from: usize = 0;
    \\    var to: usize = ranges.len;
    \\    while (to - from > 1) {
    \\        const middle = (from + to) / 2;
    \\        if (@as(u21, @truncate(ranges[middle])) <= cp) from = middle else to = middle;
    \\    }
    \\    return @fromBackingInt(@as(u5, @intCast(ranges[from] >> 21)));
    \\}
    \\
    \\const ascii: [0x80]Class = first: {
    \\    @setEvalBranchQuota(20_000);
    \\    var classes: [0x80]Class = undefined;
    \\    for (&classes, 0..) |*class, i| class.* = find(i);
    \\    break :first classes;
    \\};
    \\
    \\/// A bracket, the one that closes it, or that it closes, and which of the two it is (Bidi_Paired_Bracket_Type).
    \\pub const Bracket = struct { cp: u21, pair: u21, opens: bool };
    \\
    \\/// Null for a character that is no paired bracket.
    \\pub fn bracketOf(cp: u21) ?Bracket {
    \\    var from: usize = 0;
    \\    var to: usize = brackets.len;
    \\    while (from < to) {
    \\        const middle = (from + to) / 2;
    \\        if (brackets[middle].cp == cp) return brackets[middle];
    \\        if (brackets[middle].cp < cp) from = middle + 1 else to = middle;
    \\    }
    \\    return null;
    \\}
    \\
;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next();
    const input_dir = args.next() orelse return error.InputDirectoryRequired;
    const output_path = args.next() orelse return error.OutputPathRequired;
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
    const classes = try allocator.alloc(Class, last_code_point + 1);
    defer allocator.free(classes);
    @memset(classes, .l);
    try readClasses(classes, texts[0]);
    const found = try ranges(allocator, classes);
    defer allocator.free(found);
    const brackets = try readBrackets(allocator, texts[1]);
    defer allocator.free(brackets);

    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! Generated by tools/unicode/generate_bidi_tables.zig; DO NOT EDIT.\n//! Which way a character runs in a line, by Unicode 18.0.0 (UAX #9 3.2), and the paired brackets.\n//! Regenerate: zig build bidi-tables -j2 -- <inputs> src/platform/kit/html_layout/bidi_classes.zig\n");
    for (inputs) |input| try w.print("//! https://www.unicode.org/Public/18.0.0/ucd/{s}\n//! SHA256: {s}\n", .{ input.path, input.sha256 });
    try w.writeAll("// Copyright © 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries.\n// The tables are Data Files under the Unicode License V3 (THIRD_PARTY_NOTICES.md, \"Unicode data\").\n\n/// Bidi_Class (UAX #9, table 4).\n");
    try w.writeAll("pub const Class = enum(u5) {");
    for (std.enums.values(Class), 0..) |class, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", @tagName(class) });
    try w.writeAll("};\n");
    try w.writeAll(runtime_source);
    try w.writeAll("\nconst brackets = [_]Bracket{\n");
    for (brackets) |bracket| try w.print(".{{ .cp = 0x{X:0>4}, .pair = 0x{X:0>4}, .opens = {} }},\n", .{ bracket.cp, bracket.pair, bracket.opens });
    try w.writeAll("};\n\n/// Where another class begins: that, above the 21 bits of its first code point.\nconst ranges = [_]u32{\n");
    for (found, 0..) |range, i| try w.print("0x{X:0>8},{s}", .{ range, if (i % 12 == 11) "\n" else " " });
    try w.writeAll("\n};\n");
    const source = try allocator.dupeSentinel(u8, output.written(), 0);
    defer allocator.free(source);
    var tree = try std.zig.Ast.parse(allocator, source, .{ .mode = .zig });
    defer tree.deinit(allocator);
    if (tree.errors.len != 0) return error.InvalidGeneratedZig;
    const formatted = try tree.renderAlloc(allocator);
    defer allocator.free(formatted);
    const file = try std.Io.Dir.cwd().createFile(init.io, output_path, .{});
    defer file.close(init.io);
    try file.writeStreamingAll(init.io, formatted);
}

test "a line of a property file, one for what no line lists, and one that says nothing" {
    const some = (try parse("0041..005A    ; L # L&  [26] LATIN CAPITAL LETTER A..LATIN CAPITAL LETTER Z")).?;
    try std.testing.expectEqual(@as(u21, 0x41), some.first);
    try std.testing.expectEqual(@as(u21, 0x5A), some.last);
    try std.testing.expectEqualStrings("L", some.value);
    try std.testing.expect(!some.missing);
    const missing = (try parse("# @missing: 0590..05FF; Right_To_Left")).?;
    try std.testing.expect(missing.missing);
    try std.testing.expectEqual(Class.r, try classOf(missing.value));
    try std.testing.expectEqual(@as(?Entry, null), try parse("# 0590..05FF Hebrew"));
    try std.testing.expectEqual(@as(?Entry, null), try parse(""));
    try std.testing.expectError(error.InvalidRange, parse("0041..0040 ; L"));
    try std.testing.expectError(error.UnknownClass, classOf("LRX"));
}

test "a code point that is listed has that class, and any other the one that its block is given" {
    var classes: [8]Class = @splat(.l);
    try readClasses(&classes, "0002..0003 ; EN # digits\n# @missing: 0000..0007; Left_To_Right\n# @missing: 0002..0005; Right_To_Left\n0007 ; NSM\n");
    try std.testing.expectEqualSlices(Class, &.{ .l, .l, .en, .en, .r, .r, .l, .nsm }, &classes);
    const found = try ranges(std.testing.allocator, &classes);
    defer std.testing.allocator.free(found);
    try std.testing.expectEqual(@as(usize, 5), found.len);
    for (found, [_]u21{ 0, 2, 4, 6, 7 }) |range, start| try std.testing.expectEqual(start, @as(u21, @truncate(range)));
}

test "a bracket has the one that it is a pair with" {
    const found = try readBrackets(std.testing.allocator, "# @missing: 0000..10FFFF; <none>; n\n0028; 0029; o # LEFT PARENTHESIS\n0029; 0028; c # RIGHT PARENTHESIS\n");
    defer std.testing.allocator.free(found);
    try std.testing.expectEqualSlices(Bracket, &.{ .{ .cp = '(', .pair = ')', .opens = true }, .{ .cp = ')', .pair = '(', .opens = false } }, found);
}
