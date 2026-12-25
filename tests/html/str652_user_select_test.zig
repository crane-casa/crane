//! The text of a selection leaves out what `user-select: none` is on, and what is below that: CSS UI 4, 6.1, an `auto` whose parent's
//! used value is `none` is `none`. Below `user-select: text` in it the text is there again (GitHub #1181).
//!
//! The answers are Chrome for Testing 160.0.8195.19's and Firefox 162's (wpt-results/lanes/str652/richtext-evidence/userselect.txt and
//! userselect2.txt).

const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn below() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<div id=none style="user-select: none">none <b id=b>under <i id=i>it</i></b> <span id=text style="user-select: text">text <u id=u>in</u></span><p id=p>a <a id=a>block</a></p><div style="user-select: text"><p id=back>text again</p></div></div><p id=out>out</p>`;
        \\globalThis.say = id => { getSelection().selectAllChildren(document.getElementById(id)); return id + ' ' + JSON.stringify(String(getSelection())); };
    );
    // (The text is gone over from the nearest block around the selection on, so it is a block in there that asks for what is
    // around it.)
    const got = try page.evaluate("['b', 'i', 'text', 'u', 'p', 'a', 'back', 'out'].map(say).join(', ')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("b \"\", i \"\", text \"text in\", u \"in\", p \"\", a \"\", back \"text again\", out \"out\"", got);
}

test "the text of a selection in an element below user-select: none is empty" {
    try helpers.onFreshThread(below);
}
