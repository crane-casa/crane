//! Lane bst598 (GitHub #1537): a page that navigates again from an event of its own navigation. The navigation API ends the navigation that is under way then,
//! in the middle of its own steps, which go on with its record: "commit a navigate event" read it after it had been freed, and the browser ended.
//!
//! - Guarded: a navigation that its own currententrychange ends, by another one or by stop(), and where the page is then, which is where Chrome 160, Firefox 162
//!   and Safari 27.0.1 are; and navigations at random from the handlers of navigations, with the current entry at the page's URL after each. Before the repair
//!   both met memory that was gone (SIGSEGV at the pattern of freed memory).
const std = @import("std");
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const testing = std.testing;
const page_url = "https://again.test/page.html";

/// `goesBack`: whether the page can still go back, which it cannot once its history takes another entry for the one that it shows, or a traversal to the entry before was left without an answer (GitHub #1896). It
/// has its turn behind all that a round has asked for.
/// `ways`: how a page navigates. `one`: a navigation, and in an event of it two more, or stop(), which ends it with no other in its place: then the record's
/// memory is nobody's as the step goes on. `wander`: `steps` navigations, and more from every handler, with what an event lets a page do.
const library =
    \\const quiet = r => { r.committed.catch(() => {}); r.finished.catch(() => {}); };
    \\const ways = { replace: u => location.replace(u), push: u => { location.href = u; }, navigate: u => quiet(navigation.navigate(u)), over: u => quiet(navigation.navigate(u, { history: 'replace' })), state: u => history.pushState(1, '', u) }, others = { ...ways, stop: () => stop() };
    \\const turn = () => new Promise(done => setTimeout(done));
    \\const says = () => location.hash + ' ' + navigation.entries().length + ' ' + navigation.currentEntry.index + (navigation.currentEntry.url === location.href ? '' : ' another entry') + (navigation.transition ? ' in transition' : '');
    \\const clear = () => { for (const e of ['navigate', 'currententrychange', 'navigatesuccess', 'navigateerror']) navigation['on' + e] = null; };
    \\globalThis.one = async (event, way, intercepts, then = way) => { ways.push('#0'); await turn(); let n = 0; const again = () => { if (n < 2) { n++; others[then]('#b' + n); } };
    \\  navigation.onnavigate = e => { if (intercepts) e.intercept({ handler: async () => {} }); if (event === 'navigate') again(); };
    \\  if (event !== 'navigate') navigation['on' + event] = again; const before = navigation.entries().length, at = navigation.currentEntry.index;
    \\  ways[way]('#a'); await turn(); await turn(); clear(); return says().replace(/ (\d+) (\d+)/, (_, l, i) => ' +' + (l - before) + ' +' + (i - at)); };
    \\globalThis.table = async () => { const lines = []; for (const event of ['currententrychange', 'navigatesuccess', 'navigateerror', 'navigate']) for (const way in ways) for (const intercepts of [true, false]) { await ways.push('#0'); await turn(); lines.push(event + ' | ' + way + ' | ' + (intercepts ? 'intercept() | ' : '- | ') + await one(event, way, intercepts)); } return lines.join('\n'); };
    \\globalThis.goesBack = async () => { if (!navigation.canGoBack) return 'goes back'; let settled = false; const r = navigation.back(), over = () => { settled = true; }; r.committed.then(over, over); r.finished.catch(() => {}); for (let i = 0; i < 3000 && !settled; i++) await turn(); return settled ? 'goes back' : 'stands at ' + says(); };
    \\globalThis.wander = async (seed, steps) => { let r = seed >>> 0; const any = n => { r = (Math.imul(r, 1103515245) + 12345) >>> 0; return (r >>> 8) % n; }; let deep = 0, n = 0, heard = 0, over = false;
    \\  const go = () => { const u = '#' + n++, k = any(11); if (k < 5) Object.values(ways)[k](u); else if (k === 5) quiet(navigation.back()); else if (k === 6) quiet(navigation.forward()); else if (k === 7) { const l = navigation.entries(); quiet(navigation.traverseTo(l[any(l.length)].key)); } else if (k === 8) navigation.updateCurrentEntry({ state: n }); else if (k === 9) ways.navigate(location.hash || '#0'); else stop(); };
    \\  const again = p => { if (over || any(p) || deep > 4) return; deep++; heard++; try { go(); } finally { deep--; } };
    \\  const wait = () => any(3) ? Promise.resolve() : any(2) ? turn() : Promise.reject(new Error('no'));
    \\  navigation.onnavigate = e => { const k = any(9); e.signal.onabort = () => again(2); if (k < 5 && e.canIntercept) { const o = {}; if (any(2)) o.handler = async () => { again(3); await wait(); again(3); }; if (e.cancelable && any(3) === 0) o.precommitHandler = async c => { again(3); if (any(3) === 0) try { c.redirect('#r' + n); } catch {} await wait(); }; if (any(3) === 0) o.focusReset = 'manual'; e.intercept(o); } else if (k === 5) e.preventDefault(); again(4); };
    \\  for (const t of ['currententrychange', 'navigatesuccess', 'navigateerror']) navigation['on' + t] = () => { for (const x of navigation.entries()) x.ondispose = () => again(3); again(3); };
    \\  onpopstate = onhashchange = () => again(5);
    \\  for (let i = 0; i < steps; i++) { deep = 0; go(); if (any(3) === 0) await turn(); if (navigation.currentEntry.url !== location.href) return 'step ' + i + ': the current entry is ' + navigation.currentEntry.url + ' at ' + location.href; }
    \\  clear(); onpopstate = onhashchange = null; over = true; for (let i = 0; i < 6; i++) await turn();
    \\  return navigation.currentEntry.url === location.href ? 'whole, ' + heard : 'the end: the current entry is ' + navigation.currentEntry.url + ' at ' + location.href; };
;

fn start() !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript(library);
    return browser;
}

/// What the promise of `source` is fulfilled with, a string. OWNED.
fn answerOf(browser: *Browser, source: []const u8) ![]u8 {
    const page = browser.current_context orelse return error.NoPage;
    const script = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = 'pending'; ({s}).then(a => {{ answer = a; }}, e => {{ answer = 'threw ' + e + e.stack; }})", .{source});
    defer testing.allocator.free(script);
    try page.runScript(script);
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const answer = try page.evaluateScriptToString("answer", testing.allocator);
        if (!std.mem.eql(u8, answer, "pending")) return answer;
        testing.allocator.free(answer);
        _ = try browser.runEventLoopBlocking(5);
    }
    return error.TimedOut;
}

test "a page that intercepts a navigation ends it from its own currententrychange, by another one or by stop()" {
    const browser = try start();
    defer browser.deinit();
    for ([_][2][]const u8{
        .{ "one('currententrychange', 'replace', true)", "#b2 +0 +0" },
        .{ "one('currententrychange', 'navigate', true)", "#b2 +3 +3" },
        .{ "one('currententrychange', 'replace', true, 'stop')", "#a +0 +0" },
        .{ "one('currententrychange', 'push', true, 'stop')", "#a +1 +1" },
    }) |case| {
        const answer = try answerOf(browser, case[0]);
        defer testing.allocator.free(answer);
        errdefer std.debug.print("{s}\n", .{case[0]});
        try testing.expectEqualStrings(case[1], answer);
    }
}

fn expectGoesBack(browser: *Browser) !void {
    const answer = try answerOf(browser, "goesBack()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("goes back", answer);
}

test "navigations from the handlers of navigations, by the two rounds after which the page could not go back" {
    const browser = try start();
    defer browser.deinit();
    for ([_][]const u8{ "wander(3916140115, 40)", "wander(3916148034, 40)" }) |source| {
        const answer = try answerOf(browser, source);
        defer testing.allocator.free(answer);
        try testing.expect(std.mem.startsWith(u8, answer, "whole"));
    }
    try expectGoesBack(browser);
}

test "navigations at random from the handlers of navigations" {
    const browser = try start();
    defer browser.deinit();
    var heard: usize = 0;
    for (0..40) |round| {
        const seed = std.testing.random_seed +% @as(u32, @intCast(round)) *% 7919;
        errdefer std.debug.print("seed {d}\n", .{seed});
        const source = try std.fmt.allocPrint(testing.allocator, "wander({d}, 40)", .{seed});
        defer testing.allocator.free(source);
        const answer = try answerOf(browser, source);
        defer testing.allocator.free(answer);
        if (!std.mem.startsWith(u8, answer, "whole")) {
            std.debug.print("{s}\n", .{answer});
            return error.TestUnexpectedResult;
        }
        heard += try std.fmt.parseInt(usize, answer["whole, ".len..], 10);
        try expectGoesBack(browser);
    }
    // Most navigations are the handlers' own. How many each round has says nothing: a page may make 200 in ten seconds (browsing_context.zig `navigation_rate_limit`),
    // which are gone after two or three rounds, and then it can only go to the entries that it has, as in Chrome 160 and Firefox 162. (Of 1,000 seeds the least had 367.)
    errdefer std.debug.print("the handlers navigated {d} times in all\n", .{heard});
    try testing.expect(heard > 100);
}
