//! What a new value of an SVG animation makes stale (GitHub #1479).
//!
//! An SVG animation of a CSS property has another value in each frame. It is a declaration of its target's (SVG Animations 2 2.6, the
//! override style), so the target's style is another one, and what inherits from it. Crane made every style of the document stale instead:
//! a page with a loading icon in a hidden sprite had all of its styles resolved, and its boxes laid out, in each frame.
//!
//! The clock is the Browser's virtual one: a frame comes as soon as the loop has nothing else to do.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const update_counts = dom.style.engine.update_counts;

const Page = struct {
    browser: *browser_mod.Browser,

    fn open(body: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
        errdefer browser.deinit();
        try browser.navigateWithOptions("https://evt657-s.test/page.html", .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        const source = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><link rel=icon href=data:,>", body });
        defer testing.allocator.free(source);
        try page.loadHTML(source, .{ .base_url = "https://evt657-s.test/page.html" });
        const self: Page = .{ .browser = browser };
        // Whatever moves stands still when a script is over, so that the loop comes to its end.
        try page.runScript(
            \\globalThis.each = (f) => document.querySelectorAll('svg').forEach((s) => { if (!s.ownerSVGElement) f(s); });
            \\globalThis.updates = (n) => new Promise((done) => { requestAnimationFrame(function again() { --n > 0 ? requestAnimationFrame(again) : setTimeout(done); }); });
            \\globalThis.$ = (id) => document.getElementById(id);
        );
        try self.ask("the page", "await new Promise((done) => document.readyState === 'complete' ? done() : addEventListener('load', done)); await updates(3); return 'ok';", "ok");
        return self;
    }

    fn document(self: Page) !*runtime.Instance {
        return (self.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    /// What the body `script` of an async function says, while the animations run. OWNED.
    fn said(self: Page, script: []const u8) ![]u8 {
        const page = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; (async () => {{ each((s) => s.unpauseAnimations()); try {{ {s} }} finally {{ each((s) => s.pauseAnimations()); }} }})().then((a) => {{ answer = a; }}, (e) => {{ answer = 'failed: ' + e + ' ' + e.stack; }});", .{script});
        defer testing.allocator.free(source);
        try page.runScript(source);
        try loop_settle.settle(self.browser);
        return page.evaluateScriptToString("String(answer)", testing.allocator);
    }

    fn ask(self: Page, what: []const u8, script: []const u8, answer: []const u8) !void {
        const found = try self.said(script);
        defer testing.allocator.free(found);
        errdefer std.debug.print("{s}\n", .{what});
        try testing.expectEqualStrings(answer, found);
    }

    /// Each element of what the `use` elements of the page show, which no script reaches: its name, fill, opacity and font size. OWNED.
    fn shown(self: Page) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(testing.allocator);
        const root = dom.instance_bridge.getNodeBase(try self.document()) orelse return error.NoNode;
        try shownBelow(root, &out);
        return out.toOwnedSlice(testing.allocator);
    }

    fn shownBelow(node: *dom.NodeBase, out: *std.ArrayList(u8)) !void {
        var child = node.firstChild();
        while (child) |below| : (child = below.next_sibling) {
            const instance = below.registeredInstance() orelse continue;
            const data = dom.element_data.of(instance) orelse continue;
            if (std.mem.eql(u8, data.localName(), "use")) if (dom.tree_helpers.shadowRootForHost(below)) |tree| {
                try out.print(testing.allocator, "{s}[", .{data.findValue(null, "id") orelse "use"});
                try styles(tree, out);
                try out.appendSlice(testing.allocator, "] ");
            };
            try shownBelow(below, out);
        }
    }

    fn styles(node: *dom.NodeBase, out: *std.ArrayList(u8)) !void {
        var child = node.firstChild();
        while (child) |below| : (child = below.next_sibling) {
            const instance = below.registeredInstance() orelse continue;
            const data = dom.element_data.of(instance) orelse continue;
            if (std.mem.startsWith(u8, data.localName(), "animate") or std.mem.eql(u8, data.localName(), "set")) continue;
            const style = (try dom.style.computedStyle(instance, null)) orelse return error.NoStyle;
            defer style.release();
            try out.print(testing.allocator, "{s}", .{data.localName()});
            inline for (.{ .fill, .opacity, .font_size }) |name| {
                try out.append(testing.allocator, ' ');
                try style.style.serializeResolved(name, out, testing.allocator);
            }
            try out.appendSlice(testing.allocator, "; ");
            try styles(below, out);
        }
    }

    fn expectShown(self: Page, what: []const u8, script: []const u8, answer: []const u8) !void {
        try self.ask(what, script, "ok");
        const found = try self.shown();
        defer testing.allocator.free(found);
        errdefer std.debug.print("{s}\n", .{what});
        try testing.expectEqualStrings(answer, found);
    }

    /// How many updates went over every style of the document, how many over the marked ones alone, and the nodes that the layout read for boxes.
    const Work = struct { whole: u32, marked: u32, visits: u64 };

    fn work(self: Page) !Work {
        const counts = dom.style.engine.styleUpdateCounts(try self.document()) orelse return error.NoCounts;
        const caller = @backingInt(update_counts.Caller.rendering);
        const layout = html.platform_state.of(self.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
        return .{ .whole = counts.full[caller], .marked = counts.marked[caller], .visits = platform.adapter.layoutVisits(layout) };
    }

    /// The work of ten updates.
    fn tenUpdates(self: Page) !Work {
        const before = try self.work();
        try self.ask("ten updates", "await updates(10); return 'ok';", "ok");
        const after = try self.work();
        return .{ .whole = after.whole - before.whole, .marked = after.marked - before.marked, .visits = after.visits - before.visits };
    }
};

/// Somebody waits for styles, and somebody for boxes, as on nearly every page: a rule with a transition, and a ResizeObserver.
const waiting =
    \\<style>b { transition: color 1s } svg { display: block }</style><body><p id="first">text</p><script>new ResizeObserver(() => {}).observe(document.getElementById('first'));
    \\for (let i = 0; i < 40; i++) document.body.append(Object.assign(document.createElement('p'), { innerHTML: 'row <b>' + i + '</b>' }));</script>
;

fn forever(comptime attribute: []const u8, comptime from: []const u8, comptime to: []const u8) []const u8 {
    return "<animate attributeName=\"" ++ attribute ++ "\" from=\"" ++ from ++ "\" to=\"" ++ to ++ "\" dur=\"2s\" repeatCount=\"indefinite\"/>";
}

/// A hidden sprite with a loading icon, and a drawing that is shown: a shape that changes its colour, and one that fades.
const two_drawings = waiting ++ "<svg id=\"hidden\" style=\"display: none\"><symbol id=\"icon\"><path d=\"M0 0h9\">" ++ forever("opacity", "1", "0") ++ "</path></symbol></svg>" ++
    "<svg id=\"shown\" width=\"90\" height=\"90\"><rect id=\"r\" width=\"9\" height=\"9\">" ++ forever("fill", "red", "blue") ++ "</rect><circle r=\"5\"><set attributeName=\"stroke\" to=\"red\" begin=\"0s;indefinite\" dur=\"0.01s\" repeatCount=\"indefinite\"/>" ++ forever("opacity", "0", "1") ++ "</circle></svg>";

test "evt657 svg samples: a new value is no change of the whole document, whether its target is shown or not" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open(two_drawings);
    defer page.browser.deinit();
    try page.ask("the colour moves", "const c = () => getComputedStyle($('r')).fill, was = c(); await updates(4); return c() !== was;", "true");
    const cost = try page.tenUpdates();
    errdefer std.debug.print("ten updates: {d} went over every style, {d} over the marked ones, and the layout read {d} nodes\n", .{ cost.whole, cost.marked, cost.visits });
    try testing.expectEqual(@as(u32, 0), cost.whole);
    try testing.expect(cost.marked >= 10);
    try testing.expectEqual(@as(u64, 0), cost.visits);
}

test "evt657 svg samples: what a new value reaches has it: the target, what inherits from it, and the boxes" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open(waiting ++
        \\<svg id="svg" width="100" height="50"><animate id="wide" attributeName="width" from="100" to="300" begin="1s" dur="2s" fill="freeze"/>
        \\<g id="g"><set attributeName="fill" to="lime" begin="1s" end="3s"/><set attributeName="font-size" to="30" begin="1s" end="3s"/><rect id="r" width="9" height="9"/><rect id="own" fill="red" width="9" height="9"/>
        \\<foreignObject width="200" height="200"><p id="em">x</p></foreignObject></g><set href="#own" attributeName="stroke" to="blue" begin="2s" end="4s"/></svg>
    );
    defer page.browser.deinit();
    try page.ask("at each second",
        \\const said = [];
        \\for (const at of [0, 1.5, 2.5, 3.5, 5, 0.5]) {
        \\  svg.setCurrentTime(at); await updates(2);
        \\  const of = (e, name) => getComputedStyle(e)[name].replace('rgb', '').replace(/ /g, '');
        \\  said.push([at, of(g, 'fill'), of(r, 'fill'), of(own, 'fill'), of(own, 'stroke'), of(em, 'fontSize'), Math.round(svg.getBoundingClientRect().width / 10) * 10].join(' '));
        \\}
        \\return said.join('; ');
    , "0 (0,0,0) (0,0,0) (255,0,0) none 16px 100; 1.5 (0,255,0) (0,255,0) (255,0,0) none 30px 150; 2.5 (0,255,0) (0,255,0) (255,0,0) (0,0,255) 30px 250; 3.5 (0,0,0) (0,0,0) (255,0,0) (0,0,255) 16px 300; 5 (0,0,0) (0,0,0) (255,0,0) none 16px 300; 0.5 (0,0,0) (0,0,0) (255,0,0) none 16px 100");
}

test "evt657 svg samples: what a use element shows has the new values too, of its own animations and of those around it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open(waiting ++
        \\<svg id="svg" width="300" height="100"><symbol id="icon"><g id="inner"><path id="p" d="M0 0h9" fill="red"><animate id="fade" attributeName="opacity" values="0;1" dur="10s" fill="freeze"/></path></g></symbol><rect id="plain" width="9" height="9"/>
        \\<g><set attributeName="fill" to="lime" begin="2s" end="4s"/><use id="a" href="#icon"/><use id="b" href="#plain"/></g><use id="c" href="#icon"><set attributeName="font-size" to="30px" begin="2s" end="4s"/></use></svg>
    );
    defer page.browser.deinit();
    const at = "svg.pauseAnimations(); svg.setCurrentTime({d}); await updates(2); return 'ok';";
    try page.expectShown("at 0", std.fmt.comptimePrint(at, .{0}), "a[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; path rgb(255, 0, 0) 0 16px; ] b[rect rgb(0, 0, 0) 1 16px; ] c[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; path rgb(255, 0, 0) 0 16px; ] ");
    try page.expectShown("at 3", std.fmt.comptimePrint(at, .{3}), "a[symbol rgb(0, 255, 0) 1 16px; g rgb(0, 255, 0) 1 16px; path rgb(255, 0, 0) 0.3 16px; ] b[rect rgb(0, 255, 0) 1 16px; ] c[symbol rgb(0, 0, 0) 1 30px; g rgb(0, 0, 0) 1 30px; path rgb(255, 0, 0) 0.3 30px; ] ");
    try page.expectShown("at 5", std.fmt.comptimePrint(at, .{5}), "a[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; path rgb(255, 0, 0) 0.5 16px; ] b[rect rgb(0, 0, 0) 1 16px; ] c[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; path rgb(255, 0, 0) 0.5 16px; ] ");
    try page.expectShown("other values while the time stands still", "svg.pauseAnimations(); fade.setAttribute('values', '0;0.5'); await updates(2); return 'ok';", "a[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; path rgb(255, 0, 0) 0.25 16px; ] b[rect rgb(0, 0, 0) 1 16px; ] c[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; path rgb(255, 0, 0) 0.25 16px; ] ");
    try page.expectShown("another shape in the symbol", "svg.pauseAnimations(); p.remove(); inner.innerHTML = '<rect width=\"9\" height=\"9\"><animate attributeName=\"opacity\" values=\"1;0\" dur=\"10s\"/></rect>'; await updates(2); return 'ok';", "a[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; rect rgb(0, 0, 0) 0.5 16px; ] b[rect rgb(0, 0, 0) 1 16px; ] c[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; rect rgb(0, 0, 0) 0.5 16px; ] ");
    try page.expectShown("and later", std.fmt.comptimePrint(at, .{8}), "a[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; rect rgb(0, 0, 0) 0.2 16px; ] b[rect rgb(0, 0, 0) 1 16px; ] c[symbol rgb(0, 0, 0) 1 16px; g rgb(0, 0, 0) 1 16px; rect rgb(0, 0, 0) 0.2 16px; ] ");
}

const chance =
    \\let seed = 20261225; const pick = (n) => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 8) % n; }, one = (list) => list[pick(list.length)];
    \\const NS = 'http://www.w3.org/2000/svg', make = (name) => document.createElementNS(NS, name);
    \\const VALUES = { fill: ['red', 'lime', 'currentColor', 'inherit', '#123456'], color: ['blue', 'teal', 'rgb(1, 2, 3)'], opacity: ['0', '0.5', '1'], 'stroke-width': ['1', '5', '9px'], 'font-size': ['10', '20px', '2em'], display: ['none', 'inline'], visibility: ['hidden', 'visible'], width: ['10', '90', '200'], height: ['10', '60'], x: ['1', '30'], 'letter-spacing': ['0', '4'] };
    \\const top = document.body.appendChild(document.createElement('div')); top.innerHTML = '<style>g rect { stroke-width: 2 } .k { fill: rgb(9, 9, 9) } text { transition: opacity 1s }</style><svg id="one" width="100" height="40"><symbol id="sym"><g><rect width="5" height="5"/></g></symbol><g><use href="#sym"/></g></svg><i>between</i><svg id="two" width="50" height="50"><use href="#sym"/></svg>';
    \\const svgs = [...top.querySelectorAll('svg')], shapes = () => [...top.querySelectorAll('g, rect, text, svg, foreignObject, use')], moving = () => [...top.querySelectorAll('animate, set, animateTransform')];
    \\const shape = () => { const e = make(one(['g', 'g', 'rect', 'text', 'foreignObject', 'use'])); if (e.nodeName === 'use') { const t = one([...top.querySelectorAll('g, rect, symbol')]); t.id ||= 'n' + pick(1e6); e.setAttribute('href', '#' + t.id); } if (e.nodeName === 'text') e.textContent = 'some text'; if (e.nodeName === 'foreignObject') e.innerHTML = '<p xmlns="http://www.w3.org/1999/xhtml" style="margin: 0; width: 3em; border: 1px solid">x</p>'; if (e.nodeName !== 'g' && e.nodeName !== 'text' && e.nodeName !== 'use') { e.setAttribute('width', 20 + pick(50)); e.setAttribute('height', 20); } if (!pick(3)) e.setAttribute('class', 'k'); if (!pick(4)) e.setAttribute('fill', one(VALUES.fill)); return e; };
    \\const animation = () => { if (!pick(6)) { const t = make('animateTransform'); for (const [k, v] of Object.entries({ attributeName: 'transform', type: 'translate', from: '0', to: String(10 + pick(90)), begin: pick(4) + 's', dur: 1 + pick(4) + 's', fill: one(['freeze', 'remove']) })) t.setAttribute(k, v); return t; }
    \\  const name = one(Object.keys(VALUES)), set = !pick(3), e = make(set ? 'set' : 'animate'); e.setAttribute('attributeName', name); e.setAttribute('begin', pick(5) + 's'); e.setAttribute('dur', 1 + pick(5) + 's'); e.setAttribute('to', one(VALUES[name])); e.setAttribute('fill', one(['freeze', 'remove'])); if (!set) { e.setAttribute('from', one(VALUES[name])); if (!pick(4)) e.setAttribute('additive', 'sum'); if (!pick(4)) e.setAttribute('repeatCount', '3'); } return e; };
    \\const holders = () => [...top.querySelectorAll('g, svg, symbol')];
    \\for (let i = 0; i < 8; i++) one(holders()).append(shape()); for (let i = 0; i < 8; i++) one(shapes()).append(animation());
    \\globalThis.turn = async () => { for (let n = 1 + pick(3); n > 0; n--) switch (pick(12)) {
    \\  case 0: one(holders()).append(shape()); break; case 1: { const l = shapes().filter((e) => e.nodeName !== 'svg'); if (l.length > 6) one(l).remove(); break; } case 2: one(shapes()).append(animation()); break; case 3: { const l = moving(); if (l.length > 4) one(l).remove(); break; }
    \\  case 4: { const l = moving(); if (l.length) { const e = one(l), name = e.getAttribute('attributeName'); if (VALUES[name]) e.setAttribute(one(['to', 'from']), one(VALUES[name])); } break; } case 5: { const l = shapes(), e = one(l), to = one(holders()); if (!e.contains(to) && e.nodeName !== 'svg') to.append(e); break; }
    \\  case 6: one(shapes()).setAttribute(one(['fill', 'color', 'font-size']), one(['red', '12', 'inherit'])); break; case 7: { const l = moving(); if (l.length) { const e = one(l), t = one(shapes()); t.id ||= 'n' + pick(1e6); e.setAttribute('href', '#' + t.id); } break; }
    \\  case 8: one(shapes()).style.fill = one(['', 'gold !important', 'red']); break; default: one(svgs).setCurrentTime(pick(80) / 10); } await updates(1 + pick(3)); };
    \\const NAMES = ['fill', 'color', 'opacity', 'strokeWidth', 'fontSize', 'display', 'visibility', 'width', 'height', 'letterSpacing', 'transform'];
    \\globalThis.state = () => [...top.querySelectorAll('*')].filter((e) => !(e instanceof SVGAnimationElement) && e.nodeName !== 'style').map((e) => { const s = getComputedStyle(e), b = e.getBoundingClientRect(); return e.nodeName + ' ' + NAMES.map((k) => s[k]).join(' ') + ' ' + [b.x, b.y, b.width, b.height].map((x) => x.toFixed(2)).join(' '); }).join('\n');
    \\each((s) => s.pauseAnimations()); 'ok'
;

test "evt657 svg samples: 200 random changes of animations, targets and times leave no style and no box behind" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open(waiting);
    defer page.browser.deinit();
    try (page.browser.current_context orelse return error.NoPage).runScript("{" ++ chance ++ "}");
    const engine = dom.style.engine.engineOf(try page.document()) orelse return error.NoStyleEngine;
    for (0..if (builtin.mode == .debug) 80 else 200) |turn| {
        errdefer std.debug.print("turn {d}\n", .{turn});
        const kept = try page.said("await turn(); each((s) => s.pauseAnimations()); await updates(1); return state();");
        defer testing.allocator.free(kept);
        if (std.mem.startsWith(u8, kept, "failed")) try testing.expectEqualStrings("", kept);
        const kept_shown = try page.shown();
        defer testing.allocator.free(kept_shown);
        // Every style of the document is stale from here on.
        engine.animatedOverrideStyleChanged();
        const made = try page.said("each((s) => s.pauseAnimations()); return state();");
        defer testing.allocator.free(made);
        try testing.expectEqualStrings(made, kept);
        const made_shown = try page.shown();
        defer testing.allocator.free(made_shown);
        try testing.expectEqualStrings(made_shown, kept_shown);
    }
}
