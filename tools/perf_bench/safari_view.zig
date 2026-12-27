//! Safari's engine in a web view of the system, driven as safaridriver is:
//! `perf_bench safari-view --port=<port>`. A pin of Safari that says `stand_in=`
//! is launched this way (engines.zig), and its rows say that it was the view.
//!
//! Why there is one: Safari has no headless mode. In a window that nobody can
//! see, as on a Mac whose screen is locked, its page is a hidden one. macOS lowers
//! the priority of such a page's process about two seconds after its load, and
//! runs it on the slow cores: a third of Safari's tests took two to eight times
//! as long, with the same instructions (GitHub #1799). None of Safari's settings
//! ended that for one launch. A view can say of itself that it is seen.
//!
//! What it is: WebKit as the Mac has it, which is Safari's, in the processes that
//! Safari has for a page, its network and its graphics; in a window of 1280 by 800
//! behind all others, which takes no focus; with a store of its own that is gone at
//! its end, as a session of safaridriver has. What it lacks is Safari's own program:
//! its tabs, history, extensions and warnings, and the memory of those.
//!
//! It answers what the runner sends a WebDriver (webdriver.zig): New Session, which
//! makes the view, Navigate To, which is answered when the page has loaded, and
//! Delete Session, which closes it. The runner ends the process.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const webdriver = @import("webdriver.zig");

/// What the commands are carried out on.
pub const View = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        open: *const fn (*anyopaque) anyerror!void,
        /// Returns once the page has loaded.
        load: *const fn (*anyopaque, url: [:0]const u8) anyerror!void,
        close: *const fn (*anyopaque) void,
    };
};

const session = "/session";
const session_id = "view";

/// Answers one command after another on `listener`, until it has answered `most`
/// of them (none: for ever).
pub fn serve(gpa: Allocator, io: Io, listener: *Io.net.Server, view: View, most: ?u32) void {
    var answered: u32 = 0;
    while (most == null or answered < most.?) {
        const stream = listener.accept(io) catch continue;
        defer stream.close(io);
        var in_buf: [16 * 1024]u8 = undefined;
        var out_buf: [4 * 1024]u8 = undefined;
        var reader = stream.reader(io, &in_buf);
        var writer = stream.writer(io, &out_buf);
        var http: std.http.Server = .init(&reader.interface, &writer.interface);
        var request = http.receiveHead() catch continue;
        answered += 1;
        answer(gpa, &request, view) catch continue;
    }
}

fn answer(gpa: Allocator, request: *std.http.Server.Request, view: View) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const method = request.head.method;
    // Reading the body invalidates it.
    const path = try arena.dupe(u8, request.head.target);
    const body = if (method == .POST) try readBody(arena, request) else "";
    if (method == .POST and std.mem.eql(u8, path, session)) {
        view.vtable.open(view.ctx) catch |err| return respond(arena, request, .internal_server_error, "session not created", err);
        return send(request, .ok, "{\"value\":{\"sessionId\":\"" ++ session_id ++ "\",\"capabilities\":{\"browserName\":\"safari\"}}}");
    }
    if (method == .POST and std.mem.eql(u8, path, session ++ "/" ++ session_id ++ "/url")) {
        const url = urlIn(arena, body) catch |err| return respond(arena, request, .bad_request, "invalid argument", err);
        view.vtable.load(view.ctx, url) catch |err| return respond(arena, request, .internal_server_error, "unknown error", err);
        return send(request, .ok, "{\"value\":null}");
    }
    if (method == .DELETE and std.mem.eql(u8, path, session ++ "/" ++ session_id)) {
        view.vtable.close(view.ctx);
        return send(request, .ok, "{\"value\":null}");
    }
    return respond(arena, request, .not_found, "unknown command", error.UnknownCommand);
}

fn readBody(arena: Allocator, request: *std.http.Server.Request) ![]const u8 {
    var buf: [4096]u8 = undefined;
    return request.readerExpectNone(&buf).allocRemaining(arena, .limited(1 << 20));
}

fn urlIn(arena: Allocator, body: []const u8) ![:0]const u8 {
    const said = try std.json.parseFromSliceLeaky(struct { url: []const u8 }, arena, body, .{ .ignore_unknown_fields = true });
    return arena.dupeSentinel(u8, said.url, 0);
}

fn respond(arena: Allocator, request: *std.http.Server.Request, status: std.http.Status, what: []const u8, err: anyerror) !void {
    return send(request, status, try std.fmt.allocPrint(arena, "{{\"value\":{{\"error\":\"{s}\",\"message\":\"{t}\",\"stacktrace\":\"\"}}}}", .{ what, err }));
}

fn send(request: *std.http.Server.Request, status: std.http.Status, body: []const u8) !void {
    try request.respond(body, .{ .status = status, .keep_alive = false, .extra_headers = &.{.{ .name = "content-type", .value = "application/json; charset=utf-8" }} });
}

/// The verb: serves `port` with a view of WebKit's, until it is ended.
pub fn run(gpa: Allocator, io: Io, port: u16) !noreturn {
    if (builtin.os.tag != .macos) return error.OnlyOnMacos;
    const webkit = try gpa.create(WebKit);
    webkit.* = try .init(io);
    const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(port) };
    const listener = try gpa.create(Io.net.Server);
    listener.* = try address.listen(io, .{ .reuse_address = true });
    const thread = try std.Thread.spawn(.{}, serve, .{ gpa, io, listener, webkit.view(), null });
    thread.detach();
    // AppKit wants the process's first thread for itself.
    webkit.runApplication();
}

/// AppKit and WebKit through the Objective-C runtime, loaded when they are
/// asked for: the build has no word of them, and a Linux `perf_bench` none.
const WebKit = struct {
    io: Io,
    runtime: Runtime,
    application: Id,
    page: ?Id = null,
    window: ?Id = null,
    loaded: Io.Event = .unset,
    failed: bool = false,

    const Id = *anyopaque;
    const Sel = *anyopaque;
    const Rect = extern struct { x: f64, y: f64, width: f64, height: f64 };
    const whole: Rect = .{ .x = 0, .y = 0, .width = 1280, .height = 800 };

    const Runtime = struct {
        getClass: *const fn ([*:0]const u8) callconv(.c) ?Id,
        selector: *const fn ([*:0]const u8) callconv(.c) Sel,
        /// `objc_msgSend`, which is called as the type of the method that it finds.
        msgSend: *const fn () callconv(.c) void,
        allocateClass: *const fn (Id, [*:0]const u8, usize) callconv(.c) ?Id,
        registerClass: *const fn (Id) callconv(.c) void,
        addMethod: *const fn (Id, Sel, *const anyopaque, [*:0]const u8) callconv(.c) u8,
        addIvar: *const fn (Id, [*:0]const u8, usize, u8, [*:0]const u8) callconv(.c) u8,
        ivarOf: *const fn (Id, [*:0]const u8) callconv(.c) ?*anyopaque,
        setIvar: *const fn (Id, *anyopaque, ?*anyopaque) callconv(.c) void,
        getIvar: *const fn (Id, *anyopaque) callconv(.c) ?*anyopaque,
        dispatchSync: *const fn (*anyopaque, ?*anyopaque, *const fn (?*anyopaque) callconv(.c) void) callconv(.c) void,
        main_queue: *anyopaque,
        windowLevel: *const fn (i32) callconv(.c) i32,

        fn load() !Runtime {
            const objc = try library("/usr/lib/libobjc.A.dylib");
            const system = try library("/usr/lib/libSystem.B.dylib");
            _ = try library("/System/Library/Frameworks/AppKit.framework/AppKit");
            _ = try library("/System/Library/Frameworks/WebKit.framework/WebKit");
            const graphics = try library("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics");
            return .{
                .getClass = try symbol(objc, "objc_getClass", @FieldType(Runtime, "getClass")),
                .selector = try symbol(objc, "sel_registerName", @FieldType(Runtime, "selector")),
                .msgSend = try symbol(objc, "objc_msgSend", @FieldType(Runtime, "msgSend")),
                .allocateClass = try symbol(objc, "objc_allocateClassPair", @FieldType(Runtime, "allocateClass")),
                .registerClass = try symbol(objc, "objc_registerClassPair", @FieldType(Runtime, "registerClass")),
                .addMethod = try symbol(objc, "class_addMethod", @FieldType(Runtime, "addMethod")),
                .addIvar = try symbol(objc, "class_addIvar", @FieldType(Runtime, "addIvar")),
                .ivarOf = try symbol(objc, "class_getInstanceVariable", @FieldType(Runtime, "ivarOf")),
                .setIvar = try symbol(objc, "object_setIvar", @FieldType(Runtime, "setIvar")),
                .getIvar = try symbol(objc, "object_getIvar", @FieldType(Runtime, "getIvar")),
                .dispatchSync = try symbol(system, "dispatch_sync_f", @FieldType(Runtime, "dispatchSync")),
                .main_queue = try symbol(system, "_dispatch_main_q", *anyopaque),
                .windowLevel = try symbol(graphics, "CGWindowLevelForKey", @FieldType(Runtime, "windowLevel")),
            };
        }

        fn library(path: [*:0]const u8) !*anyopaque {
            return std.c.dlopen(path, .{ .NOW = true }) orelse error.NoSuchLibrary;
        }

        fn symbol(of: *anyopaque, name: [*:0]const u8, comptime T: type) !T {
            return @ptrCast(@alignCast(std.c.dlsym(of, name) orelse return error.NoSuchSymbol));
        }
    };

    fn init(io: Io) !WebKit {
        const runtime: Runtime = try .load();
        var w: WebKit = .{ .io = io, .runtime = runtime, .application = undefined };
        w.application = w.object(try w.class("NSApplication"), "sharedApplication");
        // Prohibited: no icon, no menu, never in front.
        w.set(isize, w.application, "setActivationPolicy:", 2);
        // The process itself is not put to sleep either: user initiated and latency critical.
        const info = w.object(try w.class("NSProcessInfo"), "processInfo");
        const begin: *const fn (Id, Sel, u64, Id) callconv(.c) Id = @ptrCast(runtime.msgSend);
        _ = w.object(begin(info, runtime.selector("beginActivityWithOptions:reason:"), 0x00FFFFFF | 0xFF00000000, try w.string("a page is measured")), "retain");
        return w;
    }

    fn runApplication(w: *WebKit) noreturn {
        const f: *const fn (Id, Sel) callconv(.c) void = @ptrCast(w.runtime.msgSend);
        f(w.application, w.runtime.selector("run"));
        unreachable;
    }

    fn view(w: *WebKit) View {
        return .{ .ctx = w, .vtable = &.{ .open = open, .load = load, .close = close } };
    }

    fn class(w: *const WebKit, name: [*:0]const u8) !Id {
        return w.runtime.getClass(name) orelse error.NoSuchClass;
    }

    /// `[target name]`, an object.
    fn object(w: *const WebKit, target: Id, name: [*:0]const u8) Id {
        const f: *const fn (Id, Sel) callconv(.c) Id = @ptrCast(w.runtime.msgSend);
        return f(target, w.runtime.selector(name));
    }

    /// `[target name:value]`, a setter.
    fn set(w: *const WebKit, comptime T: type, target: Id, name: [*:0]const u8, value: T) void {
        const f: *const fn (Id, Sel, T) callconv(.c) void = @ptrCast(w.runtime.msgSend);
        f(target, w.runtime.selector(name), value);
    }

    /// The same for a setter of WebKit's own that no header has: a WebKit without
    /// it would hold the page back, so it is no stand-in.
    fn turnOff(w: *const WebKit, target: Id, name: [*:0]const u8) !void {
        const has: *const fn (Id, Sel, Sel) callconv(.c) u8 = @ptrCast(w.runtime.msgSend);
        if (has(target, w.runtime.selector("respondsToSelector:"), w.runtime.selector(name)) == 0) return error.NoSuchSwitch;
        w.set(u8, target, name, 0);
    }

    fn string(w: *const WebKit, text: [*:0]const u8) !Id {
        const f: *const fn (Id, Sel, [*:0]const u8) callconv(.c) Id = @ptrCast(w.runtime.msgSend);
        return f(try w.class("NSString"), w.runtime.selector("stringWithUTF8String:"), text);
    }

    /// Runs `work` on the thread that AppKit has, and waits for its end.
    fn onMain(w: *WebKit, comptime Work: type, work: Work) @typeInfo(@TypeOf(Work.do)).@"fn".return_type.? {
        const Call = struct {
            w: *WebKit,
            work: Work,
            result: @typeInfo(@TypeOf(Work.do)).@"fn".return_type.? = undefined,

            fn call(ctx: ?*anyopaque) callconv(.c) void {
                const c: *@This() = @ptrCast(@alignCast(ctx.?));
                c.result = c.work.do(c.w);
            }
        };
        var c: Call = .{ .w = w, .work = work };
        w.runtime.dispatchSync(w.runtime.main_queue, &c, Call.call);
        return c.result;
    }

    fn open(ctx: *anyopaque) anyerror!void {
        const w: *WebKit = @ptrCast(@alignCast(ctx));
        return w.onMain(struct {
            pub fn do(_: @This(), self: *WebKit) anyerror!void {
                return self.make();
            }
        }, .{});
    }

    fn make(w: *WebKit) !void {
        const configuration = w.object(try w.class("WKWebViewConfiguration"), "new");
        w.set(Id, configuration, "setWebsiteDataStore:", w.object(try w.class("WKWebsiteDataStore"), "nonPersistentDataStore"));
        const preferences = w.object(configuration, "preferences");
        // None: a page that is not in view goes on like one that is.
        w.set(isize, preferences, "setInactiveSchedulingPolicy:", 2);
        w.set(u8, preferences, "setJavaScriptCanOpenWindowsAutomatically:", 1);
        try w.turnOff(preferences, "_setPageVisibilityBasedProcessSuppressionEnabled:");
        try w.turnOff(preferences, "_setHiddenPageDOMTimerThrottlingEnabled:");
        const delegate = w.object(try w.delegateClass(), "new");
        w.runtime.setIvar(delegate, w.runtime.ivarOf(try w.class(delegate_name), "owner").?, w);
        const page = try w.placed(configuration, delegate);
        w.set(Id, page, "setNavigationDelegate:", delegate);
        w.page = page;
    }

    /// A page view in a window of its own: behind all others, never the one that
    /// has the focus, and told that it is seen.
    fn placed(w: *WebKit, configuration: Id, delegate: Id) !Id {
        const init_view: *const fn (Id, Sel, Rect, Id) callconv(.c) Id = @ptrCast(w.runtime.msgSend);
        const page = init_view(w.object(try w.class("WKWebView"), "alloc"), w.runtime.selector("initWithFrame:configuration:"), whole, configuration);
        w.set(Id, page, "setUIDelegate:", delegate);
        try w.turnOff(page, "_setWindowOcclusionDetectionEnabled:");
        const init_window: *const fn (Id, Sel, Rect, usize, usize, u8) callconv(.c) Id = @ptrCast(w.runtime.msgSend);
        // No border (0), in a buffer (2), made now.
        const window = init_window(w.object(try w.class("NSWindow"), "alloc"), w.runtime.selector("initWithContentRect:styleMask:backing:defer:"), whole, 0, 2, 0);
        w.set(u8, window, "setReleasedWhenClosed:", 0);
        w.set(u8, window, "setIgnoresMouseEvents:", 1);
        // One below the desktop's own (`kCGDesktopWindowLevelKey`).
        w.set(isize, window, "setLevel:", w.runtime.windowLevel(2) - 1);
        w.set(Id, window, "setContentView:", page);
        const front: *const fn (Id, Sel) callconv(.c) void = @ptrCast(w.runtime.msgSend);
        front(window, w.runtime.selector("orderFrontRegardless"));
        if (w.window == null) w.window = window;
        return page;
    }

    const delegate_name = "CranePerfBenchPage";

    /// The class whose object hears that a page has loaded, that it could not, that
    /// its process ended, and that it wants another window.
    fn delegateClass(w: *WebKit) !Id {
        if (w.runtime.getClass(delegate_name)) |made| return made;
        const made = w.runtime.allocateClass(try w.class("NSObject"), delegate_name, 0) orelse return error.NoClass;
        if (w.runtime.addIvar(made, "owner", @sizeOf(usize), std.math.log2_int(usize, @alignOf(usize)), "^v") == 0) return error.NoClass;
        const Heard = struct {
            fn finished(self: Id, _: Sel, _: Id, _: ?Id) callconv(.c) void {
                ownerOf(self).end(false);
            }
            fn failed(self: Id, _: Sel, _: Id, _: ?Id, _: ?Id) callconv(.c) void {
                ownerOf(self).end(true);
            }
            fn gone(_: Id, _: Sel, _: Id) callconv(.c) void {
                std.debug.print("perf_bench: safari-view: the page's process ended\n", .{});
                std.process.exit(4);
            }
            fn another(self: Id, _: Sel, _: Id, configuration: Id, _: ?Id, _: ?Id) callconv(.c) ?Id {
                return ownerOf(self).placed(configuration, self) catch null;
            }
            fn ownerOf(self: Id) *WebKit {
                // WebKit calls with the object alone, so the runtime is asked anew.
                const of: *const fn (Id, [*:0]const u8, *?*anyopaque) callconv(.c) ?*anyopaque = @ptrCast(@alignCast(std.c.dlsym(std.c.dlopen("/usr/lib/libobjc.A.dylib", .{ .NOW = true }), "object_getInstanceVariable").?));
                var owner: ?*anyopaque = null;
                _ = of(self, "owner", &owner);
                return @ptrCast(@alignCast(owner.?));
            }
        };
        for ([_]struct { [*:0]const u8, *const anyopaque, [*:0]const u8 }{
            .{ "webView:didFinishNavigation:", &Heard.finished, "v@:@@" },
            .{ "webView:didFailNavigation:withError:", &Heard.failed, "v@:@@@" },
            .{ "webView:didFailProvisionalNavigation:withError:", &Heard.failed, "v@:@@@" },
            .{ "webViewWebContentProcessDidTerminate:", &Heard.gone, "v@:@" },
            .{ "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:", &Heard.another, "@@:@@@@" },
        }) |m| if (w.runtime.addMethod(made, w.runtime.selector(m[0]), m[1], m[2]) == 0) return error.NoClass;
        w.runtime.registerClass(made);
        return made;
    }

    fn end(w: *WebKit, failed: bool) void {
        w.failed = failed;
        w.loaded.set(w.io);
    }

    fn load(ctx: *anyopaque, url: [:0]const u8) anyerror!void {
        const w: *WebKit = @ptrCast(@alignCast(ctx));
        w.loaded.reset();
        try w.onMain(struct {
            url: [:0]const u8,
            pub fn do(l: @This(), self: *WebKit) anyerror!void {
                const with: *const fn (Id, Sel, Id) callconv(.c) ?Id = @ptrCast(self.runtime.msgSend);
                const address = with(try self.class("NSURL"), self.runtime.selector("URLWithString:"), try self.string(l.url)) orelse return error.BadUrl;
                const request = with(try self.class("NSURLRequest"), self.runtime.selector("requestWithURL:"), address) orelse return error.BadUrl;
                _ = with(self.page orelse return error.NoSession, self.runtime.selector("loadRequest:"), request);
            }
        }, .{ .url = url });
        w.loaded.waitUncancelable(w.io);
        if (w.failed) return error.PageDidNotLoad;
    }

    fn close(ctx: *anyopaque) void {
        const w: *WebKit = @ptrCast(@alignCast(ctx));
        w.onMain(struct {
            pub fn do(_: @This(), self: *WebKit) void {
                const f: *const fn (Id, Sel) callconv(.c) void = @ptrCast(self.runtime.msgSend);
                if (self.window) |window| f(window, self.runtime.selector("close"));
                self.window = null;
                self.page = null;
            }
        }, .{});
    }
};

test "the runner's three commands reach the view, and what it cannot do is an error of WebDriver's (GitHub #1799)" {
    const io = testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var fake: Fake = .{};
    const thread = try std.Thread.spawn(.{}, serve, .{ testing.allocator, io, &listener, fake.view(), @as(?u32, 5) });
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const port = listener.socket.address.getPort();
    // As the runner drives safaridriver.
    const s = try webdriver.Session.create(arena, io, port, "safari", 5_000);
    try s.navigate("http://127.0.0.1:8080/workloads/overhead.html?perf=1");
    try testing.expectError(error.NavigateFailed, s.navigate("http://127.0.0.1:1/not-there"));
    s.delete(testing.allocator);
    const unknown = try webdriver.request(arena, io, port, "GET", "/session/view/title", null);
    try testing.expectEqual(@as(u16, 404), unknown.status);
    try testing.expect(std.mem.indexOf(u8, unknown.body, "\"unknown command\"") != null);
    thread.join();
    try testing.expectEqualStrings("open;load http://127.0.0.1:8080/workloads/overhead.html?perf=1;load http://127.0.0.1:1/not-there;close;", fake.seen[0..fake.len]);
}

const Fake = struct {
    seen: [256]u8 = undefined,
    len: usize = 0,

    fn view(f: *Fake) View {
        return .{ .ctx = f, .vtable = &.{ .open = open, .load = load, .close = close } };
    }
    fn say(f: *Fake, comptime fmt: []const u8, args: anytype) void {
        f.len += (std.fmt.bufPrint(f.seen[f.len..], fmt, args) catch return).len;
    }
    fn open(ctx: *anyopaque) anyerror!void {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        f.say("open;", .{});
    }
    fn load(ctx: *anyopaque, url: [:0]const u8) anyerror!void {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        f.say("load {s};", .{url});
        if (std.mem.endsWith(u8, url, "not-there")) return error.PageDidNotLoad;
    }
    fn close(ctx: *anyopaque) void {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        f.say("close;", .{});
    }
};
