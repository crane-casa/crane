//! Lane ins653 (GitHub #862): `img.width` and `img.height` of an image that is being rendered are its content box's size (HTML
//! 4.8.4.3, "determine the dimensions", step 1), which the platform's layout has. A layout is told what the page changes from
//! the document's first geometry read on (html.layout_reads shownDocument), and answers from the boxes it has until then. The
//! two attributes read it without saying so: in a page that read no other geometry, the first answer was every later one's too.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const platform = @import("platform");
const give_up = @import("give_up");

/// A 1x1 GIF.
const gif = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7";

const Step = struct { change: []const u8, size: []const u8 };

const steps = [_]Step{
    .{ .change = "", .size = "100,20" },
    .{ .change = "picture.style.width = '50px'", .size = "50,20" },
    .{ .change = "picture.style.height = '7px'", .size = "50,7" },
    .{ .change = "picture.removeAttribute('style')", .size = "1,1" },
    .{ .change = "picture.width = 40; picture.height = 30", .size = "40,30" },
    .{ .change = "document.getElementById('sheet').textContent = 'img { width: 12px; height: 9px }'", .size = "12,9" },
    .{ .change = "document.body.insertBefore(document.createElement('p'), picture).append(picture); picture.parentNode.style.display = 'none'", .size = "40,30" },
    .{ .change = "picture.parentNode.style.display = ''", .size = "12,9" },
    // In no document it is not being rendered: the attributes again.
    .{ .change = "picture.remove()", .size = "40,30" },
};

test "an image's width and height are its box's after every change, in a page that reads no other geometry" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><style id=sheet></style><body><img id=picture style='width: 100px; height: 20px' src='" ++ gif ++ "'></body>", .{ .base_url = "https://image-size.test/page" });

    const deadline = give_up.Deadline.default();
    while (true) {
        const loaded = try page.evaluateScriptToString("globalThis.picture = document.getElementById('picture'); String(picture.complete && picture.naturalWidth === 1)", testing.allocator);
        defer testing.allocator.free(loaded);
        if (std.mem.eql(u8, loaded, "true")) break;
        if (deadline.expired()) return error.ImageNeverLoaded;
        _ = try browser.runEventLoopBlocking(10);
    }

    var failed = false;
    for (steps) |step| failed = !try hasSize(page, step) or failed;
    try testing.expect(!failed);
}

fn hasSize(page: *browser_mod.Context, step: Step) !bool {
    const source = try std.fmt.allocPrint(testing.allocator, "{s}; picture.width + ',' + picture.height", .{step.change});
    defer testing.allocator.free(source);
    const size = try page.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(size);
    if (std.mem.eql(u8, size, step.size)) return true;
    std.debug.print("{s} and not {s} after: {s}\n", .{ size, step.size, step.change });
    return false;
}
