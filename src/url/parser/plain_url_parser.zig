//! The basic URL parser's answer for what most pages write: an http(s), ws(s) or ftp URL or a reference to one, and a data:, blob:,
//! about: or javascript: URL, or another whose path is opaque. It is read in one pass, by a table of what may stand where, and its record
//! is made of stretches of the input and of the base URL.
//!
//! The state machine (basic_url_parser.zig) reads every input a byte at a time through the states of the standard, puts each component
//! together in a list of its own, looks at the host as an encoded domain, and copies the components of the base URL one by one: 21,000
//! instructions for 'https://example.test/a/b' and '../x?y=z' against it, where Chrome 160 makes the whole URL object of the two in
//! 5,400 (lane bind621, GitHub #829).
//!
//! Nothing is kept when it gives up: it has looked at the input alone. It gives up, and the state machine answers, where more has to be
//! known than what each byte is:
//!
//! - a tab or a line end within, which the parser takes out;
//! - a scheme with a capital, a special one without its "//", another one whose path is a list ("foo:/bar"), and a "file" URL, whose drive
//!   letters have steps of their own;
//! - credentials;
//! - a host with a byte that is not a lower-case letter, a digit, "-" or "."; one with a label that begins with "xn--"; one whose last
//!   label begins with a digit, for it may be an IPv4 address; an empty one;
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
const url_record = @import("url_record");
const URLRecord = url_record.URLRecord;
const path = @import("path");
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
    /// In a domain that is its own ASCII form: domain to ASCII changes no letter, digit, "-" or ".".
    domain: bool,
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
            .domain = lower or digit or byte == '-' or byte == '.',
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

/// The record of `given`, parsed against `base` if it names no scheme; null when it is the state machine's to answer. `utf8`: a query is
/// encoded in UTF-8, as each is but one of a page in another encoding.
pub fn parse(allocator: std.mem.Allocator, given: []const u8, base: ?*const URLRecord, utf8: bool) error{OutOfMemory}!?URLRecord {
    // "Remove any leading and trailing C0 control or space from input."
    var first: usize = 0;
    var last = given.len;
    while (first < last and given[first] <= ' ') first += 1;
    while (first < last and given[last - 1] <= ' ') last -= 1;
    const input = given[first..last];
    switch (schemeOf(input)) {
        .colon => |colon| {
            const scheme = input[0..colon];
            return switch (kindOf(scheme)) {
                .special => |port| if (input.len > colon + 2 and input[colon + 1] == '/' and input[colon + 2] == '/')
                    parseAuthority(allocator, input, colon + "://".len, scheme, port, utf8)
                else
                    null,
                .file => null,
                .other => parseOpaque(allocator, input, colon),
            };
        },
        .capital => return null,
        .none => {},
    }
    const from = base orelse return null;
    const port = switch (kindOf(from.scheme())) {
        .special => |port| port,
        .file, .other => return null,
    };
    if (from.host == null or from.path == .opaque_path) return null;
    const of_base = from.path.segments.items;
    if (input.len == 0) return try make(allocator, from, .{ .before = of_base, .query = from.query() });
    return switch (input[0]) {
        // "Relative slash state": "if url is special and c is U+002F (/) or U+005C (\)", an authority follows.
        '/', '\\' => if (input.len > 1 and (input[1] == '/' or input[1] == '\\'))
            parseAuthority(allocator, input, "//".len, from.scheme(), port, utf8)
        else
            parseRest(allocator, input, 1, .path, from, &.{}, utf8),
        '?', '#' => parseRest(allocator, input, 0, .no_path, from, of_base, utf8),
        // "Shorten url's path": the reference takes the last segment's place.
        else => parseRest(allocator, input, 0, .path, from, of_base[0..of_base.len -| 1], utf8),
    };
}

/// Whether `given` is parsed the same whatever the base URL is: it names a scheme, and has "//" behind a special one and "file". ("https:x"
/// is a reference to a base URL of its scheme: "special relative or authority state".) False for some that are too: the answer costs a look.
pub fn needsNoBase(given: []const u8) bool {
    var first: usize = 0;
    while (first < given.len and given[first] <= ' ') first += 1;
    const input = given[first..];
    return switch (schemeOf(input)) {
        .none, .capital => false,
        .colon => |colon| kindOf(input[0..colon]) == .other or std.mem.startsWith(u8, input[colon + 1 ..], "//"),
    };
}

/// The scheme start state and the scheme state: where the ":" after a scheme is, or that `input` begins with none, or that it has a
/// capital, which the parser makes small.
fn schemeOf(input: []const u8) union(enum) { none, capital, colon: usize } {
    if (input.len == 0 or !std.ascii.isAlphabetic(input[0])) return .none;
    var capital = false;
    for (input, 0..) |byte, i| switch (byte) {
        'a'...'z', '0'...'9', '+', '-', '.' => {},
        'A'...'Z' => capital = true,
        ':' => return if (capital) .capital else .{ .colon = i },
        else => return .none,
    };
    return .none;
}

/// A special scheme with its default port, "file", which has none, or another.
fn kindOf(scheme: []const u8) union(enum) { special: u16, file, other } {
    return switch (scheme.len) {
        2 => if (std.mem.eql(u8, scheme, "ws")) .{ .special = 80 } else .other,
        3 => if (std.mem.eql(u8, scheme, "wss")) .{ .special = 443 } else if (std.mem.eql(u8, scheme, "ftp")) .{ .special = 21 } else .other,
        4 => if (std.mem.eql(u8, scheme, "http")) .{ .special = 80 } else if (std.mem.eql(u8, scheme, "file")) .file else .other,
        5 => if (std.mem.eql(u8, scheme, "https")) .{ .special = 443 } else .other,
        else => .other,
    };
}

/// The opaque path state, the query state and the fragment state, of a URL whose scheme ends at `colon` and is not special.
fn parseOpaque(allocator: std.mem.Allocator, input: []const u8, colon: usize) error{OutOfMemory}!?URLRecord {
    const start = colon + 1;
    // "Otherwise, if remaining starts with U+002F (/)": a list of segments, and perhaps an authority.
    if (start < input.len and input[start] == '/') return null;
    var i = start + opaqueRun(input[start..]);
    const opaque_path = input[start..i];
    // "If c is U+0020 SPACE: if remaining starts with U+003F (?) or U+0023 (#), then append "%20" to url's path."
    if (i > start and i < input.len and input[i - 1] == ' ') return null;
    var query: ?[]const u8 = null;
    if (i < input.len and input[i] == '?') {
        const from = i + 1;
        i = from;
        // The query percent-encode set has no "'", which a special URL's has.
        while (i < input.len and (classes[input[i]].query or input[i] == '\'')) i += 1;
        query = input[from..i];
    }
    var fragment: ?[]const u8 = null;
    if (i < input.len) {
        if (input[i] != '#') return null;
        const from = i + 1;
        i = from;
        while (i < input.len and classes[input[i]].fragment) i += 1;
        if (i < input.len) return null;
        fragment = input[from..];
    }
    return try URLRecord.make(allocator, .{ .scheme = input[0..colon], .path = .{ .opaque_path = opaque_path }, .query = query, .fragment = fragment });
}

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

/// The authority state, the host state and the port state, of an authority that begins at `at`.
fn parseAuthority(allocator: std.mem.Allocator, input: []const u8, at: usize, scheme: []const u8, default_port: u16, utf8: bool) error{OutOfMemory}!?URLRecord {
    var end = at;
    var label = at;
    while (end < input.len and classes[input[end]].domain) : (end += 1) {
        if (input[end] != '.') continue;
        if (isEncodedLabel(input[label..end])) return null;
        // A "." last of all begins no label.
        if (end + 1 < input.len and classes[input[end + 1]].domain) label = end + 1;
    }
    const domain = input[at..end];
    if (domain.len == 0 or isEncodedLabel(input[label..end])) return null;
    // "If domain ends in a number": the last label, an IPv4 number, begins with a digit in each of its notations.
    if (classes[input[label]].digit) return null;
    var port: ?u16 = null;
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
        if (end != digits and number != default_port) port = @intCast(number);
    }
    const of: Beginning = .{ .scheme = scheme, .domain = domain, .port = port };
    // "Path start state": of a special URL a path that is not there is « "" ».
    if (end == input.len) return try make(allocator, of, .{ .before = &.{""} });
    return switch (input[end]) {
        '/', '\\' => parseRest(allocator, input, end + 1, .path, of, &.{}, utf8),
        '?', '#' => parseRest(allocator, input, end, .no_path, of, &.{""}, utf8),
        // Credentials, or a byte that a host has not.
        else => null,
    };
}

inline fn isEncodedLabel(label: []const u8) bool {
    return label.len >= 4 and std.mem.eql(u8, label[0..4], "xn--");
}

/// What stands before the path of an absolute URL.
const Beginning = url_record.Authority;

/// The path state, the query state and the fragment state of `input` from `at` on. The path's first segments are `before`, and all of
/// them where the input has no path there.
fn parseRest(allocator: std.mem.Allocator, input: []const u8, at: usize, comptime begins_with: enum { path, no_path }, of: anytype, before: []const []const u8, utf8: bool) error{OutOfMemory}!?URLRecord {
    var list: [most_segments][]const u8 = undefined;
    var count: usize = 0;
    var rest: url_record.Rest = .{ .before = before };
    // Whether a byte is not ASCII: the input has to be UTF-8 then.
    var wide = false;
    var i = at;
    if (comptime begins_with == .path) while (true) {
        const start = i;
        const encoded = pass(.segment, input, &i, &wide);
        const segment = input[start..i];
        const more = i < input.len and (input[i] == '/' or input[i] == '\\');
        if (!more and i < input.len and input[i] != '?' and input[i] != '#') return null;
        const stays: ?[]const u8 = switch (dotsOf(segment)) {
            .none => segment,
            // "If buffer is a double-dot URL path segment, then: shorten url's path"; "if neither c is U+002F (/) [...], append the
            // empty string to url's path". The same of a single-dot one, which shortens nothing.
            .two => blk: {
                if (count != 0) count -= 1 else rest.before = rest.before[0..rest.before.len -| 1];
                break :blk if (more) null else "";
            },
            .one => if (more) null else "",
        };
        if (stays) |one| {
            if (count == list.len) return null;
            list[count] = one;
            const bit = @as(u32, 1) << @intCast(count);
            rest.encoded = if (encoded) rest.encoded | bit else rest.encoded & ~bit;
            count += 1;
        }
        if (!more) break;
        i += 1;
    };
    rest.after = list[0..count];
    if (i < input.len and input[i] == '?') {
        i += 1;
        const start = i;
        var other = false;
        rest.encodes_query = pass(.query, input, &i, &other);
        // The query is encoded in the page's encoding first. Each encoder leaves ASCII what it is but ISO-2022-JP's, which refuses the three
        // bytes that shift it (Encoding 12.2.2).
        if (!utf8 and (other or rest.encodes_query and std.mem.indexOfAny(u8, input[start..i], "\x0e\x0f\x1b") != null)) return null;
        wide = wide or other;
        if (i < input.len and input[i] != '#') return null;
        rest.query = input[start..i];
    } else if (comptime begins_with == .no_path and @TypeOf(of) == *const URLRecord) {
        // "Otherwise, if c is U+0023 (#)": the base URL's query stays.
        rest.query = of.query();
    }
    if (i < input.len) {
        i += 1;
        const start = i;
        rest.encodes_fragment = pass(.fragment, input, &i, &wide);
        if (i < input.len) return null;
        rest.fragment = input[start..];
    }
    // "UTF-8 percent-encode" is byte by byte of UTF-8 alone.
    if (wide and !std.unicode.utf8ValidateSlice(input)) return null;
    return try make(allocator, of, rest);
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
    if (path.isDoubleDotPathSegment(segment)) return .two;
    return if (path.isSingleDotPathSegment(segment)) .one else .none;
}

/// The record of `of`, an authority or a base URL's, and what follows it.
fn make(allocator: std.mem.Allocator, of: anytype, rest: url_record.Rest) error{OutOfMemory}!URLRecord {
    return URLRecord.join(allocator, if (comptime @TypeOf(of) == Beginning) .{ .authority = of } else .{ .url = of }, rest, encodes);
}
