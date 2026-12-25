//! The Content-Disposition header field of a response (RFC 6266): whether it asks that the
//! response be saved, and the name that it gives the file (HTML "get the suggested
//! filename" steps 2, 6 and 10).
//!
//! What the RFC leaves to the user agent, and what servers send that is no such field, is
//! read as Chromium's net::HttpContentDisposition reads it (net/http/
//! http_content_disposition.cc; BSD-3, reproduced, not copied), asked of Chrome
//! 160.0.8195.19 (wpt-results/lanes/cmds1/evidence/downloads/): a field with no type has
//! its parameters, a plain `filename` may be percent-encoded or an encoded word of RFC
//! 2047, and its bytes are UTF-8 where they can be.

const std = @import("std");
const Allocator = std.mem.Allocator;
const encoding = @import("encoding");

pub const Disposition = struct {
    /// Its type is "attachment", or one that nobody knows (4.2: "Unknown or unhandled
    /// disposition types SHOULD be handled by recipients the same way as attachment").
    attachment: bool = false,
    /// The file's name as the field gives it, in UTF-8, which may be a path and may be
    /// what no file system takes. OWNED.
    filename: ?[]u8 = null,

    pub fn deinit(self: *Disposition, allocator: Allocator) void {
        if (self.filename) |name| allocator.free(name);
        self.filename = null;
    }
};

pub fn parse(allocator: Allocator, field: []const u8) Allocator.Error!Disposition {
    var out: Disposition = .{};
    errdefer out.deinit(allocator);
    const type_end = std.mem.indexOfScalar(u8, field, ';') orelse field.len;
    const name = trim(field[0..type_end]);
    // A field that begins with a parameter has no type: nothing of it is lost.
    const typed = isToken(name);
    if (typed) out.attachment = !std.ascii.eqlIgnoreCase(name, "inline");
    var parameters: Parameters = .{ .rest = if (typed) field[type_end..] else field };
    // Of two of one name the first counts.
    var plain: ?[]u8 = null;
    defer if (plain) |one| allocator.free(one);
    var extended: ?Extended = null;
    errdefer if (extended) |one| allocator.free(one.name);
    while (parameters.next()) |parameter| {
        if (plain == null and std.ascii.eqlIgnoreCase(parameter.name, "filename")) {
            plain = try plainName(allocator, parameter);
        } else if (extended == null and !parameter.quoted and std.ascii.eqlIgnoreCase(parameter.name, "filename*")) {
            extended = try extendedName(allocator, parameter.value);
        }
    }
    // 4.3: "When both "filename" and "filename*" are present in a single header field
    // value, recipients SHOULD pick "filename*" and ignore "filename"" - but one that has
    // an escape that is none, which the plain one was sent for.
    if (extended) |one| {
        if (one.whole or plain == null) {
            out.filename = one.name;
            return out;
        }
        allocator.free(one.name);
        extended = null;
    }
    out.filename = plain;
    plain = null;
    return out;
}

const Parameter = struct {
    name: []const u8,
    /// What is between the quotes, its escapes in it, or the token.
    value: []const u8,
    quoted: bool,
};

/// `*( ";" disposition-parm )`, whatever is between two semicolons that is none passed
/// over, and a string that nobody ended taken to the end of the field.
const Parameters = struct {
    rest: []const u8,

    fn next(self: *Parameters) ?Parameter {
        while (self.rest.len != 0) {
            const from = std.mem.trimStart(u8, self.rest, "; \t");
            const end = std.mem.indexOfAny(u8, from, "=;") orelse from.len;
            if (end == from.len or from[end] == ';') {
                self.rest = from[end..];
                if (end == from.len) return null;
                continue;
            }
            const name = trim(from[0..end]);
            const value = std.mem.trimStart(u8, from[end + 1 ..], " \t");
            if (value.len != 0 and value[0] == '"') {
                const close = endOfString(value);
                self.rest = value[@min(close + 1, value.len)..];
                self.rest = self.rest[std.mem.indexOfScalar(u8, self.rest, ';') orelse self.rest.len ..];
                return .{ .name = name, .value = value[1..close], .quoted = true };
            }
            const stop = std.mem.indexOfScalar(u8, value, ';') orelse value.len;
            self.rest = value[stop..];
            return .{ .name = name, .value = trim(value[0..stop]), .quoted = false };
        }
        return null;
    }

    /// Where the quoted string that `text` begins with ends: its closing quote, or the
    /// end of `text`.
    fn endOfString(text: []const u8) usize {
        var i: usize = 1;
        while (i < text.len) : (i += 1) switch (text[i]) {
            '"' => return i,
            '\\' => i += 1,
            else => {},
        };
        return text.len;
    }
};

/// The value of `filename`, null for an empty one. OWNED.
fn plainName(allocator: Allocator, parameter: Parameter) Allocator.Error!?[]u8 {
    var bytes: std.ArrayListUnmanaged(u8) = .empty;
    defer bytes.deinit(allocator);
    try bytes.ensureTotalCapacity(allocator, parameter.value.len);
    var i: usize = 0;
    while (i < parameter.value.len) : (i += 1) {
        if (parameter.quoted and parameter.value[i] == '\\' and i + 1 < parameter.value.len) i += 1;
        bytes.appendAssumeCapacity(parameter.value[i]);
    }
    if (bytes.items.len == 0) return null;
    if (try encodedWords(allocator, bytes.items)) |name| return name;
    if (isAscii(bytes.items)) {
        // Appendix D: "some existing implementations consider it to be an escape
        // character", which is what who sends one means.
        const unescaped = try percentDecoded(allocator, bytes.items);
        defer allocator.free(unescaped.bytes);
        return try allocator.dupe(u8, if (std.unicode.utf8ValidateSlice(unescaped.bytes)) unescaped.bytes else bytes.items);
    }
    return try decoded(allocator, bytes.items, if (std.unicode.utf8ValidateSlice(bytes.items)) encoding.UTF_8 else &encoding.encoding.WINDOWS_1252);
}

const Extended = struct {
    /// OWNED.
    name: []u8,
    /// Each "%" of it began an escape.
    whole: bool,
};

/// The value of `filename*` (RFC 8187 3.2.1: `charset "'" [ language ] "'" value-chars`),
/// null for what is none. OWNED.
fn extendedName(allocator: Allocator, value: []const u8) Allocator.Error!?Extended {
    const charset_end = std.mem.indexOfScalar(u8, value, '\'') orelse return null;
    const language_end = std.mem.indexOfScalarPos(u8, value, charset_end + 1, '\'') orelse return null;
    const charset = encoding.getEncoding(value[0..charset_end]) orelse return null;
    const chars = value[language_end + 1 ..];
    if (chars.len == 0 or !isAscii(chars)) return null;
    const unescaped = try percentDecoded(allocator, chars);
    defer allocator.free(unescaped.bytes);
    if (charset == encoding.UTF_8 and !std.unicode.utf8ValidateSlice(unescaped.bytes)) return null;
    return .{ .name = try decoded(allocator, unescaped.bytes, charset), .whole = unescaped.whole };
}

/// `text` where it is one or more encoded words of RFC 2047 (`=?charset?Q or B?text?=`),
/// decoded; null for any other. OWNED.
fn encodedWords(allocator: Allocator, text: []const u8) Allocator.Error!?[]u8 {
    if (!std.mem.startsWith(u8, text, "=?")) return null;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    var words = std.mem.tokenizeAny(u8, text, " \t");
    while (words.next()) |word| {
        if (!std.mem.startsWith(u8, word, "=?") or !std.mem.endsWith(u8, word, "?=") or word.len < 4) return null;
        var parts = std.mem.splitScalar(u8, word[2 .. word.len - 2], '?');
        const label = parts.next() orelse return null;
        const kind = parts.next() orelse return null;
        const written = parts.next() orelse return null;
        if (parts.next() != null or kind.len != 1) return null;
        // "utf-8*en" (RFC 2231 5).
        const charset = encoding.getEncoding(label[0 .. std.mem.indexOfScalar(u8, label, '*') orelse label.len]) orelse return null;
        const bytes = switch (std.ascii.toLower(kind[0])) {
            'b' => @import("infra").base64.forgivingBase64Decode(allocator, written) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory else return null,
            'q' => try quotedDecoded(allocator, written),
            else => return null,
        };
        defer allocator.free(bytes);
        const name = try decoded(allocator, bytes, charset);
        defer allocator.free(name);
        try out.appendSlice(allocator, name);
    }
    return if (out.items.len == 0) null else try out.toOwnedSlice(allocator);
}

/// RFC 2047 4.2, the "Q" encoding: "=" and two hexadecimal digits are a byte, "_" is a space.
fn quotedDecoded(allocator: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, text.len);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '=') if (escaped(text[i + 1 ..])) |byte| {
            out.appendAssumeCapacity(byte);
            i += 2;
            continue;
        };
        out.appendAssumeCapacity(if (text[i] == '_') ' ' else text[i]);
    }
    return out.toOwnedSlice(allocator);
}

/// `bytes` of `charset`, in UTF-8. OWNED.
fn decoded(allocator: Allocator, bytes: []const u8, charset: *const encoding.Encoding) Allocator.Error![]u8 {
    // It replaces what is no character of the charset: no error but of memory.
    const units = encoding.hooks.decode(allocator, bytes, charset) catch return error.OutOfMemory;
    defer allocator.free(units);
    return @constCast(try encoding.hooks.utf8Encode(allocator, units));
}

/// `text` with its escapes ("%" and two hexadecimal digits) as the bytes that they are,
/// and whether each "%" was one's. OWNED.
pub fn percentDecoded(allocator: Allocator, text: []const u8) Allocator.Error!struct { bytes: []u8, whole: bool } {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, text.len);
    var whole = true;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '%') {
            if (escaped(text[i + 1 ..])) |byte| {
                out.appendAssumeCapacity(byte);
                i += 2;
                continue;
            }
            whole = false;
        }
        out.appendAssumeCapacity(text[i]);
    }
    return .{ .bytes = try out.toOwnedSlice(allocator), .whole = whole };
}

/// The byte that the two hexadecimal digits at the start of `text` are.
fn escaped(text: []const u8) ?u8 {
    if (text.len < 2) return null;
    const high = std.fmt.charToDigit(text[0], 16) catch return null;
    const low = std.fmt.charToDigit(text[1], 16) catch return null;
    return high * 16 + low;
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t");
}

fn isAscii(text: []const u8) bool {
    for (text) |byte| if (byte >= 0x80) return false;
    return true;
}

/// RFC 9110 5.6.2.
fn isToken(text: []const u8) bool {
    for (text) |byte| if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) == null) return false;
    return text.len != 0;
}
