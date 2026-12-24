//! Lane bind621 (GitHub #621): `form.elements`, `select.options` - the [SameObject] objects an element's impl keeps
//! itself - are answered by the binding from where the impl keeps them (codegen writer.zig, impl_kept_same_object;
//! engines/v8 direct_members.zig answerKept). (`el.attributes`, `table.rows` and `row.cells` were of them while they had an
//! instance: node650_kept_children_test.zig, ins653_kept_element_lists_test.zig. What a page's read of one links is nothing;
//! an isolated world's is an instance still.)
//!
//! Each was 780 to 800 instructions and Chrome's 340 to 440: every read ran the generic getter. And the owner's edge to a collection was
//! drawn twice, in a slot of the impl's own and in the attribute's (dom.same_object_cache.KeptCollection).
//!
//! - each read of one that is made is answered once, outside the DOM-algorithm bracket;
//! - an owner and its collection are linked once, by the read that made it;
//! - the object, and what script wrote on it, stay the owner's through a collection of garbage; and the object alone keeps its owner.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\document.body.insertAdjacentHTML('beforeend', `<form id=owner><input name=a><select id=one multiple><option selected>1<option>2</select></form><fieldset id=set><input name=b></fieldset>
    \\<table id=tab><thead><tr><td>h<tbody id=group><tr id=row><td>1<td>2</table>`);
    \\for (const id of ['owner', 'one', 'set', 'tab', 'group', 'row']) globalThis[id] = document.getElementById(id);
    \\'ok'
;

const Member = struct { of: []const u8, attribute: []const u8, length: []const u8 };
const members = linked ++ with_no_instance;
const linked = [_]Member{
    .{ .of = "owner", .attribute = "elements", .length = "2" },
    .{ .of = "set", .attribute = "elements", .length = "1" },
    .{ .of = "one", .attribute = "options", .length = "2" },
    .{ .of = "one", .attribute = "selectedOptions", .length = "1" },
};
const with_no_instance = [_]Member{
    .{ .of = "tab", .attribute = "rows", .length = "2" },
    .{ .of = "tab", .attribute = "tBodies", .length = "1" },
    .{ .of = "group", .attribute = "rows", .length = "1" },
    .{ .of = "row", .attribute = "cells", .length = "2" },
};

test "the read that makes a collection links it to its owner, once, and each read after it is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (linked) |member| {
        errdefer std.debug.print("read: {s}.{s}\n", .{ member.of, member.attribute });
        const links = try fixture.counter("same_object_links");
        try fixture.expectOk("globalThis.kept = " ++ member.of ++ "." ++ member.attribute ++ "; 'ok'");
        try testing.expectEqual(links + 1, try fixture.counter("same_object_links"));
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (" ++ member.of ++ "." ++ member.attribute ++ " === kept) k++;"));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
        try testing.expectEqual(links + 1, try fixture.counter("same_object_links"));
        try fixture.expectOk("kept.length === " ++ member.length ++ " ? 'ok' : 'length ' + kept.length");
    }
}

test "an owner's collection is the same object, with what script wrote on it, for as long as script has either" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (members) |member| try fixture.expectOk(member.of ++ "." ++ member.attribute ++ ".mark = '" ++ member.of ++ "'; 'ok'");
    // Owners nothing but their collection holds.
    try fixture.expectOk(
        \\globalThis.alone = [['form', 'elements'], ['fieldset', 'elements'], ['select', 'options'], ['select', 'selectedOptions'], ['table', 'rows'], ['table', 'tBodies'], ['tbody', 'rows'], ['tr', 'cells']]
        \\  .map(([tag, attribute]) => { const e = document.createElement(tag); e[attribute].mark = tag; return e[attribute]; }); 'ok'
    );
    for (0..2) |_| {
        try fixture.collect();
        inline for (members) |member| {
            try fixture.expectOk(member.of ++ "." ++ member.attribute ++ ".mark === '" ++ member.of ++ "' ? 'ok' : 'another " ++ member.of ++ "." ++ member.attribute ++ "'");
        }
        try fixture.expectOk("alone.every((list) => typeof list.mark === 'string' && list.length === 0) ? 'ok' : 'an owner is gone'");
    }
}

test "a collection made before script had its owner is the owner's when script reads it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    // The labels of the accessibility tree and a form's submission read collections natively; script's first read finds one made.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], form = document.createElement('form'); form.innerHTML = '<select name=s><option selected value=v>x</select>'; document.body.append(form);
        \\  if (new FormData(form).get('s') !== 'v' || !form.checkValidity()) bad.push('the entry list');
        \\  const select = form.querySelector('select'), first = select.options;
        \\  if (select.options !== first || first.length !== 1 || first[0].value !== 'v') bad.push('options');
        \\  select.append(new Option('y', 'w')); if (first.length !== 2 || select.options[1].value !== 'w') bad.push('options after a change');
        \\  form.remove(); if (form.elements !== form.elements || form.elements.length !== 1) bad.push('elements of a form taken out');
        \\  return bad.length === 0 ? 'ok' : bad.join('; ');
        \\})()
    );
}

test "an isolated world has collections of its own, each the same at every read, and the page never meets one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    // The page has some of them, with marks of its own; the others the world makes.
    inline for (members, 0..) |member, at| if (at % 2 == 0) try fixture.expectOk(member.of ++ "." ++ member.attribute ++ ".mark = 'page'; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_kept__", false);
    try Fixture.expectOkIn(world, "for (const id of ['owner', 'one', 'set', 'tab', 'group', 'row']) globalThis[id] = document.getElementById(id); 'ok'");
    inline for (members) |member| {
        errdefer std.debug.print("read: {s}.{s}\n", .{ member.of, member.attribute });
        const read = member.of ++ "." ++ member.attribute;
        try Fixture.expectOkIn(world, "globalThis.kept = " ++ read ++ "; kept.mark === undefined && kept.length === " ++ member.length ++ " ? (kept.mark = 'world', 'ok') : 'the page\\'s: ' + kept.mark + ', length ' + kept.length");
        const direct = if (counts) try fixture.counter("direct_member_calls") else 0;
        const entries = try fixture.bindingEntries();
        try Fixture.expectOkIn(world, comptime loopOf("if (" ++ read ++ " === kept) k++;"));
        if (!counts) continue;
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
    try fixture.collect();
    inline for (members, 0..) |member, at| {
        const read = member.of ++ "." ++ member.attribute;
        try Fixture.expectOkIn(world, read ++ ".mark === 'world' ? 'ok' : '" ++ read ++ " is another, ' + " ++ read ++ ".mark");
        try fixture.expectOk(read ++ ".mark === " ++ (if (at % 2 == 0) "'page'" else "undefined") ++ " ? 'ok' : '" ++ read ++ " is the world\\'s, ' + " ++ read ++ ".mark");
    }
}
