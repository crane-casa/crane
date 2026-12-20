//! GH #684: a reload or a traversal has ended in the turn its document
//! became ready, never only after the page's next task.
//!
//! A browser-UI reload (Browser.reloadTraversable: WebDriver's Refresh,
//! crane_tab_reload) and a traversal (Browser.traverseHistoryByDelta:
//! WebDriver's Back and Forward) run as "apply the history step" on the
//! traversable's session history traversal queue. A host's readiness wait
//! (BrowserHost.waitForReadiness) reads the tab as navigating while that
//! queue holds or runs an item, and is checked between the loop's turns. Once
//! the new document is active, the apply's steps 15-20 run in parallel in
//! HTML and queue no task for a top-level change. Crane ran them from a
//! service task behind the page's own tasks, so a page whose load event
//! queued a task kept the tab "navigating" until that task had run - and a
//! task that never yielded kept Refresh waiting to its timeout.
//!
//! Each test drives the Browser on this thread and asks, between turns, what
//! the host's readiness wait asks for WebDriver's "normal" page load
//! strategy: a document other than the one before, loaded, the tab not
//! navigating. The page's next task - a window.postMessage queued from its
//! load (or pageshow) event, HTML 9.3.3 - rewrites its URL's fragment to
//! "#ran" (history.replaceState), so the URL read when readiness is met says
//! whether that task ran first. What is asserted is the order, never a time.
//!
//! A traversal's own steps 2-12 stay a task behind the page's: they fire
//! beforeunload and the traverse navigate event, which HTML fires from a task
//! it queues (the last test pins that).

const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;
const Site = @import("site.zig").Site;

/// Its load event, when the navigation that loaded it is a reload or a
/// traversal (Navigation Timing's type), queues one task, which marks the
/// URL. Its first load leaves it alone. (Its "#" is written %23: a bare one
/// would end the data: URL's body and start its fragment.)
const marks_after_load = "data:text/html,<p>one<script>onload = () => { if (performance.getEntriesByType('navigation')[0].type === 'navigate') return; onmessage = () => history.replaceState(null, '', '%23ran'); postMessage('next', '*'); };</script>";

const other_page = "data:text/html,<p>two";

/// What BrowserHost's readiness wait asks for the "complete" readiness,
/// between the loop's turns, after the navigation that started from
/// `before`: met with the URL read in that same step.
const Ready = struct {
    browser: *Browser,
    tab: Browser.TabId,
    before: Browser.TraversableState,
    /// The tab's URL when readiness was met. OWNED.
    url: ?[]u8 = null,

    fn met(context: *anyopaque) bool {
        const self: *Ready = @ptrCast(@alignCast(context));
        const state = self.browser.traversableState(self.tab) orelse return true;
        if (state.navigating) return false;
        const changed = state.document != self.before.document or state.document_generation != self.before.document_generation;
        if (!changed or !state.loaded) return false;
        self.url = self.browser.traversableUrl(testing.allocator, self.tab) catch null;
        return true;
    }

    fn deinit(self: *Ready) void {
        if (self.url) |u| testing.allocator.free(u);
    }
};

/// Run the loop until `tab` is ready after the navigation started from
/// `before`, answering its URL then. OWNED.
fn waitReady(browser: *Browser, tab: Browser.TabId, before: Browser.TraversableState) ![]u8 {
    var ready: Ready = .{ .browser = browser, .tab = tab, .before = before };
    errdefer ready.deinit();
    try testing.expectEqual(Browser.SpinOutcome.met, try browser.spinEventLoopUntil(.{ .context = &ready, .met = Ready.met }, 15_000));
    return ready.url orelse error.NoUrl;
}

/// Run the loop until the tab's URL ends with `suffix`: the page's own task
/// has run.
fn waitUrlEndsWith(browser: *Browser, tab: Browser.TabId, suffix: []const u8) !void {
    const Goal = struct {
        browser: *Browser,
        tab: Browser.TabId,
        suffix: []const u8,
        fn met(context: *anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(context));
            const url = self.browser.traversableUrl(testing.allocator, self.tab) catch return true;
            defer testing.allocator.free(url);
            return std.mem.endsWith(u8, url, self.suffix);
        }
    };
    var goal: Goal = .{ .browser = browser, .tab = tab, .suffix = suffix };
    try testing.expectEqual(Browser.SpinOutcome.met, try browser.spinEventLoopUntil(.{ .context = &goal, .met = Goal.met }, 15_000));
}

/// Navigate `tab` to `url` as the browser's UI does and wait until it is
/// ready.
fn navigateReady(browser: *Browser, tab: Browser.TabId, url: []const u8) !void {
    const before = browser.traversableState(tab) orelse return error.NoSuchTab;
    try browser.navigateTraversable(tab, url);
    testing.allocator.free(try waitReady(browser, tab, before));
}

/// Evaluate `source` in `tab`'s document: its completion value as a BiDi
/// RemoteValue in JSON. OWNED.
fn evaluate(browser: *Browser, tab: Browser.TabId, source: []const u8) ![]u8 {
    const Answer = struct {
        json: ?[]u8 = null,
        failed: ?anyerror = null,
        fn done(context: *anyopaque, result: anyerror!Browser.EvaluateResult) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            const answer = result catch |err| {
                self.failed = err;
                return;
            };
            if (answer.kind == .exception) {
                std.debug.print("the script threw: {s}\n", .{answer.json});
                self.failed = error.ScriptThrew;
                return;
            }
            self.json = testing.allocator.dupe(u8, answer.json) catch null;
        }
    };
    var answer: Answer = .{};
    browser.evaluateInTab(tab, source, .{}, .{ .context = &answer, .done = Answer.done });
    if (answer.failed) |err| return err;
    return answer.json orelse error.NoAnswer;
}

test "a browser-UI reload is ready in the turn its document's load event ran, before the page's next task (GH #684)" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const tab = try browser.createTab(.{});
    try navigateReady(browser, tab, marks_after_load);

    const before = browser.traversableState(tab) orelse return error.NoSuchTab;
    try browser.reloadTraversable(tab);
    const url = try waitReady(browser, tab, before);
    defer testing.allocator.free(url);
    // Ready before the task its load queued: the URL is still unmarked.
    try testing.expectEqualStrings(marks_after_load, url);
    // And that task does run after (so the order above was a real one).
    try waitUrlEndsWith(browser, tab, "#ran");
}

test "a back traversal the back/forward cache does not serve is ready in the turn its document's load event ran, before the page's next task (GH #684)" {
    const browser = try Browser.init(testing.allocator, .{ .back_forward_cache_size = 0 });
    defer browser.deinit();
    const tab = try browser.createTab(.{});
    try navigateReady(browser, tab, marks_after_load);
    try navigateReady(browser, tab, other_page);

    const before = browser.traversableState(tab) orelse return error.NoSuchTab;
    try testing.expect(try browser.traverseHistoryByDelta(tab, -1));
    const url = try waitReady(browser, tab, before);
    defer testing.allocator.free(url);
    try testing.expectEqualStrings(marks_after_load, url);
    try waitUrlEndsWith(browser, tab, "#ran");
}

test "a back traversal the back/forward cache serves is ready in the turn its page was shown, before the page's next task (GH #684)" {
    const site = try Site.start(testing.allocator);
    defer site.stop();
    const kept = try site.url(testing.allocator, "/b.html");
    defer testing.allocator.free(kept);
    const next = try site.url(testing.allocator, "/c.html");
    defer testing.allocator.free(next);

    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const tab = try browser.createTab(.{});
    try navigateReady(browser, tab, kept);
    // Shown again from the cache (pageshow's persisted), it queues one task,
    // which marks the URL.
    testing.allocator.free(try evaluate(browser, tab, "onpageshow = (e) => { if (!e.persisted) return; onmessage = () => history.replaceState(null, '', '#ran'); postMessage('next', '*'); }; 0"));
    const shown = browser.traversableState(tab) orelse return error.NoSuchTab;
    try navigateReady(browser, tab, next);

    const before = browser.traversableState(tab) orelse return error.NoSuchTab;
    try testing.expect(try browser.traverseHistoryByDelta(tab, -1));
    const url = try waitReady(browser, tab, before);
    defer testing.allocator.free(url);
    // The very document the cache kept: no load ran.
    const state = browser.traversableState(tab) orelse return error.NoSuchTab;
    try testing.expect(state.document == shown.document and state.document_generation == shown.document_generation);
    try testing.expectEqualStrings(kept, url);
    try waitUrlEndsWith(browser, tab, "#ran");
}

test "a traversal's own steps stay a task behind the page's: the traverse navigate event fires after a task queued before history.back() (GH #684)" {
    const site = try Site.start(testing.allocator);
    defer site.stop();
    const page = try site.url(testing.allocator, "/b.html");
    defer testing.allocator.free(page);

    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const tab = try browser.createTab(.{});
    try navigateReady(browser, tab, page);
    testing.allocator.free(try evaluate(browser, tab, "history.pushState(null, '', '#pushed'); 0"));
    try waitUrlEndsWith(browser, tab, "#pushed");

    // The task is queued first, then the traversal appended: HTML fires
    // its navigate event from a global task ("checking if unloading is
    // canceled"), which comes after it.
    testing.allocator.free(try evaluate(browser, tab, "globalThis.order = []; onmessage = () => order.push('message'); navigation.onnavigate = () => order.push('navigate'); postMessage('first', '*'); history.back(); 0"));
    try waitUrlEndsWith(browser, tab, "/b.html");
    const Idle = struct {
        browser: *Browser,
        tab: Browser.TabId,
        fn met(context: *anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(context));
            const state = self.browser.traversableState(self.tab) orelse return true;
            return !state.navigating;
        }
    };
    var idle: Idle = .{ .browser = browser, .tab = tab };
    try testing.expectEqual(Browser.SpinOutcome.met, try browser.spinEventLoopUntil(.{ .context = &idle, .met = Idle.met }, 15_000));
    const order = try evaluate(browser, tab, "order.join()");
    defer testing.allocator.free(order);
    try testing.expect(std.mem.indexOf(u8, order, "\"message,navigate\"") != null);
}
