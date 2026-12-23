//! An element with `overflow: auto`, `scroll` or `hidden` scrolls (CSSOM View 1; CSS Overflow 3 3.1; GitHub #640): its position, what
//! moves with its contents and what does not, scrollIntoView() through every scrolling box around an element, and the scroll events.
//! The values are Chrome 159's, Firefox 161's and Safari 27.3's, which agree on all of them but the fractions of a position.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// put(markup): what is on the page, its first element; r(element): its rectangle; pos(element): its scroll position.
const script =
    \\document.head.innerHTML = '<style>body{margin:0;height:3000px}.s{width:100px;height:100px;overflow:auto}.c{width:500px;height:500px}</style>';
    \\document.body.innerHTML = '<div id=h></div>';
    \\const H = document.getElementById('h'), round = v => Math.round(v * 100) / 100;
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.put = markup => { H.innerHTML = markup; return H.firstElementChild; };
    \\globalThis.r = e => { const b = e.getBoundingClientRect(); return [b.x, b.y, b.width, b.height].map(round).join(); };
    \\globalThis.pos = e => e.scrollLeft + ',' + e.scrollTop;
    \\globalThis.read = f => { try { return f().join(' | '); } catch (e) { return 'throws ' + e; } };
;

const Case = struct { []const u8, []const u8 };

fn check(cases: []const Case) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for (cases) |case| {
        const source, const expected = case;
        const code = try std.fmt.allocPrint(testing.allocator, "read(() => {{ {s} }})", .{source});
        defer testing.allocator.free(code);
        const got = try page.evaluate(code);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

const scroller = "const s = put('<div class=s><div class=c id=c><p id=a style=\"margin:0;padding-top:20px\"></p></div></div>'); ";

fn positions() !void {
    try check(&.{
        .{ scroller ++ "s.scrollTop = 50; s.scrollLeft = 30; return [pos(s), r($('a')), r(s), $('a').offsetTop, s.scrollWidth, s.scrollHeight]", "30,50 | -30,-50,500,20 | 0,0,100,100 | 0 | 500 | 500" },
        .{ scroller ++ "s.scrollTop = 10000; s.scrollLeft = 1e9; return [pos(s)]", "400,400" },
        .{ scroller ++ "s.scrollTop = 50; s.scrollTop = -5; return [pos(s)]", "0,0" },
        .{ scroller ++ "s.scrollTop = s.scrollLeft = 50; s.scrollTop = NaN; s.scrollLeft = Infinity; return [pos(s)]", "0,0" },
        // The methods, and what they leave as it is.
        .{ scroller ++ "s.scroll(20, 30); const a = pos(s); s.scrollBy(5, 5); const b = pos(s); s.scrollTo({ top: 7 }); return [a, b, pos(s)]", "20,30 | 25,35 | 25,7" },
        .{ scroller ++ "s.scroll(25, 7); s.scrollBy({ left: 3, top: -2, behavior: 'instant' }); const a = pos(s); s.scroll({ left: NaN }); return [a, pos(s)]", "28,5 | 0,5" },
        // Which elements do.
        .{ "return ['auto', 'scroll', 'hidden', 'clip', 'visible', 'hidden visible', 'clip visible'].map(o => { const s = put(`<div class=s style='overflow:${o}'><div class=c></div></div>`); s.scrollTop = 50; s.scrollLeft = 30; return pos(s); })", "30,50 | 30,50 | 30,50 | 0,0 | 0,0 | 30,50 | 0,0" },
        .{ "const s = put('<span style=\"overflow:auto\">x<br>y</span>'); s.scrollTop = 5; return [pos(s)]", "0,0" },
        // To the end of what there is: past its padding, and its borders.
        .{ "const s = put('<div class=s style=\"padding:10px;border:5px solid\"><div class=c id=c></div></div>'); s.scrollTop = s.scrollLeft = 1e4; return [pos(s), r($('c')), s.scrollWidth]", "400,400 | -385,-385,500,500 | 520" },
        .{ "const s = put('<div class=s style=\"position:relative\"><div id=a style=\"position:absolute;left:300px;top:400px;width:10px;height:10px\"></div></div>'); s.scrollTop = s.scrollLeft = 1e4; return [pos(s), r($('a'))]", "210,310 | 90,90,10,10" },
        // A right-to-left one, from its right side.
        .{ "const s = put('<div class=s dir=rtl><div class=c id=c></div></div>'); const a = r($('c')); s.scrollLeft = -50; const b = pos(s) + ' ' + r($('c')); s.scrollLeft = 50; const c = pos(s); s.scrollLeft = -1e4; return [a, b, c, pos(s)]", "-400,0,500,500 | -50,0 -350,0,500,500 | 0,0 | -400,0" },
        // In one another.
        .{ "const s = put('<div class=s><div class=c><div id=i class=s style=\"width:80px;height:80px;margin:10px\"><div class=c id=c></div></div></div></div>'); s.scrollTop = 5; $('i').scrollTop = 20; $('i').scrollLeft = 3; return [r($('i')), r($('c'))]", "10,5,80,80 | 7,-15,500,500" },
        // Text, and what stands on a line or is moved by its position.
        .{ "const s = put('<div class=s><span id=a>x</span><div class=c></div></div>'); const y = $('a').getBoundingClientRect().y; s.scrollTop = 5; const g = document.createRange(); g.selectNodeContents($('a')); return [y - $('a').getBoundingClientRect().y, y - g.getBoundingClientRect().y]", "5 | 5" },
        .{ "const s = put('<div class=s><div class=c><div id=a style=\"position:relative;top:30px;width:20px;height:20px\"></div></div></div>'); s.scrollTop = 5; return [r($('a'))]", "0,25,20,20" },
    });
}

test "an element scrolls to where scrollTop, scrollLeft, scroll(), scrollTo() and scrollBy() say, and its contents with it" {
    try helpers.onFreshThread(positions);
}

const placed =
    \\const s = put(`<div class=s><div class=c><b id=a style="position:absolute;top:10px;left:10px;width:5px;height:5px"></b><b id=n style="position:absolute;width:5px;height:5px"></b>
    \\<b id=f style="position:fixed;top:7px;left:8px;width:5px;height:5px"></b><p id=l style="position:relative;margin:0;top:10px;height:10px;width:10px"><b id=i style="position:absolute;top:1px;left:1px;width:5px;height:5px"></b></p></div></div>`);
    \\const all = () => ['a', 'n', 'f', 'l', 'i'].map(id => r($(id))).join(' ');
;

fn containers() !void {
    try check(&.{
        // An absolutely positioned box moves with the box that holds it, and one that holds none with the page.
        .{ placed ++ "s.scrollTop = 50; return [all()]", "10,10,5,5 0,0,5,5 8,7,5,5 0,-40,10,10 1,-39,5,5" },
        .{ placed ++ "s.scrollTop = 50; s.style.position = 'relative'; return [pos(s), all()]", "0,50 | 10,-40,5,5 0,-50,5,5 8,7,5,5 0,-40,10,10 1,-39,5,5" },
        // A fixed one with the box that has layout containment around it.
        .{ "const s = put('<div class=s><div class=c><div style=\"contain:layout;height:50px\"><b id=a style=\"position:fixed;top:7px;left:8px;width:5px;height:5px\"></b></div></div></div>'); s.scrollTop = 5; return [r($('a'))]", "8,2,5,5" },
        // The point under the pointer: what is scrolled away is not there, and what is out of the box is behind the page.
        .{ "const s = put('<div class=s><div class=c id=c><div id=x style=\"height:100px\"></div><div id=y style=\"height:100px\"></div><div id=z style=\"height:100px\"></div></div></div>'); const at = (x, y) => document.elementFromPoint(x, y).id; s.scrollTop = 150; const down = [[5, 5], [5, 49], [5, 51], [5, 99], [5, 101], [101, 5]].map(p => at(...p)).join(); s.scrollLeft = 450; return [down, at(5, 5), at(60, 60)]", "y,y,z,z,,h | y | z" },
        // An event in it says where it is in its target.
        .{ scroller ++ "s.scrollTop = 50; let g; $('c').onclick = e => g = [e.offsetX, e.offsetY, e.pageY]; $('c').dispatchEvent(new MouseEvent('click', { clientX: 5, clientY: 5 })); return g", "5 | 55 | 5" },
    });
}

test "what an element holds moves as it scrolls: the boxes whose containing block is in it, and no other" {
    try helpers.onFreshThread(containers);
}

fn kept() !void {
    try check(&.{
        // It is the element's for as long as it is on the page, and reads 0 while it has no box that scrolls.
        .{ scroller ++ "s.scrollTop = 50; s.style.display = 'none'; const a = pos(s); s.style.display = ''; return [a, pos(s)]", "0,0 | 0,50" },
        .{ scroller ++ "s.scrollTop = 50; s.style.overflow = 'visible'; const a = pos(s) + ' ' + r($('c')); s.style.overflow = 'hidden'; return [a, pos(s)]", "0,0 0,0,500,500 | 0,50" },
        .{ scroller ++ "s.scrollTop = 50; H.style.display = 'none'; H.offsetTop; H.style.display = ''; return [pos(s)]", "0,50" },
        .{ scroller ++ "s.scrollTop = 50; s.style.display = 'flex'; const a = pos(s); s.style.display = 'inline'; const b = pos(s); s.style.display = 'contents'; const c = pos(s); s.style.display = ''; return [a, b, c, pos(s)]", "0,50 | 0,0 | 0,0 | 0,50" },
        .{ scroller ++ "s.scrollTop = 50; s.innerHTML = '<div class=c></div>'; const a = pos(s); s.innerHTML = ''; const b = pos(s); s.innerHTML = '<div class=c></div>'; return [a, b, pos(s)]", "0,50 | 0,0 | 0,0" },
        // Contents that end sooner, and a box that shows more, move it, once it is asked for; it does not go back.
        .{ scroller ++ "s.scrollTop = 50; $('c').style.height = '120px'; const a = pos(s) + ' ' + r($('c')); $('c').style.height = '500px'; return [a, pos(s)]", "0,20 0,-20,500,120 | 0,20" },
        .{ scroller ++ "s.scrollTop = 50; $('c').style.height = '120px'; $('c').style.height = '500px'; return [pos(s)]", "0,50" },
        .{ scroller ++ "s.scrollTop = 50; s.style.height = '480px'; const a = pos(s); s.style.height = '100px'; return [a, pos(s)]", "0,20 | 0,20" },
        // Taken out of the page, itself or with what it is in, it begins again; moved with moveBefore() it goes on.
        .{ scroller ++ "s.scrollTop = 50; s.remove(); const a = pos(s); H.append(s); return [a, pos(s)]", "0,0 | 0,0" },
        .{ scroller ++ "s.scrollTop = 50; H.append(s); return [pos(s)]", "0,0" },
        .{ scroller ++ "s.scrollTop = 50; H.textContent = ''; H.append(s); return [pos(s)]", "0,0" },
        .{ "const p = put('<div><div class=s id=s><div class=c></div></div></div>'), s = $('s'); s.scrollTop = 50; p.remove(); H.append(p); return [pos(s)]", "0,0" },
        .{ "const p = put('<div><div class=s id=s><div class=c></div></div></div>'), s = $('s'); s.scrollTop = 50; H.moveBefore(s, null); const a = pos(s); p.remove(); return [a, pos(s)]", "0,50 | 0,50" },
        .{ scroller ++ "s.scrollTop = 50; H.moveBefore(s, null); s.remove(); H.append(s); return [pos(s)]", "0,0" },
        // Nothing is kept of what is asked for with no box there.
        .{ scroller ++ "s.style.display = 'none'; s.scrollTop = 50; s.style.display = ''; return [pos(s)]", "0,0" },
    });
}

test "an element keeps its scroll position while it is on the page, within what there is to scroll" {
    try helpers.onFreshThread(kept);
}

/// into(options, style): the scroll positions of the outer and the inner element and of the page, and where the target is then.
const into =
    \\const into = (options, style = '') => { scrollTo(0, 0);
    \\  put(`<div class=s id=o style="width:300px;height:300px;margin-top:2000px;border:7px solid;${style}"><div style="height:1000px"></div><div id=i class=s style="border:3px solid;padding:4px"><div style="height:400px;width:400px"></div><div id=t style="width:30px;height:20px;margin-left:300px"></div><div style="height:400px"></div></div><div style="height:1000px"></div></div>`);
    \\  (options == 'i' ? $('i') : $('t')).scrollIntoView(options == 'i' ? undefined : options); return [pos($('o')), pos($('i')), scrollX + ',' + scrollY, r($('t'))]; };
;

fn intoView() !void {
    try check(&.{
        .{ into ++ "return into()", "0,1003 | 226,404 | 0,2007 | 88,0,30,20" },
        .{ into ++ "return into(false)", "0,811 | 226,316 | 0,1539 | 88,748,30,20" },
        .{ into ++ "return into({ block: 'center', inline: 'center' })", "0,907 | 265,360 | 0,1773 | 49,374,30,20" },
        .{ into ++ "return into({ block: 'nearest', inline: 'nearest' })", "0,811 | 226,316 | 0,1539 | 88,748,30,20" },
        .{ into ++ "return into({ block: 'end', inline: 'end' })", "0,811 | 226,316 | 0,1539 | 88,748,30,20" },
        // One that only script scrolls is scrolled too, and one that nothing scrolls is not.
        .{ into ++ "return into(undefined, 'overflow:hidden')", "0,1003 | 226,404 | 0,2007 | 88,0,30,20" },
        .{ into ++ "return into(undefined, 'overflow:clip')", "0,0 | 226,404 | 0,3010 | 88,0,30,20" },
        // No further than the nearest one, where it is asked for (Chrome alone has it).
        .{ into ++ "return into({ container: 'nearest' })", "0,0 | 226,404 | 0,0 | 88,3010,30,20" },
        // Its own contents stay where they are.
        .{ into ++ "return into('i')", "0,1000 | 0,0 | 0,2007 | 314,407,30,20" },
        // What stands in no scrolling box but the page's.
        .{ "scrollTo(0, 0); const s = put('<div class=s><div class=c></div><b id=a style=\"position:absolute;top:900px;width:5px;height:5px\"></b></div>'); $('a').scrollIntoView(); return [pos(s), scrollY]", "0,0 | 900" },
        .{ "scrollTo(0, 0); const s = put('<div class=s style=\"scroll-padding:10px;position:relative\"><b id=a style=\"position:absolute;top:200px;width:9px;height:409px;scroll-margin:6px\"></b></div>'); $('a').scrollIntoView(); return [pos(s)]", "0,184" },
    });
}

test "scrollIntoView() scrolls every scrolling box around an element, the innermost first" {
    try helpers.onFreshThread(intoView);
}

fn framesIntoView() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script ++
        \\put('<div><div style="height:2000px"></div><div class=s id=o style="width:300px;height:300px"><div style="height:1000px"></div><iframe id=f style="border:3px solid;padding:4px;width:150px;height:120px"></iframe><div style="height:1000px"></div></div></div>');
        \\const w = $('f').contentWindow, d = w.document;
        \\d.body.innerHTML = '<div style="height:500px"></div><div id=i style="width:100px;height:60px;overflow:auto"><div style="height:200px"></div><p id=t style="margin:0;height:10px"></p><div style="height:300px"></div></div><div style="height:900px"></div>';
        \\d.body.style.margin = 0;
        \\globalThis.show = (id, options) => { const i = d.getElementById('i'); i.scrollTop = 0; w.scrollTo(0, 0); $('o').scrollTop = 0; scrollTo(0, 0);
        \\  d.getElementById(id).scrollIntoView(options); return [i.scrollTop, w.scrollY, $('o').scrollTop, scrollY].join(); };
    );
    try expect(page, "show('t')", "200,500,1007,2000");
    try expect(page, "show('t', { block: 'nearest' })", "150,440,827,1532");
    try expect(page, "show('i')", "0,500,1007,2000");
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "scrollIntoView() of an element in a frame scrolls what is around the frame too" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(framesIntoView);
}

fn events() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script ++
        \\globalThis.s = put('<div class=s><div class=c id=c><div id=i class=s><div class=c></div></div></div></div>'); globalThis.seen = [];
        \\for (const [name, target] of [['s', s], ['i', $('i')], ['document', document]]) for (const type of ['scroll', 'scrollend']) target.addEventListener(type, e => { if (e.eventPhase == 2) seen.push(name + ' ' + type + (e.bubbles ? ' bubbles' : '')); });
        \\s.scrollTop = 5; seen.push('set');
    );
    // In the next frame, at the element alone.
    try page.settle();
    try expect(page, "seen.splice(0).join()", "set,s scroll,s scrollend");
    try page.run("s.scrollTop = 5; s.scrollTo(0, 5); s.scrollBy(0, 0); s.scrollTop = -0; s.scrollTop = 5;");
    try page.settle();
    // (There and back is a scroll in each browser.)
    try expect(page, "seen.splice(0).join()", "s scroll,s scrollend");
    try page.run("s.scrollTop = 5; s.scrollTo(0, 5); s.scrollBy(0, 0);");
    try page.settle();
    try expect(page, "seen.splice(0).join()", "");
    try page.run("$('i').scrollTop = 3; s.scrollTop = 9; s.scrollTop = 10;");
    try page.settle();
    try expect(page, "seen.splice(0).sort().join()", "i scroll,i scrollend,s scroll,s scrollend");
    // Contents that end before where it is.
    try page.run("$('c').style.height = '101px';");
    try expect(page, "pos(s) + seen.join()", "0,1");
    try page.settle();
    try expect(page, "seen.splice(0).join()", "s scroll,s scrollend");
}

test "an element that is scrolled gets scroll and scrollend in the next frame, once each, and not for where it is already" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(events);
}

fn observed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script ++
        \\globalThis.s = put('<div class=s style="border:2px solid"><div style="height:300px"></div><div id=t style="height:40px;width:300px"></div><div style="height:300px"></div></div>'); globalThis.seen = [];
        \\const f = name => entries => { for (const e of entries) seen.push([name, e.isIntersecting, Math.round(e.intersectionRatio * 1000) / 1000, r({ getBoundingClientRect: () => e.intersectionRect })].join(' ')); };
        \\new IntersectionObserver(f('page')).observe($('t')); new IntersectionObserver(f('it'), { root: s }).observe($('t'));
    );
    try page.settle();
    try expect(page, "seen.splice(0).join('; ')", "page false 0 0,0,0,0; it false 0 0,0,0,0");
    try page.run("s.scrollTop = 250");
    try page.settle();
    try expect(page, "seen.splice(0).join('; ')", "page true 0.333 2,52,100,40; it true 0.333 2,52,100,40");
    try page.run("s.scrollTop = 341");
    try page.settle();
    try expect(page, "seen.splice(0).join('; ')", "page false 0 0,0,0,0; it false 0 0,0,0,0");
    // One that hides what is outside, and does not scroll.
    try page.run("s.scrollTop = 0; s.style.overflow = 'clip';");
    try page.settle();
    try expect(page, "seen.splice(0).join('; ')", "");
    try page.run("s.style.overflow = 'visible';");
    try page.settle();
    try expect(page, "seen.splice(0).join('; ')", "page true 1 2,302,300,40");
}

test "an IntersectionObserver sees an element in a scroll container where the container shows it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(observed);
}

fn lazy() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script ++
        \\globalThis.s = put('<div><div class=s style="width:300px"><div style="height:3000px"></div><iframe loading=lazy srcdoc="<p>x" style="width:200px;height:100px"></iframe></div><div style="width:300px;height:100px;overflow:clip"><div style="height:300px"></div><iframe loading=lazy srcdoc="<p>x"></iframe></div><iframe loading=lazy srcdoc="<p>x" style="position:absolute;top:2900px"></iframe></div>').firstChild;
        \\globalThis.loaded = () => [...document.querySelectorAll('iframe')].map(f => !!f.contentDocument?.querySelector('p')).join();
    );
    try page.settle();
    // 2,500 px below what the container shows, and what the other never does; the third is that far below the page.
    try expect(page, "loaded()", "false,false,true");
    try page.run("s.scrollTop = 390");
    try page.settle();
    try expect(page, "loaded()", "false,false,true");
    try page.run("s.scrollTop = 420");
    try page.settle();
    try expect(page, "loaded()", "true,false,true");
}

test "a lazy frame in a scroll container loads when the container is scrolled near it, as in Chrome" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(lazy);
}
