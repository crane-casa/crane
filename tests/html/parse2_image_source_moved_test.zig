//! parse2 (GitHub #241): an img whose source is another now has no image to draw until that one is there.
//!
//! HTML "update the image data" leaves the current request as it was until the new image has been fetched, so a script that
//! sets `src` and draws in the same task would draw the picture that was there before, and `complete` would say that this is
//! the new one. No browser draws an image that lost its source, and Chrome and Safari draw nothing until the new one is
//! there (Blink's ImageLoader::UpdateFromElement and ImageElementBase::GetSourceImageForCanvas; WebKit's
//! ImageLoader::didUpdateCachedImage and currentRequestState). Here:
//!
//! - From the moment `src`, or what else chooses the source, names another image: drawImage() draws nothing, createPattern()
//!   answers null, createImageBitmap() rejects, `complete` is false; then the new image is drawn.
//! - Without a source - `src` empty or removed - the element has no image at once, and none later: nothing is drawn, and
//!   nothing thrown, since an img with no source is no broken one.
//! - An image that is still the element's is drawn as before: `src` set to what it was, to an image the document has at hand,
//!   a width set, a srcset that chooses the same.
//! - An image that could not be loaded is still broken: InvalidStateError.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const http = @import("module1_http_server.zig");

const page_url = "http://moved.test/page.html";

fn readWpt(comptime path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/" ++ path, testing.allocator, .limited(1 << 20));
}

/// `look(img)`: what a canvas takes from it, and what it says of itself. Every image is 100 pixels wide.
const page =
    \\<!doctype html><img id=img src="/red.png">
    \\<script>
    \\globalThis.events = []; const img = document.getElementById('img');
    \\img.onload = () => events.push('load'); img.onerror = () => events.push('error');
    \\const canvas = document.createElement('canvas'), ctx = canvas.getContext('2d'); canvas.width = canvas.height = 4;
    \\globalThis.look = (image = img) => {
    \\  let drew, pattern;
    \\  ctx.clearRect(0, 0, 4, 4);
    \\  try { ctx.drawImage(image, 0, 0); const [r, g, , a] = ctx.getImageData(1, 1, 1, 1).data; drew = !a ? 'nothing' : r ? 'red' : g ? 'green' : 'black'; } catch (e) { drew = e.name; }
    \\  try { pattern = ctx.createPattern(image, 'repeat') ? 'pattern' : 'null'; } catch (e) { pattern = e.name; }
    \\  return [drew, pattern, image.complete, image.naturalWidth].join();
    \\};
    \\</script>
;

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    red: []u8,
    green: []u8,
    routes: [5]http.Route,

    fn start(self: *Fixture) !void {
        self.red = try readWpt("images/red.png");
        errdefer testing.allocator.free(self.red);
        self.green = try readWpt("images/green.png");
        errdefer testing.allocator.free(self.green);
        self.routes = .{
            .{ .path = "/red.png", .content_type = "image/png", .body = self.red },
            .{ .path = "/red-2.png", .content_type = "image/png", .body = self.red },
            .{ .path = "/green.png", .content_type = "image/png", .body = self.green },
            .{ .path = "/green-2.png", .content_type = "image/png", .body = self.green },
            .{ .path = "/gone.png", .content_type = "text/plain", .body = "", .status = 404 },
        };
        self.server = try http.Server.start(testing.allocator, &self.routes);
        errdefer self.server.stop();
        var proxy_buffer: [64]u8 = undefined;
        self.browser = try Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&proxy_buffer), .no_proxy = "" } },
        });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        try self.browser.current_context.?.loadHTML(page, .{ .base_url = page_url });
        try self.waitFor("load");
        try self.expect("red,pattern,true,100", "look()");
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.free(self.red);
        testing.allocator.free(self.green);
    }

    fn expect(self: *Fixture, wanted: []const u8, source: []const u8) !void {
        const found = try self.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(found);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(wanted, found);
    }

    /// Turns of the event loop until the img heard `event` once more.
    fn waitFor(self: *Fixture, event: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(event)) {
            const heard = try self.browser.current_context.?.evaluateScriptToString("events.join()", testing.allocator);
            defer testing.allocator.free(heard);
            if (std.mem.eql(u8, heard, event)) return self.browser.allocator.free(try self.browser.current_context.?.evaluateScriptToString("events.length = 0; ''", self.browser.allocator));
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.TheEventNeverCame;
    }

    /// Turns that would bring an event, were there one.
    fn settle(self: *Fixture) !void {
        for (0..5) |_| _ = try self.browser.runEventLoopBlocking(5);
    }
};

test "an img whose src names another image has none to draw until that one is there" {
    var page_of: Fixture = undefined;
    try page_of.start();
    defer page_of.stop();
    try page_of.expect("nothing,null,false,100", "img.src = '/green.png'; look()");
    // Nor after the task, while the image is fetched.
    try page_of.expect("nothing,null,false,100", "look()");
    try page_of.waitFor("load");
    try page_of.expect("green,pattern,true,100", "look()");
    // A srcset that chooses another one, and an ImageBitmap of what is not there.
    try page_of.expect("nothing,null,false,100", "globalThis.bitmap = 0; img.srcset = '/red-2.png 1x'; createImageBitmap(img).then(() => bitmap = 'made', (e) => bitmap = e.name); look()");
    try page_of.waitFor("load");
    try page_of.expect("InvalidStateError,red,pattern,true,100", "[bitmap, look()].join()");
    // One that cannot be loaded is broken once that is known.
    try page_of.expect("nothing,null,false,100", "img.srcset = '/gone.png 1x'; look()");
    try page_of.waitFor("error");
    try page_of.expect("InvalidStateError,InvalidStateError,true,0", "look()");
}

test "an img with no source has no image, at once and later, and is not broken" {
    for ([_][]const u8{ "img.src = ''", "img.removeAttribute('src')" }, [_]bool{ true, false }) |lose, hears| {
        var page_of: Fixture = undefined;
        try page_of.start();
        defer page_of.stop();
        var source: [64]u8 = undefined;
        try page_of.expect("nothing,null,true,0", try std.fmt.bufPrint(&source, "{s}; look()", .{lose}));
        if (hears) try page_of.waitFor("error") else try page_of.settle();
        try page_of.expect(",nothing,null,true,0", "[events.join(), look()].join()");
        // The idiom `img.src = ''; img.src = url`: the image the document has at hand is there at once.
        try page_of.expect("red,pattern,true,100", "img.src = '/red.png'; look()");
        try page_of.waitFor("load");
    }
}

test "an img keeps what it draws while the image is still its own" {
    var page_of: Fixture = undefined;
    try page_of.start();
    defer page_of.stop();
    try page_of.expect("red,pattern,true,100", "img.src = img.src; look()");
    try page_of.waitFor("load");
    try page_of.expect("red,pattern,true,100", "img.width = 40; look()");
    try page_of.settle();
    try page_of.expect("red,pattern", "look().split(',').slice(0, 2).join()");
    // The same image, chosen by a srcset: it is fetched again, and it is what the element shows.
    try page_of.expect("red,pattern", "events.length = 0; img.srcset = '/red.png 1x'; look().split(',').slice(0, 2).join()");
    try page_of.expect("red,pattern", "look().split(',').slice(0, 2).join()");
    try page_of.waitFor("load");
    try page_of.expect("red,pattern,true,100", "look()");
    // Another one and back again in one task: the last word counts.
    try page_of.expect("red,pattern", "img.removeAttribute('srcset'); img.src = '/green-2.png'; img.src = '/red.png'; look().split(',').slice(0, 2).join()");
}
