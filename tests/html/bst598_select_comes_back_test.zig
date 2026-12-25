//! Lane bst598 (GitHub #1270): a select that leaves the document and comes back before the page is measured has the width of the options that it has then.
//!
//! The layout keeps the box of a node that leaves and comes back, and hears what changed in it meanwhile: only of an element whose style was asked for, since
//! nothing else had a box (refcount.zig `mayHaveBoxes`; a list that a page builds before it puts it in is told to no layout, GitHub #1125). An option has no
//! style, and the box of its select is as wide as its label.
//!
//! Counted: what is built deep in a tree that is out of the document asks no element that it is in, where no select was laid out.
const std = @import("std");
const instruction_count = @import("instruction_count");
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
    \\  ['an option in a group whose style a script asked for', 'wider', (s) => s.querySelector('i').append('XXXXXXXXXXXX'), (s) => getComputedStyle(s.querySelector('optgroup')).color],
    \\].map(([what, want, change, first]) => {
    \\  const box = document.body.appendChild(document.createElement('div'));
    \\  box.innerHTML = '<select><option>X</option><option>XXXXX</option><optgroup label="Y"><option><i>x</i></option></optgroup></select>';
    \\  const s = box.firstChild, before = s.offsetWidth; first?.(s); box.remove(); change(s); document.body.append(box);
    \\  const now = s.offsetWidth, got = now > before ? 'wider' : now < before ? 'narrower' : 'same'; return got === want ? 'ok' : what + ': ' + got;
    \\}).join();
    \\said
;

fn comesBack() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(cases);
    defer std.testing.allocator.free(said);
    try std.testing.expectEqualStrings("ok,ok,ok,ok,ok,ok,ok,ok,ok,ok,ok", said);
}

test "a select that comes back is as wide as the options that it has then" {
    try helpers.onFreshThread(comesBack);
}

fn turn(page: helpers.Page, code: []const u8) void {
    page.run(code) catch @panic("a turn of the page's");
}

/// 200 turns of a node 4,000 deep in a tree that is out of the document, on a page that was measured or on one that was not.
fn turnsDeep(comptime measured: bool) !u64 {
    const page = try helpers.Page.open();
    defer page.close();
    // Something left the page since it was measured: its layout may have boxes of what is out of the document.
    try page.run(
        \\{ let at = document.createElement('div'); for (let i = 0; i < 4000; i++) at = at.appendChild(document.createElement('div')); globalThis.deep = at;
        \\const p = document.createElement('p'), gone = document.body.appendChild(document.createElement('div')); gone.innerHTML = '<b>x</b>';
        \\globalThis.turn = () => { for (let i = 0; i < 200; i++) { deep.append(p); p.remove(); } }; 
    ++ (if (measured) "document.body.offsetWidth; " else "") ++ "gone.remove(); turn(); }");
    return instruction_count.perCall(6, 3, turn, .{ page, "turn()" });
}

fn deepOutOfTheDocument() !void {
    // (A Debug build goes up from the node in both, to see that none is put into itself.)
    const without = try turnsDeep(false);
    const with = try turnsDeep(true);
    if (with > without + without / 4) std.debug.print("{d} instructions for 200 turns 4,000 deep where nothing was laid out, {d} where a page was\n", .{ without, with });
    try std.testing.expect(with <= without + without / 4);
}

test "a change deep in a tree that is out of the document asks no element that it is in, where no select was laid out" {
    // The audits go up from the node.
    const no_audit = @import("dom").node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    try helpers.onFreshThread(deepOutOfTheDocument);
}
