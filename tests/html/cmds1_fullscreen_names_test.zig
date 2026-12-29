//! The names that Chrome and Safari have for full screen beside the standard's: a player from before the standard, and one that asks for the
//! names in its own order, finds no other (GitHub #2173). Each does what the standard's name does, with no promise, and an event has the name
//! that somebody listens to. Asked of Chrome 160 on Linux; Safari's are in Document+Fullscreen.idl and Element+Fullscreen.idl of WebKit.
//! Firefox has none of them.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const html = @import("html");

fn activate(page: helpers.Page) void {
    html.user_activation.notifyActivation(page.browser.current_context.?.document_instance.?);
}

fn expectValue(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const value = try page.evaluate(source);
    defer testing.allocator.free(value);
    testing.expectEqualStrings(expected, value) catch |err| {
        std.debug.print("{s}\n", .{source});
        return err;
    };
}

/// Turns the page's loop until `source` says `expected`.
fn expectLater(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        _ = try page.browser.runEventLoopBlocking(5);
        const value = try page.evaluate(source);
        defer testing.allocator.free(value);
        if (std.mem.eql(u8, value, expected)) return;
    }
    try expectValue(page, source, expected);
}

/// A page with a box, that writes down what it hears by `names`, and each promise that nobody took care of.
fn open(names: []const u8) !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run("globalThis.heard = []; globalThis.box = document.body.appendChild(document.createElement('div')); addEventListener('unhandledrejection', e => { e.preventDefault(); heard.push('unhandled') });");
    const listen = try std.fmt.allocPrint(testing.allocator, "for (const name of '{s}'.split(' ')) document.addEventListener(name, e => heard.push(e.type + ' ' + (e.target === box) + ' ' + e.isTrusted + ' ' + e.bubbles));", .{names});
    defer testing.allocator.free(listen);
    try page.run(listen);
    return page;
}

fn members() !void {
    const page = try open("fullscreenchange");
    defer page.close();
    // As Chrome 160 has them: on the document and on every element, and on no shadow root.
    try expectValue(page, "Object.getOwnPropertyNames(Document.prototype).filter(n => /webkit.*full/i.test(n)).sort().join()", "onwebkitfullscreenchange,onwebkitfullscreenerror,webkitCancelFullScreen,webkitCurrentFullScreenElement,webkitExitFullscreen,webkitFullscreenElement,webkitFullscreenEnabled,webkitIsFullScreen");
    try expectValue(page, "Object.getOwnPropertyNames(Element.prototype).filter(n => /webkit.*full/i.test(n)).sort().join()", "onwebkitfullscreenchange,onwebkitfullscreenerror,webkitRequestFullScreen,webkitRequestFullscreen");
    try expectValue(page, "Object.getOwnPropertyNames(ShadowRoot.prototype).filter(n => /webkit.*full/i.test(n)).join()", "");
    try expectValue(page, "[document.webkitIsFullScreen, document.webkitFullscreenEnabled, document.webkitFullscreenElement, document.webkitCurrentFullScreenElement].join('|')", "false|true||");
    try expectValue(page, "document.webkitFullscreenElement === null && document.webkitCurrentFullScreenElement === null", "true");
    try expectValue(page, "document.querySelector(':-webkit-full-screen, :fullscreen')", "null");

    inline for (.{ .{ "webkitRequestFullscreen", "webkitExitFullscreen" }, .{ "webkitRequestFullScreen", "webkitCancelFullScreen" } }) |pair| {
        try page.run("heard = []");
        activate(page);
        try expectValue(page, "typeof box." ++ pair[0] ++ "()", "undefined");
        try expectLater(page, "heard.join()", "fullscreenchange true true true");
        try expectValue(page, "[document.webkitFullscreenElement, document.webkitCurrentFullScreenElement, document.fullscreenElement].every(e => e === box) && document.webkitIsFullScreen", "true");
        try expectValue(page, "document.querySelector(':-webkit-full-screen') === box", "true");
        try expectValue(page, "typeof document." ++ pair[1] ++ "()", "undefined");
        try expectLater(page, "heard.length", "2");
        try expectValue(page, "document.webkitFullscreenElement === null && !document.webkitIsFullScreen", "true");
    }
    // A player that asks for the names in an order of its own (Twitch's: the first one is misspelt, the last ones are other browsers').
    activate(page);
    try page.run("heard = []; box.requestFullscreen()");
    try expectLater(page, "heard.length", "1");
    try page.run("(document.exitFullScreen || document.webkitExitFullscreen || document.mozCancelFullScreen || document.msExitFullscreen || function () { console.error('Exitscreen API is not available') }).call(document)");
    try expectLater(page, "heard.length", "2");
    try expectValue(page, "document.fullscreenElement", "null");
}

test "an element goes into full screen and out by the names that Chrome and Safari have beside the standard's" {
    try helpers.onFreshThread(members);
}

fn refused() !void {
    // Nobody pressed anything: there is no promise to hear it by, and none that is left without anybody.
    const page = try open("webkitfullscreenerror");
    defer page.close();
    try page.run("box.webkitRequestFullscreen(); document.webkitExitFullscreen(); document.createElement('p').webkitRequestFullScreen();");
    try expectLater(page, "heard.length", "2");
    try expectValue(page, "heard.join()", "webkitfullscreenerror true true true,webkitfullscreenerror false true true");
    try expectValue(page, "document.webkitFullscreenElement", "null");
}

test "who is refused full screen hears of it by the event alone" {
    try helpers.onFreshThread(refused);
}

/// Who hears what of one entry into full screen, by `request`.
fn hears(names: []const u8, comptime request: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s} after {s}\n", .{ names, request });
    const page = try open(names);
    defer page.close();
    try page.run("globalThis.last = false; addEventListener('fullscreenchange', () => { last = true });");
    activate(page);
    try page.run("box." ++ request ++ "()");
    try expectLater(page, "last", "true");
    try expectValue(page, "heard.join()", expected);
}

fn events() !void {
    // Both names, one event: a page that turns something with each would turn it back with the second. (Chrome 160 fires the one of the name that
    // asked, so whoever asks by one name and listens to the other hears nothing; Safari both, but where one place listens to both.)
    try hears("fullscreenchange webkitfullscreenchange", "requestFullscreen", "fullscreenchange true true true");
    try hears("webkitfullscreenchange fullscreenchange", "webkitRequestFullscreen", "fullscreenchange true true true");
    try hears("webkitfullscreenchange", "requestFullscreen", "webkitfullscreenchange true true true");
    try hears("webkitfullscreenchange", "webkitRequestFullscreen", "webkitfullscreenchange true true true");
    try hears("fullscreenchange", "webkitRequestFullscreen", "fullscreenchange true true true");
    // Another place has listeners of its own.
    const page = try open("fullscreenchange");
    defer page.close();
    try page.run("box.onwebkitfullscreenchange = e => heard.push('box ' + e.type)");
    activate(page);
    try page.run("box.webkitRequestFullscreen()");
    try expectLater(page, "heard.join()", "box webkitfullscreenchange,fullscreenchange true true true");
}

test "a change of full screen is told once, by the standard's name or by the other one where nobody listens to that" {
    try helpers.onFreshThread(events);
}

fn inOtherPlaces() !void {
    const page = try open("fullscreenchange");
    defer page.close();
    // Inside of a shadow tree the document sees the host, as by the standard's name.
    try page.run("globalThis.root = box.attachShadow({ mode: 'open' }); root.append(document.createElement('p'));");
    activate(page);
    try page.run("root.firstChild.webkitRequestFullscreen()");
    try expectLater(page, "heard.length", "1");
    try expectValue(page, "document.webkitFullscreenElement === box && document.fullscreenElement === box && root.fullscreenElement === root.firstChild && box.matches(':-webkit-full-screen')", "true");
    // A frame that was not given leave.
    try page.run("globalThis.frame = document.createElement('iframe'); frame.allow = \"fullscreen 'none'\"; document.body.append(frame);");
    try expectValue(page, "frame.contentDocument.webkitFullscreenEnabled === frame.contentDocument.fullscreenEnabled && !frame.contentDocument.webkitFullscreenEnabled", "true");
}

test "in a shadow tree and in a frame without leave the names answer what the standard's do" {
    try helpers.onFreshThread(inOtherPlaces);
}
