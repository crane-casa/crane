//! The marker beside a list item makes the item's first line as high as its letters need (CSS Lists 3 3.5): a list with large markers was as low as
//! one without, and what is behind it stood too high.
//!
//! Each row was asked of Chrome 160, Firefox 162 and Safari 27.3, in Ahem, whose letters are 0.8 above the baseline and 0.2 below. Firefox and Safari
//! give the line what the marker has above and below; Chrome leaves out what is below (36 for 40). An item that begins with a block has its marker
//! on no line here, as in Firefox; in Chrome and Safari it is on the block's.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn highLines() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const answer = try page.evaluate(
        \\(() => { try {
        \\document.head.innerHTML = `<style>body { margin: 0; font: 20px/1 Ahem } ul, ol { margin: 0; padding-left: 60px } .large li::marker { font-size: 40px } .small li::marker { font-size: 10px }
        \\  .word li::marker { content: "X"; font-size: 40px } .high { line-height: 30px } .in { list-style-position: inside } .none { list-style-type: none } .empty li::marker { content: ""; font-size: 40px } .off li::marker { content: none } .cut li { overflow: hidden }
        \\  .late li::marker { font-size: 10px; line-height: 60px }</style>`;
        \\const high = (list) => { const li = list.firstElementChild, r = document.createRange(); let at = '-'; const text = li.firstChild?.nodeType === 3 ? li.firstChild : li.firstChild?.firstChild;
        \\  if (text) { r.selectNodeContents(text); at = r.getBoundingClientRect().top - li.getBoundingClientRect().top; } return li.getBoundingClientRect().height + ' ' + at; };
        \\const off = [], is = (name, want, got) => { if (got !== want) off.push(name + ': ' + got + ' for ' + want); };
        \\for (const [source, want] of [
        \\  ['<ul><li>X</ul>', '20 0'], ['<ul class=large><li>X</ul>', '40 16'], ['<ol class=large><li>X</ol>', '40 16'], ['<ul class=small><li>X</ul>', '20 0'], ['<ul class=word><li>X</ul>', '40 16'],
        \\  ['<ul class="large high"><li>X</ul>', '36 11'], ['<ul class=large><li>X<br>X</ul>', '60 16'], ['<ul class=large><li><div>X</div></ul>', '20 0'], ['<ul class="large in"><li>X</ul>', '40 16'],
        \\  ['<ul class="large none"><li>X</ul>', '20 0'], ['<ul class="word none"><li>X</ul>', '40 16'], ['<ul class="large off"><li>X</ul>', '20 0'], ['<ul class="large cut"><li>X</ul>', '40 16'], ['<ul class=large><li></ul>', '40 -'],
        \\  ['<ul class=late><li>X</ul>', '60 17'], ['<ul class=empty><li>X</ul>', '20 0'],
        \\]) { document.body.innerHTML = source; is(source, want, high(document.body.firstChild)); }
        // The same list, whose markers become others.
        \\document.body.innerHTML = '<ul><li>X</ul><p id=p style="margin: 0">X</p>'; const list = document.querySelector('ul');
        \\for (const [name, want] of [['', '20 0'], ['large', '40 16'], ['large none', '20 0'], ['word none', '40 16'], ['small', '20 0'], ['large in', '40 16'], ['large', '40 16'], ['large off', '20 0'], ['word', '40 16'], ['empty', '20 0'], ['late', '60 17'], ['', '20 0']]) {
        \\  list.className = name; is('now ' + name, want, high(list)); is('behind ' + name, want.split(' ')[0], String(p.getBoundingClientRect().top)); }
        \\return off.join('\n') || 'ok'; } catch (e) { return String(e && e.stack || e); } })()
    );
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "the first line of a list item is as high as the marker beside it" {
    try helpers.onFreshThread(highLines);
}
