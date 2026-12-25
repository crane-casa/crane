//! A fieldset is laid out as a block or, on a line, as an inline-block, whatever table part its `display` names (HTML 15.3.12: the property "is expected to act" as
//! `inline-block` or `flow-root`, which "does not change the computed value"). What is in it may be in a flex or a grid container.
//!
//! The rows are the same in Chrome 160 and Firefox 162 (WPT html/rendering/non-replaced-elements/the-fieldset-and-legend-elements/fieldset-display.html).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn displays() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const blocks = ['block', 'flow-root', 'list-item', 'table', 'table-row-group', 'table-header-group', 'table-footer-group', 'table-row', 'table-cell', 'table-column', 'table-column-group', 'table-caption'];
        \\const atomic = ['inline', 'inline-block', 'inline-table'], wrong = [], n = (v) => Math.round(v * 10) / 10;
        \\document.body.innerHTML = '<style>fieldset { margin: 0; padding: 0; border: 1px solid } .p { width: 400px; font: 16px/20px Arial } b { display: block; width: 40px }</style><div class=p id=p></div>';
        \\const say = (e) => { const r = e.getBoundingClientRect(), at = p.getBoundingClientRect(), c = getComputedStyle(e); return [n(r.left - at.left), n(r.top - at.top), n(r.width), n(r.height), n(at.height), c.width, c.display].join(' '); };
        \\p.innerHTML = 'a <fieldset><b>x</b><b>y</b></fieldset> b'; const field = p.querySelector('fieldset');
        // One after the other on one element, so that each follows the last one, and each in a page of its own.
        \\for (const fresh of [false, true]) for (const [values, want] of [[blocks, '0 20 400 42 82 398px'], [atomic, '13.3 0 42 42 42 40px'], [['flex'], '0 20 400 22 62 398px'], [['inline-grid'], '13.3 0 42 42 42 40px']]) for (const value of values) {
        \\  let e = field; if (fresh) { p.innerHTML = `a <fieldset style="display: ${value}"><b>x</b><b>y</b></fieldset> b`; e = p.querySelector('fieldset'); } else e.style.display = value;
        \\  const got = say(e); if (got !== `${want} ${value}`) wrong.push(`${fresh ? 'new' : 'changed'}: ${got}, not ${want} ${value}`); }
        // Beside an element that is not one, with the same computed style.
        \\p.innerHTML = '<style>.q { display: inline; margin: 0; padding: 0; border: 1px solid; min-width: 0 }</style><section class=q>x<b>y</b></section><fieldset class=q style="min-inline-size: 0">x<b>y</b></fieldset>';
        \\const [span, last] = [p.querySelector('section'), p.querySelector('fieldset')].map((e) => getComputedStyle(e).width); if (span !== 'auto' || last !== '40px') wrong.push(`beside: ${span} ${last}`);
        \\globalThis.said = wrong.join('\n') || 'ok';
    );
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a fieldset is a block or an inline-block, whatever part of a table its display names, and says that part" {
    try helpers.onFreshThread(displays);
}
