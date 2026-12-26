//! What a test of test262 says about itself, in the comment of YAML at its
//! head (`/*--- ... ---*/`; INTERPRETING.md in its repository): how it is to be
//! run, and what is to come of it. Only what a run needs is read.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A test that is to end with an error.
pub const Negative = struct {
    /// "parse", "resolution" or "runtime".
    phase: []const u8,
    /// The name of its constructor.
    type: []const u8,
};

pub const Metadata = struct {
    /// Files of harness/ that run before it, besides those that every test has.
    includes: []const []const u8 = &.{},
    /// It says itself when it is done, by `print`.
    is_async: bool = false,
    /// Nothing may run before it.
    raw: bool = false,
    /// Its source is a module's.
    module: bool = false,
    no_strict: bool = false,
    only_strict: bool = false,
    negative: ?Negative = null,
    /// It starts agents (`$262.agent`), or its agent must not be able to wait:
    /// neither is a page's.
    agents: bool = false,

    /// Whether it runs in sloppy and in strict code.
    pub fn modes(m: Metadata) struct { sloppy: bool, strict: bool } {
        if (m.raw or m.module or m.no_strict) return .{ .sloppy = true, .strict = false };
        return .{ .sloppy = !m.only_strict, .strict = true };
    }
};

/// The metadata of the test whose source is `text`. All that it names is in
/// `arena`.
pub fn read(arena: Allocator, text: []const u8) !Metadata {
    var m: Metadata = .{ .agents = std.mem.indexOf(u8, text, "$262.agent") != null };
    const start = (std.mem.indexOf(u8, text, "/*---") orelse return m) + "/*---".len;
    const end = std.mem.indexOfPos(u8, text, start, "---*/") orelse return m;
    // Some tests are about how a line ends, and are written so throughout.
    const crlf = try std.mem.replaceOwned(u8, arena, text[start..end], "\r\n", "\n");
    std.mem.replaceScalar(u8, crlf, '\r', '\n');

    m.includes = try list(arena, crlf, "includes");
    for (m.includes) |file| if (std.mem.eql(u8, file, "atomicsHelper.js")) {
        m.agents = true;
    };
    for (try list(arena, crlf, "flags")) |flag| {
        const Flag = enum { async, raw, module, noStrict, onlyStrict, CanBlockIsFalse };
        switch (std.meta.stringToEnum(Flag, flag) orelse continue) {
            .async => m.is_async = true,
            .raw => m.raw = true,
            .module => m.module = true,
            .noStrict => m.no_strict = true,
            .onlyStrict => m.only_strict = true,
            .CanBlockIsFalse => m.agents = true,
        }
    }
    if (valueOf(crlf, "negative")) |value| m.negative = .{
        .phase = nested(value, "phase") orelse "",
        .type = nested(value, "type") orelse "",
    };
    return m;
}

/// The text of the top-level key `key`: what is behind it on its line, and
/// the lines after that are indented or go on with a list.
fn valueOf(yaml: []const u8, key: []const u8) ?[]const u8 {
    var at: usize = 0;
    while (at < yaml.len) {
        const line_end = std.mem.indexOfScalarPos(u8, yaml, at, '\n') orelse yaml.len;
        const line = yaml[at..line_end];
        if (line.len > key.len and line[key.len] == ':' and std.mem.startsWith(u8, line, key)) {
            const from = at + key.len + 1;
            var to = line_end;
            while (to < yaml.len) {
                const next = yaml[to + 1 ..];
                if (next.len == 0 or (next[0] != ' ' and next[0] != '\t' and next[0] != '-' and next[0] != ']' and next[0] != '\n')) break;
                to = std.mem.indexOfScalarPos(u8, yaml, to + 1, '\n') orelse yaml.len;
            }
            return yaml[from..to];
        }
        at = line_end + 1;
    }
    return null;
}

/// The items of a list, `[a, b]` or one a line behind a dash.
fn list(arena: Allocator, yaml: []const u8, key: []const u8) ![]const []const u8 {
    const value = std.mem.trim(u8, valueOf(yaml, key) orelse return &.{}, " \t\n");
    var items: std.ArrayList([]const u8) = .empty;
    if (value.len > 0 and value[0] == '[') {
        var it = std.mem.splitScalar(u8, value[1 .. std.mem.indexOfScalar(u8, value, ']') orelse value.len], ',');
        while (it.next()) |item| {
            const name = std.mem.trim(u8, item, " \t\n");
            if (name.len > 0) try items.append(arena, name);
        }
    } else {
        var it = std.mem.splitScalar(u8, value, '\n');
        while (it.next()) |line| {
            const item = std.mem.trim(u8, line, " \t");
            if (item.len > 1 and item[0] == '-') try items.append(arena, std.mem.trim(u8, item[1..], " \t"));
        }
    }
    return items.items;
}

/// The first word behind `key:` in the lines of `value`.
fn nested(value: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, value, '\n');
    while (it.next()) |line| {
        const text = std.mem.trim(u8, line, " \t");
        if (text.len <= key.len or text[key.len] != ':' or !std.mem.startsWith(u8, text, key)) continue;
        const word = std.mem.trim(u8, text[key.len + 1 ..], " \t");
        return word[0 .. std.mem.indexOfAny(u8, word, " \t#") orelse word.len];
    }
    return null;
}

const testing = std.testing;

fn expectItems(want: []const []const u8, got: []const []const u8) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

test "a test that says nothing runs in sloppy and in strict code" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const m = try read(arena.allocator(), "// Copyright\n/*---\ndescription: a test\nesid: sec-x\n---*/\nassert(true);\n");
    try testing.expectEqual(true, m.modes().sloppy);
    try testing.expectEqual(true, m.modes().strict);
    try testing.expect(m.negative == null and !m.is_async and !m.agents);
    try expectItems(&.{}, m.includes);
    // One without the comment too.
    try testing.expectEqual(true, (try read(arena.allocator(), "1;")).modes().strict);
}

test "flags and includes, on one line, on several, and one a line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try read(a, "/*---\nflags: [async, onlyStrict]\nincludes: [compareArray.js, sm/non262.js]\nfeatures: [flags]\n---*/");
    try testing.expect(one.is_async and one.only_strict and !one.modes().sloppy and one.modes().strict);
    try expectItems(&.{ "compareArray.js", "sm/non262.js" }, one.includes);
    const several = try read(a, "/*---\nincludes: [\n  a.js,\n  b.js\n]\nflags: [noStrict]\n---*/");
    try expectItems(&.{ "a.js", "b.js" }, several.includes);
    try testing.expect(several.modes().sloppy and !several.modes().strict);
    const dashes = try read(a, "/*---\nflags:\n  - raw\nincludes:\n- propertyHelper.js\n  - deepEqual.js\ninfo: |\n  flags: [module]\n---*/");
    try testing.expect(dashes.raw and !dashes.module);
    try expectItems(&.{ "propertyHelper.js", "deepEqual.js" }, dashes.includes);
}

test "what is to go wrong, and where" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const m = try read(arena.allocator(), "/*---\ndescription: >\n  type: Error is no part of this\nnegative:\n  phase: parse\n  type: SyntaxError\nflags: [module]\n---*/\n$DONOTEVALUATE();\n");
    try testing.expectEqualStrings("parse", m.negative.?.phase);
    try testing.expectEqualStrings("SyntaxError", m.negative.?.type);
    try testing.expect(m.module and !m.modes().strict);
}

test "a test about line endings has them in its comment too" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "/*---\r\nflags: [noStrict]\r\nnegative:\r\n  phase: runtime\r\n  type: Test262Error\r\n---*/", "/*---\rflags: [noStrict]\rnegative:\r  phase: runtime\r  type: Test262Error\r---*/" }) |text| {
        const m = try read(arena.allocator(), text);
        try testing.expect(m.no_strict);
        try testing.expectEqualStrings("Test262Error", m.negative.?.type);
    }
}

test "tests with agents of their own are known: by their code, a flag or a file" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "/*---\n---*/\n$262.agent.start('');", "/*---\nflags: [CanBlockIsFalse]\n---*/", "/*---\nincludes: [atomicsHelper.js]\n---*/" }) |text| {
        try testing.expect((try read(arena.allocator(), text)).agents);
    }
}
