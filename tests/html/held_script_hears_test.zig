//! What a style sheet's end brings about, and the script that the sheet held up (GitHub #2323). A page whose policy refuses the font of its own sheet is told of it by an event, in a task. Its texts are
//! first looked at for their fonts when the sheet is there, and the script that listens stands behind the same sheet: it runs before any task that was queued since the sheet came, so it hears of it.
//!
//! Each page was asked 40 to 80 times of Chrome 159, Firefox 162 and Safari 27.3: the listener heard of the font each time, in all three. The link's own `load` event is before the script in Firefox, as
//! in HTML ("the script-blocking style sheet set" is left behind the event), and behind it in the other two; Crane goes by the standard.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");

const policy = "<!doctype html><meta http-equiv=Content-Security-Policy content=\"font-src 'none'\"><script>globalThis.order = [];</script>";
/// The first thing that reads a box since the sheet is there asks for the font, and is refused; the script comes behind it.
const reads = "order.push('sheet ' + document.fonts.size + ' ' + (u.offsetWidth > 0) + ' ' + [...document.fonts][0].status)";
const listens = "<script>order.push('script'); document.addEventListener('securitypolicyviolation', (e) => order.push(e.violatedDirective));</script>";

const routes = [_]http.Route{
    .{ .path = "/linked", .content_type = "text/html", .body = policy ++ "<link rel=stylesheet href=/sheet onload=\"" ++ reads ++ "\"><div id=u>a text</div>" ++ listens },
    .{ .path = "/imported", .content_type = "text/html", .body = policy ++ "<style onload=\"" ++ reads ++ "\">@import '/sheet';</style><div id=u>a text</div>" ++ listens },
    // A script that is run when the parser is done waits for the sheet as well.
    .{ .path = "/deferred", .content_type = "text/html", .body = policy ++ "<script defer src=/listens></script><link rel=stylesheet href=/sheet onload=\"" ++ reads ++ "\"><div id=u>a text</div>" },
    .{ .path = "/listens", .content_type = "text/javascript", .body = listens["<script>".len .. listens.len - "</script>".len] },
    .{ .path = "/sheet", .content_type = "text/css", .body = "@font-face { font-family: own; src: url(/font) } #u { font-family: own }", .cache_control = "no-store", .hold = true },
    .{ .path = "/font", .content_type = "font/ttf", .body = "none" },
};

/// Whether a script of the page has all but the sheet that it waits for.
fn isHeld(browser: *browser_mod.Browser) bool {
    const page = browser.current_context orelse return false;
    const scripts = dom.document_scripts.of(page.document_instance orelse return false) orelse return false;
    const deferred = scripts.scripts_to_execute_when_parsing_finished.items;
    const script = scripts.pending_parsing_blocking_script orelse if (deferred.len != 0) deferred[0] else return false;
    return (html.script_element.of(script) orelse return false).ready_to_be_parser_executed;
}

fn exercise() !void {
    // (Where nobody lays a text out no text asks for a font.)
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var address: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{
        .snapshot_path = "",
        .proxy = .{ .manual = .{ .http = try server.proxyUrl(&address), .no_proxy = "" } },
    });
    defer browser.deinit();
    const page: helpers.Page = .{ .browser = browser };
    for ([_][]const u8{ "linked", "imported", "deferred" }) |path| {
        const url = try std.fmt.allocPrint(testing.allocator, "http://first.test/{s}", .{path});
        defer testing.allocator.free(url);
        try browser.navigate(url, .window);
        const waiting: give_up.Deadline = .default();
        // The sheet comes when nothing else is waited for: the script is there, and its turn has come.
        while (!isHeld(browser)) {
            if (!waiting.on(path)) return error.TimedOut;
            _ = try browser.runEventLoopBlocking(1);
        }
        server.release();
        defer server.rehold();
        // The load event waits for the font, and is behind the event that tells of it.
        while (true) {
            const state = try page.evaluate("document.readyState");
            defer testing.allocator.free(state);
            if (std.mem.eql(u8, state, "complete")) break;
            if (!waiting.on(path)) return error.TimedOut;
            _ = try browser.runEventLoopBlocking(1);
        }
        const heard = try page.evaluate("String(order)");
        defer testing.allocator.free(heard);
        errdefer std.debug.print("{s}\n", .{path});
        try testing.expectEqualStrings("sheet 1 true loading,script,font-src", heard);
    }
    try testing.expectEqual(0, server.count("/font"));
}

test "a script that a sheet held up runs before what the sheet's end has queued" {
    try helpers.onFreshThread(exercise);
}
