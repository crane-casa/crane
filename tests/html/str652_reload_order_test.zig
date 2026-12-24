//! A reload beside another navigation of the same tab or frame: the one that was
//! asked for last wins (GitHub #942, #955).
//!
//! HTML has a reload take a turn in the tab's traversal queue ("reload" step 4),
//! and only there does it end the navigation on its way ("apply the history
//! step" step 8.4). Asked for last, it could lose to an answer that came before
//! its turn, which showed once in hundreds of runs; asked for first, it ended
//! what came after it. In Chrome 160, Firefox 162 and Safari 27.3 a reload is a
//! navigation like another (wpt-results/lanes/str652/942-evidence/; [ruling
//! str652-63], docs/deviations.md). The first three tests ask for each pair in
//! both orders, in the tab itself and in a frame.
//!
//! Every page writes its name down as it runs, so a case is held to the pages
//! that were made, not only to the last one.

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;

/// A page that says that it is there, with the controls that the cases use.
fn page(comptime name: []const u8) []const u8 {
    return "<!doctype html><title>" ++ name ++ "</title><script>sessionStorage.made = (sessionStorage.made ?? '') + '" ++ name ++ " '</script>" ++
        "<a id=link href=/next.html>x</a><a id=both href=/next.html onclick='location.reload()'>x</a>" ++
        "<form method=post action=/next.html><button id=button>x</button></form>";
}

const routes = [_]http.Route{
    .{ .path = "/framed.html", .content_type = "text/html", .body = "<!doctype html><title>framed</title><iframe></iframe>" },
    .{ .path = "/first.html", .content_type = "text/html", .body = page("first") },
    .{ .path = "/next.html", .content_type = "text/html", .body = page("next") },
    .{ .path = "/held.html", .content_type = "text/html", .body = page("held"), .held = true },
    // Two frames: the second one's Back waits for its page.
    .{ .path = "/two.html", .content_type = "text/html", .body = "<!doctype html><title>two</title><iframe src=/first.html></iframe><iframe src=/slow-back.html></iframe>" },
    .{ .path = "/slow-back.html", .content_type = "text/html", .body = "<!doctype html><title>slow back</title>", .held = true, .held_after = 1 },
    // The tab's own Back waits for its page: one with a frame is in no back/forward cache.
    .{ .path = "/slow-tab.html", .content_type = "text/html", .body = "<!doctype html><title>slow tab</title><iframe srcdoc=x></iframe>", .held = true, .held_after = 1 },
    .{ .path = "/one.html", .content_type = "text/html", .body = "<!doctype html><title>one</title><iframe src=/first.html></iframe>" },
    .{ .path = "/other.html", .content_type = "text/html", .body = "<!doctype html><title>other</title>" },
};

const Ask = struct {
    name: []const u8,
    /// Run in the page's own realm.
    script: []const u8,
    /// The page that it leads to.
    to: []const u8 = "next",
    frame_only: bool = false,
    /// A form's navigation is planned: it starts in a task of its own.
    planned: bool = false,
};

const reloads = [_]Ask{
    .{ .name = "location.reload()", .script = "location.reload()", .to = "first" },
    .{ .name = "history.go(0)", .script = "history.go(0)", .to = "first" },
    .{ .name = "navigation.reload()", .script = "quiet(navigation.reload())", .to = "first" },
};

const blob_page = "URL.createObjectURL(new Blob([`<!doctype html><title>blob</title><script>sessionStorage.made = (sessionStorage.made ?? '') + 'blob '</` + `script>`], { type: 'text/html' }))";

const navigations = [_]Ask{
    .{ .name = "location.href", .script = "location.href = '/next.html'" },
    .{ .name = "location.replace()", .script = "location.replace('/next.html')" },
    .{ .name = "navigation.navigate()", .script = "quiet(navigation.navigate('/next.html'))" },
    .{ .name = "open(_self)", .script = "open('/next.html', '_self')" },
    .{ .name = "a link", .script = "document.getElementById('link').click()" },
    .{ .name = "form.submit()", .script = "document.forms[0].submit()", .planned = true },
    .{ .name = "a form's button", .script = "document.getElementById('button').click()", .planned = true },
    .{ .name = "a blob's address", .script = "location.href = " ++ blob_page, .to = "blob" },
    .{ .name = "frame.src", .script = "frameElement.src = '/next.html'", .frame_only = true },
    .{ .name = "frame.srcdoc", .script = "frameElement.srcdoc = `<title>srcdoc</title><script>sessionStorage.made = (sessionStorage.made ?? '') + 'srcdoc '</` + `script>`", .to = "srcdoc", .frame_only = true },
};

/// In a fresh /first.html: `scripts`, one after another in one task, and then
/// the pages that were made and the one that is shown. Caller frees.
fn made(place: Place, scripts: []const []const u8) ![]u8 {
    try place.show("/first.html");
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try source.appendSlice(testing.allocator, "const quiet = r => { r.committed.catch(() => {}); r.finished.catch(() => {}) }; sessionStorage.made = '';");
    for (scripts) |script| try source.print(testing.allocator, "{s};", .{script});
    const call = try std.fmt.allocPrint(testing.allocator, "w.eval({f})", .{std.json.fmt(source.items, .{})});
    defer testing.allocator.free(call);
    try place.run(call);
    // One page is there, and then whatever comes after it.
    for (0..200) |_| {
        if (try place.holds("w.sessionStorage.made !== '' && w.document.readyState === 'complete'")) break;
        try place.turns(1);
    }
    try place.turns(8);
    return place.ask("w.sessionStorage.made + 'at ' + w.document.title");
}

/// The cases of `first` before `second` in `place` that do not end with
/// `second`'s page as the only one made, a line each.
fn wrong(place: Place, out: *std.ArrayList(u8), first: Ask, second: Ask) !void {
    if (!place.inFrame() and (first.frame_only or second.frame_only)) return;
    const got = try made(place, &.{ first.script, second.script });
    defer testing.allocator.free(got);
    var want: [64]u8 = undefined;
    if (std.mem.eql(u8, got, try std.fmt.bufPrint(&want, "{s} at {s}", .{ second.to, second.to }))) return;
    try out.print(testing.allocator, "{s}, then {s} ({s}): {s}\n", .{ first.name, second.name, place.window, got });
}

test "a navigation that is asked for after a reload is the one that comes" {
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(&routes, frame);
        defer place.stop();
        var lost: std.ArrayList(u8) = .empty;
        defer lost.deinit(testing.allocator);
        for (navigations) |navigation| try wrong(place, &lost, reloads[0], navigation);
        for (reloads[1..]) |reload| try wrong(place, &lost, reload, navigations[0]);
        // The click on a link whose handler reloads.
        const click = [_]Ask{.{ .name = "a link whose handler reloads", .script = "document.getElementById('both').click()" }};
        try wrong(place, &lost, .{ .name = "nothing", .script = "" }, click[0]);
        try testing.expectEqualStrings("", lost.items);
    }
}

test "a reload that is asked for after a navigation is the one that comes" {
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(&routes, frame);
        defer place.stop();
        var lost: std.ArrayList(u8) = .empty;
        defer lost.deinit(testing.allocator);
        for (navigations) |navigation| try wrong(place, &lost, navigation, reloads[0]);
        for (reloads[1..]) |reload| {
            try wrong(place, &lost, navigations[0], reload);
            try wrong(place, &lost, navigations[7], reload);
        }
        try testing.expectEqualStrings("", lost.items);
    }
}

test "two reloads load the page once, stop() and document.open() end a reload, and what goes to no other page leaves it alone" {
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(&routes, frame);
        defer place.stop();
        var other: std.ArrayList(u8) = .empty;
        defer other.deinit(testing.allocator);
        for (reloads) |first| for (reloads) |second| try wrong(place, &other, first, second);
        for ([_]struct { []const []const u8, []const u8 }{
            .{ &.{ "location.reload()", "stop()" }, "at first" },
            .{ &.{ "location.reload()", "location.hash = 'x'" }, "first at first" },
            .{ &.{ "location.reload()", "document.open(); document.write('<title>written</title>'); document.close()" }, "at written" },
            .{ &.{ "location.reload()", "location.href = 'javascript:void(0)'" }, "first at first" },
            .{ &.{ "location.href = 'javascript:void(0)'", "location.reload()" }, "first at first" },
            .{ &.{ "location.reload()", "location.href = `javascript:'<title>text</title>'`" }, "at text" },
            .{ &.{ "location.href = `javascript:'<title>text</title>'`", "location.reload()" }, "first at first" },
        }) |case| {
            const got = try made(place, case[0]);
            defer testing.allocator.free(got);
            if (!std.mem.eql(u8, got, case[1])) try other.print(testing.allocator, "{s}, then {s} ({s}): {s}, not {s}\n", .{ case[0][0], case[0][1], place.window, got, case[1] });
        }
        try testing.expectEqualStrings("", other.items);
    }
}

/// A tab with two frames, whose second one goes back to a page that waits: the
/// tab's history has something to do until /slow-back.html is released.
fn queueHeld(place: Place) !void {
    try place.browser.navigate(places.origin ++ "/two.html", .window);
    try place.until("w.document.readyState === 'complete'");
    try place.turns(1);
    try place.run("w.frames[1].location.href = '/other.html'");
    try place.until("w.frames[1].document.title === 'other' && w.frames[1].document.readyState === 'complete'");
    try place.turns(1);
    try place.run("(w.sessionStorage.made = '', w.frames[1].history.back())");
    for (0..500) |_| {
        if (place.server.count("/slow-back.html") == 2) return;
        try place.turns(1);
    }
    return error.NeverAsked;
}

test "an answer that comes while the reload waits for its turn does not bring the navigation back that the reload has ended" {
    const asks = [_]struct { script: []const u8, expected: []const u8 }{
        .{ .script = "location.href = '/next.html'; location.reload()", .expected = "first at first" },
        .{ .script = "location.reload(); location.href = '/next.html'", .expected = "next at next" },
        .{ .script = "location.reload(); location.reload()", .expected = "first at first" },
    };
    for (asks) |ask| {
        const place = try Place.start(&routes, false);
        defer place.stop();
        try queueHeld(place);
        const call = try std.fmt.allocPrint(testing.allocator, "w.frames[0].eval({f})", .{std.json.fmt(ask.script, .{})});
        defer testing.allocator.free(call);
        try place.run(call);
        // The answer that would come between: it is there, and has been read.
        for (0..60) |_| {
            if (place.server.answered("/next.html") > 0) break;
            try place.turns(1);
        }
        try place.turns(4);
        place.server.release("/slow-back.html");
        try place.until("w.frames[1].document.title === 'slow back' && w.sessionStorage.made !== ''");
        try place.turns(10);
        try place.expect("w.sessionStorage.made + 'at ' + w.frames[0].document.title", ask.expected);
    }
}

test "the page waits for a frame whose navigation its reload has replaced, and not for a reload that is stopped" {
    const place = try Place.start(&routes, false);
    defer place.stop();
    try place.browser.navigate(places.origin ++ "/two.html", .window);
    try place.until("w.document.readyState === 'complete'");
    // A frame's reload after its navigation: the frame loads once more.
    try place.run("(w.loads = [], w.sessionStorage.made = '', w.document.querySelector('iframe').onload = () => w.loads.push(w.frames[0].document.title), w.frames[0].eval(\"location.href = '/held.html'; location.reload(); ''\"))");
    try place.until("w.loads.length > 0");
    try place.turns(5);
    try place.expect("w.loads.join() + ' ' + w.sessionStorage.made", "first first ");
    try place.run("w.frames[0].eval(\"location.href = '/held.html'; location.reload(); stop(); ''\")");
    try place.turns(8);
    try place.expect("w.loads.join() + ' ' + w.sessionStorage.made + w.document.readyState", "first first complete");
}

/// A script's address that gives a text, which is a page of its own.
const text = Ask{ .name = "a script's text", .script = "location.href = `javascript:'<title>text</title>'`", .to = "text" };

test "the text that a script's address gives is the page that stays, whatever was asked for before it" {
    const more = [_]Ask{
        .{ .name = "about:blank", .script = "location.href = 'about:blank'" },
        .{ .name = "frame.src = about:blank", .script = "frameElement.src = 'about:blank'", .frame_only = true },
        .{ .name = "no frame.srcdoc any more", .script = "frameElement.srcdoc = 'gone'; frameElement.removeAttribute('src'); frameElement.removeAttribute('srcdoc')", .frame_only = true },
    };
    for ([_]bool{ false, true }) |frame| {
        const place = try Place.start(&routes, frame);
        defer place.stop();
        var other: std.ArrayList(u8) = .empty;
        defer other.deinit(testing.allocator);
        for (navigations ++ more) |first| {
            if (first.frame_only and !frame) continue;
            // Its navigation starts after the script's address was given.
            if (first.planned) continue;
            try place.show("/first.html");
            const both = try std.fmt.allocPrint(testing.allocator, "const quiet = r => {{ r.committed.catch(() => {{}}); r.finished.catch(() => {{}}) }}; {s}; {s}", .{ first.script, text.script });
            defer testing.allocator.free(both);
            const call = try std.fmt.allocPrint(testing.allocator, "(w.eval({f}), '')", .{std.json.fmt(both, .{})});
            defer testing.allocator.free(call);
            try place.run(call);
            for (0..60) |_| {
                if (try place.holds("w.document.title === 'text'")) break;
                try place.turns(1);
            }
            try place.turns(8);
            const title = try place.ask("w.document.title");
            defer testing.allocator.free(title);
            if (!std.mem.eql(u8, title, "text")) try other.print(testing.allocator, "{s}, then a script's text ({s}): at {s}\n", .{ first.name, place.window, title });
        }
        try testing.expectEqualStrings("", other.items);
    }
}

test "a page that is there and waits for its turn does not come after a script's text that was asked for later" {
    const place = try Place.start(&routes, false);
    defer place.stop();
    // Its turn comes after the tab's own Back. (After another frame's it does not
    // wait: GitHub #1007.)
    try place.browser.navigate(places.origin ++ "/slow-tab.html", .window);
    try place.until("w.document.title === 'slow tab' && w.document.readyState === 'complete'");
    try place.turns(1);
    try place.run("(w.location.href = '/one.html')");
    try place.until("w.document.title === 'one' && w.document.readyState === 'complete'");
    try place.turns(1);
    try place.run("(w.sessionStorage.made = '', w.history.back())");
    try place.untilAsked("/slow-tab.html", 2);
    try place.run("w.frames[0].eval(\"location.href = '/next.html'\")");
    for (0..60) |_| {
        if (place.server.answered("/next.html") > 0) break;
        try place.turns(1);
    }
    try place.turns(4);
    try place.expect("w.sessionStorage.made + 'at ' + w.frames[0].document.title", "at first");
    const call = try std.fmt.allocPrint(testing.allocator, "w.frames[0].eval({f})", .{std.json.fmt(text.script, .{})});
    defer testing.allocator.free(call);
    try place.run(call);
    try place.until("w.frames[0].document.title === 'text'");
    try place.turns(10);
    try place.expect("w.sessionStorage.made + 'at ' + w.frames[0].document.title", "at text");
    place.server.release("/slow-tab.html");
    try place.until("w.document.title === 'slow tab'");
}
