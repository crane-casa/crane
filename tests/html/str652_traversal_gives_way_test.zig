//! What is asked for while a tab or a frame goes back, and the page behind has
//! not come yet (GitHub #975).
//!
//! HTML's "navigate" ignores all of it (step 19: "any attempts to navigate a
//! navigable that is currently traversing are ignored"), and a click on a link
//! did nothing. In Chrome 160 and Firefox 162 the click wins (wpt-results/lanes/
//! str652/click-evidence/). Here a traversal, the user's or a page's, gives way
//! to what the user has asked for since: by the browser's own side, or by acting
//! on the page. What the page does on its own, or late, for a press before the
//! Back, is ignored as the standard has it (docs/deviations.md).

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
    var all: [behinds + 4]http.Route = undefined;
    all[0] = page("/framed.html", "<!doctype html><title>framed</title><iframe></iframe>");
    all[1] = page("/here.html", here);
    all[2] = page("/next.html", "<!doctype html><title>next</title>");
    all[3] = page("/next.html?", "<!doctype html><title>next</title>");
    for (all[4..], 0..) |*route, i| {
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

/// Where a case is, and who goes back there: the user, or the page.
const Variant = struct {
    frame: bool,
    user: bool,

    const all = [_]Variant{ .{ .frame = false, .user = true }, .{ .frame = false, .user = false }, .{ .frame = true, .user = false } };

    pub fn format(self: Variant, writer: *std.Io.Writer) !void {
        try writer.print("{s}, Back by {s}", .{ if (self.frame) "in a frame" else "in the tab", if (self.user) "the user" else "the page" });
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
    if (how != .press_goes_back) {
        if (variant.user) {
            try testing.expect(try place.browser.traverseHistoryByDelta(tab(place), -1));
        } else try script(place, "history.back()");
    }
    for (0..500) |_| {
        if (server.count(behind) > 1) break;
        try place.turns(1);
    } else return error.NeverAsked;

    if (case.late) |late| {
        try script(place, late);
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
    const want = try std.fmt.allocPrint(allocator, "{s}, /here.html loaded {d} more, {s} asked for 2 times, the history {d} longer", .{ comes, @intFromBool(case.comes == .again), behind, @intFromBool(case.adds) });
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

test "a press on the page that is shown, while Back waits for its page, does what it says: a link, a form, a handler that goes or reloads" {
    try runCases(&Variant.all, .press, &.{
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
        // These leave the page alone, and the Back.
        .{ .what = "nothing" },
        .{ .what = "fragment", .adds = true },
    });
}

test "what the page asks for on its own while Back waits for its page is ignored, and the page behind is asked for once" {
    try runCases(&Variant.all, .script, &.{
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
    });
}

test "what the page does for a press before the Back is ignored too, however soon it comes" {
    try runCases(&.{ .{ .frame = false, .user = false }, .{ .frame = true, .user = false } }, .press_goes_back, &.{
        .{ .what = "both" },
        .{ .what = "fallback" },
        .{ .what = "linkback" },
    });
    try runCases(&Variant.all, .press, &.{
        .{ .what = "armsgo", .late = "armed()" },
        .{ .what = "armsreload", .late = "armed()" },
    });
}

test "a script's address runs while Back waits for its page" {
    for (Variant.all) |variant| {
        const place = try Place.startWith(&routes, variant.frame, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        errdefer std.debug.print("{f}\n", .{variant});
        try place.show("/behind0.html");
        try place.run("(w.location.href = '/here.html')");
        try place.until("w.location.pathname === '/here.html' && w.document.readyState === 'complete'");
        try place.turns(1);
        if (variant.user) {
            try testing.expect(try place.browser.traverseHistoryByDelta(tab(place), -1));
        } else try script(place, "history.back()");
        for (0..500) |_| {
            if (place.server.count("/behind0.html") > 1) break;
            try place.turns(1);
        } else return error.NeverAsked;
        try script(place, "location.href = 'javascript:void(ran = true)'");
        try place.until("w.ran === true");
        place.server.release("/behind0.html");
        try place.until("w.document.title === 'behind'");
        try testing.expectEqual(@as(u32, 2), place.server.count("/behind0.html"));
    }
}

test "the user's own reload while Back waits for its page loads the page that is shown again" {
    for ([_]bool{ true, false }) |user| {
        const place = try Place.startWith(&routes, false, .{ .back_forward_cache_size = 0 });
        defer place.stop();
        try place.show("/behind0.html");
        try place.run("(w.location.href = '/here.html')");
        try place.until("w.location.pathname === '/here.html' && w.document.readyState === 'complete'");
        try place.turns(1);
        if (user) {
            try testing.expect(try place.browser.traverseHistoryByDelta(tab(place), -1));
        } else try script(place, "history.back()");
        for (0..500) |_| {
            if (place.server.count("/behind0.html") > 1) break;
            try place.turns(1);
        } else return error.NeverAsked;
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
