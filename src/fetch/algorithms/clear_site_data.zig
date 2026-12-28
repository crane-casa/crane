//! Clear Site Data: the `Clear-Site-Data` response header, as fetch parses
//! it (4.1 Parsing) and acts on it (4.2 "clear site data for response"),
//! which HTTP-network fetch runs for a response from the network when the
//! request includes credentials (3.2 Fetch Integration; http_fetch.zig,
//! after step 16's `Set-Cookie`).
//!
//! Fetch knows no storage but the cookie jar that the request carries, whose
//! cookies of the site it takes out itself. The rest is the request's
//! Browser's: the request carries its Browser's network context
//! (`InternalRequest.network`), and the Browser gave its context a
//! `Clearer` before any realm existed (src/browser/clear_site_data.zig) -
//! Chromium's shape, where the network service hands the header to its
//! NetworkContextClient (OnClearSiteData) and the browser's
//! ClearSiteDataHandler clears each storage
//! (content/browser/browsing_data/clear_site_data_handler.cc). It runs on
//! the fetching thread before the response is returned: "data MUST be
//! cleared before rendering the response to the user".
//!
//! Only HTTP-network fetch runs it, so a response a service worker makes
//! never clears anything (5.2), and a service worker's own update fetch does
//! (1.1.4's kill switch).
//!
//! Spec: https://w3c.github.io/webappsec-clear-site-data/

const std = @import("std");
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const cookies = @import("cookies.zig");
const HeaderList = @import("../internal/header_list.zig").HeaderList;
const InternalRequest = @import("../internal/request.zig").InternalRequest;
const NetworkContext = @import("../network/network_context.zig").NetworkContext;
const mixed_content = @import("../mixed_content.zig");
const origins = @import("../internal/origins.zig");

/// The header's name.
pub const header_name = "Clear-Site-Data";

/// 4.1's list of types, as a set (each is appended at most once in effect:
/// 4.2 switches on each and clearing twice is clearing once).
pub const Types = packed struct {
    cache: bool = false,
    cookies: bool = false,
    storage: bool = false,
    execution_contexts: bool = false,
    client_hints: bool = false,

    pub fn isEmpty(self: Types) bool {
        return !(self.cache or self.cookies or self.storage or self.execution_contexts or self.client_hints);
    }
};

/// Whose data a response clears: its origin's, as far as that was kept where the response was fetched. BORROWED for a call.
pub const Site = struct {
    /// The response URL's origin, serialized: a tuple origin.
    origin: []const u8,
    /// The partition of it: the site at the top of the page that fetched, and whether a frame of another site is around, or the origin is of
    /// another itself. The browsers clear no other: a site cannot reach, from a frame in somebody's page, what its own pages keep, and so
    /// leaves no mark that a third could read (Chromium ClearSiteDataHandler's storage_key_ and cookie_partition_key_; Gecko ClearSiteData::
    /// ClearDataFromPrincipal, whose principal has the partition; WebKit processClearSiteDataHeader's ClientOrigin). Null below no site, an
    /// opaque origin: nothing is kept there.
    partition: ?cookiestore.PartitionKey,
    /// The address of the request that the response answers, never followed: its answer goes into the HTTP cache after the clearing
    /// (`HttpCache.clearOrigin`). 0: no request's.
    writer: usize = 0,
};

/// What a Browser clears for a site: 4.2 steps 4-6 but the cookies, which the
/// request's own jar has, for `types` (never empty). Runs on
/// the fetching thread, whichever of the Browser's threads
/// that is; it may only change shared state under that state's own lock and
/// queue what a realm must see as a task of that realm.
pub const Clearer = struct {
    context: *anyopaque,
    clear: *const fn (context: *anyopaque, site: Site, types: Types) void,
};

/// 4.1 "parse response's Clear-Site-Data header", over a response's header
/// list `headers`.
///
/// The spec extracts the header list values (Fetch), which fails - and
/// clears nothing - when an element is not a quoted-string. The browsers
/// match each comma-separated element on its own and ignore what they do
/// not know, malformed or not: Chrome ClearSiteDataHandler::ParseHeader
/// (net::ClearSiteDataHeaderContents splits on ',' and trims; each element
/// is compared with its quotes, "Unrecognized type" skipped), Firefox
/// ClearSiteData::ParseHeader (nsCCharSeparatedTokenizer on ',', whitespace
/// stripped, EqualsLiteral("\"storage\"")...), WebKit
/// parseClearSiteDataHeader in HTTPParsers.cpp (split(','), trimmed, compared
/// with "\"storage\""_s...; unknown values skipped). No newer spec is
/// involved: golden rule 2, the browsers (all three). Matching is exact and
/// case-sensitive in all three.
pub fn parseHeader(headers: *const HeaderList) Types {
    return parseFields(headers.iterator());
}

/// `parseHeader` over a response's fields, each with a `name` and a `value`.
fn parseFields(fields: anytype) Types {
    // 1. Let types be an empty list.
    var types: Types = .{};
    // 2-3. Each `Clear-Site-Data` header's value, in order - several header
    // lines combine, as a header list's values do.
    for (fields) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, header_name)) continue;
        var elements = std.mem.splitScalar(u8, header.value, ',');
        while (elements.next()) |raw| {
            // 4. For each type, the first matching statement.
            const element = std.mem.trim(u8, raw, " \t");
            if (std.mem.eql(u8, element, "\"cache\"")) {
                types.cache = true;
                types.client_hints = true;
            } else if (std.mem.eql(u8, element, "\"cookies\"")) {
                types.cookies = true;
                types.client_hints = true;
            } else if (std.mem.eql(u8, element, "\"storage\"")) {
                types.storage = true;
            } else if (std.mem.eql(u8, element, "\"executionContexts\"")) {
                types.execution_contexts = true;
            } else if (std.mem.eql(u8, element, "\"clientHints\"")) {
                types.client_hints = true;
            } else if (std.mem.eql(u8, element, "\"*\"")) {
                types = .{ .cache = true, .cookies = true, .storage = true, .client_hints = true, .execution_contexts = true };
            }
            // Anything else: an unknown type, ignored.
        }
    }
    // 5. Return types.
    return types;
}

/// 4.2 "clear site data for response", for the response to `request` whose
/// header list is `headers`: the request's jar and its Browser's `Clearer`
/// clear steps 4-6 for the response URL's origin.
///
/// In a page's process the browser's has cleared the cookies, the passwords and the HTTP
/// cache by now (network/relay.zig, `clearSiteDataFor`), and this one what else it keeps.
pub fn clearSiteDataForResponse(allocator: Allocator, request: *const InternalRequest, headers: *const HeaderList) Allocator.Error!void {
    const network = request.network;
    const is_here = network == null or network.?.channel == null;
    return clearSiteDataFor(allocator, &.of(request), headers.iterator(), if (is_here) request.cookie_jar else null, network, @intFromPtr(request));
}

/// The same, for a request of which `facts` are true (cookies.zig), and `fields` those of its
/// response; `writer` is `Site.writer`.
pub fn clearSiteDataFor(allocator: Allocator, facts: *const cookies.Facts, fields: anytype, jar: ?*cookiestore.CookieJar, network_context: ?*NetworkContext, writer: usize) Allocator.Error!void {
    const response_url = facts.currentUrl();
    // 1. If response's url is not an a priori authenticated URL, then
    // break. (Chrome checks network::IsUrlPotentiallyTrustworthy, WebKit
    // shouldTreatAsPotentiallyTrustworthy: the same answer for every URL
    // HTTP-network fetch sees.)
    if (!try mixed_content.isAPrioriAuthenticated(allocator, response_url)) return;
    // 2. Let types be the result of parsing response's Clear-Site-Data
    // header. Nothing recognized: nothing to clear (Chrome's ParseHeader
    // returns false, "No recognized types specified").
    const types = parseFields(fields);
    if (types.isEmpty()) return;
    // 3. Let origin be response's url's origin. An opaque one names no
    // storage (Chrome: "Not supported for unique origins").
    const origin = try origins.serializedOriginOf(allocator, response_url);
    defer allocator.free(origin);
    if (std.mem.eql(u8, origin, "null")) return;
    var partition = cookies.partitionBy(allocator, facts) catch return error.OutOfMemory;
    defer if (partition) |*own| own.deinit();
    // A request that nobody's page made, a Browser's own, has no site above it but its origin's.
    if (partition == null and facts.top_level_site == null)
        partition = .{ .top_level_site = (cookiestore.siteOf(allocator, response_url) catch return error.OutOfMemory) orelse return, .allocator = allocator };
    // 4-6. Prepare, clear each type, reload: the cookies (4.2.4 steps 1 to 3, of the jar that
    // the request is sent with) and the passwords here, the rest the Browser's.
    if (types.cookies) if (jar) |its| {
        _ = cookiestore.clearSiteCookies(allocator, its, response_url, partition) catch return error.OutOfMemory;
    };
    const network = network_context orelse return;
    if (types.cookies) if (partition) |own| try network.auth_entries.removeSite(own.top_level_site, response_url);
    const clearer = network.site_data orelse return;
    clearer.clear(clearer.context, .{ .origin = origin, .partition = partition, .writer = writer }, types);
}
