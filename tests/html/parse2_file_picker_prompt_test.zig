//! A file picker that may be shown has nobody to ask here: its prompt counts as dismissed, and the promise rejects with an "AbortError"
//! DOMException, from the steps that run in parallel (File System Access 3.3 to 3.5), as in a headless Chrome 160. Crane's rejected in the
//! call, with a "NotSupportedError" that the specification does not have (GitHub #222).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const activation = @import("html").user_activation;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn prompts() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "https://pickers.test/page.html" });
    const ask =
        \\globalThis.said = [];
        \\for (const name of ['showOpenFilePicker', 'showSaveFilePicker', 'showDirectoryPicker']) {
        \\  window[name]().then(() => said.push(name + ' has files'), (e) => said.push([name, e instanceof DOMException, e.name, e.code].join()));
        \\}
        \\Promise.resolve().then(() => said.push('a microtask'));
    ;
    for ([_]struct { active: bool, want: []const u8 }{
        // "If global does not have transient activation, then throw a "SecurityError" DOMException", which a promise-returning operation's
        // caller gets as a rejection, in the call.
        .{ .active = false, .want = "showOpenFilePicker,true,SecurityError,18 showSaveFilePicker,true,SecurityError,18 showDirectoryPicker,true,SecurityError,18 a microtask" },
        .{ .active = true, .want = "a microtask showOpenFilePicker,true,AbortError,20 showSaveFilePicker,true,AbortError,20 showDirectoryPicker,true,AbortError,20" },
    }) |case| {
        if (case.active) activation.notifyActivation(page.document_instance orelse return error.NoDocument);
        try page.runScript(ask);
        try loop_settle.settle(browser);
        const said = try page.evaluateScriptToString("said.join(' ')", testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(case.want, said);
    }
}

test "a file picker's prompt is dismissed: its promise rejects with an AbortError, in a task (GitHub #222)" {
    try helpers.onFreshThread(prompts);
}
