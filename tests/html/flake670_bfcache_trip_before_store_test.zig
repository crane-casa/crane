//! What happens to a kept page between its store steps and the cache's
//! store (GitHub #670, lane flake670).
//!
//! A page the back/forward cache keeps has its owners' store steps run at
//! its unload (dom.navigables.destroyWindowDocuments, unload step 18): its
//! dedicated workers are suspended there, and their hold meters start
//! (html.worker_host.suspendDedicatedWorkersOf). The cache's store comes
//! later in the same navigation, once the next document's realm is made
//! (HTMLIFrameElement storeKeptPage). Until then the page is in no entry,
//! and a doom finds no page (dom.bfcache.doomRealms is false). So:
//! - a hold budget a suspended worker passes in that window: its loop asks
//!   for the eviction once (`takeHoldTrip`), the doom finds no page, and
//!   the page was stored and later restored past its budget - the order a
//!   flood that reached a worker just after its page's store steps lost
//!   (crane/bfw2-bfcache-worker-hold-budget.window.html, about 1 run in 20);
//! - a Web Lock contention for a lock the page holds: the doom found no
//!   page, the lock was not broken, and the request waited for as long as
//!   the page stayed cached.
//! And a page whose worker's hold budget doomed it reports why: "masked",
//! not "weblocks-contention" (BackForwardCache.take recorded every doom as a
//! Web Lock contention's).
//!
//! Each test forces its order with a store step of its own, installed into
//! an override of the owners' steps after the installed ones, so it runs
//! for the kept page's realm after its workers were suspended and before
//! the page is stored.
//!
//! Pages come from a loopback HTTP server through the Browser's proxy, on
//! http://localhost (a secure context: Web Locks). The pages are host-made
//! tabs' (Browser.createTab). tests/html is one executable: the engine may
//! already be started, and its tests run one at a time.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const html = @import("html");
const browser_mod = @import("browser");
const give_up = @import("give_up");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;
const BackForwardCache = browser_mod.back_forward_cache.BackForwardCache;

fn page(comptime title: []const u8, comptime extra: []const u8) []const u8 {
    return "<!doctype html><title>" ++ title ++ "</title><body><script>" ++
        "var log = [];" ++
        "addEventListener('pageshow', e => log.push('pageshow:' + e.persisted));" ++
        "addEventListener('pagehide', e => log.push('pagehide:' + e.persisted));" ++
        extra ++ "</script>";
}

const routes = [_]http.Route{
    .{ .path = "/w.js", .body = "onmessage = e => postMessage(e.data);" },
    // A page with a dedicated worker; `ready` once the worker answered.
    .{ .path = "/worker.html", .content_type = "text/html", .body = page("worker", "var ready = false; var w = new Worker('/w.js'); w.onmessage = () => { ready = true; }; w.postMessage('hi');") },
    // A page that holds a Web Lock until it is destroyed.
    .{ .path = "/lock.html", .content_type = "text/html", .body = page("lock", "var held = false; navigator.locks.request('flake670-lock', () => { held = true; return new Promise(() => {}); });") },
    .{ .path = "/b.html", .content_type = "text/html", .body = page("b", "") },
    .{ .path = "/c.html", .content_type = "text/html", .body = page("c", "") },
};

const origin = "http://localhost";

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    proxy_buf: [64]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } },
        });
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    fn cached(self: *Fixture) usize {
        const c = self.browser.scope.existing(BackForwardCache) orelse return 0;
        return c.count();
    }

    fn tab(self: *Fixture) !Tab {
        const id = try self.browser.createTab(.{});
        return .{ .id = id, .bc = tabBrowsingContext(self.browser, id) orelse return error.NoTab };
    }

    /// Turn the loop until the cache holds `n` pages.
    fn waitForCached(self: *Fixture, n: usize) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("self.cached() == n")) {
            if (self.cached() == n) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("the cache holds {d} pages, not {d}\n", .{ self.cached(), n });
        return error.TimedOut;
    }

    fn waitFor(self: *Fixture, bc: *html.BrowsingContext, comptime path: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            if (try shows(bc, path)) {
                _ = try self.browser.runEventLoopBlocking(20);
                return;
            }
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.TimedOut;
    }

    fn go(self: *Fixture, t: Tab, comptime path: []const u8) !void {
        try self.browser.navigateTraversable(t.id, origin ++ path);
        try self.waitFor(t.bc, path);
    }

    fn traverse(self: *Fixture, t: Tab, delta: i32, comptime path: []const u8) !void {
        try testing.expect(try self.browser.traverseHistoryByDelta(t.id, delta));
        try self.waitFor(t.bc, path);
    }

    fn until(self: *Fixture, realm: runtime.Context, condition: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
            if (try isTrue(realm, condition)) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("timed out waiting for: {s}\n", .{condition});
        return error.TimedOut;
    }
};

const Tab = struct { id: u64, bc: *html.BrowsingContext };

fn tabBrowsingContext(browser: *Browser, id: u64) ?*html.BrowsingContext {
    for (browser.tabs.items) |t| {
        const bc = t.browsing_context orelse continue;
        if (bc.id == id) return bc;
    }
    return null;
}

fn activeRealm(bc: *html.BrowsingContext) ?runtime.Context {
    const window: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveWindow() orelse return null));
    return window.ctx;
}

fn shows(bc: *html.BrowsingContext, comptime path: []const u8) !bool {
    const realm = activeRealm(bc) orelse return false;
    return isTrue(realm, "document.readyState === 'complete' && location.pathname === '" ++ path ++ "'");
}

fn logReporter(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluateIn(realm: runtime.Context, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = logReporter });
}

fn isTrue(realm: runtime.Context, source: []const u8) !bool {
    const answer = try evaluateIn(realm, source);
    defer testing.allocator.free(answer);
    return std.mem.eql(u8, answer, "true");
}

fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    const answer = try evaluateIn(realm, source);
    defer testing.allocator.free(answer);
    if (!std.mem.eql(u8, answer, expected)) std.debug.print("{s}\n  expected {s}, got {s}\n", .{ source, expected, answer });
    try testing.expectEqualStrings(expected, answer);
}

const tree_source = "(() => { const f = (n) => n ? { reasons: n.reasons ? n.reasons.map((r) => r.reason) : null, children: n.children ? n.children.map(f) : null } : null;" ++
    " return JSON.stringify(f(performance.getEntriesByType('navigation')[0].notRestoredReasons)); })()";

/// The kept page was evicted, and the traversal back loaded it again, its
/// not restored reasons `reasons` (JSON).
fn expectEvicted(fixture: *Fixture, t: Tab, comptime path: []const u8, comptime reasons: []const u8) !void {
    try fixture.waitForCached(0);
    try fixture.traverse(t, -1, path);
    const realm = activeRealm(t.bc) orelse return error.NoRealm;
    try expectIn(realm, "log.join()", "pageshow:false");
    try expectIn(realm, tree_source, reasons);
}

// ----------------------------------------------------------------------------
// The forced orders: a store step of the test's own
// ----------------------------------------------------------------------------

/// The realm a store step acts for (its address; 0: none), once: the step
/// clears it. Tests in this executable run one at a time.
var store_step_target = std.atomic.Value(usize).init(0);
/// For the Web Lock step: the realm whose page contends (its address).
var contender_realm = std.atomic.Value(usize).init(0);
/// What the step saw.
var store_step_outcome = std.atomic.Value(u8).init(@backingInt(Outcome.not_run));

const Outcome = enum(u8) {
    not_run,
    /// The order was forced.
    done,
    /// No suspended worker of the realm: its store steps did not suspend it.
    no_worker,
    /// A post the step made was refused (its loop ended).
    not_posted,
    /// The worker's loop never answered (give-up limit).
    gave_up,
    /// The contender's request was not made.
    not_asked,
};

/// Whether the store step for `environment` is the one armed - and disarm it.
fn takeTarget(environment: runtime.Context) bool {
    const want = store_step_target.load(.acquire);
    if (want == 0 or want != @intFromPtr(environment)) return false;
    return store_step_target.cmpxchgStrong(want, 0, .acq_rel, .acquire) == null;
}

fn nothing(_: ?*anyopaque) void {}

/// A suspended worker whose Worker object lives in `realm`, retained.
fn suspendedWorkerOf(realm: runtime.Context) ?*html.WorkerLink {
    const registry = html.WorkerRegistry.existingOf(realm) orelse return null;
    std.Io.Threaded.mutexLockUncancelable(&registry.mutex);
    defer std.Io.Threaded.mutexUnlock(&registry.mutex);
    for (registry.links.items) |link| {
        if (link.owner_realm != @as(*const anyopaque, @ptrCast(realm))) continue;
        if (!link.isSuspended()) continue;
        return link.retain();
    }
    return null;
}

/// Pass `link`'s worker's hold budget with one post and wait until the
/// worker's own loop has answered it - asked its host to evict its page
/// (WorkerEventLoop.parkWhileSuspended: `takeHoldTrip`, then the host's
/// `hold_limit`). The loop's next park turn takes a second post only after
/// that answer returned: the answer is over once the second post is taken.
fn passBudgetAndAwaitAnswer(link: *html.WorkerLink) Outcome {
    const sink = link.worker_sink;
    if (!sink.post(.{ .run = nothing, .drop = nothing, .data = null, .source = .internal, .size = @intCast(runtime.task_sink.hold_budget_bytes) })) return .not_posted;
    const deadline = give_up.Deadline.default();
    while (sink.hold.state.load(.acquire) != .spent) {
        if (deadline.expired()) return .gave_up;
        std.Thread.yield() catch {};
    }
    if (!sink.post(.{ .run = nothing, .drop = nothing, .data = null, .source = .internal })) return .not_posted;
    while (sink.hasPosted()) {
        if (deadline.expired()) return .gave_up;
        std.Thread.yield() catch {};
    }
    return .done;
}

/// A store step: the armed realm's suspended worker passes its hold budget,
/// and its loop answers, before the page is stored.
fn tripBeforeStore(environment: runtime.Context) void {
    if (!takeTarget(environment)) return;
    const link = suspendedWorkerOf(environment) orelse {
        store_step_outcome.store(@backingInt(Outcome.no_worker), .release);
        return;
    };
    defer link.release();
    store_step_outcome.store(@backingInt(passBudgetAndAwaitAnswer(link)), .release);
}

/// A store step: another page requests the Web Lock the armed realm's page
/// holds, before the page is stored. The request contends at once (the lock
/// task queue's steps run in the call, web_locks.Registry.request).
fn contendBeforeStore(environment: runtime.Context) void {
    if (!takeTarget(environment)) return;
    const address = contender_realm.load(.acquire);
    if (address == 0) {
        store_step_outcome.store(@backingInt(Outcome.not_asked), .release);
        return;
    }
    const realm: runtime.Context = @ptrFromInt(address);
    const answer = evaluateIn(realm, "var got = 'waiting'; navigator.locks.request('flake670-lock', () => { got = 'granted'; }); 'asked'") catch {
        store_step_outcome.store(@backingInt(Outcome.not_asked), .release);
        return;
    };
    defer testing.allocator.free(answer);
    store_step_outcome.store(@backingInt(if (std.mem.eql(u8, answer, "asked")) Outcome.done else Outcome.not_asked), .release);
}

/// How many times the counting store step ran for the armed realm.
var store_steps_counted = std.atomic.Value(u32).init(0);

/// A store step that counts its runs for the armed realm, and stays armed.
fn countStoreSteps(environment: runtime.Context) void {
    if (store_step_target.load(.acquire) != @intFromPtr(environment)) return;
    _ = store_steps_counted.fetchAdd(1, .monotonic);
}

fn expectOutcome(expected: Outcome) !void {
    try testing.expectEqual(expected, @as(Outcome, @fromBackingInt(@intCast(store_step_outcome.load(.acquire)))));
}

// ----------------------------------------------------------------------------
// The tests
// ----------------------------------------------------------------------------

test "flake670: a hold budget a kept page's worker passes before the page is stored still evicts the page, saying masked" {
    const fixture = try Fixture.start();
    // The override covers the owners' installed steps; the test's own step
    // joins them, after them, and leaves with the restore, once the Browser
    // is gone (as bfb_cache_test's restore step does).
    const override = dom.bfcache.overrideOwnerStepsForTest();
    defer {
        fixture.stop();
        override.restore();
        store_step_target.store(0, .release);
    }
    dom.bfcache.installStoreStep(&tripBeforeStore);
    store_step_outcome.store(@backingInt(Outcome.not_run), .release);
    const t = try fixture.tab();
    try fixture.go(t, "/worker.html");
    const realm_a = activeRealm(t.bc) orelse return error.NoRealm;
    try fixture.until(realm_a, "ready");
    store_step_target.store(@intFromPtr(realm_a), .release);
    try fixture.go(t, "/b.html");
    // The worker's loop answered its budget before the page was stored.
    try expectOutcome(.done);
    try expectEvicted(fixture, t, "/worker.html", "{\"reasons\":[\"masked\"],\"children\":[]}");
}

test "flake670: a Web Lock contended before its holder's page is stored breaks once the page is stored, saying weblocks-contention" {
    const fixture = try Fixture.start();
    const override = dom.bfcache.overrideOwnerStepsForTest();
    defer {
        fixture.stop();
        override.restore();
        store_step_target.store(0, .release);
        contender_realm.store(0, .release);
    }
    dom.bfcache.installStoreStep(&contendBeforeStore);
    store_step_outcome.store(@backingInt(Outcome.not_run), .release);
    // The contender: another tab of the same Browser (one lock manager).
    const other = try fixture.tab();
    try fixture.go(other, "/c.html");
    const realm_c = activeRealm(other.bc) orelse return error.NoRealm;
    contender_realm.store(@intFromPtr(realm_c), .release);
    const t = try fixture.tab();
    try fixture.go(t, "/lock.html");
    const realm_a = activeRealm(t.bc) orelse return error.NoRealm;
    try fixture.until(realm_a, "held");
    store_step_target.store(@intFromPtr(realm_a), .release);
    try fixture.go(t, "/b.html");
    // The request contended before the holder's page was stored.
    try expectOutcome(.done);
    // Its lock broke, and the request was granted without waiting for the
    // page to leave the cache.
    try fixture.until(realm_c, "got === 'granted'");
    try expectEvicted(fixture, t, "/lock.html", "{\"reasons\":[\"weblocks-contention\"],\"children\":[]}");
}

test "flake670: a kept page its worker's hold budget doomed says masked when a traversal reaches it before its eviction's task" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    const t = try fixture.tab();
    try fixture.go(t, "/worker.html");
    const realm_a = activeRealm(t.bc) orelse return error.NoRealm;
    try fixture.until(realm_a, "ready");
    const document_a = t.bc.getActiveDocument() orelse return error.NoDocument;
    try fixture.go(t, "/b.html");
    try testing.expectEqual(@as(usize, 1), fixture.cached());
    // The kept page's worker passes its budget; its loop dooms the page and
    // posts the eviction's task to this loop, which does not turn here.
    const link = suspendedWorkerOf(realm_a) orelse return error.NoWorker;
    defer link.release();
    try testing.expectEqual(Outcome.done, passBudgetAndAwaitAnswer(link));
    // A traversal's take reaches the doomed page first: it is refused, and
    // its reason recorded then.
    if (dom.bfcache.take(@ptrCast(t.bc), @ptrCast(document_a))) |taken| {
        dom.bfcache.evictTaken(&taken);
        return error.TakenAfterDoom;
    }
    try expectEvicted(fixture, t, "/worker.html", "{\"reasons\":[\"masked\"],\"children\":[]}");
}

test "flake670: a kept page's store steps run once for its realm" {
    // dom.navigables.destroyWindowDocuments walked the navigable it was given
    // twice - listed by itself, then again first in its own
    // collectDescendants - so every store step ran twice for a kept page,
    // and a page that was not kept had its fetches aborted and its window's
    // state cleared twice.
    const fixture = try Fixture.start();
    const override = dom.bfcache.overrideOwnerStepsForTest();
    defer {
        fixture.stop();
        override.restore();
        store_step_target.store(0, .release);
    }
    dom.bfcache.installStoreStep(&countStoreSteps);
    store_steps_counted.store(0, .release);
    const t = try fixture.tab();
    try fixture.go(t, "/c.html");
    const realm_c = activeRealm(t.bc) orelse return error.NoRealm;
    store_step_target.store(@intFromPtr(realm_c), .release);
    try fixture.go(t, "/b.html");
    try testing.expectEqual(@as(usize, 1), fixture.cached());
    try testing.expectEqual(@as(u32, 1), store_steps_counted.load(.acquire));
}
