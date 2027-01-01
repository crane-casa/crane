//! What a click activates is the first element from its target outward that has something to do with it, once its listeners have run (GitHub #2511): a button inside a link that does nothing leaves the
//! click to the link, as all browsers do, where HTML has each button end it (whatwg/html#10032).
const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;
const helpers = @import("edges_node_holders_helpers.zig");

/// What is in the link, whether that is in a form, what a listener does first, and what comes of it. The rows are those of Chrome 160 and Firefox 162, asked on January 1, 2027, where the two are one;
/// behind a `|` the one that the two differ in, Chrome's first.
const script =
    \\const rows = [
    \\  ['<button id=t>x</button>', , , 'followed'], ['<button type=button id=t>x</button>', 1, , 'followed'], ['<button id=t>x</button>', 1, , 'submitted'], ['<button type=reset id=t>x</button>', 1, , 'reset'],
    \\  ['<input type=submit id=t>', 1, , 'submitted'], ['<input type=submit id=t>', , , 'followed'], ['<input type=image id=t>', 1, , 'submitted'], ['<input type=image id=t>', , , 'followed'],
    \\  ['<button disabled><span id=t>x</span></button>', , , 'followed'], ['<button disabled><span id=t>x</span></button>', 1, , 'followed'], // Firefox: nothing in a form
    \\  ['<button popovertarget=pop id=t>x</button>', , , 'popover followed'], ['<button command=show-popover commandfor=pop id=t>x</button>', , , 'command popover followed'], ['<button command=show-popover commandfor=pop id=t>x</button>', 1, , 'followed'], ['<button type=button command=show-popover commandfor=pop id=t>x</button>', 1, , 'command popover followed'], // Firefox: no popover in the last
    \\  ['<button command=--mine commandfor=pop id=t>x</button>', , , 'command followed'],
    \\  ['<input type=text id=t>', , , 'followed'], ['<input type=file id=t>', , , 'followed'], ['<input type=color id=t>', , , 'followed'], ['<input type=range id=t>', , , 'followed'],
    \\  ['<input type=checkbox id=t>', , , 'checked'], ['<input type=radio checked id=t>', , , 'checked'],
    \\  ['<label id=t><input type=checkbox id=c>x</label>', , , 'checked'], ['<label id=t>x</label>', , , 'followed'], ['<label id=t><input type=checkbox disabled>x</label>', , , 'followed'], // Chrome: nothing
    \\  ['<label for=c><button type=button id=t>x</button></label><input type=checkbox id=c>', , , 'nothing'], ['<label id=t>x<button type=button id=c>y</button></label>', , , 'nothing'], // Chrome: followed
    \\  ['<details id=dt><summary id=t>x</summary></details>', , , 'open'], ['<details id=dt><summary><button id=t>x</button></summary></details>', , , 'followed'], ['<summary id=t>x</summary>', , , 'followed'],
    \\  ['<select id=t><option>x</select>', , , 'followed'], ['<span id=t>x</span>', , , 'followed'],
    \\  // What a listener does counts, and one that prevents it ends it all.
    \\  ['<button id=t>x</button>', , (e) => e.preventDefault(), 'nothing'], ['<button id=t>x</button>', 1, (e) => e.preventDefault(), 'nothing'], ['<input type=checkbox id=t>', , (e) => e.preventDefault(), 'nothing'],
    \\  ['<button popovertarget=pop id=t>x</button>', , (e) => e.preventDefault(), 'nothing'], ['<button id=t>x</button>', 1, (e) => { t.type = 'button'; }, 'followed'], ['<button type=button id=t>x</button>', 1, (e) => { t.type = 'submit'; }, 'submitted'],
    \\  ['<button id=t>x</button>', , () => l.removeAttribute('href'), 'nothing'], ['<a id=inner><span id=t>x</span></a>', , () => { inner.href = '#inner'; }, 'inner'], ['<a id=inner href="#inner"><span id=t>x</span></a>', , () => inner.removeAttribute('href'), 'followed'],
    \\  ['<label id=lb><span id=t>x</span></label><input type=checkbox id=c>', , () => { lb.htmlFor = 'c'; }, 'checked'], ['<label id=lb for=c><span id=t>x</span></label><input type=checkbox id=c>', , () => { lb.htmlFor = ''; }, 'followed'],
    \\  ['<button id=t>x</button>', , () => t.remove(), 'followed'],
    \\];
    \\const wrong = [];
    \\for (const [markup, form, listener, want] of rows) {
    \\  history.replaceState(null, '', '/page'); const said = [];
    \\  document.body.innerHTML = `${form ? '<form id=fo>' : ''}<a id=l href="#nav"></a>${form ? '</form>' : ''}<div popover id=pop>p</div>`;
    \\  // (No parser puts a link into one.)
    \\  const inside = document.createElement('div'); inside.innerHTML = markup; l.append(...inside.childNodes);
    \\  if (form) { fo.onsubmit = (e) => { e.preventDefault(); said.push('submitted'); }; fo.onreset = () => said.push('reset'); }
    \\  pop.addEventListener('command', () => said.push('command')); if (listener) t.addEventListener('click', listener);
    \\  const target = t; target.click();
    \\  if (window.pop.matches(':popover-open')) { said.push('popover'); pop.hidePopover(); } if (target.checked || window.c?.checked) said.push('checked'); if (window.dt?.open) said.push('open');
    \\  if (location.hash === '#inner') said.push('inner'); if (location.hash === '#nav') said.push('followed');
    \\  if ((said.join(' ') || 'nothing') !== want) wrong.push(`${markup}${form ? ' in a form' : ''}${listener ? ' ' + listener : ''}: ${said.join(' ') || 'nothing'}, not ${want}`);
    \\}
    \\globalThis.answer = wrong.join('\n');
;

fn rows() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    const url = "https://click.test/page";
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    try (browser.current_context orelse return error.NoPage).loadHTML("<!doctype html><body>", .{ .base_url = url });
    const page: helpers.Page = .{ .browser = browser };
    try page.run(script);
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("", answer);
}

test "a click is for the first element around it that has something to do with it (GitHub #2511)" {
    try helpers.onFreshThread(rows);
}

/// A behavior may take away what is around its element, and have the memory given back: the way outward goes on from nothing that is gone.
fn goes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.said = [];
        \\for (let i = 0; i < 20; i++) {
        \\  document.body.innerHTML = '<div id=box><a href="#nav"><button command=--mine commandfor=pop id=t>x</button></a></div><div id=pop></div>';
        \\  pop.addEventListener('command', () => { box.remove(); collectNow(); said.push(i); });
        \\  t.click();
        \\}
    );
    const said = try page.evaluate("said.length + ' ' + !!document.querySelector('a')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("20 false", said);
}

test "what a click's first behavior takes away is not gone on with (GitHub #2511)" {
    try helpers.onFreshThread(goes);
}
