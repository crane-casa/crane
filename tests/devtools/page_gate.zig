//! Stands between the browser and the process of its first page (`Fixture.between`), and holds back what that page says, for a test of a moment in which the browser has
//! heard one word of a page and not the next.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const ipc = @import("ipc");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

pub const Gate = struct {
    rule: Rule,
    /// The system's number of that process.
    process: i64 = 0,
    page: platform.PageChannel = undefined,
    browser: platform.PageChannel = undefined,
    /// The rule holds, once.
    holds: std.atomic.Value(bool) = .init(false),
    /// It is closed: what the page says waits here until it opens. And what comes behind that waits until `ends`.
    closed: std.Io.Event = .unset,
    opens: std.Io.Event = .unset,
    ends: std.Io.Event = .unset,
    threads: [2]?std.Thread = .{ null, null },
    /// For whom writes to the page, and for what waits until the gate is closed (`Rule.page_waits_behind`).
    lock: std.Io.Mutex = .init,
    waits: bool = false,
    for_page: std.ArrayList([]const u8) = .empty,

    /// What it looks for in a message, which is whole (`messageOf`).
    pub const Rule = struct {
        /// The first that the browser does not hear at once; those behind it wait with it, but for the page's questions.
        keeps_from: *const fn (arena: std.mem.Allocator, all: []const u8) bool,
        /// The one that the gate closes at. (The first may be it.)
        closes_at: *const fn (arena: std.mem.Allocator, all: []const u8) bool,
        /// Behind this one the page hears nothing until then either, but for the answers that it waits for.
        page_waits_behind: ?*const fn (all: []const u8) bool = null,
    };

    /// (src/ipc/channel.zig `Header`.)
    const Header = extern struct { length: u32, service: u16, kind: u8, reserved: u8, call: u64 };

    fn headerOf(all: []const u8) Header {
        return std.mem.bytesToValue(Header, all[0..@sizeOf(Header)]);
    }

    pub fn messageOf(all: []const u8) []const u8 {
        return all[@sizeOf(Header)..];
    }

    pub fn isFor(all: []const u8, service: ipc.Service) bool {
        return headerOf(all).service == @backingInt(service);
    }

    /// Whether it is a question, or the answer to one.
    pub fn isOfCall(all: []const u8) bool {
        return headerOf(all).call != 0;
    }

    pub fn stand(context: *anyopaque, process: platform.PageProcess) platform.PageProcess {
        const self: *Gate = @ptrCast(@alignCast(context));
        const pair = platform.newPageChannelPair() catch return process;
        self.process = process.id;
        self.page = process.channel;
        self.browser = pair[1];
        self.threads = .{ std.Thread.spawn(.{}, hear, .{self}) catch @panic("no thread"), std.Thread.spawn(.{}, speak, .{self}) catch @panic("no thread") };
        var its = process;
        its.channel = pair[0];
        return its;
    }

    /// The tab whose page is in that process: the one that the server has begun with.
    pub fn tab(self: *const Gate, fx: *events.Fixture) !Tab {
        const listed = try Tab.browser(fx).ok("Target.getTargets", .{});
        for (cdp.at(listed, "targetInfos").?.array.items) |info| {
            if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "page")) continue;
            const its: Tab = .{ .fx = fx, .target = cdp.stringAt(info, "targetId").? };
            if (try fx.processOf(its.target) == self.process) return its.another();
        }
        return error.NoSuchTab;
    }

    pub fn openAll(self: *Gate) void {
        self.holds.store(false, .release);
        self.tellPage();
        for ([_]*std.Io.Event{ &self.closed, &self.opens, &self.ends }) |event| event.set(testing.io);
    }

    /// Once both processes have let go of their ends.
    pub fn join(self: *Gate) void {
        for (self.threads) |thread| (thread orelse return).join();
        platform.pageChannelClose(self.page);
        platform.pageChannelClose(self.browser);
    }

    /// One message, whole.
    fn next(from: platform.PageChannel, arena: std.mem.Allocator) ?[]u8 {
        var header: Header = undefined;
        if (!readAll(from, std.mem.asBytes(&header))) return null;
        const all = arena.alloc(u8, @sizeOf(Header) + header.length) catch return null;
        @memcpy(all[0..@sizeOf(Header)], std.mem.asBytes(&header));
        return if (readAll(from, all[@sizeOf(Header)..])) all else null;
    }

    fn hear(self: *Gate) void {
        defer platform.pageChannelShutdown(self.page);
        var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
        defer arena.deinit();
        while (next(self.browser, arena.allocator())) |all| : (_ = arena.reset(.retain_capacity)) {
            std.Io.Threaded.mutexLockUncancelable(&self.lock);
            defer std.Io.Threaded.mutexUnlock(&self.lock);
            if (self.waits and !isOfCall(all)) {
                self.for_page.append(std.heap.c_allocator, std.heap.c_allocator.dupe(u8, all) catch return) catch return;
                continue;
            }
            if (!write(self.page, all)) return;
            if (self.rule.page_waits_behind) |isIt| if (self.holds.load(.acquire) and isIt(all)) {
                self.waits = true;
            };
        }
    }

    /// The page hears what it has not heard yet.
    fn tellPage(self: *Gate) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.waits = false;
        for (self.for_page.items) |all| {
            _ = write(self.page, all);
            std.heap.c_allocator.free(all);
        }
        self.for_page.clearAndFree(std.heap.c_allocator);
    }

    fn speak(self: *Gate) void {
        defer platform.pageChannelShutdown(self.browser);
        var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
        defer arena.deinit();
        var kept: std.ArrayList([]const u8) = .empty;
        while (next(self.page, arena.allocator())) |all| {
            if (kept.items.len == 0 and !(self.holds.load(.acquire) and self.rule.keeps_from(arena.allocator(), all))) {
                if (!write(self.browser, all)) return;
                _ = arena.reset(.retain_capacity);
                continue;
            }
            // (Its thread waits for the answer to a question, and would never come to what the gate closes at.)
            if (isOfCall(all)) {
                if (!write(self.browser, all)) return;
                continue;
            }
            kept.append(arena.allocator(), all) catch return;
            if (!self.rule.closes_at(arena.allocator(), all)) continue;
            self.holds.store(false, .release);
            self.tellPage();
            self.closed.set(testing.io);
            self.opens.waitUncancelable(testing.io);
            for (kept.items) |one| if (!write(self.browser, one)) return;
            kept = .empty;
            _ = arena.reset(.retain_capacity);
            self.ends.waitUncancelable(testing.io);
        }
    }

    fn readAll(from: platform.PageChannel, into: []u8) bool {
        var at: usize = 0;
        while (at < into.len) {
            const got = platform.pageChannelRead(from, into[at..]) catch return false;
            if (got == 0) return false;
            at += got;
        }
        return true;
    }

    fn write(to: platform.PageChannel, bytes: []const u8) bool {
        return (platform.pageChannelWrite(to, .from(bytes), .empty, true) catch return false) == bytes.len;
    }
};
