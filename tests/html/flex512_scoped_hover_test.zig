//! The rules of an element are written down for the next ones with the same names and the same elements above them (dom.style.match_sharing). One for the pointer is asked
//! of each for itself. But a rule of an `@scope` for a ::before was asked otherwise then: by its selector alone, which names a `:scope` that is nothing outside of the scope.
//! So an element that the pointer was on lost its ::before when a class changed somewhere above it, and got it back when the pointer left and came again. Or, where another rule
//! had made the ::before of the element that was written down, it was not asked at all.
const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const user_input = html.user_input;

fn hovered() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>p { display: inline-block; margin: 0 } @scope (.a) { :scope > .x:hover::before { content: "yyyy" } } .y:nth-child(2n)::before { content: "x" } @scope (.a) { .y:hover::before { content: "yyyy" } } .on p { color: rgb(1, 2, 3) }</style>';
        \\document.body.innerHTML = '<section class=a>' + '<p class=x>word</p>'.repeat(20) + '</section><section class=a>' + '<p class=y>word</p>'.repeat(20) + '</section>';
        \\globalThis.sections = document.querySelectorAll('section'); globalThis.width = (e) => e.getBoundingClientRect().width;
        \\globalThis.toggle = () => { for (const section of sections) { section.classList.toggle('on'); section.clientHeight; } }; toggle(); toggle();
        \\globalThis.plain = width(sections[0].firstChild);
        \\globalThis.look = (when) => {
        \\  for (const e of document.querySelectorAll('p')) {
        \\    const has = e.matches(':hover') ? 4 : e.className === 'y' && [...e.parentNode.children].indexOf(e) % 2 ? 1 : 0;
        \\    if (Math.abs(width(e) - plain - 8 * has) > 0.01) throw new Error(when + ': ' + e.className + [...e.parentNode.children].indexOf(e) + (e.matches(':hover') ? ' hovered' : '') + ' is wider by ' + (width(e) - plain));
        \\  }
        \\};
    );
    const document = page.browser.current_context.?.document_instance.?;
    var pointer = user_input.Pointer{};
    for ([_][]const u8{ "x", "y" }) |name| for ([_]usize{ 3, 6, 9, 14, 20 }) |k| {
        var buffer: [64]u8 = undefined;
        const target = (try dom.selector_matching.querySelector(document, try std.fmt.bufPrint(&buffer, ".{s}:nth-child({d})", .{ name, k }))) orelse return error.NoElement;
        user_input.pointerMove(&pointer, target, .{});
        try page.run("look('at first')");
        for (0..3) |_| try page.run("toggle(); look('after a change above')");
    };
}

test "an element under the pointer keeps the ::before that a rule of a scope makes when a class changes above it" {
    try helpers.onFreshThread(hovered);
}
