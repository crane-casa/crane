//! Lane sel667 ([ruling sel667-1] B1d): a selector's namespace constraint -
//! a sheet's default namespace on every compound, a prefix's on a type
//! selector - is held as Infra's static string when it names one of the six
//! named namespaces, the string element_name.internNamespace gives every
//! element in that namespace, so the matcher compares the two by identity
//! and reads the bytes only for any other namespace (html.css declares the
//! HTML default namespace: every compound of the user agent sheet carries
//! it, and the 28-byte compare on every element was 4.0 M instructions of a
//! documentation page's restyle). Any other namespace keeps its own copy and
//! still matches by its bytes.
const std = @import("std");
const dom = @import("dom");
const infra = @import("infra");
const selector = @import("selector");
const testing = std.testing;

/// The namespace constraint of each rule's subject compound, in rule order.
fn namespaceUris(contents: *const dom.style.sheet.Contents, out: *std.ArrayList([]const u8)) !void {
    for (contents.rules.items) |*rule| {
        for (rule.complex.compound.simple_selectors) |*simple| switch (simple.*) {
            .NamespaceURI => |constraint| try out.append(testing.allocator, constraint.uri),
            else => {},
        };
    }
}

test "a named namespace a sheet declares is the interned namespace string" {
    const contents = try dom.style.sheet.Contents.parse(testing.allocator,
        \\@namespace url(http://www.w3.org/1999/xhtml);
        \\@namespace svg url(http://www.w3.org/2000/svg);
        \\@namespace m url(http://www.w3.org/1998/Math/MathML);
        \\@namespace x url(urn:x-sel667);
        \\div {}
        \\.a {}
        \\svg|circle {}
        \\m|mi {}
        \\x|foo {}
    , .{});
    defer contents.destroy();
    var uris: std.ArrayList([]const u8) = .empty;
    defer uris.deinit(testing.allocator);
    try namespaceUris(contents, &uris);
    try testing.expectEqual(@as(usize, 5), uris.items.len);
    const html: []const u8 = infra.namespaces.HTML_NAMESPACE;
    const svg: []const u8 = infra.namespaces.SVG_NAMESPACE;
    const mathml: []const u8 = infra.namespaces.MATHML_NAMESPACE;
    // The same bytes, and the same string.
    for (uris.items[0..2]) |uri| {
        try testing.expectEqualStrings(html, uri);
        try testing.expect(uri.ptr == html.ptr);
    }
    try testing.expectEqualStrings(svg, uris.items[2]);
    try testing.expect(uris.items[2].ptr == svg.ptr);
    try testing.expectEqualStrings(mathml, uris.items[3]);
    try testing.expect(uris.items[3].ptr == mathml.ptr);
    // Any other namespace: its own copy.
    try testing.expectEqualStrings("urn:x-sel667", uris.items[4]);
}

test "an interned namespace is the one element_name gives an element" {
    const contents = try dom.style.sheet.Contents.parse(testing.allocator,
        \\@namespace url(http://www.w3.org/1999/xhtml);
        \\p {}
    , .{});
    defer contents.destroy();
    var uris: std.ArrayList([]const u8) = .empty;
    defer uris.deinit(testing.allocator);
    try namespaceUris(contents, &uris);
    try testing.expectEqual(@as(usize, 1), uris.items.len);
    const element_ns = dom.element_data.internNamespace("http://www.w3.org/1999/xhtml") orelse return error.NotInterned;
    try testing.expect(uris.items[0].ptr == element_ns.ptr);
}

test "a selector parsed on its own interns a named namespace too" {
    const Resolver = struct {
        fn resolve(_: ?*const anyopaque, prefix: []const u8) ?[]const u8 {
            if (std.mem.eql(u8, prefix, "svg")) return "http://www.w3.org/2000/svg";
            return null;
        }
    };
    var list = try selector.parser.parseWithOptions(testing.allocator, "svg|rect", .{
        .namespaces = .{ .context = null, .resolve = Resolver.resolve },
    });
    defer list.deinit();
    const svg: []const u8 = infra.namespaces.SVG_NAMESPACE;
    var found = false;
    for (list.selectors[0].compound.simple_selectors) |*simple| switch (simple.*) {
        .NamespaceURI => |constraint| {
            try testing.expect(constraint.uri.ptr == svg.ptr);
            found = true;
        },
        else => {},
    };
    try testing.expect(found);
}
