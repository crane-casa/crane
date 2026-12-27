//! What a media element says of its timeline (HTML 4.8.11.6, 4.8.11.8 and 4.8.11.14): `buffered`, `seekable` and `played` had no range in them, whatever
//! was loaded and played (GitHub #223). A player that shows how much of a file is there, or that may be gone to, showed nothing.
//!
//! The resource is a WAV file, which the built-in decoder plays.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const url = "https://parse2-ranges.test/page";

const script =
    \\// A WAV file of so many samples, 8,000 a second.
    \\globalThis.wav = (samples) => {
    \\  const bytes = new Uint8Array(44 + samples).fill(128), view = new DataView(bytes.buffer), text = (at, value) => { for (const letter of value) bytes[at++] = letter.charCodeAt(0); };
    \\  text(0, 'RIFF'), view.setUint32(4, 36 + samples, true), text(8, 'WAVEfmt '), view.setUint32(16, 16, true), view.setUint16(20, 1, true), view.setUint16(22, 1, true);
    \\  view.setUint32(24, 8000, true), view.setUint32(28, 8000, true), view.setUint16(32, 1, true), view.setUint16(34, 8, true), text(36, 'data'), view.setUint32(40, samples, true);
    \\  return URL.createObjectURL(new Blob([bytes], { type: 'audio/wav' }));
    \\};
    \\globalThis.shown = (ranges) => '[' + Array.from({ length: ranges.length }, (_, i) => ranges.start(i) + '-' + ranges.end(i)).join(' ') + ']';
    \\globalThis.all = (media) => [media.buffered, media.seekable, media.played].map(shown).join(' ');
    \\globalThis.told = (action) => { try { return String(action()); } catch (error) { return error.name + ': ' + error.message; } };
;

const Page = struct {
    browser: *browser_mod.Browser,
    page: *browser_mod.Context,

    fn open() !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
        try loop_settle.settle(browser);
        try page.runScript(script);
        return .{ .browser = browser, .page = page };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        try self.page.runScript(source);
        try loop_settle.settle(self.browser);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const said = try self.page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(said);
        if (!std.mem.eql(u8, expected, said)) std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, said);
    }
};

fn loaded() !void {
    const p = try Page.open();
    defer p.close();
    try p.run("globalThis.media = new Audio(); globalThis.before = media.buffered;");
    try p.expect("all(media)", "[] [] []");
    try p.expect("told(() => media.buffered.start(0))", "IndexSizeError: Failed to execute 'start' on 'TimeRanges': 0 is not the index of one of its 0 ranges.");
    try p.run("media.src = wav(4000);");
    try p.expect("all(media)", "[0-0.5] [0-0.5] []");
    // "A new static normalized TimeRanges object": what was asked for before does not change.
    try p.expect("[shown(before), media.buffered === media.buffered, media.seekable instanceof TimeRanges].join()", "[],false,true");
    try p.expect("told(() => media.seekable.end(1))", "IndexSizeError: Failed to execute 'end' on 'TimeRanges': 1 is not the index of one of its 1 ranges.");
    try p.expect("told(() => media.seekable.end())", "TypeError: Failed to execute 'end' on 'TimeRanges': 1 argument required, but only 0 present.");
    try p.expect("media.currentTime = 7, media.currentTime", "0.5");
}

test "parse2_media_ranges: a file that is there is there from its beginning to its end" {
    try helpers.onFreshThread(loaded);
}

fn played() !void {
    const p = try Page.open();
    defer p.close();
    try p.run("globalThis.media = new Audio(wav(8000)); media.playbackRate = 8;");
    // From the middle on: what is before it has not been played.
    try p.run("media.currentTime = 0.5; media.play();");
    try p.expect("[media.ended, all(media)].join(' ')", "true [0-1] [0-1] [0.5-1]");
    // From the beginning, for as long as until it is told to stop.
    try p.run("media.currentTime = 0; media.playbackRate = 1; media.ontimeupdate = () => { if (media.currentTime > 0) media.pause(); }; media.play();");
    try p.expect("[media.paused, media.played.length, media.played.start(0), media.played.end(0) === media.currentTime, shown(media.played).endsWith(' 0.5-1]')].join()", "true,2,0,true,true");
    // On to the end: one stretch, and no more of it for being played twice.
    try p.run("media.ontimeupdate = null; media.playbackRate = 8; media.play();");
    try p.expect("[media.ended, shown(media.played)].join(' ')", "true [0-1]");
    // A new resource has not been played.
    try p.run("media.src = wav(800);");
    try p.expect("all(media)", "[0-0.1] [0-0.1] []");
    try p.run("media.removeAttribute('src'); media.load();");
    try p.expect("all(media)", "[] [] []");
}

test "parse2_media_ranges: what was played is what the position went through by itself" {
    try helpers.onFreshThread(played);
}
