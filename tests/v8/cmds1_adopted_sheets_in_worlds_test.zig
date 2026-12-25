//! `adoptedStyleSheets` in isolated worlds (GitHub #1299). An observable array is one list and an object for each world that reads
//! it (WebIDL 3.10; Blink's ObservableArrayExoticObject::Wrap, a Proxy per world over one backing list): it was the page's object, which
//! no other world may have, and so null there. Playwright's own scripts run in a world of their own and draw with sheets that they
//! adopt: a highlighted locator, the masks of a screenshot.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const markup = "document.body.innerHTML = '<p id=t>text</p><div id=host></div>'; host.attachShadow({ mode: 'open' }).innerHTML = '<b id=b>bold</b>'; 'ok'";
/// The sheets that a document or a shadow root has, by what their rules set, and what kind of a thing the list is there.
const say =
    \\globalThis.color = (e) => getComputedStyle(e).color;
    \\globalThis.sheet = (text) => { const s = new CSSStyleSheet(); s.replaceSync(text); return s; };
    \\globalThis.names = (o) => { const a = o.adoptedStyleSheets; return [Array.isArray(a), a instanceof Array, a === o.adoptedStyleSheets, [...a].every(s => s instanceof CSSStyleSheet), [...a].map(s => s.cssRules[0].selectorText)].join(' '); };
    \\'ok'
;

/// Out of the script that dropped a reference, and of its job's WeakRefs.
fn collect(realm: runtime.Context) !void {
    try fixture.ok(realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    while (ffi.v8_Platform_PumpMessageLoop(ffi.v8_Isolate_GetCurrent().?)) {}
}

test "a sheet that one world adopts is in the page's list and in its style, and one of the page's in the world's" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, markup);
    const world = try page.world(1);
    const other = try page.world(2);
    for ([_]runtime.Context{ page.realm, world, other }) |realm| try fixture.ok(realm, say);
    for ([_][]const u8{ "document", "document.getElementById('host').shadowRoot" }, [_][]const u8{ "document.getElementById('t')", "document.getElementById('host').shadowRoot.firstChild" }, [_][]const u8{ "#t", "#b" }) |owner, element, name| {
        errdefer std.debug.print("{s}\n", .{owner});
        var text: [4][400]u8 = undefined;
        const names = try std.fmt.bufPrint(&text[0], "names({s})", .{owner});
        const color = try std.fmt.bufPrint(&text[1], "color({s})", .{element});
        // The world is the first that reads it: nothing is there yet.
        try fixture.expect(world, names, "true true true true ");
        try fixture.ok(world, try std.fmt.bufPrint(&text[2], "{s}.adoptedStyleSheets.push(globalThis.mine = sheet('{s} {{ color: rgb(1, 2, 3) }}')); 'ok'", .{ owner, name }));
        var expected: [4][100]u8 = undefined;
        const one = try std.fmt.bufPrint(&expected[0], "true true true true {s}", .{name});
        for ([_]runtime.Context{ page.realm, world, other }) |realm| {
            try fixture.expect(realm, names, one);
            try fixture.expect(realm, color, "rgb(1, 2, 3)");
        }
        // The page sets a list of two, one of them the world's: each world has its own wrapper of each, and the world's is the one that it made.
        try fixture.ok(page.realm, try std.fmt.bufPrint(&text[2], "{s}.adoptedStyleSheets = [...{s}.adoptedStyleSheets, sheet('{s} {{ color: rgb(4, 5, 6) }}')]; 'ok'", .{ owner, owner, name }));
        const two = try std.fmt.bufPrint(&expected[1], "true true true true {s},{s}", .{ name, name });
        for ([_]runtime.Context{ page.realm, world, other }) |realm| {
            try fixture.expect(realm, names, two);
            try fixture.expect(realm, color, "rgb(4, 5, 6)");
        }
        try fixture.expect(world, try std.fmt.bufPrint(&text[2], "String({s}.adoptedStyleSheets[0] === mine)", .{owner}), "true");
        // A world takes one away, sets one in its place, and sets the list whole.
        try fixture.expect(other, try std.fmt.bufPrint(&text[2], "{s}.adoptedStyleSheets.pop().cssRules.length + ' ' + {s}.adoptedStyleSheets.length", .{ owner, owner }), "1 1");
        try fixture.expect(page.realm, color, "rgb(1, 2, 3)");
        try fixture.ok(world, try std.fmt.bufPrint(&text[2], "{s}.adoptedStyleSheets[0] = sheet('{s} {{ color: rgb(7, 8, 9) }}'); 'ok'", .{ owner, name }));
        try fixture.expect(page.realm, color, "rgb(7, 8, 9)");
        try fixture.ok(world, try std.fmt.bufPrint(&text[2], "{s}.adoptedStyleSheets = [mine, mine, sheet('i {{ color: red }}')]; 'ok'", .{owner}));
        const three = try std.fmt.bufPrint(&expected[2], "true true true true {s},{s},i", .{ name, name });
        for ([_]runtime.Context{ page.realm, world, other }) |realm| try fixture.expect(realm, names, three);
        try fixture.ok(other, try std.fmt.bufPrint(&text[2], "{s}.adoptedStyleSheets.length = 0; 'ok'", .{owner}));
        for ([_]runtime.Context{ page.realm, world, other }) |realm| try fixture.expect(realm, names, "true true true true ");
    }
}

test "a list of more sheets than an array has room for is the same in every world, and a set that throws leaves them alike" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    for ([_]runtime.Context{ page.realm, world }) |realm| try fixture.ok(realm, say);
    const count = "globalThis.ids = () => [...document.adoptedStyleSheets].map(s => s.cssRules[0].selectorText).join(''); 'ok'";
    for ([_]runtime.Context{ page.realm, world }) |realm| try fixture.ok(realm, count);
    try fixture.ok(page.realm, "document.adoptedStyleSheets = [...'abcdefgh'].map(n => sheet(n + ' {}')); 'ok'");
    try fixture.expect(world, "ids()", "abcdefgh");
    try fixture.expect(world, "document.adoptedStyleSheets.splice(1, 5, sheet('x {}')).length + ids()", "5axgh");
    try fixture.expect(page.realm, "ids()", "axgh");
    // What is no constructed sheet stops the set, the ones before it kept (CSSOM 6.2.3).
    const refused = "(() => { const style = document.body.appendChild(document.createElement('style')); try { document.adoptedStyleSheets = [sheet('y {}'), style.sheet, sheet('z {}')]; return 'nothing'; } catch (e) { return e.name + (e instanceof DOMException) + ids(); } })()";
    try fixture.expect(world, refused, "NotAllowedErrortruey");
    try fixture.expect(page.realm, "ids()", "y");
    try fixture.expect(world, "try { document.adoptedStyleSheets.push({}); 'nothing' } catch (e) { e.name + (e instanceof TypeError) + ids() }", "TypeErrortruey");
}

test "the arrays of the worlds go with the document, and one that a world lets go is made again with what is there" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    for ([_]runtime.Context{ page.realm, world }) |realm| try fixture.ok(realm, say);
    const isolate = ffi.v8_Isolate_GetCurrent().?;
    const before = v8.observable_array.liveCount(isolate);
    // A shadow root that nobody keeps, whose list both worlds have read.
    try fixture.ok(page.realm, "(() => { const e = document.createElement('div'); e.id = 'gone'; document.body.append(e); e.attachShadow({ mode: 'open' }).adoptedStyleSheets = [sheet('a {}')]; })(); 'ok'");
    try fixture.expect(world, "names(document.getElementById('gone').shadowRoot)", "true true true true a");
    try testing.expectEqual(before + 2, v8.observable_array.liveCount(isolate));
    try fixture.ok(page.realm, "document.getElementById('gone').remove(); 'ok'");
    try collect(page.realm);
    try collect(world);
    try collect(page.realm);
    try testing.expectEqual(before, v8.observable_array.liveCount(isolate));
}
