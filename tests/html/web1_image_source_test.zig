//! What an img says when its source goes, and when it never had one (GitHub #2502).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn sources() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const expect = struct {
        fn expect(its: helpers.Page, want: []const u8, source: []const u8) !void {
            const said = try its.evaluate(source);
            defer testing.allocator.free(said);
            errdefer std.debug.print("{s}\n", .{source});
            try testing.expectEqualStrings(want, said);
        }
    }.expect;
    try page.run(
        \\globalThis.heard = []; globalThis.make = (attributes, name) => { const img = new Image(); img.onload = () => heard.push(name + ' load'); img.onerror = () => heard.push(name + ' error'); for (const [key, value] of Object.entries(attributes)) img.setAttribute(key, value); return img; };
        \\globalThis.picture = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
        \\globalThis.one = make({ src: picture }, 'one'); globalThis.two = make({ srcset: picture }, 'two'); globalThis.three = make({ src: picture }, 'three');
    );
    try loop_settle.settle(page.browser);
    try expect(page, "one load, three load, two load", "heard.splice(0).sort().join(', ')");
    // The address goes with the source, in the same script.
    try expect(page, " true 0| true 0| true 0", "one.removeAttribute('src'); two.removeAttribute('srcset'); three.src = ''; [one, two, three].map((img) => [img.currentSrc, img.complete, img.naturalWidth].join(' ')).join('|')");
    try loop_settle.settle(page.browser);
    try expect(page, "three error", "heard.splice(0).sort().join(', ')");
    // An empty srcset is no source, and says nothing; one that has no candidate in it, or an empty src, is one that cannot be had.
    try page.run("make({ srcset: '' }, 'empty set'); make({ srcset: ',' }, 'a set of nothing'); make({ src: '' }, 'empty'); make({ src: '', srcset: '' }, 'both'); document.createElement('picture').append(make({}, 'in a picture'));");
    try loop_settle.settle(page.browser);
    try expect(page, "a set of nothing error, both error, empty error", "heard.splice(0).sort().join(', ')");
}

test "an img whose source goes has no address, and an empty srcset is no error (GitHub #2502)" {
    try helpers.onFreshThread(sources);
}
