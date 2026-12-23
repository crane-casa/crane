//! Every event's timeStamp is measured from its global's time origin, whichever interface made it.
//!
//! DOM 2.5, inner event creation steps, step 3: "Initialize event's timeStamp attribute to the relative high resolution
//! coarse time given time and event's relevant global object" - the scale of performance.now() (HR-Time 7). Eight
//! interfaces' constructors wrote the attribute themselves, from the host's monotonic clock: `new PopStateEvent('x')
//! .timeStamp` was the milliseconds since the machine started, which is a wrong number and one no page may learn.
//!
//! The step is every event's, so it is taken where every event's Event part is made, and this file asks every constructor
//! a window has, and every interface createEvent() makes.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = h.engine;
const platform = @import("platform");
const give_up = @import("give_up");

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// A page with an origin: the navigation API has nothing to say about about:blank.
fn open() !h.Page {
    const url = "http://node650.test/page.html";
    const browser = try h.browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><title>t</title><body></body>", .{ .base_url = url });
    return .{ .browser = browser };
}

/// What `source` answers in the page.
fn answer(page: h.Page, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
}

/// Every interface a window exposes that inherits from Event and can be constructed: an event of each, made between two
/// readings of the clock its timeStamp is read on. Its answer: each that is wrong. An interface whose constructor is not
/// written yet makes an object with no type at all, and is passed over: it takes none of the steps this file is about.
const every_constructor =
    \\(() => {
    \\  // wall-clock: lower bound: two readings of the one clock an event's time is read on, before and after it was made: the later is no smaller, however long that took
    \\  const now = () => performance.now();
    \\  let destination;
    \\  navigation.addEventListener('navigate', (event) => { destination = event.destination; }, { once: true });
    \\  location.hash = 'destination';
    \\  const required = {
    \\    NavigateEvent: () => ({ destination, signal: new AbortController().signal }),
    \\    NavigationCurrentEntryChangeEvent: () => ({ from: navigation.currentEntry }),
    \\    PromiseRejectionEvent: () => ({ promise: Promise.resolve() }),
    \\  };
    \\  const wrong = [], made = [], refused = [], unfinished = [];
    \\  for (const name of Object.getOwnPropertyNames(globalThis)) {
    \\    const Type = globalThis[name];
    \\    if (typeof Type !== 'function' || (Type !== Event && !(Type.prototype instanceof Event))) continue;
    \\    const before = now();
    \\    let event;
    \\    try { event = new Type('x', required[name]?.() ?? {}); } catch (e) { refused.push(name); continue; }
    \\    const after = now();
    \\    if (event.type !== 'x') { unfinished.push(name); continue; }
    \\    made.push(name);
    \\    if (!(before <= event.timeStamp && event.timeStamp <= after)) wrong.push(name + ' ' + event.timeStamp + ' between ' + before + ' and ' + after);
    \\  }
    \\  for (const name of ['Event', 'CustomEvent', 'PopStateEvent', 'HashChangeEvent', 'PageTransitionEvent', 'ProgressEvent', 'PromiseRejectionEvent', 'ErrorEvent', 'CloseEvent', 'MediaQueryListEvent', 'MouseEvent', 'MessageEvent',
    \\    'NavigateEvent', 'NavigationCurrentEntryChangeEvent', 'PageRevealEvent', 'PageSwapEvent'])
    \\    if (!made.includes(name)) wrong.push(name + ' was not made');
    \\  return wrong.length ? wrong.join('; ') : made.length >= 25 ? 'ok' : 'only ' + made.length + ' made; refused ' + refused.join(' ') + '; unfinished ' + unfinished.join(' ');
    \\})()
;

/// DOM 4.5 createEvent(): its interfaces.
const every_created =
    \\(() => {
    \\  // wall-clock: lower bound: two readings of the one clock an event's time is read on, before and after it was made: the later is no smaller, however long that took
    \\  const now = () => performance.now();
    \\  const wrong = [];
    \\  for (const name of ['BeforeUnloadEvent', 'CompositionEvent', 'CustomEvent', 'DeviceMotionEvent', 'DeviceOrientationEvent', 'DragEvent', 'Event', 'FocusEvent',
    \\    'HashChangeEvent', 'KeyboardEvent', 'MessageEvent', 'MouseEvent', 'StorageEvent', 'TextEvent', 'TouchEvent', 'UIEvent']) {
    \\    const before = now();
    \\    let event;
    \\    try { event = document.createEvent(name); } catch (e) { continue; }
    \\    const after = now();
    \\    if (!(before <= event.timeStamp && event.timeStamp <= after)) wrong.push(name + ' ' + event.timeStamp + ' between ' + before + ' and ' + after);
    \\  }
    \\  return wrong.length ? wrong.join('; ') : 'ok';
    \\})()
;

fn everyEvent() !void {
    const page = try open();
    defer page.close();
    for ([_][]const u8{ every_constructor, every_created }) |source| {
        const got = try answer(page, source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings("ok", got);
    }
}

test "an event's timeStamp is a time since its global's time origin, whichever interface made it" {
    try h.onFreshThread(everyEvent);
}

/// `advanceClock(ms)`: the testing platform's, of the Browser whose platform state is `data`.
fn advanceSteps(data: ?*anyopaque, args: []const h.runtime.JSValue) h.runtime.EngineError!h.runtime.JSValue {
    const browser_platform: *platform.BrowserPlatform = @ptrCast(@alignCast(data.?));
    const ms = if (args.len == 1 and args[0] == .number) args[0].number else return h.runtime.EngineError.TypeError;
    platform.adapter.advanceClock(browser_platform, @intFromFloat(ms * std.time.ns_per_ms));
    return .undefined;
}

/// On a clock the test moves: an event keeps the moment it was made, not one of when it is read.
fn readLater() !void {
    const browser = try h.browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
    // The function outlives the realm it is defined on.
    var advance: h.runtime.BuiltinFunction = undefined;
    defer browser.deinit();
    const url = "http://node650.test/page.html";
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    try (browser.current_context orelse return error.NoPage).loadHTML("<!doctype html><title>t</title><body></body>", .{ .base_url = url });
    const state = browser.scope.existing(@import("html").platform_state.PlatformState) orelse return error.NoPlatformState;
    advance = .{ .steps = advanceSteps, .data = state.browser orelse return error.NoPlatformState };
    try engine.defineBuiltinFunction(browser.getRealm() orelse return error.NoRealm, "advanceClock", 1, &advance);
    const got = try answer(.{ .browser = browser },
        \\(() => {
        \\  const wrong = [], kept = [];
        \\  const makers = {
        \\    event: () => new Event('x'), options: () => new Event('x', { bubbles: true }), custom: () => new CustomEvent('x'), detail: () => new CustomEvent('x', { detail: 1 }),
        \\    mouse: () => new MouseEvent('x'), created: () => document.createEvent('Event'), message: () => new MessageEvent('x'),
        \\  };
        \\  for (let round = 0; round < 3; round++) for (const [name, make] of Object.entries(makers)) {
        \\    advanceClock(3.3);
        \\    // What an event made at the same moment says at once.
        \\    kept.push([name, make(), new Event('x').timeStamp]);
        \\  }
        \\  advanceClock(1234.5);
        \\  let before = -1;
        \\  for (const [name, event, made] of kept) {
        \\    if (event.timeStamp !== made) wrong.push(name + ' ' + event.timeStamp + ' made at ' + made);
        \\    if (made < before + 3) wrong.push(name + ' made at ' + made + ', 3.3 ms after ' + before);
        \\    before = made;
        \\  }
        \\  if (new Event('x').timeStamp < before + 1234) wrong.push('one made after them all');
        \\  return wrong.length ? wrong.join('; ') : 'ok';
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("ok", got);
}

test "an event's timeStamp is the moment it was made, however much later it is read" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try h.onFreshThread(readLater);
}

/// The browser's own events, made for script to hear: a fragment navigation's.
fn theBrowsersOwn() !void {
    const page = try open();
    defer page.close();
    try page.run(
        \\// wall-clock: lower bound: two readings of the one clock an event's time is read on, before and after it was made: the later is no smaller, however long that took
        \\globalThis.now = () => performance.now();
        \\globalThis.heard = [];
        \\const hear = (event) => heard.push([event.type, event.isTrusted, event.timeStamp >= began && event.timeStamp <= now()].join(' '));
        \\globalThis.began = now();
        \\for (const type of ['navigate', 'currententrychange']) navigation.addEventListener(type, hear);
        \\for (const type of ['popstate', 'hashchange']) addEventListener(type, hear);
        \\location.hash = 'one';
    );
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        const got = try answer(page, "heard.length < 4 ? 'wait' : heard.sort().join('; ')");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "wait")) {
            if (deadline.expired()) return error.TestConditionNeverCame;
            continue;
        }
        return testing.expectEqualStrings("currententrychange true true; hashchange true true; navigate true true; popstate true true", got);
    }
}

test "the browser's own events of a navigation are on the same scale" {
    try h.onFreshThread(theBrowsersOwn);
}
