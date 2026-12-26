//! Lane bind621 (GitHub #1080): the declarations of a style rule are read when something first asks for them.
//!
//! A page that links a framework's sheet uses few of its rules, and three fifths of what a rule cost was its declarations: each value parsed, checked and
//! kept. They stay in the sheet's text until the rule first matches an element or script asks for them.
//!
//! - a rule that nobody asks for takes the heap for itself and its selector alone, and one that is asked for its declarations once;
//! - whatever a page asks, a long sheet, whose declarations are read late, answers as the same rules in a short one do, whose are read at once;
//! - a rule that script holds keeps them when its sheet is gone.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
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

test "a rule that nobody asks for keeps its declarations in the sheet's text" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // (A list of transforms is a block of the heap for each rule that has read it.)
    const load = "globalThis.sheet ??= new CSSStyleSheet(); sheet.replaceSync('.a { transform: translate(1px, 2px) rotate(3deg); color: red }'.repeat(400)); sheet.cssRules.length === 400 ? 'ok' : 'no: ' + sheet.cssRules.length";
    try fixture.expectOk(load);
    const asked = try Asked.of(&fixture, load);
    errdefer std.debug.print("{d} blocks for 400 rules\n", .{asked});
    // Each rule: itself with its selector, and its selector's text. The text and the list of the rules, which grows, beside.
    try testing.expect(asked < 400 * 2 + 80);
    // Script that asks gets them, and each is read once.
    const read = "(() => { let n = 0; for (const rule of sheet.cssRules) n += rule.style.length; return n === 800 ? 'ok' : 'no: ' + n; })()";
    try fixture.expectOk(read);
    const again = try Asked.of(&fixture, read);
    errdefer std.debug.print("{d} blocks for the declarations of 400 rules read again\n", .{again});
    try testing.expect(again < 400);
}

test "nor in a component's sheet of a kilobyte or two" {
    // GitHub #1129: a component has a sheet of its own, and few of its rules match in one instance.
    var fixture = try Fixture.start();
    defer fixture.stop();
    const load = "globalThis.sheet ??= new CSSStyleSheet(); sheet.replaceSync('.a { transform: translate(1px, 2px) rotate(3deg); color: red }'.repeat(24)); sheet.cssRules.length === 24 ? 'ok' : 'no: ' + sheet.cssRules.length";
    try fixture.expectOk(load);
    const asked = try Asked.of(&fixture, load);
    errdefer std.debug.print("{d} blocks for 24 rules in 1.5 KB\n", .{asked});
    // A rule and its selector's text, and beside them the text, the list of the rules and what the sheet has once.
    try testing.expect(asked < 24 * 2 + 20);
}

/// The same rules in a sheet as long as they are and in one that is longer than most, `long` and `short`, and what a page may ask of each. A sheet of all of
/// them is long enough for its declarations to be read late, so that they are compared by halves, which are not.
const both =
    \\globalThis.rules = `.a { color: red; margin: 1px 2px }
    \\  .b { transform: translate(1px, 2px); --x: 3px } .c, .d > .e:hover { width: calc(1px + var(--x)) !important; width: 5px }
    \\  .quoted::before { content: "a } b { c"; font-family: "Segoe UI", sans-serif } .comment { /* } */ top: 1px; /* { */ left: 2px }
    \\  .escaped { \\63olor: blue } .url { background-image: url(data:image/png;base64,AA==) } .set { background-image: image-set("a.png" 1x) }
    \\  .nested { color: red; .b & { color: blue } left: 1px } .wrong { color: ; colour: red; width: 1px 2px; height: 3px } .empty {} .blank {   }
    \\  .brackets { grid-template-columns: [a b] 1fr [c]; width: calc((1px + 2px) * 3) } .important { color: RED!IMPORTANT; color: blue }
    \\  @media all { .in-media { border: 1px solid green; & .f { top: 0 } } } @media print { .in-print { color: red } }
    \\  @layer x { .in-layer { all: unset; opacity: .5 } } @supports (color: red) { .in-supports { animation: spin 1s; transition: all 1s } }
    \\  .var { color: var(--c, "x"); background: var(--d) } .last-one { z-index: 3; bottom: 1px }`;
    \\globalThis.halves = [rules.slice(0, rules.indexOf('\n  .nested')), rules.slice(rules.indexOf('\n  .nested'))];
    \\globalThis.sheets = (text = rules) => ['', ' '.repeat(5000)].map((more) => { const s = new CSSStyleSheet(); s.replaceSync(text + more); return s; });
    \\globalThis.each = (list, say) => { const out = []; const go = (l) => { for (const r of l) { out.push(say(r)); if (r.cssRules) go(r.cssRules); } }; go(list); return out.join('\n'); };
    \\globalThis.same = (what, say) => halves.map((half) => { const [x, y] = sheets(half).map(say); return x === y ? '' : what + ': ' + y + '\nand not\n' + x + '\n'; }).join('');
    \\halves.every((half) => half.length > 400 && half.length < 1000) ? 'ok' : 'halves of ' + halves.map((half) => half.length)
;

test "whatever script asks of a rule, it is answered as if its declarations had been read with the sheet" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(both);
    try fixture.expectOk(
        \\(() => {
        \\  const styles = (say) => (s) => each(s.cssRules, (r) => r.style ? say(r) : '-');
        \\  const bad = same('cssText', (s) => each(s.cssRules, (r) => r.cssText)) +
        \\    same('its style', styles((r) => [...r.style].map((n) => n + '=' + r.style.getPropertyValue(n) + r.style.getPropertyPriority(n)).join())) +
        \\    same('one property', styles((r) => r.style.color + r.style.getPropertyValue('--x') + r.style.margin)) +
        \\    same('its style map', styles((r) => [...r.styleMap ?? []].map(([n, v]) => n + ':' + v).join())) +
        \\    same('a property that is set', styles((r) => { r.style.color = 'green'; r.style.removeProperty('width'); return r.cssText; })) +
        \\    same('its text that is set', styles((r) => { r.style.cssText = 'left: 9px'; return r.cssText; })) +
        \\    same('a selector that is set', (s) => each(s.cssRules, (r) => { if (r.selectorText) r.selectorText = 'i.j'; return r.cssText; })) +
        \\    same('a rule beside', (s) => { s.insertRule('.new { color: red }', 1); s.deleteRule(3); s.cssRules[2].insertRule?.('.k { top: 0 }'); return each(s.cssRules, (r) => r.cssText); }) +
        \\    same('its last', (s) => s.cssRules[s.cssRules.length - 1].cssText);
        \\  return bad || 'ok';
        \\})()
    );
}

test "an element has the style that its rules give it, whenever their declarations are read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(both);
    try fixture.expectOk(
        \\(() => {
        \\  const names = [...rules.matchAll(/\.([a-z-]+)/g)].map((m) => m[1]);
        \\  document.body.innerHTML = '<div style="--c: rgb(9, 9, 9); --d: rgb(8, 8, 8)">' + [...new Set(names)].map((n) => `<p class="${n}">x<b class="f">y</b></p>`).join('') + '</div>';
        \\  const wanted = ['color', 'margin-left', 'transform', 'width', 'top', 'left', 'background-image', 'height', 'grid-template-columns', 'border-left-style', 'opacity', 'animation-name', 'transition-duration', 'z-index', 'background-color', '--x'];
        \\  const all = (s) => {
        \\    document.adoptedStyleSheets = [s];
        \\    const out = [...document.body.querySelectorAll('*')].map((e) => { const c = getComputedStyle(e); return e.className + ': ' + wanted.map((n) => c.getPropertyValue(n)).join() + getComputedStyle(e, '::before').content; }).join('\n');
        \\    document.adoptedStyleSheets = [];
        \\    return out;
        \\  };
        \\  const bad = same('computed', all) + same('computed, and then its text', (s) => all(s) + each(s.cssRules, (r) => r.cssText)) + same('its text, and then computed', (s) => each(s.cssRules, (r) => r.cssText) + all(s));
        \\  if (!/red|rgb\(255, 0, 0\)/.test(all(sheets()[1]))) return 'no rule applies';
        \\  return bad || 'ok';
        \\})()
    );
}

test "a rule that script holds has its declarations when its sheet is gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(both);
    try fixture.expectOk(
        \\(() => {
        \\  const [, s] = sheets(), first = s.cssRules[0], group = [...s.cssRules].find((r) => r.media), last = s.cssRules[s.cssRules.length - 1];
        \\  s.replaceSync('');
        \\  if (first.cssText !== '.a { color: red; margin: 1px 2px; }' || first.parentStyleSheet !== null) return 'the first: ' + first.cssText;
        \\  if (last.style.zIndex !== '3') return 'the last: ' + last.cssText;
        \\  if (group.cssRules[0].style.borderTopColor !== 'green') return 'one in a group: ' + group.cssText;
        \\  const style = document.head.appendChild(document.createElement('style')); style.textContent = rules + ' '.repeat(5000);
        \\  const held = style.sheet.cssRules[1]; style.remove();
        \\  return held.style.transform === 'translate(1px, 2px)' ? 'ok' : 'of a style element: ' + held.cssText;
        \\})()
    );
}
