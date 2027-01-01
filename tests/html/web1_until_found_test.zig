//! HTML 6.1 "ancestor revealing algorithm": what hides the target of a link, `hidden=until-found` or a closed `details`, is taken away, the innermost first, and each part that was
//! hidden so hears `beforematch` before it is seen (GitHub #2476).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn expectSays(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

fn open(markup: []const u8) !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    var buffer: [1024]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "document.body.innerHTML = `{s}`; globalThis.log = []; document.addEventListener('beforematch', (e) => log.push(e.target.id + (e.target.hidden === 'until-found' ? ' hidden' : ' seen') + (e.isTrusted && !e.cancelable ? '' : ' wrong')));", .{markup}));
    return page;
}

fn revealed() !void {
    const page = try open("<details id=d><div id=outer hidden=until-found><div id=inner hidden=until-found><p id=target>x</p></div></div></details><p id=other hidden=until-found>y</p>");
    defer page.close();
    try page.run("location.hash = '#target';");
    try expectSays(page, "inner hidden, outer hidden", "log.splice(0).join(', ')");
    try expectSays(page, "false false true true", "[inner.hasAttribute('hidden'), outer.hasAttribute('hidden'), d.open, other.hasAttribute('hidden')].join(' ')");
    // The target itself may be hidden so; and `hidden` alone is for good.
    try page.run("location.hash = '#other'; outer.hidden = true; location.hash = '#inner';");
    try expectSays(page, "other hidden, true", "log.concat(outer.hidden).join(', ')");
}

test "a link to something in hidden=until-found shows it (GitHub #2476)" {
    try helpers.onFreshThread(revealed);
}

fn stopped() !void {
    // What a listener does ends it where the next part is no longer what it was.
    const page = try open("<div id=outer hidden=until-found><div id=inner hidden=until-found><p id=target>x</p></div></div>");
    defer page.close();
    try page.run("inner.onbeforematch = () => { inner.hidden = true; }; location.hash = '#target';");
    try expectSays(page, "inner seen true until-found", "[...log.splice(0), inner.hidden, outer.hidden].join(' ')");
    try page.run("inner.hidden = 'until-found'; globalThis.kept = inner; inner.onbeforematch = () => { kept.remove(); }; location.hash = ''; location.hash = '#target';");
    try expectSays(page, "1 true until-found", "[log.length, kept.hasAttribute('hidden'), outer.hidden].join(' ')");
    // They are noted before anyone hears of it: one that is moved into another part stays in that, which is not shown.
    try page.run("document.body.innerHTML = '<div id=one hidden=until-found><p id=target>x</p></div><div id=two hidden=until-found></div>'; one.onbeforematch = () => two.append(one); location.hash = ''; location.hash = '#target';");
    try expectSays(page, "false true", "[one.hasAttribute('hidden'), two.hasAttribute('hidden')].join(' ')");
}

test "a listener of beforematch may end the showing of what is hidden (GitHub #2476)" {
    try helpers.onFreshThread(stopped);
}
