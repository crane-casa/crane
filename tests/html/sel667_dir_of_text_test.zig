//! A text far inside of an element whose direction is by its text changes: what the sheets reach from it by :dir() has another style too (GitHub #717, met by the picture of WPT
//! css/selectors/dir-selector-auto-direction-change-001.html, which Chrome, Firefox and Safari pass).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>:dir(ltr) + #next { color: rgb(1, 2, 3) } #around:has(:dir(rtl)) { color: rgb(4, 5, 6) }</style>';
        \\document.body.innerHTML = '<div id=around><div dir=auto style="display: none"><div><div id=inner>\u0631\u0633\u0645\u064a\u0629</div></div></div><p id=next></p></div>';
        \\globalThis.said = () => ['next', 'around'].map((id) => getComputedStyle(document.getElementById(id)).color).join(' ');
        \\globalThis.all = () => {
        \\  const lines = [said()], inner = document.getElementById('inner');
        \\  inner.firstChild.data = 'LTR'; lines.push(said());
        \\  inner.firstChild.data = '\u05d0'; lines.push(said());
        \\  inner.firstChild.replaceWith('b'); lines.push(said());
        \\  inner.prepend('\u05d0'); lines.push(said());
        \\  return lines.join('\n');
        \\};
    );
    const answer = try page.evaluate("all()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\rgb(4, 5, 6) rgb(4, 5, 6)
        \\rgb(1, 2, 3) rgb(0, 0, 0)
        \\rgb(4, 5, 6) rgb(4, 5, 6)
        \\rgb(1, 2, 3) rgb(0, 0, 0)
        \\rgb(4, 5, 6) rgb(4, 5, 6)
    , answer);
}

test "a text that turns the direction of an element around it reaches what :dir() reaches from there" {
    try helpers.onFreshThread(answers);
}
