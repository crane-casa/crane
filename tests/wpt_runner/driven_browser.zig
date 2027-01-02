//! The browser of the web tests as a program of its own (GitHub #2040): `crane` as it ships, started with its DevTools pipe (webdriver's child.zig, as
//! crane-webdriver starts it) and driven over that: each file has a window of its own in the one browser context, and what testdriver asks for goes as
//! `Crane.webDriverCommand` and `Crane.bidiCommand` (docs/devtools.md) to the window that it is meant for.
//!
//! One thread has all of it. What a page answers or tells comes while that waits (`spinUntil`), as in the runner that has the browser in it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const clock = @import("clock");
const platform = @import("platform");
const webdriver = @import("webdriver");
const wire = webdriver.wire;

const log = std.log.scoped(.driven_browser);

pub const Error = error{ OutOfMemory, BrowserGone, Timeout };

pub const Options = struct {
    /// The program: a path, or a name that lies beside this one.
    program: []const u8 = "crane",
    /// Its arguments beside those that child.zig gives. BORROWED.
    arguments: []const []const u8 = &.{},
    /// The inner size of each file's window.
    width: u32,
    height: u32,
};

pub const DrivenBrowser = struct {
    allocator: Allocator,
    options: Options,
    browser: webdriver.Browser,
    last_id: i64 = 0,
    calls: std.AutoHashMapUnmanaged(i64, Call) = .empty,
    windows: std.ArrayList(*Window) = .empty,
    /// The service workers that are registered, as the browser tells of them.
    registrations: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// How many of its windows have opened until now.
    opened: u64 = 0,
    /// The browser context of every file. OWNED; empty: none has run.
    context: []u8 = &.{},
    /// The current window, by its handle.
    current: ?u64 = null,
    /// The program ended, or its pipe.
    is_gone: bool = false,
    /// How long the browser itself, none of whose pages is asked, may take for an answer: as a page under a long timeout.
    patience_ms: u64 = 60_000,
    /// The test that runs, which hears the events of BiDi's.
    far: ?*Far = null,

    /// Who waits for an answer.
    const Call = struct {
        /// The window that is asked; null: the browser is.
        window: ?u64,
        context: *anyopaque,
        done: *const fn (context: *anyopaque, said: Said) void,
    };

    /// `text` is the whole message, BORROWED. `gone`: no answer comes, for the window has closed or crashed, or the browser has ended.
    pub const Said = union(enum) { text: []const u8, gone };

    pub const Window = struct {
        id: u64,
        target: []u8,
        session: []u8,
        has_crashed: bool = false,
        /// The remote end's current browsing context is the top-level one again from the next command on.
        starts_at_top: bool = false,
        loader: [32]u8 = @splat(0),
        coming: ?[32]u8 = null,
        is_loaded: bool = false,
        has_moved: bool = false,
        /// Why no page came of the last navigation. OWNED.
        failure: ?[]u8 = null,

        fn destroy(self: *Window, allocator: Allocator) void {
            if (self.failure) |text| allocator.free(text);
            allocator.free(self.target);
            allocator.free(self.session);
            allocator.destroy(self);
        }
    };

    pub fn create(allocator: Allocator, options: Options) !*DrivenBrowser {
        const self = try allocator.create(DrivenBrowser);
        errdefer allocator.destroy(self);
        const child: webdriver.child.Options = .{ .program = options.program, .arguments = options.arguments };
        const starter = child.starter();
        var why: webdriver.Why = .{};
        const wanted: webdriver.Wanted = .{};
        const browser = starter.start(starter.context, allocator, &wanted, &why) catch |err| {
            log.err("no browser: {s}", .{why.text});
            return err;
        };
        self.* = .{ .allocator = allocator, .options = options, .browser = browser };
        errdefer self.destroyIt();
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        _ = try self.ask(arena.allocator(), null, "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true,\"filter\":[{\"type\":\"page\"}]}", self.patience_ms);
        return self;
    }

    /// The program is ended, whatever it does: it has not answered.
    pub fn kill(self: *DrivenBrowser) void {
        platform.killPageProcess(webdriver.child.processOf(&self.browser));
    }

    pub fn destroy(self: *DrivenBrowser) void {
        self.destroyIt();
        self.allocator.destroy(self);
    }

    fn destroyIt(self: *DrivenBrowser) void {
        self.forgetCalls(null);
        self.browser.end(self.browser.context);
        self.calls.deinit(self.allocator);
        for (self.windows.items) |window| window.destroy(self.allocator);
        self.windows.deinit(self.allocator);
        self.registrations.deinit(self.allocator);
        self.allocator.free(self.context);
    }

    // ------------------------------------------------------------------ calls

    /// `method`, answered later, once. `window` null: the browser itself.
    pub fn post(self: *DrivenBrowser, window: ?*const Window, method: []const u8, params: []const u8, call: Call) Error!void {
        self.last_id += 1;
        try self.calls.put(self.allocator, self.last_id, call);
        errdefer _ = self.calls.remove(self.last_id);
        try self.send(self.last_id, window, method, params);
    }

    /// `method`, whose answer nobody waits for.
    pub fn tell(self: *DrivenBrowser, window: ?*const Window, method: []const u8, params: []const u8) Error!void {
        self.last_id += 1;
        try self.send(self.last_id, window, method, params);
    }

    fn send(self: *DrivenBrowser, id: i64, window: ?*const Window, method: []const u8, params: []const u8) Error!void {
        const session = if (window) |its| its.session else "";
        const text = if (session.len == 0)
            try std.fmt.allocPrint(self.allocator, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, params })
        else
            try std.fmt.allocPrint(self.allocator, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s},\"sessionId\":\"{s}\"}}", .{ id, method, params, session });
        defer self.allocator.free(text);
        self.browser.link.send(text) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Closed => {
                self.ended();
                return error.BrowserGone;
            },
        };
    }

    /// An answer that somebody waits for, or has given up. OWNED by whoever waits, and by the answer after that.
    pub const Waiter = struct {
        allocator: Allocator,
        /// OWNED.
        text: ?[]u8 = null,
        is_over: bool = false,
        is_abandoned: bool = false,

        pub fn create(allocator: Allocator) Allocator.Error!*Waiter {
            const self = try allocator.create(Waiter);
            self.* = .{ .allocator = allocator };
            return self;
        }

        pub fn call(self: *Waiter, window: ?*const Window) Call {
            return .{ .window = if (window) |its| its.id else null, .context = self, .done = done };
        }

        fn done(context: *anyopaque, said: Said) void {
            const self: *Waiter = @ptrCast(@alignCast(context));
            self.is_over = true;
            if (self.is_abandoned) return self.letGo();
            if (said == .text) self.text = self.allocator.dupe(u8, said.text) catch null;
        }

        pub fn met(context: *anyopaque) bool {
            const self: *const Waiter = @ptrCast(@alignCast(context));
            return self.is_over;
        }

        /// Nobody waits for it any more.
        pub fn letGo(self: *Waiter) void {
            if (!self.is_over) {
                self.is_abandoned = true;
                return;
            }
            if (self.text) |text| self.allocator.free(text);
            self.allocator.destroy(self);
        }
    };

    /// `method`'s result, in `arena`; null where it is refused.
    pub fn ask(self: *DrivenBrowser, arena: Allocator, window: ?*const Window, method: []const u8, params: []const u8, limit_ms: u64) Error!?Value {
        const waiter = try self.begin(window, method, params);
        defer waiter.letGo();
        return self.resultBy(arena, waiter, limit_ms);
    }

    /// `method`, whose answer the caller waits for, and lets go.
    pub fn begin(self: *DrivenBrowser, window: ?*const Window, method: []const u8, params: []const u8) Error!*Waiter {
        const waiter = try Waiter.create(self.allocator);
        errdefer self.allocator.destroy(waiter);
        try self.post(window, method, params, waiter.call(window));
        return waiter;
    }

    fn resultBy(self: *DrivenBrowser, arena: Allocator, waiter: *Waiter, limit_ms: u64) Error!?Value {
        self.spinUntil(waiter, Waiter.met, limit_ms);
        if (!waiter.is_over) return error.Timeout;
        return resultOf(arena, waiter.text orelse return error.BrowserGone);
    }

    /// The result in the message `text`; null: it is a refusal.
    fn resultOf(arena: Allocator, text: []const u8) Allocator.Error!?Value {
        const said = std.json.parseFromSliceLeaky(Value, arena, text, .{ .allocate = .alloc_always }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
        return member(said, "result");
    }

    // ------------------------------------------------------------------- what it says

    /// What the browser says is heard until `met`, for so long at most, or until it has ended. `met` is asked behind each message: what depends on the
    /// time of day is the caller's to bound.
    pub fn spinUntil(self: *DrivenBrowser, context: *anyopaque, met: *const fn (context: *anyopaque) bool, limit_ms: u64) void {
        const began = clock.monotonicMillis();
        while (!met(context) and !self.is_gone) {
            const passed: u64 = @intCast(@max(0, clock.monotonicMillis() - began));
            if (passed >= limit_ms) return;
            var wait_ns: u64 = (limit_ms - passed) * std.time.ns_per_ms;
            while (self.browser.link.receive(wait_ns)) |text| {
                defer self.allocator.free(text);
                self.hear(text) catch |err| log.err("what the browser said is lost: {t}", .{err});
                wait_ns = 0;
            }
            if (self.browser.link.closed) self.ended();
        }
    }

    fn ended(self: *DrivenBrowser) void {
        self.is_gone = true;
        self.forgetCalls(null);
    }

    /// Nobody answers those who wait for `window`, or, where that is null, for anything.
    fn forgetCalls(self: *DrivenBrowser, window: ?u64) void {
        while (true) {
            var all = self.calls.iterator();
            const id, const call = while (all.next()) |one| {
                if (window == null or one.value_ptr.window == window) break .{ one.key_ptr.*, one.value_ptr.* };
            } else return;
            _ = self.calls.remove(id);
            call.done(call.context, .gone);
        }
    }

    fn hear(self: *DrivenBrowser, text: []const u8) Allocator.Error!void {
        // (An answer begins with its id, in every form that Crane writes.)
        if (webdriver.responseId(text)) |id| {
            const call = self.calls.fetchRemove(id) orelse return;
            return call.value.done(call.value.context, .{ .text = text });
        }
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const said = std.json.parseFromSliceLeaky(Value, arena_state.allocator(), text, .{}) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory;
        const event = std.meta.stringToEnum(Event, textOf(said, "method")) orelse return;
        const params = member(said, "params") orelse return;
        switch (event) {
            .@"Target.attachedToTarget" => return self.attached(params),
            .@"Target.detachedFromTarget" => return self.detached(textOf(params, "sessionId")),
            else => {},
        }
        const session = textOf(said, "sessionId");
        const window = for (self.windows.items) |one| {
            if (std.mem.eql(u8, one.session, session)) break one;
        } else return;
        return self.heardOf(window, event, params);
    }

    const Event = enum {
        @"Target.attachedToTarget",
        @"Target.detachedFromTarget",
        @"Page.frameStartedNavigating",
        @"Page.frameNavigated",
        @"Page.navigatedWithinDocument",
        @"Page.lifecycleEvent",
        @"Page.frameStoppedLoading",
        @"Page.javascriptDialogOpening",
        @"Crane.navigationFailed",
        @"Crane.bidiEvent",
        @"ServiceWorker.workerRegistrationUpdated",
        @"Inspector.targetCrashed",
    };

    /// (As a WebDriver session hears it: src/webdriver/session.zig.)
    fn heardOf(self: *DrivenBrowser, window: *Window, event: Event, params: Value) Allocator.Error!void {
        const frame = member(params, "frame") orelse params;
        const id = if (member(params, "frame") == null) textOf(params, "frameId") else textOf(frame, "id");
        const is_top = std.mem.eql(u8, id, window.target);
        switch (event) {
            .@"Target.attachedToTarget", .@"Target.detachedFromTarget" => {},
            .@"Page.frameStartedNavigating" => if (is_top) {
                const kind = textOf(params, "navigationType");
                if (std.mem.eql(u8, kind, "sameDocument") or std.mem.eql(u8, kind, "historySameDocument")) return;
                window.coming = loaderOf(params);
            },
            .@"Page.frameNavigated" => if (is_top and std.mem.eql(u8, textOf(params, "type"), "BackForwardCacheRestore")) {
                window.loader = loaderOf(frame);
                window.coming = null;
                window.is_loaded = true;
                window.has_moved = true;
            },
            .@"Page.navigatedWithinDocument" => if (is_top) {
                window.has_moved = true;
            },
            .@"Page.lifecycleEvent" => if (is_top) {
                const loader = loaderOf(params);
                const name = textOf(params, "name");
                if (std.mem.eql(u8, name, "init")) {
                    window.loader = loader;
                    window.is_loaded = false;
                    window.has_moved = true;
                    if (window.coming) |coming| if (std.mem.eql(u8, &coming, &loader)) {
                        window.coming = null;
                    };
                } else if (std.mem.eql(u8, name, "load") and std.mem.eql(u8, &loader, &window.loader)) window.is_loaded = true;
            },
            .@"Page.frameStoppedLoading" => if (is_top) {
                if (window.coming != null) window.has_moved = true else window.is_loaded = true;
                window.coming = null;
            },
            // Nobody sits before the browser: a dialog is closed as it opens, as where the browser has no one to show it to, and a page may be left.
            .@"Page.javascriptDialogOpening" => self.tell(window, "Page.handleJavaScriptDialog", if (std.mem.eql(u8, textOf(params, "type"), "beforeunload")) "{\"accept\":true}" else "{\"accept\":false}") catch |err| if (err == error.OutOfMemory) return error.OutOfMemory,
            .@"Crane.navigationFailed" => {
                const text = try self.allocator.dupe(u8, textOf(params, "errorText"));
                if (window.failure) |old| self.allocator.free(old);
                window.failure = text;
            },
            .@"Crane.bidiEvent" => if (self.far) |far| if (far.hears(window.id)) if (far.sink) |sink| {
                const its = member(params, "params") orelse return;
                const text = try std.json.Stringify.valueAlloc(self.allocator, its, .{});
                defer self.allocator.free(text);
                sink.emit(sink.context, textOf(params, "method"), text);
            },
            .@"ServiceWorker.workerRegistrationUpdated" => {
                const all = member(params, "registrations") orelse return;
                if (all == .array) for (all.array.items) |one| {
                    const its = std.fmt.parseInt(u64, textOf(one, "registrationId"), 10) catch continue;
                    const is_gone = member(one, "isDeleted") orelse continue;
                    if (is_gone == .bool and is_gone.bool) _ = self.registrations.remove(its) else try self.registrations.put(self.allocator, its, {});
                };
            },
            .@"Inspector.targetCrashed" => {
                window.has_crashed = true;
                self.forgetCalls(window.id);
            },
        }
    }

    /// A window has opened. It goes on at once, as one that no client holds: what its page does depends on that (a popup of a form whose frame is removed
    /// behind it: referrer-policy/generic/inheritance/popup-inheritance-form-submission.html). Nobody hears its dialogs, so the browser closes them.
    fn attached(self: *DrivenBrowser, params: Value) Allocator.Error!void {
        const info = member(params, "targetInfo") orelse return;
        const target = textOf(info, "targetId");
        const id = (webdriver.parseFrameId(target) orelse return).navigable_id;
        const window = try self.allocator.create(Window);
        window.* = .{ .id = id, .target = &.{}, .session = &.{} };
        errdefer window.destroy(self.allocator);
        window.target = try self.allocator.dupe(u8, target);
        window.session = try self.allocator.dupe(u8, textOf(params, "sessionId"));
        const hears_log = if (self.far) |far| far.hears(null) else false;
        const all = [_][2][]const u8{
            .{ wire.bidi_method, Far.subscribes_to_log },
            .{ "Inspector.enable", "{}" },
            .{ wire.enable, "{}" },
        };
        // (Of another browser context is the page alone that the browser began with. Nobody asks it anything.)
        if (self.context.len == 0 or !std.mem.eql(u8, textOf(info, "browserContextId"), self.context)) return window.destroy(self.allocator);
        for (if (hears_log) all[0..] else all[1..]) |its| self.tell(window, its[0], its[1]) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory;
        try self.windows.append(self.allocator, window);
        self.opened += 1;
    }

    fn detached(self: *DrivenBrowser, session: []const u8) void {
        for (self.windows.items, 0..) |window, i| if (std.mem.eql(u8, window.session, session)) {
            _ = self.windows.orderedRemove(i);
            self.forgetCalls(window.id);
            return window.destroy(self.allocator);
        };
    }

    // ------------------------------------------------------------------- windows

    /// An empty window for a file, alone in the browser context that all files have: what earlier pages fetched, stored and cached is there, as in the one
    /// session that wptrunner has of a browser. Put back is what the runner that has the browser in it puts back (wpt_browser.zig `runTest`): no window of
    /// an earlier file is open, and there is no cookie, no control of cookies and no permission that a test gave. error.Timeout: the browser stands still;
    /// error.WindowStays: a window of an earlier file does.
    pub fn openFile(self: *DrivenBrowser) (Error || error{ NoWindow, WindowStays })!void {
        if (self.is_gone) return error.BrowserGone;
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        self.current = null;
        if (self.context.len == 0) {
            const made = try self.ask(arena, null, "Target.createBrowserContext", "{}", self.patience_ms) orelse return error.NoWindow;
            self.context = try self.allocator.dupe(u8, textOf(made, "browserContextId"));
        }
        const old = self.windows.items.len;
        for (self.windows.items) |window| try self.close(arena, window);
        const opened = try self.ask(arena, null, "Target.createTarget", try std.fmt.allocPrint(arena, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\",\"width\":{d},\"height\":{d}}}", .{ self.context, self.options.width, self.options.height }), self.patience_ms) orelse return error.NoWindow;
        const id = (webdriver.parseFrameId(textOf(opened, "targetId")) orelse return error.NoWindow).navigable_id;
        var wait: WaitFor = .{ .browser = self, .window = id, .goal = .is_open };
        self.spinUntil(&wait, WaitFor.met, self.patience_ms);
        if (self.is_gone) return error.BrowserGone;
        if (self.windowById(id) == null) return error.Timeout;
        for ([_][2][]const u8{
            .{ "Page.enable", "{}" },
            .{ "Page.setLifecycleEventsEnabled", "{\"enabled\":true}" },
            .{ "ServiceWorker.enable", "{}" },
        }) |its| try self.tell(self.windowById(id), its[0], its[1]);
        if (old != 0) try self.closeAllBut(arena, id);
        // Behind the last script of the pages that go, which may set a cookie as it runs.
        const its_context = try std.fmt.allocPrint(arena, "{{\"browserContextId\":\"{s}\"}}", .{self.context});
        try self.tell(null, "Storage.clearCookies", its_context);
        try self.tell(null, "Browser.resetPermissions", its_context);
        _ = try self.ask(arena, self.windowById(id), "Network.setCookieControls", "{\"enableThirdPartyCookieRestriction\":false}", self.patience_ms);
        self.current = id;
    }

    fn close(self: *DrivenBrowser, arena: Allocator, window: *const Window) Error!void {
        try self.tell(null, "Target.closeTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\"}}", .{window.target}));
    }

    /// `id` is the one window. (A page that goes may open another one, which goes after it.)
    fn closeAllBut(self: *DrivenBrowser, arena: Allocator, id: u64) (Error || error{WindowStays})!void {
        var told: std.AutoHashMapUnmanaged(u64, void) = .empty;
        const began = clock.monotonicMillis();
        while (true) {
            var wait: Alone = .{ .browser = self, .opened_before = self.opened };
            const passed: u64 = @intCast(@max(0, clock.monotonicMillis() - began));
            self.spinUntil(&wait, Alone.met, self.patience_ms -| passed);
            if (self.is_gone) return error.BrowserGone;
            if (self.windows.items.len <= 1) return;
            if (passed >= self.patience_ms) return error.WindowStays;
            for (self.windows.items) |window| {
                if (window.id == id or (try told.getOrPut(arena, window.id)).found_existing) continue;
                try self.close(arena, window);
            }
        }
    }

    /// Only the window is there, or another one has opened.
    const Alone = struct {
        browser: *DrivenBrowser,
        opened_before: u64,

        fn met(context: *anyopaque) bool {
            const self: *const Alone = @ptrCast(@alignCast(context));
            return self.browser.windows.items.len <= 1 or self.browser.opened != self.opened_before;
        }
    };

    const WaitFor = struct {
        browser: *DrivenBrowser,
        window: u64,
        goal: enum { is_open, is_there },

        fn met(context: *anyopaque) bool {
            const self: *const WaitFor = @ptrCast(@alignCast(context));
            const window = self.browser.windowById(self.window) orelse return self.goal == .is_there;
            return self.goal == .is_open or window.has_crashed or window.failure != null or (window.has_moved and window.coming == null and window.is_loaded);
        }
    };

    pub fn windowById(self: *const DrivenBrowser, id: u64) ?*Window {
        for (self.windows.items) |window| if (window.id == id) return window;
        return null;
    }

    pub fn currentWindow(self: *const DrivenBrowser) ?*Window {
        return self.windowById(self.current orelse return null);
    }

    /// The current window goes to `url` and has loaded it, by the time of day `deadline_ms`. Why no page came, if none did, BORROWED from the window.
    /// `behind` is called at once: what it says to the window waits there until the document has come (src/devtools/held_commands.zig), and is done before its
    /// scripts. `went_to` is that document.
    pub fn navigate(self: *DrivenBrowser, url: []const u8, deadline_ms: i64, context: *anyopaque, behind: *const fn (context: *anyopaque) Error!void, went_to: *[32]u8) Error!?[]const u8 {
        const window = self.currentWindow() orelse return error.BrowserGone;
        const id = window.id;
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        window.has_moved = false;
        window.starts_at_top = true;
        if (window.failure) |old| self.allocator.free(old);
        window.failure = null;
        const going = try self.begin(window, "Page.navigate", try std.fmt.allocPrint(arena, "{{\"url\":{f}}}", .{std.json.fmt(url, .{})}));
        defer going.letGo();
        try behind(context);
        const answer = try self.resultBy(arena, going, leftUntil(deadline_ms));
        if (answer == null) return "the address was refused";
        went_to.* = loaderOf(answer.?);
        // It stayed in its document, or no document comes: a download, a 204.
        if (textOf(answer.?, "loaderId").len == 0) return null;
        // (The word that it has begun may come behind the answer.)
        if (self.windowById(id)) |its| if (!its.has_moved) {
            its.loader = went_to.*;
        };
        var wait: WaitFor = .{ .browser = self, .window = id, .goal = .is_there };
        self.spinUntil(&wait, WaitFor.met, leftUntil(deadline_ms));
        if (!WaitFor.met(&wait)) return error.Timeout;
        return if (self.windowById(id)) |its| its.failure else null;
    }

    /// The text that an answer of `Runtime.evaluate`'s, the message `text`, brings, in `arena`. Null: it brings none.
    pub fn evaluated(arena: Allocator, text: []const u8) Allocator.Error!?[]const u8 {
        const value = member(member(try resultOf(arena, text) orelse return null, "result") orelse return null, "value") orelse return null;
        return if (value == .string) value.string else null;
    }

    /// What `script` comes to in the current window, a text, in `arena`. Null: it is none, or it threw.
    pub fn evaluate(self: *DrivenBrowser, arena: Allocator, script: []const u8, limit_ms: u64) Error!?[]const u8 {
        const window = self.currentWindow() orelse return null;
        const answer = try self.ask(arena, window, "Runtime.evaluate", try evaluateParams(arena, script), limit_ms) orelse return null;
        const value = member(member(answer, "result") orelse return null, "value") orelse return null;
        return if (value == .string) value.string else null;
    }

    pub fn evaluateParams(arena: Allocator, script: []const u8) Allocator.Error![]u8 {
        return std.fmt.allocPrint(arena, "{{\"returnByValue\":true,\"expression\":{f}}}", .{std.json.fmt(script, .{})});
    }

    /// A script that runs in the current window runs no further.
    pub fn stopScript(self: *DrivenBrowser) void {
        self.tell(self.currentWindow() orelse return, "Runtime.terminateExecution", "{}") catch {};
    }

    /// The program is gone, or a page of the file has crashed.
    pub fn hasCrashed(self: *const DrivenBrowser) bool {
        if (self.is_gone) return true;
        return for (self.windows.items) |window| {
            if (window.has_crashed) break true;
        } else false;
    }
};

pub fn leftUntil(deadline_ms: i64) u64 {
    return @intCast(@max(0, deadline_ms - clock.monotonicMillis()));
}

/// What testdriver's client has of it (testdriver_client.zig `ClientOf`).
pub const Far = struct {
    pub const Source = *DrivenBrowser;
    pub const Command = wire.Command;
    pub const ErrorCode = wire.ErrorCode;
    pub const Timeouts = struct { script: ?u64 = wire.protocol.Timeouts.default_script, implicit: u64 = 0 };
    pub const Request = struct {
        command: Command,
        id: []const u8 = "",
        id2: []const u8 = "",
        parameters: Value = .null,
        timeouts: Timeouts = .{},
    };
    pub const Answer = union(enum) { success: []const u8, failure: wire.Failure };
    pub const Completion = struct {
        context: *anyopaque,
        done: *const fn (context: *anyopaque, answer: Answer) void,
    };
    pub const EventSink = struct {
        context: *anyopaque,
        emit: *const fn (context: *anyopaque, method: []const u8, params: []const u8) void,
    };

    allocator: Allocator,
    browser: *DrivenBrowser,
    /// Who hears the events of BiDi's that it has subscribed to.
    sink: ?EventSink = null,
    /// What it has subscribed to, a window each. A page that was asked for its log goes on to tell it, and what nobody subscribes to any more is heard no further.
    subscriptions: std.ArrayList(struct { id: u32, window: ?u64 }) = .empty,
    last_subscription: u32 = 0,

    /// The one event that the remote end has (src/webdriver/bidi_log.zig).
    const subscribes_to_log = "{\"method\":\"session.subscribe\",\"params\":{\"events\":[\"log.entryAdded\"]}}";

    pub fn create(allocator: Allocator, browser: *DrivenBrowser) Allocator.Error!*Far {
        const self = try allocator.create(Far);
        self.* = .{ .allocator = allocator, .browser = browser };
        return self;
    }

    pub fn destroy(self: *Far) void {
        self.end();
        self.subscriptions.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn begin(self: *Far, window: u64, sink: EventSink) void {
        self.browser.current = window;
        if (self.browser.currentWindow()) |its| its.starts_at_top = true;
        self.browser.far = self;
        self.sink = sink;
    }

    pub fn end(self: *Far) void {
        if (self.browser.far == self) self.browser.far = null;
        self.sink = null;
        self.subscriptions.clearRetainingCapacity();
    }

    /// Whether the events of `window` are subscribed to; null: of a window that is still to come.
    fn hears(self: *const Far, window: ?u64) bool {
        return for (self.subscriptions.items) |one| {
            if (one.window == null or one.window == window) break true;
        } else false;
    }

    pub fn spinUntil(self: *Far, context: *anyopaque, met: *const fn (context: *anyopaque) bool, limit_ms: u64) void {
        self.browser.spinUntil(context, met, limit_ms);
    }

    pub fn globalPrivacyControl(self: *Far, asked: ?bool) !bool {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const answer = try if (asked) |gpc|
            self.browser.ask(arena.allocator(), null, "Browser.setGlobalPrivacyControl", if (gpc) "{\"gpc\":true}" else "{\"gpc\":false}", self.browser.patience_ms)
        else
            self.browser.ask(arena.allocator(), null, "Browser.getGlobalPrivacyControl", "{}", self.browser.patience_ms);
        const gpc = member(answer orelse return error.Refused, "gpc") orelse return error.Refused;
        return gpc == .bool and gpc.bool;
    }

    pub fn run(self: *Far, request: Request, completion: Completion) error{OutOfMemory}!void {
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const browser = self.browser;
        switch (request.command) {
            // The windows are the browser's to know of, and no page's.
            .get_window_handles => {
                var text: std.ArrayList(u8) = .empty;
                try text.append(arena, '[');
                for (browser.windows.items, 0..) |window, i| try text.print(arena, "{s}\"{d}\"", .{ if (i == 0) "" else ",", window.id });
                try text.append(arena, ']');
                return completion.done(completion.context, .{ .success = text.items });
            },
            .switch_to_window => {
                const window = browser.windowById(std.fmt.parseInt(u64, textOf(request.parameters, "handle"), 10) catch 0) orelse return noWindow(completion);
                browser.current = window.id;
                window.starts_at_top = true;
                return completion.done(completion.context, .{ .success = "null" });
            },
            else => {},
        }
        const window = browser.currentWindow() orelse return noWindow(completion);
        var params: std.ArrayList(u8) = .empty;
        try params.print(arena, "{{\"command\":\"{t}\"", .{request.command});
        for ([_][2][]const u8{ .{ "id", request.id }, .{ "id2", request.id2 } }) |its| if (its[1].len != 0) try params.print(arena, ",\"{s}\":{f}", .{ its[0], std.json.fmt(its[1], .{}) });
        if (request.timeouts.script) |ms| try params.print(arena, ",\"script\":{d}", .{ms});
        if (request.timeouts.implicit != 0) try params.print(arena, ",\"implicit\":{d}", .{request.timeouts.implicit});
        if (window.starts_at_top) try params.appendSlice(arena, ",\"top\":true");
        window.starts_at_top = false;
        if (request.parameters != .null) try params.print(arena, ",\"parameters\":{f}", .{std.json.fmt(request.parameters, .{})});
        try params.append(arena, '}');
        return self.post(window, wire.method, params.items, completion);
    }

    /// A command that names a window is asked of that, and any other of the current one. Subscriptions are kept here, for they may be to every window.
    pub fn runBidi(self: *Far, method: []const u8, params: Value, completion: Completion) error{OutOfMemory}!void {
        if (std.mem.eql(u8, method, "session.unsubscribe")) return self.unsubscribe(params, completion);
        const is_subscribe = std.mem.eql(u8, method, "session.subscribe");
        const named = firstOf(params);
        // (The browsing context may be a frame in the current window.)
        const window = (if (named) |id| self.browser.windowById(id) else null) orelse self.browser.currentWindow() orelse return noWindow(completion);
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const text = try std.fmt.allocPrint(arena_state.allocator(), "{{\"method\":{f},\"params\":{f}}}", .{ std.json.fmt(method, .{}), std.json.fmt(params, .{}) });
        if (!is_subscribe) return self.post(window, wire.bidi_method, text, completion);
        const subscribing = try self.allocator.create(Subscribing);
        subscribing.* = .{ .allocator = self.allocator, .far = self, .window = if (named == null) null else window.id, .completion = completion };
        self.post(window, wire.bidi_method, text, .{ .context = subscribing, .done = Subscribing.done }) catch |err| {
            self.allocator.destroy(subscribing);
            return err;
        };
        if (named == null) for (self.browser.windows.items) |other| if (other != window) self.browser.tell(other, wire.bidi_method, subscribes_to_log) catch {};
    }

    /// A subscription that the remote end has checked is one here.
    const Subscribing = struct {
        allocator: Allocator,
        /// (Not there any more where the answer is that none comes.)
        far: *Far,
        window: ?u64,
        completion: Completion,

        fn done(context: *anyopaque, answer: Answer) void {
            const self: *Subscribing = @ptrCast(@alignCast(context));
            defer self.allocator.destroy(self);
            if (answer == .failure) return self.completion.done(self.completion.context, answer);
            const far = self.far;
            far.last_subscription += 1;
            far.subscriptions.append(far.allocator, .{ .id = far.last_subscription, .window = self.window }) catch return failed(self.completion, .unknown_error, "out of memory");
            var buffer: [48]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{{\"subscription\":\"{d}\"}}", .{far.last_subscription}) catch return failed(self.completion, .unknown_error, "out of memory");
            self.completion.done(self.completion.context, .{ .success = text });
        }
    };

    fn unsubscribe(self: *Far, params: Value, completion: Completion) void {
        const said = member(params, "subscriptions") orelse return failed(completion, .invalid_argument, "subscriptions is missing");
        if (said != .array) return failed(completion, .invalid_argument, "subscriptions is not a list");
        for ([_]bool{ false, true }) |removes| for (said.array.items) |one| {
            const id = if (one == .string) std.fmt.parseInt(u32, one.string, 10) catch 0 else 0;
            const at = for (self.subscriptions.items, 0..) |its, i| {
                if (its.id == id) break i;
            } else return failed(completion, .invalid_argument, "no subscription has that id");
            if (removes) _ = self.subscriptions.orderedRemove(at);
        };
        completion.done(completion.context, .{ .success = "{}" });
    }

    fn firstOf(params: Value) ?u64 {
        const contexts = member(params, "contexts") orelse return null;
        if (contexts != .array or contexts.array.items.len == 0) return null;
        const first = contexts.array.items[0];
        return if (first == .string) std.fmt.parseInt(u64, first.string, 10) catch null else null;
    }

    fn post(self: *Far, window: *const DrivenBrowser.Window, method: []const u8, params: []const u8, completion: Completion) error{OutOfMemory}!void {
        const waiting = try self.allocator.create(Waiting);
        waiting.* = .{ .allocator = self.allocator, .completion = completion };
        self.browser.post(window, method, params, .{ .window = window.id, .context = waiting, .done = Waiting.done }) catch |err| {
            // (Those that wait as the browser ends hear of it there.)
            if (err != error.OutOfMemory) return;
            self.allocator.destroy(waiting);
            return error.OutOfMemory;
        };
    }

    const Waiting = struct {
        allocator: Allocator,
        completion: Completion,

        fn done(context: *anyopaque, said: DrivenBrowser.Said) void {
            const self: *Waiting = @ptrCast(@alignCast(context));
            defer self.allocator.destroy(self);
            const gone = "the window has closed, or its page has crashed";
            if (said == .gone) return failed(self.completion, .no_such_window, gone);
            var arena: std.heap.ArenaAllocator = .init(self.allocator);
            defer arena.deinit();
            switch (wire.Read.of(arena.allocator(), said.text) catch return failed(self.completion, .unknown_error, "out of memory")) {
                .value => |json| self.completion.done(self.completion.context, .{ .success = json }),
                .failure => |failure| self.completion.done(self.completion.context, .{ .failure = failure }),
                .neither => failed(self.completion, .unknown_error, said.text),
            }
        }
    };

    fn failed(completion: Completion, code: ErrorCode, message: []const u8) void {
        completion.done(completion.context, .{ .failure = .{ .code = code, .message = message } });
    }

    fn noWindow(completion: Completion) void {
        failed(completion, .no_such_window, "there is no such window");
    }
};

fn member(value: Value, name: []const u8) ?Value {
    return if (value == .object) value.object.get(name) else null;
}

fn textOf(value: Value, name: []const u8) []const u8 {
    const its = member(value, name) orelse return "";
    return if (its == .string) its.string else "";
}

fn loaderOf(params: Value) [32]u8 {
    var loader: [32]u8 = @splat(0);
    const text = textOf(params, "loaderId");
    if (text.len == loader.len) @memcpy(&loader, text);
    return loader;
}
