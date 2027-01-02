//! A box that `offset-path` or `translate` moves, when something in its container changes and the box itself does not (GitHub #2332). By Motion Path 1 a path is in the box that contains the element, so
//! where the element is seen hangs on how large that one is and on where the element stands in it. Each page is changed after its places were read, and then says what the same page says that begins so.
//!
//! Of the page of the issue the two are the same in Chrome 159, Firefox 162 and Safari 27.3, each with a number of its own (154, 206 and 154 are the last `scrollHeight`). Of the 1,540 changes here each
//! of them leaves some boxes where the old container had them, with columns and without: 216 in Chrome, 116 in Firefox, 96 in Safari. None is left here.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const script =
    \\globalThis.said = [];
    \\const says = (d) => { const b = d.querySelector('.p').getBoundingClientRect(), o = d.getBoundingClientRect(); return [d.scrollHeight, d.scrollWidth, d.offsetHeight, b.x - o.x, b.y - o.y, b.width, b.height].map((v) => Math.round(v * 100) / 100).join(' '); };
    \\const moves = { none: '', circle: 'offset-path: circle(20px)', ray: 'offset-path: ray(45deg closest-side); offset-distance: 50%', box: 'offset-path: border-box; offset-distance: 30%', padding: 'offset-path: padding-box; offset-distance: 60%',
    \\  inset: 'offset-path: inset(10%) content-box; offset-distance: 40%', position: 'offset-path: ray(90deg); offset-position: 70% 80%; offset-distance: 9px', auto: 'offset-path: ray(90deg); offset-position: auto; offset-distance: 9px', path: 'offset-path: path("M 0 0 L 40 90"); offset-distance: 100%', translate: 'translate: 10% 20%', perspective: 'transform: perspective(300px) rotateY(30deg)' };
    \\const boxes = { img: `<img class=p width=60 height=30>`, block: '<div class=p style="width:60px;height:30px">', line: '<span class=p style="display:inline-block;width:60px;height:30px"></span>', out: '<div style="height:40px;overflow:hidden"><div class=p style="position:absolute;width:60px;height:30px"></div></div>', deep: '<section><p style="margin:0"><span class=p style="display:inline-block;width:60px;height:30px"></span></p></section>' };
    \\const around = { columns: 'columns:3 40px;width:200px', plain: 'width:200px', high: 'width:200px;height:120px', flex: 'display:flex;flex-direction:column;width:200px' };
    \\const changes = { before: (d) => d.firstChild.style.paddingTop = '7px', after: (d) => d.lastChild.style.height = '90px', wide: (d) => d.style.width = '260px', padding: (d) => d.style.padding = '5px 9px 13px 2px', border: (d) => d.style.borderWidth = '3px 8px', radius: (d) => d.style.borderRadius = '50px', nothing: (d) => d.firstChild.style.color = 'red' };
    \\const make = (a, b, m) => { const h = document.createElement('div'); h.innerHTML = `<div style="position:relative;overflow:hidden;border:1px solid;${around[a]}"><div style="height:12px"></div>${boxes[b]}<div style="height:15px"></div></div>`; const d = h.firstChild; d.querySelector('.p').style.cssText += ';' + moves[m]; document.body.append(h); return d; };
    \\globalThis.count = 0;
    \\// A third of them all, by `turn`: each run takes another.
    \\for (const a in around) for (const b in boxes) for (const m in moves) for (const c in changes) {
    \\  if (turn++ % 3) continue;
    \\  const d = make(a, b, m), was = says(d); changes[c](d); const now = says(d); d.parentNode.remove();
    \\  const e = make(a, b, m); changes[c](e); const anew = says(e); e.parentNode.remove(); count++;
    \\  if (now !== anew) said.push(`${a} ${b} ${m} ${c}: was ${was}, now ${now}, anew ${anew}`);
    \\}
;

fn exercise() !void {
    // (Where nobody lays a page out there is no place to be of.)
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const turn = std.testing.random_seed % 3;
    try page.run(switch (turn) {
        0 => "globalThis.turn = 0;",
        1 => "globalThis.turn = 1;",
        else => "globalThis.turn = 2;",
    });
    try page.run(script);
    const said = try page.evaluate("count + ' ' + said.length + '\\n' + said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(if (turn == 0) "514 0\n" else "513 0\n", said);
    // The page of the issue. (A debug build holds each layout to one of the whole page.)
    try page.run(
        \\document.body.innerHTML = `<div id=d style="columns:3 40px;display:inline-block;overflow:hidden;width:200px"><li id=l></li><img id=i src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'%3E%3C/svg%3E" style="offset-path:circle(20px)"></div>`;
        \\d.scrollHeight; globalThis.over = false; i.onload = () => { d.scrollHeight; l.style.color = 'red'; d.scrollHeight; l.style.paddingTop = '1px'; globalThis.now = d.scrollHeight; d.style.display = 'none'; d.scrollHeight; d.style.display = 'inline-block'; globalThis.anew = d.scrollHeight; over = true; };
    );
    const waiting: give_up.Deadline = .default();
    while (true) {
        const over = try page.evaluate("over");
        defer testing.allocator.free(over);
        if (std.mem.eql(u8, over, "true")) break;
        if (!waiting.on("the picture")) return error.TimedOut;
        _ = try page.browser.runEventLoopBlocking(1);
    }
    const both = try page.evaluate("now === anew");
    defer testing.allocator.free(both);
    try testing.expectEqualStrings("true", both);
}

test "a box on a path in its container is where that has it, whatever changed in the container alone" {
    try helpers.onFreshThread(exercise);
}
