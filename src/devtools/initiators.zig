//! What asked for a request, in Network.requestWillBeSent's `initiator` (GitHub #1556): the script that runs, by its stack; the place in
//! the document that its parser has come to; the style sheet that names a file; the module that imports another. It is what a client
//! says who loaded a tracker with, or why a file is asked for twice. As Chrome 160 says it, asked by
//! wpt-results/lanes/cmds1/t62-asked/evidence/initiator.py.
//!
//! Asked only where a client has the Network domain on, as the request begins: that is while the script that asks for it runs, and
//! while the parser stands behind the tag that does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const html = @import("html");
const dom = @import("dom");
const fetch = @import("fetch");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const protocol = @import("protocol/root.zig");
const frames = @import("frames.zig");
const log_domain = @import("domains/log.zig");
const fetch_observer = @import("fetch_observer.zig");
const BrowserSide = @import("browser_side.zig").BrowserSide;
const WorkerRelay = @import("worker_relay.zig").WorkerRelay;

const InternalRequest = fetch.internal.InternalRequest;
const N = protocol.Network;

/// How many calls of a script's stack are told (V8Inspector::captureStackTrace's own bound).
const most_calls = 200;

/// Of a request of `who`'s page, whose document is at `document_url`. `redirected`: it is the next one behind a redirect, which the
/// server asked for.
pub fn ofPage(side: *BrowserSide, arena: Allocator, who: fetch_observer.Attribution, request: *const InternalRequest, document_url: []const u8, redirected: bool) N.Initiator {
    if (request.is_favicon or redirected) return .{ .type = .other };
    const sheet = styleSheetOf(request);
    // A style element's sheet has its document's address, and its files are the document's.
    if (sheet) |url| if (!std.mem.eql(u8, url, document_url)) return switch (request.destination) {
        // An `@import` is told of by its place too, which Chrome has as the sheet's first.
        .style => .{ .type = .parser, .url = url, .lineNumber = 0, .columnNumber = 0 },
        else => .{ .type = .parser, .url = url },
    };
    if (sheet == null) {
        if (log_domain.runningStack(side, arena, most_calls)) |stack| return .{ .type = .script, .stack = stack };
        if (ofModule(request)) |its| return its;
    }
    const document, const url = if (request.mode == .navigate)
        containerOf(side, arena, who, request) orelse return .{ .type = .other }
    else
        .{ who.document orelse return ofNobody(request), document_url };
    const at = place: {
        if (request.asked_at) |asked| break :place switch (asked) {
            .place => |its| engine.SourcePosition{ .line = its.line, .column = its.column },
            .offset => |offset| html.script_element.positionAt(document, offset),
        };
        break :place html.script_element.parserPosition(document);
    } orelse return if (sheet != null or isLoading(document)) .{ .type = .parser, .url = url } else ofNobody(request);
    return .{ .type = .parser, .url = url, .lineNumber = @floatFromInt(at.line -| 1), .columnNumber = @floatFromInt(at.column -| 1) };
}

/// Whether what `document` asks for is still what its parser has found, at the end of it too.
fn isLoading(document: *runtime.Instance) bool {
    return (interfaces.Document.get_readyState(document) catch return false) != ._complete_;
}

/// Of a request of a worker's.
pub fn ofWorker(relay: *WorkerRelay, arena: Allocator, request: *const InternalRequest, redirected: bool) N.Initiator {
    if (redirected) return .{ .type = .other };
    if (relay.runtime.realm) |realm| if (realm.agent) |agent| if (log_domain.stackOf(agent, arena, most_calls)) |stack| return .{ .type = .script, .stack = stack };
    return ofModule(request) orelse .{ .type = .script };
}

/// The address of the style sheet that names the file `request` is for: that of the document for a style element's.
fn styleSheetOf(request: *const InternalRequest) ?[]const u8 {
    switch (request.destination) {
        .font, .image, .style => {},
        else => return null,
    }
    if (request.initiator_type) |t| if (t != .css) return null;
    return switch (request.referrer) {
        .url => |url| url,
        else => null,
    };
}

/// A module that another one imports: that one, by its address.
fn ofModule(request: *const InternalRequest) ?N.Initiator {
    if (request.destination != .script or request.mode != .cors or request.initiator_type != .script) return null;
    return switch (request.referrer) {
        .url => |url| .{ .type = .script, .url = url },
        else => null,
    };
}

/// The document of the frame's container, and its URL, for a frame's own request that the container's document asked for.
fn containerOf(side: *BrowserSide, arena: Allocator, who: fetch_observer.Attribution, request: *const InternalRequest) ?struct { *runtime.Instance, []const u8 } {
    if (request.initiator_type == null) return null;
    const navigables = dom.browser_state.existingNavigablesIn((side.browser orelse return null).scope) orelse return null;
    const frame = navigables.byId(who.frame) orelse return null;
    const document = frames.documentOf(frame.parent orelse return null) orelse return null;
    return .{ document, frames.documentUrl(arena, document) catch return null };
}

/// Neither a script nor a parser is at work: a script asked for what it asks for by itself, and an element asked later than it was
/// told to.
fn ofNobody(request: *const InternalRequest) N.Initiator {
    if (request.parser_metadata == .parser_inserted) return .{ .type = .parser };
    return .{ .type = if (request.initiator_type) |t| switch (t) {
        .fetch, .xmlhttprequest, .beacon, .script => .script,
        else => .other,
    } else .other };
}
