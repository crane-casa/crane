//! What a client and a page have of a tab's history once it is at its end (GitHub #1890): a hundred steps. The entries that have gone are in no list, and lead
//! nowhere; a page that holds one of its own hears that it has gone. A page that adds a step with everything it shows leaves the way back to the page before it,
//! and to its own beginning.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");

const pages = [_]events.Page{
    .{ "/before", "<!doctype html><title>before</title>", "" },
    .{ "/page", "<!doctype html><title>page</title><script>let gone = ''; const hold = (entry, name) => entry.addEventListener('dispose', () => gone += name); hold(navigation.currentEntry, 'first ');</script>", "" },
};

/// The tab's list, as Page.getNavigationHistory has it.
fn list(fx: *events.Fixture) !struct { entries: []const std.json.Value, current: i64 } {
    const answer = try fx.call("Page.getNavigationHistory", "{}");
    return .{ .entries = cdp.at(answer, "entries").?.array.items, .current = cdp.at(answer, "currentIndex").?.integer };
}

fn goTo(fx: *events.Fixture, entry: std.json.Value) !std.json.Value {
    const params = try std.fmt.allocPrint(fx.arena_state.allocator(), "{{\"entryId\":{d}}}", .{cdp.at(entry, "id").?.integer});
    return fx.rec.at(try fx.rec.awaitResponse(try fx.rec.send("Page.navigateToHistoryEntry", params, fx.session)));
}

test "a tab whose page goes on and on has a hundred entries, and the page before it is still the first" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    _ = try fx.call("Page.enable", "{}");
    try fx.navigate("/before");
    const before = (try list(&fx)).entries[0];
    try fx.navigate("/page");
    try fx.run("history.pushState(0, '', '?0'); hold(navigation.currentEntry, 'second ')");
    const second = (try list(&fx)).entries[2];

    try fx.run("for (let i = 1; i < 150; i++) history.pushState(i, '', '?' + i)");
    const has = try list(&fx);
    try testing.expectEqual(100, has.entries.len);
    try testing.expectEqual(99, has.current);
    try testing.expectEqualDeep(cdp.at(before, "id"), cdp.at(has.entries[0], "id"));
    try testing.expectEqualStrings("/page", fx.path(cdp.stringAt(has.entries[1], "url").?));
    try testing.expectEqualStrings("/page?52", fx.path(cdp.stringAt(has.entries[2], "url").?));
    try testing.expectEqualStrings("/page?149", fx.path(cdp.stringAt(has.entries[99], "url").?));
    try testing.expectEqualStrings("100 of 100, 99; gone: second ; ?52", try fx.evaluate("`${history.length} of ${navigation.entries().length}, ${navigation.currentEntry.index}; gone: ${gone}; ${new URL(navigation.entries()[2].url).search}`"));

    // An entry that has gone leads nowhere any more; the page before is where it was.
    try testing.expectEqualStrings("No entry with passed id", cdp.stringAt(try goTo(&fx, second), "error.message") orelse "no error");
    try testing.expectEqual(null, cdp.at(try goTo(&fx, before), "error"));
    try fx.settle();
    try testing.expectEqualStrings("before, 100", try fx.evaluate("`${document.title}, ${history.length}`"));
}
