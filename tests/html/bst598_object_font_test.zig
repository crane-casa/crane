//! What is in an object is shown once the object gives up its picture (HTML 15.4.1), and its texts have their web fonts then (GitHub #1717).
//!
//! A frame looks for the fonts of the elements whose style or whose text is another (GitHub #1332), and nothing in such an object has either: it is shown, and
//! that is all. So a face that only such a text names was never asked for. Chrome 160, Firefox 162 and Safari 27.3 ask for it.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// Each object has a text in a family of its own, whose face is none: it fails once it was asked for. `is(n)`: how that of object `n` stands. The faces come
/// when the pictures are there: until then an object shows its own contents.
const prelude =
    \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==';
    \\const families = [0, 1, 2, 3, 4], text = (n) => `<p style="font-family: F${n}">a text</p>`;
    \\globalThis.faces = () => { document.head.innerHTML = `<style>${families.map((n) => `@font-face { font-family: F${n}; src: url(data:font/ttf,${n}) }`).join(' ')}</style>`; };
    \\const is = (n) => [...document.fonts].find((f) => f.family === 'F' + n).status;
    \\
;

fn run(comptime begin: []const u8, comptime shown: []const u8, comptime change: []const u8, comptime given_up: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(prelude ++ begin ++ "globalThis.change = () => { " ++ change ++ " }; globalThis.all = () => families.map(is).join(' ');");
    try page.settle();
    try page.run("faces()");
    try page.settle();
    const first = try page.evaluate("all()");
    defer testing.allocator.free(first);
    try testing.expectEqualStrings(shown, first);
    try page.run("change()");
    try page.settle();
    const then = try page.evaluate("all()");
    defer testing.allocator.free(then);
    try testing.expectEqualStrings(given_up, then);
}

test "the text in an object has its web font once the object gives up its picture" {
    try helpers.onFreshThread(struct {
        fn ways() !void {
            // The first text is no object's. One of the objects keeps its picture.
            try run(
                "document.body.innerHTML = text(0) + [1, 2, 3, 4].map((n) => `<object data=\"${png}\">${text(n)}</object>`).join(''); const objects = document.querySelectorAll('object');\n",
                "error unloaded unloaded unloaded unloaded",
                "objects[0].data = 'http://['; objects[1].data = 'x-nobody:has-it'; objects[2].removeAttribute('data');",
                "error error error error unloaded",
            );
        }
    }.ways);
}

test "and so has the text that a slot in such an object shows" {
    try helpers.onFreshThread(struct {
        fn slotted() !void {
            try run(
                "document.body.innerHTML = text(0) + '<div>' + text(1) + '</div>' + text(2) + '<object data=\"' + png + '\">' + text(4) + '</object>' + text(3); const host = document.querySelector('div');\n" ++
                    "host.attachShadow({ mode: 'open' }).innerHTML = `<object data=\"${png}\"><slot></slot></object>`;\n",
                "error unloaded error error unloaded",
                "host.shadowRoot.firstChild.data = 'http://[';",
                "error error error error unloaded",
            );
        }
    }.slotted);
}
