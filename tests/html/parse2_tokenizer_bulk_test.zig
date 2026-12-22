//! parse2 (GitHub #651, [rulings parse2-1, parse2-2] B1): the tokenizer's bulk paths - the
//! data and raw-text runs, the quoted attribute values and the tag fast path - give exactly
//! what the per-character state machine gives (HTML 13.2.5, one character per state step),
//! token for token, with the input's line, column and offset at each token, and the same
//! parse errors at the same places.
//!
//! `Tokenizer.fast_paths = false` is the reference: every bulk path off, each character
//! consumed and dispatched on its own. The inputs: every html5lib tree-construction input in
//! the WPT tree, inputs built to put a `<`, `&`, CR, NUL, a control character or a 2-, 3- or
//! 4-byte UTF-8 sequence (valid and not) at each offset of a 16/32/64-byte block in each kind
//! of run, a seeded fuzzer, and a script-created parser's input split at every offset.
//!
//! A text run is the tokenizer's promise to the tree builder (lesson spec-compliance-a-
//! batched-token-must-not-hide-what-the-spec-reads-per-character.md): its first character is
//! not whitespace, it holds no NUL and no CR, and it is valid UTF-8 - invalid input never
//! reaches a run, the per-character path turns it into U+FFFD. The recorder checks each run.
//!
//! The tree builder's two consumers that walk a run per character (in table text, the
//! frameset modes) take code points, so a run holding multi-byte UTF-8 builds the tree the
//! per-character path builds ([ruling parse2-2]).

const std = @import("std");
const testing = std.testing;

const html = @import("html");
const parser = html.parser;
const Tokenizer = parser.Tokenizer;
const TreeBuilder = parser.TreeBuilder;
const TreeNode = parser.TreeNode;
const InputStreamManager = parser.document_write.InputStreamManager;

const Allocator = std.mem.Allocator;

/// The token stream and parse errors one tokenizer gave, written out so that two runs
/// compare as strings.
const Recording = struct {
    allocator: Allocator,
    /// Each non-text token with the input's line, column and offset when it came; the text
    /// between two of them as one string, however many tokens carried it.
    tokens: std.ArrayList(u8) = .empty,
    /// Each parse error: code, line, column, offset.
    errors: std.ArrayList(u8) = .empty,
    text: std.ArrayList(u8) = .empty,
    /// Text runs that broke a property the tree builder relies on, written out.
    broken_runs: std.ArrayList(u8) = .empty,

    fn deinit(self: *Recording) void {
        self.tokens.deinit(self.allocator);
        self.errors.deinit(self.allocator);
        self.text.deinit(self.allocator);
        self.broken_runs.deinit(self.allocator);
    }

    fn onError(info: parser.ParseError, context: ?*anyopaque) void {
        const self: *Recording = @ptrCast(@alignCast(context.?));
        self.errors.print(self.allocator, "{s}@{d}:{d}:{d}\n", .{ @tagName(info.code), info.line, info.column, info.offset }) catch @panic("out of memory recording a parse error");
    }

    fn flushText(self: *Recording) !void {
        if (self.text.items.len == 0) return;
        try self.tokens.print(self.allocator, "text \"{f}\"\n", .{std.zig.fmtString(self.text.items)});
        self.text.clearRetainingCapacity();
    }

    fn at(self: *Recording, tokenizer: *Tokenizer) !void {
        const place = tokenizer.input.location();
        try self.tokens.print(self.allocator, " @{d}:{d}:{d}\n", .{ place.line, place.column, place.offset });
    }

    fn take(self: *Recording, tokenizer: *Tokenizer, token: parser.Token) !void {
        switch (token) {
            .text_run => |run| {
                try checkRun(self, run.data);
                try self.text.appendSlice(self.allocator, run.data);
            },
            .character => |cp| {
                var buffer: [4]u8 = undefined;
                try self.text.appendSlice(self.allocator, encodeWtf8(cp, &buffer));
            },
            .start_tag, .end_tag => |tag| {
                try self.flushText();
                try self.tokens.print(self.allocator, "{s}{s}", .{ if (token == .end_tag) "</" else "<", tag.getTagName() });
                for (tag.attributes.toSlice()) |attribute| {
                    try self.tokens.print(self.allocator, " {s}=\"{f}\"", .{ attribute.getName(), std.zig.fmtString(attribute.getValue()) });
                }
                try self.tokens.print(self.allocator, "{s}{s}", .{ if (tag.self_closing) "/>" else ">", if (tag.had_duplicate_attribute) " dup" else "" });
                try self.at(tokenizer);
            },
            .comment => |comment| {
                try self.flushText();
                try self.tokens.print(self.allocator, "<!--{f}-->", .{std.zig.fmtString(comment.getData())});
                try self.at(tokenizer);
            },
            .processing_instruction => |pi| {
                try self.flushText();
                try self.tokens.print(self.allocator, "<?{f}|{f}?>", .{ std.zig.fmtString(pi.getTarget()), std.zig.fmtString(pi.getData()) });
                try self.at(tokenizer);
            },
            .doctype => |doctype| {
                try self.flushText();
                try self.tokens.print(self.allocator, "<!doctype {s}|{s}|{s}|{s}>", .{
                    doctype.getName() orelse "(none)",
                    doctype.getPublicIdentifier() orelse "(none)",
                    doctype.getSystemIdentifier() orelse "(none)",
                    if (doctype.force_quirks) "quirks" else "-",
                });
                try self.at(tokenizer);
            },
            .eof => {
                try self.flushText();
                try self.tokens.appendSlice(self.allocator, "EOF");
                try self.at(tokenizer);
            },
        }
    }
};

/// A code point the way the tree builder writes it into a text node: UTF-8, and a lone
/// surrogate (which the input stream passes on) as its three bytes.
fn encodeWtf8(cp: u21, buffer: *[4]u8) []const u8 {
    if (cp < 0x80) {
        buffer[0] = @intCast(cp);
        return buffer[0..1];
    }
    if (cp < 0x800) {
        buffer[0] = @intCast(0xC0 | (cp >> 6));
        buffer[1] = @intCast(0x80 | (cp & 0x3F));
        return buffer[0..2];
    }
    if (cp < 0x10000) {
        buffer[0] = @intCast(0xE0 | (cp >> 12));
        buffer[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buffer[2] = @intCast(0x80 | (cp & 0x3F));
        return buffer[0..3];
    }
    buffer[0] = @intCast(0xF0 | (cp >> 18));
    buffer[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
    buffer[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
    buffer[3] = @intCast(0x80 | (cp & 0x3F));
    return buffer[0..4];
}

/// A text run's promise to the tree builder: not empty, no whitespace first, no NUL, no CR,
/// valid UTF-8 (no surrogate: the per-character path reports one).
fn checkRun(self: *Recording, data: []const u8) !void {
    var why: ?[]const u8 = null;
    if (data.len == 0) why = "empty";
    if (why == null) switch (data[0]) {
        '\t', '\n', 0x0C, ' ' => why = "begins with whitespace",
        else => {},
    };
    if (why == null and std.mem.indexOfAny(u8, data, "\x00\r") != null) why = "holds NUL or CR";
    if (why == null and !std.unicode.utf8ValidateSlice(data)) why = "is not valid UTF-8";
    if (why) |reason| try self.broken_runs.print(self.allocator, "run \"{f}\" {s}\n", .{ std.zig.fmtString(data), reason });
}

/// What the tree builder switches the tokenizer to after an HTML start tag (HTML 13.2.6.4:
/// "in head" and "in body", RCDATA / RAWTEXT / script data / PLAINTEXT elements; scripting
/// off, so noscript is not one).
fn stateAfter(tag: *const parser.TagToken) ?parser.State {
    const name = tag.getTagName();
    const Entry = struct { []const u8, parser.State };
    const table = [_]Entry{
        .{ "title", .rcdata },        .{ "textarea", .rcdata }, .{ "style", .rawtext },    .{ "xmp", .rawtext },
        .{ "iframe", .rawtext },      .{ "noembed", .rawtext }, .{ "noframes", .rawtext }, .{ "script", .script_data },
        .{ "plaintext", .plaintext },
    };
    for (table) |entry| if (std.mem.eql(u8, entry[0], name)) return entry[1];
    return null;
}

/// Tokenize `tokenizer`'s input to its end into `recording`, switching states as the tree
/// builder would. False when it suspended (a script-created parser's input ran out).
fn drain(tokenizer: *Tokenizer, recording: *Recording) !bool {
    while (true) {
        const next = try tokenizer.nextToken();
        var token = next orelse {
            if (tokenizer.suspended) return false;
            try recording.flushText();
            try recording.tokens.appendSlice(recording.allocator, "END");
            try recording.at(tokenizer);
            return true;
        };
        defer token.deinit();
        try recording.take(tokenizer, token);
        if (token == .start_tag) if (stateAfter(token.start_tag)) |state| {
            tokenizer.state = state;
        };
        if (token == .eof) return true;
    }
}

fn record(allocator: Allocator, input: []const u8, fast_paths: bool) !Recording {
    var recording: Recording = .{ .allocator = allocator };
    errdefer recording.deinit();
    var tokenizer = Tokenizer.init(allocator, input);
    defer tokenizer.deinit();
    tokenizer.fast_paths = fast_paths;
    tokenizer.setErrorCallback(Recording.onError, &recording);
    _ = try drain(&tokenizer, &recording);
    return recording;
}

/// A script-created parser's tokenizer given `input` in two writes, split at `split`.
fn recordSplit(allocator: Allocator, input: []const u8, split: usize, fast_paths: bool) !Recording {
    var recording: Recording = .{ .allocator = allocator };
    errdefer recording.deinit();
    var stream = try InputStreamManager.init(allocator, "");
    defer stream.deinit();
    stream.complete = false;
    stream.insertion_point = 0;
    var tokenizer = Tokenizer.initWithStreamManager(allocator, &stream);
    defer tokenizer.deinit();
    stream.attach(&tokenizer);
    tokenizer.fast_paths = fast_paths;
    tokenizer.setErrorCallback(Recording.onError, &recording);
    try stream.insert(input[0..split]);
    if (try drain(&tokenizer, &recording)) return recording;
    try stream.insert(input[split..]);
    if (try drain(&tokenizer, &recording)) return recording;
    stream.complete = true;
    _ = try drain(&tokenizer, &recording);
    return recording;
}

const Tally = struct {
    inputs: usize = 0,
    differing: usize = 0,
    broken: usize = 0,
};

/// The bulk paths against the per-character path on `input`; a difference is logged once.
fn compare(allocator: Allocator, input: []const u8, tally: *Tally) !void {
    tally.inputs += 1;
    var reference = try record(allocator, input, false);
    defer reference.deinit();
    var bulk = try record(allocator, input, true);
    defer bulk.deinit();
    try expectSame(input, &reference, &bulk, "whole input", tally);
}

fn expectSame(input: []const u8, reference: *const Recording, bulk: *const Recording, what: []const u8, tally: *Tally) !void {
    if (bulk.broken_runs.items.len > 0) {
        tally.broken += 1;
        if (tally.broken <= 3) std.log.err("input \"{f}\" ({s}): {s}", .{ std.zig.fmtString(input), what, bulk.broken_runs.items });
    }
    const same = std.mem.eql(u8, reference.tokens.items, bulk.tokens.items) and std.mem.eql(u8, reference.errors.items, bulk.errors.items);
    if (same) return;
    tally.differing += 1;
    if (tally.differing <= 3) std.log.err(
        "input \"{f}\" ({s}): the bulk paths differ from the per-character path\n--- per character\n{s}{s}--- bulk\n{s}{s}",
        .{ std.zig.fmtString(input), what, reference.tokens.items, reference.errors.items, bulk.tokens.items, bulk.errors.items },
    );
}

fn expectClean(tally: Tally) !void {
    if (tally.differing > 0 or tally.broken > 0) std.log.err("{d} of {d} inputs differ, {d} broke a run's promise", .{ tally.differing, tally.inputs, tally.broken });
    try testing.expectEqual(@as(usize, 0), tally.differing);
    try testing.expectEqual(@as(usize, 0), tally.broken);
}

const resources = "tests/wpt/html/syntax/parsing/resources/";

/// Every #data block of every html5lib tree-construction file, to `each`.
fn forEachHtml5libInput(allocator: Allocator, context: anytype, comptime each: fn (@TypeOf(context), []const u8) anyerror!void) !usize {
    var count: usize = 0;
    var dir = try std.Io.Dir.cwd().openDir(testing.io, resources, .{ .iterate = true });
    defer dir.close(testing.io);
    var it = dir.iterate();
    while (try it.next(testing.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".dat")) continue;
        const text = try dir.readFileAlloc(testing.io, entry.name, allocator, .limited(4 << 20));
        defer allocator.free(text);
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, text, at, "#data\n")) |start| {
            const data_start = start + "#data\n".len;
            const data_end = std.mem.indexOfPos(u8, text, data_start, "\n#errors") orelse break;
            at = data_end;
            try each(context, text[data_start..data_end]);
            count += 1;
        }
    }
    return count;
}

test "parse2: the bulk paths tokenize every html5lib input exactly as the per-character path" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse2_tokenizer_bulk_test: html5lib inputs");
    const allocator = churn.allocator();
    var tally: Tally = .{};
    const Each = struct {
        allocator: Allocator,
        tally: *Tally,
        fn run(self: @This(), input: []const u8) anyerror!void {
            try compare(self.allocator, input, self.tally);
        }
    };
    const count = try forEachHtml5libInput(allocator, Each{ .allocator = allocator, .tally = &tally }, Each.run);
    try churn.deinit();
    std.log.info("parse2 tokenizer: {d} html5lib inputs compared", .{count});
    try testing.expect(count > 1500);
    try expectClean(tally);
}

/// What each block-boundary input puts at every offset, alone or around plain text.
const specials = [_][]const u8{
    "<",      "&",        "\r",       "\r\n",         "\n",     "\x00", "\x01",     "\x0b",
    "\x7f",   "\t",       "\x0c",
    "é",
    "€",
    "😀",
    "\u{80}", "\u{fdd0}", "\u{fffe}", "\xed\xa0\x80", "\xff",   "\xc3", "\xe2\x82", "\xf0\x9f\x98",
    "\x80",   "&amp;",    "&mdash;",  "&#65;",        "&notin", "\"",   "'",        "=",
    "`",      "/",        ">",        "A",            "-->",    "]]>",  "</",       "?>",
};

/// The places a special can sit, with "{}" where it goes and around it the run it breaks.
const frames = [_][2][]const u8{
    .{ "x", "y</p>" }, // a data run
    .{ "<p title=\"", "\">t" }, // a double-quoted value
    .{ "<p title='", "'>t" }, // a single-quoted value
    .{ "<p title=", " id=a>t" }, // an unquoted value
    .{ "<p data-", "=v>" }, // an attribute name
    .{ "<di", "v class=a>" }, // a tag name
    .{ "</p", ">" }, // an end tag name
    .{ "<textarea>", "</textarea>" }, // RCDATA
    .{ "<style>", "</style>" }, // RAWTEXT
    .{ "<script>", "</script>" }, // script data
    .{ "<script><!--", "--></script>" }, // escaped script data
    .{ "<!--", "-->" }, // a comment
    .{ "<plaintext>", "" }, // PLAINTEXT
};

test "parse2: the bulk paths agree with the per-character path wherever a block boundary cuts a special character" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse2_tokenizer_bulk_test: block boundaries");
    const allocator = churn.allocator();
    var tally: Tally = .{};
    {
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(allocator);
        for (frames) |frame| for (specials) |special| for (0..66) |offset| {
            input.clearRetainingCapacity();
            try input.appendSlice(allocator, frame[0]);
            // Pad so that the special lands `offset` bytes into the run, wherever the frame's
            // own prefix leaves the block.
            try input.appendNTimes(allocator, 'a', offset);
            try input.appendSlice(allocator, special);
            try input.appendNTimes(allocator, 'b', 70 - offset);
            try input.appendSlice(allocator, frame[1]);
            try compare(allocator, input.items, &tally);
        };
    }
    try churn.deinit();
    std.log.info("parse2 tokenizer: {d} block-boundary inputs compared", .{tally.inputs});
    try expectClean(tally);
}

/// A random input from pieces that reach every state the bulk paths stand in for.
fn randomInput(random: std.Random, allocator: Allocator, input: *std.ArrayList(u8)) !void {
    const pieces = [_][]const u8{
        "<",               ">",                  "</",           "/>",              "<a",              "<DIV",      "<p ",         " class=",
        "=",               "\"",                 "'",            "x",               "Y",               "1",         " ",           "\t",
        "\n",              "\r",                 "\r\n",         "\x0c",            "\x00",            "\x01",      "\x7f",        "&",
        "&amp;",           "&amp",               "&#65;",        "&#x1F600;",       "&#0;",            "&notin;",   "&noti",       "&mdash;",
        ";",               "<!--",               "-->",          "<!DOCTYPE html>", "<?xml version?>", "<![CDATA[", "]]>",
        "é",
        "€",
        "😀",
        "\u{80}",          "\u{fdd0}",           "\xed\xa0\x80", "\xff",            "\xe2\x82",        "\x80",      "<textarea>",  "</textarea>",
        "<script>",        "</script>",          "<style>",      "</style>",        "<title>",         "</title>",  "<plaintext>", "<!--x",
        "<script><!--",    "<!-- -- -->",        "`",            "/",               "?>",              "<x-y z=1>", "hello world",
        "naïve café",
        "日本語",
        " data-id=\"42\"", " href='/a?b=1&c=2'", " hidden",      " a=1 a=2",        " B=Q",
    };
    const steps = random.intRangeAtMost(usize, 1, 24);
    for (0..steps) |_| {
        if (random.intRangeLessThan(u8, 0, 4) == 0) {
            // A whole tag with attributes, the tag fast path's own input.
            try input.print(allocator, "<{s}", .{([_][]const u8{ "div", "P", "a", "span", "li", "td", "table", "x-y", "svg", "textarea" })[random.intRangeLessThan(usize, 0, 10)]});
            for (0..random.intRangeAtMost(usize, 0, 5)) |_| {
                const names = [_][]const u8{ "class", "id", "href", "data-x", "TITLE", "a", "on-x", "x:y" };
                const values = [_][]const u8{ "=\"v\"", "='w x'", "=u", "", "=\"a&amp;b\"", "=\"line\nbreak\"", "=\"é😀\"", "= \"s\"", "=\"\"" };
                try input.print(allocator, "{s}{s}{s}", .{
                    ([_][]const u8{ " ", "  ", "\n", "\t" })[random.intRangeLessThan(usize, 0, 4)],
                    names[random.intRangeLessThan(usize, 0, names.len)],
                    values[random.intRangeLessThan(usize, 0, values.len)],
                });
            }
            try input.appendSlice(allocator, ([_][]const u8{ ">", "/>", " >", "" })[random.intRangeLessThan(usize, 0, 4)]);
        } else {
            try input.appendSlice(allocator, pieces[random.intRangeLessThan(usize, 0, pieces.len)]);
        }
    }
}

test "parse2: the bulk paths agree with the per-character path on 20,000 random inputs" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse2_tokenizer_bulk_test: random inputs");
    const allocator = churn.allocator();
    var tally: Tally = .{};
    {
        var prng = std.Random.DefaultPrng.init(0x5eed_0652);
        const random = prng.random();
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(allocator);
        for (0..20_000) |_| {
            input.clearRetainingCapacity();
            try randomInput(random, allocator, &input);
            try compare(allocator, input.items, &tally);
        }
    }
    try churn.deinit();
    try expectClean(tally);
}

test "parse2: a script-created parser's bulk paths agree with the per-character path at every write boundary" {
    var churn = @import("root").poisoning.ChurnAllocator.init("parse2_tokenizer_bulk_test: write boundaries");
    const allocator = churn.allocator();
    var tally: Tally = .{};
    {
        var prng = std.Random.DefaultPrng.init(0x5eed_0653);
        const random = prng.random();
        var input: std.ArrayList(u8) = .empty;
        defer input.deinit(allocator);
        const fixed = [_][]const u8{
            "<div class=\"post\" id=\"p1\"><h3><a href=\"/post/1\">engine parser</a></h3><p>text &mdash; more\nlines</p></div>",
            "<p title='a &notit; &amp; &#65;x'>naïve 日本 😀 &notin; z</p><textarea>a\r\nb</textarea><script>x<!--y--></script>",
            "<table> é\n<tr><td>1</td></tr></table><style>p{}</style><!-- c -->",
        };
        for (0..150) |round| {
            input.clearRetainingCapacity();
            if (round < fixed.len) try input.appendSlice(allocator, fixed[round]) else try randomInput(random, allocator, &input);
            // Every split of every input is quadratic: keep the random ones short.
            if (round >= fixed.len and input.items.len > 160) continue;
            for (0..input.items.len + 1) |split| {
                tally.inputs += 1;
                var reference = try recordSplit(allocator, input.items, split, false);
                defer reference.deinit();
                var streamed = try recordSplit(allocator, input.items, split, true);
                defer streamed.deinit();
                try expectSame(input.items, &reference, &streamed, "two writes", &tally);
            }
        }
    }
    try churn.deinit();
    try expectClean(tally);
}

/// The perf suite's parser.inner-html-large body (tests/perf/workloads/parser.html), with
/// the harness's generator: 400 posts.
fn postsMarkup(allocator: Allocator) ![]u8 {
    const words = [_][]const u8{ "engine", "platform", "parser", "document", "element", "stream", "promise", "render", "layout", "network", "cache", "worker" };
    var state: u32 = 7;
    const Rand = struct {
        fn next(s: *u32) f64 {
            s.* ^= s.* << 13;
            s.* ^= s.* >> 17;
            s.* ^= s.* << 5;
            return @as(f64, @floatFromInt(s.*)) / 4294967296.0;
        }
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (0..400) |i| {
        if (i != 0) try out.append(allocator, '\n');
        const counts = [_]usize{ 5, 40, 3, 20, 4, 4, 2 };
        var sentences: [counts.len]std.ArrayList(u8) = @splat(.empty);
        defer for (&sentences) |*s| s.deinit(allocator);
        for (counts, &sentences) |n, *s| for (0..n) |k| {
            if (k != 0) try s.append(allocator, ' ');
            try s.appendSlice(allocator, words[@intFromFloat(@floor(Rand.next(&state) * words.len))]);
        };
        try out.print(allocator, "<div class=\"post\" id=\"p{d}\"><h3><a href=\"/post/{d}\">{s}</a></h3><p>{s} <em>{s}</em> &mdash; {s}</p><ul><li>{s}</li><li>{s}</li></ul><table><tr><td>{d}</td><td>{s}</td></tr></table></div>", .{
            i, i, sentences[0].items, sentences[1].items, sentences[2].items, sentences[3].items, sentences[4].items, sentences[5].items, i, sentences[6].items,
        });
    }
    return out.toOwnedSlice(allocator);
}

test "parse2: the bulk paths engage on the perf rows' markup and on raw text, and the reference path never does" {
    const allocator = testing.allocator;
    const markup = try postsMarkup(allocator);
    defer allocator.free(markup);
    const raw = "<title>A title</title><textarea>some text\nhere</textarea><style>p { color: red }\n</style><script>let a = 1 < 2;\nconsole.log(a)</script>";
    const page = try std.mem.concat(allocator, u8, &.{ markup, raw });
    defer allocator.free(page);
    for ([_]bool{ true, false }) |fast_paths| {
        var recording: Recording = .{ .allocator = allocator };
        defer recording.deinit();
        var tokenizer = Tokenizer.init(allocator, page);
        defer tokenizer.deinit();
        tokenizer.fast_paths = fast_paths;
        _ = try drain(&tokenizer, &recording);
        const counts = tokenizer.fast_counts;
        if (fast_paths) {
            // 400 posts, 12 start tags and 12 end tags each (tbody is the tree builder's):
            // every one of them takes the tag fast path.
            if (counts.tags < 400 * 24) std.log.err("the tag fast path took {d} tags", .{counts.tags});
            try testing.expect(counts.tags >= 400 * 24);
            // Most bytes are text, and nearly all of it goes in runs: only a run's whitespace
            // first character and the character references are left to the state machine.
            if (counts.data_run_bytes * 2 < markup.len) std.log.err("data runs took {d} of {d} bytes", .{ counts.data_run_bytes, markup.len });
            try testing.expect(counts.data_run_bytes * 2 >= markup.len);
            try testing.expect(counts.attribute_value_bytes > 400 * 8);
            try testing.expect(counts.raw_run_bytes > 40);
        } else {
            try testing.expectEqual(@as(usize, 0), counts.tags + counts.data_run_bytes + counts.attribute_value_bytes + counts.raw_run_bytes);
        }
    }
}

test "parse2: invalid UTF-8 never enters a text run - the per-character path makes each bad byte U+FFFD" {
    const allocator = testing.allocator;
    const input = "abcdefgh\xffijklmnop\xe2\x82qrstuvwx\xc3yz\xed\xa0\x80end\xf0\x9f\x98";
    var recording: Recording = .{ .allocator = allocator };
    defer recording.deinit();
    var tokenizer = Tokenizer.init(allocator, input);
    defer tokenizer.deinit();
    var runs: usize = 0;
    while (try tokenizer.nextToken()) |token| {
        var owned = token;
        defer owned.deinit();
        if (owned == .text_run) runs += 1;
        try recording.take(&tokenizer, owned);
        if (owned == .eof) break;
    }
    try recording.flushText();
    try testing.expectEqualStrings("", recording.broken_runs.items);
    try testing.expect(runs > 0);
    // fmtString writes valid UTF-8 as it is (U+FFFD) and escapes the lone surrogate's bytes.
    try testing.expectEqualStrings(
        "text \"abcdefgh\u{FFFD}ijklmnop\u{FFFD}\u{FFFD}qrstuvwx\u{FFFD}yz\\xed\\xa0\\x80end\u{FFFD}\u{FFFD}\u{FFFD}\"\n",
        recording.tokens.items,
    );
}

/// The tokens of `input` with both settings of the bulk paths, which must agree; the
/// recording's token lines (and errors) for the caller to check.
fn expectTokens(input: []const u8, expected_tokens: []const u8) !void {
    for ([_]bool{ true, false }) |fast_paths| {
        var recording = try record(testing.allocator, input, fast_paths);
        defer recording.deinit();
        testing.expectEqualStrings(expected_tokens, recording.tokens.items) catch |err| {
            std.log.err("input \"{f}\" with fast_paths={}", .{ std.zig.fmtString(input), fast_paths });
            return err;
        };
    }
}

test "parse2: named character references - the longest match, legacy names without ';', and the attribute rule" {
    // "&notit;" is no name: the longest one it begins with is the legacy "not" (U+00AC),
    // then "it;" as text (missing-semicolon-after-character-reference).
    try expectTokens("x&notit;", "text \"x\u{AC}it;\"\nEND @1:9:8\n");
    // In an attribute value, a legacy match followed by an alphanumeric or "=" is not
    // consumed ("for historical reasons"); followed by anything else it is.
    try expectTokens("<p title=\"&notit;\" a='&ampx' b=\"&amp=\" c=\"&amp;\" d=\"&not \">", "<p title=\"&notit;\" a=\"&ampx\" b=\"&amp=\" c=\"&\" d=\"\u{AC} \"> @1:60:59\nEND @1:60:59\n");
    // "&amp;" and "&AMP;" are names; "&ampx" and "&AMP" are the legacy "amp" and "AMP".
    try expectTokens("a&amp;b&ampx&AMP;&AMP<i>", "text \"a&b&x&&\"\n<i> @1:25:24\nEND @1:25:24\n");
    // A name with ";" whose run is longer than any prefix name ("&mdash;"), and one that is
    // only a prefix of the run ("&notin;" is a name, "&notinx;" is not).
    try expectTokens("&mdash;&notin;&notinx;", "text \"\u{2014}\u{2209}\u{AC}inx;\"\nEND @1:23:22\n");
}

// =============================================================================
// The tree builder's per-character consumers of a run, with multi-byte UTF-8
// =============================================================================

fn serialize(out: *std.ArrayList(u8), allocator: Allocator, node: *const TreeNode, depth: usize) Allocator.Error!void {
    var child = node.first_child;
    while (child) |c| : (child = c.next_sibling) {
        try out.appendSlice(allocator, "| ");
        for (0..depth) |_| try out.appendSlice(allocator, "  ");
        switch (c.node_type) {
            .element => try out.print(allocator, "<{s}>\n", .{c.local_name orelse ""}),
            .text => try out.print(allocator, "\"{s}\"\n", .{c.text_content.toSlice()}),
            .comment => try out.print(allocator, "<!-- {s} -->\n", .{c.text_content.toSlice()}),
            else => try out.appendSlice(allocator, "?\n"),
        }
        try serialize(out, allocator, c, depth + 1);
    }
}

fn tree(allocator: Allocator, input: []const u8, fast_paths: bool) ![]u8 {
    var tokenizer = Tokenizer.init(allocator, input);
    defer tokenizer.deinit();
    tokenizer.fast_paths = fast_paths;
    var builder = try TreeBuilder.init(allocator, &tokenizer);
    defer builder.deinit();
    try builder.parse();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try serialize(&out, allocator, builder.document, 0);
    return out.toOwnedSlice(allocator);
}

fn expectTree(input: []const u8, expected: []const u8) !void {
    for ([_]bool{ true, false }) |fast_paths| {
        const actual = try tree(testing.allocator, input, fast_paths);
        defer testing.allocator.free(actual);
        testing.expectEqualStrings(expected, actual) catch |err| {
            std.log.err("input \"{f}\" with fast_paths={}", .{ std.zig.fmtString(input), fast_paths });
            return err;
        };
    }
}

test "parse2: in table text, a run's 2-, 3- and 4-byte characters are foster-parented whole" {
    try expectTree("<table>é€😀 x<tr><td>1</td></tr></table>",
        \\| <html>
        \\|   <head>
        \\|   <body>
        \\|     "é€😀 x"
        \\|     <table>
        \\|       <tbody>
        \\|         <tr>
        \\|           <td>
        \\|             "1"
        \\
    );
    // Whitespace alone stays in the table; the characters around it are the table's text.
    try expectTree(
        "<table> \n <tr><td>ü</td></tr></table>",
        "| <html>\n|   <head>\n|   <body>\n|     <table>\n|       \" \n \"\n|       <tbody>\n|         <tr>\n|           <td>\n|             \"ü\"\n",
    );
}

test "parse2: in body, a run's multi-byte characters are the text node's" {
    try expectTree("<p>naïve café 日本語 😀\nnext line</p>",
        \\| <html>
        \\|   <head>
        \\|   <body>
        \\|     <p>
        \\|       "naïve café 日本語 😀
        \\next line"
        \\
    );
}

test "parse2: in frameset, a run's whitespace is inserted and its other characters - multi-byte ones whole - are ignored" {
    // " é\n😀 x" in frameset: " ", "\n" and " " inserted; " ü\n" after it: " " and "\n".
    try expectTree(
        "<frameset> é\n😀 x<frame></frameset> ü\n",
        "| <html>\n|   <head>\n|   <frameset>\n|     \" \n \"\n|     <frame>\n|   \" \n\"\n",
    );
}

// =============================================================================
// The token's attributes: spans of one buffer (round 2)
// =============================================================================

/// An allocator that counts the allocations (and moving remaps) it passes on.
const Counting = struct {
    parent: Allocator,
    allocations: usize = 0,

    fn allocator(self: *Counting) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        self.allocations += 1;
        return self.parent.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(context));
        return self.parent.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        const moved = self.parent.rawRemap(memory, alignment, new_len, ret_addr);
        if (moved != null and moved.? != memory.ptr) self.allocations += 1;
        return moved;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *Counting = @ptrCast(@alignCast(context));
        self.parent.rawFree(memory, alignment, ret_addr);
    }
};

test "parse2: a tag's attributes are spans of one buffer the token reuses - 1,000 tags with long values allocate a handful of times" {
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(testing.allocator);
    for (0..1000) |i| try markup.print(testing.allocator, "<a href=\"/a/long/path/to/item/number/{d:0>6}\" title='a title long enough to leave a small string' data-x=y>t</a>", .{i});
    var counting: Counting = .{ .parent = testing.allocator };
    var tokenizer = Tokenizer.init(counting.allocator(), markup.items);
    defer tokenizer.deinit();
    var tags: usize = 0;
    while (try tokenizer.nextToken()) |token| {
        var owned = token;
        defer owned.deinit();
        if (owned == .start_tag) {
            tags += 1;
            const attributes = owned.start_tag.attributes.toSlice();
            try testing.expectEqual(@as(usize, 3), attributes.len);
            try testing.expectEqualStrings("href", attributes[0].getName());
            try testing.expect(std.mem.startsWith(u8, attributes[0].getValue(), "/a/long/path/to/item/number/"));
            try testing.expectEqualStrings("a title long enough to leave a small string", attributes[1].getValue());
            try testing.expectEqualStrings("y", attributes[2].getValue());
        }
        if (owned == .eof) break;
    }
    try testing.expectEqual(@as(usize, 1000), tags);
    // At round 1: a heap buffer for every long value of every tag (2,000 and more).
    if (counting.allocations > 16) std.log.err("tokenizing 1,000 tags made {d} allocations", .{counting.allocations});
    try testing.expect(counting.allocations <= 16);
}

test "parse2: duplicate attributes are dropped past the hashed check's start, and their bytes with them" {
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(testing.allocator);
    try markup.appendSlice(testing.allocator, "<p");
    for (0..40) |i| try markup.print(testing.allocator, " a{d}=v{d}", .{ i, i });
    // Duplicates of an early name, a name past the 16th, and the last one, each with a new value.
    try markup.appendSlice(testing.allocator, " a3=x a20=x a39=x a40=w a3=x>");
    var recording = try record(testing.allocator, markup.items, true);
    defer recording.deinit();
    var reference = try record(testing.allocator, markup.items, false);
    defer reference.deinit();
    try testing.expectEqualStrings(reference.tokens.items, recording.tokens.items);
    try testing.expect(std.mem.indexOf(u8, recording.tokens.items, " a40=\"w\"> dup") != null);
    try testing.expect(std.mem.indexOf(u8, recording.tokens.items, "=\"x\"") == null);
}
