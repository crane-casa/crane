//! Web Animations 2's groups of effects (4.3, 4.7 to 4.9): `effect.parent` was null and `new GroupEffect([effect])` kept nothing (GitHub #223). No browser has
//! them; the rows are the draft's, as src/dom/animations/groups.zig reads it. The two interface objects are off every other page's window until an animation of
//! a group plays (GitHub #1637, #1638).
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const hidden = @import("hidden_interface_objects.zig");
const interfaces = @import("interfaces");

const url = "https://parse2-groups.test/page";

const script =
    \\// Effects with a number each, and the numbers of a group's children.
    \\globalThis.some = (count) => Array.from({ length: count }, (_, number) => Object.assign(new KeyframeEffect(null, [], 100), { number }));
    \\globalThis.order = (group) => Array.from({ length: group.children.length }, (_, i) => group.children[i].number).join('');
    \\globalThis.refused = (f) => { try { f(); return 'done'; } catch (e) { return e.name; } };
;

const rows = [_][2][]const u8{
    .{ "(() => { const [a, b] = some(2), g = new GroupEffect([a, b]); return [g.children.length, g.children[0] === a, g.children.item(1) === b, g.children.item(2), g.children[2], g.children === g.children, g.children instanceof AnimationNodeList, g.firstChild === a, g.lastChild === b].map(String).join(); })()", "2,true,true,null,undefined,true,true,true,true" },
    .{ "(() => { const [a, b] = some(2), g = new GroupEffect([a, b]); return [a.parent === g, a.previousSibling, a.nextSibling === b, b.previousSibling === a, b.nextSibling].map(String).join(); })()", "true,null,true,true,null" },
    .{ "[new GroupEffect(null), new SequenceEffect([])].map((g) => [g.children.length, g.firstChild, g.lastChild].map(String).join(' ')).join()", "0 null null,0 null null" },
    .{ "(() => { const [a] = some(1); return [a.parent, a.previousSibling, a.nextSibling].map(String).join(); })()", "null,null,null" },
    .{ "(() => { const [a, b, c, d] = some(4), g = new GroupEffect([a]); g.append(b, c); g.prepend(d); const first = order(g); g.prepend(b, d); g.append(a); return first + ' ' + order(g); })()", "3012 1320" },
    .{ "(() => { const [a, b, c, d] = some(4), g = new GroupEffect([a, b]); b.before(c); a.after(d); const first = order(g); a.after(b, c); d.before(); return first + ' ' + order(g); })()", "0321 0123" },
    .{ "(() => { const [a, b, c] = some(3), g = new GroupEffect([a, b]); a.replace(c, b); const first = order(g) + a.parent; b.replace(a, b); c.replace(); return first + ' ' + order(g); })()", "21null 01" },
    .{ "(() => { const [a, b] = some(2), g = new GroupEffect([a, b]); a.remove(); a.remove(); return [order(g), a.parent, b.previousSibling].map(String).join(); })()", "1,null,null" },
    // With no group there is nothing to put an effect beside.
    .{ "(() => { const [a, b] = some(2); a.before(b); a.after(b, a); a.replace(b); return [a.parent, b.parent].map(String).join(); })()", "null,null" },
    .{ "(() => { const [a, b] = some(2), g = new GroupEffect([a]); return [() => a.before(b, a), () => a.after(a)].map(refused).join() + ' ' + order(g); })()", "HierarchyRequestError,HierarchyRequestError 0" },
    // An effect is in one place: a group, or an animation.
    .{ "(() => { const [a, b] = some(2), g = new GroupEffect([a, b]), s = new SequenceEffect([a]); return [order(g), order(s), a.parent === s, a.nextSibling].map(String).join(); })()", "1,0,true,null" },
    .{ "(() => { const [a, b] = some(2), animation = new Animation(a), g = new GroupEffect([a, b]), first = animation.effect; animation.effect = b; return [first, order(g), b.parent, animation.effect === b, new Animation(a).effect === a, g.children.length].map(String).join(); })()", "null,0,null,true,true,0" },
    .{ "(() => { const [a] = some(1), g = new GroupEffect([a, a]); return order(g); })()", "0" },
    // The children of a sequence begin where the one before ends.
    .{ "(() => { const [a, b, c] = some(3); b.updateTiming({ delay: 50, iterations: 2, endDelay: -300 }); const times = () => [a, b, c].map((e) => { const t = e.getComputedTiming(); return t.startTime + '-' + t.endTime; }).join(); const s = new SequenceEffect([a, b, c]), first = times(); new GroupEffect([a, b, c]); return first + ' ' + times(); })()", "0-100,100-50,50-150 0-100,0-0,0-100" },
    .{ "(() => { const a = new KeyframeEffect(document.body, { opacity: [0, 1] }, { duration: 100, easing: 'ease-in' }), s = new SequenceEffect([a, ...some(1)], { iterations: 2 }), c = s.clone(), first = c.firstChild; return [c instanceof SequenceEffect, c !== s, c.children.length, first !== a, first.target === document.body, first.getTiming().easing, first.getKeyframes().length, first.parent === c, a.parent === s, new GroupEffect(null).clone() instanceof SequenceEffect].join(); })()", "true,true,2,true,true,ease-in,2,true,true,false" },
    .{ "[() => new GroupEffect([], -1), () => new GroupEffect([], { iterations: -1 }), () => new SequenceEffect([], { easing: 'none such' }), () => new GroupEffect([], 'x'), () => new GroupEffect(), () => new GroupEffect([1]), () => new GroupEffect([new GroupEffect([])]), () => new GroupEffect([], 100), () => new GroupEffect([], { duration: 'auto', fill: 'both' })].map(refused).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,done,done" },
    // The tree is as whole as a tree of nodes: whoever has one of it has the rest.
    .{ "(() => { globalThis.kept = some(1)[0]; (() => { const g = new GroupEffect([kept, ...some(1)]); g.mark = 1, g.children.mark = 2, g.lastChild.mark = 3; })(); globalThis.list = new GroupEffect(some(2)).children; TestUtils.gc(); return [kept.parent.mark, kept.parent.children.mark, kept.nextSibling.mark, list.length, list[1].number].join(); })()", "1,2,3,2,1" },
    .{ "(() => { let gone = 0; const make = () => { const g = new GroupEffect(some(2)); g.children; return new WeakRef(g); }; const refs = Array.from({ length: 20 }, make); globalThis.refs = refs; return refs.length; })()", "20" },
};

fn grouped() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    try loop_settle.settle(browser);
    try hidden.give(page, interfaces.GroupEffect);
    try hidden.give(page, interfaces.SequenceEffect);
    try page.runScript(script);
    var wrong: usize = 0;
    for (rows) |row| {
        const said = try page.evaluateScriptToString(row[0], testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, row[1], said)) continue;
        wrong += 1;
        std.debug.print("{s}\n   wanted {s}\n   got    {s}\n", .{ row[0], row[1], said });
    }
    // A tree that nobody has goes whole, though its members keep one another. (A WeakRef holds what it names until the end of its job.)
    try loop_settle.settle(browser);
    try page.runScript("TestUtils.gc()");
    const left = try page.evaluateScriptToString("refs.filter((ref) => ref.deref()).length", testing.allocator);
    defer testing.allocator.free(left);
    try testing.expectEqualStrings("0", left);
    try testing.expectEqual(0, wrong);
}

test "parse2_effect_groups: a group has its effects, and an effect its group" {
    try helpers.onFreshThread(grouped);
}
