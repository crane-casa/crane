//! A cookie stays as long as its expiry says, and no longer than one may (400 days): one that is past is not kept (GitHub #2321).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const browser_mod = @import("browser");

const page_url = "https://cookie-expiry.test/";

/// Whether the cookie is there behind it.
const Row = struct { expires: []const u8, stays: bool };

const rows = [_]Row{
    // The year 2100, and 1970.
    .{ .expires = "4102444800000", .stays = true },
    .{ .expires = "1000", .stays = false },
    .{ .expires = "null", .stays = true },
    .{ .expires = "2 ** 53", .stays = true },
    .{ .expires = "2 ** 63 - 1024", .stays = true },
    .{ .expires = "2 ** 63", .stays = true },
    .{ .expires = "1e300", .stays = true },
    .{ .expires = "-(2 ** 63)", .stays = false },
    .{ .expires = "-1e300", .stays = false },
};

fn expiries() !void {
    const a = testing.allocator;
    const browser = try browser_mod.Browser.init(a, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><body></body>", .{ .base_url = page_url });
    for (rows, 0..) |row, i| {
        errdefer std.debug.print("row {d}\n", .{i});
        const script = try std.fmt.allocPrint(a, "globalThis.said = 'nothing yet'; cookieStore.set({{ name: 'c{d}', value: 'v', expires: {s} }}).then(() => cookieStore.get('c{d}')).then((c) => {{ said = c ? 'stays' : 'gone'; }}, (x) => {{ said = 'threw ' + x; }});", .{ i, row.expires, i });
        defer a.free(script);
        (try browser.evaluateScript(script)).release();
        const give: give_up.Deadline = .default();
        while (true) {
            const said = try context.evaluateScriptToString("said", a);
            defer a.free(said);
            if (!std.mem.eql(u8, said, "nothing yet")) {
                try testing.expectEqualStrings(if (row.stays) "stays" else "gone", said);
                break;
            }
            try give.check("the cookie");
            _ = try browser.runEventLoopBlocking(10);
        }
    }
}

test "a cookie stays as long as its expiry says" {
    try helpers.onFreshThread(expiries);
}
