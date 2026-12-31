//! In quirks mode a table that no rule gives a color has that of the body, whatever is between the two (Quirks Mode 3.12, "The tables inherit color from body quirk"; GitHub #2107): old pages have
//! `<font color=red><table>`, whose letters are the body's.
//!
//! A table follows its body here at once, as the standard has it, which computes the color from the body's. In Chrome 159 and Firefox 161 it keeps the color that it had until something else has it
//! styled again; asked by itself each time they have the same ones. (web-platform-tests quirks/tables-inherit-color-from-body-quirk-* asks for no change after the first look, and all three pass.)
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(doctype: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    var buffer: [256]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "document.open(); document.write(`{s}<style></style><body text=green><div id=d style='color: red'><table id=t><tr><td id=c>x</table></div>`); document.close();", .{doctype}));
    const answer = try page.evaluate(
        \\(() => { try {
        \\const out = [document.compatMode], say = (name) => { const of = (e) => getComputedStyle(e).color; out.push(`${name}: ${of(t)}, ${of(c)}`); };
        \\const body = document.body, d = document.getElementById('d'), t = document.getElementById('t'), c = document.getElementById('c'), sheet = document.querySelector('style').sheet;
        \\say('as it is'); body.text = 'blue'; say('another text'); body.removeAttribute('text'); say('none'); body.style.color = 'oklch(0.7 0.1 200)'; say('in another space');
        \\sheet.insertRule('.k { color: lime !important }'); body.className = 'k'; say('by a class'); body.className = ''; say('and back');
        \\body.style.color = 'purple'; t.style.color = 'inherit'; say('inherit'); t.style.color = 'yellow'; say('its own'); t.style.color = ''; say('and not');
        \\body.after(d); say('behind the body'); body.style.color = 'teal'; say('and that is another'); body.style.color = 'currentcolor'; document.documentElement.style.color = 'navy'; say('of the root');
        \\const other = t.cloneNode(true); other.id = 'o'; d.append(other); out.push('a clone: ' + getComputedStyle(other).color);
        \\const inner = document.createElement('table'); c.style.color = 'gold'; c.append(inner); out.push('a table in a cell: ' + getComputedStyle(inner).color);
        \\body.remove(); say('no body'); document.documentElement.append(body); say('it is back');
        \\return out.join('\n'); } catch (e) { return String(e && e.stack || e); } })()
    );
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn inQuirks() !void {
    try answers("",
        \\BackCompat
        \\as it is: rgb(0, 128, 0), rgb(0, 128, 0)
        \\another text: rgb(0, 0, 255), rgb(0, 0, 255)
        \\none: rgb(0, 0, 0), rgb(0, 0, 0)
        \\in another space: oklch(0.7 0.1 200), oklch(0.7 0.1 200)
        \\by a class: rgb(0, 255, 0), rgb(0, 255, 0)
        \\and back: oklch(0.7 0.1 200), oklch(0.7 0.1 200)
        \\inherit: rgb(255, 0, 0), rgb(255, 0, 0)
        \\its own: rgb(255, 255, 0), rgb(255, 255, 0)
        \\and not: rgb(128, 0, 128), rgb(128, 0, 128)
        \\behind the body: rgb(128, 0, 128), rgb(128, 0, 128)
        \\and that is another: rgb(0, 128, 128), rgb(0, 128, 128)
        \\of the root: rgb(0, 0, 128), rgb(0, 0, 128)
        \\a clone: rgb(0, 0, 128)
        \\a table in a cell: rgb(0, 0, 128)
        \\no body: rgb(0, 0, 0), rgb(255, 215, 0)
        \\it is back: rgb(0, 0, 128), rgb(255, 215, 0)
    );
}

test "in quirks mode a table has the color of the body" {
    try helpers.onFreshThread(inQuirks);
}

fn inStandards() !void {
    try answers("<!doctype html>",
        \\CSS1Compat
        \\as it is: rgb(255, 0, 0), rgb(255, 0, 0)
        \\another text: rgb(255, 0, 0), rgb(255, 0, 0)
        \\none: rgb(255, 0, 0), rgb(255, 0, 0)
        \\in another space: rgb(255, 0, 0), rgb(255, 0, 0)
        \\by a class: rgb(255, 0, 0), rgb(255, 0, 0)
        \\and back: rgb(255, 0, 0), rgb(255, 0, 0)
        \\inherit: rgb(255, 0, 0), rgb(255, 0, 0)
        \\its own: rgb(255, 255, 0), rgb(255, 255, 0)
        \\and not: rgb(255, 0, 0), rgb(255, 0, 0)
        \\behind the body: rgb(255, 0, 0), rgb(255, 0, 0)
        \\and that is another: rgb(255, 0, 0), rgb(255, 0, 0)
        \\of the root: rgb(255, 0, 0), rgb(255, 0, 0)
        \\a clone: rgb(255, 0, 0)
        \\a table in a cell: rgb(255, 215, 0)
        \\no body: rgb(255, 0, 0), rgb(255, 215, 0)
        \\it is back: rgb(255, 0, 0), rgb(255, 215, 0)
    );
}

test "in standards mode a table inherits its color as every element" {
    try helpers.onFreshThread(inStandards);
}
