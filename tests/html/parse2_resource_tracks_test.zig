//! The audio and the video tracks of a media element (HTML 4.8.11.10.1): `audioTracks` and `videoTracks` were not there, and an AudioTrackList was an
//! interface with nothing in it (GitHub #223). Safari has them, Chrome and Firefox behind a flag.
//!
//! The resource is a WAV file, which the built-in decoder plays: it has one audio track.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const url = "https://parse2-tracks.test/page";

const script =
    \\// A WAV file of 800 samples, 8,000 a second.
    \\globalThis.wav = () => {
    \\  const bytes = new Uint8Array(44 + 800).fill(128), view = new DataView(bytes.buffer), text = (at, value) => { for (const letter of value) bytes[at++] = letter.charCodeAt(0); };
    \\  text(0, 'RIFF'), view.setUint32(4, 36 + 800, true), text(8, 'WAVEfmt '), view.setUint32(16, 16, true), view.setUint16(20, 1, true), view.setUint16(22, 1, true);
    \\  view.setUint32(24, 8000, true), view.setUint32(28, 8000, true), view.setUint16(32, 1, true), view.setUint16(34, 8, true), text(36, 'data'), view.setUint32(40, 800, true);
    \\  return URL.createObjectURL(new Blob([bytes], { type: 'audio/wav' }));
    \\};
    \\globalThis.log = [];
    \\globalThis.watch = (media) => {
    \\  for (const list of [media.audioTracks, media.videoTracks]) for (const name of ['addtrack', 'change', 'removetrack'])
    \\    list.addEventListener(name, (e) => log.push([e.type, e.constructor.name, e.isTrusted, e.target === list, e.track === undefined ? '-' : e.track === list[0]].join(' ')));
    \\  for (const name of ['durationchange', 'loadedmetadata']) media.addEventListener(name, () => log.push(name));
    \\};
    \\globalThis.shown = (track) => [track.id, track.kind, track.label, track.language, track.enabled ?? track.selected].join();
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

fn found() !void {
    const p = try Page.open();
    defer p.close();
    try p.run("globalThis.media = new Audio(); watch(media);");
    try p.expect("[media.audioTracks.length, media.audioTracks[0], media.audioTracks === media.audioTracks, media.audioTracks instanceof AudioTrackList, media.videoTracks.length, media.videoTracks.selectedIndex, media.videoTracks instanceof VideoTrackList, media.audioTracks.getTrackById('')].map(String).join()", "0,undefined,true,true,0,-1,true,null");
    try p.run("media.src = wav();");
    // The list hears of its track before the element says what it knows.
    try p.expect("log.join('; ')", "addtrack TrackEvent true true true; durationchange; loadedmetadata");
    try p.expect("(() => { const list = media.audioTracks; return [list.length, shown(list[0]), list[0] instanceof AudioTrack, list.getTrackById('1') === list[0], list.getTrackById('2'), list[1], media.videoTracks.length].map(String).join(' '); })()", "1 1,main,,,true true true null undefined 0");
    // One that is asked for later has what is known by then, and says nothing of it.
    try p.run("globalThis.later = new Audio(wav());");
    try p.run("log.length = 0; watch(later);");
    try p.expect("shown(later.audioTracks[0]) + ' ' + log.length", "1,main,,,true 0");
}

test "parse2_resource_tracks: a media element has the audio track that its resource has" {
    try helpers.onFreshThread(found);
}

fn changed() !void {
    const p = try Page.open();
    defer p.close();
    try p.run("globalThis.media = new Audio(wav()); watch(media);");
    try p.run("log.length = 0; globalThis.track = media.audioTracks[0]; track.enabled = true; track.enabled = false; track.enabled = false; log.push('set ' + track.enabled);");
    try p.expect("log.join('; ')", "set false; change Event true true -");
    // Another resource has tracks of its own. "No events (in particular, no removetrack events) are fired when this happens."
    try p.run("log.length = 0; media.src = wav(); log.push(media.audioTracks.length); track.enabled = true;");
    try p.expect("log.join('; ') + ' ' + [media.audioTracks.length, media.audioTracks[0] === track, track.enabled, media.audioTracks[0].enabled].join()", "0; addtrack TrackEvent true true true; durationchange; loadedmetadata 1,false,true,true");
    try p.run("log.length = 0; media.removeAttribute('src'); media.load();");
    try p.expect("[media.audioTracks.length, log.length].join()", "0,0");
    // Whoever has a track hears of it in its list, and an element that is gone fires nothing.
    try p.run("media.src = wav();");
    try p.run("(() => { const list = media.audioTracks, own = list[0]; own.mark = 'kept'; list.onchange = () => log.push('heard ' + own.mark); globalThis.own = own; })(); log.length = 0; TestUtils.gc(); media.audioTracks[0].enabled = false;");
    try p.expect("log.join() + ' ' + (media.audioTracks[0] === own)", "change Event true true -,heard kept true");
    try p.run("media = null, track = null, later = null; log.length = 0; TestUtils.gc();");
    try p.run("own.enabled = true;");
    try p.expect("own.enabled + ' ' + own.mark", "true kept");
}

test "parse2_resource_tracks: a track is switched on and off, and goes with its resource" {
    try helpers.onFreshThread(changed);
}
