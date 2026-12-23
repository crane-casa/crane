//! Audio/video signature tests use the same byte vectors as upstream WPT.
const std = @import("std");
const mime = @import("mimesniff");

fn expectType(bytes: []const u8, expected: ?[]const u8) !void {
    var result = mime.pattern_matching.matchAudioOrVideoTypePattern(bytes) orelse {
        try std.testing.expect(expected == null);
        return;
    };
    defer result.deinit();
    const serialized = try mime.serializeMimeTypeToBytes(std.testing.allocator, result);
    defer std.testing.allocator.free(serialized);
    try std.testing.expectEqualStrings(expected orelse return error.UnexpectedMimeType, serialized);
}

test "audio/video MIME signatures recognize upstream WPT media vectors" {
    const cases = .{
        .{ "mimesniff/media/resources/mp3-raw.mp3", "audio/mpeg" },
        .{ "mimesniff/media/resources/mp3-with-id3.mp3", "audio/mpeg" },
        .{ "mimesniff/media/resources/ogg.ogg", "application/ogg" },
        .{ "mimesniff/media/resources/mp4.mp4", "video/mp4" },
        .{ "mimesniff/media/resources/wav.wav", "audio/wave" },
        .{ "mimesniff/media/resources/webm.webm", "video/webm" },
        // whatwg/mimesniff#219 (GitHub #577).
        .{ "mimesniff/media/resources/flac.flac", "audio/flac" },
        .{ "fetch/orb/resources/playlist.m3u8", "application/vnd.apple.mpegurl" },
        .{ "fetch/orb/resources/test.ts", "video/mp2t" },
        // MP4 files with no brand that begins with "mp4": isom and avc1 (what
        // MP4Box writes), iso5, avc1 and dash, and QuickTime's.
        .{ "media/movie_5.mp4", "video/mp4" },
        .{ "media/A4.mp4", "video/mp4" },
        .{ "css/css-ui/support/test.mp4", "video/mp4" },
        .{ "media-source/mp4/invalid-codec.mp4", "video/mp4" },
    };
    inline for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "tests/wpt/" ++ case[0], std.testing.allocator, .limited(1 << 20));
        defer std.testing.allocator.free(bytes);
        try expectType(bytes, case[1]);
    }
}

fn twoFrames(version: u8, size: usize, padding: bool) !void {
    const allocator = std.testing.allocator;
    const bytes = try allocator.alloc(u8, size + 5);
    defer allocator.free(bytes);
    @memset(bytes, 0);
    const header = [4]u8{ 0xff, 0xe3 | (version << 3), 0x50 | @as(u8, if (padding) 2 else 0), 0 };
    @memcpy(bytes[0..4], &header);
    @memcpy(bytes[size..][0..4], &header);
    try expectType(bytes, "audio/mpeg");
    for (0..5) |remaining| try expectType(bytes[0 .. size + remaining], null);
}

test "MP3 signature uses MPEG1, MPEG2 and MPEG2.5 frame lengths" {
    try twoFrames(3, 208, false); // 64 kbit/s, 44.1 kHz, scale144.
    try twoFrames(3, 209, true);
    try twoFrames(1, 208, false); // Gecko accepts the reserved version as MPEG1.
    try twoFrames(2, 130, false); // 40 kbit/s, 22.05 kHz, scale72.
    try twoFrames(0, 261, false); // 40 kbit/s, 11.025 kHz, scale72.
}

test "MP3 signature rejects reserved fields and non-LayerIII headers" {
    var bytes = @as([1445]u8, @splat(0));
    for ([_][4]u8{
        .{ 0xff, 0xfd, 0x50, 0 }, // LayerII
        .{ 0xff, 0xff, 0x50, 0 }, // LayerI
        .{ 0xff, 0xf9, 0x50, 0 }, // reserved layer
        .{ 0xff, 0xfb, 0xf0, 0 }, // reserved bitrate
        .{ 0xff, 0xfb, 0x5c, 0 }, // reserved sample rate
        .{ 0xfe, 0xfb, 0x50, 0 }, // broken sync
    }) |header| {
        @memset(&bytes, 0);
        @memcpy(bytes[0..4], &header);
        @memcpy(bytes[130..][0..4], &header);
        @memcpy(bytes[208..][0..4], &header);
        try expectType(&bytes, null);
    }
}

test "MP4 signature checks the declared box and skips the version field" {
    try expectType("\x00\x00\x00\x14ftypxxxx\x00\x00\x00\x00mp42", "video/mp4");
    try expectType("\x00\x00\x00\x14ftypxxxxmp42xxxx", null);
    try expectType("\x00\x00\x00\x18ftypxxxx\x00\x00\x00\x00mp42", null);
    try expectType("\x00\x00\x00\x15ftypmp42\x00\x00\x00\x00xxxxx", null);
}

test "MP4 signature knows the brands of whatwg/mimesniff#219, as the major brand and among the compatible ones" {
    for ([_]*const [4]u8{ "3gp4", "3gp5", "avc1", "isom", "iso2", "iso5", "iso6", "iso8", "M4A ", "M4P ", "M4V ", "mmp4", "mp41", "mp42", "qt  " }) |brand| {
        errdefer std.debug.print("{s}\n", .{brand});
        var bytes = "\x00\x00\x00\x18ftypxxxx\x00\x00\x02\x00yyyyzzzz".*;
        try expectType(&bytes, null);
        for ([_]usize{ 8, 16, 20 }) |at| {
            var with = bytes;
            with[at..][0..4].* = brand.*;
            try expectType(&with, "video/mp4");
        }
    }
    // A picture is none: AVIF, HEIC, and Canon's CR3, which lists "isom" too.
    try expectType("\x00\x00\x00\x1cftypavif\x00\x00\x00\x00avifmif1miaf", null);
    try expectType("\x00\x00\x00\x18ftypheic\x00\x00\x00\x00mif1heic", null);
    try expectType("\x00\x00\x00\x18ftypcrx \x00\x00\x00\x01crx isom", null);
}

test "Matroska signature is WebM's with its own DocType" {
    const bytes = "\x1a\x45\xdf\xa3\x9f\x42\x86\x81\x01\x42\xf7\x81\x01\x42\xf2\x81\x04\x42\xf3\x81\x08\x42\x82\x88matroska\x42\x87\x81\x04";
    try expectType(bytes, "video/matroska");
    for (0..33) |length| try expectType(bytes[0..length], null);
    try expectType("\x1a\x45\xdf\xa3\x9f\x42\x82\x88matroskb\x42\x87\x81\x04", null);
}

/// A first ADTS frame of `length` bytes with the sampling frequency index
/// `rate`, and `second` behind it.
fn adts(buffer: []u8, length: u13, rate: u4, second: []const u8) []u8 {
    @memset(buffer, 0x21);
    buffer[0..2].* = .{ 0xff, 0xf1 };
    buffer[2] = 0x40 | @as(u8, rate) << 2;
    buffer[3] = 0x80 | @as(u8, @truncate(length >> 11));
    buffer[4] = @truncate(length >> 3);
    buffer[5] = @as(u8, @truncate(length)) << 5 | 0x1f;
    @memcpy(buffer[length..][0..second.len], second);
    return buffer[0 .. length + second.len];
}

test "ADTS signature is two sync words, a frame apart" {
    var buffer: [8200]u8 = undefined;
    for ([_]u13{ 7, 8, 371, 2048, 8191 }) |length| {
        errdefer std.debug.print("a frame of {d} bytes\n", .{length});
        // Without a CRC, with one, and as MPEG-2.
        for ([_][]const u8{ "\xff\xf1", "\xff\xf0", "\xff\xf9" }) |second| try expectType(adts(&buffer, length, 4, second), "audio/aac");
        try expectType(adts(&buffer, length, 4, "\xff"), null);
        try expectType(adts(&buffer, length, 4, "\xff\xe1"), null);
        try expectType(adts(&buffer, length, 4, "\xfe\xf1"), null);
        // Sampling frequency indexes 13 to 15 are reserved.
        try expectType(adts(&buffer, length, 12, "\xff\xf1"), "audio/aac");
        try expectType(adts(&buffer, length, 13, "\xff\xf1"), null);
    }
    // A frame has 7 bytes at least: one of none would find its own sync word.
    _ = adts(&buffer, 0, 4, "");
    try expectType(buffer[0..64], null);
}

test "MPEG-TS signature is the sync byte of five packets" {
    var bytes = @as([753]u8, @splat(0));
    for ([_]usize{ 0, 188, 376, 564, 752 }) |at| bytes[at] = 0x47;
    try expectType(&bytes, "video/mp2t");
    try expectType(bytes[0..752], null);
    for ([_]usize{ 0, 188, 376, 564, 752 }) |at| {
        var without = bytes;
        without[at] = 0x46;
        try expectType(&without, null);
    }
}

test "WebM signature rejects truncated EBML and DocType fields" {
    const bytes = "\x1a\x45\xdf\xa3\x9f\x42\x86\x81\x01\x42\xf7\x81\x01\x42\xf2\x81\x04\x42\xf3\x81\x08\x42\x82\x84webm\x42\x87\x81\x04";
    try expectType(bytes, "video/webm");
    for (0..29) |length| try expectType(bytes[0..length], null);
}
