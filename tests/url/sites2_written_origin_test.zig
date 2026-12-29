//! The origin that a URL's text begins with is told without a parse (plain_url_parser.writtenOrigin), where it is as the serializer writes it. Held to what
//! a parse and the origin's serialization say, over texts of every kind.

const std = @import("std");
const testing = std.testing;
const url = @import("url");
const basic_parser = url.parser.basic_url_parser;
const url_origin = url.origin;
const writtenOrigin = basic_parser.plain_url_parser.writtenOrigin;

/// "null" for what is no URL, or has an opaque origin.
fn byParse(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var record = basic_parser.parse(allocator, text, null) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return allocator.dupe(u8, "null"),
    };
    defer record.deinit();
    var origin = url_origin.getOrigin(allocator, &record) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return allocator.dupe(u8, "null"),
    };
    defer origin.deinit(allocator);
    return origin.serialize(allocator);
}

/// Whether it was told without a parse.
fn check(text: []const u8) !bool {
    const written = writtenOrigin(text) orelse return false;
    const parsed = try byParse(testing.allocator, text);
    defer testing.allocator.free(parsed);
    testing.expectEqualStrings(parsed, written) catch |err| {
        std.debug.print("{s}\n", .{text});
        return err;
    };
    return true;
}

test "what most URLs and origins are is told without a parse, and nothing that a parse has to decide" {
    for ([_][]const u8{
        "https://example.com",                 "https://example.com/",             "http://a.b-c.test:8080/x?y#z", "wss://a.test?q",     "ws://a.test:65535#f",
        "http://127.0.0.1:8000/%zz/\t \x01?<", "https://a.test./x",                "https://1a.test/",             "https://a..b/",      "http://a.test:443/",
        "https://a.test:80/",                  "http://a.test/@user:pass@b.test/", "http://127.0.0.1",             "https://localhost/",
    }) |text| testing.expect(try check(text)) catch |err| {
        std.debug.print("not told: {s}\n", .{text});
        return err;
    };
    for ([_][]const u8{
        "",                      "null",               "https:",              "https://",             "https:///a.test/",  "https:/a.test/",        " https://a.test/",
        "HTTPS://a.test/",       "https://A.test/",    "https://a.test:443/", "http://a.test:80",     "http://a.test:/",   "http://a.test:08/",     "http://a.test:65536/",
        "http://a.test:999999",  "https://u@a.test/",  "https://a.test:1@b/", "https://a\t.test",     "https://a.test\\x", "https://xn--nxasmq6b/", "https://a.xn--/",
        "https://1.2.3/",        "https://1.2.3.256/", "https://0x7f.1/",     "https://a.1/",         "https://[::1]/",    "https://a_b.test/",     "https://a%41.test/",
        "ftp://a.test/",         "file:///a",          "httpss://a.test/",    "https://\u{e4}.test/", "http://01.2.3.4/",  "https://a.test:12ab/",  "data:,https://a.test",
        "blob:https://a.test/x", "wsss://a.test",      "https://a.test:8 0/",
    }) |text| testing.expect(writtenOrigin(text) == null) catch |err| {
        std.debug.print("told: {s}\n", .{text});
        return err;
    };
}

test "what is told is what a parse says, over texts by chance" {
    const seed = testing.random_seed;
    errdefer std.debug.print("seed {d}\n", .{seed});
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    const parts = [_][]const u8{ "http", "https", "ws", "wss", "://", "://", "://", ":", "/", "//", ".", ".", "a", "b", "test", "com", "xn--", "1", "0", "127.0.0.1", "8000", "443", "80", "65535", "65536", "@", "?", "#", "\\", "-", "_", "%", "%2e", "A", "\t", " ", "\u{e4}", "[", "]", "0x1" };
    var told: usize = 0;
    var buffer: [256]u8 = undefined;
    for (0..20_000) |_| {
        var writer: std.Io.Writer = .fixed(&buffer);
        if (random.uintLessThan(u8, 8) != 0) try writer.print("{s}://", .{parts[random.uintLessThan(usize, 4)]});
        for (0..random.uintAtMost(usize, 9)) |_| try writer.writeAll(parts[random.uintLessThan(usize, parts.len)]);
        if (try check(writer.buffered())) told += 1;
    }
    // (Many of them have nothing else than small letters, digits and dots before a "/".)
    try testing.expect(told > 1000);
}
