//! The headers that no page may choose, and that a client of the browser gave its pages' requests
//! all the same (CDP's Network.setExtraHTTPHeaders): `Host` above all, by which a test reaches one
//! site of many on a server.
//!
//! In one process they are among the page's own. The browser's process, which sends the
//! requests of a page that has a process of its own, refuses such a header from there (relay.zig
//! `refusal`): a page that has taken its process over would ask one site by the name of another. So
//! it lets through what a client has given, by name and value: it heard the client itself, before
//! the page's process did (GitHub #691).
//!
//! For a whole browser context: its shared workers are in a process that no client's session is
//! on, and a page that comes back in another process has the headers that its session had.
//!
//! Chrome's network service refuses these headers from everybody (services/network/public/cpp/
//! header_util.cc AreRequestHeadersSafe): Chrome 160 loads no page any more once a client gave it a
//! `Host`. Firefox 162 and WebKit 27.2 send it (GitHub #1706; wpt-results/lanes/cmds1/evidence/
//! websocket/forbidden-all.txt); what their network's side asks of a page's process was not read.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const GivenHeaders = struct {
    allocator: Allocator,
    mutex: std.Io.Mutex = .init,
    /// Oldest first. Each OWNED.
    entries: std.ArrayListUnmanaged(Header) = .empty,

    const Header = struct { name: []const u8, value: []const u8 };

    /// The oldest is forgotten first: a request with it fails until its client gives it again.
    pub const max_entries = 64;

    /// Chrome's list (header_util.cc kUnsafeHeaders).
    const networks = [_][]const u8{ "Content-Length", "Host", "Trailer", "TE", "Upgrade", "Cookie2", "Keep-Alive", "Transfer-Encoding", "Proxy-Connection" };

    pub fn init(allocator: Allocator) GivenHeaders {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *GivenHeaders) void {
        for (self.entries.items) |entry| self.free(entry);
        self.entries.deinit(self.allocator);
    }

    /// Whether `name` is the network's to say.
    pub fn isNetworks(name: []const u8) bool {
        return for (networks) |one| {
            if (std.ascii.eqlIgnoreCase(one, name)) break true;
        } else false;
    }

    /// A client gave its pages the header `name`. Of one that any page may have nothing is kept.
    pub fn note(self: *GivenHeaders, name: []const u8, value: []const u8) Allocator.Error!void {
        if (!isNetworks(name) and !std.ascii.eqlIgnoreCase(name, "Connection")) return;
        self.lock();
        defer self.unlock();
        if (self.find(name, value)) return;
        try self.entries.ensureUnusedCapacity(self.allocator, 1);
        const own = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(own);
        const its = try self.allocator.dupe(u8, value);
        if (self.entries.items.len == max_entries) self.free(self.entries.orderedRemove(0));
        self.entries.appendAssumeCapacity(.{ .name = own, .value = its });
    }

    /// Whether a client has given it.
    pub fn has(self: *GivenHeaders, name: []const u8, value: []const u8) bool {
        self.lock();
        defer self.unlock();
        return self.find(name, value);
    }

    fn find(self: *const GivenHeaders, name: []const u8, value: []const u8) bool {
        for (self.entries.items) |entry| if (std.ascii.eqlIgnoreCase(entry.name, name) and std.mem.eql(u8, entry.value, value)) return true;
        return false;
    }

    fn free(self: *GivenHeaders, entry: Header) void {
        self.allocator.free(entry.name);
        self.allocator.free(entry.value);
    }

    fn lock(self: *GivenHeaders) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *GivenHeaders) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }
};

test "a client's Host is known by its value, and what any page may say is not kept" {
    const testing = std.testing;
    var given: GivenHeaders = .init(testing.allocator);
    defer given.deinit();
    for (0..2) |_| try given.note("Host", "other.test");
    try given.note("X-Own", "1");
    try testing.expect(given.has("host", "other.test"));
    try testing.expect(!given.has("Host", "third.test"));
    try testing.expectEqual(1, given.entries.items.len);
    var buffer: [16]u8 = undefined;
    for (0..GivenHeaders.max_entries) |i| try given.note("Host", try std.fmt.bufPrint(&buffer, "{d}.test", .{i}));
    try testing.expectEqual(GivenHeaders.max_entries, given.entries.items.len);
    try testing.expect(!given.has("Host", "other.test"));
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var one: GivenHeaders = .init(allocator);
            defer one.deinit();
            try one.note("Connection", "close");
        }
    }.run, .{});
}
