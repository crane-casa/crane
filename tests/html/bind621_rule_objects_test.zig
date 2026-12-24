//! Lane bind621 (GitHub #621): the objects that a script gets of a style sheet - the sheet's, each rule's, a rule's `style` - are kept while
//! something of the sheet can be reached, and no longer than anybody could tell.
//!
//! The page sees one object for each rule: `sheet.cssRules[0] === sheet.cssRules[0]`, and what a script puts on it is there at the next look, for
//! as long as the sheet, another of its rules or the element that owns it can be reached. Each rule's object was tied to the sheet's and back
//! by private properties, the one back under a name of its own: a script that went over the rules of a sheet once, as every tool does that copies
//! a page's styles, paid 17,000 instructions for each and kept them all for as long as the sheet was there.
//!
//! - a rule's object that script let go of goes with the next young collection, though its sheet stays; one that script put something on stays;
//! - what script put on an object is on it whenever it is reached again, whatever is collected between, by a young collection or a full one,
//!   whichever object of the sheet script holds, whatever rules come and go: of a constructed sheet, of a style element's in the document and in
//!   a shadow tree, of an imported one, in the page and in an isolated world;
//! - a rule that was removed keeps its own rules, and has no parents;
//! - the objects of a frame's sheet live as long as script holds one of them, after the frame.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const natural_collection = @import("natural_collection.zig");
const Fixture = bind621_page.Fixture;

/// `young()`: the engine's young collections, two of them, by themselves.
const young =
    \\globalThis.young = () => { const start = minorCollections(); let made = []; for (let i = 0; i < 1e6 && minorCollections() < start + 2; i++) made = Array.from({ length: 64 }, (_, k) => [k, i, {}]); return made.length; };
    \\'ok'
;

/// The page's objects of the interface `name`, by the Browser's slab.
fn live(fixture: *Fixture, name: []const u8) usize {
    var count: usize = 0;
    var slots = fixture.browser.scope.slab.iterateLive();
    while (slots.next()) |instance| if (std.mem.eql(u8, instance.vtable.name, name)) {
        count += 1;
    };
    return count;
}

test "the objects of a sheet's rules go when script lets go of them, though the sheet stays" {
    var probes: natural_collection.Probes = .{};
    var fixture = try Fixture.start();
    defer fixture.stop();
    try probes.define(try fixture.realm());
    try fixture.expectOk(young);
    try fixture.expectOk(
        \\globalThis.text = Array.from({ length: 400 }, (_, i) => '.r' + i + ' { color: red; top: ' + i + 'px }').join(' ') + '@media all { .m { left: 0 } }';
        \\globalThis.made = new CSSStyleSheet(); made.replaceSync(text);
        \\const e = document.createElement('style'); e.id = 'kept'; e.textContent = text; document.head.append(e);
        \\globalThis.go = (sheet) => { let k = 0; for (const r of sheet.cssRules) k += (r.style ?? r.cssRules[0].style).length + r.cssText.length; return k > 400 ? 'ok' : String(k); };
        \\'ok'
    );
    for (0..2) |_| {
        try fixture.expectOk("go(made)");
        try fixture.expectOk("go(document.getElementById('kept').sheet)");
    }
    try fixture.expectOk("(() => { for (const s of [made, document.getElementById('kept').sheet]) { s.cssRules.mark = 'its list'; s.cssRules[7].mark = 7; s.cssRules[8].style.mark = 8; } return 'ok'; })()");
    for (0..2) |_| {
        try fixture.expectOk("young(); 'ok'");
        try loop_settle.settle(fixture.browser);
    }
    const rules = live(&fixture, "CSSStyleRule");
    const styles = live(&fixture, "CSSStyleProperties");
    errdefer std.debug.print("{d} rules' objects and {d} of their styles are left of 802 twice over\n", .{ rules, styles });
    // Two of each that have a mark, and what a compiled function's frame and its feedback still name.
    try testing.expect(rules <= 10 and styles <= 10);
    try fixture.expectOk("made.cssRules.length === 401 && document.getElementById('kept').sheet.cssRules[400].cssRules[0].selectorText === '.m' ? 'ok' : 'the rules'");
    try fixture.expectOk("[made, document.getElementById('kept').sheet].every((s) => s.cssRules.mark === 'its list' && s.cssRules[7].mark === 7 && s.cssRules[8].style.mark === 8) ? 'ok' : 'a mark is gone'");
}

/// A sheet and what a script does to it and its objects, in any order, beside a model of it: `kids` are the rules that are there, each with
/// the marks that were put on its objects.
const walk =
    \\globalThis.RuleWalk = class {
    \\  constructor(seed, always) { this.seed = seed; this.bad = []; this.made = 0; this.loose = []; this.sheets = []; for (const get of [...always, null, null]) this.add(get); }
    \\  next(n) { this.seed ^= this.seed << 13; this.seed ^= this.seed >>> 17; this.seed ^= this.seed << 5; return (this.seed >>> 0) % n; }
    \\  say(what) { if (this.bad.length < 5) this.bad.push(what); }
    \\  add(get) {
    \\    const sheet = { id: 's' + this.made++, get, held: null, kids: [], marks: {} };
    \\    if (!get) sheet.held = { kind: 'sheet', object: new CSSStyleSheet() };
    \\    this.sheets.push(sheet); for (let i = 0; i < 4; i++) this.insert(sheet, this.objectOf(sheet), sheet.kids, 0);
    \\  }
    \\  // The sheet's object, from what script holds of it.
    \\  objectOf(sheet) {
    \\    const { kind, object } = sheet.held ?? { kind: 'sheet', object: sheet.get() };
    \\    const it = kind === 'sheet' ? object : kind === 'rule' ? object.parentStyleSheet : kind === 'style' ? object.parentRule.parentStyleSheet : object[0].parentStyleSheet;
    \\    this.check(sheet.id, it, sheet.marks, 'mark'); return it;
    \\  }
    \\  // What script put on an object the last time is on it. It gets a mark now, or stays as it was.
    \\  check(what, object, marks, name) {
    \\    if (object.mark !== marks[name]) this.say(what + '.' + name + ' is ' + object.mark + ', not ' + marks[name]);
    \\    if (this.next(3) === 0) object.mark = marks[name] = what + '.' + name + this.made++;
    \\  }
    \\  text(kids, deep) {
    \\    const node = { id: 'k' + this.made++, kids: [], marks: {}, group: deep < 3 && this.next(4) === 0 };
    \\    kids.push(node); const own = deep < 3 ? Array.from({ length: this.next(node.group ? 3 : 2) }, () => this.text(node.kids, deep + 1)).join(' ') : '';
    \\    return node.group ? '@media (min-width: ' + node.id.slice(1) + 'px) { ' + own + ' }' : '.' + node.id + ' { color: red; ' + own + ' }';
    \\  }
    \\  insert(sheet, owner, kids, deep) {
    \\    const at = this.next(kids.length + 1), made = [], text = this.text(made, deep);
    \\    owner.insertRule(text, at); kids.splice(at, 0, made[0]);
    \\  }
    \\  // One rule of `owner`, looked at, and maybe one below it: script holds it, or its style or its list, from here.
    \\  look(sheet, owner, kids, deep) {
    \\    const list = owner.cssRules, on = sheet.id + '/' + deep;
    \\    if (list !== owner.cssRules) this.say(on + ': another list');
    \\    if (list.length !== kids.length) return this.say(on + ': ' + list.length + ' rules, not ' + kids.length);
    \\    if (kids.length === 0 || this.next(5) === 0) return this.insert(sheet, owner, kids, deep);
    \\    const at = this.next(kids.length), node = kids[at], rule = list[at], what = sheet.id + '.' + node.id;
    \\    if (rule !== list[at] || rule !== owner.cssRules.item(at)) this.say(what + ': another object');
    \\    if (!rule.cssText.includes(node.id.slice(1))) this.say(what + ' is ' + rule.cssText);
    \\    if (deep === 0 ? rule.parentRule !== null : rule.parentRule !== owner) this.say(what + ': its parent rule');
    \\    this.check(what, rule, node.marks, 'mark');
    \\    let next = { kind: 'rule', object: rule };
    \\    if (!node.group && this.next(2)) {
    \\      const style = rule.style;
    \\      if (style !== rule.style || style.parentRule !== rule) this.say(what + ': its style');
    \\      this.check(what, style, node.marks, 'style'); if (this.next(2)) next = { kind: 'style', object: style };
    \\    }
    \\    if (this.next(3) === 0) { this.check(what, rule.cssRules, node.marks, 'list'); if (node.kids.length) next = { kind: 'list', object: rule.cssRules }; }
    \\    if (!sheet.get && this.next(2)) sheet.held = next;
    \\    if (deep < 3 && this.next(2)) this.look(sheet, rule, node.kids, deep + 1);
    \\    else if (this.next(6) === 0) this.remove(sheet, owner, kids, at, rule);
    \\  }
    \\  remove(sheet, owner, kids, at, rule) {
    \\    const [node] = kids.splice(at, 1), sheetObject = this.objectOf(sheet);
    \\    owner.deleteRule(at); if (!sheet.get) sheet.held = { kind: 'sheet', object: sheetObject };
    \\    if (this.next(2) && this.loose.length < 8) this.loose.push({ node, object: rule, kind: 'rule' });
    \\  }
    \\  // A rule that was removed, and script holds it or one below it.
    \\  lookLoose() {
    \\    if (this.loose.length === 0) return;
    \\    const at = this.next(this.loose.length), one = this.loose[at];
    \\    if (this.next(4) === 0) return void this.loose.splice(at, 1);
    \\    let rule = one.object; while (rule.parentRule) rule = rule.parentRule;
    \\    if (rule.parentStyleSheet !== null) this.say(one.node.id + ' has a sheet yet');
    \\    this.check(one.node.id, rule, one.node.marks, 'mark'); one.object = rule;
    \\    let node = one.node; while (node.kids.length && this.next(2)) { const i = this.next(node.kids.length); node = node.kids[i]; rule = rule.cssRules[i]; this.check(node.id, rule, node.marks, 'mark'); one.object = rule; }
    \\  }
    \\  step() {
    \\    const sheet = this.sheets[this.next(this.sheets.length)];
    \\    switch (this.next(8)) {
    \\      case 0: this.lookLoose(); break;
    \\      case 1: if (this.next(2)) young(); break;
    \\      default: this.look(sheet, this.objectOf(sheet), sheet.kids, 0);
    \\    }
    \\  }
    \\  steps(n) { for (let i = 0; i < n && !this.bad.length; i++) this.step(); return this.bad.length ? this.bad.join('; ') : 'ok'; }
    \\};
    \\'ok'
;

test "what script puts on an object of a sheet is on it for as long as it can reach one of them" {
    var probes: natural_collection.Probes = .{};
    var world_probes: natural_collection.Probes = .{};
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Each of the two has elements of its own.
    try fixture.expectOk(
        \\for (const who of ['page', 'world']) {
        \\  const own = document.head.appendChild(document.createElement('style')); own.id = who + '-style'; own.textContent = '.first { top: 0 }';
        \\  const host = document.body.appendChild(document.createElement('div')); host.id = who + '-host';
        \\  host.attachShadow({ mode: 'open' }).innerHTML = '<style>.first { top: 0 }</style>';
        \\  const imports = document.head.appendChild(document.createElement('style')); imports.id = who + '-import'; imports.textContent = '@import url("data:text/css,.first{top:0}");';
        \\}
        \\'ok'
    );
    try loop_settle.settle(fixture.browser);
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_rules__", false);
    try probes.define(try fixture.realm());
    try world_probes.define(world);
    try fixture.expectOk(young);
    try Fixture.expectOkIn(world, young);
    for ([_]u32{ 1, 0x9E3779B9, 77 }) |seed| {
        const targets = [_]struct { @TypeOf(world), []const u8 }{ .{ try fixture.realm(), "page" }, .{ world, "world" } };
        for (targets) |target| {
            try Fixture.expectOkIn(target[0], walk);
            var made: [1024]u8 = undefined;
            // (Whatever the last walk left goes.)
            try Fixture.expectOkIn(target[0], try std.fmt.bufPrint(&made,
                \\globalThis.its = [() => document.getElementById('{0s}-style').sheet, () => document.getElementById('{0s}-host').shadowRoot.styleSheets[0], () => document.getElementById('{0s}-import').sheet.cssRules[0].styleSheet];
                \\for (const get of its) {{ const s = get(); while (s.cssRules.length) s.deleteRule(0); delete s.mark; }}
                \\globalThis.walk = new RuleWalk({1d}, its); 'ok'
            , .{ target[1], seed }));
        }
        for (0..12) |_| {
            for (targets) |target| try Fixture.expectOkIn(target[0], "walk.steps(80)");
            try fixture.collect();
        }
    }
}

test "an imported sheet and its rule keep each other, by their media too" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("const e = document.createElement('style'); e.id = 'i'; e.textContent = '@import url(\"data:text/css,.first{top:0}\") print;'; document.head.append(e); 'ok'");
    try loop_settle.settle(fixture.browser);
    // From one end to the other, with nothing between them held.
    try fixture.expectOk(
        \\globalThis.sheet = document.getElementById('i').sheet.cssRules[0].styleSheet; sheet.mark = 'its sheet';
        \\sheet.ownerRule.mark = 'its rule'; sheet.media.mark = 'its media'; sheet.parentStyleSheet.mark = 'the sheet around'; sheet.cssRules[0].mark = 'the rule in it';
        \\sheet.ownerRule === document.getElementById('i').sheet.cssRules[0] && sheet.ownerRule.media === sheet.media ? 'ok' : 'they are not one'
    );
    const marks = "[sheet.mark, sheet.ownerRule.mark, sheet.media.mark, sheet.ownerRule.media.mark, sheet.parentStyleSheet.mark, sheet.cssRules[0].mark].join() === 'its sheet,its rule,its media,its media,the sheet around,the rule in it' ? 'ok' : " ++
        "[sheet.mark, sheet.ownerRule.mark, sheet.media.mark, sheet.parentStyleSheet.mark, sheet.cssRules[0].mark].join()";
    for (0..2) |_| {
        try fixture.collect();
        try fixture.expectOk(marks);
    }
    try fixture.expectOk("globalThis.sheet = null; 'ok'");
    try fixture.collect();
    try fixture.expectOk("globalThis.sheet = document.styleSheets[document.styleSheets.length - 1].cssRules[0].styleSheet; " ++ marks);
}

test "the objects of a frame's sheet live as long as script holds one of them, after the frame" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const frame = document.body.appendChild(document.createElement('iframe')), its = frame.contentDocument;
        \\its.head.innerHTML = '<style>.a { top: 0; & .b { left: 0 } } @media all { .c { top: 1px } }</style>';
        \\const sheet = its.querySelector('style').sheet; sheet.mark = 'sheet'; sheet.cssRules[0].mark = 'a'; sheet.cssRules[0].style.mark = 'its style'; sheet.cssRules[1].cssRules[0].mark = 'c';
        \\globalThis.held = sheet.cssRules[0].cssRules[0]; frame.remove(); 'ok'
    );
    for (0..2) |_| {
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
    }
    try fixture.expectOk(
        \\(() => {
        \\  const a = held.parentRule, sheet = held.parentStyleSheet;
        \\  const got = [a.mark, a.style.mark, a.cssRules[0] === held, sheet.mark, sheet.cssRules[0] === a, sheet.cssRules[1].cssRules[0].mark].join();
        \\  return got === 'a,its style,true,sheet,true,c' ? 'ok' : got;
        \\})()
    );
}
