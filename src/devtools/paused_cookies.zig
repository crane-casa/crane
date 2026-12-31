//! The cookies in Fetch.requestPaused of a page that has a process of its own (GitHub #691): a
//! client that holds a request is told of the cookies that go with it, and the page's process,
//! which writes the event, has none (fetch/algorithms/cookies.zig `Facts`).
//!
//! The browser's process puts them into the event as it goes by, and takes them out of the
//! client's Fetch.continueRequest again: Playwright's and Puppeteer's users give back every
//! header that they were told, with one more. The request goes out with the jar's cookies then, as
//! for a client that gives none, and the page's process has never seen them. A `Cookie` that the
//! client has made itself is the client's to give, and goes to the page's process.
//!
//! Chrome's interceptor is in the browser process, and asks the network service for the cookies of
//! each request that it holds (content/browser/devtools/devtools_url_loader_interceptor.cc,
//! InterceptionJob::FetchCookies). Firefox's and Safari's network observers are in the process
//! that has the network (nsHttpChannel, NetworkResourceLoader).

const std = @import("std");
const json_reader = @import("json_reader.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const events = @import("network_events.zig");

/// The cookies that a client was told of, of each request that it has not decided yet. Any
/// thread.
pub const Told = struct {
    mutex: std.Io.Mutex = .init,
    /// By the id of the hold, whose copy is OWNED, as the cookies are.
    by_request: std.StringArrayHashMapUnmanaged([]u8) = .empty,

    pub fn deinit(self: *Told, allocator: Allocator) void {
        for (self.by_request.keys(), self.by_request.values()) |id, cookies| {
            allocator.free(id);
            allocator.free(cookies);
        }
        self.by_request.deinit(allocator);
    }

    /// The event `text` with `cookies` among its request's headers. `arena`'s.
    pub fn tell(self: *Told, allocator: Allocator, arena: Allocator, text: []const u8, cookies: []const u8) ![]const u8 {
        var event = try std.json.parseFromSliceLeaky(Value, arena, text, .{});
        const params = member(&event, "params") orelse return text;
        const headers = member(member(params, "request") orelse return text, "headers") orelse return text;
        const id = member(params, "requestId") orelse return text;
        if (headers.* != .object or id.* != .string) return text;
        try headers.object.put(arena, "Cookie", .{ .string = cookies });
        events.sortHeaders(&headers.object);
        try self.note(allocator, id.string, cookies);
        return std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(event, .{})});
    }

    fn note(self: *Told, allocator: Allocator, id: []const u8, cookies: []const u8) Allocator.Error!void {
        const own = try allocator.dupe(u8, cookies);
        errdefer allocator.free(own);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const place = try self.by_request.getOrPut(allocator, id);
        if (place.found_existing) allocator.free(place.value_ptr.*) else place.key_ptr.* = allocator.dupe(u8, id) catch |err| {
            self.by_request.swapRemoveAt(place.index);
            return err;
        };
        place.value_ptr.* = own;
    }

    /// The client's command `raw` as the page's process hears it: without the cookies that the
    /// client was told of. `arena`'s, or `raw` itself.
    pub fn untell(self: *Told, allocator: Allocator, arena: Allocator, raw: []const u8) []const u8 {
        {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            if (self.by_request.count() == 0) return raw;
        }
        if (std.mem.indexOf(u8, raw, "Fetch.") == null) return raw;
        return self.without(allocator, arena, raw) catch raw;
    }

    fn without(self: *Told, allocator: Allocator, arena: Allocator, raw: []const u8) ![]const u8 {
        var command = try json_reader.parse(arena, raw);
        const params = member(&command, "params") orelse return raw;
        const id = member(params, "requestId") orelse return raw;
        if (id.* != .string) return raw;
        const method = member(&command, "method") orelse return raw;
        // This one decides nothing.
        if (method.* == .string and std.mem.eql(u8, method.string, "Fetch.getResponseBody")) return raw;
        const cookies = cookies: {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            const kept = self.by_request.fetchSwapRemove(id.string) orelse return raw;
            allocator.free(kept.key);
            break :cookies kept.value;
        };
        defer allocator.free(cookies);
        const headers = member(params, "headers") orelse return raw;
        if (headers.* != .array) return raw;
        for (headers.array.items, 0..) |*header, i| {
            const name = member(header, "name") orelse continue;
            const value = member(header, "value") orelse continue;
            if (name.* != .string or value.* != .string or !std.ascii.eqlIgnoreCase(name.string, "Cookie")) continue;
            if (!std.mem.eql(u8, value.string, cookies)) continue;
            _ = headers.array.orderedRemove(i);
            return std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(command, .{})});
        }
        return raw;
    }

    fn member(value: *Value, name: []const u8) ?*Value {
        return if (value.* == .object) value.object.getPtr(name) else null;
    }
};

test "the cookies that a client is told of go into the event and out of what it gives back" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var told: Told = .{};
    defer told.deinit(testing.allocator);
    const event =
        \\{"method":"Fetch.requestPaused","params":{"requestId":"job-1.0","request":{"url":"http://a.test/","headers":{"Accept":"*/*","User-Agent":"x"}}},"sessionId":"S"}
    ;
    try testing.expectEqualStrings(
        \\{"method":"Fetch.requestPaused","params":{"requestId":"job-1.0","request":{"url":"http://a.test/","headers":{"Accept":"*/*","Cookie":"a=\"1\"","User-Agent":"x"}}},"sessionId":"S"}
    , try told.tell(testing.allocator, arena, event, "a=\"1\""));

    const others = [_][]const u8{
        \\{"id":1,"method":"Page.reload"}
        ,
        \\{"id":2,"method":"Fetch.getResponseBody","params":{"requestId":"job-1.0"}}
        ,
        \\{"id":3,"method":"Fetch.continueRequest","params":{"requestId":"job-2.0","headers":[{"name":"Cookie","value":"a=\"1\""}]}}
        ,
        "no JSON, Fetch.",
    };
    for (others) |raw| try testing.expectEqualStrings(raw, told.untell(testing.allocator, arena, raw));
    try testing.expectEqualStrings(
        \\{"id":4,"method":"Fetch.continueRequest","params":{"requestId":"job-1.0","headers":[{"name":"X","value":"1"}]},"sessionId":"S"}
    , told.untell(testing.allocator, arena,
        \\{"id":4,"method":"Fetch.continueRequest","params":{"requestId":"job-1.0","headers":[{"name":"X","value":"1"},{"name":"cookie","value":"a=\"1\""}]},"sessionId":"S"}
    ));
    // It is decided; and a cookie of the client's own stays.
    try testing.expectEqual(0, told.by_request.count());
    _ = try told.tell(testing.allocator, arena, event, "a=1");
    const own =
        \\{"id":5,"method":"Fetch.continueRequest","params":{"requestId":"job-1.0","headers":[{"name":"Cookie","value":"a=2"}]}}
    ;
    try testing.expectEqualStrings(own, told.untell(testing.allocator, arena, own));
}
