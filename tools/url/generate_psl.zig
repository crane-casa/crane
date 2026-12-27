//! Makes src/url/public_suffix_data.zig from Mozilla's Public Suffix List
//! (docs/releasing.md, "The list of public suffixes"; GitHub #1627, #1629).
//!
//!   curl -fsSL -o tmp/public_suffix_list.dat https://publicsuffix.org/list/public_suffix_list.dat
//!   zig run tools/url/generate_psl.zig -- tmp/public_suffix_list.dat src/url/public_suffix_data.zig
//!
//! The list is fetched anew each time and not kept here: the copy that was, was
//! thirteen months old before anybody saw it. What the list says of itself at
//! its top - its version, which is when it was made, and its commit - goes into
//! the file, and the nightly reads it there and says when it is too old
//! (tools/release/suffix_age.zig).
//!
//! A rule is written as the host parser writes a host: a label with letters
//! outside ASCII in its xn-- form (RFC 3492). As the list writes it, 公司.cn, it
//! would never match one. Chromium's net/tools/tld_cleanup and Firefox's
//! netwerk/dns/prepare_tlds.py do the same; WebKit has no list of its own and asks
//! the system. Every rule is held to the host parser by
//! tests/url/nightly1_suffix_list_test.zig.
//!
//! A list that is cut off, or that is something else, is refused, and nothing
//! is written. std only.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const List = struct {
    /// "2026-12-23_14-22-00_UTC": when it was made.
    version: []const u8,
    /// Its commit in https://github.com/publicsuffix/list.
    commit: []const u8,
    /// In the list's order, as hosts are written.
    rules: []const []const u8,
};

pub const Error = error{ NoVersion, NoCommit, CutOff, OutsideOfItsParts, NotARule } || Allocator.Error;

/// The list's two parts, in their order. The last line is what a download that
/// was cut off lacks.
const parts = [_][]const u8{ "// ===BEGIN ICANN DOMAINS===", "// ===END ICANN DOMAINS===", "// ===BEGIN PRIVATE DOMAINS===", "// ===END PRIVATE DOMAINS===" };

/// What `text`, the list as it is published, says. What it answers is `arena`'s
/// or a part of `text`.
pub fn read(arena: Allocator, text: []const u8) Error!List {
    var version: ?[]const u8 = null;
    var commit: ?[]const u8 = null;
    var rules: std.ArrayList([]const u8) = .empty;
    var part: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, "//")) {
            if (part < parts.len and std.mem.eql(u8, line, parts[part])) part += 1;
            if (after(line, "// VERSION: ")) |value| version = version orelse value;
            if (after(line, "// COMMIT: ")) |value| commit = commit orelse value;
            continue;
        }
        // "Each line is only read up to the first whitespace"
        // (https://github.com/publicsuffix/list/wiki/Format).
        const rule = line[0 .. std.mem.indexOfAny(u8, line, " \t") orelse line.len];
        if (rule.len == 0) continue;
        if (part != 1 and part != 3) return error.OutsideOfItsParts;
        try rules.append(arena, try hostForm(arena, rule));
    }
    if (part != parts.len) return error.CutOff;
    return .{
        .version = if (version) |v| if (isVersion(v)) v else return error.NoVersion else return error.NoVersion,
        .commit = if (commit) |c| if (isCommit(c)) c else return error.NoCommit else return error.NoCommit,
        .rules = rules.items,
    };
}

fn after(line: []const u8, start: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, line, start)) std.mem.trim(u8, line[start.len..], " \t") else null;
}

/// "2026-12-23_14-22-00_UTC".
fn isVersion(text: []const u8) bool {
    const form = "dddd-dd-dd_dd-dd-dd_UTC";
    if (text.len != form.len) return false;
    for (text, form) |c, f| if (if (f == 'd') !std.ascii.isDigit(c) else c != f) return false;
    return true;
}

fn isCommit(text: []const u8) bool {
    if (text.len != 40) return false;
    for (text) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

/// `rule` with each label as the host parser writes it. A wildcard is a rule's
/// first label, and "!" stands before an exception: src/url/public_suffix.zig
/// looks for them nowhere else, so a rule with one elsewhere is refused.
fn hostForm(arena: Allocator, rule: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const name = if (rule[0] == '!') rule[1..] else rule;
    if (rule[0] == '!') try out.append(arena, '!');
    var labels = std.mem.splitScalar(u8, name, '.');
    var first = true;
    while (labels.next()) |label| : (first = false) {
        if (!first) try out.append(arena, '.');
        if (label.len == 0) return error.NotARule;
        if (std.mem.eql(u8, label, "*")) {
            if (!first or rule[0] == '!' or labels.peek() == null) return error.NotARule;
            try out.append(arena, '*');
        } else if (isAscii(label)) {
            for (label) |c| if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return error.NotARule;
            try out.appendSlice(arena, label);
        } else {
            try out.appendSlice(arena, "xn--");
            try appendPunycode(arena, &out, label);
        }
    }
    return out.items;
}

fn isAscii(text: []const u8) bool {
    for (text) |c| if (c >= 0x80) return false;
    return true;
}

/// RFC 3492, 6.3 "Encoding procedure".
fn appendPunycode(arena: Allocator, out: *std.ArrayList(u8), label: []const u8) Error!void {
    const view = std.unicode.Utf8View.init(label) catch return error.NotARule;
    var points: std.ArrayList(u32) = .empty;
    var it = view.iterator();
    while (it.nextCodepoint()) |point| try points.append(arena, point);
    var basic: u32 = 0;
    for (points.items) |point| if (point < 0x80) {
        try out.append(arena, @intCast(point));
        basic += 1;
    };
    if (basic > 0) try out.append(arena, '-');
    var n: u32 = 0x80;
    var delta: u32 = 0;
    var bias: u32 = 72;
    var handled = basic;
    while (handled < points.items.len) {
        var next: u32 = std.math.maxInt(u32);
        for (points.items) |point| if (point >= n) {
            next = @min(next, point);
        };
        delta += (next - n) * (handled + 1);
        n = next;
        for (points.items) |point| {
            if (point < n) delta += 1;
            if (point != n) continue;
            var q = delta;
            var k: u32 = 36;
            while (true) : (k += 36) {
                const t: u32 = if (k <= bias) 1 else if (k >= bias + 26) 26 else k - bias;
                if (q < t) break;
                try out.append(arena, digit(t + (q - t) % (36 - t)));
                q = (q - t) / (36 - t);
            }
            try out.append(arena, digit(q));
            bias = adapted(delta, handled + 1, handled == basic);
            delta = 0;
            handled += 1;
        }
        delta += 1;
        n += 1;
    }
}

/// RFC 3492, 6.1 "Bias adaptation function".
fn adapted(delta: u32, points: u32, first: bool) u32 {
    var d = if (first) delta / 700 else delta / 2;
    d += d / points;
    var k: u32 = 0;
    while (d > 455) : (k += 36) d /= 35;
    return k + 36 * d / (d + 38);
}

fn digit(value: u32) u8 {
    return @intCast(if (value < 26) 'a' + value else '0' + value - 26);
}

/// The Zig file of `list`, whose lines tools/url/psl_table.zig reads.
pub fn write(writer: *std.Io.Writer, list: List) std.Io.Writer.Error!void {
    try writer.print(
        \\//! Mozilla's Public Suffix List, as src/url/public_suffix.zig compares hosts
        \\//! with it. GENERATED by tools/url/generate_psl.zig from
        \\//! https://publicsuffix.org/list/public_suffix_list.dat: never edited, but made
        \\//! anew (docs/releasing.md, "The list of public suffixes").
        \\//!
        \\//! This Source Code Form is subject to the terms of the Mozilla Public
        \\//! License, v. 2.0. If a copy of the MPL was not distributed with this
        \\//! file, You can obtain one at https://mozilla.org/MPL/2.0/.
        \\
        \\const std = @import("std");
        \\
        \\/// When the list was made, as it says at its top.
        \\pub const PSL_VERSION = "{s}";
        \\
        \\/// Its commit in https://github.com/publicsuffix/list.
        \\pub const PSL_COMMIT = "{s}";
        \\
        \\/// Public Suffix List rules as a compile-time string map
        \\pub const PSL_RULES = std.StaticStringMap(void).initComptime(.{{
        \\
    , .{ list.version, list.commit });
    for (list.rules) |rule| try writer.print("    .{{ \"{s}\", {{}} }},\n", .{rule});
    try writer.print(
        \\}});
        \\
        \\/// Total number of PSL rules
        \\pub const PSL_RULE_COUNT: usize = {d};
        \\
    , .{list.rules.len});
}

pub fn main(init: std.process.Init) !u8 {
    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: generate_psl <public_suffix_list.dat> <src/url/public_suffix_data.zig>\n", .{});
        return 2;
    }
    const text = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], arena, .limited(16 << 20));
    const list = read(arena, text) catch |err| {
        std.debug.print("generate_psl: {s}: {t}; nothing is written\n", .{ args[1], err });
        return 1;
    };
    var out: std.Io.Writer.Allocating = .init(arena);
    try write(&out.writer, list);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = out.written() });
    std.debug.print("generate_psl: {s}: {d} rules of the list of {s}\n", .{ args[2], list.rules.len, list.version });
    return 0;
}

const testing = std.testing;

const small =
    \\// This Source Code Form is subject to the terms of the Mozilla Public
    \\
    \\// VERSION: 2026-12-23_14-22-00_UTC
    \\// COMMIT: fb7b2f6c14cfb03225337305b59adbc9a0fadc1e
    \\
    \\// ===BEGIN ICANN DOMAINS===
    \\
    \\// ac : a registry
    \\ac
    \\com.ac and what stands behind a rule is no part of it
    \\*.ck
    \\!www.ck
    \\公司.cn
    \\// ===END ICANN DOMAINS===
    \\// ===BEGIN PRIVATE DOMAINS===
    \\shop.example
    \\// ===END PRIVATE DOMAINS===
    \\
;

test "the list's version, its commit and its rules in their order, as hosts are written" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const list = try read(arena.allocator(), small);
    try testing.expectEqualStrings("2026-12-23_14-22-00_UTC", list.version);
    try testing.expectEqualStrings("fb7b2f6c14cfb03225337305b59adbc9a0fadc1e", list.commit);
    const expected = [_][]const u8{ "ac", "com.ac", "*.ck", "!www.ck", "xn--55qx5d.cn", "shop.example" };
    try testing.expectEqualDeep(@as([]const []const u8, &expected), list.rules);
}

test "letters outside ASCII in the form that is sent" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{
        .{ "個人.hk", "xn--gmqw5a.hk" },
        .{ "båtsfjord.no", "xn--btsfjord-9za.no" },
        .{ "aéroport.ci", "xn--aroport-bya.ci" },
        .{ "ᬩᬮᬶ.id", "xn--9tfky.id" },
        .{ "ایران.ir", "xn--mgba3a4f16a.ir" },
        .{ "рф", "xn--p1ai" },
    }) |pair| try testing.expectEqualStrings(pair[1], try hostForm(arena.allocator(), pair[0]));
}

test "what is not the list, or only a part of it, is refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { was: []const u8, is: []const u8, err: Error };
    for ([_]Case{
        .{ .was = "// VERSION: 2026-12-23_14-22-00_UTC", .is = "//", .err = error.NoVersion },
        .{ .was = "2026-12-23_14", .is = "yesterday", .err = error.NoVersion },
        .{ .was = "fb7b2f6c", .is = "", .err = error.NoCommit },
        .{ .was = "// ===END PRIVATE DOMAINS===", .is = "", .err = error.CutOff },
        .{ .was = "// ===BEGIN ICANN DOMAINS===", .is = "", .err = error.OutsideOfItsParts },
        .{ .was = "com.ac", .is = "Com.ac", .err = error.NotARule },
        .{ .was = "com.ac", .is = "com..ac", .err = error.NotARule },
        .{ .was = "*.ck", .is = "a.*.ck", .err = error.NotARule },
        .{ .was = "*.ck", .is = "*", .err = error.NotARule },
        .{ .was = "!www.ck", .is = "!*.ck", .err = error.NotARule },
        .{ .was = "!www.ck", .is = "!", .err = error.NotARule },
    }) |case| {
        errdefer std.debug.print("{s} for {s}\n", .{ case.is, case.was });
        try testing.expectError(case.err, read(a, try std.mem.replaceOwned(u8, a, small, case.was, case.is)));
    }
    try testing.expectError(error.CutOff, read(a, ""));
    try testing.expectError(error.OutsideOfItsParts, read(a, "<!DOCTYPE html>\n"));
}

test "the build's table takes the written file, and it says how old the list is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try read(a, small);
    var out: std.Io.Writer.Allocating = .init(a);
    try write(&out.writer, list);
    try testing.expectEqualDeep(list.rules, @as([]const []const u8, try @import("psl_table.zig").parseRules(a, out.written())));
    try testing.expect(std.mem.indexOf(u8, out.written(), "\npub const PSL_VERSION = \"2026-12-23_14-22-00_UTC\";\n") != null);
    try testing.expect(std.mem.indexOf(u8, out.written(), "\npub const PSL_COMMIT = \"fb7b2f6c14cfb03225337305b59adbc9a0fadc1e\";\n") != null);
}
