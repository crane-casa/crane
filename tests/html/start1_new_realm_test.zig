//! What a new window's realm costs before any script runs in it (GitHub #1868). A realm is made for every document that a page navigates to, and was
//! half of all that a crawler's small page did: the engine's part comes out of the startup data, and Crane then built every namespace (console with
//! its 22 functions, CSS with its 66, five of the GPU's) and the Document's interface object, asked for or not.
//!
//! - Guarded: a new tab builds one construct, the Window interface object that its named properties object stands behind.
//! - Guarded: its Window has its members, and the constructs of a secure page, from the startup data, and not by a call for each of them.
//! - Guarded: what a script finds on its global is what WebIDL says of an interface object and a namespace object, and of HTMLDocument, in a page's
//!   window as in a frame's.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    return error.CounterMissing;
}

/// A tab's window is made for the engine where something asks for it (start2_waiting_realm_test.zig).
fn askForItsWindow(browser: *Browser, tab: Browser.TabId) !void {
    try testing.expect(browser.tabRealm(tab).?.engineContext() != null);
}

test "a new tab builds no construct that nothing asked for" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    // The agent's first realm makes templates that every later one finds.
    for (0..3) |_| {
        const before = try counter("constructs_made");
        try askForItsWindow(browser, try browser.createTab(.{}));
        try testing.expectEqual(1, try counter("constructs_made") - before);
    }
}

test "a new tab's window has its members from the startup data" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    // Half a dozen of its operations have the host's steps, console stands over the engine's own, and a few are its document's.
    const most = 12;
    for (0..3) |_| {
        const before = try counter("members_defined");
        try askForItsWindow(browser, try browser.createTab(.{}));
        try testing.expectEqual(0, @max(0, try counter("members_defined") - before - most));
    }
    // A secure page has some two hundred constructs more.
    for (0..3) |_| {
        const before = try counter("members_defined");
        try browser.current_context.?.loadHTML("<!doctype html><p>text", .{ .base_url = "https://example.test/" });
        try testing.expectEqual(0, @max(0, try counter("members_defined") - before - most));
    }
    const said = try browser.current_context.?.evaluateScriptToString("isSecureContext && 'cookieStore' in window && typeof caches.open === 'function' && typeof Clipboard === 'function'", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true", said);
}

test "the constructs that a script reads are what they were" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const said = try browser.current_context.?.evaluateScriptToString(
        \\(() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\  const wrong = [];
        \\  for (const [where, global] of [['the page', globalThis], ['its frame', frame]]) {
        \\    for (const name of ['console', 'CSS', 'HTMLDocument', 'Document', 'WebAssembly']) {
        \\      const d = Object.getOwnPropertyDescriptor(global, name);
        \\      if (!d || !('value' in d) || !d.writable || d.enumerable || !d.configurable) wrong.push(`${where}: ${name} ${JSON.stringify(d)}`);
        \\    }
        \\    if (global.HTMLDocument !== global.Document) wrong.push(`${where}: HTMLDocument is not Document`);
        \\    if (Object.prototype.toString.call(global.console) !== '[object console]') wrong.push(`${where}: console is ${Object.prototype.toString.call(global.console)}`);
        \\    if (Object.getPrototypeOf(Object.getPrototypeOf(global.console)) !== global.Object.prototype) wrong.push(`${where}: console's prototype`);
        \\    if (Object.getPrototypeOf(global.CSS) !== global.Object.prototype) wrong.push(`${where}: CSS's prototype`);
        \\    if (global.CSS.supports('color', 'red') !== true || global.CSS.escape('1') !== '\\31 ') wrong.push(`${where}: CSS does not work`);
        \\    if (global.console !== global.console || global.CSS !== global.CSS) wrong.push(`${where}: another object at each read`);
        \\    if (Object.getOwnPropertyNames(global).filter((name) => name === 'console' || name === 'CSS').length !== 2) wrong.push(`${where}: not among the names`);
        \\  }
        \\  if (frame.console === console || frame.CSS === CSS) wrong.push('the frame has the page\'s');
        \\  console = 5; if (console !== 5) wrong.push('console cannot be written');
        \\  delete globalThis.CSS; if ('CSS' in globalThis) wrong.push('CSS cannot be deleted');
        \\  return wrong.join('; ');
        \\})()
    , testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}
