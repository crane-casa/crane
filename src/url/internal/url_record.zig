//! URL Record - In-Memory URL Representation
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#url-representation
//!
//! A URL is a struct that represents a universal identifier; a parsed one is also called a URL record.
//!
//! The record is the URL serialized (4.5 "URL serializing"), and where its components are in that text: each is a stretch of it, so a
//! component is read, the URL is serialized and another URL is resolved against it by copying bytes, and all of it is one allocation.
//! The browsers keep a URL so: Blink's KURL has string_ and parsed_ (platform/weborigin/kurl.h), WebKit's URL m_string and
//! m_schemeEnd to m_queryEnd (wtf/URL.h), Gecko's nsStandardURL mSpec and its URLSegments (netwerk/base/nsStandardURL.h). It was a
//! buffer of some of the components, a host of its own and a list of path segments each of its own: ten allocations to resolve
//! '../x?y=z' (lane bind621, GitHub #829).
//!
//! A record does not change in place: what the setters' steps change is made anew of its pieces (`Pieces`).

const std = @import("std");
const invariant = @import("invariant");
const Host = @import("host").Host;
const longest_address = @import("host").longest_address;
const Path = @import("path").Path;
const BlobURLEntry = @import("blob_url").BlobURLEntry;

/// The parts of a url that script reads: of a URL object (6.1), and by the same steps of HTML's Location, WorkerLocation and
/// hyperlink elements.
pub const Part = enum { href, origin, protocol, username, password, host, hostname, port, pathname, search, hash };

/// Where the components are in the text.
pub const Places = struct {
    /// Past the scheme's ":".
    after_scheme: u32,
    /// Past the "//" of a url with a host: its username, if it has one, then its password. `after_scheme` with no host, as are the
    /// next four.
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

    /// `part` of the url whose text is `href`, BORROWED from it. Its origin is `Origin`'s to say.
    pub inline fn get(self: *const Places, href: []const u8, comptime part: Part) []const u8 {
        return switch (part) {
            // "Return the serialization of this's URL."
            .href => href,
            .origin => @compileError("an origin is not in every url's text"),
            // "Return this's URL's scheme, followed by U+003A (:)."
            .protocol => href[0..self.after_scheme],
            .username => href[self.authority..self.username_end],
            .password => if (self.username_end + 1 < self.host) href[self.username_end + 1 .. self.host - 1] else "",
            // "If url's host is null, then return the empty string. If url's port is null, return url's host, serialized. Return url's
            // host, serialized, followed by U+003A (:) and url's port, serialized."
            .host => href[self.host..self.host_end],
            .hostname => href[self.host..self.hostname_end],
            // "If this's URL's port is null, then return the empty string. Return this's URL's port, serialized."
            .port => if (self.hostname_end < self.host_end) href[self.hostname_end + 1 .. self.host_end] else "",
            // "Return the result of URL path serializing this's URL."
            .pathname => href[self.path..self.query],
            // "If this's URL's query is either null or the empty string, then return the empty string. Return U+003F (?), followed by
            // this's URL's query." A fragment's is the same with U+0023 (#).
            .search => marked(href[self.query..self.fragment]),
            .hash => marked(href[self.fragment..]),
        };
    }

    fn marked(stretch: []const u8) []const u8 {
        return if (stretch.len > 1) stretch else "";
    }
};

/// The longest text `Places` can say the components of. The longest string of V8's, 2^29 code units, is longer when each of them is
/// nine bytes, percent-encoded: such a url is not made.
const longest_text = std.math.maxInt(u32);

/// Whether a url's origin is what its text begins with, scheme, "://" and host; or an opaque one, "null"; or origin.zig's to say.
pub const Origin = enum(u8) { beginning, none, elsewhere };

/// What a record is made of. Every text is the caller's, and may be another record's.
pub const Pieces = struct {
    scheme: []const u8,
    username: []const u8 = "",
    password: []const u8 = "",
    host: ?Host = null,
    port: ?u16 = null,
    path: Path,
    /// Null, or a query, which can be empty; a fragment the same.
    query: ?[]const u8 = null,
    fragment: ?[]const u8 = null,
};

/// The beginning of a special url with a domain and no credentials.
pub const Authority = struct { scheme: []const u8, domain: []const u8, port: ?u16 };

/// Where a text stands: each place has a percent-encode set of its own.
pub const Place = enum { segment, query, fragment };

/// What follows the beginning of a special url: a list of segments, and a query and a fragment if it has them.
pub const Rest = struct {
    /// The path's first segments, as another url has them, then the others: the `i`th of those has a byte to percent-encode where bit i of
    /// `encoded` is set.
    before: []const []const u8,
    after: []const []const u8 = &.{},
    encoded: u32 = 0,
    query: ?[]const u8 = null,
    encodes_query: bool = false,
    fragment: ?[]const u8 = null,
    encodes_fragment: bool = false,
};

/// A url whose text is there already, in up to three pieces, each byte as the serializer writes it: `head`, what another url's text begins with;
/// the `mark` that `tail` stands behind, a "/", a "?" or a "#", if there is one; `tail`; and `end`, what that other url's text ends with.
pub const Written = struct {
    head: []const u8 = "",
    mark: ?u8 = null,
    tail: []const u8,
    end: []const u8 = "",
    at: Places,
    /// Of a domain or an opaque host the kind alone: its name is the text's.
    host: ?Host,
    port: ?u16,
    /// Opaque, or the segments that are stretches of `head`, and then those of `tail`.
    path: union(enum) { opaque_path, segments: struct { before: []const []const u8 = &.{}, after: []const []const u8 } },
    has_query: bool,
    has_fragment: bool,

    inline fn length(self: *const Written) usize {
        return self.head.len + @intFromBool(self.mark != null) + self.tail.len + self.end.len;
    }

    inline fn write(self: *const Written, to: []u8) void {
        @memcpy(to[0..self.head.len], self.head);
        if (self.mark) |mark| to[self.head.len] = mark;
        const at = self.head.len + @intFromBool(self.mark != null);
        @memcpy(to[at..][0..self.tail.len], self.tail);
        @memcpy(to[at + self.tail.len ..], self.end);
    }

    /// Its text alone: OWNED by `allocator`.
    pub inline fn text(self: Written, allocator: std.mem.Allocator) error{OutOfMemory}![]u8 {
        // Every byte is written here: no fill of `alloc`'s before.
        const memory = allocator.rawAlloc(self.length(), .@"1", @returnAddress()) orelse return error.OutOfMemory;
        self.write(memory[0..self.length()]);
        return memory[0..self.length()];
    }
};

/// URL Record - In-memory representation of a parsed URL
///
/// Spec: https://url.spec.whatwg.org/#url-representation
///
/// Its components are read by the functions of their names, and `host`, `port` and `path`.
pub const URLRecord = struct {
    pub const BlobEntry = BlobURLEntry;

    /// The one allocation: the path's segments, each a stretch of `text`, and then the text. OWNED.
    memory: []align(alignment) const u8,
    /// The url, serialized, with its fragment.
    text: []const u8,
    at: Places,
    /// A url's host is null or a host. A domain's name, and an opaque host's, is a stretch of `text`.
    host: ?Host,
    /// A url's port is either null or a 16-bit unsigned integer.
    port: ?u16,
    /// A url's path is a URL path: what is in it is a stretch of `text`.
    path: Path,
    /// Whether the url has a query, which can be empty; and a fragment.
    has_query: bool,
    has_fragment: bool,
    /// Blob URL entry - null or a blob URL entry.
    /// Owned reference captured at parse; revocation only removes the
    /// store's mapping, not this reference's immutable payload or origin.
    blob_url_entry: ?*BlobURLEntry = null,

    allocator: std.mem.Allocator,

    const Segment = []const u8;
    const alignment = @alignOf(Segment);

    /// The record of `of`: the steps of the URL serializer, which leave each component where it is.
    pub fn make(allocator: std.mem.Allocator, of: Pieces) error{OutOfMemory}!URLRecord {
        var address: [longest_address]u8 = undefined;
        var digits: [5]u8 = undefined;
        const host_text = if (of.host) |host| host.text(&address) else "";
        const port_text = if (of.port) |port| decimal(&digits, port) else "";
        const credentials = of.host != null and (of.username.len != 0 or of.password.len != 0);
        // "If url's host is null, url does not have an opaque path, url's path's size is greater than 1, and url's path[0] is the
        // empty string, then append U+002F (/) followed by U+002E (.) to output."
        const segments: []const Segment = if (of.path == .segments) of.path.segments.items else &.{};
        const marks_path = of.host == null and segments.len > 1 and segments[0].len == 0;

        var length = of.scheme.len + ":".len;
        if (of.host != null) length += "//".len + host_text.len;
        if (credentials) length += of.username.len + (if (of.password.len != 0) ":".len + of.password.len else 0) + "@".len;
        if (port_text.len != 0) length += ":".len + port_text.len;
        if (marks_path) length += "/.".len;
        switch (of.path) {
            .opaque_path => |text| length += text.len,
            .segments => for (segments) |segment| {
                length += "/".len + segment.len;
            },
        }
        if (of.query) |query_text| length += "?".len + query_text.len;
        if (of.fragment) |fragment_text| length += "#".len + fragment_text.len;
        if (length > longest_text) return error.OutOfMemory;

        const list = segments.len * @sizeOf(Segment);
        const memory = try allocator.alignedAlloc(u8, .fromByteUnits(alignment), list + length);
        const text = memory[list..];
        const placed: []Segment = @as([*]Segment, @ptrCast(memory.ptr))[0..segments.len];
        var out: Writer = .{ .text = text };

        out.put(of.scheme);
        out.put(":");
        const after_scheme = out.at;
        if (of.host != null) out.put("//");
        const authority = out.at;
        if (credentials) out.put(of.username);
        const username_end = out.at;
        if (credentials) {
            if (of.password.len != 0) {
                out.put(":");
                out.put(of.password);
            }
            out.put("@");
        }
        const host_at = out.at;
        out.put(host_text);
        const hostname_end = out.at;
        if (port_text.len != 0) {
            out.put(":");
            out.put(port_text);
        }
        const host_end = out.at;
        if (marks_path) out.put("/.");
        const path_at = out.at;
        const path: Path = switch (of.path) {
            .opaque_path => |opaque_text| .{ .opaque_path = out.placed(opaque_text) },
            .segments => blk: {
                out.putSegments(segments, placed);
                break :blk .{ .segments = .{ .items = placed } };
            },
        };
        const query_at = out.at;
        const fragment_at = out.putRest(of.query, of.fragment);
        invariant.assert(out.at == length, @src());

        const name = text[host_at..hostname_end];
        return .{
            .memory = memory,
            .text = text,
            .at = .{
                .after_scheme = after_scheme,
                .authority = authority,
                .username_end = username_end,
                .host = host_at,
                .hostname_end = hostname_end,
                .host_end = host_end,
                .path = path_at,
                .query = query_at,
                .fragment = fragment_at,
            },
            .host = hostIn(of.host, name),
            .port = of.port,
            .path = path,
            .has_query = of.query != null,
            .has_fragment = of.fragment != null,
            .allocator = allocator,
        };
    }

    /// The record of a special url that has a host, to `out`: `beginning`, up to its path, and `rest`, each byte of which that `encodes`
    /// names is written as "%" and its two hexadecimal digits. The steps are `make`'s.
    pub fn join(out: *URLRecord, allocator: std.mem.Allocator, beginning: union(enum) { authority: Authority, url: *const URLRecord }, rest: Rest, comptime encodes: fn (comptime Place, u8) bool) error{OutOfMemory}!void {
        var digits: [5]u8 = undefined;
        const port_text = switch (beginning) {
            .authority => |authority| if (authority.port) |port| decimal(&digits, port) else "",
            .url => "",
        };
        var length = switch (beginning) {
            .authority => |authority| authority.scheme.len + "://".len + authority.domain.len + if (port_text.len != 0) ":".len + port_text.len else 0,
            .url => |url| url.at.host_end,
        };
        for (rest.before) |segment| length += "/".len + segment.len;
        for (rest.after) |segment| length += "/".len + segment.len;
        if (rest.query) |given| length += "?".len + given.len;
        if (rest.fragment) |given| length += "#".len + given.len;
        if (rest.encoded != 0) for (rest.after, 0..) |segment, i| {
            if (isEncoded(rest.encoded, i)) length += added(.segment, segment, encodes);
        };
        if (rest.encodes_query) length += added(.query, rest.query.?, encodes);
        if (rest.encodes_fragment) length += added(.fragment, rest.fragment.?, encodes);
        if (length > longest_text) return error.OutOfMemory;

        const count = rest.before.len + rest.after.len;
        const list = count * @sizeOf(Segment);
        const memory = try allocator.alignedAlloc(u8, .fromByteUnits(alignment), list + length);
        const text = memory[list..];
        const placed: []Segment = @as([*]Segment, @ptrCast(memory.ptr))[0..count];
        var to: Writer = .{ .text = text };
        var at: Places = undefined;
        switch (beginning) {
            .authority => |authority| {
                to.put(authority.scheme);
                to.put(":");
                at.after_scheme = to.at;
                to.put("//");
                at.authority = to.at;
                at.username_end = to.at;
                at.host = to.at;
                to.put(authority.domain);
                at.hostname_end = to.at;
                if (port_text.len != 0) {
                    to.put(":");
                    to.put(port_text);
                }
                at.host_end = to.at;
            },
            .url => |url| {
                to.put(url.text[0..url.at.host_end]);
                at = url.at;
            },
        }
        at.path = to.at;
        to.putSegments(rest.before, placed[0..rest.before.len]);
        for (rest.after, placed[rest.before.len..], 0..) |segment, *place, i| {
            to.put("/");
            const from = to.at;
            if (isEncoded(rest.encoded, i)) to.putEncoded(.segment, segment, encodes) else to.put(segment);
            place.* = text[from..to.at];
        }
        at.query = to.at;
        if (rest.query) |given| {
            to.put("?");
            if (rest.encodes_query) to.putEncoded(.query, given, encodes) else to.put(given);
        }
        at.fragment = to.at;
        if (rest.fragment) |given| {
            to.put("#");
            if (rest.encodes_fragment) to.putEncoded(.fragment, given, encodes) else to.put(given);
        }
        invariant.assert(to.at == length, @src());
        const name = text[at.host..at.hostname_end];
        out.* = .{
            .memory = memory,
            .text = text,
            .at = at,
            .host = switch (beginning) {
                .authority => .{ .domain = name },
                .url => |url| hostIn(url.host, name),
            },
            .port = switch (beginning) {
                .authority => |authority| authority.port,
                .url => |url| url.port,
            },
            .path = .{ .segments = .{ .items = placed } },
            .has_query = rest.query != null,
            .has_fragment = rest.fragment != null,
            .allocator = allocator,
        };
    }

    /// The record of a url that is written already, to `out`: a copy of it, one block.
    pub fn copy(out: *URLRecord, allocator: std.mem.Allocator, of: Written) error{OutOfMemory}!void {
        const length = of.length();
        if (length > longest_text) return error.OutOfMemory;
        const count = switch (of.path) {
            .opaque_path => 0,
            .segments => |segments| segments.before.len + segments.after.len,
        };
        const list = count * @sizeOf(Segment);
        // Every byte is written here: no fill of `alloc`'s before.
        const block = allocator.rawAlloc(list + length, .fromByteUnits(alignment), @returnAddress()) orelse return error.OutOfMemory;
        const memory: []align(alignment) u8 = @alignCast(block[0 .. list + length]);
        const text = memory[list..];
        of.write(text);
        const placed: []Segment = @as([*]Segment, @ptrCast(memory.ptr))[0..count];
        // A segment is where it was in its piece.
        if (of.path == .segments) {
            const segments = of.path.segments;
            for (segments.before, placed[0..segments.before.len]) |segment, *place| place.* = text[placeIn(of.head, segment)..][0..segment.len];
            const tail = text[length - of.end.len - of.tail.len ..];
            for (segments.after, placed[segments.before.len..]) |segment, *place| place.* = tail[placeIn(of.tail, segment)..][0..segment.len];
        }
        out.set(of, memory, text, placed, allocator);
    }

    /// The record of a url that is written already, to `out`, with nothing copied: its text is `of.tail` and its segments are the list that is
    /// given, BORROWED. It is not deinited, and there is no other piece.
    pub fn borrow(out: *URLRecord, of: Written) void {
        out.set(of, &.{}, of.tail, if (of.path == .segments) of.path.segments.after else &.{}, undefined);
    }

    inline fn set(out: *URLRecord, of: Written, memory: []align(alignment) const u8, text: []const u8, segments: []const Segment, allocator: std.mem.Allocator) void {
        out.* = .{
            .memory = memory,
            .text = text,
            .at = of.at,
            .host = hostIn(of.host, text[of.at.host..of.at.hostname_end]),
            .port = of.port,
            .path = if (of.path == .segments) .{ .segments = .{ .items = segments } } else .{ .opaque_path = text[of.at.path..of.at.query] },
            .has_query = of.has_query,
            .has_fragment = of.has_fragment,
            .allocator = allocator,
        };
    }

    /// Where `part`, a stretch of `whole`, begins in it.
    inline fn placeIn(whole: []const u8, part: []const u8) usize {
        return @intFromPtr(part.ptr) - @intFromPtr(whole.ptr);
    }

    inline fn isEncoded(encoded: u32, i: usize) bool {
        return encoded >> @intCast(i) & 1 != 0;
    }

    /// How many bytes longer `text` is with what `encodes` names in `place` percent-encoded.
    fn added(comptime place: Place, text: []const u8, comptime encodes: fn (comptime Place, u8) bool) usize {
        var count: usize = 0;
        for (text) |byte| count += @intFromBool(encodes(place, byte));
        return count * "%XX".len - count;
    }

    /// `host`, of a record whose host's text is `name`.
    inline fn hostIn(host: ?Host, name: []const u8) ?Host {
        return if (host) |is| switch (is) {
            .domain => .{ .domain = name },
            .opaque_host => .{ .opaque_host = name },
            .ipv4, .ipv6, .empty => is,
        } else null;
    }

    const Writer = struct {
        text: []u8,
        at: u32 = 0,

        inline fn putSegments(self: *Writer, segments: []const Segment, places: []Segment) void {
            for (segments, places) |segment, *place| {
                self.put("/");
                place.* = self.placed(segment);
            }
        }

        /// The query and the fragment, each if there is one: where the fragment's "#" is, or the end.
        inline fn putRest(self: *Writer, query_text: ?[]const u8, fragment_text: ?[]const u8) u32 {
            if (query_text) |given| {
                self.put("?");
                self.put(given);
            }
            const fragment_at = self.at;
            if (fragment_text) |given| {
                self.put("#");
                self.put(given);
            }
            return fragment_at;
        }

        inline fn put(self: *Writer, bytes: []const u8) void {
            @memcpy(self.text[self.at..][0..bytes.len], bytes);
            self.at += @intCast(bytes.len);
        }

        fn putEncoded(self: *Writer, comptime place: Place, bytes: []const u8, comptime encodes: fn (comptime Place, u8) bool) void {
            const digits = "0123456789ABCDEF";
            for (bytes) |byte| {
                if (encodes(place, byte)) self.put(&.{ '%', digits[byte >> 4], digits[byte & 0xF] }) else self.put(&.{byte});
            }
        }

        /// `bytes`, where they are now.
        inline fn placed(self: *Writer, bytes: []const u8) []const u8 {
            const from = self.at;
            self.put(bytes);
            return self.text[from..self.at];
        }
    };

    /// `port`, "converted to a string" of its shortest decimal digits.
    fn decimal(digits: *[5]u8, port: u16) []const u8 {
        var at: usize = digits.len;
        var rest = port;
        while (true) {
            at -= 1;
            digits[at] = '0' + @as(u8, @intCast(rest % 10));
            rest /= 10;
            if (rest == 0) return digits[at..];
        }
    }

    /// What it is made of: each BORROWED from it.
    pub fn pieces(self: *const URLRecord) Pieces {
        return .{
            .scheme = self.scheme(),
            .username = self.username(),
            .password = self.password(),
            .host = self.host,
            .port = self.port,
            .path = self.path,
            .query = self.query(),
            .fragment = self.fragment(),
        };
    }

    /// The url becomes what `changed` is, its blob URL entry the same.
    fn become(self: *URLRecord, changed: Pieces) error{OutOfMemory}!void {
        var made = try make(self.allocator, changed);
        made.blob_url_entry = self.blob_url_entry;
        self.allocator.free(self.memory);
        self.* = made;
    }

    /// "Set url's query to" `new_query`.
    pub fn setQuery(self: *URLRecord, new_query: ?[]const u8) error{OutOfMemory}!void {
        var changed = self.pieces();
        changed.query = new_query;
        try self.become(changed);
    }

    /// "Set url's fragment to" `new_fragment`.
    pub fn setFragment(self: *URLRecord, new_fragment: ?[]const u8) error{OutOfMemory}!void {
        var changed = self.pieces();
        changed.fragment = new_fragment;
        try self.become(changed);
    }

    /// "Set url's username to" `new_username`, percent-encoded.
    pub fn setUsername(self: *URLRecord, new_username: []const u8) error{OutOfMemory}!void {
        var changed = self.pieces();
        changed.username = new_username;
        try self.become(changed);
    }

    /// "Set url's password to" `new_password`, percent-encoded.
    pub fn setPassword(self: *URLRecord, new_password: []const u8) error{OutOfMemory}!void {
        var changed = self.pieces();
        changed.password = new_password;
        try self.become(changed);
    }

    /// "Set url's port to" `new_port`.
    pub fn setPort(self: *URLRecord, new_port: ?u16) error{OutOfMemory}!void {
        var changed = self.pieces();
        changed.port = new_port;
        try self.become(changed);
    }

    /// "Set url's path to" `new_path`.
    pub fn setPath(self: *URLRecord, new_path: Path) error{OutOfMemory}!void {
        var changed = self.pieces();
        changed.path = new_path;
        try self.become(changed);
    }

    pub inline fn scheme(self: *const URLRecord) []const u8 {
        return self.text[0 .. self.at.after_scheme - 1];
    }

    pub inline fn username(self: *const URLRecord) []const u8 {
        return self.at.get(self.text, .username);
    }

    pub inline fn password(self: *const URLRecord) []const u8 {
        return self.at.get(self.text, .password);
    }

    /// Null if the url has no query, and the empty string if it has an empty one.
    pub inline fn query(self: *const URLRecord) ?[]const u8 {
        return if (self.has_query) self.text[self.at.query + 1 .. self.at.fragment] else null;
    }

    /// Null if the url has no fragment, and the empty string if it has an empty one.
    pub inline fn fragment(self: *const URLRecord) ?[]const u8 {
        return if (self.has_fragment) self.text[self.at.fragment + 1 ..] else null;
    }

    /// "The serialization of url with exclude fragment": the text before the fragment's "#".
    pub inline fn withoutFragment(self: *const URLRecord) []const u8 {
        return self.text[0..self.at.fragment];
    }

    /// `part` of the url, BORROWED from it; null for an origin origin.zig has to say.
    pub inline fn get(self: *const URLRecord, comptime part: Part) ?[]const u8 {
        if (part != .origin) return self.at.get(self.text, part);
        // "Return the serialization of this's URL's origin."
        return switch (self.origin()) {
            .beginning => self.text[0..self.at.host_end],
            .none => "null",
            .elsewhere => null,
        };
    }

    /// 4.7, "the origin of a URL": of a special url but a "file" one the tuple of its scheme, host and port, whose serialization the
    /// text begins with where no credentials are in it.
    pub fn origin(self: *const URLRecord) Origin {
        if (std.mem.eql(u8, self.scheme(), "blob")) return .elsewhere;
        if (!self.isSpecial() or std.mem.eql(u8, self.scheme(), "file")) return .none;
        return if (self.host == null or self.includesCredentials()) .elsewhere else .beginning;
    }

    /// "A special scheme is" one of these six. "A URL is special if its scheme is a special scheme."
    pub fn isSpecial(self: *const URLRecord) bool {
        const s = self.scheme();
        return switch (s.len) {
            2 => std.mem.eql(u8, s, "ws"),
            3 => std.mem.eql(u8, s, "wss") or std.mem.eql(u8, s, "ftp"),
            4 => std.mem.eql(u8, s, "http") or std.mem.eql(u8, s, "file"),
            5 => std.mem.eql(u8, s, "https"),
            else => false,
        };
    }

    /// A URL includes credentials if its username or password is not the empty string.
    pub inline fn includesCredentials(self: *const URLRecord) bool {
        return self.at.host != self.at.authority;
    }

    /// A URL has an opaque path if its path is a URL path segment (not a list).
    pub fn hasOpaquePath(self: *const URLRecord) bool {
        return self.path == .opaque_path;
    }

    /// "A URL cannot have a username/password/port if its host is null or the empty string, or its scheme is "file"."
    pub fn cannotHaveUsernamePasswordPort(self: *const URLRecord) bool {
        if (self.host == null) return true;
        if (self.host.? == .empty) return true;
        return std.mem.eql(u8, self.scheme(), "file");
    }

    /// Whether `other` has the same components: the same text, in the same places, of a host of the same kind.
    pub fn same(self: *const URLRecord, other: *const URLRecord) bool {
        if (!std.mem.eql(u8, self.text, other.text) or !std.meta.eql(self.at, other.at)) return false;
        if (self.port != other.port or self.has_query != other.has_query or self.has_fragment != other.has_fragment) return false;
        if ((self.host == null) != (other.host == null) or self.host != null and std.meta.activeTag(self.host.?) != std.meta.activeTag(other.host.?)) return false;
        if (self.path == .opaque_path or other.path == .opaque_path) return self.path == .opaque_path and other.path == .opaque_path;
        if (self.path.segments.items.len != other.path.segments.items.len) return false;
        return for (self.path.segments.items, other.path.segments.items) |a, b| {
            if (!std.mem.eql(u8, a, b)) break false;
        } else true;
    }

    /// Free URL record resources
    pub fn deinit(self: *URLRecord) void {
        if (self.blob_url_entry) |entry| entry.release();
        self.blob_url_entry = null;
        self.allocator.free(self.memory);
    }
};
