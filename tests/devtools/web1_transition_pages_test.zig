//! A view transition from page to page (CSS View Transitions 2, `@view-transition { navigation: auto }`; GitHub #2505): the old page is captured before it goes, its `pageswap` and the new page's
//! `pagereveal` have a ViewTransition each, and the new one's animates from what the old page looked like. In both forms: where each page has a process, what was captured goes with the navigation.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// Each page tells in the tab's own session storage what it heard, and `#a` is captured in both.
fn page(comptime rule: []const u8, comptime box: []const u8) []const u8 {
    return "<!doctype html><title>page</title><style>" ++ rule ++ " body { margin: 0 } :root { view-transition-name: none } #a { view-transition-name: a; height: 50px; width: " ++ box ++ " } ::view-transition-group(*), ::view-transition-old(*), ::view-transition-new(*) { animation-duration: 10ms }</style><div id=a></div><script>" ++
        \\const say = (what) => { sessionStorage.said = (sessionStorage.said || '') + what + '|'; };
        \\const settled = (promise, name) => promise.then(() => say(name), (e) => say(`${name}: ${e && e.name}`));
        \\addEventListener('pageswap', (e) => {
        \\  say(`swap ${e.viewTransition ? 'with [' + [...e.viewTransition.types] + ']' : 'null'} ${document.activeViewTransition === e.viewTransition} ${e.activation ? e.activation.navigationType : 'not told'}`);
        \\  if (location.search.includes('wide')) requestAnimationFrame(() => { a.style.width = '300px'; say('frame'); });
        \\  if (location.search.includes('skips')) e.viewTransition.skipTransition();
        \\  addEventListener('pagehide', () => say('hide'));
        \\});
        \\addEventListener('pagereveal', (e) => {
        \\  if (!e.viewTransition) { if (sessionStorage.said) say('reveal null'); return; }
        \\  say(`reveal with [${[...e.viewTransition.types]}] ${document.activeViewTransition === e.viewTransition}`);
        \\  settled(e.viewTransition.updateCallbackDone, 'done');
        \\  settled(e.viewTransition.ready.then(() => say(document.getAnimations().filter((one) => one.effect.pseudoElement.includes('group')).map((one) => one.effect.getKeyframes().map((frame) => frame.width).join(' to ')).join())), 'ready');
        \\  settled(e.viewTransition.finished, 'finished');
        \\});
        \\globalThis.go = (url) => { sessionStorage.said = ''; requestAnimationFrame(() => requestAnimationFrame(() => { location.href = url; })); };
        \\globalThis.back = (by) => { sessionStorage.said = ''; requestAnimationFrame(() => requestAnimationFrame(() => history.go(by))); };
        \\</script>
    ;
}

const site_pages = [_]events.Page{
    .{ "/old", page("@view-transition { navigation: auto; types: gone slow }", "100px"), "" },
    .{ "/new", page("@view-transition { navigation: auto }", "200px"), "" },
    .{ "/twice", page("@view-transition { navigation: auto } @view-transition { types: last }", "200px"), "" },
    .{ "/none", page("@media (max-width: 1px) { @view-transition { navigation: auto } }", "200px"), "" },
    .{ "/led", "", "Location: /new\r\n" },
};

const Pages = struct {
    fx: events.Fixture,
    tab: Tab,

    fn start(self: *Pages, own_processes: bool) !void {
        self.fx = .{ .own_processes = own_processes };
        try self.fx.start(.{}, &site_pages);
        self.tab = .first(&self.fx);
    }

    /// From `from` by `act`: what both pages say, once the new one has said `last`.
    fn expect(self: *Pages, from: []const u8, act: []const u8, want: []const u8) !void {
        if (from.len > 0) try self.tab.go(from);
        errdefer std.debug.print("{s}: {s}\n", .{ from, act });
        try self.fx.run(act);
        const wait = "new Promise((done) => { const ask = () => /\\|(reveal null|finished[^|]*)\\|$/.test(sessionStorage.said) ? done(sessionStorage.said) : setTimeout(ask, 10); ask(); })";
        var said: []const u8 = "";
        // (The page that is asked may go meanwhile.)
        const waiting: @import("give_up").Deadline = .default();
        while (waiting.on("the new page")) {
            const answer = try self.tab.ask("Runtime.evaluate", .{ .expression = wait, .awaitPromise = true, .returnByValue = true });
            said = @import("cdp_client.zig").stringAt(answer, "result.result.value") orelse continue;
            break;
        }
        try testing.expectEqualStrings(want, said);
    }
};

test "a navigation between two pages that ask for it is a view transition from the one to the other (GitHub #2505)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var pages: Pages = undefined;
        try pages.start(own_processes);
        defer pages.fx.stop();
        try pages.expect("/old", "go('/new')", "swap with [gone,slow] true push|hide|reveal with [] true|done|100px to 200px|ready|finished|");
        // What the page does as it hears of it is captured still, and a redirect within the origin is none.
        try pages.expect("/old?wide", "go('/led')", "swap with [gone,slow] true push|frame|hide|reveal with [] true|done|300px to 200px|ready|finished|");
        // Back, where the page was kept, and there again.
        try pages.expect("", "back(-1)", "swap with [] true traverse|hide|reveal with [gone,slow] true|done|200px to 300px|ready|finished|");
    }
}

test "no navigation is a view transition that one of the pages does not ask for, or that is the user's, a reload or to another origin (GitHub #2505)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var pages: Pages = undefined;
        try pages.start(own_processes);
        defer pages.fx.stop();
        try pages.expect("/old", "go('/none')", "swap with [gone,slow] true push|hide|reveal null|");
        try pages.expect("/none", "go('/new')", "swap null true push|hide|reveal null|");
        // The last rule says nothing of a navigation.
        try pages.expect("/twice", "go('/new')", "swap null true push|hide|reveal null|");
        try pages.expect("/old?skips", "go('/new')", "swap with [gone,slow] true push|hide|reveal null|");
        try pages.expect("/old", "sessionStorage.said = ''; requestAnimationFrame(() => requestAnimationFrame(() => location.reload()))", "swap null true reload|hide|reveal null|");
        // The client's own.
        try pages.tab.go("/old");
        _ = try pages.tab.says("new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))).then(() => { sessionStorage.said = ''; })");
        try pages.tab.go("/new");
        try pages.expect("", "0", "swap null true push|hide|reveal null|");
    }
}
