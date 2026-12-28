//! Generate what a layout asks of a character to find where a line may end: its class in Unicode 18.0.0 (UAX #14), whether it is East Asian
//! (UAX #11), and what CSS Text 3 5.1 and 5.2 tell apart beside that.
//! Fetch the hash-pinned inputs below into scratch, all into one directory, then run:
//! zig build line-break-tables -j2 -- <input-directory> src/platform/kit/html_layout/line_break_classes.zig
//! The generator never downloads files. Normal tests use inline fixtures.
const std = @import("std");
const Allocator = std.mem.Allocator;

const last_code_point = 0x10FFFF;
const Input = struct { path: []const u8, name: []const u8, sha256: []const u8 };
const inputs = [_]Input{
    .{ .path = "LineBreak.txt", .name = "LineBreak.txt", .sha256 = "ae8cf1970c73f3f1a12d77852df96c4b2b1723ca8b388e36bb5739250c6849de" },
    .{ .path = "EastAsianWidth.txt", .name = "EastAsianWidth.txt", .sha256 = "a0cf29eacd00cfcaec4381c6b7c281685f18dbb4e7ff82b4076ccb342ca839aa" },
    .{ .path = "extracted/DerivedGeneralCategory.txt", .name = "DerivedGeneralCategory.txt", .sha256 = "d6b151d2d40ee9b1876d26f417980f45ffae47b6055ccf7203cb31f07a030f94" },
    .{ .path = "emoji/emoji-data.txt", .name = "emoji-data.txt", .sha256 = "80d00f8e616a0ef27fd6b8de3b758c06383b5d917e2977709578e68baf733bf1" },
};

/// The files' own names for the classes, with the ones that the rules never see (LB1).
const LineBreak = enum { AI, AK, AL, AP, AS, B2, BA, BB, BK, CB, CJ, CL, CM, CP, CR, EB, EM, EX, GL, H2, H3, HH, HL, HY, ID, IN, IS, JL, JT, JV, LF, NL, NS, NU, OP, PO, PR, QU, RI, SA, SG, SP, SY, VF, VI, WJ, XX, ZW, ZWJ };
const Width = enum { A, F, H, N, Na, W };
const Category = enum { Lu, Ll, Lt, Lm, Lo, Mn, Mc, Me, Nd, Nl, No, Pc, Pd, Ps, Pe, Pi, Pf, Po, Sm, Sc, Sk, So, Zs, Zl, Zp, Cc, Cf, Cs, Co, Cn };

/// The classes as the layout has them: `Class` of the file that is written.
const Class = enum(u6) { start, object, ak, al, ap, as, b2, ba, bb, bk, cb, cj, cl, cm, cp, cr, dc, eb, em, ex, gl, h2, h3, hh, hl, hy, id, in, is, jl, jt, jv, lf, nl, ns, nu, op, pf, pi, pl, po, pr, qu, ri, sp, sy, vf, vi, wj, zw, zwj };
const Loosens = enum(u2) { no, iteration, hyphen, centred };
const Unit = packed struct(u11) { class: Class, east: bool, letter: bool, loosens: Loosens, picture: bool = false };

/// What the files say of a code point.
const Raw = struct { line_break: LineBreak = .XX, width: Width = .N, category: Category = .Cn, pictographic: bool = false, presented: bool = false };

fn unitOf(cp: u21, raw: Raw) Unit {
    const mark = raw.category == .Mn or raw.category == .Mc;
    const class: Class = switch (raw.line_break) {
        // UAX #14 LB1. (Thai and the other scripts of class SA want a dictionary, which nobody has here: a word of them is what stands between
        // two spaces.)
        .AI, .SG => .al,
        // LB30b: a letter until it is an emoji, which takes a modifier.
        .XX => if (raw.category == .Cn and raw.pictographic) .pl else .al,
        .SA => if (mark) .cm else .al,
        // LB28a: the dotted circle that stands for a letter.
        .AL => if (cp == 0x25CC) .dc else .al,
        // LB19a and LB15a ask which quotation marks open and which close.
        .QU => switch (raw.category) {
            .Pi => .pi,
            .Pf => .pf,
            else => .qu,
        },
        // LB30b too, and an ideograph for every other rule, as an emoji base is.
        .ID => if (raw.category == .Cn and raw.pictographic) .eb else .id,
        inline else => |known| @field(Class, &lower(@tagName(known))),
    };
    return .{
        .class = class,
        // UAX #14's $EastAsian: ea in F, W or H.
        .east = switch (raw.width) {
            .F, .W, .H => true,
            .A, .N, .Na => false,
        },
        // CSS Text 3 5.1: "typographic letter units" - of the Letter or Number general categories - and those "belonging to the NU, AL, AI, or
        // ID Unicode line breaking classes"; of class SA for `break-all`.
        .letter = switch (raw.category) {
            .Lu, .Ll, .Lt, .Lm, .Lo, .Nd, .Nl, .No => true,
            else => switch (raw.line_break) {
                .NU, .AL, .AI, .ID, .SG, .XX => true,
                .SA => !mark,
                else => false,
            },
        },
        // CSS Text 3 5.2, its list for `loose`, `normal` and `strict`.
        .loosens = switch (cp) {
            0x3005, 0x303B, 0x309D, 0x309E, 0x30FD, 0x30FE => .iteration,
            0x301C, 0x30A0 => .hyphen,
            0x30FB, 0xFF1A, 0xFF1B, 0xFF65, 0x203C, 0x2047, 0x2048, 0x2049, 0xFF01, 0xFF1F => .centred,
            else => if ((raw.line_break == .PO or raw.line_break == .PR) and (raw.width == .A or raw.width == .F or raw.width == .W)) .centred else .no,
        },
        .picture = raw.presented,
    };
}

fn lower(comptime name: []const u8) [name.len]u8 {
    var out: [name.len]u8 = undefined;
    _ = std.ascii.lowerString(&out, name);
    return out;
}

const Entry = struct { first: u21, last: u21, value: []const u8 };

/// `0041..005A ; AL # comment`; null for a line that says nothing. (What the files do not list is what a `Raw` begins as: they name the reserved
/// ideographs, currency signs and emoji too.)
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

/// Every line of the four files into `raws`, one for each code point.
fn read(raws: []Raw, texts: [inputs.len][]const u8) !void {
    for (texts, 0..) |text, file| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const entry = try parse(line) orelse continue;
            for (raws[entry.first .. @as(usize, entry.last) + 1]) |*raw| switch (file) {
                0 => raw.line_break = std.meta.stringToEnum(LineBreak, entry.value) orelse return error.UnknownClass,
                1 => raw.width = std.meta.stringToEnum(Width, entry.value) orelse return error.UnknownWidth,
                2 => raw.category = std.meta.stringToEnum(Category, entry.value) orelse return error.UnknownCategory,
                else => if (std.mem.eql(u8, entry.value, "Extended_Pictographic")) {
                    raw.pictographic = true;
                } else if (std.mem.eql(u8, entry.value, "Emoji_Presentation")) {
                    raw.presented = true;
                },
            };
        }
    }
}

const hangul = .{ .first = 0xAC00, .last = 0xD7A3 };
const han = .{ .first = 0x4E00, .last = 0x9FFF };

/// Where another unit begins, each with that unit above the 21 bits of its first code point. What `of` of the file knows without them is held to
/// it here: the ideographs, and the syllables of Hangul, which it tells by their number and which are one range here.
fn ranges(allocator: Allocator, raws: []const Raw) ![]u32 {
    var out: std.ArrayList(u32) = .empty;
    errdefer out.deinit(allocator);
    var last: ?Unit = null;
    for (raws, 0..) |raw, i| {
        const cp: u21 = @intCast(i);
        const unit = unitOf(cp, raw);
        if (cp > hangul.first and cp <= hangul.last) {
            if (!(unit.class == .h2 or unit.class == .h3) or (unit.class == .h2) != ((cp - hangul.first) % 28 == 0)) return error.UnexpectedHangul;
            continue;
        }
        if (cp >= han.first and cp <= han.last and unit != Unit{ .class = .id, .east = true, .letter = true, .loosens = .no }) return error.UnexpectedHan;
        if (last) |l| if (l == unit) continue;
        try out.append(allocator, @as(u32, @as(u11, @bitCast(unit))) << 21 | cp);
        last = unit;
    }
    return out.toOwnedSlice(allocator);
}

const header =
    \\// Copyright © 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries.
    \\// The tables are Data Files under the Unicode License V3 (THIRD_PARTY_NOTICES.md, "Unicode data").
    \\
    \\/// The line breaking classes of UAX #14, but those that LB1 resolves; with `start` for the start of a text and `object` for an image or another
    \\/// box in it, `pi` and `pf` for the marks of QU that open and close, `dc` for the dotted circle, and `pl` for a letter that is reserved
    \\/// for an emoji.
    \\
;

const runtime_source =
    \\
    \\/// Which breaks before the character - after it, for a prefix - CSS Text 3 5.2 allows where `line-break` is not strict: `iteration` in loose,
    \\/// `hyphen` in loose and normal, and `centred` in loose, the last two in Chinese and Japanese only.
    \\pub const Loosens = enum(u2) { no, iteration, hyphen, centred };
    \\
    \\/// What the rules ask of a character.
    \\pub const Unit = packed struct(u11) {
    \\    class: Class,
    \\    /// Its East_Asian_Width is F, W or H (UAX #14's $EastAsian).
    \\    east: bool = false,
    \\    /// CSS Text 3 5.1: one of the letters of a word, for `word-break`.
    \\    letter: bool = false,
    \\    loosens: Loosens = .no,
    \\    /// An emoji that is a picture in colours where nothing says otherwise (UTS #51, Emoji_Presentation).
    \\    picture: bool = false,
    \\};
    \\
    \\const Range = packed struct(u32) { start: u21, unit: Unit };
    \\
    \\pub fn of(cp: u21) Unit {
    \\    if (cp < ascii.len) return ascii[cp];
    \\    // Most of a text that has them.
    \\    if (cp >= 0x4E00 and cp <= 0x9FFF) return .{ .class = .id, .east = true, .letter = true };
    \\    if (cp >= 0x3000 and cp <= 0x30FF) return kana[cp - 0x3000];
    \\    if (cp >= 0xAC00 and cp <= 0xD7A3) return .{ .class = if ((cp - 0xAC00) % 28 == 0) .h2 else .h3, .east = true, .letter = true };
    \\    return find(cp);
    \\}
    \\
    \\fn find(cp: u21) Unit {
    \\    var from: usize = 0;
    \\    var to: usize = ranges.len;
    \\    while (to - from > 1) {
    \\        const middle = (from + to) / 2;
    \\        if (@as(Range, @bitCast(ranges[middle])).start <= cp) from = middle else to = middle;
    \\    }
    \\    return @as(Range, @bitCast(ranges[from])).unit;
    \\}
    \\
    \\const ascii: [0x80]Unit = unitsFrom(0, 0x80);
    \\/// The two kanas, with the punctuation of Chinese and Japanese.
    \\const kana: [0x100]Unit = unitsFrom(0x3000, 0x100);
    \\
    \\fn unitsFrom(comptime first: u21, comptime count: usize) [count]Unit {
    \\    @setEvalBranchQuota(100 * count);
    \\    var units: [count]Unit = undefined;
    \\    for (&units, 0..) |*unit, i| unit.* = find(first + i);
    \\    return units;
    \\}
    \\
    \\/// Where another unit begins: that, above the 21 bits of its first code point.
    \\const ranges = [_]u32{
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
    const raws = try allocator.alloc(Raw, last_code_point + 1);
    defer allocator.free(raws);
    @memset(raws, .{});
    try read(raws, texts);
    const found = try ranges(allocator, raws);
    defer allocator.free(found);

    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! Generated by tools/unicode/generate_line_break_tables.zig; DO NOT EDIT.\n//! Where a line may end beside a character, by Unicode 18.0.0 and CSS Text 3.\n//! Regenerate: zig build line-break-tables -j2 -- <inputs> src/platform/kit/html_layout/line_break_classes.zig\n");
    for (inputs) |input| try w.print("//! https://www.unicode.org/Public/18.0.0/ucd/{s}\n//! SHA256: {s}\n", .{ input.path, input.sha256 });
    try w.writeAll(header);
    try w.writeAll("pub const Class = enum(u6) {");
    for (std.enums.values(Class), 0..) |class, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", @tagName(class) });
    try w.writeAll("};\n");
    try w.writeAll(runtime_source);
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

test "a line of a property file, and one that says nothing" {
    const some = (try parse("0041..005A     ; AL # L&  [26] LATIN CAPITAL LETTER A..LATIN CAPITAL LETTER Z")).?;
    try std.testing.expectEqual(@as(u21, 0x41), some.first);
    try std.testing.expectEqual(@as(u21, 0x5A), some.last);
    try std.testing.expectEqualStrings("AL", some.value);
    try std.testing.expectEqual(@as(u21, 0x20), (try parse("0020 ; SP # Zs SPACE")).?.last);
    try std.testing.expectEqual(@as(?Entry, null), try parse("# @missing: 0000..10FFFF; XX"));
    try std.testing.expectEqual(@as(?Entry, null), try parse(""));
    try std.testing.expectError(error.InvalidRange, parse("0041..0040 ; AL"));
}

test "a character of two classes is told by its category, and by what CSS says of it" {
    const Case = struct { u21, Raw, Unit };
    for ([_]Case{
        .{ 'a', .{ .line_break = .AL, .width = .Na, .category = .Ll }, .{ .class = .al, .east = false, .letter = true, .loosens = .no } },
        .{ 0xAB, .{ .line_break = .QU, .category = .Pi }, .{ .class = .pi, .east = false, .letter = false, .loosens = .no } },
        .{ 0xBB, .{ .line_break = .QU, .category = .Pf }, .{ .class = .pf, .east = false, .letter = false, .loosens = .no } },
        .{ 0x25CC, .{ .line_break = .AL, .category = .So }, .{ .class = .dc, .east = false, .letter = true, .loosens = .no } },
        .{ 0xE31, .{ .line_break = .SA, .category = .Mn }, .{ .class = .cm, .east = false, .letter = false, .loosens = .no } },
        .{ 0xE01, .{ .line_break = .SA, .category = .Lo }, .{ .class = .al, .east = false, .letter = true, .loosens = .no } },
        .{ 0x3005, .{ .line_break = .NS, .width = .W, .category = .Lm }, .{ .class = .ns, .east = true, .letter = true, .loosens = .iteration } },
        .{ 0x301C, .{ .line_break = .NS, .width = .W, .category = .Pd }, .{ .class = .ns, .east = true, .letter = false, .loosens = .hyphen } },
        .{ 0xB0, .{ .line_break = .PO, .width = .A, .category = .So }, .{ .class = .po, .east = false, .letter = false, .loosens = .centred } },
        .{ '%', .{ .line_break = .PO, .width = .Na, .category = .Po }, .{ .class = .po, .east = false, .letter = false, .loosens = .no } },
        .{ 0x1FAFF, .{ .line_break = .ID, .width = .W, .pictographic = true }, .{ .class = .eb, .east = true, .letter = true, .loosens = .no } },
        .{ 0x1F8FF, .{ .pictographic = true }, .{ .class = .pl, .east = false, .letter = true, .loosens = .no } },
        .{ 0x1F600, .{ .line_break = .ID, .width = .W, .category = .So, .pictographic = true, .presented = true }, .{ .class = .id, .east = true, .letter = true, .loosens = .no, .picture = true } },
    }) |case| try std.testing.expectEqual(case[2], unitOf(case[0], case[1]));
}

test "characters of one unit in a row are one range" {
    var raws: [4]Raw = .{ .{ .line_break = .CM }, .{ .line_break = .CM }, .{ .line_break = .AL, .category = .Ll }, .{ .line_break = .CM } };
    const found = try ranges(std.testing.allocator, &raws);
    defer std.testing.allocator.free(found);
    try std.testing.expectEqual(@as(usize, 3), found.len);
    for (found, [_]u21{ 0, 2, 3 }) |range, start| try std.testing.expectEqual(start, @as(u21, @truncate(range)));
}
