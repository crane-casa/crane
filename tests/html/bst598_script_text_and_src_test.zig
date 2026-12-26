//! Lane bst598 (GitHub #1383): a script element with a src runs the file, whatever its text is.
//!
//! The setter of `text` left a copy of the text with the element, and the step that fetches an external script took it for a file that was there already: the
//! text ran, the file was never asked for, and `load` was fired. HTML "prepare the script element" reads the text only where there is no src attribute (steps
//! 33 and 34): one whose file does not come has an error event, and nothing falls back to the text. The answers here are Chrome 160's and Firefox 162's.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");

const Case = struct { steps: []const u8, said: []const u8 };

const cases = [_]Case{
    .{ .steps = "s.text = \"seen.push('the text')\"; s.src = '/file.js';", .said = "the file, load" },
    .{ .steps = "s.src = '/file.js'; s.text = \"seen.push('the text')\";", .said = "the file, load" },
    .{ .steps = "s.append(\"seen.push('the text')\"); s.src = '/file.js';", .said = "the file, load" },
    .{ .steps = "s.text = \"seen.push('the text')\"; s.src = '/none.js';", .said = "error" },
    .{ .steps = "s.text = \"seen.push('the text')\"; s.src = '/file.js'; s.removeAttribute('src');", .said = "the text" },
    .{ .steps = "s.text = \"seen.push('the text')\"; s.text = \"seen.push('another')\";", .said = "another" },
    .{ .steps = "s.text = \"seen.push('the text')\"; s.textContent = \"seen.push('what is in it')\";", .said = "what is in it" },
};

test "a script element with a src runs the file, whatever its text is" {
    const server = try http.Server.start(testing.allocator, &.{
        .{ .path = "/page.html", .body = "<!doctype html><title>x</title><body></body>", .content_type = "text/html" },
        .{ .path = "/file.js", .body = "seen.push('the file');" },
    });
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://own.test/page.html", .window);
    const page = browser.current_context orelse return error.NoPage;
    var failed = false;
    for (cases) |case| {
        const script = try std.fmt.allocPrint(testing.allocator, "globalThis.seen = []; {{ const s = document.createElement('script'); s.onload = () => seen.push('load'); s.onerror = () => seen.push('error'); {s} document.head.append(s); }}", .{case.steps});
        defer testing.allocator.free(script);
        try page.runScript(script);
        try loop_settle.settle(browser);
        const said = try page.evaluateScriptToString("seen.join(', ')", testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, case.said, said)) continue;
        std.debug.print("{s}\n    {s}, and not {s}\n", .{ case.steps, said, case.said });
        failed = true;
    }
    try testing.expect(!failed);
}
