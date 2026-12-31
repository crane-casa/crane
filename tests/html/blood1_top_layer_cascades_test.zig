//! What comes to the top layer or leaves it has another style, and so has what the sheets
//! reach from it: every other element of the page matches what it matched, under a parent that
//! is what it was, and its style is known (dom/style/matched_properties_cache.zig). An opening
//! and a closing of a modal dialog ran the cascade of each element of the page that was asked
//! for next.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const html = @import("html");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How many cascades the document has run: the lookups of its cache that found nothing.
fn cascades(page: helpers.Page) !u32 {
    const document = page.browser.current_context.?.document_instance.?;
    const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    return (engine.matched_properties orelse return error.NoCache).misses;
}

const kinds = 100;

/// A page of `kinds` paragraphs, each with rules of its own, and a dialog and a popover before
/// them. `read()` asks each for its style.
const page_script =
    \\let css = 'dialog { color: rgb(1, 1, 1); } dialog:modal { color: rgb(2, 2, 2); } [popover]:popover-open { color: rgb(3, 3, 3); }' +
    \\  'dialog:modal ~ #k7 { color: rgb(4, 4, 4); }';
    \\let html = '<dialog id="d">d</dialog><div id="p" popover="manual">p</div>';
    \\for (let i = 0; i < 100; i++) { css += `.k${i} { margin-left: ${i}px; }`; html += `<p id="k${i}" class="k${i}">${i}</p>`; }
    \\document.head.insertAdjacentHTML('beforeend', '<style>' + css + '</style>');
    \\document.body.innerHTML = html;
    \\globalThis.d = document.getElementById('d');
    \\globalThis.p = document.getElementById('p');
    \\globalThis.read = () => [...document.querySelectorAll('p')].map((e) => getComputedStyle(e).marginLeft).join();
    \\globalThis.first = read();
    \\globalThis.expect = (what, is, want) => { if (is !== want) throw new Error(what + ': ' + is); };
;

/// The most cascades that a change of the top layer takes: its element's, the backdrop's and
/// the paragraph's that the sheet reaches from it, and no other paragraph's.
const own = 5;

fn dialogOpensAndCloses() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_script);
    const before = try cascades(page);
    try testing.expect(before >= kinds);
    try page.run(
        \\d.showModal();
        \\expect('the paragraphs', read(), first);
        \\expect('open', getComputedStyle(d).color, 'rgb(2, 2, 2)');
        \\expect('beside the open one', getComputedStyle(k7).color, 'rgb(4, 4, 4)');
    );
    const opened = try cascades(page);
    try testing.expect(opened - before <= own);
    try page.run(
        \\d.close();
        \\expect('the paragraphs', read(), first);
        \\expect('closed', getComputedStyle(d).color, 'rgb(1, 1, 1)');
        \\expect('beside the closed one', getComputedStyle(k7).color, 'rgb(0, 0, 0)');
    );
    try testing.expect(try cascades(page) - opened <= own);
}

test "a modal dialog that opens and closes runs no cascade for the rest of the page" {
    try helpers.onFreshThread(dialogOpensAndCloses);
}

fn popoverOpensAndCloses() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_script);
    const before = try cascades(page);
    try page.run(
        \\p.showPopover();
        \\expect('the paragraphs', read(), first);
        \\expect('open', getComputedStyle(p).color, 'rgb(3, 3, 3)');
        \\p.hidePopover();
        \\expect('the paragraphs', read(), first);
        \\expect('closed', getComputedStyle(p).color, 'rgb(0, 0, 0)');
    );
    try testing.expect(try cascades(page) - before <= 2 * own);
}

test "a popover that opens and closes runs no cascade for the rest of the page" {
    try helpers.onFreshThread(popoverOpensAndCloses);
}

/// What is in the top layer is computed for it (CSS Position 4 section 3.1: an absolute or fixed
/// position, a block): the same rules make another style there than outside of it, and each
/// is known the second time.
fn sameDialogAgain() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_script ++
        \\document.head.insertAdjacentHTML('beforeend', '<style>#d { all: unset; display: inline; position: static; }</style>');
        \\globalThis.told = () => getComputedStyle(d).position + ' ' + getComputedStyle(d).display;
        \\globalThis.cycle = () => {
        \\  d.showModal();
        \\  const open = told();
        \\  d.close();
        \\  read();
        \\  return open;
        \\};
        \\globalThis.round = () => {
        \\  expect('in the top layer', cycle(), 'absolute block');
        \\  d.show(); expect('outside of it', told(), 'static inline'); d.close(); read();
        \\};
        \\round(); round();
    );
    const before = try cascades(page);
    try page.run(
        \\round();
    );
    try testing.expectEqual(before, try cascades(page));
}

test "a dialog that opens again has the style that it had in the top layer, and outside of it the other one" {
    try helpers.onFreshThread(sameDialogAgain);
}

/// Turns of the page until `condition` holds.
fn turnUntil(page: helpers.Page, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        try page.turn();
        const value = try page.evaluate(condition);
        defer testing.allocator.free(value);
        if (std.mem.eql(u8, value, "true")) return;
    }
    return error.ConditionNeverHeld;
}

/// (The `display-mode` that a media query asks for is another one while something is fullscreen, so
/// all sheets are asked again, and with them every style.)
fn fullscreenComesAndGoes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_script ++
        \\document.head.insertAdjacentHTML('beforeend', '<style>#p { display: block; position: static; } #p:fullscreen { color: rgb(5, 5, 5); }</style>');
        \\globalThis.changed = 0;
        \\document.onfullscreenchange = () => { changed++; };
        \\read(); getComputedStyle(p).color;
    );
    html.user_activation.notifyActivation(page.browser.current_context.?.document_instance.?);
    try page.run("p.requestFullscreen()");
    try turnUntil(page, "changed === 1 && document.fullscreenElement === p");
    try page.run(
        \\expect('the paragraphs', read(), first);
        \\// The user agent's own rules (Fullscreen 5.2), and the page's.
        \\expect('fullscreen', getComputedStyle(p).position + ' ' + getComputedStyle(p).color, 'fixed rgb(5, 5, 5)');
        \\document.exitFullscreen();
    );
    try turnUntil(page, "changed === 2 && document.fullscreenElement === null");
    try page.run(
        \\expect('the paragraphs', read(), first);
        \\expect('no more', getComputedStyle(p).position + ' ' + getComputedStyle(p).color, 'static rgb(0, 0, 0)');
    );
}

test "an element that goes fullscreen has the user agent's style and the page's for it, and what it had when it comes back" {
    try helpers.onFreshThread(fullscreenComesAndGoes);
}

/// What does hang on the top layer: each of these styles is another one while the dialog is
/// modal, a popover shows, and the one from before afterwards; what inherits from one of them too.
fn whatHangsOnIt() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.insertAdjacentHTML('beforeend', `<style>
        \\  #a:has(:modal) { color: rgb(1, 0, 0); } #a:has(:popover-open) { color: rgb(2, 0, 0); }
        \\  body:has(dialog:modal) #far { margin-left: 7px; }
        \\  dialog:not(:modal) { padding: 1px; } dialog:modal { padding: 2px; } dialog:modal > b { width: 9px; display: block; }
        \\  [popover]:popover-open + i { margin-top: 3px; }
        \\</style>`);
        \\document.body.innerHTML = '<div id=a><span id=in><u id=deep></u></span><dialog id=d open><b id=b></b></dialog><div id=p popover=manual></div><i id=i></i></div><p id=far></p>';
        \\globalThis.expect = (what, is, want) => { if (is !== want) throw new Error(what + ': ' + is); };
        \\const of = (e, name) => getComputedStyle(e)[name];
        \\// The user agent's `dialog:modal` is what makes it fixed.
        \\globalThis.all = () => [of(a, 'color'), of(deep, 'color'), of(far, 'marginLeft'), of(d, 'paddingTop'), of(d, 'position'), of(b, 'display'), of(i, 'marginTop')].join(' ');
        \\const closed = 'rgb(0, 0, 0) rgb(0, 0, 0) 0px 1px absolute inline 0px';
        \\const shown = 'rgb(2, 0, 0) rgb(2, 0, 0) 0px 1px absolute inline 3px';
        \\const modal = 'rgb(1, 0, 0) rgb(1, 0, 0) 7px 2px fixed block 0px';
        \\const both = 'rgb(2, 0, 0) rgb(2, 0, 0) 7px 2px fixed block 3px';
        \\for (let round = 0; round < 3; round++) {
        \\  expect('as it comes, ' + round, all(), closed);
        \\  p.showPopover(); expect('a popover, ' + round, all(), shown);
        \\  d.close(); d.showModal(); expect('and a dialog, ' + round, all(), both);
        \\  p.hidePopover(); expect('the dialog alone, ' + round, all(), modal);
        \\  d.close(); d.show();
        \\}
        \\expect('at the end', all(), closed);
    );
}

test "a style that hangs on the top layer is made anew when something comes to it and when it leaves" {
    try helpers.onFreshThread(whatHangsOnIt);
}

/// A dialog's own style attribute has its word on what the top layer does with it.
fn styleAttributeOfTheDialog() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.insertAdjacentHTML('beforeend', '<style>dialog { all: unset; overlay: auto; }</style>');
        \\document.body.innerHTML = '<dialog></dialog><dialog></dialog><dialog></dialog>';
        \\const expect = (what, is, want) => { if (is !== want) throw new Error(what + ': ' + is); };
        \\const told = (e) => getComputedStyle(e).position + ' ' + getComputedStyle(e).display;
        \\const ways = [['display: none', 'static none'], ['position: relative', 'absolute block'], ['display: contents', 'absolute block'], ['position: fixed; display: flex', 'fixed flex'], ['color: red', 'absolute block']];
        \\for (const [text, want] of ways) for (const e of document.querySelectorAll('dialog')) {
        \\  e.setAttribute('style', text); e.showModal(); expect(text, told(e), want); e.close();
        \\}
    );
}

test "a style attribute of a dialog in the top layer has its word on the position and the display" {
    try helpers.onFreshThread(styleAttributeOfTheDialog);
}
