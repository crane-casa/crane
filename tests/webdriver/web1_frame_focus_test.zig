//! A driver acts for a person in a frame of another site, which takes no focus by itself: Element Click and Element Send Keys give a field there the focus and the
//! keys, and the frame leads them on to its next field (HTML 6.6.6, "allow focus steps").
const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{ "/page", "<!doctype html><title>page</title><input id=own><iframe id=f></iframe><script>f.src = 'http://localhost:' + location.port + '/frame';</script>", "" },
    .{ "/frame", "<!doctype html><input id=one><input id=two><script>one.oninput = () => { if (one.value.length == 2) two.focus(); };</script>", "" },
};

test "a field in a frame of another site gets the focus and the keys that a driver sends it" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        for ([_]bool{ true, false }) |clicks| {
            errdefer std.debug.print("with a click: {}\n", .{clicks});
            try client.go("/page");
            _ = try client.run("own.focus()");
            _ = try client.say(.POST, "/frame", "{\"id\":0}");
            // (A script of the driver's is the page's own here, and no person.)
            try client.expectRun("[\"\",false]", "one.focus(); return [document.activeElement.id, document.hasFocus()]");
            const one = try client.find("#one");
            if (clicks) {
                try client.expect("null", .POST, try client.format("/element/{s}/click", .{one}), "{}");
                try client.expectRun("[\"one\",true]", "return [document.activeElement.id, document.hasFocus()]");
            }
            try client.expect("null", .POST, try client.format("/element/{s}/value", .{one}), "{\"text\":\"abc\"}");
            try client.expectRun("[\"ab\",\"c\",\"two\"]", "return [one.value, two.value, document.activeElement.id]");
            _ = try client.say(.POST, "/frame", "{\"id\":null}");
            try client.expectRun("\"f\"", "return document.activeElement.id");
        }
    }
}
