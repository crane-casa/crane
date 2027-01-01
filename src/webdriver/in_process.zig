//! A WebDriver session's browser in this very program: a DevTools server of its own over a Browser, and an in-process client's link to it. It is for a
//! program that has Crane in it and no second process, as on iOS, and for the tests; crane-webdriver starts a `crane` for each session (child.zig,
//! GitHub #2610). The session is the same for both (browser.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const webdriver = @import("webdriver");
const Wanted = webdriver.Wanted;
const Browser = webdriver.Browser;
const Link = webdriver.Link;

pub const Options = struct {
    /// The testing APIs (BrowserConfig.enable_test_utils, GitHub #601).
    enable_test_utils: bool = false,
    /// Certificates that are trusted beside the system's (BrowserConfig.ca_bundle_path).
    ca_bundle: ?[]const u8 = null,
    /// Every window has a process of its own, started as this says. Null: all of them are
    /// threads of this process. Always null in a build that has every page in its one process.
    page_processes: @FieldType(devtools.ServerOptions, "page_processes") = null,

    /// Starts a browser as these options say, which stay where they are.
    pub fn starter(self: *const Options) webdriver.Starter {
        return .{ .context = self, .start = start };
    }
};

/// For a program that has the browser in it, before any thread exists: the engine's per-process state that only threads created after it
/// inherit (V8's thread isolation key on x86-64 Linux; docs/engine-protocol.md 4.1).
pub fn initializeBeforeThreadCreation() void {
    @import("engine").initializeBeforeThreadCreation();
}

/// And before its first session: the process with what the command line says of it.
pub fn startProcess(system_fonts: bool) !void {
    try browser_mod.Process.ensureStarted(.{ .system_fonts = system_fonts });
}

/// Where the session's pages are.
const Pages = union(enum) {
    /// On the thread of one Browser of this process.
    host: *browser_mod.BrowserHost,
    /// In processes of their own, which share this of it.
    profile: *browser_mod.Profile,

    fn end(self: Pages) void {
        switch (self) {
            .host => |host| host.stop(),
            .profile => |profile| profile.release(),
        }
    }
};

const InProcess = struct {
    allocator: Allocator,
    pages: Pages,
    server: *devtools.Server,
    link: *devtools.LocalLink,
    address: [160]u8 = undefined,
    listener: ?Link.Listener = null,

    fn of(context: *anyopaque) *InProcess {
        return @ptrCast(@alignCast(context));
    }

    fn end(context: *anyopaque) void {
        const self = of(context);
        self.link.close();
        self.server.stop();
        self.pages.end();
        self.allocator.destroy(self);
    }

    const vtable: Link.VTable = .{ .send = send, .send_to_page = sendToPage, .receive = receive, .listen = listen, .taken = taken };

    fn closedOr(err: anyerror) error{ OutOfMemory, Closed } {
        return if (err == error.OutOfMemory) error.OutOfMemory else error.Closed;
    }

    fn send(context: *anyopaque, text: []const u8) error{ OutOfMemory, Closed }!void {
        of(context).link.send(text) catch |err| return closedOr(err);
    }

    fn sendToPage(context: *anyopaque, session: []const u8, id: i64, text: []const u8) error{ OutOfMemory, Closed }!void {
        of(context).link.sendToPage(session, id, text) catch |err| return closedOr(err);
    }

    fn receive(context: *anyopaque, wait_ns: u64) error{Closed}!?[]u8 {
        const link = of(context).link;
        return link.receive(wait_ns) orelse if (link.closed) error.Closed else null;
    }

    fn taken(context: *anyopaque) usize {
        return of(context).link.taken();
    }

    fn listen(context: *anyopaque, listener: ?Link.Listener) void {
        const self = of(context);
        // (Nobody is told while this is written: the first has no listener before it, the last is off when it goes.)
        if (listener) |its| {
            self.listener = its;
            self.link.listen(.{ .context = self, .pushed = pushed });
        } else self.link.listen(null);
    }

    fn pushed(context: *anyopaque, _: usize) void {
        const its = of(context).listener orelse return;
        its.pushed(its.context);
    }
};

fn start(context: *const anyopaque, allocator: Allocator, wanted: *const Wanted, _: *webdriver.Why) anyerror!Browser {
    const options: *const Options = @ptrCast(@alignCast(context));
    const self = try allocator.create(InProcess);
    errdefer allocator.destroy(self);
    const config: browser_mod.BrowserConfig = .{
        .snapshot_path = "", // Disable snapshot for faster startup in tests
        .enable_test_utils = options.enable_test_utils,
        .accept_insecure_certs = wanted.accept_insecure_certs,
        .ca_bundle_path = options.ca_bundle,
        .proxy = switch (wanted.proxy) {
            .system => .system,
            .direct => .direct,
            .manual => |its| .{ .manual = .{ .http = its.http, .https = its.https, .no_proxy = its.no_proxy } },
        },
        // The webdriver-active flag (8.1 step 14), from the first page on.
        .enable_automation = true,
    };
    const pages: Pages = if (options.page_processes == null) .{ .host = try .start(allocator, config) } else .{ .profile = try .create(allocator, .{ .enable_test_utils = options.enable_test_utils }) };
    errdefer pages.end();
    const server = try devtools.Server.start(allocator, switch (pages) {
        .host => |host| .{ .port = 0, .default_host = host },
        .profile => |profile| .{ .port = 0, .page_processes = options.page_processes, .default_profile = profile, .context_config = config },
    });
    errdefer server.stop();
    const link = try server.openLocal();
    self.* = .{ .allocator = allocator, .pages = pages, .server = server, .link = link };
    return .{
        .context = self,
        .link = .{ .context = self, .vtable = &InProcess.vtable },
        .address = server.browserUrl(&self.address),
        .end = InProcess.end,
    };
}

/// The DevTools server of a browser that `Options.starter` started.
pub fn serverOf(browser: *const Browser) *devtools.Server {
    return InProcess.of(browser.context).server;
}
