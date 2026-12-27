//! Crane's private content method (GitHub #465, [ruling md1-1] Q1):
//! `Crane._craneDumpDocument`, the page's document - or one node's subtree -
//! dumped by the HTML engine (html.document_dump) as Markdown or HTML, for
//! Crane's in-process MCP server's `get_page_markdown`.
//!
//! Local-only, as the Input._crane* methods are ([ruling mcp4-8]): only
//! the MCP server's in-process session link (`SessionLink.is_local`) is
//! answered; an external WebSocket or pipe client gets the standard
//! method-not-found (-32601), so Crane's CDP surface stays Chrome's. Why a
//! method at all: the MCP server reaches pages only over CDP (design
//! tmp/plans/mcp1-design.md 2.1), and Chrome has no method that returns a
//! page as Markdown - chrome-devtools-mcp has no such tool either.
//!
//! Params: `format` ("markdown" | "html" | "links", default markdown), `mode` ("raw" |
//! "fit"), `links` ("inline" | "references" | "none"), `images` ("keep" |
//! "alt" | "none"), `backendNodeId` (dump that node's subtree), `selector`
//! (the first element it matches, within the node or the document),
//! `maxBytes` (a soft cap), `withFrames` (frames' documents too). Result:
//! `{text, truncated, fellBackToRaw, url, title}` - the URL and title of the
//! document the dumped node is in. Answers MCP get_page_markdown (markdown)
//! and list_page_links (links, [ruling md1-6]).
//!
//! And `Crane._craneServedMarkdown`, for `crane --html-dump=markdown` of a page that has a process
//! of its own (tools/dump_client.zig, GitHub #691): what the server gave as Markdown, which is
//! printed as it is. No params. Result: `{url, contentType, text, alternate}` - the text of
//! a text/plain or text/markdown document, or null, and the URL of the Markdown version that
//! the page links to, or null.

const std = @import("std");
const html = @import("html");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const PageSession = @import("../page_session.zig").PageSession;
const json_rpc = @import("../json_rpc.zig");
const dispatch_mod = @import("../dispatch.zig");
const dom_domain = @import("dom.zig");

const document_dump = html.document_dump;
/// The domain's other method, and its event (GitHub #1494).
const document_watch = @import("document_watch.zig");
/// And the one of WebDriver's sessions (GitHub #691).
const crane_webdriver = @import("crane_webdriver.zig");

pub const State = struct {
    watch: document_watch.State = .{},
    webdriver: crane_webdriver.State = .{},
};

pub fn sessionEnded(session: *PageSession) void {
    crane_webdriver.sessionEnded(session);
    document_watch.sessionEnded(session);
}

pub const method = "Crane._craneDumpDocument";
pub const served_method = "Crane._craneServedMarkdown";

pub fn dispatchRaw(session: *PageSession, raw_method: []const u8, raw: []const u8) bool {
    if (!session.link.is_local) return false;
    const Which = enum { dump, served, watch, webdriver };
    const which: Which = if (std.mem.eql(u8, raw_method, crane_webdriver.method)) .webdriver else if (std.mem.eql(u8, raw_method, document_watch.method)) .watch else if (std.mem.eql(u8, raw_method, method)) .dump else if (std.mem.eql(u8, raw_method, served_method)) .served else return false;
    var arena_state = std.heap.ArenaAllocator.init(session.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parsed = json_rpc.parse(arena, raw) catch {
        dispatch_mod.sendError(session.link, null, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
        return true;
    };
    const cmd = switch (parsed) {
        .failure => |f| {
            dispatch_mod.sendError(session.link, f.id, @backingInt(f.code), f.message, null);
            return true;
        },
        .command => |c| c,
    };
    const result = (switch (which) {
        .webdriver => if (crane_webdriver.command(session, arena, cmd.id, cmd.params)) return true else |err| @as(anyerror![]const u8, err),
        .watch => watchDocument(session, cmd.params),
        .dump => dumpDocument(session, arena, cmd.params),
        .served => servedMarkdown(session, arena),
    }) catch |err| {
        const code: i32 = if (err == error.Protocol) session.failure.code else @backingInt(json_rpc.Code.server_error);
        const message: []const u8 = if (err == error.Protocol and session.failure.len != 0) session.failure.message() else switch (err) {
            error.NoMatch => "No element matches the selector",
            error.InvalidSelector => "The selector is not a valid CSS selector",
            error.NoDocument => "Document is not available",
            else => @errorName(err),
        };
        dispatch_mod.sendError(session.link, cmd.id, code, message, null);
        session.failure.len = 0;
        return true;
    };
    const reply = json_rpc.encodeRawResult(session.link.allocator, cmd.id, result, session.link.sessionId()) catch return true;
    session.link.send(reply);
    return true;
}

fn stringParam(params: std.json.Value, key: []const u8) ?[]const u8 {
    if (params != .object) return null;
    const v = params.object.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn boolParam(params: std.json.Value, key: []const u8) bool {
    if (params != .object) return false;
    const v = params.object.get(key) orelse return false;
    return v == .bool and v.bool;
}

fn intParam(params: std.json.Value, key: []const u8) ?i64 {
    if (params != .object) return null;
    const v = params.object.get(key) orelse return null;
    return switch (v) {
        .integer => |i| i,
        .float => |f| if (f == @floor(f) and @abs(f) < 9.0e15) std.math.lossyCast(i64, f) else null,
        else => null,
    };
}

/// An enum parameter by its name, or `default` when absent; an unknown
/// name is the protocol's "Invalid parameters".
fn enumParam(session: *PageSession, comptime E: type, params: std.json.Value, key: []const u8, default: E) !E {
    const name = stringParam(params, key) orelse return default;
    return std.meta.stringToEnum(E, name) orelse return session.fail("Invalid parameters");
}

/// `Crane._craneWatchDocument`.
fn watchDocument(session: *PageSession, params: std.json.Value) ![]const u8 {
    var on: std.EnumSet(document_watch.What) = .empty;
    for (std.enums.values(document_watch.What)) |what| if (boolParam(params, @tagName(what))) on.insert(what);
    try document_watch.watch(session, on);
    return "{}";
}

/// `Crane._craneServedMarkdown`.
fn servedMarkdown(session: *PageSession, arena: std.mem.Allocator) ![]const u8 {
    const document = dom_domain.topDocument(session) orelse return session.fail("Document is not available");
    var content_type = try interfaces.Document.get_contentType(document);
    defer content_type.deinit(document.ctx.allocator);
    const url = try interfaces.Document.get_URL(document);
    defer document.ctx.allocator.free(url);
    var out: std.Io.Writer.Allocating = .init(arena);
    try std.json.Stringify.value(.{
        .url = url,
        .contentType = content_type.asSlice(),
        .text = try document_dump.plainText(arena, document),
        .alternate = try document_dump.markdownAlternate(arena, document),
    }, .{}, &out.writer);
    return out.written();
}

/// The dump's result object, as JSON text in `arena`.
fn dumpDocument(session: *PageSession, arena: std.mem.Allocator, params: std.json.Value) ![]const u8 {
    const document = dom_domain.topDocument(session) orelse return session.fail("Document is not available");
    var request: document_dump.Request = .{
        .format = try enumParam(session, document_dump.Format, params, "format", .markdown),
        .selector = stringParam(params, "selector"),
        .with_frames = boolParam(params, "withFrames"),
        .markdown = .{
            .mode = try enumParam(session, document_dump.markdown.Mode, params, "mode", .raw),
            .links = try enumParam(session, document_dump.markdown.Links, params, "links", .@"inline"),
            .images = try enumParam(session, document_dump.markdown.Images, params, "images", .keep),
        },
    };
    if (intParam(params, "maxBytes")) |max| {
        if (max <= 0) return session.fail("maxBytes must be a positive integer");
        request.max_bytes = std.math.lossyCast(usize, max);
    }
    var owner = document;
    if (intParam(params, "backendNodeId")) |id| {
        const node = try dom_domain.nodeNamed(session, null, id, null);
        request.root = node;
        if (node != document) owner = (try interfaces.Node.get_ownerDocument(node)) orelse document;
    }
    var dump = try document_dump.dump(session.allocator, owner, request);
    defer dump.deinit(session.allocator);
    const url = try interfaces.Document.get_URL(owner);
    defer owner.ctx.allocator.free(url);
    var title = try interfaces.Document.get_title(owner);
    defer title.deinit(owner.ctx.allocator);
    var out: std.Io.Writer.Allocating = .init(arena);
    try std.json.Stringify.value(.{
        .text = dump.text,
        .truncated = dump.truncated,
        .fellBackToRaw = dump.fell_back_to_raw,
        .url = url,
        .title = title.asSlice(),
    }, .{}, &out.writer);
    return out.written();
}
