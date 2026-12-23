//! What is asked for while a tab or a frame is on its way, by a Back or by an
//! address that the user has given, and its page has not come yet (GitHub #975,
//! #985).
//!
//! HTML's "navigate" ignores all of it while a navigable goes back (step 19: "any
//! attempts to navigate a navigable that is currently traversing are ignored"),
//! and a click on a link did nothing. In Chrome 160 and Firefox 162 the click wins
//! (wpt-results/lanes/str652/click-evidence/). Beside an address of the user's
//! HTML has the last one win, and a timer of the page that he was leaving won; in
//! Chrome it does not (985-evidence/). Here what is on its way gives way to what
//! the user has asked for since: by the browser's own side, or by acting on the
//! page. What the page does on its own, or late, for a press that came before, is
//! ignored (docs/deviations.md).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;
const user_input = html.user_input;

const here = "<!doctype html><title>here</title>" ++
    "<a id=link href=/next.html>x</a>" ++
    "<button id=goes onclick=\"location.href = '/next.html'\">x</button>" ++
    "<a id=handler href=\"javascript:void(0)\" onclick=\"location.href = '/next.html'\">x</a>" ++
    "<a id=address href=\"javascript:location.href = '/next.html'\">x</a>" ++
    "<form action=/next.html><button id=sends>x</button></form>" ++
    "<button id=late onclick=\"setTimeout(() => { location.href = '/next.html' }, 30)\">x</button>" ++
    "<button id=replaces onclick=\"location.replace('/next.html')\">x</button>" ++
    "<button id=api onclick=\"navigation.navigate('/next.html')\">x</button>" ++
    "<button id=reloads onclick=\"location.reload()\">x</button>" ++
    "<button id=zero onclick=\"history.go(0)\">x</button>" ++
    "<button id=apireload onclick=\"navigation.reload()\">x</button>" ++
    "<a id=text href=\"javascript:'<title>text</title>'\">x</a>" ++
    "<a id=nothing href=\"javascript:void(ran = true)\">x</a>" ++
    "<a id=fragment href=#x>x</a>" ++
    "<button id=both onclick=\"history.back(); location.href = '/next.html'\">x</button>" ++
    "<button id=fallback onclick=\"history.back(); setTimeout(() => { location.href = '/next.html' }, 30)\">x</button>" ++
    "<a id=linkback href=/next.html onclick=\"history.back()\">x</a>" ++
    "<button id=back onclick=\"history.back()\">x</button>" ++
    "<button id=forward onclick=\"history.forward()\">x</button>" ++
    "<button id=armsgo onclick=\"armed = () => { location.href = '/next.html' }\">x</button>" ++
    "<button id=armsreload onclick=\"armed = () => location.reload()\">x</button>";

/// Enough pages to go back to for the longest list of cases.
const behinds = 16;

const routes = blk: {
    const page = struct {
        fn of(path: []const u8, body: []const u8) http.Route {
            return .{ .path = path, .content_type = "text/html", .body = body };
        }
    }.of;
    var all: [behinds + 5]http.Route = undefined;
    all[0] = page("/framed.html", "<!doctype html><title>framed</title><iframe></iframe>");
    all[1] = page("/here.html", here);
    all[2] = page("/next.html", "<!doctype html><title>next</title>");
    all[3] = page("/next.html?", "<!doctype html><title>next</title>");
    all[4] = page("/again.html", here);
    all[4].held = true;
    all[4].held_after = 1;
    for (all[5..], 0..) |*route, i| {
        route.* = page(behindPath(i), "<!doctype html><title>behind</title>");
        route.held = true;
        route.held_after = 1;
    }
    const kept = all;
    break :blk kept;
};

fn behindPath(comptime n: usize) []const u8 {
    return std.fmt.comptimePrint("/behind{d}.html", .{n});
}

const behind_paths = blk: {
    var all: [behinds][]const u8 = undefined;
    for (&all, 0..) |*path, i| path.* = behindPath(i);
    const kept = all;
    break :blk kept;
};

/// Where a case is, and what is on its way there to the page behind: a Back of the
/// user's or of the page's, or that page's address, which the user has given.
const Variant = struct {
    frame: bool,
    by: enum { users_back, pages_back, address },

    const backs = [_]Variant{ .{ .frame = false, .by = .users_back }, .{ .frame = false, .by = .pages_back }, .{ .frame = true, .by = .pages_back } };
    const addresses = [_]Variant{ .{ .frame = false, .by = .address }, .{ .frame = true, .by = .address } };

    pub fn format(self: Variant, writer: *std.Io.Writer) !void {
        try writer.print("{s}, {s}", .{ if (self.frame) "in a frame" else "in the tab", switch (self.by) {
            .users_back => "Back by the user",
            .pages_back => "Back by the page",
            .address => "an address of the user's",
        } });
    }
};

/// What is shown at the end: another page, the page again, a script's text, or
/// the page behind.
const Comes = enum { next, again, text, behind };

const Case = struct {
    /// The control that the user presses, or a script of the page's.
    what: []const u8,
    comes: Comes = .behind,
    /// Whether the history has one entry more then.
    adds: bool = false,
    /// A press that the Back comes after: this is what the page does then.
    late: ?[]const u8 = null,
};

const How = enum { press, script, press_goes_back };

/// The element `#id` of the case's window.
fn find(place: Place, id: []const u8) !*runtime.Instance {
    const page = place.browser.current_context orelse return error.NoPage;
    var document = page.document_instance orelse return error.NoDocument;
    if (place.inFrame()) {
        const frame = (try dom.selector_matching.querySelector(document, "iframe")) orelse return error.NoFrame;
        document = (try interfaces.HTMLIFrameElement.get_contentDocument(frame)) orelse return error.NoDocument;
    }
    var selector: [32]u8 = undefined;
    return (try dom.selector_matching.querySelector(document, try std.fmt.bufPrint(&selector, "#{s}", .{id}))) orelse error.NoElement;
}

/// The user presses `#id`.
fn press(place: Place, id: []const u8) !void {
    const element = try find(place, id);
    var pointer: user_input.Pointer = .{};
    user_input.pointerMove(&pointer, element, .{});
    pointer.click_count = 1;
    user_input.pointerDown(&pointer, 0, .{});
    user_input.pointerUp(&pointer, 0, .{});
}

fn script(place: Place, text: []const u8) !void {
    const whole = try std.fmt.allocPrint(testing.allocator, "(w.eval({f}), '')", .{std.json.fmt(text, .{})});
    defer testing.allocator.free(whole);
    try place.run(whole);
}

fn tab(place: Place) u64 {
    return place.browser.current_context.?.browsing_context.?.id;
}

/// The case's window is on its way to the page `path`, whose answer waits: the page
/// behind the one that is shown, or the one that the address names.
fn begin(place: Place, variant: Variant, path: []const u8) !void {
    switch (variant.by) {
        .users_back => try testing.expect(try place.browser.traverseHistoryByDelta(tab(place), -1)),
        .pages_back => try script(place, "history.back()"),
        .address => {
            const document = (try interfaces.Node.get_ownerDocument(try find(place, "link"))).?;
            const window = (try interfaces.Document.get_defaultView(document)).?;
            const url = try std.fmt.allocPrint(testing.allocator, places.origin ++ "{s}", .{path});
            defer testing.allocator.free(url);
            _ = try place.browser.navigateNavigable(dom.browser_state.browsingContextOf(window).?.id, url, .{});
        },
    }
}

fn untilAskedTwice(place: Place, path: []const u8) !void {
    for (0..500) |_| {
        if (place.server.count(path) > 1) return;
        try place.turns(1);
    }
    return error.NeverAsked;
}

fn title(place: Place, is: []const u8) !bool {
    const condition = try std.fmt.allocPrint(testing.allocator, "w.document.title === '{s}' && w.document.readyState === 'complete'", .{is});
    defer testing.allocator.free(condition);
    return place.holds(condition);
}

/// Until the window shows the page `is`, or not: a case that fails says so at
/// its end.
fn untilShown(place: Place, is: []const u8) !void {
    for (0..60) |_| {
        if (try title(place, is)) return;
        try place.turns(1);
    }
}

/// One case with the page `n` behind /here.html, whose answer waits: what it
/// came to is told into `out` when it is not what was to come.
fn runCase(place: Place, n: usize, variant: Variant, how: How, case: Case, out: *std.ArrayList(u8)) !void {
    const allocator = testing.allocator;
    const server = place.server;
    const behind = behind_paths[n];
    try place.show(behind);
    try place.run("(w.location.href = '/here.html')");
    try place.until("w.location.pathname === '/here.html' && w.document.readyState === 'complete'");
    try place.turns(1);
    const length = try place.ask("w.history.length");
    defer allocator.free(length);
    const loads = server.count("/here.html");

    if (case.late != null or how == .press_goes_back) try press(place, case.what);
    if (how != .press_goes_back) try begin(place, variant, behind);
    try untilAskedTwice(place, behind);

    if (case.late) |does| {
        try script(place, does);
    } else switch (how) {
        .press => try press(place, case.what),
        .script => try script(place, case.what),
        .press_goes_back => {},
    }
    // It comes while the page behind is waited for still.
    switch (case.comes) {
        .next => try untilShown(place, "next"),
        .text => try untilShown(place, "text"),
        .again => for (0..60) |_| {
            if (server.count("/here.html") > loads and try title(place, "here")) break;
            try place.turns(1);
        },
        // Not before its answer.
        .behind => try place.turns(8),
    }
    server.release(behind);
    if (case.comes == .behind) try untilShown(place, "behind");
    try place.turns(8);

    const comes = if (case.comes == .again) "here" else @tagName(case.comes);
    // The page that an address names is a step of its own.
    const steps = @as(usize, @intFromBool(case.adds)) + @intFromBool(variant.by == .address and case.comes == .behind);
    const want = try std.fmt.allocPrint(allocator, "{s}, /here.html loaded {d} more, {s} asked for 2 times, the history {d} longer", .{ comes, @intFromBool(case.comes == .again), behind, steps });
    defer allocator.free(want);
    const shows = try place.ask("w.document.title");
    defer allocator.free(shows);
    const longer = try place.ask("w.history.length");
    defer allocator.free(longer);
    const is = try std.fmt.allocPrint(allocator, "{s}, /here.html loaded {d} more, {s} asked for {d} times, the history {d} longer", .{
        shows, server.count("/here.html") - loads, behind, server.count(behind), (try std.fmt.parseInt(i64, longer, 10)) - try std.fmt.parseInt(i64, length, 10),
    });
    defer allocator.free(is);
    if (!std.mem.eql(u8, want, is)) return out.print(allocator, "{f}: {s}\n   wants {s}\n   is    {s}\n", .{ variant, case.what, want, is });
    if (case.comes == .behind) return;
    // The entry that is shown comes after the one that was, or in its place.
    try script(place, "history.back()");
    const before = if (case.adds) "here" else "behind";
    for (0..500) |_| {
        if (try title(place, before)) return;
        try place.turns(1);
    }
    try out.print(allocator, "{f}: {s}\n   its Back does not come to {s}\n", .{ variant, case.what, before });
}

fn runCases(variants: []const Variant, how: How, cases: []const Case) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    for (variants) |variant| {
        const place = try Place.startWith(&routes, variant.frame, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        for (cases, 0..) |case, n| {
            errdefer std.debug.print("{f}: {s}\n", .{ variant, case.what });
            try runCase(place, n, variant, how, case, &out);
        }
    }
    try testing.expectEqualStrings("", out.items);
}

/// What a press on the page does while its window is on its way elsewhere.
const presses = [_]Case{
    .{ .what = "link", .comes = .next, .adds = true },
    .{ .what = "goes", .comes = .next, .adds = true },
    .{ .what = "handler", .comes = .next, .adds = true },
    .{ .what = "address", .comes = .next, .adds = true },
    .{ .what = "sends", .comes = .next, .adds = true },
    .{ .what = "late", .comes = .next, .adds = true },
    .{ .what = "api", .comes = .next, .adds = true },
    .{ .what = "replaces", .comes = .next },
    .{ .what = "reloads", .comes = .again },
    .{ .what = "zero", .comes = .again },
    .{ .what = "apireload", .comes = .again },
    .{ .what = "text", .comes = .text },
    // These leave the page alone, and what is on its way.
    .{ .what = "nothing" },
    .{ .what = "fragment", .adds = true },
};

/// What a page asks for on its own.
const own = [_]Case{
    .{ .what = "location.href = '/next.html'" },
    .{ .what = "location.replace('/next.html')" },
    .{ .what = "document.getElementById('link').click()" },
    .{ .what = "document.getElementById('goes').click()" },
    .{ .what = "document.forms[0].submit()" },
    .{ .what = "navigation.navigate('/next.html').committed.catch(() => {})" },
    .{ .what = "location.reload()" },
    .{ .what = "history.go(0)" },
    .{ .what = "navigation.reload().committed.catch(() => {})" },
    .{ .what = "location.href = 'javascript:\"<title>text</title>\"'" },
    .{ .what = "history.back()" },
    .{ .what = "navigation.back().committed.catch(() => {})" },
    .{ .what = "stop()" },
    .{ .what = "document.open(); document.write('<title>opened</title>'); document.close()" },
};

/// What it does late, for a press that came before.
const late = [_]Case{
    .{ .what = "armsgo", .late = "armed()" },
    .{ .what = "armsreload", .late = "armed()" },
};

test "a press on the page that is shown, while Back waits for its page, does what it says: a link, a form, a handler that goes or reloads" {
    try runCases(&Variant.backs, .press, &presses);
}

test "what the page asks for on its own while Back waits for its page is ignored, and the page behind is asked for once" {
    try runCases(&Variant.backs, .script, &own);
}

test "what the page does for a press before the Back is ignored too, however soon it comes" {
    try runCases(Variant.backs[1..], .press_goes_back, &.{
        .{ .what = "both" },
        .{ .what = "fallback" },
        .{ .what = "linkback" },
    });
    try runCases(&Variant.backs, .press, &late);
}

test "a press on the page that is shown, while the user's address waits for its page, does what it says" {
    try runCases(&Variant.addresses, .press, &presses);
}

test "what the page asks for on its own, or late, for a press before, while the user's address waits for its page is ignored" {
    try runCases(&Variant.addresses, .script, &own);
    try runCases(&Variant.addresses, .press, &late);
}

test "a press on the page's own Back while Back waits for its page goes one further, and that page alone comes" {
    for (Variant.backs) |variant| {
        const place = try Place.startWith(&routes, variant.frame, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        errdefer std.debug.print("{f}\n", .{variant});
        try place.show("/behind0.html");
        for ([_][]const u8{ "/behind1.html", "/here.html" }) |path| {
            const goes = try std.fmt.allocPrint(testing.allocator, "(w.location.href = '{s}')", .{path});
            defer testing.allocator.free(goes);
            try place.run(goes);
            const there = try std.fmt.allocPrint(testing.allocator, "w.location.pathname === '{s}' && w.document.readyState === 'complete'", .{path});
            defer testing.allocator.free(there);
            try place.until(there);
            try place.turns(1);
        }
        try begin(place, variant, "/behind1.html");
        try untilAskedTwice(place, "/behind1.html");
        try press(place, "back");
        try untilAskedTwice(place, "/behind0.html");
        place.server.release("/behind0.html");
        try place.until("w.location.pathname === '/behind0.html' && w.document.readyState === 'complete'");
        place.server.release("/behind1.html");
        try place.turns(8);
        try place.expect("w.location.pathname", "/behind0.html");
        try testing.expectEqual(@as(u32, 1), place.server.count("/here.html"));
        // The history is as it was: Forward is the page that was left out.
        try script(place, "history.forward()");
        try place.until("w.location.pathname === '/behind1.html' && w.document.readyState === 'complete'");
    }
}

test "a press on the page's own Forward while Back waits for its page stays at the page that is shown, and loads nothing" {
    for (Variant.backs) |variant| {
        const place = try Place.startWith(&routes, variant.frame, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        errdefer std.debug.print("{f}\n", .{variant});
        try place.show("/behind0.html");
        try place.run("(w.location.href = '/here.html')");
        try place.until("w.location.pathname === '/here.html' && w.document.readyState === 'complete'");
        try place.turns(1);
        try place.run("(w.shown = 'the same document')");
        try begin(place, variant, "/behind0.html");
        try untilAskedTwice(place, "/behind0.html");
        try press(place, "forward");
        try place.turns(8);
        place.server.release("/behind0.html");
        try place.turns(8);
        try place.expect("w.document.title + ', ' + w.shown + ', ' + w.history.length", "here, the same document, 2");
        try testing.expectEqual(@as(u32, 1), place.server.count("/here.html"));
        try script(place, "history.back()");
        try place.until("w.document.title === 'behind' && w.document.readyState === 'complete'");
    }
}

test "the user's own reload stays on its way whatever the page does on its own, and gives way to a press" {
    for ([_]struct { []const u8, bool, []const u8 }{
        .{ "location.href = '/next.html'", false, "/again.html" }, .{ "history.back()", false, "/again.html" }, .{ "stop()", false, "/again.html" }, .{ "goes", true, "/next.html" },
    }) |case| {
        const what, const user, const comes = case;
        const place = try Place.startWith(&routes, false, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{what});
        try place.show("/next.html");
        try place.run("(w.location.href = '/again.html')");
        try place.until("w.location.pathname === '/again.html' && w.document.readyState === 'complete'");
        try place.turns(1);
        const nexts = place.server.count("/next.html");
        try place.browser.reloadTraversable(tab(place));
        try untilAskedTwice(place, "/again.html");
        if (user) try press(place, what) else try script(place, what);
        if (user) {
            try place.until("w.location.pathname === '/next.html' && w.document.readyState === 'complete'");
        } else try place.turns(8);
        place.server.release("/again.html");
        try place.turns(8);
        try place.until("w.document.readyState === 'complete'");
        try place.expect("w.location.pathname", comes);
        try testing.expectEqual(@as(u32, 2), place.server.count("/again.html"));
        try testing.expectEqual(nexts + @intFromBool(user), place.server.count("/next.html"));
    }
}

test "a script's address runs while Back waits for its page" {
    for (Variant.backs) |variant| {
        const place = try Place.startWith(&routes, variant.frame, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        errdefer std.debug.print("{f}\n", .{variant});
        try place.show("/behind0.html");
        try place.run("(w.location.href = '/here.html')");
        try place.until("w.location.pathname === '/here.html' && w.document.readyState === 'complete'");
        try place.turns(1);
        try begin(place, variant, "/behind0.html");
        try untilAskedTwice(place, "/behind0.html");
        try script(place, "location.href = 'javascript:void(ran = true)'");
        try place.until("w.ran === true");
        place.server.release("/behind0.html");
        try place.until("w.document.title === 'behind'");
        try testing.expectEqual(@as(u32, 2), place.server.count("/behind0.html"));
    }
}

test "the user's own reload while Back waits for its page loads the page that is shown again" {
    for (Variant.backs[0..2]) |variant| {
        const place = try Place.startWith(&routes, false, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        try place.show("/behind0.html");
        try place.run("(w.location.href = '/here.html')");
        try place.until("w.location.pathname === '/here.html' && w.document.readyState === 'complete'");
        try place.turns(1);
        try begin(place, variant, "/behind0.html");
        try untilAskedTwice(place, "/behind0.html");
        try place.browser.reloadTraversable(tab(place));
        for (0..500) |_| {
            if (place.server.count("/here.html") > 1) break;
            try place.turns(1);
        }
        place.server.release("/behind0.html");
        try place.turns(10);
        try place.until("w.document.title === 'here' && w.document.readyState === 'complete'");
        try testing.expectEqual(@as(u32, 2), place.server.count("/behind0.html"));
        try testing.expectEqual(@as(u32, 2), place.server.count("/here.html"));
        try place.expect("w.history.length", "2");
    }
}
