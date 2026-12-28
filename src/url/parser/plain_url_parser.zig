//! The basic URL parser's answer for what most pages write: an http(s), ws(s) or ftp URL or a reference to one, and a data:, blob:,
//! about: or javascript: URL, or another whose path is opaque. It is read in one pass, by a table of what may stand where, and what comes of
//! it is made of stretches of the input and of the base URL.
//!
//! The state machine (basic_url_parser.zig) reads every input a byte at a time through the states of the standard, puts each component
//! together in a list of its own, looks at the host as an encoded domain, and copies the components of the base URL one by one: 21,000
//! instructions for 'https://example.test/a/b' and '../x?y=z' against it, where Chrome 160 makes the whole URL object of the two in
//! 5,400 (lane bind621, GitHub #829).
//!
//! Most of what it reads is written as the serializer writes it. The URL is then its input, or the beginning of its base URL and an end of its
//! input, to the byte: two texts are copied, and nothing is put together (`Reading.written`). A base URL given as such a text is read where it
//! stands, and nothing of it is copied (`Borrowed`); whether a text is a URL asks for no memory (`isUrl`); and who wants the text of a URL alone
//! has that made and no record (`textOf`). WebKit's URLParser copies nothing while nothing has to be changed (URLParser::syntaxViolation), and
//! Blink's and Gecko's put each URL together in a buffer.
//!
//! Nothing is kept when it gives up: it has looked at the input alone. It gives up, and the state machine answers, where more has to be
//! known than what each byte is:
//!
//! - a tab or a line end within, which the parser takes out;
//! - a scheme with a capital, a special one without its "//", another one whose path is a list ("foo:/bar"), and a "file" URL, whose drive
//!   letters have steps of their own;
//! - credentials;
//! - a host with a byte that is not a lower-case letter, a digit, "-" or "."; one with a label that begins with "xn--"; one whose last
//!   label begins with a digit, for it may be an IPv4 address, unless it is one as the serializer writes it, "127.0.0.1"; an empty one;
//! - a port of more than five digits or of a number above 65,535;
//! - more segments than fit its list;
//! - text that is not UTF-8, and a query on a page of another encoding that has more than ASCII, or a byte that shifts ISO-2022-JP;
//! - in a URL with an opaque path, a byte that would be encoded.
//!
//! For the rest it does what the states do: it drops the space around the input and a scheme's default port, takes a "\" of a path for a
//! "/" and the "." and ".." segments out of it, encoded or not, and percent-encodes what each component's set has. Ada, which Node.js
//! has, and Blink's parser (url/url_parse, url/url_canon) read plain input by such tables, and WebKit's URLParser scans while nothing has
//! to be changed. A Debug build has the state machine parse each input as well and compares the two (basic_url_parser.zig), and
//! tests/url/bind621_plain_urls_test.zig over generated inputs and WPT's own.

const std = @import("std");
const invariant = @import("invariant");
const url_record = @import("url_record");
const URLRecord = url_record.URLRecord;
const Memory = url_record.Memory;
const path = @import("path");
const Segments = path.Segments;
const EncodeSet = @import("encode_sets").EncodeSet;
const shouldEncode = @import("encode_sets").shouldEncode;

/// What a byte is where it stands.
const Class = packed struct(u8) {
    /// It stays what it is in a segment of a path, in the query of a special URL, in a fragment.
    segment: bool,
    query: bool,
    fragment: bool,
    /// It becomes "%" and two digits there. What is neither ends the component, or the pass.
    segment_encoded: bool,
    query_encoded: bool,
    fragment_encoded: bool,
    /// In a label of a domain that is its own ASCII form: domain to ASCII changes no letter, digit or "-".
    label: bool,
    digit: bool,
};

const classes: [256]Class = blk: {
    @setEvalBranchQuota(40_000);
    var made: [256]Class = undefined;
    for (&made, 0..) |*class, byte| {
        const lower = byte >= 'a' and byte <= 'z';
        const digit = byte >= '0' and byte <= '9';
        // "Remove all ASCII tab or newline from input" is the state machine's to do.
        const taken_out = byte == '\t' or byte == '\n' or byte == '\r';
        const ends_segment = byte == '/' or byte == '\\' or byte == '?' or byte == '#';
        class.* = .{
            .segment = !shouldEncode(byte, EncodeSet.path) and !ends_segment,
            .query = !shouldEncode(byte, EncodeSet.special_query),
            .fragment = !shouldEncode(byte, EncodeSet.fragment),
            .segment_encoded = shouldEncode(byte, EncodeSet.path) and !ends_segment and !taken_out,
            .query_encoded = shouldEncode(byte, EncodeSet.special_query) and byte != '#' and !taken_out,
            .fragment_encoded = shouldEncode(byte, EncodeSet.fragment) and !taken_out,
            .label = lower or digit or byte == '-',
            .digit = digit,
        };
    }
    break :blk made;
};

/// Whether `byte` is percent-encoded in `place`, for the record's writer.
fn encodes(comptime place: url_record.Place, byte: u8) bool {
    return switch (place) {
        .segment => classes[byte].segment_encoded,
        .query => classes[byte].query_encoded,
        .fragment => classes[byte].fragment_encoded,
    };
}

/// A path of more segments is the state machine's.
const most_segments = 32;

/// The record of `given`, parsed against `base` if it names no scheme, to `out`, its text in `memory`. False, and nothing is there, when it is
/// the state machine's to answer. `utf8`: a query is encoded in UTF-8, as each is but one of a page in another encoding.
pub fn parseInto(out: *URLRecord, memory: Memory, given: []const u8, base: ?*const URLRecord, utf8: bool) error{OutOfMemory}!bool {
    // ReleaseSafe writes 0xAA over an `undefined` buffer where it is declared, 100 instructions for this one: runtime safety is off for the
    // declaration only (the user's approval, 2026-11-06, as at engines/v8/interface.zig `supportedByList`). What uses it keeps every check.
    @setRuntimeSafety(false);
    var reading: Reading = undefined;
    return parseIn(&reading, out, memory, given, base, utf8);
}

/// `parseInto`, its record by value; null where that is false.
pub fn parse(allocator: std.mem.Allocator, given: []const u8, base: ?*const URLRecord, utf8: bool) error{OutOfMemory}!?URLRecord {
    var record: URLRecord = undefined;
    return if (try parseInto(&record, .{ .allocator = allocator }, given, base, utf8)) record else null;
}

fn parseIn(reading: *Reading, out: *URLRecord, memory: Memory, given: []const u8, base: ?*const URLRecord, utf8: bool) error{OutOfMemory}!bool {
    const of = reading.read(given, base, utf8) orelse return false;
    if (reading.written) try out.copy(memory, reading.asWritten(of, base)) else try reading.join(of, out, memory, base);
    return true;
}

/// `given`, parsed against `base` as `parseInto` parses it, serialized: OWNED by `allocator`. Null when it is the state machine's.
pub fn textOf(allocator: std.mem.Allocator, given: []const u8, base: ?*const URLRecord, utf8: bool) error{OutOfMemory}!?[]u8 {
    // As in `parseInto`.
    @setRuntimeSafety(false);
    var reading: Reading = undefined;
    return textIn(&reading, allocator, given, base, utf8);
}

fn textIn(reading: *Reading, allocator: std.mem.Allocator, given: []const u8, base: ?*const URLRecord, utf8: bool) error{OutOfMemory}!?[]u8 {
    const of = reading.read(given, base, utf8) orelse return null;
    if (reading.written) return try reading.asWritten(of, base).text(allocator);
    var record: URLRecord = undefined;
    try reading.join(of, &record, .{ .allocator = allocator }, base);
    defer record.deinit();
    return try allocator.dupe(u8, record.text);
}

/// What the pathname, search and hash setters set.
pub const Part = enum { path, query, fragment };

/// `record` with `part` as `given` is, to `out`, for the setters' steps (basic_url_parser.zig `setPart`). False, and nothing is there, when it is
/// the state machine's to answer: for a byte that has to be encoded or taken out, and for a path or a query of a URL that is not special.
pub fn replaceInto(out: *URLRecord, record: *const URLRecord, comptime part: Part, given: []const u8) error{OutOfMemory}!bool {
    if (part == .path) {
        // As in `parseInto`.
        @setRuntimeSafety(false);
        var reading: Reading = undefined;
        return replacePathIn(&reading, out, record, given);
    }
    const mark: u8 = if (part == .query) '?' else '#';
    if (part == .query and defaultPort(record.scheme()) == null) return false;
    for (given) |byte| if (!@field(classes[byte], @tagName(part))) return false;
    const from = if (part == .query) record.at.query else record.at.fragment;
    const end = if (part == .query) record.text[record.at.fragment..] else "";
    var at = record.at;
    // As long as its places can say, or `copy` refuses it.
    at.fragment = std.math.lossyCast(u32, if (part == .query) from + 1 + given.len else from);
    try out.copy(.{ .allocator = record.allocator }, .{
        .head = record.text[0..from],
        .mark = mark,
        .tail = given,
        .end = end,
        .at = at,
        .host = record.host,
        .port = record.port,
        .has_opaque_path = record.has_opaque_path,
        .has_query = part == .query or record.has_query,
        .has_fragment = part == .fragment or record.has_fragment,
    });
    return true;
}

fn replacePathIn(reading: *Reading, out: *URLRecord, record: *const URLRecord, given: []const u8) error{OutOfMemory}!bool {
    if (record.host == null or defaultPort(record.scheme()) == null) return false;
    // "Path start state": a "/" before the first segment is none of its own.
    const first: usize = if (given.len != 0 and (given[0] == '/' or given[0] == '\\')) 1 else 0;
    reading.input = given;
    reading.before = "";
    // A "?" and a "#" end no path here: they are encoded.
    if (!reading.readPath(first, true) or reading.query != given.len or !reading.written) return false;
    var at = record.at;
    at.query = std.math.lossyCast(u32, at.path + 1 + (given.len - reading.tail));
    at.fragment = at.query +| (record.at.fragment - record.at.query);
    try out.copy(.{ .allocator = record.allocator }, .{
        .head = record.text[0..record.at.path],
        .mark = '/',
        .tail = given[reading.tail..],
        .end = record.text[record.at.query..],
        .at = at,
        .host = record.host,
        .port = record.port,
        .has_opaque_path = false,
        .has_query = record.has_query,
        .has_fragment = record.has_fragment,
    });
    return true;
}

/// Whether `given` is a URL, parsed against `base`; false when it is the state machine's to say too.
pub fn isUrl(given: []const u8, base: ?*const URLRecord, utf8: bool) bool {
    // As in `parseInto`.
    @setRuntimeSafety(false);
    var reading: Reading = undefined;
    return reading.read(given, base, utf8) != null;
}

/// Whether `given` is parsed the same whatever the base URL is: it names a scheme, and has "//" behind a special one and "file". ("https:x"
/// is a reference to a base URL of its scheme: "special relative or authority state".) False for some that are too: the answer costs a look.
pub fn needsNoBase(given: []const u8) bool {
    var first: usize = 0;
    while (first < given.len and given[first] <= ' ') first += 1;
    const input = given[first..];
    return switch (schemeOf(input)) {
        .none, .capital => false,
        .special => |special| std.mem.startsWith(u8, input[special.colon + 1 ..], "//"),
        .file => |colon| std.mem.startsWith(u8, input[colon + 1 ..], "//"),
        .other => true,
    };
}

/// A URL read off its own text: what a base URL is for the one call it is parsed for.
pub const Borrowed = struct {
    /// The URL: its text is the one it was read off.
    record: URLRecord,
    reading: Reading,

    /// Whether `text` is a URL as the serializer writes it. `record` is it then, for as long as `text` is there.
    pub fn read(self: *Borrowed, text: []const u8) bool {
        const of = self.reading.read(text, null, true) orelse return false;
        if (of == .authority or !self.reading.written) return false;
        self.record.borrow(self.reading.asWritten(of, null));
        return true;
    }
};

/// What an input begins with: a special scheme with its default port, "file", which has none, another; one with a capital, which the parser
/// makes small; or none. Each with the place of its ":".
const Scheme = union(enum) { none, capital, special: Special, file: usize, other: usize };
const Special = struct { colon: usize, port: u16 };

/// The scheme start state and the scheme state.
inline fn schemeOf(input: []const u8) Scheme {
    // The two that nearly every URL begins with are looked at whole.
    if (input.len >= "https://".len) {
        const word = wordOf(input[0..8]);
        if (word == https) return .{ .special = .{ .colon = "https".len, .port = 443 } };
        if (word & seven_bytes == http) return .{ .special = .{ .colon = "http".len, .port = 80 } };
    }
    return if (input.len != 0 and std.ascii.isAlphabetic(input[0])) anyScheme(input) else .none;
}

const https = wordOf("https://");
const http = wordOf("http://\x00");
const seven_bytes = wordOf("\xff\xff\xff\xff\xff\xff\xff\x00");

inline fn wordOf(bytes: *const [8]u8) u64 {
    return @bitCast(bytes.*);
}

fn anyScheme(input: []const u8) Scheme {
    var capital = false;
    for (input, 0..) |byte, i| switch (byte) {
        'a'...'z', '0'...'9', '+', '-', '.' => {},
        'A'...'Z' => capital = true,
        ':' => {
            if (capital) return .capital;
            if (std.mem.eql(u8, input[0..i], "file")) return .{ .file = i };
            return if (defaultPort(input[0..i])) |port| .{ .special = .{ .colon = i, .port = port } } else .{ .other = i };
        },
        else => return .none,
    };
    return .none;
}

/// A special scheme's default port; null of "file" and of one that is not special.
fn defaultPort(scheme: []const u8) ?u16 {
    return switch (scheme.len) {
        2 => if (std.mem.eql(u8, scheme, "ws")) 80 else null,
        3 => if (std.mem.eql(u8, scheme, "wss")) 443 else if (std.mem.eql(u8, scheme, "ftp")) 21 else null,
        4 => if (std.mem.eql(u8, scheme, "http")) 80 else null,
        5 => if (std.mem.eql(u8, scheme, "https")) 443 else null,
        else => null,
    };
}

/// What a URL is made of.
const Of = enum {
    /// The input, whole. It has a list of segments, or an opaque path.
    whole,
    opaque_path,
    /// The base URL's scheme, and the input whole.
    scheme,
    /// A beginning of the base URL, and what the input says of a path, a query and a fragment.
    base,
    /// The input's own scheme or the base URL's, and an authority, one of them not written as the serializer writes it.
    authority,
};

/// One pass over an input, and what it says of the URL. Every place is one in `input`.
const Reading = struct {
    /// The input, without the space around it.
    input: []const u8,
    /// The scheme, the input's or the base URL's, and the authority, where the input has one: from `domain` to `domain_end`, and its port to
    /// `authority_end`.
    scheme: []const u8,
    domain: usize,
    domain_end: usize,
    authority_end: usize,
    /// The authority's host, where it is an IPv4 address; its text is as the serializer writes it.
    address: ?u32,
    port: ?u16,

    /// Whether the input has a path. Its segments are `before`, what the base URL's path begins with as it is written, and then the first
    /// `count` of `list`: bit i of `encoded` is set where the `i`th of those has a byte to percent-encode.
    has_path: bool,
    before: []const u8,
    count: usize,
    encoded: u32,
    /// Where the "?" is, or the path's end; and the "#", or the input's end.
    query: usize,
    fragment: usize,
    has_query: bool,
    has_fragment: bool,
    encodes_query: bool,
    encodes_fragment: bool,

    /// Whether the URL is, to the byte, what `asWritten` says: the input whole, or from `tail` on, and what the base URL's text has before it.
    /// `tail` is where the first segment of `list` begins, or where a query or a fragment does.
    written: bool,
    tail: usize,

    list: [most_segments][]const u8,

    /// Null when the input is the state machine's.
    fn read(self: *Reading, given: []const u8, base: ?*const URLRecord, utf8: bool) ?Of {
        // "Remove any leading and trailing C0 control or space from input."
        var first: usize = 0;
        var last = given.len;
        while (first < last and given[first] <= ' ') first += 1;
        while (first < last and given[last - 1] <= ' ') last -= 1;
        const input = given[first..last];
        self.input = input;
        switch (schemeOf(input)) {
            .special => |special| {
                const at = special.colon + "://".len;
                if (input.len < at or input[at - 2] != '/' or input[at - 1] != '/') return null;
                self.scheme = input[0..special.colon];
                return self.readAuthority(at, special.port, utf8, .whole);
            },
            .other => |colon| return if (self.readOpaquePath(colon)) .opaque_path else null,
            .file, .capital => return null,
            .none => {},
        }
        const from = base orelse return null;
        if (from.host == null or from.has_opaque_path) return null;
        const of_base = from.path();
        const starts = if (input.len != 0) input[0] else 0;
        // "Relative slash state": "if url is special and c is U+002F (/) or U+005C (\)", an authority follows. ("file" has no default port.)
        const port = defaultPort(from.scheme()) orelse return null;
        const read_it = if (starts == '/' or starts == '\\') slash: {
            if (input.len > 1 and (input[1] == '/' or input[1] == '\\')) {
                self.scheme = from.scheme();
                return self.readAuthority("//".len, port, utf8, .scheme);
            }
            self.before = "";
            break :slash self.readPath(1, utf8);
        } else if (starts == '?' or starts == '#' or input.len == 0) none: {
            self.before = of_base;
            break :none self.readNoPath(0, utf8);
        } else segment: {
            // "Shorten url's path": the reference takes the last segment's place.
            self.before = Segments.withoutLast(of_base);
            break :segment self.readPath(0, utf8);
        };
        return if (read_it) .base else null;
    }

    /// The opaque path state, the query state and the fragment state, of a URL whose scheme ends at `colon` and is not special. What it reads is
    /// written as the serializer writes it.
    fn readOpaquePath(self: *Reading, colon: usize) bool {
        const input = self.input;
        const start = colon + 1;
        // "Otherwise, if remaining starts with U+002F (/)": a list of segments, and perhaps an authority.
        if (start < input.len and input[start] == '/') return false;
        var i = start + opaqueRun(input[start..]);
        // "If c is U+0020 SPACE: if remaining starts with U+003F (?) or U+0023 (#), then append "%20" to url's path."
        if (i > start and i < input.len and input[i - 1] == ' ') return false;
        self.scheme = input[0..colon];
        // With no host each place of one is where the path begins.
        self.domain = start;
        self.domain_end = start;
        self.authority_end = start;
        self.port = null;
        self.query = i;
        self.has_query = i < input.len and input[i] == '?';
        if (self.has_query) {
            i += 1;
            // The query percent-encode set has no "'", which a special URL's has.
            while (i < input.len and (classes[input[i]].query or input[i] == '\'')) i += 1;
        }
        self.fragment = i;
        self.has_fragment = i < input.len;
        if (self.has_fragment) {
            if (input[i] != '#') return false;
            i += 1;
            while (i < input.len and classes[input[i]].fragment) i += 1;
            if (i < input.len) return false;
        }
        self.written = true;
        return true;
    }

    /// The authority state, the host state and the port state, of an authority that begins at `at`, and what follows it. The URL is `as_written` if
    /// the serializer writes all of it so.
    fn readAuthority(self: *Reading, at: usize, default_port: u16, utf8: bool, as_written: Of) ?Of {
        const input = self.input;
        var label = at;
        var end = nameEnd(input, at, &label) orelse return null;
        // "If domain ends in a number": the last label, an IPv4 number, begins with a digit in each of its notations.
        self.address = if (classes[input[label]].digit) (writtenAddress(input[at..end]) orelse return null) else null;
        self.domain = at;
        self.domain_end = end;
        self.port = null;
        var written = input[at - 1] == '/' and input[at - 2] == '/';
        if (end < input.len and input[end] == ':') {
            end += 1;
            const digits = end;
            var number: u32 = 0;
            while (end < input.len and classes[input[end]].digit) : (end += 1) {
                if (end - digits == 5) return null;
                number = number * 10 + (input[end] - '0');
            }
            if (number > std.math.maxInt(u16)) return null;
            // "Set url's port to null, if port is url's scheme's default port; otherwise to port." An empty one is none.
            if (end != digits and number != default_port) self.port = @intCast(number);
            // One with a "0" before it loses that.
            if (self.port == null or input[digits] == '0' and end - digits != 1) written = false;
        }
        self.authority_end = end;
        // "Path start state": of a special URL a path that is not there is « "" ».
        if (end == input.len or input[end] == '?' or input[end] == '#') {
            self.before = "/";
            if (!self.readNoPath(end, utf8)) return null;
            self.written = false;
            return .authority;
        }
        self.before = "";
        switch (input[end]) {
            '/' => {},
            '\\' => written = false,
            // Credentials, or a byte that a host has not.
            else => return null,
        }
        if (!self.readPath(end + 1, utf8)) return null;
        // A segment that was taken out at its beginning is in the input still.
        if (written and self.written and self.tail == end + 1) return as_written;
        self.written = false;
        return .authority;
    }

    /// No path is at `at`, but a query, a fragment or the end.
    fn readNoPath(self: *Reading, at: usize, utf8: bool) bool {
        self.has_path = false;
        self.count = 0;
        self.encoded = 0;
        self.written = true;
        self.tail = at;
        return self.readQuery(at, false, utf8);
    }

    /// The path state, of the segments that begin at `at`, and what follows them.
    fn readPath(self: *Reading, at: usize, utf8: bool) bool {
        const input = self.input;
        var count: usize = 0;
        var encoded: u32 = 0;
        var written = true;
        var wide = false;
        var i = at;
        while (true) {
            const start = i;
            const is_encoded = pass(.segment, input, &i, &wide);
            const more = i < input.len and (input[i] == '/' or input[i] == '\\');
            if (!more and i < input.len and input[i] != '?' and input[i] != '#') return false;
            var from = start;
            const dots = dotsOf(input[start..i]);
            if (dots != .none) {
                // "If buffer is a double-dot URL path segment, then: shorten url's path." A single-dot one shortens nothing.
                if (dots == .two) {
                    if (count != 0) count -= 1 else self.before = Segments.withoutLast(self.before);
                }
                // It is in the input still, behind one that stays.
                if (count != 0) written = false;
                if (more) {
                    i += 1;
                    continue;
                }
                // "If neither c is U+002F (/) [...], append the empty string to url's path."
                from = i;
            }
            if (count == most_segments) return false;
            if (count == 0) {
                self.tail = from;
                written = true;
            }
            self.list[count] = input[from..i];
            const bit = @as(u32, 1) << @intCast(count);
            encoded = if (is_encoded) encoded | bit else encoded & ~bit;
            if (is_encoded or more and input[i] == '\\') written = false;
            count += 1;
            if (!more) break;
            i += 1;
        }
        self.has_path = true;
        self.count = count;
        self.encoded = encoded;
        self.written = written;
        return self.readQuery(i, wide, utf8);
    }

    /// The query state and the fragment state, from `at` on, which the path ends at. `wide`: a byte before it is not ASCII.
    fn readQuery(self: *Reading, at: usize, before_is_wide: bool, utf8: bool) bool {
        const input = self.input;
        var wide = before_is_wide;
        var i = at;
        self.query = i;
        self.has_query = i < input.len and input[i] == '?';
        self.encodes_query = false;
        if (self.has_query) {
            i += 1;
            var other = false;
            self.encodes_query = pass(.query, input, &i, &other);
            // The query is encoded in the page's encoding first. Each encoder leaves ASCII what it is but ISO-2022-JP's, which refuses the
            // three bytes that shift it (Encoding 12.2.2).
            if (!utf8 and (other or self.encodes_query and std.mem.indexOfAny(u8, input[at..i], "\x0e\x0f\x1b") != null)) return false;
            wide = wide or other;
        }
        self.fragment = i;
        self.has_fragment = i < input.len;
        self.encodes_fragment = false;
        if (self.has_fragment) {
            if (input[i] != '#') return false;
            i += 1;
            self.encodes_fragment = pass(.fragment, input, &i, &wide);
            if (i < input.len) return false;
        }
        if (self.encodes_query or self.encodes_fragment) self.written = false;
        // "UTF-8 percent-encode" is byte by byte of UTF-8 alone.
        return !wide or std.unicode.utf8ValidateSlice(input);
    }

    /// The URL, where it is `written`.
    inline fn asWritten(self: *const Reading, of: Of, base: ?*const URLRecord) url_record.Written {
        const input = self.input;
        // `read` says `.base` and `.scheme` of what it had one for.
        const no_base = "a URL was read against a base URL that nobody gave";
        if (of == .base) {
            const from = base orelse invariant.fail(@src(), no_base);
            const kept = self.keptOf(from);
            const past = kept + @intFromBool(self.has_path);
            var at = from.at;
            if (self.has_path or self.has_query) at.query = @intCast(past + (self.query - self.tail));
            at.fragment = @intCast(past + (self.fragment - self.tail));
            return .{
                .head = from.text[0..kept],
                .mark = if (self.has_path) '/' else null,
                .tail = input[self.tail..],
                .at = at,
                .host = from.host,
                .port = from.port,
                .has_opaque_path = false,
                .has_query = self.has_query or !self.has_path and from.has_query,
                .has_fragment = self.has_fragment,
            };
        }
        const after_scheme = self.scheme.len + 1;
        const past = if (of == .scheme) after_scheme else 0;
        const domain = past + self.domain;
        const authority_end = past + self.authority_end;
        return .{
            .head = if (of == .scheme) (base orelse invariant.fail(@src(), no_base)).text[0..past] else "",
            .tail = input,
            .at = .{
                .after_scheme = @intCast(after_scheme),
                .authority = @intCast(domain),
                .username_end = @intCast(domain),
                .host = @intCast(domain),
                .hostname_end = @intCast(past + self.domain_end),
                .host_end = @intCast(authority_end),
                .path = @intCast(authority_end),
                .query = @intCast(past + self.query),
                .fragment = @intCast(past + self.fragment),
            },
            .host = if (of == .opaque_path) null else if (self.address) |address| .{ .ipv4 = address } else .{ .domain = "" },
            .port = self.port,
            .has_opaque_path = of == .opaque_path,
            .has_query = self.has_query,
            .has_fragment = self.has_fragment,
        };
    }

    /// How much of the text of its base URL the URL begins with.
    inline fn keptOf(self: *const Reading, base: *const URLRecord) usize {
        // "Otherwise, if c is U+0023 (#)": the base URL's query stays.
        if (!self.has_path) return if (self.has_query) base.at.query else base.at.fragment;
        return base.at.path + self.before.len;
    }

    /// The URL's record, put together of its parts, to `out`.
    fn join(self: *const Reading, of: Of, out: *URLRecord, memory: Memory, base: ?*const URLRecord) error{OutOfMemory}!void {
        const rest: url_record.Rest = .{
            .before = self.before,
            .after = self.list[0..self.count],
            .encoded = self.encoded,
            .query = if (self.has_query) self.input[self.query + 1 .. self.fragment] else if (of == .base and !self.has_path) base.?.query() else null,
            .encodes_query = self.encodes_query,
            .fragment = if (self.has_fragment) self.input[self.fragment + 1 ..] else null,
            .encodes_fragment = self.encodes_fragment,
        };
        return out.join(memory, if (of == .base) .{ .url = base.? } else .{ .authority = .{
            .scheme = self.scheme,
            .domain = self.input[self.domain..self.domain_end],
            .address = self.address,
            .port = self.port,
        } }, rest, encodes);
    }
};

/// How many bytes `text` begins with that an opaque path keeps, up to its end, a "?" or a "#": those from the space to "~", as every byte of
/// a data: URL is, which can be long.
fn opaqueRun(text: []const u8) usize {
    const Block = @Vector(16, u8);
    var at: usize = 0;
    while (at + 16 <= text.len) : (at += 16) {
        const block: Block = text[at..][0..16].*;
        if (@reduce(.Or, block -% @as(Block, @splat(' ')) > @as(Block, @splat('~' - ' ')))) break;
        if (@reduce(.Or, block == @as(Block, @splat('?')))) break;
        if (@reduce(.Or, block == @as(Block, @splat('#')))) break;
    }
    while (at < text.len and text[at] >= ' ' and text[at] <= '~' and text[at] != '?' and text[at] != '#') at += 1;
    return at;
}

/// Where the host ends that begins at `at` of `input`, the name of a domain in its ASCII form or an IPv4 address, and where its last label begins. Null
/// where there is none, or it has a label that has to be decoded.
fn nameEnd(input: []const u8, at: usize, label: *usize) callconv(invariant.hot) ?usize {
    var end = at;
    while (end < input.len) : (end += 1) {
        const byte = input[end];
        if (classes[byte].label) continue;
        if (byte != '.') break;
        if (isEncodedLabel(input[label.*..end])) return null;
        // A "." last of all begins no label.
        if (end + 1 < input.len and (classes[input[end + 1]].label or input[end + 1] == '.')) label.* = end + 1;
    }
    return if (end == at or isEncodedLabel(input[label.*..end])) null else end;
}

/// The serialization of the origin of the http(s) or ws(s) URL that `given` is, where `given` begins with it, as a URL does that was serialized before:
/// what is behind an authority, no parse of such a URL fails for. Null where only a parse tells.
pub fn writtenOrigin(given: []const u8) ?[]const u8 {
    const scheme: usize = if (std.mem.startsWith(u8, given, "http")) @as(usize, 4) + @intFromBool(given.len > 4 and given[4] == 's') else if (std.mem.startsWith(u8, given, "ws")) @as(usize, 2) + @intFromBool(given.len > 2 and given[2] == 's') else return null;
    if (!std.mem.startsWith(u8, given[scheme..], "://")) return null;
    const host = scheme + 3;
    var label = host;
    var end = nameEnd(given, host, &label) orelse return null;
    if (classes[given[label]].digit and writtenAddress(given[host..end]) == null) return null;
    if (end < given.len and given[end] == ':') {
        const digits = end + 1;
        end = digits;
        while (end < given.len and classes[given[end]].digit and end - digits < 6) end += 1;
        const port = given[digits..end];
        // An empty one, one with a "0" before it and a default one are written otherwise; and more than 65,535 is none.
        if (port.len == 0 or port[0] == '0' or defaultPort(given[0..scheme]) == (std.fmt.parseInt(u16, port, 10) catch return null)) return null;
    }
    if (end < given.len and given[end] != '/' and given[end] != '?' and given[end] != '#') return null;
    return given[0..end];
}

/// The address that `host` is as the IPv4 serializer writes one, or null: four numbers up to 255, in decimal, with no "0" before one. (A URL
/// on the machine itself has such a host, those of a development server and of most benchmarks.)
fn writtenAddress(host: []const u8) ?u32 {
    var address: u32 = 0;
    var at: usize = 0;
    for (0..4) |part| {
        if (part != 0) {
            if (at == host.len or host[at] != '.') return null;
            at += 1;
        }
        const first = at;
        var number: u32 = 0;
        while (at < host.len and classes[host[at]].digit and at - first < 3) : (at += 1) number = number * 10 + (host[at] - '0');
        if (at == first or number > 255 or host[first] == '0' and at - first != 1) return null;
        address = address << 8 | number;
    }
    return if (at == host.len) address else null;
}

inline fn isEncodedLabel(label: []const u8) bool {
    return label.len >= 4 and std.mem.eql(u8, label[0..4], "xn--");
}

/// Pass the bytes from `at` on that may stand in `place`: whether one of them is percent-encoded there.
inline fn pass(comptime place: url_record.Place, input: []const u8, at: *usize, wide: *bool) bool {
    const stays = @tagName(place);
    var i = at.*;
    defer at.* = i;
    while (i < input.len and @field(classes[input[i]], stays)) i += 1;
    if (i == input.len or !encodes(place, input[i])) return false;
    while (i < input.len and (@field(classes[input[i]], stays) or encodes(place, input[i]))) : (i += 1) wide.* = wide.* or input[i] >= 0x80;
    return true;
}

/// Whether `segment` is a single-dot or a double-dot URL path segment.
inline fn dotsOf(segment: []const u8) enum { none, one, two } {
    if (segment.len == 0 or segment.len > "%2e%2e".len or (segment[0] != '.' and segment[0] != '%')) return .none;
    // As nearly every one of them is written.
    if (segment.len == 1) return if (segment[0] == '.') .one else .none;
    if (segment.len == 2) return if (segment[0] == '.' and segment[1] == '.') .two else .none;
    if (path.isDoubleDotPathSegment(segment)) return .two;
    return if (path.isSingleDotPathSegment(segment)) .one else .none;
}
