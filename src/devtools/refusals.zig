//! A request that a rule of the web's refused, and not the network (fetch.internal.Refusal), as a client is told of it (GitHub #1344):
//! what Network.loadingFailed says besides its error, and what the console of the page says of the rule.
//!
//! The words are Chrome's, which people and agents know and search for: Chromium 160.0.8195.19's third_party/blink/renderer/platform/loader/
//! cors/cors_error_string.cc, core/fetch/fetch_manager.cc and core/loader/mixed_content_checker.cc (BSD-3-Clause; THIRD_PARTY_NOTICES.md).
//! What it calls each kind of request is what it answered (wpt-results/lanes/cmds1/evidence/policies/cors-chrome160.txt). It leaves the
//! address of a redirect with a password out, which is said here without the password.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const fetch = @import("fetch");
const protocol = @import("protocol/root.zig");
const N = protocol.Network;
const L = protocol.Log;
const InternalRequest = fetch.internal.InternalRequest;
const Refusal = fetch.internal.Refusal;

/// What a client is told of a refusal.
pub const Told = struct {
    /// Network.loadingFailed's `blockedReason`, whose errorText is "", and nothing says that a resource failed to load: the rule's own
    /// word says it.
    blocked: ?N.BlockedReason = null,
    /// Of one that has an errorText all the same, which the log has too.
    error_text: ?[]const u8 = null,
    /// Its `corsErrorStatus`, for a rule of CORS.
    cors: ?N.CorsErrorStatus = null,
    /// What the console says; null for what it was told before: a policy's violation says itself (dom.console_messages).
    said: ?Said = null,

    pub const Said = struct { source: @FieldType(L.LogEntry, "source"), category: @FieldType(L.LogEntry, "category") = null, text: []const u8 };
};

/// What a client is told of `request`'s refusal, all in `arena`; `page` is the URL of the document whose request it is, "" for none.
pub fn of(arena: Allocator, request: *const InternalRequest, page: []const u8) error{OutOfMemory}!?Told {
    const refusal = request.refusal orelse return null;
    return switch (refusal.rule) {
        // (A navigation's error says it: net::ERR_BLOCKED_BY_CSP.)
        .csp => if (request.mode == .navigate) .{} else .{ .blocked = .csp },
        .mixed_content => .{ .blocked = .@"mixed-content", .said = .{
            .source = .security,
            .text = try std.fmt.allocPrint(arena, "Mixed Content: The page at '{s}' was loaded over HTTPS, but requested an insecure {s} '{s}'. This request has been blocked; the content must be served over HTTPS.", .{ page, insecureKindOf(request), request.currentUrl() }),
        } },
        .same_origin_mode => .{ .blocked = .origin, .said = try corsSaid(arena, request, refusal) },
        .corp_same_origin => .{ .blocked = .@"corp-not-same-origin", .error_text = "net::ERR_BLOCKED_BY_RESPONSE.NotSameOrigin" },
        .corp_same_site => .{ .blocked = .@"corp-not-same-site", .error_text = "net::ERR_BLOCKED_BY_RESPONSE.NotSameSite" },
        .corp_for_embedder => .{ .blocked = .@"corp-not-same-origin-after-defaulted-to-same-origin-by-coep", .error_text = "net::ERR_BLOCKED_BY_RESPONSE.NotSameOriginAfterDefaultedToSameOriginByCoep" },
        else => |rule| .{
            .cors = .{ .corsError = nameOf(rule, refusal.at_preflight), .failedParameter = try std.fmt.allocPrint(arena, "{f}", .{Hint{ .value = refusal.value }}) },
            .said = try corsSaid(arena, request, refusal),
        },
    };
}

/// Chrome's name of a rule of CORS.
fn nameOf(rule: Refusal.Rule, at_preflight: bool) N.CorsError {
    return switch (rule) {
        // These have a word of their own (`of`).
        .csp, .mixed_content, .same_origin_mode, .corp_same_origin, .corp_same_site, .corp_for_embedder => .DisallowedByMode,
        .no_cors_redirect_mode => .NoCorsRedirectModeNotFollow,
        .cors_scheme => .CorsDisabledScheme,
        .cors_origin_missing => if (at_preflight) .PreflightMissingAllowOriginHeader else .MissingAllowOriginHeader,
        .cors_origin_several => if (at_preflight) .PreflightMultipleAllowOriginValues else .MultipleAllowOriginValues,
        .cors_origin_invalid => if (at_preflight) .PreflightInvalidAllowOriginValue else .InvalidAllowOriginValue,
        .cors_origin_other => if (at_preflight) .PreflightAllowOriginMismatch else .AllowOriginMismatch,
        .cors_origin_wildcard => if (at_preflight) .PreflightWildcardOriginNotAllowed else .WildcardOriginNotAllowed,
        .cors_credentials => if (at_preflight) .PreflightInvalidAllowCredentials else .InvalidAllowCredentials,
        .cors_preflight_status => .PreflightInvalidStatus,
        .cors_preflight_redirect => .PreflightDisallowedRedirect,
        .cors_methods_invalid => .InvalidAllowMethodsPreflightResponse,
        .cors_headers_invalid => .InvalidAllowHeadersPreflightResponse,
        .cors_method => .MethodDisallowedByPreflightResponse,
        .cors_header => .HeaderDisallowedByPreflightResponse,
        .cors_redirect_credentials => .RedirectContainsCredentials,
    };
}

fn corsSaid(arena: Allocator, request: *const InternalRequest, refusal: Refusal) error{OutOfMemory}!Told.Said {
    var out: Writer.Allocating = .init(arena);
    // What the server was sent, "null" for a request that a redirect has made nobody's.
    const origin = try request.serializeOrigin(arena);
    write(&out.writer, request, refusal, origin) catch return error.OutOfMemory;
    return .{ .source = .javascript, .category = .cors, .text = try out.toOwnedSlice() };
}

fn write(w: *Writer, request: *const InternalRequest, refusal: Refusal, origin: []const u8) Writer.Error!void {
    const url = request.currentUrl();
    const by_fetch = request.initiator_type == .fetch;
    // fetch() is told by what it could not do.
    if (by_fetch) switch (refusal.rule) {
        .same_origin_mode => return w.print("Fetch API cannot load {s}. Request mode is \"same-origin\" but the URL's origin is not same as the request origin {s}.", .{ url, origin }),
        .no_cors_redirect_mode => return w.print("Fetch API cannot load {s}. Request mode is \"no-cors\" but the redirect mode is not \"follow\".", .{url}),
        .cors_scheme => return w.print("Fetch API cannot load {s}. URL scheme \"{s}\" is not supported.", .{ url, url[0 .. std.mem.indexOfScalar(u8, url, ':') orelse 0] }),
        else => {},
    };
    try w.print("Access to {s} at '{s}' ", .{ kindOf(request), url });
    if (!std.mem.eql(u8, request.getUrl(), url)) try w.print("(redirected from '{s}') ", .{request.getUrl()});
    try w.print("from origin '{s}' has been blocked by CORS policy: ", .{origin});
    if (refusal.at_preflight or refusal.rule == .cors_preflight_status or refusal.rule == .cors_preflight_redirect)
        try w.writeAll("Response to preflight request doesn't pass access control check: ");
    const hint: Hint = .{ .value = refusal.value };
    const correct = if (by_fetch) " Have the server send the header with a valid value." else "";
    const attribute = if (request.initiator_type == .xmlhttprequest) " The credentials mode of requests initiated by the XMLHttpRequest is controlled by the withCredentials attribute." else "";
    switch (refusal.rule) {
        // Told elsewhere (`of`).
        .csp, .mixed_content, .corp_same_origin, .corp_same_site, .corp_for_embedder => {},
        .same_origin_mode, .no_cors_redirect_mode => try w.writeAll("Cross origin requests are not allowed by request mode."),
        .cors_scheme => try w.writeAll("Cross origin requests are only supported for protocol schemes: data, http, https."),
        .cors_origin_missing => try w.writeAll("No 'Access-Control-Allow-Origin' header is present on the requested resource."),
        .cors_origin_several => try w.print("The 'Access-Control-Allow-Origin' header contains multiple values '{f}', but only one is allowed.{s}", .{ hint, correct }),
        .cors_origin_invalid => try w.print("The 'Access-Control-Allow-Origin' header contains the invalid value '{f}'.{s}", .{ hint, correct }),
        .cors_origin_other => try w.print("The 'Access-Control-Allow-Origin' header has a value '{f}' that is not equal to the supplied origin.{s}", .{ hint, correct }),
        .cors_origin_wildcard => try w.print("The value of the 'Access-Control-Allow-Origin' header in the response must not be the wildcard '*' when the request's credentials mode is 'include'.{s}", .{attribute}),
        .cors_credentials => try w.print("The value of the 'Access-Control-Allow-Credentials' header in the response is '{f}' which must be 'true' when the request's credentials mode is 'include'.{s}", .{ hint, attribute }),
        .cors_preflight_status => try w.writeAll("It does not have HTTP ok status."),
        .cors_preflight_redirect => try w.writeAll("Redirect is not allowed for a preflight request."),
        .cors_methods_invalid => try w.writeAll("Cannot parse Access-Control-Allow-Methods response header field in preflight response."),
        .cors_headers_invalid => try w.writeAll("Cannot parse Access-Control-Allow-Headers response header field in preflight response."),
        .cors_method => try w.print("Method {f} is not allowed by Access-Control-Allow-Methods in preflight response.", .{hint}),
        .cors_header => try w.print("Request header field {f} is not allowed by Access-Control-Allow-Headers in preflight response.", .{hint}),
        .cors_redirect_credentials => try w.print("Redirect location '{f}' contains a username and password, which is disallowed for cross-origin requests.", .{hint}),
    }
}

/// What Chrome calls a request, by what it is for and what makes it.
fn kindOf(request: *const InternalRequest) []const u8 {
    return switch (request.destination) {
        .image => "image",
        .style => "CSS stylesheet",
        .font => "font",
        .script, .json, .text, .worker, .sharedworker, .serviceworker, .audioworklet, .paintworklet => "script",
        .audio => "audio",
        .video => "video",
        .track => "text track",
        .manifest => "manifest",
        .xslt => "XSL stylesheet",
        .empty => switch (request.initiator_type orelse .other) {
            .fetch => "fetch",
            .xmlhttprequest => "XMLHttpRequest",
            .link => if (request.initiator == .prefetch) "link prefetch resource" else "link element resource",
            else => "resource",
        },
        else => "resource",
    };
}

/// What the rule of mixed content calls it (mixed_content_checker.cc, RequestContextName).
fn insecureKindOf(request: *const InternalRequest) []const u8 {
    return switch (request.destination) {
        .style => "stylesheet",
        .frame, .iframe => "frame",
        .object, .embed => "plugin resource",
        .worker => "Worker script",
        .sharedworker => "Shared Worker script",
        .serviceworker => "Service Worker script",
        .audio => "audio file",
        .empty => if (request.is_event_source) "EventSource endpoint" else switch (request.initiator_type orelse .other) {
            .xmlhttprequest => "XMLHttpRequest endpoint",
            .beacon => "Beacon endpoint",
            .ping => "hyperlink auditing endpoint",
            else => "resource",
        },
        else => kindOf(request),
    };
}

/// What a server said, printable: a header may have any byte.
const Hint = struct {
    value: []const u8,

    pub fn format(self: Hint, w: *Writer) Writer.Error!void {
        for (self.value) |byte| if (std.ascii.isPrint(byte)) try w.writeByte(byte) else try w.print("\\u{X:0>4}", .{byte});
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const Asked = struct {
    url: []const u8 = "https://b.test/x",
    by: fetch.internal.request.InitiatorType = .fetch,
    destination: fetch.internal.request.Destination = .empty,
    moved_to: ?[]const u8 = null,
    rule: Refusal.Rule,
    value: []const u8 = "",
    at_preflight: bool = false,
};

fn expect(asked: Asked, name: ?N.CorsError, parameter: []const u8, text: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const request = try InternalRequest.init(testing.allocator, asked.url);
    defer request.deinit();
    try request.setOrigin("https://a.test");
    request.initiator_type = asked.by;
    request.destination = asked.destination;
    if (asked.moved_to) |url| try request.addUrl(url);
    request.refuse(asked.rule, asked.value);
    request.refusal.?.at_preflight = asked.at_preflight;
    const told = (try of(arena_state.allocator(), request, "https://a.test/p")).?;
    try testing.expectEqualStrings(text, told.said.?.text);
    try testing.expectEqual(name, if (told.cors) |cors| cors.corsError else null);
    if (told.cors) |cors| try testing.expectEqualStrings(parameter, cors.failedParameter);
}

test "a refusal in Chrome's words: the kind of request, its address and where it came from, and the rule" {
    const from = " from origin 'https://a.test' has been blocked by CORS policy: ";
    const missing = "No 'Access-Control-Allow-Origin' header is present on the requested resource.";
    try expect(.{ .rule = .cors_origin_missing }, .MissingAllowOriginHeader, "", "Access to fetch at 'https://b.test/x'" ++ from ++ missing);
    try expect(.{ .rule = .cors_origin_missing, .by = .css, .destination = .font, .at_preflight = true }, .PreflightMissingAllowOriginHeader, "", "Access to font at 'https://b.test/x'" ++ from ++ "Response to preflight request doesn't pass access control check: " ++ missing);
    // A redirect from one other origin to a third makes the request nobody's: its server is sent "null".
    try expect(.{ .rule = .cors_origin_other, .moved_to = "https://c.test/y", .value = "https://a.test" }, .AllowOriginMismatch, "https://a.test", "Access to fetch at 'https://c.test/y' (redirected from 'https://b.test/x') from origin 'null' has been blocked by CORS policy: The 'Access-Control-Allow-Origin' header has a value 'https://a.test' that is not equal to the supplied origin. Have the server send the header with a valid value.");
    // No byte of a header breaks the message, which is JSON to a client.
    try expect(.{ .rule = .cors_origin_invalid, .by = .xmlhttprequest, .value = "http://\xfcber.example\x01" }, .InvalidAllowOriginValue, "http://\\u00FCber.example\\u0001", "Access to XMLHttpRequest at 'https://b.test/x'" ++ from ++ "The 'Access-Control-Allow-Origin' header contains the invalid value 'http://\\u00FCber.example\\u0001'.");
    try expect(.{ .rule = .cors_credentials, .by = .xmlhttprequest }, .InvalidAllowCredentials, "", "Access to XMLHttpRequest at 'https://b.test/x'" ++ from ++ "The value of the 'Access-Control-Allow-Credentials' header in the response is '' which must be 'true' when the request's credentials mode is 'include'. The credentials mode of requests initiated by the XMLHttpRequest is controlled by the withCredentials attribute.");
    try expect(.{ .rule = .cors_scheme, .by = .xmlhttprequest, .url = "mine:thing" }, .CorsDisabledScheme, "", "Access to XMLHttpRequest at 'mine:thing'" ++ from ++ "Cross origin requests are only supported for protocol schemes: data, http, https.");
    try expect(.{ .rule = .no_cors_redirect_mode }, .NoCorsRedirectModeNotFollow, "", "Fetch API cannot load https://b.test/x. Request mode is \"no-cors\" but the redirect mode is not \"follow\".");
    try expect(.{ .rule = .same_origin_mode, .by = .script, .destination = .worker }, null, "", "Access to script at 'https://b.test/x'" ++ from ++ "Cross origin requests are not allowed by request mode.");
    try expect(.{ .rule = .mixed_content, .by = .img, .destination = .image, .url = "http://b.test/x.png" }, null, "", "Mixed Content: The page at 'https://a.test/p' was loaded over HTTPS, but requested an insecure image 'http://b.test/x.png'. This request has been blocked; the content must be served over HTTPS.");
    try expect(.{ .rule = .mixed_content, .by = .xmlhttprequest, .url = "http://b.test/x" }, null, "", "Mixed Content: The page at 'https://a.test/p' was loaded over HTTPS, but requested an insecure XMLHttpRequest endpoint 'http://b.test/x'. This request has been blocked; the content must be served over HTTPS.");
}
