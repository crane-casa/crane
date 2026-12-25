//! Lane bst598 (GitHub #1270): a select that leaves the document and comes back before the page is measured has the width of the options that it has then.
//!
//! The layout keeps the box of a node that leaves and comes back, and hears what changed in it meanwhile: only of an element whose style was asked for, since
//! nothing else had a box (refcount.zig `mayHaveBoxes`; a list that a page builds before it puts it in is told to no layout, GitHub #1125). An option has no
//! style, and the box of its select is as wide as its label.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

/// The select is measured, taken out, changed, put back and measured again: whether it is wider, narrower or the same. Chrome 160 and Firefox 162 have the
/// same answers.
const cases =
    \\globalThis.said = [
    \\  ['a text more', 'wider', (s) => s.options[0].append('XXXXXXXXXXXX')],
    \\  ['a text that is longer', 'wider', (s) => { s.options[0].firstChild.data = 'XXXXXXXXXXXX'; }],
    \\  ['a text less', 'narrower', (s) => s.options[1].firstChild.remove()],
    \\  ['an element in an option', 'wider', (s) => { s.options[0].innerHTML = '<b>XXXXXXXXXXXX</b>'; }],
    \\  ['a text in an element in an option', 'wider', (s) => s.querySelector('i').append('XXXXXXXXXXXX')],
    \\  ['a label', 'wider', (s) => { s.options[0].label = 'XXXXXXXXXXXX'; }],
    \\  ['an option more', 'wider', (s) => s.append(new Option('XXXXXXXXXXXX'))],
    \\  ['an option more in a group', 'wider', (s) => s.querySelector('optgroup').append(new Option('XXXXXXXXXXXX'))],
    \\  ['a group\'s label', 'same', (s) => { s.querySelector('optgroup').label = 'XXXXXXXXXXXX'; }],
    \\  ['nothing', 'same', () => {}],
    \\].map(([what, want, change]) => {
    \\  const box = document.body.appendChild(document.createElement('div'));
    \\  box.innerHTML = '<select><option>X</option><option>XXXXX</option><optgroup label="Y"><option><i>x</i></option></optgroup></select>';
    \\  const s = box.firstChild, before = s.offsetWidth; box.remove(); change(s); document.body.append(box);
    \\  const now = s.offsetWidth, got = now > before ? 'wider' : now < before ? 'narrower' : 'same'; return got === want ? 'ok' : what + ': ' + got;
    \\}).join();
    \\said
;

fn comesBack() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(cases);
    defer std.testing.allocator.free(said);
    try std.testing.expectEqualStrings("ok,ok,ok,ok,ok,ok,ok,ok,ok,ok", said);
}

test "a select that comes back is as wide as the options that it has then" {
    try helpers.onFreshThread(comesBack);
}
