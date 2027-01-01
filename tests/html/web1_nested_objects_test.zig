//! What is inside an object is for who cannot show the object: an embed and an object there are loaded when the one around them falls back to them, and not before (HTML 4.8.6 and 4.8.7; GitHub #2493).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn nested() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const expect = struct {
        /// Which elements have had their load event since the last time, and how many frames there are.
        fn expect(its: helpers.Page, want: []const u8, source: []const u8) !void {
            try its.run(source);
            try loop_settle.settle(its.browser);
            const said = try its.evaluate("loaded.sort().join(' ') + ' | ' + length");
            defer testing.allocator.free(said);
            errdefer std.debug.print("after {s}\n", .{source});
            try testing.expectEqualStrings(want, said);
            try its.run("loaded.length = 0;");
        }
    }.expect;
    try page.run(
        \\globalThis.loaded = []; document.addEventListener('load', (e) => { if (e.target.id) loaded.push(e.target.id); }, true); globalThis.put = (markup) => { document.body.innerHTML = markup; };
        \\globalThis.there = 'data:text/html,there'; globalThis.none = 'data:application/x-nobody-knows,x'; globalThis.picture = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
    );
    // The one around them shows its own, and nothing in it is asked for.
    try expect(page, "outer | 1", "put(`<object id=outer data='${there}'><embed id=e src='${there}'><div><object id=o data='${there}'></object></div></object>`)");
    // And then it has nothing to show.
    try expect(page, "e o | 2", "outer.removeAttribute('data')");
    // One of a type that nobody shows, one without an address, and one in another.
    try expect(page, "e o | 2", "put(`<object data='${none}'><embed id=e src='${there}'><object id=o data='${there}'><embed id=not src='${there}'></object></object>`)");
    try expect(page, "e | 1", "put(`<object><object data='${none}'><embed id=e src='${there}'></object></object>`)");
    // One that shows a picture.
    try expect(page, "p | 0", "put(`<object id=p data='${picture}'><embed id=e src='${there}'></object>`)");
    // What is taken out of it is its own again.
    try expect(page, "e | 1", "document.body.append(e)");
    // One whose resource fails after a while: what is in it is loaded once, and the window's load event waits for that.
    try page.run("put('<iframe id=f>'); globalThis.said = []; f.onload = () => said.push('load'); f.srcdoc = `<object data='http://127.0.0.1:1/' onerror='parent.said.push(\"error\")'><embed src='${there}' onload='parent.said.push(\"embed\")'></object>`;");
    try loop_settle.settle(page.browser);
    const said = try page.evaluate("said.join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("error embed load", said);
    try page.run("loaded.length = 0;");
    // Nothing is loaded of a script.
    try expect(page, " | 0", "put('<embed id=e src=\"javascript:1\">')");
}

test "what is in an object is loaded once the object falls back to it (GitHub #2493)" {
    try helpers.onFreshThread(nested);
}
