//! A second screenshot has what has changed since the first in a frame, in a frame of a frame, in one of another site, and in one that was hidden meanwhile (GitHub #2434). The
//! frame's page was laid out for the first picture alone, and nobody told the layout of what changed in it: the second had the frame as it was.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><style>body{margin:0}iframe,object{display:block;width:100px;height:100px;border:0}</style><script>let done=0;onmessage=()=>done++</script>", "" },
    // Red below a blue box, until it is told; and it reads nothing of where anything is.
    .{ "/box", "<!doctype html><title>box</title><body style='margin:0;background:#f00'><p id=p style='margin:0;height:50px;background:#00f'></p><script>onmessage=e=>{if(e.data=='go'){p.style.height='10px';parent.postMessage('done','*')}}</script>", "" },
    .{ "/nest", "<!doctype html><title>nest</title><body style='margin:0'><iframe src=/box style='display:block;width:100px;height:100px;border:0'></iframe><script>onmessage=e=>e.data=='go'?frames[0].postMessage('go','*'):parent.postMessage('done','*')</script>", "" },
};

const red = [3]u8{ 255, 0, 0 };
const blue = [3]u8{ 0, 0, 255 };
const white = [3]u8{ 255, 255, 255 };

/// The pixel at 20 px from the top of the page's frame.
fn seen(page: Tab) ![3]u8 {
    const answer = try page.ok("Page.captureScreenshot", .{});
    const data = cdp.stringAt(answer, "data").?;
    const decoder = std.base64.standard.Decoder;
    const file = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
    defer testing.allocator.free(file);
    try decoder.decode(file, data);
    const image = try platform.decodeImage(testing.allocator, .from("image/png"), .from(file), .{ .max_dimension = 1 << 13, .max_pixels = 1 << 24 });
    defer testing.allocator.free(image.pixels.slice());
    return image.pixels.slice()[4 * (20 * @as(usize, image.width) + 50) ..][0..3].*;
}

test "a second screenshot has what has changed in a frame since the first" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    // Each in a page of its own: a change anywhere else has the frames laid out anew.
    const kinds = [_]struct { element: []const u8, host: []const u8 = "127.0.0.1", path: []const u8 = "/box", hidden_meanwhile: bool = false }{
        .{ .element = "iframe" },
        .{ .element = "iframe", .path = "/nest" },
        .{ .element = "iframe", .host = "localhost" },
        .{ .element = "object" },
        .{ .element = "iframe", .hidden_meanwhile = true },
    };
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        // (A window that has the frame, and no more to paint.)
        _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 320, .height = 160, .deviceScaleFactor = 1, .mobile = false });
        for (kinds) |kind| {
            errdefer std.debug.print("{s} of {s}{s}, hidden meanwhile: {}, a process for each page: {}\n", .{ kind.element, kind.host, kind.path, kind.hidden_meanwhile, in_processes });
            try page.go("/page");
            _ = try page.says(try page.format(
                \\new Promise(settle => {{ const frame = document.createElement('{s}'); frame.onload = settle; frame[frame.localName == 'object' ? 'data' : 'src'] = 'http://{s}:{d}{s}'; document.body.append(frame); }})
            , .{ kind.element, kind.host, fx.site.listener.port(), kind.path }));
            try testing.expectEqual(blue, try seen(page));
            // Again, with nothing changed.
            try testing.expectEqual(blue, try seen(page));
            if (kind.hidden_meanwhile) {
                try page.run("document.body.lastChild.style.display = 'none'");
                try testing.expectEqual(white, try seen(page));
            }
            _ = try page.says("(async () => { frames[0].postMessage('go', '*'); while (!done) await new Promise(settle => setTimeout(settle, 5)); })()");
            if (kind.hidden_meanwhile) try page.run("document.body.lastChild.style.display = ''");
            try testing.expectEqual(red, try seen(page));
        }
    }
}
