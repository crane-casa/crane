//! An element that is given an address that cannot be parsed shows no picture any more, and is as large as one that never had one (GitHub #1641). A
//! Debug build compares each layout in part with a whole one, and ends where the two differ.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// The picture is 4 by 2.
const prelude =
    \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==', bad = 'http://[';
    \\document.head.innerHTML = '<style>input { padding: 0; border: 0; margin: 0 }</style>';
    \\const size = (e) => e.offsetWidth + 'x' + e.offsetHeight, sizes = (l) => [...l].map(size).join(' ');
    \\
;

/// Each element of `with`, where `$` is an address, first with the picture's, has the size in the end of one that never had another than `bad`.
fn addresses(comptime with: []const []const u8, comptime change: []const []const u8, comptime shown: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    comptime var markup: []const u8 = "";
    comptime var changes: []const u8 = "";
    inline for (with, change) |one, how| {
        markup = markup ++ "'" ++ one ++ "', ";
        changes = changes ++ how ++ ", ";
    }
    try page.run(prelude ++
        "const all = [" ++ markup ++ "], change = [" ++ changes ++ "];\n" ++
        \\document.body.innerHTML = `<div>${all.map((m) => m.replace('$', png)).join('')}</div><div>${all.map((m) => m.replace('$', bad)).join('')}</div>`;
        \\const [changed, fresh] = document.body.children, seen = (d) => d.querySelectorAll(':is(img, input, video)');
        \\globalThis.first = () => { const said = sizes(seen(changed)); [...changed.children].forEach((e, i) => change[i](e)); sizes(seen(changed)); return said; };
        \\globalThis.then = () => sizes(seen(changed)) === sizes(seen(fresh)) ? 'the same' : `${sizes(seen(changed))}, and not ${sizes(seen(fresh))}`;
    );
    try page.settle();
    const first = try page.evaluate("first()");
    defer testing.allocator.free(first);
    try testing.expectEqualStrings(shown, first);
    try page.settle();
    const then = try page.evaluate("then()");
    defer testing.allocator.free(then);
    try testing.expectEqualStrings("the same", then);
}

test "an image button and a video whose address cannot be parsed any more have no picture's size" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try addresses(
                &.{ "<input type=image src=\"$\">", "<video poster=\"$\"></video>" },
                &.{ "(e) => { e.src = bad; }", "(e) => { e.poster = bad; }" },
                "4x2 4x2",
            );
        }
    }.run);
}

test "nor has an image button whose address is empty from now on, or gone" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            const button = "<input type=image src=\"$\">";
            try addresses(
                &.{ button, button, button },
                &.{ "(e) => { e.src = ''; }", "(e) => { e.removeAttribute('src'); }", "(e) => { e.type = 'text'; e.removeAttribute('src'); e.type = 'image'; }" },
                "4x2 4x2 4x2",
            );
        }
    }.run);
}

test "nor has an image, whose size a script read before its picture was given up" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try addresses(
                &.{ "<img src=\"$\">", "<img alt=x src=\"$\">", "<picture><source srcset=\"$\"><img></picture>" },
                &.{ "(e) => { e.src = bad; }", "(e) => { e.src = bad; }", "(e) => { e.firstChild.srcset = bad; }" },
                "4x2 4x2 4x2",
            );
        }
    }.run);
}
