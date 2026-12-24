//! A container's size in the styles of what is in it: the size features of @container, and the units cqw, cqh, cqi, cqb, cqmin and cqmax (CSS
//! Conditional 5 6.1, 7; GitHub #1046). The values are those of Chrome 159, Firefox 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// show(markup, rules): the page. `.c` is an inline-size container, `.s` a size container. w(id): the box's size. cs(id, property): the
/// computed value. on(id): whether the rules gave it `--on`.
const script =
    \\document.head.innerHTML = '<style>*{margin:0;padding:0} body{font:16px/20px monospace;width:740px} .c{container-type:inline-size} .s{container-type:size}</style><style id=st></style>';
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.f = v => Math.round(v * 100) / 100;
    \\globalThis.show = (markup, rules = '') => { $('st').textContent = rules; document.body.innerHTML = markup; };
    \\globalThis.w = id => { const r = $(id).getBoundingClientRect(); return f(r.width) + 'x' + f(r.height); };
    \\globalThis.cs = (id, name, pseudo) => getComputedStyle($(id), pseudo).getPropertyValue(name);
    \\globalThis.on = id => cs(id, '--on') || '-';
    \\globalThis.holds = (style, ...queries) => queries.map(q => { show(`<div class=s style="width:100px;height:200px;${style}"><p id=p></p></div>`, `@container ${q} { #p { --on: 1 } }`); return on('p'); }).join('');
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
        // Each in a scope of its own.
        const scoped = try std.fmt.allocPrint(testing.allocator, "(0, eval)({f})", .{std.json.fmt(source, .{})});
        defer testing.allocator.free(scoped);
        const got = try page.evaluate(scoped);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

fn answers() !void {
    try check(&.{
        // The page of the issue.
        .{ "show('<div class=c style=\"width:500px\"><p id=p>x</p></div>', '@container (min-width: 400px) { #p { width: 10cqw } }'); [w('p'), cs('p', 'width')].join(' ')", "50x20 50px" },
        // Every comparison, by the content box.
        .{ "holds('', '(width < 100px)', '(width <= 100px)', '(width = 100px)', '(width: 100px)', '(width >= 100px)', '(width > 100px)', '(min-width: 100px)', '(min-width: 101px)', '(max-width: 100px)', '(max-width: 99px)')", "-1111-1-1-" },
        .{ "holds('', '(100px < width)', '(99px < width < 101px)', '(100px <= width < 200px)', '(101px > width > 100px)', '(100px = width)')", "-11-1" },
        .{ "holds('', '(height = 200px)', '(inline-size = 100px)', '(block-size = 200px)', '(min-height: 201px)', '(max-block-size: 200px)')", "111-1" },
        .{ "holds('writing-mode:vertical-rl', '(width = 100px)', '(inline-size = 200px)', '(block-size = 100px)')", "111" },
        .{ "holds('', '(aspect-ratio: 1/2)', '(aspect-ratio: 0.5)', '(min-aspect-ratio: 1/2)', '(aspect-ratio > 1/2)', '(aspect-ratio < 1)', '(orientation: portrait)', '(orientation: landscape)')", "111-11-" },
        .{ "holds('height:100px', '(orientation: portrait)', '(orientation: landscape)', '(aspect-ratio = 1)')", "1-1" },
        .{ "holds('padding:10px;border:5px solid', '(width = 100px)', '(height = 200px)') + holds('padding:10px;border:5px solid;box-sizing:border-box', '(width = 70px)', '(height = 170px)')", "1111" },
        .{ "holds('width:100.5px', '(width > 100px)', '(width = 100.5px)', '(width < 100.5px)')", "11-" },
        // True where it is not nothing.
        .{ "holds('', '(width)', '(height)', '(aspect-ratio)', '(orientation)') + holds('width:0', '(width)', '(height)', '(not (width))')", "1111-11" },
        // Together.
        .{ "holds('', '(width > 50px) and (height > 50px)', '(width > 500px) and (height > 50px)', '(width > 500px) or (height > 50px)', 'not (width > 500px)', '((width > 500px) or (height > 50px)) and (not (width = 1px))')", "1-111" },
        // A unit in one is of the container: its font, and its own container.
        .{ "holds('font-size:20px', '(width = 5em)', '(width < 5em)', '(width > 6rem)', '(width = calc(4em + 20px))', '(width = max(5em, 1px))')", "1-11" ++ "1" },
        .{ "show('<div class=s style=\"width:400px;height:300px\"><div class=s style=\"width:100px;height:30px\"><p id=p></p></div></div>', '@container (width = 25cqw) and (height = 10cqh) { #p { --on: 1 } }'); on('p')", "1" },
        .{ "holds('--least:90px;--most:110px', '(width > var(--least))', '(width > var(--most))', '(var(--least) < width < var(--most))', '(width > var(--none))', '(width > var(--none, 1px))')", "1-1-1" },
        // On the axes of the container alone.
        .{ "['(width > 1px)', '(height > 1px)', 'not (height > 1px)', '(width > 1px) or (height > 1px)', '(orientation: portrait)', '(aspect-ratio > 0)', '(inline-size > 1px)', '(block-size > 1px)'].map(q => { show('<div class=c style=\"width:100px;height:100px\"><p id=p></p></div>', `@container ${q} { #p { --on: 1 } }`); return on('p'); }).join('')", "1-----1-" },
        // The nearest one that can answer, and that has the name.
        .{ "const q = '@container (width = 300px) { #p { --on: near } } @container (height = 400px) { #p { --far: yes } } @container a (width = 500px) { #p { --a: yes } } @container b (width > 1px) { #p { --b: yes } }'; show('<div class=s style=\"width:500px;height:400px;container-name:a\"><div class=c style=\"width:300px\"><p id=p></p></div></div>', q); ['--on', '--far', '--a', '--b'].map(n => cs('p', n) || '-').join()", "near,yes,yes,-" },
        // Not itself; what it generates is in it.
        .{ "show('<div class=c id=o style=\"width:500px\"></div>', '@container (width > 1px) { #o { --on: 1 } #o::before { content: \"x\"; --on: 1; width: 10cqw } }'); [on('o'), cs('o', '--on', '::before'), cs('o', 'width', '::before')].join(' ')", "- 1 50px" },
    });
}

test "a size feature of @container is true or false by the container's content box" {
    try helpers.onFreshThread(answers);
}

fn units() !void {
    try check(&.{
        .{ "show('<div class=s style=\"width:500px;height:300px\"><p id=p></p></div>'); ['10cqw', '10cqh', '10cqi', '10cqb', '10cqmin', '10cqmax'].map(v => { $('p').style.width = v; return cs('p', 'width'); }).join()", "50px,30px,50px,30px,30px,50px" },
        .{ "$('p').style.writingMode = 'vertical-rl'; const all = ['10cqw', '10cqh', '10cqi', '10cqb', '10cqmin', '10cqmax'].map(v => { $('p').style.width = v; return cs('p', 'width'); }).join(); $('p').style.writingMode = ''; all", "50px,30px,30px,50px,30px,50px" },
        // In every property and function, and in px whoever asks.
        .{ "const s = $('p').style; s.cssText = 'width:calc(10cqw + 1px);height:min(50%, 10cqh);margin-left:1cqw;padding-top:max(1cqw, 1cqh);font-size:4cqi;line-height:10cqw;letter-spacing:1cqw;border:solid;border-left-width:1cqw;text-indent:2cqw;transform:translate(1cqw, 1cqh);background:linear-gradient(red 10cqw, blue);--x:10cqw'; const all = ['width', 'height', 'margin-left', 'padding-top', 'font-size', 'line-height', 'letter-spacing', 'border-left-width', 'text-indent', 'transform', 'background-image', '--x'].map(n => cs('p', n)).join(' | '); all", "51px | 30px | 5px | 5px | 20px | 50px | 5px | 5px | 10px | matrix(1, 0, 0, 1, 5, 3) | linear-gradient(rgb(255, 0, 0) 50px, rgb(0, 0, 255)) | 10cqw" },
        // A font's size goes on to what is in it as it came out here.
        .{ "show('<div class=c style=\"width:500px\"><div style=\"font-size:4cqw\"><div class=c style=\"width:100px\"><p id=p style=\"width:2em\"></p></div></div></div>'); [cs('p', 'font-size'), cs('p', 'width')].join()", "20px,40px" },
        // Each axis has its own container, and the page's viewport where there is none.
        .{ "show('<div class=s style=\"width:500px;height:300px\"><div class=c style=\"width:200px\"><p id=p style=\"width:10cqw;height:10cqh\"></p></div></div>'); w('p')", "20x30" },
        .{ "show('<div class=c style=\"width:200px\"><p id=p style=\"width:10cqw;height:10cqh\"></p></div><p id=q style=\"width:10cqw;height:10cqh\"></p>'); const r = $('p').getBoundingClientRect(), s = $('q').getBoundingClientRect(); [f(r.width), Math.abs(r.height * 10 - innerHeight) < 1, Math.abs(s.width * 10 - innerWidth) < 1, Math.abs(s.height * 10 - innerHeight) < 1].join()", "20,true,true,true" },
        // A container's own are of the one around it.
        .{ "show('<div class=c style=\"width:500px\"><div class=c id=p style=\"width:10cqw\"><i id=q style=\"display:block;width:10cqw\"></i></div></div>'); [cs('p', 'width'), cs('q', 'width')].join()", "50px,5px" },
        // One with no box is none, nor is a table's or an inline box.
        .{ "['display:contents', 'display:inline', 'display:table'].map(d => { show(`<div class=c style=\"width:500px\"><div class=c style=\"width:200px;${d}\"><p id=p style=\"width:10cqw\"></p></div></div>`); return cs('p', 'width'); }).join()", "50px,50px,50px" },
        // What has no box itself has its values.
        .{ "show('<div class=c style=\"width:500px\"><div style=\"display:none\"><p id=p style=\"width:10cqw\"></p></div></div>', '@container (width = 500px) { #p { --on: 1 } }'); [cs('p', 'width'), on('p')].join()", "50px,1" },
        // A slotted element's are its flat parent's, as is a query.
        .{ "show('<div id=h style=\"width:500px\"><p id=p style=\"width:10cqw\"></p></div>', '@container (width = 200px) { #p { --on: 1 } }'); $('h').attachShadow({ mode: 'open' }).innerHTML = '<div style=\"container-type:inline-size;width:200px\"><slot></slot></div>'; [cs('p', 'width'), on('p')].join()", "20px,1" },
        // In a keyframe.
        .{ "show('<div class=c id=o style=\"width:500px\"><p id=p></p></div>'); const a = $('p').animate([{ width: '10cqw' }, { width: '20cqw' }], 1000); a.pause(); a.currentTime = 500; const one = cs('p', 'width'); $('o').style.width = '100px'; [one, cs('p', 'width')].join()", "75px,15px" },
    });
}

test "a container's units are of its content box, in every property" {
    try helpers.onFreshThread(units);
}

fn moves() !void {
    try check(&.{
        // Asked again as the container's size changes: by its own style, by what is beside it, by the page around it.
        .{ "show('<div class=c id=o><p id=p></p></div>', '@container (min-width: 400px) { #p { width: 10cqw; --on: 1 } }'); ['500px', '399px', '400px', '', '100px'].map(v => { $('o').style.width = v; return w('p').split('x')[0] + on('p'); }).join()", "501,399-,401,741,100-" },
        .{ "show('<div style=\"display:flex\"><div class=c id=o style=\"flex:1\"><p id=p style=\"width:50cqw\"></p></div><div id=b style=\"width:140px\"></div></div>'); const all = [cs('p', 'width')]; $('b').style.width = '40px'; all.push(cs('p', 'width')); $('b').remove(); all.push(cs('p', 'width')); all.join()", "300px,350px,370px" },
        .{ "show('<div id=a style=\"width:500px\"><div class=c><p id=p style=\"width:50cqw\"></p></div></div>', '.n { width: 100px !important }'); const was = w('p'); $('a').className = 'n'; [was, w('p')].join()", "250x0,50x0" },
        .{ "show('<div class=s id=o style=\"width:500px;height:300px\"><p id=p style=\"width:10cqw;height:10cqh\"></p></div>'); const was = w('p'); $('o').style.height = '100px'; const now = w('p'); $('o').animate([{ width: '100px' }, { width: '300px' }], 1000).pause(); document.getAnimations()[0].currentTime = 500; [was, now, w('p')].join()", "50x30,50x10,20x10" },
        // As a container comes and goes, takes another name, or another kind.
        .{ "show('<div class=c style=\"width:500px\"><div id=o style=\"width:200px\"><p id=p style=\"width:10cqw\"></p></div></div>'); const all = [cs('p', 'width')]; $('o').className = 'c'; all.push(cs('p', 'width')); $('o').style.display = 'contents'; all.push(cs('p', 'width')); $('o').style.display = ''; all.push(cs('p', 'width')); $('o').className = ''; all.push(cs('p', 'width')); all.join()", "50px,20px,50px,20px,50px" },
        .{ "show('<div class=c id=o style=\"width:500px\"><p id=p></p></div>', '@container a (width > 1px) { #p { --on: a } } @container b (width > 1px) { #p { --on: b } }'); ['a', 'b', 'c a', 'none'].map(n => { $('o').style.containerName = n; return on('p'); }).join()", "a,b,a,-" },
        .{ "show('<div class=c id=o style=\"width:500px;height:100px\"><p id=p></p></div>', '@container (height = 100px) { #p { --on: 1 } }'); const was = on('p'); $('o').className = 's'; const now = on('p'); $('o').className = 'c'; [was, now, on('p')].join('')", "-1-" },
        // As what is in it moves to another, or comes.
        .{ "show('<div class=c id=a style=\"width:500px\"><p id=p style=\"width:10cqw\"></p></div><div class=c id=b style=\"width:200px\"></div>'); const all = [w('p')]; $('b').append($('p')); all.push(w('p')); document.body.append($('p')); all.push(Math.abs(cs('p', 'width').slice(0, -2) * 10 - innerWidth) < 1); $('a').innerHTML = '<i id=q style=\"display:block;width:20cqw\"></i>'; all.push(w('q')); all.join()", "50x0,20x0,true,100x0" },
        // One in another, each asked once the one around it is known.
        .{ "show('<div class=c id=o style=\"width:300px\"><div class=c id=i><div class=c id=j><p id=p></p></div></div></div>', '#i { width: 50cqw } @container (width < 200px) { #j { width: 50cqw } #p { --on: small } } @container (width < 60px) { #p { --on: tiny } }'); const all = [w('i'), w('j'), on('p')]; $('o').style.width = '1000px'; all.push(w('i'), w('j'), on('p')); $('o').style.width = '200px'; all.push(w('i'), w('j'), on('p')); all.join()", "150x0,75x0,small,500x0,500x0,-,100x0,50x0,tiny" },
        .{ "let s = '.k { container-type: inline-size }', m = '<p id=p></p>'; for (let v = 200; v > 150; v--) { s += `@container (width = ${v}px) { .k { max-width: ${v - 1}px } }`; m = `<div class=k>${m}</div>`; } show(`<div class=k style=\"width:200px\">${m}</div>`, s); [...document.querySelectorAll('.k')].every((e, i) => e.offsetWidth === 200 - i)", "true" },
        // What is laid out by it is where it is found, and a height by what is in it moves what is below.
        .{ "show('<div class=c id=o style=\"width:300px\"><p id=p style=\"height:10cqw\"></p></div><p id=q style=\"height:5px\"></p>'); const y = () => $('q').getBoundingClientRect().y, all = [y()]; $('o').style.width = '600px'; all.push(y(), document.elementFromPoint(3, 55).id, document.elementFromPoint(3, 62).id); all.join()", "30,60,p,q" },
        .{ "show('<div class=c id=o style=\"width:500px\"><b id=p>aaa bbb</b></div>', '@container (width < 300px) { #p { display: none } }'); const all = [w('p') !== '0x0']; $('o').style.width = '200px'; all.push(w('p'), $('o').innerText); $('o').style.width = '300px'; all.push($('o').innerText); all.join('|')", "true|0x0||aaa bbb" },
    });
}

test "what a container's size decides is asked again when that changes" {
    try helpers.onFreshThread(moves);
}

fn animations() !void {
    try check(&.{
        // The first style is the one that its container gives: nothing moves to it.
        .{ "show('<div class=c id=o style=\"width:500px\"><p id=p></p></div>', '#p { width: 1px; transition: all 9s } @container (width > 400px) { #p { width: 10cqw; animation: k 9s } } @keyframes k { from { top: 1px } }'); const first = cs('p', 'width'); [first, $('p').getAnimations().map(a => a.constructor.name).join()].join(' ')", "50px CSSAnimation" },
        // Another size of the container is a change of style like any other.
        .{ "show('<div class=c id=o style=\"width:500px\"><p id=p></p></div>', '#p { width: 10cqw; transition: width 9s step-end }'); const was = cs('p', 'width'); $('o').style.width = '300px'; const now = cs('p', 'width'), running = $('p').getAnimations().length; $('p').getAnimations()[0].finish(); [was, now, running, cs('p', 'width')].join()", "50px,50px,1,30px" },
        // What comes with that change is not taken for a style that it had: one new in the container, or one in a container in it.
        .{ "show('<div class=c id=o style=\"width:500px\"><i id=t></i></div>', '#p { display: block; width: 10cqw; transition: width 9s }'); cs('t', 'width'); $('o').style.width = '300px'; $('o').innerHTML = '<p id=p></p>'; [cs('p', 'width'), $('p').getAnimations().length].join()", "30px,0" },
        .{ "show('<div class=c id=o style=\"width:100px;color:green\"><div class=c id=i><p id=p>x</p></div></div>', '#i { width: 100px } #p { transition: color 9s } @container (min-width: 200px) { #i { color: red; width: 400px } } @container (min-width: 400px) { #p { color: green } }'); const was = cs('p', 'color'); $('o').style.width = '200px'; [was, cs('p', 'color'), cs('i', 'color'), $('p').getAnimations().length].join('|')", "rgb(0, 128, 0)|rgb(0, 128, 0)|rgb(255, 0, 0)|0" },
        .{ "show('<div class=c id=o style=\"width:100px\"><p id=p></p></div>', '@keyframes k { from { color: green } } @container (min-width: 200px) { #p { animation: k 9s } }'); const was = $('p').getAnimations().length; $('o').style.width = '300px'; [was, $('p').getAnimations().length].join()", "0,1" },
    });
}

test "a style that a container's size decides changes once, from the one that was there before" {
    try helpers.onFreshThread(animations);
}

fn events() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    // No transition began and ended while the page's containers were asked, one after the other; what looks at a box is told of the last size.
    try page.run(
        \\show('<div class=c id=o style="width:100px;color:green"><div class=c id=i><p id=p>x</p></div></div>', '#i { width: 100px } #p { transition: color 9s; height: 10cqw } @container (min-width: 200px) { #i { color: red; width: 400px } } @container (min-width: 400px) { #p { color: green } }');
        \\globalThis.said = [];
        \\for (const name of ['transitionrun', 'transitionstart', 'transitioncancel', 'transitionend']) $('p').addEventListener(name, e => said.push(e.type));
        \\new ResizeObserver(all => { for (const e of all) said.push(e.target.id + f(e.contentRect.width) + 'x' + f(e.contentRect.height)); }).observe($('p'));
        \\const frames = (n, then) => n ? requestAnimationFrame(() => frames(n - 1, then)) : then();
        \\frames(2, () => { $('o').style.width = '200px'; frames(3, () => said.push('done')); });
    );
    try page.settle();
    const said = try page.evaluate("said.join()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("p100x10,p400x40,done", said);
}

test "a frame asks the containers from the outermost in, and what is in one has one style from it" {
    try helpers.onFreshThread(events);
}
