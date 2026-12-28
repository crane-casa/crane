//! The kinds of layout that a page rarely has, through the whole engine: grid lanes, run-ins, baselines that a style names, and boxes whose decoration is cloned. In Ahem at 10 px on lines of 20; each
//! number is worked out from the text, and the pictures of the web platform tests are the picture's own gate.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn stand() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.cssText = 'margin: 0; font: 10px/20px Ahem';
        \\globalThis.said = [];
        \\const put = (html) => { document.body.innerHTML = `<div id=d style="width: 210px">${html}</div>`;
        \\  said.push([...d.querySelectorAll('[id]')].map((one) => one.id + '=' + [...one.getClientRects()].map((r) => [r.x, r.y, r.width, r.height].join()).join('+')).join(' ') + ' ' + d.offsetHeight); };
        \\const lanes = 'display: grid-lanes; gap: 10px; grid-template-columns: 100px 100px';
        \\// Each goes to the track that is filled least (CSS Grid 3 4.4), and is as wide as that.
        \\put(`<div style="${lanes}"><div id=a style="height: 30px"></div><div id=b style="height: 10px"></div><div id=c style="height: 30px"></div><div id=e style="height: 10px"></div></div>`);
        \\// One over both tracks is below all that is in either.
        \\put(`<div style="${lanes}"><div id=a style="height: 30px"></div><div id=b style="height: 10px"></div><div id=c style="height: 20px; grid-column: span 2"></div></div>`);
        \\// With rows alone the lanes go across.
        \\put('<div style="display: grid-lanes; gap: 10px; grid-template-rows: 20px 20px"><div id=a style="width: 30px"></div><div id=b style="width: 10px"></div><div id=c style="width: 40px"></div></div>');
        \\// A run-in begins the block behind it; one with a block in it is a block itself (CSS 2.1 of 2009, 9.2.3).
        \\put('<div id=a style="display: run-in">AA</div><div id=b>BB</div>');
        \\put('<div id=a style="display: run-in"><div>AA</div></div><div id=b>BB</div>');
        \\put('<div id=a style="display: run-in">AA<div style="display: run-in"></div></div><div id=b>BB</div>');
        \\// The middle of small letters is on the middle of the large ones beside them (CSS Inline 3 3.2).
        \\put('<div style="font-size: 20px">X<span id=a style="font-size: 10px; alignment-baseline: central">X</span></div>');
        \\// A cloned decoration is on each line, and in each column (CSS Fragmentation 3 5.4).
        \\put('<div style="width: 100px"><span id=a style="box-decoration-break: clone; padding: 0 10px 0 5px">XXX XXXXX XX</span></div>');
        \\put('<div style="columns: 2; column-gap: 0; column-fill: auto; width: 100px; height: 100px"><div id=a style="padding: 5px 0; border: solid; border-width: 10px 0; -webkit-box-decoration-break: clone"><div id=b style="height: 140px"></div></div></div>');
        \\// A picture is as large as the part of it that `object-view-box` says (CSS Images 5 3.1), and all of it for one that has no area.
        \\const drawn = (more) => `<canvas id=a width=100 height=60 style="display: block; ${more}"></canvas>`;
        \\put(drawn('object-view-box: inset(10px 20px 10px 30px)'));
        \\put(drawn('object-view-box: xywh(10px 0 50% 100%); width: 100px'));
        \\put(drawn('object-view-box: inset(0 50%)'));
        \\// A justified line has as much more room behind each ideograph as behind another, and none behind its last one (CSS Text 3 6.4); between letters where `text-justify` says so.
        \\const places = (style, text, ...which) => {
        \\  document.body.innerHTML = `<div id=a style="width: 95px; text-align: justify; ${style}">${text}</div>`;
        \\  const range = document.createRange();
        \\  said.push(which.map((i) => { range.setStart(a.firstChild, i); range.setEnd(a.firstChild, i + 1); const r = range.getBoundingClientRect(); return [r.x, r.y, r.width].join(); }).join(' '));
        \\};
        \\// How many spaces a tab takes is what the element around it says, and how wide one is the block (CSS Text 3 4.2).
        \\put('<div style="white-space: pre; tab-size: 2"><span style="tab-size: 4; font-size: 5px">\t<b id=a style="font: inherit">X</b></span></div>');
        \\places('', '\u6587\u5B57'.repeat(6), 0, 8, 9);
        \\places('text-justify: inter-word', '\u6587\u5B57'.repeat(6), 0, 8, 9);
        \\places('text-justify: inter-character', 'XXX XXXXX XXXX', 0, 3, 8, 10);
    );
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\a=0,0,100,30 b=110,0,100,10 c=110,20,100,30 e=0,40,100,10 50
        \\a=0,0,100,30 b=110,0,100,10 c=0,40,210,20 60
        \\a=0,0,30,20 b=0,30,10,20 c=20,30,40,20 50
        \\a=0,5,20,10 b=0,0,210,20 20
        \\a=0,0,210,20 b=0,20,210,20 40
        \\a=0,0,210,20 b=0,20,210,20 40
        \\a=20,5,10,10 20
        \\a=0,5,45,10+0,25,95,10 40
        \\a=0,0,50,100+50,0,50,100 b=0,15,50,70+50,15,50,70 100
        \\a=0,0,50,40 40
        \\a=0,0,100,120 120
        \\a=0,0,100,60 60
        \\a=40,9,5,5 22
        \\0,5,10.625 85,5,10 0,25,10
        \\0,5,10 80,5,10 0,25,10
        \\0,5,10.625 31.875,5,10.625 85,5,10 0,25,10
    , said);
}

test "grid lanes, run-ins, baselines by name and cloned decorations stand where the text has them" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(stand);
}
