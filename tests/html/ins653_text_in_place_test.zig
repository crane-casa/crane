//! ins653 D20 (GitHub #653): the one Text a parent has takes the text textContent gives it, in
//! place, where nobody could tell it from a new one - with an engine and a style around it. The
//! conditions one by one: tests/dom/ins653_text_reuse_test.zig; the live parser, whose copy of the
//! text it wrote is no holder: tests/html/ins653_parser_live_text_test.zig.
//!
//! - A wrapper script holds, and a listener on the Text, are holders: script sees a new Text.
//! - An auto direction on an ancestor follows the new text.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn documentOf(page: helpers.Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

/// The one Text of the element `id`, as a reference its slab generation checks.
fn textOf(page: helpers.Page, id: []const u8) !dom.slot_helpers.NodeRef {
    const element = (try interfaces.Document.call_getElementById(documentOf(page), runtime.DOMString.initInterned(id))) orelse return error.NoElement;
    const text = dom.instance_bridge.getNodeBase(element).?.firstChild() orelse return error.NoText;
    return dom.slot_helpers.NodeRef.to(text).?;
}

fn holdersKeepTheirText() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<p id="free">a</p><p id="held">a</p><p id="heard">a</p>';
        \\globalThis.$ = (id) => document.getElementById(id);
        \\globalThis.kept = $('held').firstChild;
        \\$('heard').firstChild.addEventListener('ping', () => { globalThis.pinged = true; });
    );
    const free = try textOf(page, "free");
    const held = try textOf(page, "held");
    try page.run(
        \\for (const id of ['free', 'held', 'heard']) $(id).textContent = 'b';
        \\if ($('held').firstChild === kept) throw new Error('the held Text was written into');
        \\if (kept.data !== 'a' || kept.parentNode !== null) throw new Error('the held Text changed: ' + kept.data);
        \\$('heard').firstChild.dispatchEvent(new Event('ping'));
        \\if (globalThis.pinged) throw new Error('the new Text has the old one\'s listener');
        \\for (const id of ['free', 'held', 'heard']) if ($(id).textContent !== 'b' || $(id).childNodes.length !== 1) throw new Error(id + ': ' + $(id).innerHTML);
    );
    try std.testing.expect(free.is((try textOf(page, "free")).get().?));
    try std.testing.expect(!held.is((try textOf(page, "held")).get().?));
}

test "script that holds a Text, or listens to it, sees textContent make a new one" {
    try helpers.onFreshThread(holdersKeepTheirText);
}

fn autoDirectionFollows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id="outer" dir="auto"><p><b id="inner">abc</b></p><i id="beside">i</i></div>';
        \\globalThis.directionOf = (id) => getComputedStyle(document.getElementById(id)).direction;
        \\if (directionOf('outer') !== 'ltr' || directionOf('beside') !== 'ltr') throw new Error('before: ' + directionOf('outer'));
    );
    const text = try textOf(page, "inner");
    try page.run(
        \\document.getElementById('inner').textContent = '\u05d0\u05d1';
        \\for (const id of ['outer', 'inner', 'beside']) if (directionOf(id) !== 'rtl') throw new Error(id + ' stayed ' + directionOf(id));
        \\if (!document.getElementById('outer').matches(':dir(rtl)')) throw new Error(':dir(rtl)');
        \\document.getElementById('inner').textContent = 'abc';
        \\if (directionOf('outer') !== 'ltr') throw new Error('and back: ' + directionOf('outer'));
    );
    try std.testing.expect(text.is((try textOf(page, "inner")).get().?));
}

test "an ancestor's auto direction follows a text written in place" {
    try helpers.onFreshThread(autoDirectionFollows);
}
