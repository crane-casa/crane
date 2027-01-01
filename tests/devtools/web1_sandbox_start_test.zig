//! A sandboxed frame starts no script outside of itself (GitHub #2547; HTML 7.1.5, "sandboxed scripts"). Each way is tried in a frame that may run scripts
//! too, where it does what it says. (upstream: html/browsers/sandboxing/sandbox-disallow-scripts-via-unsandboxed-popup.tentative.html)
const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const sandbox = "allow-same-origin allow-popups allow-popups-to-escape-sandbox allow-top-navigation allow-forms";
const next = "<a class=next target=_blank href='/next'>next</a>";

const Case = struct {
    name: []const u8,
    /// What the frame has. `$` is an address that tells the site that its script ran, and `%` another word for each sandbox: a popup that another
    /// frame has opened is not this one's to navigate. What has the class `go` is clicked.
    markup: []const u8,
    /// Whether it runs where scripts may.
    runs: bool = true,
};
const cases = [_]Case{
    .{ .name = "blank", .markup = "<a class=go target=_blank rel=opener href=\"$\">x</a>" },
    .{ .name = "noopener", .markup = "<a class=go target=_blank rel=noopener href=\"$\">x</a>", .runs = false },
    .{ .name = "top", .markup = "<a class=go target=_top href=\"$\">x</a>" },
    .{ .name = "parent", .markup = "<a class=go target=_parent href=\"$\">x</a>" },
    .{ .name = "name", .markup = "<a class=go target=other% rel=opener href=\"$\">x</a>" },
    .{ .name = "area", .markup = "<map name=m><area class=go target=_top href=\"$\"></map>" },
    .{ .name = "drawing", .markup = "<svg><a class=go target=_top href=\"$\"><text>x</text></a></svg>" },
    .{ .name = "base", .markup = "<base target=_top><a class=go href=\"$\">x</a>" },
    .{ .name = "get", .markup = "<form target=_top action=\"$\"><button class=go>x</button></form>" },
    .{ .name = "post", .markup = "<form target=_blank rel=opener method=post action=\"$\"><button class=go>x</button></form>" },
    .{ .name = "button", .markup = "<form><button class=go formtarget=_top formaction=\"$\">x</button></form>" },
    .{ .name = "refresh", .markup = "<p class=go>x</p><meta http-equiv=refresh content=\"0;url=$\">", .runs = false },
    .{ .name = "nested", .markup = "<iframe srcdoc=\"<a class=go target=_top href=&quot;$&quot;>x</a>\"></iframe>" },
};

const site_pages = [_]events.Page{
    .{
        "/top",
        \\<!doctype html><title>top</title><body><script>
        \\globalThis.ran = (name) => `javascript:void(new Image().src='${location.origin}/ran-${name}')`;
        \\globalThis.add = (what) => new Promise((done) => { const f = Object.assign(document.createElement('iframe'), what, { id: 'f' }); f.onload = () => done(''); document.body.append(f); });
        \\globalThis.show = (name, markup, sandbox) => add({ sandbox, srcdoc: markup.replace('$', ran(name)).replace('%', sandbox.length) });
        \\// In the frame, or in one that is in it.
        \\const find = (d, what) => d.querySelector(what) || [...d.querySelectorAll('iframe')].map((f) => find(f.contentDocument, what)).find((e) => e);
        \\globalThis.click = (what) => void find(f.contentDocument, what).dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
        \\globalThis.place = (what) => { const r = find(f.contentDocument, what).getBoundingClientRect(), o = f.getBoundingClientRect(); return [f.clientLeft + o.x + r.x + r.width / 2, f.clientTop + o.y + r.y + r.height / 2].join(); };
        \\</script>
        ,
        "",
    },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/header", "<!doctype html><a class=go target=_top href=\"javascript:void(new Image().src=location.origin+'/ran-header')\">x</a>" ++ next, "Content-Security-Policy: sandbox " ++ sandbox ++ "\r\n" },
};

/// Nothing ran, and a popup of the frame goes where it is sent.
fn expectNone(fx: *events.Fixture, tab: Tab, name: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{name});
    _ = try tab.says("click('.next')");
    try testing.expect(fx.site.awaitAsked("/next"));
    const asked = try fx.site.takeAsked(testing.allocator);
    defer testing.allocator.free(asked);
    if (std.mem.indexOf(u8, asked, "/ran") == null) return;
    std.debug.print("{s}", .{asked});
    return error.ScriptRan;
}

test "a sandboxed frame starts no script outside of itself, and one that may run scripts does" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &site_pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        for (cases) |case| {
            errdefer std.debug.print("{s}\n", .{case.name});
            const show = try tab.format("show('{s}', {f}, '{s}", .{ case.name, std.json.fmt(try tab.format("{s}{s}", .{ case.markup, next }), .{}), sandbox });
            try tab.go("/top");
            _ = try tab.says(try tab.format("{s}')", .{show}));
            _ = try tab.says("click('.go')");
            try expectNone(&fx, tab, case.name);
            if (!case.runs) continue;
            try tab.go("/top");
            _ = try tab.says(try tab.format("{s} allow-scripts')", .{show}));
            _ = try tab.says("click('.go')");
            try testing.expect(fx.site.awaitAsked(try tab.format("/ran-{s}", .{case.name})));
            testing.allocator.free(try fx.site.takeAsked(testing.allocator));
        }
        // The sandbox of a header, without the attribute.
        try tab.go("/top");
        _ = try tab.says("add({ src: '/header' })");
        _ = try tab.says("click('.go')");
        try expectNone(&fx, tab, "header");
    }
}

test "nor by a click of its user, whichever button and key, and the page around it still does" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &site_pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        for ([_]struct { []const u8, u8 }{ .{ "left", 0 }, .{ "middle", 0 }, .{ "left", 2 }, .{ "left", 4 } }) |press| {
            try tab.go("/top");
            _ = try tab.says(try tab.format("show('pressed', {f}, '{s}')", .{ std.json.fmt(try tab.format("{s}{s}", .{ cases[0].markup, next }), .{}), sandbox }));
            const place = try tab.says("place('.go')");
            const comma = std.mem.indexOfScalar(u8, place, ',').?;
            const x, const y = .{ try std.fmt.parseFloat(f64, place[0..comma]), try std.fmt.parseFloat(f64, place[comma + 1 ..]) };
            for ([_][]const u8{ "mousePressed", "mouseReleased" }) |event| _ = try tab.ok("Input.dispatchMouseEvent", .{ .type = event, .x = x, .y = y, .button = press[0], .clickCount = 1, .modifiers = press[1] });
            try expectNone(&fx, tab, press[0]);
        }
        // The frame's own sandbox counts for what the page sends into it, by its Location or by its name.
        for ([_][]const u8{ "frames[0].location = ran('into'), ''", "window.open(ran('into'), 'inner'), ''" }) |into| {
            try tab.go("/top");
            _ = try tab.says(try tab.format("add({{ name: 'inner', sandbox: '{s}', srcdoc: {f} }})", .{ sandbox, std.json.fmt(next, .{}) }));
            _ = try tab.says(into);
            try expectNone(&fx, tab, into);
        }
        // What the page itself asks for runs as before: in itself, in the frame's place and in a popup.
        for ([_][2][]const u8{ .{ "own", "location.href = ran('own'), ''" }, .{ "popup", "window.open(ran('popup')), ''" }, .{ "link", "(() => { const a = document.body.appendChild(document.createElement('a')); a.href = ran('link'); a.click(); return ''; })()" } }) |own| {
            _ = try tab.says(own[1]);
            try testing.expect(fx.site.awaitAsked(try tab.format("/ran-{s}", .{own[0]})));
        }
    }
}
