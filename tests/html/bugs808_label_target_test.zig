//! HTML 4.10.4: a label does nothing with a click on interactive content
//! inside it (GitHub #869). It asked the event for its target once the
//! dispatch was over, which for a click in a shadow tree is the shadow host:
//! a click on a text area inside `<label for=c>` ticked the check box too.
const std = @import("std");
const engine = @import("engine");
const helpers = @import("edges_node_holders_helpers.zig");
const html = @import("html");

/// `root`: the document's body, a shadow root, and a shadow root whose label holds a slot. Each case: what is clicked, and how
/// often the check box is.
const setup =
    \\globalThis.clicks = 0;
    \\globalThis.build = (root, markup) => { root.innerHTML = markup; clicks = 0; root.querySelector('input').addEventListener('click', () => clicks++); };
    \\globalThis.shadowOf = parent => { const host = document.createElement('div'); parent.append(host); return host.attachShadow({ mode: 'open' }); };
    \\globalThis.roots = [document.body.appendChild(document.createElement('section')), shadowOf(document.body)];
    \\globalThis.cases = [
    \\  ['a text area in the label of another control', 0, root => { build(root, '<label for=c><textarea></textarea></label><input type=checkbox id=c>'); return root.querySelector('textarea'); }],
    \\  ['an element in a button in the label', 0, root => { build(root, '<label for=c><button type=button><b>b</b></button></label><input type=checkbox id=c>'); return root.querySelector('b'); }],
    \\  ['a control in its own label', 1, root => { build(root, '<label><input type=checkbox></label>'); return root.querySelector('input'); }],
    \\  ['the text of the label', 1, root => { build(root, '<label for=c><b>text</b></label><input type=checkbox id=c>'); return root.querySelector('b'); }],
    \\  ['a button in the shadow tree of an element in the label', 0, root => { build(root, '<label for=c><span></span></label><input type=checkbox id=c>'); const inner = root.querySelector('span').attachShadow({ mode: 'open' }); inner.innerHTML = '<button type=button>b</button>'; return inner.firstChild; }],
    \\  ['a slotted button', 0, root => { const parent = root.appendChild(document.createElement('div')); const inner = parent.attachShadow({ mode: 'open' }); build(inner, '<label for=c><slot></slot></label><input type=checkbox id=c>'); parent.innerHTML = '<button type=button>b</button>'; return parent.firstChild; }],
    \\  ['slotted text', 1, root => { const parent = root.appendChild(document.createElement('div')); const inner = parent.attachShadow({ mode: 'open' }); build(inner, '<label for=c><slot></slot></label><input type=checkbox id=c>'); parent.innerHTML = '<b>text</b>'; return parent.firstChild; }],
    \\];
    \\globalThis.wrong = [];
    \\globalThis.told = (i, r, how) => { const [name, want] = cases[i]; if (clicks !== want) wrong.push(`${name}, ${r ? 'in a shadow root' : 'in the document'}, ${how}: ${clicks} clicks, not ${want}`); };
;

fn labels() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    var pointer: html.user_input.Pointer = .{};
    for (0..7) |i| for (0..2) |r| {
        var buffer: [256]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "cases[{d}][2](roots[{d}]).click(); told({d}, {d}, 'by script');", .{ i, r, i, r }));
        const held = try page.browser.evaluateScript(try std.fmt.bufPrint(&buffer, "cases[{d}][2](roots[{d}])", .{ i, r }));
        defer held.release();
        const target = engine.convertToPlatformObject(realm, held.borrow()) orelse return error.NotAnElement;
        html.user_input.pointerMove(&pointer, target, .{});
        html.user_input.pointerDown(&pointer, 0, .{});
        html.user_input.pointerUp(&pointer, 0, .{});
        try page.run(try std.fmt.bufPrint(&buffer, "told({d}, {d}, 'by pointer');", .{ i, r }));
    };
    const text = try page.evaluate("wrong.join('\\n')");
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("", text);
}

test "a label clicks its control for a click on its text, and never for one on interactive content inside it, in any tree" {
    try helpers.onFreshThread(labels);
}
