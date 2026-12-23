//! URL references whose result can be read off their text (lane bind621, GitHub #621).
//!
//! `a.href`, `img.src` and every other attribute that reflects a URL is its content attribute's value parsed against the
//! document's base URL and serialized (HTML 2.6.1). The parse makes a record - a scheme, a host, a list of path segments - and
//! the serialization a string of it again: 10,000 instructions and thirty allocations for a read that copies a string in the
//! browsers (Chrome 160: 1,200 to 1,900). What pages write needs none of it. An absolute URL in the form the serializer gives,
//! `https://example.com/a/b?c=1#d`, is its own result, and a reference that is a path, a query or a fragment, `/a/b?c`, is a
//! first part of the base with the reference behind it.
//!
//! `resolve` says which parts make the result of a reference that has nothing to lowercase, encode, decode or take out. Any
//! other is null, and the parser's: it knows no rule of its own for one. A Debug build compares each answer with the parser's
//! (dom.reflection), and the test below does it for references put together at random from the characters that matter.
//!
//! WebKit's parser does the same inside: until it meets the first character that the URL has otherwise than the input
//! (`URLParser::syntaxViolation`, m_didSeeSyntaxViolation), it writes nothing, and the URL's string is the input's own
//! (Source/WTF/wtf/URLParser.cpp).
const std = @import("std");

/// A text in two parts, one behind the other.
pub const JoinedText = struct {
    first: []const u8 = "",
    second: []const u8 = "",

    pub inline fn len(self: JoinedText) usize {
        return self.first.len + self.second.len;
    }

    /// The text in `buffer`, which is as long as the text or longer.
    pub fn copy(self: JoinedText, buffer: []u8) []const u8 {
        @memcpy(buffer[0..self.first.len], self.first);
        @memcpy(buffer[self.first.len..][0..self.second.len], self.second);
        return buffer[0..self.len()];
    }
};

/// `reference` parsed against `base`, serialized: of parts of the two, for a reference that is written as its result is. `base`
/// is a URL as the serializer writes it. Null for every other.
pub fn resolve(base: []const u8, reference: []const u8) ?JoinedText {
    if (authorityOf(reference)) |start| return absolute(reference, start, reference);
    // No text, and a fragment alone, leave the base what it is up to its own fragment, whatever kind of URL it is: "no scheme state", the
    // relative state and the file state. But no text is a failure against an opaque path.
    if (reference.len == 0 or reference[0] == '#') {
        const colon = std.mem.indexOfScalar(u8, base, ':') orelse return null;
        if (reference.len == 0 and !std.mem.startsWith(u8, base[colon + 1 ..], "/")) return null;
        const kept = base[0 .. std.mem.indexOfScalar(u8, base, '#') orelse base.len];
        return if (reference.len == 0 or tailIsPlain(reference, .fragment)) .{ .first = kept, .second = reference } else null;
    }
    // Only a URL with a host and a list of segments has a reference that is a part of one; `file:` has rules of its own.
    const parts = partsOf(base) orelse return null;
    switch (reference[0]) {
        '?' => return if (tailIsPlain(reference, .query)) .{ .first = base[0..parts.query], .second = reference } else null,
        '/' => {
            // `//host/path`: the base's scheme with it.
            if (reference.len > 1 and reference[1] == '/') {
                const whole = absolute(reference, 2, base) orelse return null;
                return if (whole.second.len != 0) null else .{ .first = base[0 .. parts.scheme + 1], .second = reference };
            }
            return if (tailIsPlain(reference, .path)) .{ .first = base[0..parts.path], .second = reference } else null;
        },
        else => {
            // A path from the base's directory: from the one above it for each `../` it begins with, and `./` stays there. The root has none
            // above it.
            var directory = std.mem.lastIndexOfScalar(u8, base[0..parts.query], '/').?;
            var path = reference;
            while (path.len >= 2 and path[0] == '.') {
                if (path[1] == '/') {
                    path = path[2..];
                } else if (path.len >= 3 and path[1] == '.' and path[2] == '/') {
                    path = path[3..];
                    if (directory > parts.path) directory = std.mem.lastIndexOfScalar(u8, base[0..directory], '/').?;
                } else break;
            }
            const first = base[0 .. directory + 1];
            // The directory itself, with a query or a fragment behind it or none.
            if (path.len == 0) return .{ .first = first };
            if (path[0] == '?' or path[0] == '#') return if (tailIsPlain(path, if (path[0] == '?') .query else .fragment)) .{ .first = first, .second = path } else null;
            // One with a colon can have a scheme.
            const first_segment = std.mem.indexOfAny(u8, path, ":/?#") orelse path.len;
            if (first_segment == 0 or isDotted(path, 0) or first_segment < path.len and path[first_segment] == ':') return null;
            return if (tailIsPlain(path, .path)) .{ .first = first, .second = path } else null;
        },
    }
}

/// Where the authority of an `https://` or `http://` URL starts.
inline fn authorityOf(text: []const u8) ?usize {
    if (std.mem.startsWith(u8, text, "https://")) return "https://".len;
    if (std.mem.startsWith(u8, text, "http://")) return "http://".len;
    return null;
}

/// Offsets into a serialized `https:` or `http:` URL: of the scheme's colon, and of where its path, its query and its fragment
/// begin, each the next one's where there is none.
const Parts = struct { scheme: usize, path: usize, query: usize, fragment: usize };

inline fn partsOf(base: []const u8) ?Parts {
    const authority = authorityOf(base) orelse return null;
    // The serializer writes a path for each of these.
    const path = std.mem.indexOfScalarPos(u8, base, authority, '/') orelse return null;
    const fragment = std.mem.indexOfScalarPos(u8, base, path, '#') orelse base.len;
    const query = std.mem.indexOfScalarPos(u8, base[0..fragment], path, '?') orelse fragment;
    return .{ .scheme = authority - "://".len, .path = path, .query = query, .fragment = fragment };
}

/// `text`, whose authority starts at `start`, when the serializer writes the same: with the scheme `scheme_of` starts with.
/// One with no path has the serializer's behind it.
fn absolute(text: []const u8, start: usize, scheme_of: []const u8) ?JoinedText {
    const host_end = hostEnd(text, start) orelse return null;
    var end = host_end;
    if (end < text.len and text[end] == ':') {
        const digits = end + 1;
        end = digits;
        var port: u32 = 0;
        while (end < text.len and std.ascii.isDigit(text[end])) : (end += 1) {
            port = port * 10 + (text[end] - '0');
            if (port > std.math.maxInt(u16)) return null;
        }
        // None, one written with a zero before it, and the scheme's own go away.
        if (end == digits or text[digits] == '0' or port == @as(u32, if (std.mem.startsWith(u8, scheme_of, "https:")) 443 else 80)) return null;
    }
    if (end == text.len) return .{ .first = text, .second = "/" };
    return if (text[end] == '/' and tailIsPlain(text[end..], .path)) .{ .first = text } else null;
}

/// Where the host that starts at `start` ends: a domain of lowercase letters, digits, hyphens and single dots, that is no
/// IPv4 address (one whose last label starts with a digit can be) and has no label the domain processing decodes.
fn hostEnd(text: []const u8, start: usize) ?usize {
    var label = start;
    var at = start;
    while (at < text.len) : (at += 1) {
        const c = text[at];
        if (c == '.') {
            if (at == label or isEncodedLabel(text[label..at])) return null;
            label = at + 1;
        } else if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-')) break;
    }
    if (at == label or std.ascii.isDigit(text[label]) or isEncodedLabel(text[label..at])) return null;
    return at;
}

inline fn isEncodedLabel(label: []const u8) bool {
    return std.mem.startsWith(u8, label, "xn--");
}

const Part = enum(u8) { path = 1, query = 2, fragment = 4 };

/// Which parts have a character as it is, in the parser and in the serializer: the letters, the digits and the marks no
/// percent-encode set has (URL 1.3), but for a backslash, which is a slash. A percent sign stays what it is.
const plain = blk: {
    var table: [256]u8 = @splat(0);
    const every = @backingInt(Part.path) | @backingInt(Part.query) | @backingInt(Part.fragment);
    for (0..256) |c| {
        if (std.ascii.isAlphanumeric(c)) table[c] = every;
    }
    for ("-._~!$&()*+,;=:@/%") |c| table[c] = every;
    for ("?[]") |c| table[c] = @backingInt(Part.query) | @backingInt(Part.fragment);
    // The special-query percent-encode set has it.
    table['\''] = @backingInt(Part.path) | @backingInt(Part.fragment);
    break :blk table;
};

inline fn isPlain(c: u8, part: Part) bool {
    return plain[c] & @backingInt(part) != 0;
}

/// Whether `text` - from its start a path, or the query or the fragment its first character begins - is written as the
/// serializer writes it, to its end.
fn tailIsPlain(text: []const u8, starts_with: Part) bool {
    var at: usize = 0;
    if (starts_with == .path) {
        while (at < text.len and isPlain(text[at], .path)) : (at += 1) if (text[at] == '/' and isDotted(text, at + 1)) return false;
        if (at == text.len) return true;
    }
    if (text[at] == '?') {
        at += 1;
        while (at < text.len and isPlain(text[at], .query)) at += 1;
        if (at == text.len) return true;
    }
    if (text[at] != '#') return false;
    at += 1;
    while (at < text.len and isPlain(text[at], .fragment)) at += 1;
    return at == text.len;
}

/// Whether the segment at `at` begins as a dot segment can: `.`, `..`, and with `%2e` for a dot.
inline fn isDotted(text: []const u8, at: usize) bool {
    if (at >= text.len) return false;
    return text[at] == '.' or text[at] == '%' and at + 1 < text.len and text[at + 1] == '2';
}

const testing = std.testing;

fn expectResolved(expected: ?[]const u8, base: []const u8, reference: []const u8) !void {
    errdefer std.debug.print("reference '{s}' on '{s}'\n", .{ reference, base });
    const resolved = resolve(base, reference);
    if (expected == null) return testing.expect(resolved == null);
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(expected.?, (resolved orelse return error.NotResolved).copy(&buffer));
}

test "a reference written as its result is, is read off its text and the base's" {
    const base = "https://example.com:8080/a/b.html?q=1#top";
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "https://example.org/", "https://example.org/" },
        .{ "https://example.org", "https://example.org/" },
        .{ "http://a-b.example.org:81/x/y.z?c[]=1&d=%20#e?f", "http://a-b.example.org:81/x/y.z?c[]=1&d=%20#e?f" },
        .{ "http://localhost:3000/x", "http://localhost:3000/x" },
        .{ "//cdn.example.org/x.js", "https://cdn.example.org/x.js" },
        .{ "", "https://example.com:8080/a/b.html?q=1" },
        .{ "#end", "https://example.com:8080/a/b.html?q=1#end" },
        .{ "#", "https://example.com:8080/a/b.html?q=1#" },
        .{ "?r=2#x", "https://example.com:8080/a/b.html?r=2#x" },
        .{ "/", "https://example.com:8080/" },
        .{ "/c/d?e'", "" },
        .{ "/c/d'e?f", "https://example.com:8080/c/d'e?f" },
        .{ "c.html", "https://example.com:8080/a/c.html" },
        .{ "./c/d.html#x", "https://example.com:8080/a/c/d.html#x" },
        .{ "c/d:e", "https://example.com:8080/a/c/d:e" },
    };
    for (cases) |case| try expectResolved(if (case[1].len == 0 and case[0].len != 0) null else case[1], base, case[0]);
    try expectResolved("http://user:pass@h.test/x", "http://user:pass@h.test/a", "/x");
}

test "a reference that goes up is a first part of the base's directories and the rest" {
    const cases = [_][3][]const u8{
        .{ "https://example.com:8080/a/b/c.html?q=/1#/top", "../x.js", "https://example.com:8080/a/x.js" },
        .{ "https://example.com:8080/a/b/c.html?q=/1#/top", "../../x/y?z=../w#../v", "https://example.com:8080/x/y?z=../w#../v" },
        .{ "https://example.com:8080/a/b/c.html?q=/1#/top", "../", "https://example.com:8080/a/" },
        .{ "https://example.com:8080/a/b/c.html?q=/1#/top", "./../x", "https://example.com:8080/a/x" },
        .{ "https://example.com:8080/a/b/c.html?q=/1#/top", "./", "https://example.com:8080/a/b/" },
        .{ "https://example.com:8080/a/b/c.html?q=/1#/top", "./?r", "https://example.com:8080/a/b/?r" },
        // The root has no parent.
        .{ "https://example.com/a", "../../../x", "https://example.com/x" },
        .{ "https://example.com/", "../", "https://example.com/" },
        // An empty segment is one.
        .{ "http://h.test/a//b", "../x", "http://h.test/a/x" },
        .{ "http://h.test//b", "../../x", "http://h.test/x" },
    };
    for (cases) |case| try expectResolved(case[2], case[0], case[1]);
    for ([_][]const u8{ "..", "../..", "../.", ".", "../.x", "../%2e%2e/x", "%2e%2e/x", "..//x", "../a:b", "../x/../y", "..\\x", "../x y" }) |reference| try expectResolved(null, "https://example.com/a/b", reference);
}

test "no text and a fragment leave a base of any kind what it is" {
    for ([_][3][]const u8{
        .{ "file:///home/a/page.html?q#top", "", "file:///home/a/page.html?q" }, .{ "file:///home/a/page.html", "#end", "file:///home/a/page.html#end" },
        .{ "foo:/a/b", "", "foo:/a/b" },                                         .{ "about:blank", "#end", "about:blank#end" },
        .{ "data:text/html,a?b#c", "#d", "data:text/html,a?b#d" },
    }) |case| {
        errdefer std.debug.print("{s} of {s}\n", .{ case[1], case[0] });
        const made = resolve(case[0], case[1]) orelse return error.TestUnexpectedResult;
        var buffer: [128]u8 = undefined;
        try std.testing.expectEqualStrings(case[2], made.copy(&buffer));
    }
    // Against an opaque path no text is a failure, which the parser says.
    try std.testing.expectEqual(null, resolve("about:blank", ""));
    try std.testing.expectEqual(null, resolve("data:", ""));
}

test "any other reference is the parser's" {
    const base = "https://example.com/a/b.html";
    for ([_][]const u8{
        // A host, a port or a scheme the URL has otherwise.
        "https://Example.org/",  "HTTPS://example.org/",    "https://example.org:443/", "http://example.org:80/", "https://example.org:0443/",
        "https://example.org:/", "https://1.2.3.4/",        "https://example.0x7f/",    "https://[::1]/",         "https://xn--mnchen-3ya.de/",
        "https://a.xn--p1ai/",   "https://user@h.test/",    "https://h.test:99999/",    "https://h..test/",       "https://.test/",
        "https://h.test./",      "https://h.test?x",        "https://h.test#x",         "https:/h.test/",         "https:x",
        "https://h.test\\x",
        // A path, a query or a fragment it has otherwise.
            "/a b",                    "/a\"b",                    "/a/../b",                "/./b",
        "/.b",                   "/%2e/b",                  "/a/%2E%2e",                ".",                      "/a\\b",
        "\\a",                   "/\\h.test/",              " /a",                      "/a\n",                   "/a\tb",
        "?a b",                  "?a'b",                    "#a b",                     "#a`b",                   "/caf\u{e9}",
        "?\u{e9}",               "/a|b",                    "/a^b",                     "/{a}",
        // Another scheme, or what can be one.
                          "mailto:a@b.test",
        "javascript:void(0)",    "data:,x",                 "a:b",                      "ftp://h.test/",          "blob:https://h.test/x",
        "//cdn.example.org",     "//cdn.example.org:443/x",
    }) |reference| try expectResolved(null, base, reference);
    // A base with no list of segments, and one whose references have rules of their own: any but no text and a fragment (above).
    for ([_][]const u8{ "about:blank", "data:text/html,x", "file:///home/x/a.html", "blob:https://h.test/x" }) |other| {
        for ([_][]const u8{ "?x", "/x", "x", "//h.test/x" }) |reference| try expectResolved(null, other, reference);
        try expectResolved("https://h.test/x", other, "https://h.test/x");
    }
}

test "what is read off the text is what the URL parser and the serializer make" {
    const parseAndSerialize = @import("encoding_parse.zig").encodingParseAndSerializeUtf8;
    const pieces = [_][]const u8{
        "https://", "http://", "//",  "/", "h.test", "a-1.b.test", ":8080", ":443", ":80", ":0", "a",  "b.c", "?", "#", ".", "..", "%2e", "%20", "%", ":",  "@",
        "xn--a",    "1",       "0x1", "-", "--",     "_",          "~",     "[",    "]",   "'",  "\"", "&",   "=", "+", "|", "^",  "`",   "{",   " ", "\\", "A",
        "\u{e9}",   "\t",
        "é",
        "*",        "(",       ",",   ";", "!",      "$",
    };
    const bases = [_][]const u8{ "https://example.com/a/b.html?q#f", "http://u:p@example.com:81/", "http://h.test/a//b/", "about:blank", "file:///c:/a/b" };
    var random = std.Random.DefaultPrng.init(0x6210);
    var buffer: [512]u8 = undefined;
    var resolved_count: usize = 0;
    for (0..60_000) |_| {
        var len: usize = 0;
        for (0..random.random().uintLessThan(usize, 9)) |_| {
            const piece = pieces[random.random().uintLessThan(usize, pieces.len)];
            @memcpy(buffer[len..][0..piece.len], piece);
            len += piece.len;
        }
        const reference = buffer[0..len];
        const base = bases[random.random().uintLessThan(usize, bases.len)];
        const resolved = resolve(base, reference) orelse continue;
        resolved_count += 1;
        var joined: [1024]u8 = undefined;
        errdefer std.debug.print("reference '{s}' on '{s}'\n", .{ reference, base });
        const parsed = try parseAndSerialize(testing.allocator, reference, base);
        defer testing.allocator.free(parsed);
        try testing.expectEqualStrings(parsed, resolved.copy(&joined));
    }
    // Enough of them are references `resolve` knows.
    try testing.expect(resolved_count > 5_000);
}
