//! A Browser that ends with a microtask of its own still queued leaves
//! nothing of it behind (GitHub #702): the update of an SVG image and of an
//! img, queued by markup a native step parsed, with no script after it whose
//! end would run the queue. The microtask's context - and a queued URL - was
//! alive at the Browser's end. That a queued microtask is told, once, that it
//! will not run: src/browser/event_loop.zig's and the worker loop's tests.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const loop_settle = @import("loop_settle.zig");

/// A test directory is one process: a Browser on a thread of its own.
fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = body();
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&result});
    thread.join();
    try result;
}

const Way = enum {
    /// DOMParser's parse, called from native code: a document no window shows.
    parsed_document,
    /// The innerHTML setter, called from native code, on an element of the page.
    inner_html,
    /// The same, and the page is navigated away before the Browser ends.
    inner_html_then_navigated,
};

/// The heap blocks the Browser's end finds, when `markup` came into its page
/// `way` and no microtask checkpoint followed.
fn blocksLeft(markup: []const u8, way: Way) !usize {
    var left: usize = std.math.maxInt(usize);
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    var alive = true;
    defer if (alive) browser.deinit();
    browser.scope.heap_leak_count_out = &left;
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = "http://evt657b.test/" });
    try loop_settle.settle(browser);
    const realm = browser.getRealm() orelse return error.NoRealm;
    {
        const global = try browser.evaluateScript("globalThis");
        defer global.release();
        const target_value = try browser.evaluateScript("globalThis.target = document.body.appendChild(document.createElement('div'))");
        defer target_value.release();
        const target = engine.convertToPlatformObject(realm, target_value.borrow()) orelse return error.NotAPlatformObject;
        // From here no script runs.
        switch (way) {
            .parsed_document => {
                const document = try html.dom_parser.parseHTML(realm.allocator, realm, markup, .{});
                // Script owns it, as DOMParser's caller does.
                try engine.setProperty(realm, global.borrow(), "parsed", .{ .instance = document });
            },
            .inner_html, .inner_html_then_navigated => try interfaces.Element.set_innerHTML(target, .{ .domstring = runtime.DOMString.initInterned(markup) }),
        }
    }
    if (way == .inner_html_then_navigated) try browser.navigate("about:blank", .window);
    alive = false;
    browser.deinit();
    return left;
}

fn expectNothingLeft(comptime cases: []const struct { []const u8, Way }) !void {
    for (cases) |case| {
        const left = try blocksLeft(case[0], case[1]);
        testing.expectEqual(@as(usize, 0), left) catch |err| {
            std.debug.print("{s} ({t}): {d} blocks left\n", .{ case[0], case[1], left });
            return err;
        };
    }
}

fn svgImage() !void {
    try expectNothingLeft(&.{
        .{ "<svg><image>", .parsed_document },
        .{ "<svg><image href=x>", .parsed_document },
        .{ "<svg><image href=x>", .inner_html },
        .{ "<svg><image href=x>", .inner_html_then_navigated },
    });
}

test "a Browser that ends with an SVG image's update still queued leaves nothing of it" {
    try onFreshThread(svgImage);
}

fn image() !void {
    try expectNothingLeft(&.{
        .{ "<img src=x>", .inner_html },
        .{ "<img src=x><img srcset='y 2x'><img>", .inner_html },
        .{ "<img src=x>", .inner_html_then_navigated },
    });
}

test "a Browser that ends with an img's update still queued leaves nothing of it" {
    try onFreshThread(image);
}
