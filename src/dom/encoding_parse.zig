//! HTML "encoding-parse a URL" and "encoding-parse-and-serialize a URL",
//! relative to a Document: the URL parser run against the document's base
//! URL with the document's character encoding, which the query is
//! percent-encoded with.
//!
//! Spec: https://html.spec.whatwg.org/multipage/urls-and-fetching.html#encoding-parsing-a-url
//!
//! The one place impls and the rest of html encoding-parse a document's
//! URLs: reflected URL attributes, a and area's url, the meta refresh URL;
//! and a worker's, relative to its API base URL in UTF-8, for the Worker and
//! SharedWorker constructors.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const api_parser = @import("api_parser");
const sniffing = @import("html_core").parser.encoding_sniffing;
const document_internals = @import("document_internals.zig");

/// "Encoding-parse-and-serialize a URL" given `input`, relative to `node`'s
/// node document (`node` itself when it is a Document): the serialized URL,
/// owned by `node.ctx.allocator`, or null for failure.
pub fn encodingParseAndSerialize(node: *runtime.Instance, input: []const u8) error{OutOfMemory}!?[]const u8 {
    return encodingParseAndSerializeWithAllocator(node.ctx.allocator, node, input);
}

/// The same document-relative algorithm with parsing and returned-string
/// storage owned by `allocator`. A call-local allocator is valid only while
/// the returned URL is borrowed; copy it before a task or cache retains it.
pub fn encodingParseAndSerializeWithAllocator(allocator: std.mem.Allocator, node: *runtime.Instance, input: []const u8) error{OutOfMemory}!?[]const u8 {
    const document = nodeDocument(node);
    // Step 4: the document base URL, parsed (none when `node` has no
    // document state to read it from).
    const base = try parsedBaseUrl(document);
    // Steps 1-2 and 5.
    return api_parser.encodingParseAndSerializeAgainstRecord(allocator, input, base, documentEncoding(document));
}

/// HTML "encoding-parse a URL" given `input`, relative to `node`'s node
/// document: the URL record, to `out`, its text in `memory` (the caller deinits
/// it). False, and nothing there, for failure. What `encodingParseAndSerialize`
/// does short of serializing: a Browser keeps the records of its links
/// (dom.hyperlink_url).
pub fn encodingParse(out: *api_parser.URLRecord, memory: api_parser.URLMemory, node: *runtime.Instance, input: []const u8) error{OutOfMemory}!bool {
    const allocator = memory.allocator;
    const document = nodeDocument(node);
    // Step 4: the document base URL, parsed.
    const base = try parsedBaseUrl(document);
    // A DOMString is WTF-8, and the URL parser takes a scalar value string:
    // each lone surrogate becomes U+FFFD (Infra), as
    // api_parser.encodingParseAndSerializeAgainstRecord converts it.
    var scalar: ?[]u8 = null;
    defer if (scalar) |bytes| allocator.free(bytes);
    if (std.mem.indexOfScalar(u8, input, 0xED) != null) {
        scalar = try allocator.dupe(u8, input);
        @import("infra").string.replaceLoneSurrogatesWtf8(scalar.?);
    }
    // Steps 1-2 and 5: the document's character encoding, and the parse.
    api_parser.parseURLInto(out, memory, scalar orelse input, base, documentEncoding(document)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    return true;
}

/// `document`'s document base URL (dom.document_internals.documentBaseURL)
/// parsed: the record its state keeps (`InternalState.parsed_base_url`),
/// parsed again only when the base URL's serialization is not the one it
/// was parsed from. Null when `document` is not a Document, or its base URL
/// does not parse - no base, as an unparsed base string gave.
///
/// Blink and WebKit keep the document base URL parsed for this
/// (Document::base_url_, which Document::CompleteURL resolves against, and
/// Document::m_baseURL, Document::encodingParseURL's): parsing it again on
/// every call made a hyperlink's URL getters cost time in proportion to the
/// document URL's length (queue 177: 12 ns per character on a.search; the
/// base parse was 41% of the getter with a 118-character URL).
fn parsedBaseUrl(document: *runtime.Instance) error{OutOfMemory}!?*const api_parser.URLRecord {
    const internal = document_internals.getInternal(document) orelse return null;
    const base = document_internals.documentBaseURL(document) orelse return null;
    if (internal.parsed_base_url) |parsed| {
        if (std.mem.eql(u8, parsed.key, base)) return if (parsed.record) |*record| record else null;
    }
    const parsed = try document_internals.ParsedBaseUrl.create(internal.allocator, base);
    if (internal.parsed_base_url) |old| old.destroy(internal.allocator);
    internal.parsed_base_url = parsed;
    return if (parsed.record) |*record| record else null;
}

/// `input` parsed against `base`, a serialized URL (empty: none), and
/// serialized: a url() of a style, whose base is its sheet's or its document's
/// base URL and in which no document's encoding has a say (CSS Values 4 4.5.1).
/// The base URL of the document of `of`, which nearly every style's base is, is
/// kept parsed. Native from end to end: a URL object was made for each url() of
/// a sheet, and its base parsed (GitHub #918). OWNED by `allocator`; null for
/// failure.
pub fn parseAndSerializeAgainst(allocator: std.mem.Allocator, of: *runtime.Instance, input: []const u8, base: []const u8) error{OutOfMemory}!?[]const u8 {
    var parsed: ?api_parser.URLRecord = null;
    defer if (parsed) |*record| record.deinit();
    const against: ?*const api_parser.URLRecord = against: {
        // An embedded image is absolute, and often long: it asks for no base.
        if (base.len == 0 or std.ascii.startsWithIgnoreCase(input, "data:")) break :against null;
        if (nodeDocumentOf(of)) |document| if (document_internals.documentBaseURL(document)) |kept| {
            if (std.mem.eql(u8, kept, base)) break :against try parsedBaseUrl(document);
        };
        parsed = try api_parser.parseBase(allocator, base);
        break :against if (parsed) |*record| record else null;
    };
    return api_parser.encodingParseAndSerializeAgainstRecord(allocator, input, against, sniffing.utf_8);
}

/// The document of `object` when that is a node (a Document its own), null for any other object.
pub fn nodeDocumentOf(object: *runtime.Instance) ?*runtime.Instance {
    const node = @import("instance_bridge.zig").getNodeBase(object) orelse return null;
    return if (node.node_type == @TypeOf(node.*).DOCUMENT_NODE) object else node.documentInstance();
}

/// `node`'s node document, or `node` when it is a Document.
fn nodeDocument(node: *runtime.Instance) *runtime.Instance {
    return (interfaces.Node.get_ownerDocument(node) catch null) orelse node;
}

/// "Encoding-parse-and-serialize a URL" given `input` with `node`'s node
/// document's character encoding, against `base` (a serialized URL; null:
/// none) rather than the document's base URL - the speculative HTML parser's
/// predicted base URL (HTML 13.2.8: a base element it met acts on its later
/// speculative fetches). OWNED by `allocator`; null for failure.
pub fn encodingParseAndSerializeAgainst(allocator: std.mem.Allocator, node: *runtime.Instance, input: []const u8, base: ?[]const u8) error{OutOfMemory}!?[]const u8 {
    return api_parser.encodingParseAndSerialize(allocator, input, base, documentEncoding(nodeDocument(node)));
}

/// "Encoding-parse-and-serialize a URL" given `input`, relative to a worker's
/// settings object: against its API base URL `api_base_url` (none when null,
/// or when it does not parse), the query encoded with its API URL character
/// encoding, which is UTF-8. The Worker and SharedWorker constructors' script
/// URL, when the outside settings are a worker's ("Let workerURL be the
/// result of encoding-parsing a URL given compliantScriptURL, relative to
/// outsideSettings"). OWNED by `allocator`; SyntaxError for failure.
pub fn encodingParseAndSerializeUtf8(allocator: std.mem.Allocator, input: []const u8, api_base_url: ?[]const u8) error{ SyntaxError, OutOfMemory }![]const u8 {
    return (try api_parser.encodingParseAndSerialize(allocator, input, api_base_url, sniffing.utf_8)) orelse error.SyntaxError;
}

/// Steps 1-2: the character encoding of `node`'s node document, UTF-8 when
/// its name is not an encoding's.
fn documentEncoding(document: *runtime.Instance) sniffing.Encoding {
    // BORROWED from the document, and read before anything can run that
    // changes it. It was the characterSet getter's copy, 724 of the 4,600
    // instructions of a read of `script.src` (lane bind621, GitHub #829).
    const name = document_internals.getEncoding(document) orelse return sniffing.utf_8;
    // As nearly every document's is, and as its name is written
    // (sniffing.canonicalName).
    if (std.mem.eql(u8, name, "UTF-8")) return sniffing.utf_8;
    return sniffing.lookup(name) orelse sniffing.utf_8;
}
