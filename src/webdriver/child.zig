//! A WebDriver session's browser as a program of its own (GitHub #2610): `crane`, started for the session with its DevTools pipe (`--remote-debugging-pipe`, as
//! Puppeteer and Playwright start it), driven over that, and gone with the session. chromedriver, geckodriver and safaridriver start a browser for each
//! session too.
//!
//! The pipe is the browser's life: it ends when the pipe does, however this program ends. What it writes on stderr is what its pages say and do, which no
//! WebDriver client asks for. The first line of it names the port, and the last ones are said here if the browser ends by itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const Wanted = @import("capabilities.zig").Wanted;
const Proxy = @import("capabilities.zig").Proxy;
const browser_mod = @import("browser.zig");
const Browser = browser_mod.Browser;
const Link = browser_mod.Link;
const Why = browser_mod.Why;

const log = std.log.scoped(.webdriver);

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

pub const Options = struct {
    /// The browser's program: a path, or a name that lies beside this program.
    program: []const u8 = "crane",
    /// What every session's browser is given beside what the session wants (Config.parse). BORROWED.
    arguments: []const []const u8 = &.{},

    /// Starts a browser as these options say, which stay where they are.
    pub fn starter(self: *const Options) browser_mod.Starter {
        return .{ .context = self, .start = start };
    }
};

/// How long a browser may take to say where it listens, and to end when it is asked to.
const start_ms = 60_000;
const end_ms = 10_000;

const Child = struct {
    allocator: Allocator,
    process: platform.DrivenBrowser,
    reader: ?platform.Thread = null,
    listener_of_errors: ?platform.Thread = null,

    lock: std.Io.Mutex = .init,
    /// What the browser has said and nobody has received. OWNED, each.
    messages: std.Deque([]u8) = .empty,
    listener: ?Link.Listener = null,
    /// The pipe has ended, and with it the browser.
    is_over: bool = false,
    /// It was asked to end (`end`).
    is_ending: bool = false,
    /// It says nothing more on stderr.
    is_silent: bool = false,
    /// Moved with each of them.
    bell: std.atomic.Value(u32) = .init(0),

    /// Where it listens. OWNED. Null until it has said so.
    address: ?[]u8 = null,
    /// The end of what it wrote on stderr.
    said: [16 * 1024]u8 = undefined,
    said_len: usize = 0,

    fn of(context: *anyopaque) *Child {
        return @ptrCast(@alignCast(context));
    }

    fn acquire(self: *Child) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
    }

    fn release(self: *Child) void {
        std.Io.Threaded.mutexUnlock(&self.lock);
    }

    fn ring(self: *Child) void {
        _ = self.bell.fetchAdd(1, .release);
        futexIo().futexWake(u32, &self.bell.raw, std.math.maxInt(u32));
    }

    fn rest(self: *Child, seen: u32, wait_ns: u64) void {
        futexIo().futexWaitTimeout(u32, &self.bell.raw, seen, .{ .duration = .{ .raw = .fromNanoseconds(wait_ns), .clock = .awake } }) catch {};
    }

    // ------------------------------------------------------------- what it says

    /// Each message ends with a NUL, as on Chrome's pipe.
    fn read(context: ?*anyopaque) callconv(.c) void {
        const self: *Child = @ptrCast(@alignCast(context.?));
        self.readMessages() catch |err| log.err("what the browser says is not heard any more: {t}", .{err});
        self.acquire();
        self.is_over = true;
        if (self.listener) |its| its.pushed(its.context);
        const is_alone = !self.is_ending and self.address != null;
        self.release();
        self.ring();
        if (is_alone) self.sayItsEnd();
    }

    /// The browser has ended by itself: what it said last, a trace as a rule, is said here (and tools/number_hunt.zig reads that it has).
    fn sayItsEnd(self: *Child) void {
        const began = platform.monotonicNow().ns;
        while (true) {
            const seen = self.bell.load(.acquire);
            self.acquire();
            const is_silent = self.is_silent;
            self.release();
            const passed = platform.monotonicNow().ns - began;
            if (is_silent or passed >= std.time.ns_per_s) break;
            self.rest(seen, std.time.ns_per_s - passed);
        }
        self.acquire();
        defer self.release();
        log.warn("the browser ended by itself. The last that it said:\n{s}", .{self.said[0..self.said_len]});
    }

    fn readMessages(self: *Child) !void {
        const chunk = try self.allocator.alloc(u8, 64 * 1024);
        defer self.allocator.free(chunk);
        var begun: std.ArrayList(u8) = .empty;
        defer begun.deinit(self.allocator);
        while (true) {
            const got = try platform.devtoolsRead(self.process.pipe.read, chunk);
            if (got == 0) return;
            var left = chunk[0..got];
            while (std.mem.indexOfScalar(u8, left, 0)) |at| {
                try begun.appendSlice(self.allocator, left[0..at]);
                left = left[at + 1 ..];
                try self.push(try begun.toOwnedSlice(self.allocator));
            }
            try begun.appendSlice(self.allocator, left);
        }
    }

    /// `message` is OWNED.
    fn push(self: *Child, message: []u8) Allocator.Error!void {
        {
            self.acquire();
            defer self.release();
            self.messages.pushBack(self.allocator, message) catch |err| {
                self.allocator.free(message);
                return err;
            };
            if (self.listener) |its| its.pushed(its.context);
        }
        self.ring();
    }

    // ------------------------------------------------------------- its stderr

    fn hearErrors(context: ?*anyopaque) callconv(.c) void {
        const self: *Child = @ptrCast(@alignCast(context.?));
        defer {
            self.acquire();
            self.is_silent = true;
            self.release();
            self.ring();
        }
        var chunk: [4096]u8 = undefined;
        while (true) {
            const got = platform.devtoolsRead(self.process.errors, &chunk) catch return;
            if (got == 0) return;
            self.keep(chunk[0..got]);
        }
    }

    fn keep(self: *Child, text: []const u8) void {
        {
            self.acquire();
            defer self.release();
            const fresh = text[text.len - @min(text.len, self.said.len) ..];
            const old = @min(self.said_len, self.said.len - fresh.len);
            std.mem.copyForwards(u8, self.said[0..old], self.said[self.said_len - old .. self.said_len]);
            @memcpy(self.said[old..][0..fresh.len], fresh);
            self.said_len = old + fresh.len;
            if (self.address == null) self.address = addressIn(self.allocator, self.said[0..self.said_len]) orelse return;
        }
        self.ring();
    }

    // ------------------------------------------------------------- the link

    const vtable: Link.VTable = .{ .send = send, .receive = receive, .listen = listen, .taken = taken };

    fn send(context: *anyopaque, text: []const u8) error{ OutOfMemory, Closed }!void {
        const self = of(context);
        const message = try self.allocator.alloc(u8, text.len + 1);
        defer self.allocator.free(message);
        @memcpy(message[0..text.len], text);
        message[text.len] = 0;
        platform.devtoolsWrite(self.process.pipe.write, .from(message)) catch return error.Closed;
    }

    fn receive(context: *anyopaque, wait_ns: u64) error{Closed}!?[]u8 {
        const self = of(context);
        for (0..2) |turn| {
            const seen = self.bell.load(.acquire);
            {
                self.acquire();
                defer self.release();
                if (self.messages.popFront()) |message| return message;
                if (self.is_over) return error.Closed;
            }
            if (turn == 0 and wait_ns != 0) self.rest(seen, wait_ns) else break;
        }
        return null;
    }

    fn taken(context: *anyopaque) usize {
        const self = of(context);
        self.acquire();
        defer self.release();
        return self.messages.len;
    }

    fn listen(context: *anyopaque, listener: ?Link.Listener) void {
        const self = of(context);
        self.acquire();
        defer self.release();
        self.listener = listener;
    }

    /// Until it says where it listens, which it does before its first page is there.
    fn awaitAddress(self: *Child, program: []const u8, why: *Why) ![]const u8 {
        const began = platform.monotonicNow().ns;
        while (true) {
            const seen = self.bell.load(.acquire);
            {
                self.acquire();
                defer self.release();
                if (self.address) |address| return address;
                if (self.is_over) {
                    why.say("The browser, {s}, ended as it began: {s}", .{ program, self.said[0..self.said_len] });
                    return error.BrowserGone;
                }
            }
            const passed = platform.monotonicNow().ns - began;
            if (passed >= start_ms * std.time.ns_per_ms) {
                why.say("The browser, {s}, did not say in {d} seconds where it listens", .{ program, start_ms / std.time.ms_per_s });
                return error.Timeout;
            }
            self.rest(seen, start_ms * std.time.ns_per_ms - passed);
        }
    }

    // ------------------------------------------------------------- its end

    /// There is no thread to hear it: nobody will say that it is over.
    fn unheard(self: *Child, err: anyerror) anyerror {
        self.is_over = true;
        return err;
    }

    /// It is asked to end, and ends with its pipe; one that does neither is ended.
    fn end(context: *anyopaque) void {
        const self = of(context);
        self.acquire();
        self.is_ending = true;
        self.release();
        send(context, "{\"id\":2147483647,\"method\":\"Browser.close\"}") catch {};
        platform.devtoolsClose(self.process.pipe.write);
        const began = platform.monotonicNow().ns;
        while (true) {
            const seen = self.bell.load(.acquire);
            self.acquire();
            const is_over = self.is_over;
            self.release();
            if (is_over) break;
            const passed = platform.monotonicNow().ns - began;
            if (passed >= end_ms * std.time.ns_per_ms) {
                log.warn("a browser did not end in {d} seconds, and was ended", .{end_ms / std.time.ms_per_s});
                platform.killPageProcess(self.process.id);
                break;
            }
            self.rest(seen, end_ms * std.time.ns_per_ms - passed);
        }
        _ = platform.waitPageProcess(self.process.id);
        for ([_]?platform.Thread{ self.reader, self.listener_of_errors }) |thread| if (thread) |its| platform.joinThread(its);
        self.forget();
    }

    fn forget(self: *Child) void {
        platform.devtoolsClose(self.process.pipe.read);
        platform.devtoolsClose(self.process.errors);
        while (self.messages.popFront()) |message| self.allocator.free(message);
        self.messages.deinit(self.allocator);
        if (self.address) |text| self.allocator.free(text);
        self.allocator.destroy(self);
    }
};

/// "DevTools listening on ws://...", which Chrome writes too and Puppeteer reads: the address, OWNED. Null: no whole line of it is there.
fn addressIn(allocator: Allocator, text: []const u8) ?[]u8 {
    const words = "DevTools listening on ";
    const at = std.mem.indexOf(u8, text, words) orelse return null;
    const rest = text[at + words.len ..];
    const line = rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse return null];
    return allocator.dupe(u8, std.mem.trimEnd(u8, line, "\r ")) catch null;
}

fn start(context: *const anyopaque, allocator: Allocator, wanted: *const Wanted, why: *Why) anyerror!Browser {
    const options: *const Options = @ptrCast(@alignCast(context));
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arguments = try argumentsOf(arena_state.allocator(), options.arguments, wanted);
    const words = try arena_state.allocator().alloc(platform.Str, arguments.len);
    for (arguments, words) |argument, *word| word.* = .from(argument);
    const process = platform.startDrivenBrowser(&.{ .program = .from(options.program), .arguments = .from(words) }) catch |err| {
        why.say("The browser, {s}, could not be started: {t}", .{ options.program, err });
        return err;
    };
    const self = allocator.create(Child) catch |err| {
        platform.killPageProcess(process.id);
        _ = platform.waitPageProcess(process.id);
        for ([_]platform.DevtoolsStream{ process.pipe.read, process.pipe.write, process.errors }) |stream| platform.devtoolsClose(stream);
        return err;
    };
    self.* = .{ .allocator = allocator, .process = process };
    errdefer Child.end(self);
    self.listener_of_errors = platform.spawnThread(.{ .name = .from("browser-stderr") }, Child.hearErrors, self) catch |err| return self.unheard(err);
    self.reader = platform.spawnThread(.{ .name = .from("browser-pipe") }, Child.read, self) catch |err| return self.unheard(err);
    return .{
        .context = self,
        .link = .{ .context = self, .vtable = &Child.vtable },
        .address = try self.awaitAddress(options.program, why),
        .end = Child.end,
    };
}

/// The command line of a browser for a session that is `wanted`, behind what every one is given.
fn argumentsOf(arena: Allocator, given: []const []const u8, wanted: *const Wanted) Allocator.Error![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    // Its pipe for the session, a port of its own for the session's `se:cdp`, no profile that outlives it, and the webdriver-active flag (8.1 step 14),
    // from the first page on.
    try all.appendSlice(arena, &.{ "--remote-debugging-pipe", "--remote-debugging-port=0", "--isolated", "--enable-automation" });
    try all.appendSlice(arena, given);
    if (wanted.accept_insecure_certs) try all.append(arena, "--accept-insecure-certs");
    switch (wanted.proxy) {
        .system => {},
        .direct => try all.append(arena, "--proxy=direct"),
        .manual => |its| {
            var rules: std.ArrayList(u8) = .empty;
            inline for (.{ "http", "https" }) |scheme| if (@field(its, scheme)) |url| try rules.print(arena, "{s}{s}={s}", .{ if (rules.items.len == 0) "" else ";", scheme, url });
            if (rules.items.len == 0) try all.append(arena, "--proxy=direct") else {
                try all.append(arena, try std.fmt.allocPrint(arena, "--proxy-server={s}", .{rules.items}));
                try all.append(arena, try std.fmt.allocPrint(arena, "--proxy-bypass-list={s}", .{try bypassOf(arena, its.no_proxy orelse "")}));
            }
        },
    }
    return all.items;
}

/// The hosts of `noProxy` as Chrome's rules say them. A name there is its subdomains too, and what the rules leave out by themselves, this machine, is
/// left out only where the client says so.
fn bypassOf(arena: Allocator, no_proxy: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "<-loopback>");
    var names = std.mem.tokenizeAny(u8, no_proxy, ", ");
    while (names.next()) |name| {
        const bare = std.mem.trimStart(u8, name, ".");
        const is_address = std.mem.indexOfAny(u8, bare, ":/") != null or for (bare) |byte| {
            if (!std.ascii.isDigit(byte) and byte != '.') break false;
        } else true;
        if (is_address or std.mem.eql(u8, bare, "*")) try out.print(arena, ";{s}", .{bare}) else try out.print(arena, ";{s};*.{s}", .{ bare, bare });
    }
    return out.items;
}

/// The process of a browser that `Options.starter` started.
pub fn processOf(browser: *const Browser) i64 {
    return Child.of(browser.context).process.id;
}

/// Whether that browser has ended: nothing comes from it any more. (One that is killed may answer a last command while the system ends it.)
pub fn hasEnded(browser: *const Browser) bool {
    const self: *Child = .of(browser.context);
    self.acquire();
    defer self.release();
    return self.is_over;
}

// ------------------------------------------------------------------------------------------- tests

const testing = std.testing;

test "the line that says where a browser listens" {
    const text = "Crane\nDevTools listening on ws://127.0.0.1:41/devtools/browser/AB\r\nPress";
    const address = addressIn(testing.allocator, text).?;
    defer testing.allocator.free(address);
    try testing.expectEqualStrings("ws://127.0.0.1:41/devtools/browser/AB", address);
    try testing.expectEqual(null, addressIn(testing.allocator, text[0..50]));
}

test "a session's browser is started as the session is wanted" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Case = struct { Wanted, []const []const u8 };
    for ([_]Case{
        .{ .{}, &.{"--ca-bundle=a.pem"} },
        .{ .{ .accept_insecure_certs = true, .proxy = .direct }, &.{ "--ca-bundle=a.pem", "--accept-insecure-certs", "--proxy=direct" } },
        .{ .{ .proxy = .{ .manual = .{ .no_proxy = "a" } } }, &.{ "--ca-bundle=a.pem", "--proxy=direct" } },
        .{ .{ .proxy = .{ .manual = .{ .http = "http://a:80", .https = "http://b:443", .no_proxy = "c.test,.d.test,127.0.0.1" } } }, &.{ "--ca-bundle=a.pem", "--proxy-server=http=http://a:80;https=http://b:443", "--proxy-bypass-list=<-loopback>;c.test;*.c.test;d.test;*.d.test;127.0.0.1" } },
    }) |case| {
        const all = try argumentsOf(arena, &.{"--ca-bundle=a.pem"}, &case[0]);
        try testing.expectEqual(case[1].len + 4, all.len);
        for (case[1], all[4..]) |expected, its| try testing.expectEqualStrings(expected, its);
    }
}
