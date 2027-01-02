//! Lane evt657 (GitHub #657, #665): the page the lane's tests run in - a
//! Browser scope of the test's own, an agent on the test's thread (its
//! isolate entered there for the agent's life), a Window realm with an HTML
//! document that a top-level browsing context shows (so the document is fully
//! active and DOM "inner invoke" runs its listeners: tests/v8/
//! isolated_worlds_test.zig's Page, whose comment says why), and on request
//! an isolated world of it and a second Window realm of the same agent and
//! origin - a same-origin frame's realm.
//!
//! A helper, not a test file: the suite's root takes `*_test.zig` only.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const test_process = @import("test_process.zig");
const v8 = @import("v8");
const ffi = v8.ffi;

const Host = struct {
    /// The realm's Window, bound to the global the engine made for it, as a
    /// page's is (browser Context.createWindow): script is handed that global
    /// for it - an event's target - and null for a Window with none.
    fn window(r: runtime.Context, global_this: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        const made = interfaces.Window.init(testing.allocator, r) catch return null;
        switch (global_this) {
            .handle => |handle| dom.window_globals.bind(made, handle.ptr),
            else => {},
        }
        return made;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }
};

/// `source`'s completion value in `realm`, as a string, checked; nothing may
/// be reported.
pub fn expect(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    var reports: Reports = .{};
    const got = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = Reports.report, .host = &reports });
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(usize, 0), reports.count);
    testing.expectEqualStrings(expected, got) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

/// Run `source` in `realm`; it must answer "ok".
pub fn ok(realm: runtime.Context, source: []const u8) !void {
    return expect(realm, source, "ok");
}

/// `globalThis[name]` of `realm`, as a Global the caller disposes
/// (ffi.v8_Global_Dispose).
pub fn global(realm: runtime.Context, name: []const u8) !*ffi.Value {
    const context = realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
    ffi.v8_Context_Enter(context);
    defer ffi.v8_Context_Exit(context);
    const object = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(object);
    var threw = false;
    const value = ffi.v8_Object_GetCatching(context, @ptrCast(object), name.ptr, @intCast(name.len), &threw) orelse return error.NoValue;
    if (threw) {
        ffi.v8_Global_Dispose(value);
        return error.Threw;
    }
    return value;
}

/// Set `globalThis[name]` of `realm` to `value` (BORROWED).
pub fn setGlobal(realm: runtime.Context, name: []const u8, value: *ffi.Value) !void {
    const context = realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
    ffi.v8_Context_Enter(context);
    defer ffi.v8_Context_Exit(context);
    const object = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(object);
    const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, @intCast(name.len)) orelse return error.NoString;
    defer ffi.v8_String_Dispose(key);
    if (!ffi.v8_Object_Set(object, context, @ptrCast(key), value)) return error.NotSet;
}

/// `globalThis[name] = undefined` in `realm`, from native code: no script, so
/// no microtask checkpoint.
pub fn dropGlobal(realm: runtime.Context, name: []const u8) !void {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
    const nothing = ffi.v8_Undefined(isolate) orelse return error.NoValue;
    defer ffi.v8_Global_Dispose(nothing);
    return setGlobal(realm, name, nothing);
}

pub const Page = struct {
    own_runtime: test_process.OwnRuntime,
    browser: *runtime.BrowserScope,
    agent: *engine.Agent,
    realm: runtime.Context,
    context: *dom.browser_state.BrowsingContext,
    frame: ?runtime.Context = null,
    /// The realm that replaced the page's (`replace`).
    next: ?runtime.Context = null,
    from_snapshot: bool = false,

    /// What a realm of the page's agent is made with, beside the page's own
    /// options.
    pub const RealmOptions = struct {
        /// The realm's similar-origin window agent
        /// (engine.WindowRealmOptions.agent_cluster): 0 for its parent's, or
        /// the agent's own queue.
        agent_cluster: u64 = 0,
        /// The page's agent's hooks, and their host: `makeWith` reads them.
        hooks: *const engine.HostHooks = &.{},
        host: ?*anyopaque = null,
        /// The WindowProxy of a realm this one replaces (a navigation), or a
        /// new one.
        global_this: engine.GlobalThis = .new_window_proxy,
        /// The realm this one ends with, as an iframe's ends with its page's.
        parent: ?runtime.Context = null,
        /// A popup's realm, which `parent` made and does not end.
        auxiliary: bool = false,
        secure_context: bool = true,
        /// The page's agent and its realms are restored from the snapshot: of a
        /// page that `test_process.startSnapshot` came before.
        from_snapshot: bool = false,
        /// How large the agent's young generation may be, in bytes: with a small one (`little_young`) a page makes less until V8 collects.
        young_generation: ?usize = v8.young_generation.limit,
    };

    /// The smallest that V8 has: three spaces of a megabyte, the size that each has at first.
    pub const little_young = v8.young_generation.semispaces_in_young_generation * v8.young_generation.min_semispace_bytes;

    pub fn make() !Page {
        return makeWith(.{});
    }

    pub fn makeWith(options: RealmOptions) !Page {
        return makeWithQueue(options, null);
    }

    /// With `queue` as the agent's deferred teardown queue, BORROWED until
    /// `end`: a tree nothing holds any more goes there and is freed, as in a
    /// Browser. Without one it waits for its realm's end.
    pub fn makeWithQueue(options: RealmOptions, queue: ?*runtime.gc.DeferredTeardown) !Page {
        test_process.start();
        const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
        errdefer own_runtime.end();
        const browser = try testing.allocator.create(runtime.BrowserScope);
        errdefer testing.allocator.destroy(browser);
        browser.* = runtime.BrowserScope.init(testing.allocator);
        errdefer browser.deinit();
        // TestUtils.gc(): a test collects mid-call (crane's --enable-test-utils).
        browser.test_utils = true;
        const agent = try v8.protocol_agents.createAgentWithYoungGeneration(.{ .can_block = false, .from_snapshot = options.from_snapshot, .hooks = options.hooks, .host = options.host, .deferred_teardown = queue, .allocator = testing.allocator }, options.young_generation);
        errdefer engine.destroyAgent(agent);
        const realm = try windowRealm(agent, browser, options);
        errdefer engine.destroyWindowRealm(realm, .global_detached);
        const window, const document = try giveDocument(realm);
        const navigables = dom.browser_state.navigablesOf(realm) orelse return error.NoNavigables;
        const context = try dom.browser_state.BrowsingContext.initTopLevel(testing.allocator, navigables);
        errdefer context.releaseByOwner();
        context.setActiveDocument(document, window);
        try expect(realm, "document.appendChild(document.createElement('html')); document.documentElement.appendChild(document.createElement('body')); String(!!document.body)", "true");
        return .{ .own_runtime = own_runtime, .browser = browser, .agent = agent, .realm = realm, .context = context, .from_snapshot = options.from_snapshot };
    }

    /// `realm`'s Window has an HTML document of its own from here.
    pub fn giveDocument(realm: runtime.Context) !struct { *runtime.Instance, *runtime.Instance } {
        const realm_record = realm.getRealm() orelse return error.NoWindow;
        const window: *runtime.Instance = @ptrCast(@alignCast(realm_record.global_object orelse return error.NoWindow));
        const document = try interfaces.Document.init(testing.allocator, realm);
        try dom.document_internals.setDocumentType(document, .html);
        dom.window_globals.setDocument(window, document);
        dom.document_browsing_context.setWindow(document, window);
        return .{ window, document };
    }

    fn windowRealm(agent: *engine.Agent, browser: *runtime.BrowserScope, options: RealmOptions) !runtime.Context {
        return engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = testing.allocator,
            .from_snapshot = options.from_snapshot,
            .timer = null,
            .origin = "https://evt657.test",
            .browser_scope = browser,
            .parent = options.parent,
            .auxiliary = options.auxiliary,
            .create_global_object = Host.window,
            .global_this = options.global_this,
            .secure_context = options.secure_context,
            .agent_cluster = options.agent_cluster,
        });
    }

    pub fn end(self: *Page) void {
        if (self.frame) |frame| engine.destroyWindowRealm(frame, .global_detached);
        self.frame = null;
        self.context.releaseByOwner();
        engine.destroyWindowRealm(self.realm, .global_detached);
        if (self.next) |next| engine.destroyWindowRealm(next, .global_detached);
        engine.destroyAgent(self.agent);
        self.browser.deinit();
        testing.allocator.destroy(self.browser);
        self.own_runtime.end();
    }

    /// Isolated world `id` of the page's realm.
    pub fn world(self: *Page, id: engine.WorldId) !runtime.Context {
        return engine.createWorldRealm(self.realm, &.{ .world = id, .name = "__evt657_world__" });
    }

    /// A second Window realm of the page's agent and origin: a same-origin
    /// frame's realm, which reaches the page's objects as a frame's script
    /// reaches `parent`'s.
    pub fn frameRealm(self: *Page) !runtime.Context {
        if (self.frame) |frame| return frame;
        const frame = try windowRealm(self.agent, self.browser, .{ .from_snapshot = self.from_snapshot });
        self.frame = frame;
        return frame;
    }

    /// `frameRealm`, made here, with a document of its own, which no browsing
    /// context shows.
    pub fn frameWithDocument(self: *Page) !runtime.Context {
        testing.expect(self.frame == null) catch return error.FrameWithoutDocument;
        const frame = try self.frameRealm();
        _ = try giveDocument(frame);
        return frame;
    }

    /// Another Window realm of the page's agent and origin, the caller's to
    /// end (engine.destroyWindowRealm) before the page.
    pub fn realmWith(self: *Page, options: RealmOptions) !runtime.Context {
        return windowRealm(self.agent, self.browser, options);
    }

    /// A child realm of the page's, as an iframe's is: it ends with the page
    /// if it has not ended before.
    pub fn childRealm(self: *Page) !runtime.Context {
        return windowRealm(self.agent, self.browser, .{ .parent = self.realm, .from_snapshot = self.from_snapshot });
    }

    /// The realm a navigation of the page's navigable makes: its WindowProxy
    /// is the page's, and the page's realm is its child from now on.
    pub fn replace(self: *Page) !runtime.Context {
        const next = try windowRealm(self.agent, self.browser, .{ .global_this = .{ .window_proxy_of = self.realm }, .from_snapshot = self.from_snapshot });
        self.next = next;
        return next;
    }

    /// The agent's record (its read-path counts and locked answers).
    pub fn record(self: *Page) !*v8.protocol_agents.AgentRecord {
        const isolate: *ffi.Isolate = @ptrCast(@alignCast(self.agent));
        return v8.protocol_agents.callbackRecordOf(isolate) orelse error.NoRecord;
    }
};

/// `globalThis[name]` of `realm` as the platform object it is.
pub fn platformObject(realm: runtime.Context, name: []const u8) !*runtime.Instance {
    const handle = try global(realm, name);
    defer ffi.v8_Global_Dispose(handle);
    return engine.convertToPlatformObject(realm, runtime.JSValue.fromHandle(@ptrCast(handle))) orelse error.NotAPlatformObject;
}

/// The user agent fires `globalThis[event]` at `globalThis[target]` of
/// `realm` (DOM "fire an event": a trusted dispatch) from native code, with
/// no script on the stack - as a task's dispatch runs, so each listener's
/// clean up after running script performs a microtask checkpoint.
pub fn fireFromNative(realm: runtime.Context, target: []const u8, event: []const u8) !bool {
    return dom.fire_event.dispatchTrusted(try platformObject(realm, target), try platformObject(realm, event));
}
