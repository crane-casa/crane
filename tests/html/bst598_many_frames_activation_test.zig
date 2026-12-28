//! A click activates every same-origin frame of the page that it is in, and what consumes the activation consumes it in each of them (HTML 6.4.2), however many
//! there are (GitHub #2102): it was so for 255 of them, and the others kept an activation that a popup had consumed.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

fn inEachFrame() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("for (let i = 0; i < 300; i++) document.body.append(document.createElement('iframe'));");
    const document: *runtime.Instance = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    for ([_][]const u8{ "0", "300", "0" }, 0..) |active, step| {
        switch (step) {
            1 => html.user_activation.notifyActivation(document),
            2 => html.user_activation.consume((try @import("interfaces").Document.get_defaultView(document)).?),
            else => {},
        }
        const got = try page.evaluate("String(Array.from(frames).filter((w) => w.navigator.userActivation.isActive).length)");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(active, got);
    }
}

test "bst598 many frames: each of three hundred is activated with its page, and each loses the activation that is consumed" {
    try helpers.onFreshThread(inEachFrame);
}
