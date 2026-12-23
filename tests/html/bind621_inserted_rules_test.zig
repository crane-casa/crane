//! Lane bind621 (GitHub #1011): `sheet.insertRule('.a { color: red }', 0)`, as style libraries call it by the hundred, reads the rule where its
//! text stands.
//!
//! The text was made tokens, the tokens a serialized selector and a list of declarations with a block of the heap for each name and value, and
//! those were read again for the rule: 14,000 of its 22,600 instructions, Chrome's whole call taking some 7,000.
//!
//! - a plain rule asks the heap for what the rule is made of, and for nothing on the way;
//! - whatever the text, the rule is the one that the token stream's reading makes, in a sheet, in a group and in a style rule: a comment behind
//!   the text is no part of any rule, and sends it that way. (Chrome 160 says the same of all of them but five: it serializes a type selector in
//!   lower case, and takes what follows a rule that is inserted into a style rule for nothing.)
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
const instruction_count = @import("instruction_count");
const Fixture = bind621_page.Fixture;

/// What the Browser's heap is asked for while this looks.
const Asked = struct {
    count: std.atomic.Value(usize) = .init(0),

    fn of(fixture: *Fixture, source: []const u8) !usize {
        const heap = fixture.browser.scope.existingHeapEngine() orelse return error.NoHeap;
        var self: Asked = .{};
        heap.setAllocObserver(.{ .context = &self, .on_alloc = note, .on_free = pass });
        defer heap.setAllocObserver(null);
        try fixture.expectOk(source);
        return self.count.load(.monotonic);
    }

    fn note(context: ?*anyopaque, _: runtime.heap.PartitionId, _: usize, _: usize) void {
        const self: *Asked = @ptrCast(@alignCast(context.?));
        _ = self.count.fetchAdd(1, .monotonic);
    }

    fn pass(_: ?*anyopaque, _: runtime.heap.PartitionId, _: usize) void {}
};

test "a plain rule that a page inserts asks the heap for what it is made of" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.sheet = document.head.appendChild(document.createElement('style')).sheet; 'ok'");
    for ([_]struct { most: usize, rule: []const u8 }{
        // The rule, its selector's text and what the selector is, and the declarations that have no room in the rule.
        .{ .most = 8, .rule = ".a { color: red }" },
        .{ .most = 8, .rule = "#id{COLOR:Red;}" },
        .{ .most = 12, .rule = "a.b > c:hover { top: 0; left: 0 !important; z-index: 3 }" },
    }) |row| {
        var source: [400]u8 = undefined;
        const loop = try std.fmt.bufPrint(&source, "for (let i = 0; i < 200; i++) {{ sheet.insertRule('{s}', 0); sheet.deleteRule(0); }} sheet.cssRules.length === 0 ? 'ok' : 'no'", .{row.rule});
        try fixture.expectOk(loop);
        const asked = try Asked.of(&fixture, loop);
        errdefer std.debug.print("{d} blocks for 200 of {s}\n", .{ asked, row.rule });
        // A script asks for a few itself.
        try testing.expect(asked < 200 * row.most + 100);
    }
}

test "a plain rule is one block of the heap, and its selector's text another" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.sheet = document.head.appendChild(document.createElement('style')).sheet; 'ok'");
    for ([_]struct { usize, []const u8 }{
        .{ 2, ".a { color: red }" },
        .{ 2, "#id{COLOR:Red;}" },
        .{ 2, "a.b > c:hover { top: 0; left: 0 !important; z-index: 3 }" },
        .{ 2, ".a,\\n.b .c + *{color:red}" },
        // (A text of more than 128 bytes is one of the binding's.)
        .{ 3, ".card { position: absolute; top: 1px; left: 2px; right: 3px; bottom: 4px; width: 50%; height: 6em; color: blue; background-color: red; z-index: 5 }" },
        // The rule in it is as itself is, and each of the two seals its selectors, in two blocks; and the list of what is in it.
        .{ 9, ".a { color: red; &:hover { color: blue } }" },
    }) |row| {
        const blocks, const rule = row;
        var source: [500]u8 = undefined;
        const loop = try std.fmt.bufPrint(&source, "for (let i = 0; i < 200; i++) {{ sheet.insertRule('{s}', 0); sheet.deleteRule(0); }} sheet.cssRules.length === 0 ? 'ok' : 'no'", .{rule});
        try fixture.expectOk(loop);
        const asked = try Asked.of(&fixture, loop);
        errdefer std.debug.print("{d} blocks for 200 of {s}\n", .{ asked, rule });
        try testing.expect(asked < 200 * blocks + 100);
    }
}

/// The instructions of a rule that comes last into a sheet of `count` others, and of its going; `edit` between.
fn beside(count: usize, comptime edit: []const u8) !u64 {
    var fixture = try Fixture.start();
    defer fixture.stop();
    var setup: [500]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&setup,
        \\globalThis.sheet = document.head.appendChild(document.createElement('style')).sheet;
        \\for (let i = 0; i < {d}; i++) sheet.insertRule('.r' + i + ' {{ color: red }}', i);
        \\'ok'
    , .{count}));
    const loop = "for (let i = 0; i < 50; i++) { const at = sheet.cssRules.length; sheet.insertRule('.last:hover { color: blue }', at); " ++ edit ++ " sheet.deleteRule(at); } 'ok'";
    try fixture.expectOk(loop);
    try fixture.collect();
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    try fixture.expectOk(loop);
    return counter.read() / 50;
}

test "a rule comes into a sheet, is changed there and goes in as many steps, however many rules there are" {
    inline for (.{ "", "sheet.cssRules[at].style.color = 'green';", "sheet.cssRules[at].selectorText = '.other';" }) |edit| {
        // (Both past the size where a Debug build asks all of them: SheetRecord.isSmall.)
        const few = try beside(100, edit);
        const many = try beside(1_000, edit);
        errdefer std.debug.print("{s}\n{d} instructions beside 100 rules, {d} beside 1,000\n", .{ edit, few, many });
        try testing.expect(many < few * 3 / 2);
    }
}

test "what is written over a rule's selector and declarations is the rule's, in its sheet and out of it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const sheet = document.head.appendChild(document.createElement('style')).sheet, bad = [], is = (what, got, wanted) => { if (got !== wanted) bad.push(what + ': ' + got + ', not ' + wanted); };
        \\  const make = (text) => { sheet.insertRule(text, 0); return sheet.cssRules[0]; };
        \\  globalThis.held = [];
        \\  for (let i = 0; i < 50; i++) {
        \\    const r = make('.a > .b, .c { color: red; top: 1px }'), selector = '.x' + i + ', .y:hover';
        \\    held.push(r);
        \\    if (i % 2) sheet.deleteRule(0);
        \\    is('as written', r.cssText, '.a > .b, .c { color: red; top: 1px; }');
        \\    switch (i % 5) {
        \\      case 0: r.selectorText = selector; is('another selector', r.selectorText, selector); break;
        \\      case 1: r.style.color = 'blue'; is('another value', r.style.cssText, 'color: blue; top: 1px;'); break;
        \\      case 2: for (let k = 0; k < 20; k++) r.style.setProperty('--p' + k, k); is('more declarations', r.style.length, 22); break;
        \\      case 3: r.style.removeProperty('color'); r.style.left = '2px'; is('one gone and one more', r.style.cssText, 'top: 1px; left: 2px;'); break;
        \\      case 4: r.style.cssText = ''; is('none', r.cssText, '.a > .b, .c { }'); r.style.margin = '3px'; is('four of one', r.style.cssText, 'margin: 3px;'); break;
        \\    }
        \\    r.selectorText = '.z'; r.selectorText = 'no(' ; is('the last that is valid', r.selectorText, '.z');
        \\    try { r.insertRule('& b { top: 0 }', 0); is('a rule in it', r.cssRules[0].cssText, '& b { top: 0px; }'); r.deleteRule(0); } catch (e) { bad.push(e.name); }
        \\  }
        \\  while (sheet.cssRules.length) sheet.deleteRule(0);
        \\  return bad.length ? bad.slice(0, 5).join('; ') : 'ok';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("held.every((r) => r.parentStyleSheet === null && r.selectorText === '.z') ? 'ok' : 'no'");
}

test "a rule is what its text says, whichever way it is read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const style = document.head.appendChild(document.createElement('style'));
        \\  style.textContent = '@media all { .x { top: 0 } } .host { left: 0 }';
        \\  const texts = [
        \\    '.a { color: red }', ' .a{color:red}', '.a{color:red;}', '.a { color : red ; background-color: blue }', 'a:hover { color: red }', 'a , b { color: red }', 'a,b{color:red}', '#id { COLOR: Red }',
        \\    '.a { color: red !important }', '.a { color: red ! important }', '.a{}', '.a { }', '.a { ; }', '.a {', '.a { color: red', '.a { color: red } }', '.a { color: red } .b {}', '.a { color: red } x', '{ color: red }', '.a color: red }', 'a > b { color: red }',
        \\    'a>b{color:red}', 'a   b { color: red }', 'a\n\tb { color: red }', '* { margin: 0 }', '*{margin:0}', '.a { --x: 1 }', '.a { --x: a  b }', '.a { --x:}', '.a { --x: ; }', '.a { --X:Y }', '.a { nope: 1 }', '.a { color: nope }', '.a { color: red; color: blue }',
        \\    '.a { color: blue !important; color: red }', '.a { color: red; ; ; top: 1px; }', '.a::before { top: 1px }', 'a:first-child { top: 1px }', ':is(.a) { color: red }', '.a.b { color: red }', 'A { color: red }', '.A { color: red }', '.a { font: 12px a }', '.a { margin: 1px 2px }',
        \\    '.a\n{\ncolor: red;\n}\n', '.a { color: red }/* c */', '/* c */.a { color: red }', '.a/**/.b { color: red }', '.a { width: 10PX }', '.a { color: #FFF }', '.\\31 a { color: red }', '1a { color: red }', '.1a { color: red }', '.-a { color: red }', '.--a { color: red }', '.-1 { color: red }', '#1 { color: red }', '#a1 { color: red }', '#-1 { color: red }',
        \\    '.a { color: red; b { top: 0 } }', '.a { &.b { color: red } }', '.a, { color: red }', ', .a { color: red }', '.a,, .b { color: red }', '.a > { color: red }', '> .a { color: red }', '+ .a { color: red }', 'a + b ~ c > d e { top: 0 }', 'a+b~c>d e{top:0}', 'u+a{top:0}', 'a+1{top:0}', 'a-1{top:0}', 'a -1{top:0}', 'a.5{top:0}', '.a {color:red}}', '.a{{color:red}}',
        \\    '.a { :hover { top: 0 } }', '.a { top: 0; left }', '.a { top 0; left: 0 }', '.a { top: 0 1; left: 0 }', '.a { a:hover b; left: 0 }', '.a { background-color: red; left: 1px; top: 2px; right: 3px; bottom: 4px; width: 5px; height: 6px }', '.a { opacity: .5 }', '.a { z-index: +1 }', '.a { margin: -1px }', '.a { line-height: 1.5 }',
        \\    '   ', '', '.a', 'a{', 'a}', '.a { color: red; } ;', '.a; { color: red }', 'svg|a { color: red }', '*|* { color: red }', '|a { color: red }', '.a:hover{color:red}', '.a:nope{color:red}', '::nope{color:red}', '::-webkit-nope{color:red}', '.a .b .c{color:red}', '.a  >  .b{color:red}', 'a.b#c{color:red}', 'x-y{color:red}', 'x_y{color:red}', '_a{color:red}', '-a{color:red}', '--a{color:red}', 'a-{color:red}', '-{color:red}', 'a--> b{color:red}',
        \\    '.a { color: red; &:hover { color: blue } }', '.a{b{c{d{top:0}}}}', '.a { b {} ; c { left: 1px } ;; }', '.a { b { top: 0 } left: 0 }', '.a { b { top: 0 } left: 0; }', '.a { > b { top: 0 } + c { left: 0 } }', '.a { & { top: 0 } }', '.a, .b { &:hover, c & { top: 0 } }',
        \\    '.a { color:red; color:blue { top: 0 } }', '.a { nope:nope { top: 0 } }', '.a { top: 0; b { left: 0 }', '.a { b { left: 0 } }}', '.a { b > { left: 0 } }', '.a { b { c: d { top: 0 } } }', '.a { b { content: "}" } c { top: 0 } }', '.a { @media all { top: 0 } }', '.a { top: 0; & > b; left: 0 }',
        \\    'a{b{c{d{e{f{g{h{i{j{k{l{top:0}}}}}}}}}}}}', '.a { B { top: 0 } }', '.a { :before { top: 0 } }', '.a { b { TOP: 0 } b { top: 1px } }', '& { top: 0 }', '&.a { b { top: 0 } }', 'a { top: 0; { left: 0 } }', '.a { --y: 1; b { --z: 2 } }',
        \\    '--x:hover { color: red }', ' --x:hover { color: red }', '.a --x:hover { color: red }', 'a { --x:hover { color: red } }', 'color: red', 'color:red { top: 0 }', 'color: red { top: 0 }', '.a { filter: none; transition: none }', '.a { grid-area: a }', '.a { display: FLEX }', '.a { color: RED; COLOR: blue }', '.a{color:red;background-color:blue;}', '.\u00e9 { color: red }', '.a { --x: \u00e9 }', '.a { color: red\u00a0 }', '.a\f{ color: red }', '.a { color: red }\r\n', '\r\n.a { color: red }', '@media all { a { top: 0 } }', '@font-face { font-family: a }', '@x { a: b }',
        \\  ];
        \\  const bad = [], say = (into, text) => {
        \\    try {
        \\      into.insertRule(text, 0);
        \\      const rule = into.cssRules[0], said = [rule.constructor.name, rule.selectorText, rule.cssText, rule.style && [...rule.style].join(), rule.cssRules && rule.cssRules.length].join(' | ');
        \\      into.deleteRule(0);
        \\      return said;
        \\    } catch (e) { return e.name; }
        \\  };
        \\  let made = 0;
        \\  for (const into of [style.sheet, style.sheet.cssRules[0], style.sheet.cssRules[1]]) for (const text of texts) {
        \\    const plain = say(into, text), read = say(into, text + '/**/');
        \\    if (plain !== read) bad.push(`${JSON.stringify(text)} in ${into.constructor.name}: ${plain}, and as tokens ${read}`);
        \\    if (plain.includes(' | ')) made++;
        \\  }
        \\  if (made < 200) bad.push('only ' + made + ' of them are rules');
        \\  return bad.length ? bad.length + ': ' + bad.slice(0, 5).join('\n') : 'ok';
        \\})()
    );
}

test "a rule in an inserted rule selects by the one around it, wherever that one is changed or goes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const sheet = document.head.appendChild(document.createElement('style')).sheet, e = document.body.appendChild(document.createElement('p')), i = e.appendChild(document.createElement('i')), bad = [];
        \\  e.className = 'a';
        \\  const is = (what, of, wanted) => { const got = getComputedStyle(of).color; if (got !== wanted) bad.push(what + ': ' + got + ', not ' + wanted); };
        \\  const black = 'rgb(0, 0, 0)', red = 'rgb(255, 0, 0)', blue = 'rgb(0, 0, 255)', green = 'rgb(0, 128, 0)';
        \\  sheet.insertRule('.a { color: red; & > i { color: blue } &.b { color: green } }', 0);
        \\  is('the rule', e, red); is('one in it', i, blue);
        \\  e.className = 'a b'; is('the other in it', e, green); is('still', i, blue);
        \\  sheet.cssRules[0].selectorText = '.c'; is('another around it', i, black);
        \\  e.className = 'c b'; is('and that', i, blue); is('and the other', e, green);
        \\  sheet.cssRules[0].insertRule('i { color: red }', 2); is('one more, weaker by nothing, and later', i, red);
        \\  sheet.cssRules[0].cssRules[0].selectorText = '& > i:first-child'; is('a stronger one', i, blue);
        \\  const held = sheet.cssRules[0], inner = held.cssRules[0];
        \\  sheet.deleteRule(0); is('none', i, black); is('none at all', e, black);
        \\  if (held.cssRules.length !== 3 || held.cssRules[0] !== inner || inner.parentRule !== held) bad.push('the rule that is held came apart');
        \\  held.deleteRule(0);
        \\  if (inner.parentRule !== null || inner.selectorText !== '& > i:first-child' || inner.cssText !== '& > i:first-child { color: blue; }') bad.push('the one in it: ' + inner.cssText);
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
    try fixture.collect();
}

test "the style of an element is what an inserted rule says, until the rule goes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const sheet = document.head.appendChild(document.createElement('style')).sheet, e = document.body.appendChild(document.createElement('p')), bad = [];
        \\  e.className = 'a';
        \\  const color = () => getComputedStyle(e).color, is = (what, got, wanted) => { if (got !== wanted) bad.push(what + ': ' + got + ', not ' + wanted); };
        \\  is('none', color(), 'rgb(0, 0, 0)');
        \\  sheet.insertRule('.a { color: red }', 0);
        \\  is('one', color(), 'rgb(255, 0, 0)');
        \\  sheet.insertRule('p.a { color: blue; --x: 1 }', 0);
        \\  is('a stronger one', color(), 'rgb(0, 0, 255)');
        \\  is('its custom property', getComputedStyle(e).getPropertyValue('--x'), '1');
        \\  sheet.insertRule('.b { color: green !important }', 1);
        \\  is('one for another class', color(), 'rgb(0, 0, 255)');
        \\  e.className = 'a b';
        \\  is('an important one', color(), 'rgb(0, 128, 0)');
        \\  sheet.cssRules[1].selectorText = '.c';
        \\  is('another selector', color(), 'rgb(0, 0, 255)');
        \\  sheet.cssRules[0].style.color = 'lime';
        \\  is('another value', color(), 'rgb(0, 255, 0)');
        \\  sheet.deleteRule(0);
        \\  is('the first one again', color(), 'rgb(255, 0, 0)');
        \\  while (sheet.cssRules.length) sheet.deleteRule(0);
        \\  is('none again', color(), 'rgb(0, 0, 0)');
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
}
