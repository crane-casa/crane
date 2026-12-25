//! WebP pictures (GitHub #171): the pixels are Chrome's for every way that a
//! file can be made, an `<img>` of a cut or damaged file is broken where
//! Chrome's is, and no file ends the process, leaves memory behind or shows
//! what somebody else's memory held.
//!
//! The fixtures, how each was made and how Chrome was asked:
//! tests/platform/fixtures/webp/README.md.

const std = @import("std");
const platform = @import("platform");
const checks = @import("img171_picture_checks.zig");

const testing = std.testing;
const limits = checks.limits;

const webp: checks.Format = .{ .mime = "image/webp", .dir = "tests/platform/fixtures/webp", .extension = "webp" };

const fixtures = [_][]const u8{
    // VP8: with the colours of a pixel shared by four, of an odd size; both
    // of its filters; one pixel.
    "lossy",
    "lossy-129x70",
    "lossy-simple-filter",
    "lossy-1x1",
    // VP8 with an ALPH chunk: compressed, not compressed, filtered, and of
    // fewer levels than 256.
    "lossy-alpha",
    "lossy-alpha-raw",
    "lossy-alpha-raw-filtered",
    "lossy-alpha-levels",
    // VP8L: each of its transforms, and palettes of 1, 2 and 8 bits a pixel.
    "lossless",
    "lossless-129x70",
    "lossless-alpha",
    "lossless-palette",
    "lossless-two-colors",
    "lossless-1x1",
    // A colour profile, Exif and XMP data around the picture.
    "extended",
    // The first frame: of the picture's size, and smaller, on nothing.
    "animated",
    "animated-first-smaller",
};

test "the platform decodes image/webp and says so" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try testing.expect(platform.imageMimeTypeSupported(.from("image/webp")));
}

test "each kind of WebP file has the pixels that Chrome gives for it" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    for (fixtures) |name| try webp.expectPixels(name, 0);
}

test "a WebP that is cut or damaged is broken where Chrome's <img> is, and else has the size that Chrome's has" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try checks.expectChromesAnswers(webp, @embedFile("fixtures/webp/chrome-answers.txt"));
}

test "a WebP whose data end early has its size and nothing drawn, until the first frame is whole" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    // Chrome 160 and Firefox 162 draw nothing of one, and fire load.
    for ([_]struct { []const u8, usize }{
        .{ "lossy-129x70", 30 },
        .{ "lossy-alpha", 38 },
        .{ "lossless-129x70", 25 },
        .{ "extended", 83 },
    }) |file| {
        const bytes = try webp.read(file[0]);
        defer testing.allocator.free(bytes);
        const whole = try webp.decode(testing.allocator, bytes, limits);
        defer testing.allocator.free(whole.pixels.slice());
        for (0..bytes.len) |cut| {
            errdefer std.debug.print("{s} cut at {d} of {d}\n", .{ file[0], cut, bytes.len });
            const image = webp.decode(testing.allocator, bytes[0..cut], limits) catch |err| {
                try testing.expectEqual(error.Corrupt, err);
                try testing.expect(cut < file[1]);
                continue;
            };
            defer testing.allocator.free(image.pixels.slice());
            try testing.expect(cut >= file[1]);
            switch (image.status) {
                // What is missing is after the pixels' data.
                .complete => {
                    try testing.expect(!image.empty);
                    try testing.expectEqualSlices(u8, whole.pixels.slice(), image.pixels.slice());
                },
                .truncated => {
                    try testing.expect(image.empty);
                    for (image.pixels.slice()) |sample| try testing.expectEqual(0, sample);
                },
                .corrupt => return error.TestUnexpectedResult,
            }
        }
    }
    // Of an animation that ends after its first frame, that frame is there.
    const bytes = try webp.read("animated");
    defer testing.allocator.free(bytes);
    const whole = try webp.decode(testing.allocator, bytes, limits);
    defer testing.allocator.free(whole.pixels.slice());
    const first = try webp.decode(testing.allocator, bytes[0..302], limits);
    defer testing.allocator.free(first.pixels.slice());
    try testing.expectEqual(platform.ImageDecodeStatus.complete, first.status);
    try testing.expectEqualSlices(u8, whole.pixels.slice(), first.pixels.slice());
}

test "a WebP whose picture is damaged has its size, says that it is corrupt, and has nothing drawn" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const bytes = try webp.read("lossless-129x70");
    defer testing.allocator.free(bytes);
    // The first bits after the header say which transforms there are; all of
    // them set, a transform comes twice.
    @memset(bytes[25..60], 0xff);
    const image = try webp.decode(testing.allocator, bytes, limits);
    defer testing.allocator.free(image.pixels.slice());
    try testing.expectEqual(@as(u32, 129), image.width);
    try testing.expectEqual(platform.ImageDecodeStatus.corrupt, image.status);
    try testing.expect(image.empty);
    for (image.pixels.slice()) |sample| try testing.expectEqual(0, sample);
}

test "the header and the pixels of a WebP agree, and nothing of an earlier use of the memory shows, whole, cut and damaged" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    for ([_][]const u8{ "lossy", "lossy-alpha", "lossless-palette", "animated", "animated-first-smaller", "extended" }) |name| {
        const bytes = try webp.read(name);
        defer testing.allocator.free(bytes);
        errdefer std.debug.print("the fixture is {s}\n", .{name});
        try testing.expectEqual(.complete, try checks.expectSound(webp, bytes, limits));
        for (0..bytes.len) |at| {
            errdefer std.debug.print("at {d}\n", .{at});
            _ = try checks.expectSound(webp, bytes[0..at], limits);
            bytes[at] ^= 0xff;
            defer bytes[at] ^= 0xff;
            _ = try checks.expectSound(webp, bytes, .{ .max_dimension = 1 << 12, .max_pixels = 1 << 18 });
        }
    }
}

test "a WebP larger than the limits is refused before any memory is asked for" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    // 16,383 pixels a side, the most that the format has: a header that a page
    // sends in 30 bytes asks for a gigabyte.
    const bytes = try webp.read("lossy");
    defer testing.allocator.free(bytes);
    std.mem.writeInt(u16, bytes[26..28], 16383, .little);
    std.mem.writeInt(u16, bytes[28..30], 16383, .little);
    try testing.expectError(error.TooLarge, webp.metadata(bytes, limits));
    var counted: testing.FailingAllocator = .init(testing.allocator, .{});
    try testing.expectError(error.TooLarge, webp.decode(counted.allocator(), bytes, limits));
    // The header's own records, no picture's.
    try testing.expect(counted.allocated_bytes < 1024);
    try testing.expectEqual(counted.allocated_bytes, counted.freed_bytes);
    const small = try webp.read("lossless");
    defer testing.allocator.free(small);
    try testing.expectError(error.TooLarge, webp.decode(testing.allocator, small, .{ .max_dimension = 36, .max_pixels = 1 << 20 }));
    try testing.expectError(error.TooLarge, webp.metadata(small, .{ .max_dimension = 37, .max_pixels = 37 * 23 - 1 }));
    const image = try webp.decode(testing.allocator, small, .{ .max_dimension = 37, .max_pixels = 37 * 23 });
    testing.allocator.free(image.pixels.slice());
}

test "each allocation of a WebP's decode that fails is an OutOfMemory, with nothing left behind" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    for (fixtures) |name| {
        errdefer std.debug.print("the fixture is {s}\n", .{name});
        const bytes = try webp.read(name);
        defer testing.allocator.free(bytes);
        // The library's own memory comes from the caller's allocator too: more
        // than the picture's one block.
        try testing.expect(try checks.sweepAllocations(webp, bytes) > 3);
    }
}

test "mutated WebP files: 6,000 of them" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try checks.mutate(webp, &.{
        "lossy",               "lossy-1x1",
        "lossy-alpha",         "lossy-alpha-raw-filtered",
        "lossy-alpha-levels",  "lossless",
        "lossless-alpha",      "lossless-palette",
        "lossless-two-colors", "extended",
        "animated",            "animated-first-smaller",
    }, 6000);
}

test "eight threads decode WebP files at once" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var files: [6][]u8 = undefined;
    for ([_][]const u8{ "lossy", "lossy-alpha", "lossless", "lossless-palette", "extended", "animated" }, 0..) |name, i| files[i] = try webp.read(name);
    defer for (files) |file| testing.allocator.free(file);
    const Decodes = struct {
        files: []const []const u8,
        seed: u64,
        failed: ?anyerror = null,

        fn run(self: *@This()) void {
            _ = checks.mutateFiles(webp, self.files, 150, self.seed) catch |err| {
                self.failed = err;
            };
        }
    };
    var decodes: [8]Decodes = undefined;
    var threads: [8]std.Thread = undefined;
    {
        // They share the files: all of them have ended before anybody returns.
        var started: usize = 0;
        defer for (threads[0..started]) |thread| thread.join();
        for (&decodes, &threads, 0..) |*one, *thread, i| {
            one.* = .{ .files = &files, .seed = testing.random_seed +% i };
            thread.* = try std.Thread.spawn(.{}, Decodes.run, .{one});
            started += 1;
        }
    }
    for (decodes) |one| if (one.failed) |err| return err;
}
