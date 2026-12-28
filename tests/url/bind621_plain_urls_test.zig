//! Lane bind621 (GitHub #829): the parser's one-pass answer for what most pages write (src/url/parser/plain_url_parser.zig) beside the
//! state machine of the standard, which stays the parser of every other input.
//!
//! - over generated inputs, and over each input of WPT's url/resources/urltestdata.json, toascii.json and setters_tests.json, what the one
//!   pass answers is the states' record: the same text, with each component in the same place and of the same kind, against a base URL of
//!   either;
//! - what it answers and what it leaves to the states is said by example, so that neither part is empty;
//! - and a record that a setter changed is the one the states make of its text.
const std = @import("std");
const testing = std.testing;
const url = @import("url");
const encoding = @import("encoding");
const parser = url.parser.basic_url_parser;
const plain = parser.plain_url_parser;
const URLRecord = url.internal.url_record.URLRecord;
const A = testing.allocator;

fn byStates(input: []const u8, base: ?*const URLRecord) !URLRecord {
    return parser.parseByStates(A, input, base, null, null, encoding.getEncoding("utf-8").?);
}

/// Whether the one pass answers `input` against `base`; its answer is the states', or the test fails.
fn answers(input: []const u8, base: ?*const URLRecord) !bool {
    var one = try plain.parse(A, input, base, true) orelse return false;
    defer one.deinit();
    errdefer std.debug.print("input: '{s}'\nbase: {s}\none pass: {s}\n", .{ input, if (base) |b| b.text else "none", one.text });
    var other = byStates(input, base) catch |err| {
        std.debug.print("the states fail: {t}\n", .{err});
        return error.NotTheStates;
    };
    defer other.deinit();
    try testing.expectEqualStrings(other.text, one.text);
    try testing.expect(one.same(&other));
    // And what a getter says of each part.
    inline for (comptime std.enums.values(url.internal.url_record.Part)) |part| {
        if (other.get(part)) |text| try testing.expectEqualStrings(text, one.get(part).?) else try testing.expect(one.get(part) == null);
    }
    return true;
}

/// What it reads in one pass, and its URL.
const whole = [_][2][]const u8{
    .{ "https://example.test/a/b", "https://example.test/a/b" },
    .{ "https://example.test", "https://example.test/" },
    .{ "http://example.test:8080/a/?q=1#top", "http://example.test:8080/a/?q=1#top" },
    .{ "https://example.test:443/", "https://example.test/" },
    .{ "http://example.test:00080/", "http://example.test/" },
    .{ "ws://a.b/", "ws://a.b/" },
    .{ "wss://a.b:443?x", "wss://a.b/?x" },
    .{ "ftp://a.b:21#x", "ftp://a.b/#x" },
    .{ "https://localhost:/x", "https://localhost/x" },
    .{ "https://a..b./", "https://a..b./" },
    // An IPv4 address as the serializer writes one: a program on the machine itself, a development server above all.
    .{ "http://127.0.0.1:8000/a?b#c", "http://127.0.0.1:8000/a?b#c" },
    .{ "https://1.2.3.4", "https://1.2.3.4/" },
    .{ "http://0.10.255.200:80/x", "http://0.10.255.200/x" },
    .{ "https://a-b.test/a/./b/../c/..", "https://a-b.test/a/" },
    .{ "https://a.test/%2e/%2E%2e/.%2E/x", "https://a.test/x" },
    .{ "https://a.test/..", "https://a.test/" },
    .{ "https://a.test/a//b///", "https://a.test/a//b///" },
    .{ "https://a.test/%zz?%&%zz#%", "https://a.test/%zz?%&%zz#%" },
    .{ "https://a.test/?#", "https://a.test/?#" },
    .{ "https://a.test/a:b;c=d,e@f!$&()*+~|[]", "https://a.test/a:b;c=d,e@f!$&()*+~|[]" },
    // The space around it, and "\" for "/".
    .{ " \n\x00https://a.test/x \t", "https://a.test/x" },
    .{ "https://a.test\\x\\..\\y/z", "https://a.test/y/z" },
    // Percent-encoded, each component by its set; a segment that is taken out again leaves nothing.
    .{ "https://a.test/a b", "https://a.test/a%20b" },
    .{ "https://a.test/{^}/\u{e9}/\u{65e5}?a'b \"\u{e9}\"#`\u{1F600} x", "https://a.test/%7B%5E%7D/%C3%A9/%E6%97%A5?a%27b%20%22%C3%A9%22#%60%F0%9F%98%80%20x" },
    .{ "https://a.test/a b/../c/\x01\x7f", "https://a.test/c/%01%7F" },
    .{ "https://a.test?\u{e9}", "https://a.test/?%C3%A9" },
    // An opaque path.
    .{ "data:text/html,<p id=\"x\">a  b</p>?a'b#c", "data:text/html,<p id=\"x\">a  b</p>?a'b#c" },
    .{ "about:blank", "about:blank" },
    .{ "javascript:void(0)", "javascript:void(0)" },
    .{ "blob:https://a.test/7c0e", "blob:https://a.test/7c0e" },
    .{ "mailto:x@y.test", "mailto:x@y.test" },
    .{ "localhost:3000/x", "localhost:3000/x" },
    .{ "a+b-c.1:", "a+b-c.1:" },
    .{ "foo:?#", "foo:?#" },
};

/// Against "https://user:pw@example.test:8443/a/b/c?q=1#top".
const references = [_][2][]const u8{
    .{ "", "https://user:pw@example.test:8443/a/b/c?q=1" },
    .{ "#f", "https://user:pw@example.test:8443/a/b/c?q=1#f" },
    .{ "?", "https://user:pw@example.test:8443/a/b/c?" },
    .{ "?x#y", "https://user:pw@example.test:8443/a/b/c?x#y" },
    .{ "d", "https://user:pw@example.test:8443/a/b/d" },
    .{ "../x?y=z", "https://user:pw@example.test:8443/a/x?y=z" },
    .{ "../../../../x", "https://user:pw@example.test:8443/x" },
    .{ "..", "https://user:pw@example.test:8443/a/" },
    .{ ".", "https://user:pw@example.test:8443/a/b/" },
    .{ "./d/", "https://user:pw@example.test:8443/a/b/d/" },
    .{ "/d/e", "https://user:pw@example.test:8443/d/e" },
    .{ "/", "https://user:pw@example.test:8443/" },
    .{ "//other.test/x", "https://other.test/x" },
    .{ "//other.test:443", "https://other.test/" },
    .{ "http://other.test/x", "http://other.test/x" },
    .{ "Images/a b.png", "https://user:pw@example.test:8443/a/b/Images/a%20b.png" },
    .{ "\n", "https://user:pw@example.test:8443/a/b/c?q=1" },
    .{ " d ", "https://user:pw@example.test:8443/a/b/d" },
    .{ "\\d\\e", "https://user:pw@example.test:8443/d/e" },
    .{ "/\\other.test", "https://other.test/" },
    .{ "about:blank", "about:blank" },
};

/// What the states answer: more has to be known than what each byte is, or there is an error.
const left = [_][]const u8{
    "https://a.te\tst/",      "https://a.test/a\nb",      "https://a.test/?a\rb",   "HTTPS://a.test/",      "Data:,x",
    "https://A.test/",        "https:a.test/",            "https:/a.test/",         "https:///a.test/",     "https:\\\\a.test/",
    "https://",               "https://?x",               "https://user@a.test/",   "https://a.test:1:2/",  "https://1.2.3.4./",
    "https://1.2.3/",         "https://1.2.3.256/",       "https://1.2.3.04/",      "https://1.2.3.4.5/",   "https://1..3.4/",
    "https://0x7f.1/",        "https://a.1/",             "https://a.0x/",          "https://a.4x./",       "https://[::1]/",
    "https://xn--bcher-kva/", "https://a.xn--bcher-kva/", "https://b\u{fc}cher/",   "https://a%2eb/",       "https://a_b/",
    "https://a.test:65536/",  "https://a.test:x/",        "https://a.test:000080/", "file:///a",            "foo:/a",
    "foo://a",                "data:\u{e9}",              "data:a ?b",              "data:a #b",            "data:a?\"",
    "data:a#`",               "x",                        "",                       "//a.test/",            "/x",
    "?x",                     "#x",                       "https://a.test/\xff",    "https://a.test/?\xc3", "https://a.test/#\xed\xa0\x80",
};

test "what the one pass reads is the URL, and what it leaves is what has a byte to change" {
    for (whole) |of| {
        errdefer std.debug.print("of '{s}'\n", .{of[0]});
        try testing.expect(try answers(of[0], null));
        var record = try parser.parse(A, of[0], null);
        defer record.deinit();
        try testing.expectEqualStrings(of[1], record.text);
    }
    for (left) |input| {
        errdefer std.debug.print("of '{s}'\n", .{input});
        try testing.expect(!try answers(input, null));
    }
    var base = try parser.parse(A, "https://user:pw@example.test:8443/a/b/c?q=1#top", null);
    defer base.deinit();
    for (references) |of| {
        errdefer std.debug.print("of '{s}'\n", .{of[0]});
        try testing.expect(try answers(of[0], &base));
        var record = try parser.parse(A, of[0], &base);
        defer record.deinit();
        try testing.expectEqualStrings(of[1], record.text);
    }
    for ([_][]const u8{ "http:x", "https:x", "X:y", "a\nb", "//1/", "//a@b/", "///x", "//A/", "\\\\\\x", "foo:/x" }) |input| {
        errdefer std.debug.print("of '{s}'\n", .{input});
        try testing.expect(!try answers(input, &base));
    }
}

/// The base URLs of the comparisons. Each is given as the one pass makes it, where it does, and as the states do.
const bases = [_][]const u8{
    "https://example.test/a/b?c#d",
    "https://example.test",
    "http://user:pw@example.test:8080/a/b/c/",
    "http://127.0.0.1:81/x",
    "http://[2001:db8::1]/x/y?",
    "https://xn--bcher-kva.example/%C3%A9/x",
    "ws://a.b/../c",
    "ftp://a.b//c//",
    "file:///C:/x/y",
    "data:text/plain,x",
    "foo://host/a/b",
    "foo:/a/b",
    "mailto:x@y.z",
};

const Bases = struct {
    records: [2 * bases.len + 1]?URLRecord = @splat(null),

    fn make() !Bases {
        var made: Bases = .{};
        errdefer made.deinit();
        for (bases, 0..) |text, i| {
            made.records[2 * i] = try parser.parse(A, text, null);
            made.records[2 * i + 1] = try byStates(text, null);
        }
        return made;
    }

    fn deinit(self: *Bases) void {
        for (&self.records) |*record| if (record.*) |*one| one.deinit();
    }

    /// The `i`th, of which the last is none.
    fn at(self: *const Bases, i: usize) ?*const URLRecord {
        return if (self.records[i]) |*one| one else null;
    }
};

const Words = []const []const u8;
const beginnings: Words = &.{ "https://", "https://", "https://", "http://", "ws://", "wss://", "ftp://", "file://", "HTTPS://", "https:", "https:/", "https:///", "//", "//", "/", "./", "../", "", "", "", " https://", "foo://", "foo:", "data:", "javascript:", "Data:", "http:\\\\" };
const hosts: Words = &.{ "example.test", "a.b", "a", "a.b.", "a..b", "a-b.c-d", "-", ".", "..", "xn--a", "a.xn--bcher-kva", "xn--", "xn-a", "1.2.3.4", "127.0.0.1", "0.0.0.0", "1.2.3.256", "1.2.3.1000", "01.2.3.4", "1.2.3.4.", "1.2.3", "1.2.3.4.5", "1.2..4", "a.2.3.4", "1.2.3.0x4", "1", "1.", "a.1", "a.1.", "1.a", "0x1", "a.0x1", "A.b", "a%41", "[::1]", "[1:2::3]", "b\u{fc}cher", "a_b", "a b", "a@b", "a:b@c", "", "a.b\t" };
const ports: Words = &.{ "", "", "", "", ":", ":80", ":443", ":21", ":8080", ":0", ":00080", ":000080", ":65535", ":65536", ":99999", ":8a", ":8:8", ": 8" };
const segments: Words = &.{ "a", "b", "abc.html", "", ".", "..", "...", "%2e", "%2E%2e", ".%2e", "%2", "%", "%zz", "a b", "\u{e9}", "a:b", "C:", "C|", "a;b=c", "~!$&'()*+,", "{", "`", "^", "|", "\"", "<", "\\", "a\\b", "a\nb", "\x7f", "\x1f" };
const queries: Words = &.{ "", "", "", "?", "?a=b", "?a=b&c=d", "?a'b", "?a b", "?\u{e9}", "?a?b/c", "?%", "?{|}^`", "?<", "?a\\b", "?\x7f" };
const fragments: Words = &.{ "", "", "", "#", "#f", "#f#g", "#f`g", "#f g", "#\u{e9}", "#?/", "#%", "#{|}^\\'", "#\"" };

fn put(out: *std.ArrayList(u8), random: std.Random, words: Words) !void {
    try out.appendSlice(A, words[random.uintLessThan(usize, words.len)]);
}

test "over generated inputs and every kind of base URL the one pass answers as the states do" {
    var made = try Bases.make();
    defer made.deinit();
    var generator: std.Random.DefaultPrng = .init(621);
    const random = generator.random();
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(A);
    var answered: usize = 0;
    // Put together of what may stand at each place.
    for (0..6_000) |_| {
        input.clearRetainingCapacity();
        const beginning = beginnings[random.uintLessThan(usize, beginnings.len)];
        try input.appendSlice(A, beginning);
        if (std.mem.endsWith(u8, beginning, "//") or random.uintLessThan(u8, 8) == 0) {
            try put(&input, random, hosts);
            try put(&input, random, ports);
            if (random.uintLessThan(u8, 4) != 0) try input.append(A, '/');
        }
        // Mostly few, at times more than its list holds.
        const count = if (random.uintLessThan(u8, 40) == 0) 28 + random.uintLessThan(usize, 10) else random.uintLessThan(usize, 5);
        for (0..count) |i| {
            if (i != 0) try input.append(A, '/');
            // One word in three of all, the others of the first three: most inputs are to be plain.
            try put(&input, random, if (random.uintLessThan(u8, 3) == 0) segments else segments[0..3]);
        }
        try put(&input, random, queries);
        try put(&input, random, fragments);
        if (try answers(input.items, made.at(random.uintLessThan(usize, made.records.len)))) answered += 1;
    }
    // Any bytes of the ones that mean something, and a few that do not.
    const alphabet = "https://a.b/:/?#.%2ex1-@\\ \t|'\u{e9}[]";
    for (0..6_000) |_| {
        input.clearRetainingCapacity();
        if (random.boolean()) try input.appendSlice(A, "https://a");
        for (0..random.uintLessThan(usize, 12)) |_| try input.append(A, alphabet[random.uintLessThan(usize, alphabet.len)]);
        if (try answers(input.items, made.at(random.uintLessThan(usize, made.records.len)))) answered += 1;
    }
    // A comparison of nothing would pass too.
    try testing.expect(answered > 1_500);
}

/// Whether `part` of `of` is read off `given` in one pass. A Debug build has the states make each that is, and compares the two.
fn setAndCompare(of: *const URLRecord, comptime part: parser.SetPart, given: []const u8) !bool {
    if (part == .path and of.has_opaque_path) return false;
    var one: URLRecord = undefined;
    const is_plain = try plain.replaceInto(&one, of, part, given);
    if (is_plain) one.deinit();
    var record = try parser.parse(A, of.text, null);
    defer record.deinit();
    try parser.setPart(&record, part, given);
    // Its text is its URL.
    var again = try byStates(record.text, null);
    defer again.deinit();
    try testing.expect(record.same(&again));
    return is_plain;
}

test "over generated values and every kind of URL a part that is set is what the states make of it" {
    var made = try Bases.make();
    defer made.deinit();
    var generator: std.Random.DefaultPrng = .init(829);
    const random = generator.random();
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(A);
    var answered: usize = 0;
    for (0..9_000) |round| {
        input.clearRetainingCapacity();
        for (0..random.uintLessThan(usize, 5)) |i| {
            if (i != 0 or random.boolean()) try input.append(A, '/');
            try put(&input, random, if (random.uintLessThan(u8, 3) == 0) segments else segments[0..7]);
        }
        if (round % 4 == 0) try put(&input, random, queries);
        if (round % 5 == 0) try put(&input, random, fragments);
        const of = made.at(random.uintLessThan(usize, made.records.len)) orelse continue;
        errdefer std.debug.print("'{s}' of {s}\n", .{ input.items, of.text });
        inline for (comptime std.enums.values(parser.SetPart)) |part| answered += @intFromBool(try setAndCompare(of, part, input.items));
    }
    try testing.expect(answered > 3_000);
}

/// One of WPT's data files, null where the checkout has no web tests.
fn vectors(comptime name: []const u8) !?std.json.Parsed(std.json.Value) {
    const bytes = std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/url/resources/" ++ name, A, .limited(4 << 20)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer A.free(bytes);
    return try std.json.parseFromSlice(std.json.Value, A, bytes, .{ .allocate = .alloc_always });
}

test "over every input of WPT's urltestdata.json the one pass answers as the states do, which answer as the data says" {
    const data = try vectors("urltestdata.json") orelse return error.SkipZigTest;
    defer data.deinit();
    var tried: usize = 0;
    var answered: usize = 0;
    for (data.value.array.items) |entry| {
        if (entry != .object) continue;
        const input = entry.object.get("input").?.string;
        const base_text: ?[]const u8 = if (entry.object.get("base")) |base| if (base == .string) base.string else null else null;
        const fails = if (entry.object.get("failure")) |failure| failure.bool else false;
        tried += 1;
        errdefer std.debug.print("of '{s}' against '{s}'\n", .{ input, base_text orelse "none" });
        // The base URL in both forms.
        var records: [2]?URLRecord = .{ null, null };
        defer for (&records) |*record| if (record.*) |*one| one.deinit();
        if (base_text) |text| {
            records[0] = parser.parse(A, text, null) catch null;
            records[1] = byStates(text, null) catch null;
            try testing.expectEqual(records[0] == null, records[1] == null);
            if (records[0] == null) {
                try testing.expect(fails);
                continue;
            }
        }
        for (&records) |*record| {
            const base: ?*const URLRecord = if (record.*) |*one| one else null;
            const plainly = try answers(input, base);
            if (plainly) answered += 1;
            if (parser.parse(A, input, base)) |parsed| {
                var one = parsed;
                defer one.deinit();
                try testing.expect(!fails);
                try testing.expectEqualStrings(entry.object.get("href").?.string, one.text);
            } else |_| try testing.expect(fails and !plainly);
        }
    }
    try testing.expect(tried > 800 and answered > 100);
}

test "over every host of WPT's toascii.json the one pass answers as the states do" {
    const data = try vectors("toascii.json") orelse return error.SkipZigTest;
    defer data.deinit();
    var base = try parser.parse(A, "https://x/x", null);
    defer base.deinit();
    var tried: usize = 0;
    for (data.value.array.items) |entry| {
        if (entry != .object) continue;
        const input = entry.object.get("input").?.string;
        tried += 1;
        errdefer std.debug.print("of '{s}'\n", .{input});
        for ([_][]const u8{ "https://", "//" }) |beginning| {
            const text = try std.mem.concat(A, u8, &.{ beginning, input, "/x" });
            defer A.free(text);
            const plainly = try answers(text, &base);
            const output = entry.object.get("output").?;
            if (parser.parse(A, text, &base)) |parsed| {
                var one = parsed;
                defer one.deinit();
                try testing.expectEqualStrings(output.string, one.get(.host).?);
            } else |_| try testing.expect(output == .null and !plainly);
        }
    }
    try testing.expect(tried > 50);
}

/// The steps of a URL object's setter (URL 6.1) on its URL.
fn set(record: *URLRecord, name: []const u8, value: []const u8) !void {
    const Setter = enum { protocol, username, password, host, hostname, port, pathname, search, hash };
    const setter = std.meta.stringToEnum(Setter, name) orelse return error.NoSuchSetter;
    const input = value;
    switch (setter) {
        .protocol => {},
        .username, .password => {
            if (record.cannotHaveUsernamePasswordPort()) return;
            const encoded = try url.percent_encoding.utf8PercentEncode(A, value, .userinfo);
            defer A.free(encoded);
            return if (setter == .username) record.setUsername(encoded) else record.setPassword(encoded);
        },
        .host, .hostname => if (record.hasOpaquePath()) return,
        .port => {
            if (record.cannotHaveUsernamePasswordPort()) return;
            if (value.len == 0) return record.setPort(null);
        },
        .pathname => {
            if (record.hasOpaquePath()) return;
            return parser.setPart(record, .path, value);
        },
        .search => {
            if (value.len == 0) return record.setQuery(null);
            return parser.setPart(record, .query, value[@intFromBool(value[0] == '?')..]);
        },
        .hash => {
            if (value.len == 0) return record.setFragment(null);
            return parser.setPart(record, .fragment, value[@intFromBool(value[0] == '#')..]);
        },
    }
    const text = if (setter == .protocol) try std.mem.concat(A, u8, &.{ value, ":" }) else try A.dupe(u8, input);
    defer A.free(text);
    _ = parser.parseWithStateOverride(A, text, null, switch (setter) {
        .protocol => .scheme_start,
        .host => .host,
        .hostname => .hostname,
        .port => .port,
        .username, .password, .pathname, .search, .hash => unreachable,
    }, record) catch |err| if (err == error.OutOfMemory) return err;
}

test "over every change of WPT's setters_tests.json a record is what the states make of its text" {
    const data = try vectors("setters_tests.json") orelse return error.SkipZigTest;
    defer data.deinit();
    var tried: usize = 0;
    for (data.value.object.keys(), data.value.object.values()) |name, entries| {
        // The href setter is the parser.
        if (std.mem.eql(u8, name, "comment") or std.mem.eql(u8, name, "href")) continue;
        for (entries.array.items) |entry| {
            const href = entry.object.get("href").?.string;
            const value = entry.object.get("new_value").?.string;
            tried += 1;
            errdefer std.debug.print("{s} of '{s}' set to '{s}'\n", .{ name, href, value });
            var record = try parser.parse(A, href, null);
            defer record.deinit();
            // As inputs too: each alone, and the value against the URL.
            _ = try answers(href, null);
            _ = try answers(value, &record);
            try set(&record, name, value);
            const expected = entry.object.get("expected").?.object;
            inline for (comptime std.enums.values(url.internal.url_record.Part)) |part| {
                if (expected.get(@tagName(part))) |want| try testing.expectEqualStrings(want.string, record.get(part).?);
            }
            var again = try byStates(record.text, null);
            defer again.deinit();
            try testing.expectEqualStrings(again.text, record.text);
            try testing.expect(record.same(&again));
        }
    }
    try testing.expect(tried > 200);
}

fn parseOnce(allocator: std.mem.Allocator, base: *const URLRecord) !void {
    var record = (try plain.parse(allocator, "../x/y z?z#f", base, true)).?;
    record.deinit();
}

test "the one pass gives nothing where memory fails" {
    var base = try parser.parse(A, "https://example.test/a/b", null);
    defer base.deinit();
    try testing.checkAllAllocationFailures(A, parseOnce, .{&base});
}

test "a query of another encoding is the states' to encode, but for one that is ASCII" {
    const old = encoding.getEncoding("windows-1252").?;
    try testing.expect(try plain.parse(A, "https://a.test/?\u{e9}", null, false) == null);
    for ([_][2][]const u8{ .{ "https://a.test/?\u{e9}", "https://a.test/?%E9" }, .{ "https://a.test/\u{e9}?a b", "https://a.test/%C3%A9?a%20b" }, .{ "wss://a.test/?\u{e9}", "wss://a.test/?%C3%A9" } }) |of| {
        var record = try parser.parseWithEncoding(A, of[0], null, old);
        defer record.deinit();
        try testing.expectEqualStrings(of[1], record.text);
    }
}

/// Each encoding a document can have, by its name (Encoding 4.2).
const encodings = [_][]const u8{
    "utf-8",        "ibm866",       "iso-8859-2",   "iso-8859-3",   "iso-8859-4",     "iso-8859-5",   "iso-8859-6",   "iso-8859-7",
    "iso-8859-8",   "iso-8859-8-i", "iso-8859-10",  "iso-8859-13",  "iso-8859-14",    "iso-8859-15",  "iso-8859-16",  "koi8-r",
    "koi8-u",       "macintosh",    "windows-874",  "windows-1250", "windows-1251",   "windows-1252", "windows-1253", "windows-1254",
    "windows-1255", "windows-1256", "windows-1257", "windows-1258", "x-mac-cyrillic", "gbk",          "gb18030",      "big5",
    "euc-jp",       "iso-2022-jp",  "shift_jis",    "euc-kr",       "replacement",    "utf-16be",     "utf-16le",     "x-user-defined",
};

test "whatever a document's encoding is, a query of each ASCII byte is what the states make of it" {
    var answered: usize = 0;
    for (encodings) |name| {
        const of = encoding.getEncoding(name).?;
        const utf8 = encoding.getOutputEncoding(of) == encoding.getEncoding("utf-8").?;
        for (0..0x80) |byte| {
            errdefer std.debug.print("{s}, {x}\n", .{ name, byte });
            var input = "https://a.test/?x.y".*;
            input[input.len - 2] = @intCast(byte);
            var other = try parser.parseByStates(A, &input, null, null, null, of);
            defer other.deinit();
            var one = try plain.parse(A, &input, null, utf8) orelse continue;
            defer one.deinit();
            answered += 1;
            try testing.expectEqualStrings(other.text, one.text);
            try testing.expect(one.same(&other));
        }
    }
    try testing.expect(answered > 100 * encodings.len);
    // ISO-2022-JP's encoder refuses the three bytes that shift it (Encoding 12.2.2), and what is refused is a reference to U+FFFD.
    for ([_]u8{ 0x0e, 0x0f, 0x1b }) |byte| {
        var input = "https://a.test/?.A".*;
        input[input.len - 2] = byte;
        var record = try parser.parseWithEncoding(A, &input, null, encoding.getEncoding("iso-2022-jp").?);
        defer record.deinit();
        try testing.expectEqualStrings("https://a.test/?%26%2365533%3BA", record.text);
    }
}

test "a space at the end of an opaque path is encoded, whatever else the URL has" {
    for ([_][2][]const u8{ .{ "data:a  ?b", "data:a %20?b" }, .{ "data:\u{e9}  ?b", "data:%C3%A9 %20?b" }, .{ "data:\u{e9} #b", "data:%C3%A9%20#b" }, .{ "data:\u{e9} b ", "data:%C3%A9 b" } }) |of| {
        errdefer std.debug.print("of '{s}'\n", .{of[0]});
        var record = try parser.parse(A, of[0], null);
        defer record.deinit();
        try testing.expectEqualStrings(of[1], record.text);
    }
}

test "a long data: URL is passed whole, wherever a byte stands that ends the run" {
    var text: [100]u8 = undefined;
    for (17..text.len) |length| for ([_]u8{ '?', '#', '~', ' ', '\n', 0x7f, 0xc3 }) |byte| {
        @memset(&text, 'a');
        text[0..5].* = "data:".*;
        text[length - 1] = byte;
        errdefer std.debug.print("{x} at {d}\n", .{ byte, length - 1 });
        // At the end a line end is dropped as a space is.
        try testing.expectEqual(byte < 0x7f, try answers(text[0..length], null));
        try testing.expectEqual(byte < 0x7f and byte != '\n', try answers(text[0 .. length + 1], null));
    };
}

fn never(comptime _: url.internal.url_record.Place, _: u8) bool {
    return false;
}

test "a URL longer than its places can say is not made, and no memory is asked for it" {
    // Its length alone is looked at.
    const long = @as([*]const u8, "a")[0..std.math.maxInt(u32)];
    var none = testing.FailingAllocator.init(A, .{ .fail_index = 0 });
    try testing.expectError(error.OutOfMemory, URLRecord.make(none.allocator(), .{ .scheme = "data", .path = .{ .opaque_path = long } }));
    var record: URLRecord = undefined;
    try testing.expectError(error.OutOfMemory, record.join(.{ .allocator = none.allocator() }, .{ .authority = .{ .scheme = "https", .domain = "a.test", .port = null } }, .{ .before = "", .query = long }, never));
    try testing.expectError(error.OutOfMemory, record.copy(.{ .allocator = none.allocator() }, .{
        .head = "https://a.test/",
        .tail = long,
        .at = undefined,
        .host = null,
        .port = null,
        .has_opaque_path = true,
        .has_query = false,
        .has_fragment = false,
    }));
    try testing.expect(!none.has_induced_failure);
}
