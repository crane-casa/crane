//! Lane node650 (GitHub #945): `engine.keptInterface`, what a host asks of a platform object that has no instance: DevTools' subtype of
//! a class list (tests/devtools/tpf_remote_objects_test.zig) and WebDriver's list of it (tests/webdriver/wd2_frames_script_test.zig).

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");
const kept_page = @import("node650_kept_page.zig");

const Page = kept_page.Page;

/// `engine.keptInterface` of `source`, evaluated in the page: asked in the page's realm and in `other`.
fn expectInterface(page: Page, other: runtime.Context, source: []const u8, expected: ?[]const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const held = try page.browser.evaluateScript(source);
    defer held.release();
    for ([_]runtime.Context{ try page.realm(), other }) |asked| {
        const name = engine.keptInterface(asked, held.borrow());
        if (expected) |wanted| try testing.expectEqualStrings(wanted, name orelse "none") else try testing.expectEqual(@as(?[]const u8, null), name);
    }
}

fn itsBrandSaysWhatItIs() !void {
    const page = try Page.open(kept_page.markup);
    defer page.close();
    try page.run("globalThis.w = document.body.appendChild(document.createElement('iframe')).contentWindow; globalThis.b = w.document.body; b.className = 'x';");
    const theirs = theirs: {
        const held = try page.browser.evaluateScript("b");
        defer held.release();
        break :theirs (engine.convertToPlatformObject(try page.realm(), held.borrow()) orelse return error.NoElement).ctx;
    };
    try testing.expect(theirs != try page.realm());
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "p.classList", "DOMTokenList" },
        .{ "p.attributes", "NamedNodeMap" },
        .{ "p.dataset", "DOMStringMap" },
        .{ "p.style", "CSSStyleProperties" },
        .{ "p.part", "DOMTokenList" },
        .{ "document.createElement('link').relList", "DOMTokenList" },
        .{ "getComputedStyle(p)", "CSSStyleProperties" },
        // The other realm's, whoever asks.
        .{ "b.classList", "DOMTokenList" },
        .{ "b.dataset", "DOMStringMap" },
        // Its own prototype taken away, it is what it was.
        .{ "Object.setPrototypeOf(g.classList, null)", "DOMTokenList" },
        // What only looks like one, in either realm.
        .{ "new Proxy(p.classList, {})", null },
        .{ "new Proxy(b.classList, {})", null },
        .{ "Object.create(DOMTokenList.prototype)", null },
        .{ "Object.setPrototypeOf({ length: 1, 0: 'x' }, w.DOMTokenList.prototype)", null },
        .{ "Object.create(p.classList)", null },
        .{ "Object.setPrototypeOf([], NamedNodeMap.prototype)", null },
        .{ "DOMTokenList.prototype", null },
        // Those with an instance, and what is no object.
        .{ "document.createElement('iframe').sandbox", null },
        .{ "p", null },
        .{ "window", null },
        .{ "w", null },
        .{ "'DOMTokenList'", null },
        .{ "null", null },
        .{ "undefined", null },
        .{ "1", null },
        .{ "() => p.classList", null },
    }) |row| try expectInterface(page, theirs, row[0], row[1]);
}

test "node650 kept: the engine names the interface of an object with no instance, by its own brand and in every realm" {
    try helpers.onFreshThread(itsBrandSaysWhatItIs);
}
