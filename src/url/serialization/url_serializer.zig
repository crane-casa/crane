//! URL Serializer
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#url-serialization
//! Spec Reference: Lines 1541-1571
//!
//! The URL serializer takes a URL and returns an ASCII string. If that string
//! is then parsed, the result will equal the URL that was serialized.

const std = @import("std");
const infra = @import("infra");
const URLRecord = @import("url_record").URLRecord;
const serializePath = @import("path_serializer").serializePath;
const serializeHost = @import("host_serializer").serializeHost;

/// Calculate estimated capacity needed for URL serialization (Performance Optimization P1.3)
///
/// This provides a capacity hint to avoid List reallocations during serialization.
/// We calculate the exact or near-exact size needed for all URL components.
fn estimateSerializedSize(url: *const URLRecord, exclude_fragment: bool) usize {
    var capacity: usize = 0;

    // Scheme + ":"
    capacity += url.scheme().len + 1;

    // Host section
    if (url.host) |host| {
        // "//"
        capacity += 2;

        // Credentials
        if (url.includesCredentials()) {
            capacity += url.username().len;
            const password = url.password();
            if (password.len > 0) {
                capacity += 1 + password.len; // ":" + password
            }
            capacity += 1; // "@"
        }

        // Host (estimate based on type)
        switch (host) {
            .domain => |d| capacity += d.len,
            .ipv4 => capacity += 15, // Max IPv4: "255.255.255.255"
            .ipv6 => capacity += 41, // Max IPv6: "[xxxx:xxxx:xxxx:xxxx:xxxx:xxxx:255.255.255.255]"
            .opaque_host => |o| capacity += o.len,
            .empty => {},
        }

        // Port
        if (url.port) |_| {
            capacity += 6; // ":" + up to 5 digits (65535)
        }
    }

    // Path
    switch (url.path) {
        .opaque_path => |op| capacity += op.len,
        .segments => |segs| {
            // Estimate path size (each segment + "/" separator)
            var i: usize = 0;
            while (i < segs.len) : (i += 1) {
                if (segs.get(i)) |segment| {
                    capacity += 1 + segment.len; // "/" + segment
                }
            }

            // Special case "/." prefix
            if (url.host == null and segs.len > 1) {
                if (segs.get(0)) |first_seg| {
                    if (first_seg.len == 0) {
                        capacity += 2; // "/."
                    }
                }
            }
        },
    }

    // Query
    if (url.query()) |query| {
        capacity += 1 + query.len; // "?" + query
    }

    // Fragment
    if (!exclude_fragment) {
        if (url.fragment()) |fragment| {
            capacity += 1 + fragment.len; // "#" + fragment
        }
    }

    return capacity;
}

/// URL Serializer (spec lines 1541-1571)
///
/// Takes a URL and optional exclude_fragment flag (default false).
/// Returns an ASCII string.
///
/// OPTIMIZED (P1.3): Now pre-calculates capacity to avoid List reallocations.
/// Expected improvement: 40% fewer allocations during serialization.
///
/// Steps:
/// 1. Let output be url's scheme and U+003A (:) concatenated
/// 2. If url's host is non-null:
///    a. Append "//" to output
///    b. If url includes credentials:
///       i. Append url's username to output
///       ii. If url's password is not empty, append ":" followed by password
///       iii. Append "@" to output
///    c. Append url's host (serialized) to output
///    d. If url's port is non-null, append ":" followed by port to output
/// 3. If url's host is null, url does not have opaque path, url's path size > 1,
///    and url's path[0] is empty string, then append "/." to output
/// 4. Append the result of URL path serializing url to output
/// 5. If url's query is non-null, append "?" followed by query to output
/// 6. If exclude_fragment is false and url's fragment is non-null,
///    append "#" followed by fragment to output
/// 7. Return output
pub fn serialize(allocator: std.mem.Allocator, url: *const URLRecord, exclude_fragment: bool) ![]const u8 {
    // P1.3 Optimization: Pre-calculate capacity to avoid reallocations
    const capacity = estimateSerializedSize(url, exclude_fragment);
    var output = infra.List(u8).init(allocator);
    errdefer output.deinit();
    try output.ensureCapacity(capacity);

    // Step 1: Append scheme and ":"
    try output.appendSlice(url.scheme());
    try output.append(':');

    // Step 2: If url's host is non-null
    if (url.host) |host| {
        // Step 2.1: Append "//"
        try output.appendSlice("//");

        // Step 2.2: If url includes credentials
        if (url.includesCredentials()) {
            // Step 2.2.i: Append username
            try output.appendSlice(url.username());

            // Step 2.2.ii: If password is not empty, append ":" + password
            const password = url.password();
            if (password.len > 0) {
                try output.append(':');
                try output.appendSlice(password);
            }

            // Step 2.2.iii: Append "@"
            try output.append('@');
        }

        // Step 2.3: Append host (serialized)
        const host_str = try serializeHost(allocator, host);
        defer allocator.free(host_str);
        try output.appendSlice(host_str);

        // Step 2.4: If port is non-null, append ":" + port
        if (url.port) |port| {
            try output.append(':');
            var w = output.writer();
            try w.interface.print("{d}", .{port});
        }
    }

    // Step 3: Special case for path starting with empty string
    // If host is null, not opaque path, path size > 1, and path[0] is empty,
    // append "/."
    if (url.host == null and
        !url.hasOpaquePath() and
        url.path.segments.len > 1)
    {
        if (url.path.segments.get(0)) |first_segment| {
            if (first_segment.len == 0) {
                try output.appendSlice("/.");
            }
        }
    }

    // Step 4: Append URL path serialized
    const path_str = try serializePath(allocator, url);
    defer allocator.free(path_str);
    try output.appendSlice(path_str);

    // Step 5: If query is non-null, append "?" + query
    if (url.query()) |query| {
        try output.append('?');
        try output.appendSlice(query);
    }

    // Step 6: If exclude_fragment is false and fragment is non-null,
    // append "#" + fragment
    if (!exclude_fragment) {
        if (url.fragment()) |fragment| {
            try output.append('#');
            try output.appendSlice(fragment);
        }
    }

    // Step 7: Return output
    return try output.toOwnedSlice();
}

/// The parts of a url that script reads: of a URL object (6.1), and by the same steps of HTML's Location, WorkerLocation and hyperlink
/// elements.
pub const Part = enum { href, origin, protocol, username, password, host, hostname, port, pathname, search, hash };

/// A url serialized once, and where its parts are in the text: each but an origin is a stretch of it, so that a getter puts nothing
/// together. The browsers keep a URL so and no other way: Blink's KURL has string_ and parsed_ (platform/weborigin/kurl.h), WebKit's URL
/// m_string and m_schemeEnd to m_queryEnd (wtf/URL.h), Gecko's nsStandardURL mSpec and its URLSegments (netwerk/base/nsStandardURL.h).
/// Crane's parser makes a record, whose steps the setters run; what is read is kept beside it.
pub const Text = struct {
    /// The url, serialized, with its fragment. OWNED: `deinit`.
    href: []const u8,
    /// Past the scheme's ":".
    after_scheme: u32,
    /// Past the "//" of a url with a host: its username, if it has one, then its password. `after_scheme` with no host, as are the next three.
    authority: u32,
    username_end: u32,
    host: u32,
    hostname_end: u32,
    host_end: u32,
    path: u32,
    /// The "?" of its query, or the path's end.
    query: u32,
    /// The "#" of its fragment, or the text's end.
    fragment: u32,
    /// Whether its origin is what the text begins with, scheme, "://" and host; or an opaque one, "null"; or origin.zig's to say.
    origin: enum(u8) { beginning, none, elsewhere },

    pub fn of(allocator: std.mem.Allocator, url: *const URLRecord) !Text {
        const href = try serialize(allocator, url, false);
        const scheme = url.scheme();
        const after_scheme: u32 = @intCast(scheme.len + 1);
        // From the end of the text back to the host, and from its beginning on.
        const fragment: u32 = @intCast(href.len - if (url.fragment()) |text| text.len + 1 else 0);
        const query: u32 = @intCast(fragment - if (url.query()) |text| text.len + 1 else 0);
        const path: u32 = query - pathLength(url);
        var text: Text = .{ .href = href, .after_scheme = after_scheme, .authority = after_scheme, .username_end = after_scheme, .host = after_scheme, .hostname_end = after_scheme, .host_end = after_scheme, .path = path, .query = query, .fragment = fragment, .origin = originOf(scheme, url) };
        if (url.host == null) return text;
        text.authority += "//".len;
        text.username_end = text.authority + url.username_len;
        text.host = text.username_end;
        // ":" and the password, when there is one; "@" after either.
        if (url.password_len > 0) text.host += 1 + url.password_len;
        if (url.includesCredentials()) text.host += 1;
        text.host_end = path;
        // ":" and the port's digits.
        text.hostname_end = path - if (url.port) |port| @as(u32, 2) + std.math.log10_int(@max(port, 1)) else 0;
        return text;
    }

    pub fn deinit(self: *const Text, allocator: std.mem.Allocator) void {
        allocator.free(self.href);
    }

    /// `part` of the url, BORROWED from the text; null for an origin origin.zig has to say.
    pub inline fn get(self: *const Text, comptime part: Part) ?[]const u8 {
        return switch (part) {
            // "Return the serialization of this's URL."
            .href => self.href,
            // "Return the serialization of this's URL's origin."
            .origin => switch (self.origin) {
                .beginning => self.href[0..self.host_end],
                .none => "null",
                .elsewhere => null,
            },
            // "Return this's URL's scheme, followed by U+003A (:)."
            .protocol => self.href[0..self.after_scheme],
            .username => self.href[self.authority..self.username_end],
            .password => if (self.username_end + 1 < self.host) self.href[self.username_end + 1 .. self.host - 1] else "",
            // "If url's host is null, then return the empty string. If url's port is null, return url's host, serialized. Return url's
            // host, serialized, followed by U+003A (:) and url's port, serialized."
            .host => self.href[self.host..self.host_end],
            .hostname => self.href[self.host..self.hostname_end],
            // "If this's URL's port is null, then return the empty string. Return this's URL's port, serialized."
            .port => if (self.hostname_end < self.host_end) self.href[self.hostname_end + 1 .. self.host_end] else "",
            // "Return the result of URL path serializing this's URL."
            .pathname => self.href[self.path..self.query],
            // "If this's URL's query is either null or the empty string, then return the empty string. Return U+003F (?), followed by
            // this's URL's query." A fragment's is the same with U+0023 (#).
            .search => marked(self.href[self.query..self.fragment]),
            .hash => marked(self.href[self.fragment..]),
        };
    }

    fn marked(stretch: []const u8) []const u8 {
        return if (stretch.len > 1) stretch else "";
    }

    /// The length of the URL path serializer's result.
    fn pathLength(url: *const URLRecord) u32 {
        switch (url.path) {
            .opaque_path => |text| return @intCast(text.len),
            .segments => |segments| {
                var length: usize = 0;
                for (segments.toSlice()) |segment| length += 1 + segment.len;
                return @intCast(length);
            },
        }
    }

    /// 4.7, "the origin of a URL": of a special url but a "file" one the tuple of its scheme, host and port, whose serialization the
    /// text begins with where no credentials are in it.
    fn originOf(scheme: []const u8, url: *const URLRecord) @FieldType(Text, "origin") {
        if (std.mem.eql(u8, scheme, "blob")) return .elsewhere;
        if (!url.isSpecial() or std.mem.eql(u8, scheme, "file")) return .none;
        return if (url.host == null or url.includesCredentials()) .elsewhere else .beginning;
    }
};
