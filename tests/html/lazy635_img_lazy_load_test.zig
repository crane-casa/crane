//! loading=lazy images load as Chrome loads them ([rulings lazy635-2,
//! lazy635-7]): HTML "update the image data" step 28 defers the fetch to the
//! img's lazy load resumption steps, which the document's lazy load
//! intersection observer runs once the img's box is within Chrome's
//! lazy-loading distance of the viewport - 1250 px above and below, 625 px
//! beside (Chrome's "4G" image margin, LazyLoadMediaObserver) - or which the
//! loading attribute turning Eager runs. A deferred img is not complete, its
//! fetch does not delay the window's load event (step 27), an img with no box
//! never loads, and an update superseded while deferred fetches nothing.
//!
//! Images are served by a loopback server through the Browser's proxy, so
//! each request is counted; an async script whose answer the test holds
//! keeps the window's load event from firing until the test lets it.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const http = @import("module1_http_server.zig");

const png = [_]u8{ 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x44, 0x41, 0x54, 0x78, 0xda, 0x63, 0x64, 0xf8, 0xcf, 0x50, 0x0f, 0x00, 0x03, 0x86, 0x01, 0x80, 0x5a, 0x34, 0x7d, 0x6b, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82 };

const routes = [_]http.Route{
    .{ .path = "/near.png", .content_type = "image/png", .body = &png },
    .{ .path = "/far.png", .content_type = "image/png", .body = &png },
    .{ .path = "/edge.png", .content_type = "image/png", .body = &png },
    .{ .path = "/beyond.png", .content_type = "image/png", .body = &png },
    .{ .path = "/none.png", .content_type = "image/png", .body = &png },
    .{ .path = "/old.png", .content_type = "image/png", .body = &png },
    .{ .path = "/new.png", .content_type = "image/png", .body = &png },
    .{ .path = "/eager.png", .content_type = "image/png", .body = &png },
    .{ .path = "/later.png", .content_type = "image/png", .body = &png },
    .{ .path = "/gone.png", .content_type = "image/png", .body = &png },
    .{ .path = "/pending.png", .content_type = "image/png", .body = &png },
    .{ .path = "/torn.png", .content_type = "image/png", .body = &png },
    .{ .path = "/held.js", .held = true },
};

const page_url = "http://lazy635.test/page.html";

/// The page's bookkeeping: a log, whether the window's load event has fired,
/// and a count of rendering opportunities, so a test waits for frames.
const prologue =
    \\<!doctype html><body style="margin:0"><script>
    \\globalThis.log = [];
    \\globalThis.loaded = false;
    \\globalThis.frames = 0;
    \\(function tick() { frames++; requestAnimationFrame(tick); })();
    \\addEventListener('load', () => { loaded = true; log.push('load'); });
    \\</script>
;

const Fixture = struct {
    server: *http.Server,
    browser: *browser_mod.Browser,
    proxy_buf: [64]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .enable_test_utils = true,
            .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } },
        });
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    fn page(self: *Fixture) !*browser_mod.Context {
        return self.browser.current_context orelse error.NoPage;
    }

    fn load(self: *Fixture, markup: []const u8) !void {
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        try (try self.page()).loadHTML(markup, .{ .base_url = page_url });
    }

    fn run(self: *Fixture, source: []const u8) !void {
        const value = try (try self.page()).evaluateScriptToString(source, testing.allocator);
        testing.allocator.free(value);
    }

    fn expectEval(self: *Fixture, source: []const u8, expected: []const u8) !void {
        const got = try (try self.page()).evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }

    fn until(self: *Fixture, condition: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
            const got = try (try self.page()).evaluateScriptToString(condition, testing.allocator);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("never true: {s}\n", .{condition});
        return error.ConditionNeverMet;
    }

    /// Turn the loop until `n` more rendering opportunities have run.
    fn frames(self: *Fixture, n: u32) !void {
        const now = try (try self.page()).evaluateScriptToString("String(frames)", testing.allocator);
        defer testing.allocator.free(now);
        const start_count = try std.fmt.parseInt(u32, now, 10);
        var buf: [64]u8 = undefined;
        try self.until(try std.fmt.bufPrint(&buf, "frames >= {d}", .{start_count + n}));
    }

    fn document(self: *Fixture) !*runtime.Instance {
        return (try self.page()).document_instance orelse error.NoDocument;
    }

    /// The platform object `source` evaluates to; script must keep it alive.
    fn instanceOf(self: *Fixture, source: []const u8) !*runtime.Instance {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return engine.convertToPlatformObject(realm, held.borrow()) orelse error.NotAPlatformObject;
    }

    fn requested(self: *Fixture, path: []const u8, n: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            if (self.server.count(path) >= n) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("{s} was requested {d} times, not {d}\n", .{ path, self.server.count(path), n });
        return error.ConditionNeverMet;
    }
};

fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var state: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&state});
    thread.join();
    if (state.failure) |err| return err;
}

fn farImageWaitsAndDoesNotDelayLoad() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue ++
        \\<img id=near loading=lazy src="/near.png" width=20 height=20 style="display:block" onload="log.push('near')">
        \\<div style="height:2000vh"></div>
        \\<img id=far loading=lazy src="/far.png" width=20 height=20 style="display:block" onload="log.push('far:' + loaded)">
        \\<script async src="/held.js"></script>
    );
    // The img in the viewport loads while the held script holds the load.
    try f.until("log.includes('near') && frames >= 10");
    try f.expectEval("String(loaded)", "false");
    // The far one waits, not fetched and not complete.
    try testing.expectEqual(@as(u32, 0), f.server.count("/far.png"));
    try f.expectEval("String(document.getElementById('far').complete)", "false");
    // Its deferred fetch does not delay the window's load event (step 27):
    // the load fires once the held script is let go.
    f.server.release("/held.js");
    try f.until("loaded");
    try f.frames(10);
    try testing.expectEqual(@as(u32, 0), f.server.count("/far.png"));
    try f.expectEval("String(document.getElementById('far').complete)", "false");
    // A scroll near loads it.
    try f.run("document.getElementById('far').scrollIntoView()");
    try f.until("log.includes('far:true')");
    try testing.expectEqual(@as(u32, 1), f.server.count("/far.png"));
    try f.expectEval("[document.getElementById('far').complete, log.join()].join('|')", "true|near,load,far:true");
}

test "a loading=lazy img far below the viewport is not fetched, not complete and does not delay the load event, and loads once scrolled into view" {
    try onFreshThread(farImageWaitsAndDoesNotDelayLoad);
}

fn imageDistanceIsChromes() !void {
    const f = try Fixture.start();
    defer f.stop();
    // edge's top is 1200 px below the viewport's bottom, beyond's 1300 px.
    try f.load(prologue ++
        \\<div style="height:calc(100vh + 1200px)"></div>
        \\<img loading=lazy src="/edge.png" width=20 height=20 style="display:block">
        \\<div style="height:80px"></div>
        \\<img loading=lazy src="/beyond.png" width=20 height=20 style="display:block">
    );
    try f.until("loaded");
    try f.requested("/edge.png", 1);
    try f.frames(10);
    try testing.expectEqual(@as(u32, 0), f.server.count("/beyond.png"));
}

test "a loading=lazy img loads within 1250 px below the viewport, Chrome's image distance, and waits beyond it" {
    try onFreshThread(imageDistanceIsChromes);
}

fn displayNoneImageNeverLoads() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue ++
        \\<img id=none loading=lazy src="/none.png" width=20 height=20 style="display:none">
    );
    try f.until("loaded");
    try f.frames(10);
    try testing.expectEqual(@as(u32, 0), f.server.count("/none.png"));
    try f.expectEval("String(document.getElementById('none').complete)", "false");
}

test "a display:none loading=lazy img is not fetched, as Chrome, Firefox and Safari leave it" {
    try onFreshThread(displayNoneImageNeverLoads);
}

fn supersededDeferralFetchesOnlyTheNewest() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue ++
        \\<div style="height:2000vh"></div>
        \\<img id=moved loading=lazy src="/old.png" width=20 height=20 style="display:block" onload="log.push(this.currentSrc.split('/').pop())">
    );
    try f.until("loaded");
    try f.frames(5);
    // The update for old.png is deferred; a newer src supersedes it, and is
    // deferred in turn.
    try f.run("document.getElementById('moved').src = '/new.png'");
    try f.frames(5);
    try f.run("document.getElementById('moved').scrollIntoView()");
    try f.until("log.length === 1");
    try f.frames(5);
    try testing.expectEqual(@as(u32, 0), f.server.count("/old.png"));
    try testing.expectEqual(@as(u32, 1), f.server.count("/new.png"));
    try f.expectEval("log.join()", "load,new.png");
}

test "a deferred loading=lazy img whose src changes fetches only the newest src once it comes near" {
    try onFreshThread(supersededDeferralFetchesOnlyTheNewest);
}

fn eagerResumesTheDeferredFetch() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue ++
        \\<div style="height:2000vh"></div>
        \\<img id=e loading=lazy src="/eager.png" width=20 height=20 style="display:block" onload="log.push('eager')">
    );
    try f.until("loaded");
    try f.frames(5);
    try testing.expectEqual(@as(u32, 0), f.server.count("/eager.png"));
    // HTML 2.5.7: the loading attribute set to the Eager state runs the
    // lazy load resumption steps, far from the viewport as it is.
    try f.run("document.getElementById('e').loading = 'eager'");
    try f.until("log.includes('eager')");
    try testing.expectEqual(@as(u32, 1), f.server.count("/eager.png"));
}

test "a deferred loading=lazy img set to loading=eager is fetched at once" {
    try onFreshThread(eagerResumesTheDeferredFetch);
}

fn disconnectedImageLoadsOnceInsertedNear() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue);
    try f.until("loaded");
    try f.run(
        \\globalThis.later = new Image(20, 20);
        \\later.loading = 'lazy';
        \\later.onload = () => log.push('later');
        \\later.src = '/later.png';
    );
    // Disconnected: no box, not fetched.
    try f.frames(10);
    try testing.expectEqual(@as(u32, 0), f.server.count("/later.png"));
    // Inserted in the viewport, a task later: fetched.
    try f.run("document.body.append(later)");
    try f.until("log.includes('later')");
    try testing.expectEqual(@as(u32, 1), f.server.count("/later.png"));
}

test "a disconnected loading=lazy img is not fetched, and loads once a later task inserts it in the viewport" {
    try onFreshThread(disconnectedImageLoadsOnceInsertedNear);
}

/// A detached loading=lazy img that script makes and drops: deferred and
/// observed while disconnected.
const make_detached =
    \\(() => {
    \\  const img = new Image(20, 20);
    \\  img.loading = 'lazy';
    \\  img.src = '/gone.png';
    \\})();
;

fn collectedDetachedTargetIsDropped() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue);
    try f.until("loaded");
    try f.run(make_detached);
    // Its update ran (a microtask) and deferred it: one target, kept while
    // disconnected.
    try f.frames(3);
    try testing.expect(dom.lazy_load_observer.hasTargets(try f.document()));
    // Nothing holds it: collected, its slot freed. The next checks drop the
    // weak target without reading the freed element (a read would trip the
    // test allocator's checks), and it was never fetched.
    try f.run("TestUtils.gc(); const churn = []; for (let i = 0; i < 1000; i++) churn.push(document.createElement('i')); TestUtils.gc();");
    const waiting: give_up.Deadline = .default();
    while (dom.lazy_load_observer.hasTargets(try f.document()) and waiting.on("the observer to have no target")) {
        try f.run("document.body.append(document.createElement('b'))");
        _ = try f.browser.runEventLoopBlocking(10);
    }
    try testing.expect(!dom.lazy_load_observer.hasTargets(try f.document()));
    try testing.expectEqual(@as(u32, 0), f.server.count("/gone.png"));
}

test "a detached loading=lazy img collected before it is inserted leaves the lazy load observer, unread and unfetched" {
    try onFreshThread(collectedDetachedTargetIsDropped);
}

fn teardownWithDetachedTargetPending() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue);
    try f.until("loaded");
    try f.run(
        \\globalThis.pending = new Image(20, 20);
        \\pending.loading = 'lazy';
        \\pending.src = '/pending.png';
    );
    try f.frames(3);
    try testing.expect(dom.lazy_load_observer.hasTargets(try f.document()));
    // The Browser ends with the detached target observed and its lazy load
    // resumption steps set: std.testing.allocator fails the test if the
    // target list, the steps or the element are left.
}

test "a document torn down while a detached loading=lazy img is observed leaves nothing behind" {
    try onFreshThread(teardownWithDetachedTargetPending);
}

fn targetMidTeardownIsDroppedUnread() !void {
    const f = try Fixture.start();
    defer f.stop();
    try f.load(prologue);
    try f.until("loaded");
    try f.run(
        \\globalThis.torn = new Image(20, 20);
        \\torn.loading = 'lazy';
        \\torn.onload = () => log.push('torn');
        \\torn.src = '/torn.png';
    );
    try f.frames(3);
    const document = try f.document();
    try testing.expect(dom.lazy_load_observer.hasTargets(document));
    // The state a target is in when its destructor has begun while its slot -
    // and its generation - stay live: a realm's teardown running it before
    // its storage goes (gc_integration.releaseOwned defers the storage to
    // the teardown's last phase), the Browser's final sweep releasing its
    // NodeBase. The generation alone reads it as live.
    //
    // Built directly, because no event-loop turn otherwise falls inside that
    // window: a node's own teardown runs whole within one call (Node.deinit:
    // marked, its descendants freed, its NodeBase released), and a
    // DeferredTeardown slice frees whole nodes - so between two slices a
    // target is either untouched garbage (not marked, its memory intact) or
    // freed (its generation moved). Marking the flag ourselves is that
    // window; the flags are given back below so the real teardown runs.
    const img = try f.instanceOf("torn");
    const saved = runtime.instance_lifecycle.get(img).?;
    try testing.expect(!saved.cleanup_started);
    try testing.expect(runtime.instance_lifecycle.markCleanupStarted(img));
    // The check drops it before reading anything of it, and runs none of its
    // steps: no fetch, now or after.
    dom.lazy_load_observer.updateObservations(document);
    try testing.expect(!dom.lazy_load_observer.hasTargets(document));
    // Give the element its flags back, so its real teardown runs in full.
    runtime.instance_lifecycle.reset(img);
    if (saved.attached_to_dom) runtime.instance_lifecycle.markAttachedToDOM(img);
    if (saved.gc_weak_callback_pending) runtime.instance_lifecycle.markGCWeakCallbackPending(img);
    if (saved.wrapped) runtime.instance_lifecycle.markWrapped(img);
    if (saved.wrapper_gone) runtime.instance_lifecycle.markWrapperGone(img);
    if (saved.storage_release_pending) runtime.instance_lifecycle.markStorageReleasePending(img);
    try f.frames(5);
    try testing.expectEqual(@as(u32, 0), f.server.count("/torn.png"));
    try f.expectEval("log.join()", "load");
}

test "a lazy load target whose teardown has begun is dropped before anything of it is read" {
    try onFreshThread(targetMidTeardownIsDroppedUnread);
}
