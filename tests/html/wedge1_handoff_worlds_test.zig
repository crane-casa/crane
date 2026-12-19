//! A platform object native code hands to script is handed to each world's
//! listener as THAT world's wrapper, while the call roots keep what the
//! dispatch handed out (GitHub #604, lane wedge1, [ruling wedge1-13]).
//!
//! The call roots pass a later call the Global they keep of an object an
//! earlier hand-off kept (CallRoots.handedOff) - the relevant realm's wrapper.
//! With an isolated world active, a world's listener must get the world's own
//! wrapper of the event and of its target instead (protocol_worlds: each world
//! has a wrapper of its own), so the reuse is skipped there. Listeners of the
//! page and of a world interleave on one target, and each marks the event and
//! reads the marks: a page listener sees only the page's marks, a world's
//! only the world's - the page's wrapper handed to a world listener would
//! show the page's mark there, and the world's expando on its node wrapper
//! would be missing.
//!
//! Each test runs on a thread of its own: it starts a Browser, and tests/html
//! is one process.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const browser_mod = @import("browser");
const probe = @import("refcount_probe.zig");
const Page = probe.Page;

const isolated_worlds = browser_mod.isolated_worlds;

/// The navigable the test's world is made for (isolated_worlds keys a world
/// by navigable and name; one page here).
const navigable: u64 = 1;

const Reports = struct {
    count: usize = 0,
    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }
};

/// A page with an isolated world made for it, as a CDP client makes one.
const WorldPage = struct {
    page: Page,
    world: runtime.Context,

    fn open() !WorldPage {
        var page = try Page.open("");
        errdefer page.close();
        const main_realm = (page.browser.current_context orelse return error.NoPage).realm orelse return error.NoRealm;
        const world = try isolated_worlds.createIsolatedWorld(main_realm, navigable, "__wedge1_utility_world__", false);
        try page.settle();
        return .{ .page = page, .world = world };
    }

    fn close(self: WorldPage) void {
        self.page.close();
    }

    /// Run `source` in the world; nothing it throws is reported.
    fn inWorld(self: WorldPage, source: []const u8) !void {
        var reports: Reports = .{};
        const got = try engine.evaluateClassicScriptToString(self.world, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = Reports.report, .host = &reports });
        testing.allocator.free(got);
        if (reports.count != 0) {
            std.debug.print("world script reported: {s}\n", .{source});
            return error.WorldScriptThrew;
        }
    }

    fn expectInWorld(self: WorldPage, source: []const u8, expected: []const u8) !void {
        var reports: Reports = .{};
        const got = try engine.evaluateClassicScriptToString(self.world, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = Reports.report, .host = &reports });
        defer testing.allocator.free(got);
        try testing.expectEqual(@as(usize, 0), reports.count);
        testing.expectEqualStrings(expected, got) catch |err| {
            std.debug.print("world script: {s}\n", .{source});
            return err;
        };
    }
};

/// Who dispatches: the page's script, or the world's.
const Dispatcher = enum { page, world };

/// The page's and the world's listeners, interleaved on one button - page,
/// world, page, world - and a click dispatched natively (HTMLElement.click):
/// each listener gets its own world's wrapper of the event and of its
/// target, whichever world clicked.
fn interleavedWorldListeners(comptime dispatcher: Dispatcher) !void {
    const p = try WorldPage.open();
    defer p.close();
    try p.page.run(
        \\globalThis.pageLog = [];
        \\globalThis.button = document.body.appendChild(document.createElement('button'));
        \\button.id = 'w';
        \\button.mark = 'page node';
        \\button.addEventListener('click', function (e) { pageLog.push('page1 ' + (this === button) + ' ' + this.mark + ' ' + e.mark); e.mark = 'page'; });
    );
    try p.inWorld(
        \\globalThis.worldLog = [];
        \\globalThis.held = document.getElementById('w');
        \\held.mark = 'world node';
        \\held.addEventListener('click', function (e) { worldLog.push('world1 ' + (this === held) + ' ' + this.mark + ' ' + e.mark); e.mark = 'world'; });
    );
    try p.page.run(
        \\button.addEventListener('click', function (e) { pageLog.push('page2 ' + (this === button) + ' ' + this.mark + ' ' + e.mark); });
    );
    try p.inWorld(
        \\held.addEventListener('click', function (e) { worldLog.push('world2 ' + (this === held) + ' ' + this.mark + ' ' + e.mark); });
    );
    switch (dispatcher) {
        .page => try p.page.run("button.click();"),
        .world => try p.inWorld("held.click();"),
    }
    try p.page.expect("pageLog.join(' | ')", "page1 true page node undefined | page2 true page node page");
    try p.expectInWorld("worldLog.join(' | ')", "world1 true world node undefined | world2 true world node world");
}

test "a click the page dispatches hands each world's listener that world's own wrapper of the event and of its target" {
    try probe.onFreshThread(struct {
        fn run() !void {
            try interleavedWorldListeners(.page);
        }
    }.run);
}

test "a click a world dispatches hands each world's listener that world's own wrapper of the event and of its target" {
    try probe.onFreshThread(struct {
        fn run() !void {
            try interleavedWorldListeners(.world);
        }
    }.run);
}
