//! AVIF pictures (GitHub #171): the pixels are Chrome's for every form that a
//! file can have, an `<img>` of a cut or damaged file is broken where Chrome's
//! is, and no file ends the process, leaves memory behind or shows what somebody
//! else's memory held.
//!
//! The fixtures, how each was made and how Chrome was asked:
//! tests/platform/fixtures/avif/README.md.

const std = @import("std");
const platform = @import("platform");
const checks = @import("img171_picture_checks.zig");
const instruction_count = @import("instruction_count");

const testing = std.testing;
const limits = checks.limits;

const avif: checks.Format = .{ .mime = "image/avif", .dir = "tests/platform/fixtures/avif", .extension = "avif" };

const fixtures = [_][]const u8{
    // 8 bits a sample: colours shared by four pixels, by two and by none, and
    // none at all; an odd size, one pixel, and tiles inside the AV1 data.
    "420",
    "422",
    "444",
    "grey",
    "420-129x70",
    "420-1x1",
    "tiles",
    // 10 and 12.
    "420-10",
    "422-10",
    "444-10",
    "grey-10",
    "420-12",
    "422-12",
    "444-12",
    "grey-12",
    // Black at 16, and each matrix; the last four are not libyuv's.
    "limited",
    "limited-10",
    "grey-limited",
    "bt709",
    "bt709-limited",
    "bt2020",
    "bt2020-limited",
    "smpte240",
    "ycgco",
    "lossless",
    "identity-10",
    // The file says nothing of its colours, so the AV1 data do.
    "no-colors",
    // Opacity, in a picture of its own, and colours that were multiplied with it.
    "alpha",
    "alpha-10",
    "alpha-12",
    "alpha-grey",
    "alpha-premultiplied",
    // Pictures of tiles that are pictures: some reach over the edge.
    "grid",
    "grid-444",
    "grid-alpha",
    // Turned, mirrored and cut; a cut in the middle is not made.
    "turned-1",
    "turned-2",
    "turned-3",
    "mirrored-0",
    "mirrored-1",
    "turned-mirrored",
    "cut",
    "cut-turned",
    "cut-inside",
    // The first frame of a sequence, the last of the layers of a picture, and
    // what else a file or an encoder may add.
    "sequence",
    "sequence-alpha",
    "layers",
    "extended",
    "grain",
};

test "the platform decodes image/avif and says so" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try testing.expect(platform.imageMimeTypeSupported(.from("image/avif")));
}

test "each kind of AVIF file has the pixels that Chrome gives for it" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    for (fixtures) |name| try avif.expectPixels(name, 0);
}

test "an AVIF that is cut or damaged is broken where Chrome's <img> is, and else has the size that Chrome's has" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try checks.expectChromesAnswers(avif, @embedFile("fixtures/avif/chrome-answers.txt"));
}

test "an AVIF whose data end early has its size and nothing drawn, unless what is missing is after the first frame" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    // Where the size is there: once the boxes are, or, where they say nothing of
    // the colours, 64 bytes of the coded picture. And where the picture is.
    for ([_]struct { []const u8, usize, usize }{
        .{ "420", 267, 483 },
        .{ "no-colors", 339, 483 },
        .{ "alpha", 422, 801 },
        .{ "grid", 0, 1556 },
        .{ "sequence", 993, 0 },
    }) |file| {
        const bytes = try avif.read(file[0]);
        defer testing.allocator.free(bytes);
        const whole = try avif.decode(testing.allocator, bytes, limits);
        defer testing.allocator.free(whole.pixels.slice());
        var there: ?usize = null;
        var drawn: ?usize = null;
        for (0..bytes.len + 1) |cut| {
            errdefer std.debug.print("{s} cut at {d} of {d}\n", .{ file[0], cut, bytes.len });
            const image = avif.decode(testing.allocator, bytes[0..cut], limits) catch |err| {
                try testing.expectEqual(error.Corrupt, err);
                try testing.expectEqual(null, there);
                continue;
            };
            defer testing.allocator.free(image.pixels.slice());
            if (there == null) there = cut;
            switch (image.status) {
                .complete => {
                    if (drawn == null) drawn = cut;
                    try testing.expect(!image.empty);
                    try testing.expectEqualSlices(u8, whole.pixels.slice(), image.pixels.slice());
                },
                .truncated => {
                    try testing.expectEqual(null, drawn);
                    try testing.expect(image.empty);
                    for (image.pixels.slice()) |sample| try testing.expectEqual(0, sample);
                },
                .corrupt => return error.TestUnexpectedResult,
            }
        }
        if (file[1] != 0) try testing.expectEqual(file[1], there.?);
        if (file[2] != 0) try testing.expectEqual(file[2], drawn.?) else try testing.expect(drawn.? < bytes.len);
    }
}

test "an AVIF whose picture is damaged has its size, says that it is corrupt, and has nothing drawn" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    for ([_][]const u8{ "420", "alpha", "grid" }) |name| {
        const bytes = try avif.read(name);
        defer testing.allocator.free(bytes);
        const whole = try avif.metadata(bytes, limits);
        // The coded picture begins with a temporal delimiter and the header of its
        // sequence, without which there is no picture.
        const at = std.mem.indexOf(u8, bytes, "\x12\x00\x0a").?;
        @memset(bytes[at..][0..40], 0xff);
        const image = try avif.decode(testing.allocator, bytes, limits);
        defer testing.allocator.free(image.pixels.slice());
        try testing.expectEqual(whole.width, image.width);
        try testing.expectEqual(platform.ImageDecodeStatus.corrupt, image.status);
        try testing.expect(image.empty);
        for (image.pixels.slice()) |sample| try testing.expectEqual(0, sample);
    }
}

test "the header and the pixels of an AVIF agree, and nothing of an earlier use of the memory shows, whole, cut and damaged" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    for ([_][]const u8{ "420-1x1", "alpha", "444-10", "cut-turned", "grid", "sequence" }) |name| {
        const bytes = try avif.read(name);
        defer testing.allocator.free(bytes);
        errdefer std.debug.print("the fixture is {s}\n", .{name});
        try testing.expectEqual(.complete, try checks.expectSound(avif, bytes, limits));
        // Each byte of the boxes, and every seventh of the coded pictures.
        const coded = std.mem.indexOf(u8, bytes, "mdat").?;
        var at: usize = 0;
        while (at < bytes.len) : (at += if (at < coded) 1 else 7) {
            errdefer std.debug.print("at {d}\n", .{at});
            _ = try checks.expectSound(avif, bytes[0..at], limits);
            bytes[at] ^= 0xff;
            defer bytes[at] ^= 0xff;
            _ = try checks.expectSound(avif, bytes, .{ .max_dimension = 1 << 12, .max_pixels = 1 << 18 });
        }
    }
}

test "an AVIF larger than the limits is refused before any memory is asked for" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    // A header of a few hundred bytes that asks for four gigabytes.
    const bytes = try avif.read("420");
    defer testing.allocator.free(bytes);
    const size = std.mem.indexOf(u8, bytes, "ispe").? + 8;
    std.mem.writeInt(u32, bytes[size..][0..4], 1 << 15, .big);
    std.mem.writeInt(u32, bytes[size + 4 ..][0..4], 1 << 13, .big);
    try testing.expectError(error.TooLarge, avif.metadata(bytes, limits));
    var counted: testing.FailingAllocator = .init(testing.allocator, .{});
    try testing.expectError(error.TooLarge, avif.decode(counted.allocator(), bytes, limits));
    // What the boxes say, and no picture.
    try testing.expect(counted.allocated_bytes < 64 * 1024);
    try testing.expectEqual(counted.allocated_bytes, counted.freed_bytes);
    const small = try avif.read("turned-1");
    defer testing.allocator.free(small);
    try testing.expectError(error.TooLarge, avif.decode(testing.allocator, small, .{ .max_dimension = 36, .max_pixels = 1 << 20 }));
    try testing.expectError(error.TooLarge, avif.metadata(small, .{ .max_dimension = 37, .max_pixels = 37 * 23 - 1 }));
    const image = try avif.decode(testing.allocator, small, .{ .max_dimension = 37, .max_pixels = 37 * 23 });
    testing.allocator.free(image.pixels.slice());
}

/// What the header walk of `count` brands and as many `meta` boxes costs, where
/// the last brand but one asks for a box that the file has not.
fn brandsAndBoxes(count: usize) !u64 {
    const allocator = testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(allocator);
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(16 + 4 * (count + 2)), .big);
    try bytes.appendSlice(allocator, &len);
    try bytes.appendSlice(allocator, "ftypnone\x00\x00\x00\x00");
    for (0..count) |_| try bytes.appendSlice(allocator, "none");
    try bytes.appendSlice(allocator, "avisavif");
    for (0..count) |_| try bytes.appendSlice(allocator, "\x00\x00\x00\x08meta");
    var counter: instruction_count.Counter = try .start();
    defer counter.deinit();
    try testing.expectError(error.Corrupt, avif.metadata(bytes.items, limits));
    return counter.read();
}

test "the header of an AVIF costs what its bytes do, not its brands times its boxes" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    _ = try brandsAndBoxes(100);
    const few = try brandsAndBoxes(1000);
    const many = try brandsAndBoxes(8000);
    // Eight times as many bytes; each brand for each box would be 64 times as much.
    try testing.expect(many < 20 * few);
}

test "each allocation of an AVIF's decode that fails is an OutOfMemory, with nothing left behind" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    for ([_][]const u8{ "420-1x1", "444-12", "alpha", "grey-10", "no-colors", "cut-turned", "sequence-alpha", "layers" }) |name| {
        errdefer std.debug.print("the fixture is {s}\n", .{name});
        const bytes = try avif.read(name);
        defer testing.allocator.free(bytes);
        // The library's own memory comes from the caller's allocator too: more
        // than the picture's one block and the lists of what the file says.
        try testing.expect(try checks.sweepAllocations(avif, bytes) > 10);
    }
}

test "mutated AVIF files: 6,000 of them" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try checks.mutate(avif, &.{ "420", "420-1x1", "422-10", "444-12", "grey", "lossless", "alpha", "alpha-10", "grid", "cut-turned", "sequence", "sequence-alpha", "layers", "extended", "no-colors", "grain" }, 6000);
}

test "eight threads decode AVIF files at once" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var files: [6][]u8 = undefined;
    for ([_][]const u8{ "420", "alpha", "444-10", "grid", "sequence", "grain" }, 0..) |name, i| files[i] = try avif.read(name);
    defer for (files) |file| testing.allocator.free(file);
    const Decodes = struct {
        files: []const []const u8,
        seed: u64,
        failed: ?anyerror = null,

        fn run(self: *@This()) void {
            _ = checks.mutateFiles(avif, self.files, 150, self.seed) catch |err| {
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
