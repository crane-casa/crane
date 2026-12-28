//! HTML's link types "preconnect" (4.6.8.18) and "dns-prefetch" (4.6.8.5): a page names a site that it will ask for something soon. A link element and the
//! speculative parser both follow them.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const fetch = @import("fetch");
const csp = @import("csp");
const script_request = @import("script_request.zig");

pub const Hint = @import("link_types.zig").Hint;

const log = std.log.scoped(.link_hints);

/// "Preconnect", or "dns-prefetch"'s steps, for `url`, serialized, of `document`. `policies`: the contents of meta elements with a Content-Security-Policy that
/// the document does not have yet, as the speculative parser is ahead of it.
pub fn follow(document: *runtime.Instance, hint: Hint, url: []const u8, cors: script_request.CorsSetting, policies: []const []const u8) void {
    start(document, hint, url, cors, policies) catch |err| log.debug("{t} of {s}: {t}", .{ hint, url, err });
}

fn start(document: *runtime.Instance, hint: Hint, url: []const u8, cors: script_request.CorsSetting, policies: []const []const u8) !void {
    // Step 4.
    if (!std.ascii.startsWithIgnoreCase(url, "http:") and !std.ascii.startsWithIgnoreCase(url, "https:")) return;
    const fetches = dom.agent_fetches.of(document.ctx) orelse return;
    const allocator = document.ctx.allocator;
    const request = try fetch.internal.InternalRequest.init(allocator, url);
    defer request.deinit();
    script_request.createPotentialCorsRequest(request, .empty, cors);
    // Step 5, the network partition key, is its client's.
    try script_request.populateRequestFromClient(request, document.ctx);
    // No request, no report of one.
    request.csp_violation_reporter = null;
    switch (request.policy_container) {
        .container => |*container| for (policies) |content| csp.integration.enforceMetaPolicy(&container.csp_list, content, null, null),
        .client => {},
    }
    // Steps 6 to 8.
    try fetch.algorithms.early_connection.start(allocator, request, fetches, switch (hint) {
        .preconnect => .connection,
        .dns_prefetch => .lookup,
    });
}
