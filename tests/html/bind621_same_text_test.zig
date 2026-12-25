//! GitHub #1129: the style elements of a document that have the same text have one set of rules and one index of them.
//!
//! A page of components has a style element in the shadow tree of each, nearly always with the same text. Each one's text was read, its rules
//! made and indexed, and all of that kept, once for each element (dom/style/text_sheets.zig).
//!
//! - However many style elements of a document have a text, what the style engine matches by was made of it once, whenever they come;
//! - what a script changes through one of the sheets, or an element's attributes say, is so for that one alone, whatever the others are asked, in
//!   whatever order they come, change and go: a walk beside a model, in the document's tree and in shadow trees;
//! - the objects of a rule are one sheet's;
//! - so it is for the sheet that several links fetch;
//! - a text with an at-rule that is more than what it says is not shared, and neither is one that another base URL would read otherwise;
//! - sheets that script holds outlive their elements and their document, with their rules.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const loop_settle = @import("loop_settle.zig");
const Fixture = @import("bind621_page.zig").Fixture;

fn engineOf(fixture: *Fixture) !*dom.style.StyleEngine {
    const document = fixture.browser.current_context.?.document_instance orelse return error.NoDocument;
    return dom.style.engine.engineOf(document) orelse error.NoStyleEngine;
}

/// How many indexes the document's styles are matched by, and how many sheets have them.
fn indexes(fixture: *Fixture) !struct { made: usize, sheets: usize } {
    const active = &((try engineOf(fixture)).active orelse return error.NothingWasMatched);
    var seen: std.AutoHashMapUnmanaged(*const anyopaque, void) = .empty;
    defer seen.deinit(testing.allocator);
    var sheets: usize = 0;
    for (active.sheets.items) |*sheet| {
        try seen.put(testing.allocator, sheet.contents, {});
        sheets += 1;
    }
    if (active.scopes.held) |held| for (held.map.values()) |*scope| for (scope.sheets.items) |*sheet| {
        try seen.put(testing.allocator, sheet.contents, {});
        sheets += 1;
    };
    return .{ .made = seen.count(), .sheets = sheets };
}

const components =
    \\globalThis.box = document.body.appendChild(document.createElement('div'));
    \\globalThis.component = (text) => { const host = document.createElement('div'); host.attachShadow({ mode: 'open' }).innerHTML = '<style>' + text + '</style><b class=a>x</b>'; return box.appendChild(host); };
    \\globalThis.styleOf = (host) => getComputedStyle(host.shadowRoot.lastChild).zIndex;
    \\globalThis.text = '.a { z-index: 1; position: relative } ' + Array.from({ length: 30 }, (_, i) => '.a' + i + ':hover, b > .c' + i + ' { top: ' + i + 'px }').join(' ');
    \\'ok'
;

test "however many style elements have a text, it is read and indexed once" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(components);
    // (The first sheet of a document that has no other is not looked for.)
    try fixture.expectOk("component('.a { z-index: 0; top: 0; left: 0 }'); 'ok'");
    try fixture.expectOk("const them = Array.from({ length: 40 }, () => component(text)); them.every((h) => styleOf(h) === '1') ? 'ok' : them.map(styleOf).join()");
    var found = try indexes(&fixture);
    errdefer std.debug.print("{d} indexes of {d} sheets\n", .{ found.made, found.sheets });
    try testing.expectEqual(41, found.sheets);
    try testing.expectEqual(2, found.made);
    // One that comes to a text that was read already, and one that comes in place of another.
    try fixture.expectOk("const more = component(text); box.children[3].remove(); styleOf(more) === '1' ? 'ok' : styleOf(more)");
    found = try indexes(&fixture);
    try testing.expectEqual(41, found.sheets);
    try testing.expectEqual(2, found.made);
    // One that script changed has its own; one that script only looked into goes on with the others.
    try fixture.expectOk("const [s, t] = [box.children[5], box.children[6]].map((h) => h.shadowRoot.styleSheets[0]); s.insertRule('.a { z-index: 9 }', 1); t.cssRules[1].selectorText === s.cssRules[2].selectorText && styleOf(box.children[5]) === '9' && styleOf(box.children[6]) === '1' ? 'ok' : 'the change'");
    found = try indexes(&fixture);
    try testing.expectEqual(41, found.sheets);
    try testing.expectEqual(3, found.made);
    // The last of them is alone with the text, and keeps it.
    try fixture.expectOk("while (box.children.length > 5) box.lastChild.remove(); [...box.children].map(styleOf).join() === '0,1,1,1,1' ? 'ok' : [...box.children].map(styleOf).join()");
    try fixture.expectOk("while (box.children.length > 2) box.lastChild.remove(); box.children[1].shadowRoot.styleSheets[0].cssRules[0].style.zIndex = 7; styleOf(box.children[1]) === '7' && styleOf(component(text)) === '1' ? 'ok' : 'the last one'");
}

/// How many styles are resolved while a script runs.
fn stylesOf(fixture: *Fixture, source: []const u8) !u64 {
    const realm = try fixture.realm();
    const before = dom.animations.effect_stack.nextStyleSerial(realm);
    try fixture.expectOk(source);
    return dom.animations.effect_stack.nextStyleSerial(realm) - before;
}

test "a rule that script puts into one sheet of a text has the elements that it names resolved, and no others" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(components);
    try fixture.expectOk(
        \\component('.a { z-index: 0; top: 0; left: 0 }');
        \\globalThis.them = Array.from({ length: 40 }, () => component(text));
        \\globalThis.all = () => them.map(styleOf).join(''); globalThis.ones = '1'.repeat(40);
        \\all() + all() === ones + ones ? 'ok' : all()
    );
    for ([_][]const u8{
        "const s = them[5].shadowRoot.styleSheets[0]; s.insertRule('.a { z-index: 9 }', s.cssRules.length); all() === ones.slice(0, 5) + '9' + ones.slice(6) ? 'ok' : all()",
        "them[5].shadowRoot.styleSheets[0].deleteRule(31); all() === ones ? 'ok' : all()",
        "them[7].shadowRoot.styleSheets[0].deleteRule(0); all() === ones.slice(0, 7) + 'auto' + ones.slice(8) ? 'ok' : all()",
        "them[9].shadowRoot.styleSheets[0].cssRules[0].style.zIndex = 8; all() === ones.slice(0, 7) + 'auto18' + ones.slice(10) ? 'ok' : all()",
    }) |source| {
        const made = try stylesOf(&fixture, source);
        errdefer std.debug.print("{d} styles for {s}\n", .{ made, source });
        try testing.expect(made < 10);
    }
}

/// What the Browser's heap is asked for while a script runs.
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

test "a text that went a moment ago is not read again when it comes back" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(components);
    try fixture.expectOk(
        \\component('.a { z-index: 0; top: 0; left: 0 }');
        \\globalThis.long = '.a { z-index: 3; position: relative } ' + Array.from({ length: 150 }, (_, i) => '.a' + i + ' { z-index: ' + i + ' }').join(' ');
        \\globalThis.turn = (text) => { const host = component(text), z = styleOf(host); host.remove(); return z + styleOf(box.firstChild) === '30' ? 'ok' : z; };
        \\turn(long)
    );
    // Each of its 151 rules is two blocks of the heap, and its index some more.
    var asked = try Asked.of(&fixture, "turn(long)");
    errdefer std.debug.print("{d} blocks\n", .{asked});
    try testing.expect(asked < 200);
    // Two at once, script that has rules of its own, and one that changed them: what waits is what the text says.
    try fixture.expectOk("const two = [component(long), component(long)]; two[0].shadowRoot.styleSheets[0].cssRules[0].style.zIndex = 9; const got = two.map(styleOf).join(); two.forEach((h) => h.remove()); got === '9,3' ? turn(long) : got");
    asked = try Asked.of(&fixture, "turn(long)");
    try testing.expect(asked < 200);
    // Four wait, and the fifth takes the place of the first.
    try fixture.expectOk("for (let i = 0; i < 4; i++) turn(long + '.x' + i + ' { top: 0 }'); 'ok'");
    asked = try Asked.of(&fixture, "turn(long)");
    try testing.expect(asked > 300);
    asked = try Asked.of(&fixture, "turn(long + '.x3 { top: 0 }')");
    try testing.expect(asked < 200);
    // The one sheet of a page that has no other, and whose styles nobody reads: the first of them is not looked for, the second is read, and stays.
    var alone = try Fixture.start();
    defer alone.stop();
    try alone.expectOk("globalThis.long = Array.from({ length: 150 }, (_, i) => '.a' + i + ' { z-index: ' + i + ' }').join(' '); globalThis.turn = () => { const e = document.createElement('style'); e.textContent = long; document.head.append(e); const n = e.sheet.cssRules.length; e.remove(); return n === 150 ? 'ok' : n; }; turn(); turn()");
    asked = try Asked.of(&alone, "turn()");
    try testing.expect(asked < 100);
}

test "a sheet that several links of a document fetch is read once" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(components);
    try fixture.expectOk(
        \\component('.a { z-index: 0; top: 0; left: 0 }');
        \\globalThis.linked = Array.from({ length: 6 }, () => { const host = document.createElement('div'); host.attachShadow({ mode: 'open' }).innerHTML = '<link rel=stylesheet href="data:text/css,.a{z-index:4;position:relative}.b{top:0}"><b class=a>x</b>'; return box.appendChild(host); });
        \\'ok'
    );
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk("linked.map(styleOf).join('') === '444444' ? 'ok' : linked.map(styleOf).join()");
    var found = try indexes(&fixture);
    errdefer std.debug.print("{d} indexes of {d} sheets\n", .{ found.made, found.sheets });
    try testing.expectEqual(7, found.sheets);
    try testing.expectEqual(2, found.made);
    try fixture.expectOk("const s = linked[2].shadowRoot.styleSheets[0]; s.cssRules[0].style.zIndex = 5; s.href.startsWith('data:') && linked.map(styleOf).join('') === '445444' ? 'ok' : linked.map(styleOf).join()");
    found = try indexes(&fixture);
    try testing.expectEqual(3, found.made);
}

test "a text that is more than its rules is not shared" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(components);
    try fixture.expectOk("component('.a { z-index: 0; top: 0; left: 0 }'); 'ok'");
    for ([_][]const u8{
        "@import url(\"data:text/css,.a{z-index:3}\"); .b { z-index: 1; top: 0 }",
        "@font-face { font-family: Own; src: url(\"data:font/woff2;base64,\") } .a { z-index: 3 }",
        "@property --own { syntax: \"*\"; inherits: false } .a { z-index: 3; top: 0 }",
    }) |text| {
        var source: [512]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "globalThis.pair = [component(`{0s}`), component(`{0s}`)]; 'ok'", .{text}));
        try loop_settle.settle(fixture.browser);
        try fixture.expectOk("pair.map(styleOf).join() === '3,3' ? 'ok' : pair.map(styleOf).join()");
        const found = try indexes(&fixture);
        errdefer std.debug.print("{d} indexes of {d} sheets: {s}\n", .{ found.made, found.sheets, text });
        try testing.expectEqual(found.sheets, found.made);
        try fixture.expectOk("pair.forEach((h) => h.remove()); 'ok'");
    }
    // An address in the text is one of the document's base URL at the time.
    try fixture.expectOk(
        \\const image = '.a { background-image: url(own.png); z-index: 1 }', at = (h) => getComputedStyle(h.shadowRoot.lastChild).backgroundImage;
        \\const base = document.head.appendChild(document.createElement('base')); base.href = 'http://bind621.test/one/'; const one = component(image), same = component(image);
        \\const first = [at(one), at(same)]; base.href = 'http://bind621.test/two/'; const two = component(image);
        \\[...first, at(two)].join() === 'url("http://bind621.test/one/own.png"),url("http://bind621.test/one/own.png"),url("http://bind621.test/two/own.png")' ? 'ok' : [...first, at(two)].join()
    );
}

test "the objects of a rule are one sheet's, and what a script does with them is done to that one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(components);
    try fixture.expectOk(
        \\component('.a { z-index: 0; top: 0; left: 0 }');
        \\const hosts = [component(text), component(text), component(text)], sheets = hosts.map((h) => h.shadowRoot.styleSheets[0]);
        \\const said = [];
        \\const say = (what, holds) => { if (!holds) said.push(what); };
        \\say('counts', sheets.every((s) => s.cssRules.length === 31));
        \\const rules = sheets.map((s) => s.cssRules[0]);
        \\say('one object for two sheets', new Set(rules).size === 3 && new Set(rules.map((r) => r.style)).size === 3);
        \\say('the sheet of a rule', rules.every((r, i) => r.parentStyleSheet === sheets[i] && sheets[i].ownerNode === hosts[i].shadowRoot.firstChild));
        \\rules[1].style.setProperty('z-index', '5'); say('a declaration', hosts.map(styleOf).join() === '1,5,1' && rules.map((r) => r.style.zIndex).join() === '1,5,1');
        \\sheets[2].disabled = true; say('disabled', hosts.map(styleOf).join() === '1,5,auto' && sheets.map((s) => s.disabled).join() === 'false,false,true');
        \\sheets[2].disabled = false; hosts[0].shadowRoot.firstChild.media = 'print'; say('media', hosts.map(styleOf).join() === 'auto,5,1' && sheets.map((s) => s.media.mediaText).join() === 'print,,');
        \\sheets[2].media.mediaText = 'print'; say('mediaText', hosts.map(styleOf).join() === 'auto,5,auto');
        \\sheets[2].media.mediaText = 'all'; sheets[2].deleteRule(0); say('a rule went', hosts.map(styleOf).join() === 'auto,5,auto' && sheets.map((s) => s.cssRules.length).join() === '31,31,30');
        \\hosts[0].shadowRoot.firstChild.media = ''; const next = component(text); say('a new one', styleOf(next) === '1' && styleOf(hosts[0]) === '1');
        \\globalThis.held = [sheets[0], rules[1]]; hosts.concat(next).forEach((h) => h.remove());
        \\say('a sheet with no element', held[0].cssRules.length === 31 && held[0].ownerNode === null && held[1].cssText === '.a { z-index: 5; position: relative; }');
        \\said.length === 0 ? 'ok' : said.join()
    );
    try fixture.collect();
    try fixture.expectOk("held[0].cssRules[30].selectorText === '.a29:hover, b > .c29' && held[1].parentStyleSheet.cssRules.length === 31 ? 'ok' : 'what was held'");
    // The sheets of a document that ends.
    try fixture.expectOk(
        \\(() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')), inner = frame.contentDocument;
        \\  inner.body.innerHTML = '<style>.z { top: 0; left: 0; right: 0 }</style>' + ('<style>' + text + '</style>').repeat(4) + '<p class=a>x</p>';
        \\  if (inner.defaultView.getComputedStyle(inner.querySelector('p')).zIndex !== '1') throw new Error('the style of the frame');
        \\  held = [inner.querySelectorAll('style')[2], inner.styleSheets[3], inner.styleSheets[4].cssRules[3]]; frame.remove();
        \\})(); 'ok'
    );
    try loop_settle.settle(fixture.browser);
    try fixture.collect();
    try fixture.expectOk("held[1].cssRules.length === 31 && held[1].cssRules[1].selectorText === '.a0:hover, b > .c0' && held[2].cssText === '.a2:hover, b > .c2 { top: 2px; }' && held[0].sheet?.cssRules.length !== 0 ? 'ok' : 'after the frame'");
}

/// Trees with style elements of a few texts, and what a script does to them in any order, beside a model of each sheet: its rules in order, whether it
/// applies, and the marks on its rules' objects. After each step the probes of every tree have the styles that the model says.
const walk =
    \\globalThis.TextWalk = class {
    \\  constructor(seed) {
    \\    this.seed = seed; this.bad = []; this.made = 0; this.done = [];
    \\    const rule = (cls, z) => ({ text: '.' + cls + ' { z-index: ' + z + ' }', of: [[cls, z]] });
    \\    this.items = [[rule('a', 1), rule('b', 2), rule('c', 3)], [rule('b', 4), rule('a', 5), rule('d', 6)], [{ text: '@media all { .a { z-index: 7 } .c { z-index: 8 } }', of: [['a', 7], ['c', 8]] }, rule('d', 9)], [rule('c', 10), rule('a', 11), rule('a', 12)]];
    \\    this.trees = [this.tree(document.body.appendChild(document.createElement('div')), 0)];
    \\    for (let i = 1; i < 5; i++) this.trees.push(this.tree(this.trees[0].root.appendChild(document.createElement('div')).attachShadow({ mode: 'open' }), i));
    \\  }
    \\  next(n) { this.seed ^= this.seed << 13; this.seed ^= this.seed >>> 17; this.seed ^= this.seed << 5; return (this.seed >>> 0) % n; }
    \\  say(what) { if (this.bad.length < 4) this.bad.push(what + ' after ' + this.done.slice(-5).join()); }
    \\  tree(root, id) { const probes = {}; for (const cls of 'abcd') { probes[cls] = root.appendChild(document.createElement('b')); probes[cls].className = cls; probes[cls].style.position = 'relative'; } return { root, id, probes, styles: [] }; }
    \\  // What a sheet of `text`, a list of items, begins with.
    \\  fresh(style) { style.rules = style.text.map((item) => ({ of: item.of.map((r) => [...r]), group: item.of.length > 1, mark: undefined })); style.off = false; style.media = style.element.media; style.sheet = style.element.sheet; }
    \\  words(text) { return text.map((item) => item.text).join(' '); }
    \\  one(list) { return list[this.next(list.length)]; }
    \\  any() { const all = this.trees.flatMap((tree) => tree.styles.map((style) => [tree, style])); return all.length ? this.one(all) : [null, null]; }
    \\  put(tree, style) { const at = this.next(tree.styles.length + 1); tree.root.insertBefore(style.element, tree.styles[at]?.element ?? tree.probes.a); tree.styles.splice(at, 0, style); this.fresh(style); }
    \\  add() { const tree = this.one(this.trees); if (tree.styles.length > 5) return; const text = this.one(this.items), element = document.createElement('style'); element.textContent = this.words(text); this.put(tree, { element, text, media: '' }); }
    \\  gone() { const [tree, style] = this.any(); if (!style) return; style.element.remove(); tree.styles.splice(tree.styles.indexOf(style), 1); }
    \\  over() { const [tree, style] = this.any(); if (!style) return; tree.styles.splice(tree.styles.indexOf(style), 1); this.put(this.one(this.trees), style); }
    \\  again() { const [, style] = this.any(); if (!style) return; style.text = this.next(2) ? this.one(this.items) : [...style.text, ...this.one(this.items)].slice(0, 9); style.element.textContent = this.words(style.text); this.fresh(style); }
    \\  insert() { const [, style] = this.any(); if (!style || style.rules.length > 12) return; const cls = this.one('abcd'), z = 20 + this.made++, at = this.next(style.rules.length + 1); style.sheet.insertRule('.' + cls + ' { z-index: ' + z + ' }', at); style.rules.splice(at, 0, { of: [[cls, z]] }); }
    \\  delete() { const [, style] = this.any(); if (!style || !style.rules.length) return; const at = this.next(style.rules.length); style.sheet.deleteRule(at); style.rules.splice(at, 1); }
    \\  change() { const [, style] = this.any(); if (!style || !style.rules.length) return; const at = this.next(style.rules.length), rule = style.rules[at], in_it = this.next(rule.of.length), z = 20 + this.made++; let object = style.sheet.cssRules[at]; if (rule.group) object = object.cssRules[in_it]; object.style.zIndex = z; rule.of[in_it][1] = z; }
    \\  flag() { const [, style] = this.any(); if (!style) return; style.off = !style.off; style.sheet.disabled = style.off; }
    \\  media() { const [, style] = this.any(); if (!style) return; style.media = this.one(['', 'print', 'all']); if (this.next(2)) style.element.media = style.media; else style.sheet.media.mediaText = style.media; }
    \\  look() {
    \\    const [, style] = this.any(); if (!style) return; const sheet = style.element.sheet;
    \\    if (sheet !== style.sheet || sheet.ownerNode !== style.element) this.say('another sheet');
    \\    if (sheet.cssRules.length !== style.rules.length) this.say(sheet.cssRules.length + ' rules, not ' + style.rules.length);
    \\    if (this.next(2)) return; const at = this.next(style.rules.length || 1), rule = style.rules[at]; if (!rule) return; const object = sheet.cssRules[at];
    \\    if (object.parentStyleSheet !== sheet) this.say('the sheet of a rule'); if (object.mark !== rule.mark) this.say('a mark: ' + object.mark + ', not ' + rule.mark);
    \\    if (!rule.group && object.selectorText + object.style.zIndex !== '.' + rule.of[0][0] + rule.of[0][1]) this.say(object.cssText + ' is not ' + rule.of[0]);
    \\    object.mark = rule.mark = 'm' + this.made++;
    \\  }
    \\  check() {
    \\    for (const tree of this.trees) {
    \\      const want = { a: 'auto', b: 'auto', c: 'auto', d: 'auto' };
    \\      for (const style of tree.styles) if (!style.off && style.media !== 'print') for (const rule of style.rules) for (const [cls, z] of rule.of) want[cls] = String(z);
    \\      for (const cls of 'abcd') { const got = getComputedStyle(tree.probes[cls]).zIndex; if (got !== want[cls]) this.say('tree ' + tree.id + ' .' + cls + ' is ' + got + ', not ' + want[cls]); }
    \\    }
    \\  }
    \\  steps(count) {
    \\    const acts = ['add', 'add', 'add', 'gone', 'over', 'again', 'insert', 'delete', 'change', 'flag', 'media', 'look', 'look'];
    \\    for (let i = 0; i < count && !this.bad.length; i++) { const name = this.one(acts); this.done.push(name); this[name](); if (this.next(3)) this.check(); }
    \\    this.check(); return this.bad.length ? this.bad.join('; ') : 'ok';
    \\  }
    \\};
    \\'ok'
;

test "whatever is done to the style elements of a few texts, each sheet is what was done to it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(walk);
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    for (0..4) |_| {
        var source: [128]u8 = undefined;
        const seed = random.random().intRangeAtMost(u32, 1, std.math.maxInt(i32));
        errdefer std.debug.print("walk of seed {d}\n", .{seed});
        try fixture.expectOk(try std.fmt.bufPrint(&source, "globalThis.walk = new TextWalk({d}); 'ok'", .{seed}));
        for (0..5) |_| {
            try fixture.expectOk("walk.steps(60)");
            try fixture.collect();
        }
        try fixture.expectOk("walk.trees[0].root.remove(); 'ok'");
        try loop_settle.settle(fixture.browser);
    }
}
