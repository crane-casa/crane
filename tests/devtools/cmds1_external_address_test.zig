//! A navigation to an address that is for another program - `mailto:`, `tel:`, a scheme that nobody knows - leaves the page where it is
//! (GitHub #1926): HTML hands the address off to external software, and no document is made. Crane starts no program: whoever listens to
//! the page's console reads so. It replaced the page by an empty error page of that address, with what was typed into it.
//!
//! Chrome 160, Firefox 162 and WebKit 27.2 answer the same in each case here (evidence/hunt/mailto2.mjs), but for the navigation API's
//! promises, which Chrome leaves pending.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{
        "/page",
        \\<!doctype html><title>page</title><input id=typed>
        \\<a id=mail href="mailto:a@b.c">write to us</a> <a id=call href="tel:+123">call us</a> <a id=other href="x:y">?</a> <a id=there href="/there">by way of a server</a>
        \\<form id=form action="mailto:a@b.c"><input name=q value=1></form>
        \\<script>const after = ms => new Promise(r => setTimeout(r, ms));</script>
        ,
        "",
    },
    .{ "/framing", "<!doctype html><title>framing</title><script>log = []; onload = () => log.push('window')</script><iframe id=f src='mailto:a@b.c' onload=\"log.push('frame')\"></iframe>", "" },
    .{ "/framed", "<!doctype html><title>framed</title><script>log = []</script><iframe id=f src=/plain onload=\"log.push('frame')\"></iframe>", "" },
    .{ "/plain", "<!doctype html><title>plain</title>", "" },
    .{ "/there", "", "Location: mailto:a@b.c\r\n" },
};

test "a link, a form, a script and a redirect to an address of another program leave the page as it is" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok("Log.enable", .{});
    try page.run("typed.value = 'a long letter'; var entries = history.length");
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "mail.click()", "mailto:a@b.c" },
        .{ "call.click()", "tel:+123" },
        .{ "other.click()", "x:y" },
        .{ "there.click()", "mailto:a@b.c" },
        // A form's way to such an address ends before a navigation begins (HTMLFormElement.zig).
        .{ "form.submit()", null },
        .{ "location.href = 'mailto:a@b.c'", "mailto:a@b.c" },
        .{ "location.replace('sms:1')", "sms:1" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const from = fx.rec.log.items.len;
        try page.run(case[0]);
        // The page's console says so once the navigation is over with.
        if (case[1]) |url| {
            const said = fx.rec.at(try page.hears("Log.entryAdded", from, &.{}));
            try testing.expectEqualStrings(try page.format("Failed to launch '{s}' because the scheme does not have a registered handler.", .{url}), cdp.stringAt(said, "params.entry.text").?);
        }
        try fx.settle();
        try page.expect("/page a long letter 0", "location.pathname + ' ' + typed.value + ' ' + (history.length - entries)");
        try testing.expectEqual(null, fx.rec.eventIndex("Page.frameNavigated", page.session, from, &.{}));
    }
    // The page that a client takes there stays too.
    for ([_][]const u8{ "mailto:a@b.c", "x:y" }) |url| {
        const answer = try page.ok("Page.navigate", .{ .url = url });
        try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(answer, "errorText") orelse "none");
        try page.expect("/page a long letter 0", "location.pathname + ' ' + typed.value + ' ' + (history.length - entries)");
    }
    try page.expect("AbortError AbortError", "(async () => { const r = navigation.navigate('mailto:a@b.c'), name = p => p.then(() => 'fulfilled', e => e.name); return await name(r.committed) + ' ' + await name(r.finished) })()");
}

test "a frame of such an address has its first document, or keeps the one that it has" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/framing");
    try fx.settle();
    // The page is loaded, and the frame has loaded nothing.
    try page.expect("window about:blank complete", "[log, f.contentWindow.location.href, document.readyState].join(' ')");
    try page.go("/framed");
    try fx.settle();
    try page.run("f.contentWindow.here = 1; f.src = 'mailto:a@b.c'");
    try fx.settle();
    try page.expect("frame /plain 1", "[log, f.contentWindow.location.pathname, f.contentWindow.here].join(' ')");
}
