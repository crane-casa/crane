//! A body as a client is told it (Network.getResponseBody, a request's postData; GitHub #1345): text, read in the encoding that it is
//! in, and base64 where it is no text, or where bytes of it are no character of that encoding, so that none of them is lost.
//!
//! Blink has a decoder for the type of a body (inspector_page_agent.cc CreateResourceTextDecoder) and tells its text where every byte
//! was decoded (network_resources_data.cc). Of a script and a style sheet that a page loads it tells the text that the page made of it,
//! which has U+FFFD for a byte that is no character. Two things are other here, and better for a reader, of a body that no page has
//! read: valid UTF-8 that names no encoding is taken for UTF-8, where Blink has windows-1252 for text/plain, and a style sheet is read
//! by its own @charset.

const std = @import("std");
const Allocator = std.mem.Allocator;
const parser = @import("html").parser;
const encodings = parser.encoding_sniffing;
const style_sheets = @import("css").rules.stylesheet_encoding;

pub const Encoding = encodings.Encoding;

/// What says how a body is to be read.
pub const Source = struct {
    mime_type: []const u8,
    /// Its Content-Type's charset; "" for none.
    charset: []const u8 = "",
    /// Of a script or a style sheet that a page loads: the encoding that the page reads it in where it names none itself. Null for any
    /// other body, which no page has read.
    page: ?Encoding = null,
};

/// OWNED by the allocator that it was made with.
pub const Told = struct { text: []u8, base64: bool };

pub fn told(allocator: Allocator, bytes: []const u8, source: Source) Allocator.Error!Told {
    const kind = Kind.of(source.mime_type);
    const is_utf8 = std.unicode.utf8ValidateSlice(bytes);
    const encoding = try encodingOf(allocator, bytes, source, kind, is_utf8);
    if (source.page == null and (kind == .none and source.charset.len == 0 or !isText(bytes, encoding, is_utf8))) {
        return .{ .text = try base64(allocator, bytes), .base64 = true };
    }
    const text = encodings.decode(allocator, bytes, encoding) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .text = try base64(allocator, bytes), .base64 = true },
    };
    return .{ .text = text, .base64 = false };
}

pub fn base64(allocator: Allocator, bytes: []const u8) Allocator.Error![]u8 {
    const encoder = std.base64.standard.Encoder;
    const out = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    _ = encoder.encode(out, bytes);
    return out;
}

/// The encoding that `bytes` are in: the one that their response names or they name themselves, UTF-8 where they are that, and else what
/// their type is read in.
fn encodingOf(allocator: Allocator, bytes: []const u8, source: Source, kind: Kind, is_utf8: bool) Allocator.Error!Encoding {
    // (A script has no @charset; it would be no script.)
    if (source.page) |page| return style_sheets.fallback(bytes, .{ .protocol_label = source.charset, .environment_label = page.name });
    if (encodings.lookup(source.charset)) |named| return named;
    const unnamed = if (is_utf8) encodings.utf_8 else switch (kind) {
        .html, .text, .style_sheet, .none => encodings.windows_1252,
        .xml, .json, .script => encodings.utf_8,
    };
    return switch (kind) {
        .html => parser.meta_charset_scan.prescan(allocator, bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => null,
        } orelse unnamed,
        .xml => encodings.getXmlEncoding(bytes) orelse unnamed,
        .style_sheet => style_sheets.fallback(bytes, .{ .environment_label = unnamed.name }),
        .script, .json, .text, .none => unnamed,
    };
}

/// Whether each byte of `bytes`, but for a byte order mark's, is of a character of `encoding`, or of the one that the mark says.
fn isText(bytes: []const u8, encoding: Encoding, is_utf8: bool) bool {
    const input = bytes[encodings.bomLength(bytes)..];
    const chosen = encodings.sniff(bytes, .{ .transport = encoding }).encoding;
    if (chosen == encodings.utf_8) return is_utf8;
    var decoder = chosen.newDecoder();
    var units: [1024]u16 = undefined;
    var at: usize = 0;
    while (true) {
        const result = decoder.decode(input[at..], &units, true);
        at += result.bytes_consumed;
        switch (result.status) {
            .input_empty => return true,
            .output_full => {},
            .malformed => return false,
        }
    }
}

/// The types that Blink takes for text: HTML, XML, the JavaScript types, JSON and text/* (DOMImplementation::IsTextMIMEType).
const Kind = enum {
    html,
    xml,
    style_sheet,
    script,
    json,
    text,
    none,

    fn of(mime_type: []const u8) Kind {
        var buffer: [128]u8 = undefined;
        if (mime_type.len > buffer.len) return .none;
        const mime = std.ascii.lowerString(&buffer, mime_type);
        const known = std.StaticStringMap(Kind).initComptime(.{
            .{ "text/html", .html },                  .{ "text/xml", .xml },                    .{ "application/xml", .xml },
            .{ "text/css", .style_sheet },            .{ "text/javascript", .script },          .{ "application/javascript", .script },
            .{ "text/ecmascript", .script },          .{ "application/x-javascript", .script }, .{ "application/ecmascript", .script },
            .{ "application/x-ecmascript", .script }, .{ "application/json", .json },           .{ "text/json", .json },
        });
        if (known.get(mime)) |kind| return kind;
        if (std.mem.endsWith(u8, mime, "+json")) return .json;
        if (std.mem.endsWith(u8, mime, "+xml")) return .xml;
        return if (std.mem.startsWith(u8, mime, "text/")) .text else .none;
    }
};
