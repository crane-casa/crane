//! A view transition takes the time that its animations say, of boxes that are where the page has them, and holds the page while its update callback works (CSS View Transitions 1; GitHub #2504).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(want, said);
}

const begin =
    \\document.head.innerHTML = '<style>body { margin: 0 } :root { view-transition-name: none } #a { view-transition-name: a; position: absolute; left: 100px; top: 20px; width: 100px; height: 50px } #a.b { left: 300px; width: 200px } ::view-transition-group(*), ::view-transition-old(*), ::view-transition-new(*) { animation-duration: 10s; animation-delay: -5s; animation-play-state: paused; animation-timing-function: linear }</style>';
    \\document.body.innerHTML = '<div id=a></div>'; globalThis.said = []; const root = document.documentElement;
    \\globalThis.of = (pseudo, ...names) => names.map((name) => getComputedStyle(root, `::view-transition${pseudo}`)[name]).join(' ');
    \\globalThis.names = () => document.getAnimations().map((one) => `${one.animationName.replace('-ua-', '')} of ${one.effect.pseudoElement.slice(18)}`).sort().join(', ');
    \\globalThis.go = (update) => { globalThis.one = document.startViewTransition(update); one.finished.then(() => said.push('finished'), () => said.push('finished badly')); one.ready.then(() => said.push('ready'), (e) => said.push(e.name)); };
;

fn lasts() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    try page.run("go(() => a.classList.add('b')); one.ready.then(() => { said.push(names(), of('-group(a)', 'width', 'height', 'transform'), document.getAnimations()[0].effect.getKeyframes().map((frame) => `${frame.width} ${frame.height} ${frame.transform}`).join(' to ')); });");
    try page.settle();
    // Half of the way, and there it stays: nothing ends a transition whose animations are paused.
    try expect(page, "ready|mix-blend-mode-plus-lighter of new(a), mix-blend-mode-plus-lighter of old(a), view-transition-fade-in of new(a), view-transition-fade-out of old(a), view-transition-group-anim-a of group(a)" ++
        "|150px 50px matrix(1, 0, 0, 1, 200, 20)|100px 50px matrix(1, 0, 0, 1, 100, 20) to 200px 50px matrix(1, 0, 0, 1, 300, 20)", "said.splice(0).join('|')");
    try expect(page, "0.5 plus-lighter|0.5 plus-lighter|isolate", "[of('-old(a)', 'opacity', 'mixBlendMode'), of('-new(a)', 'opacity', 'mixBlendMode'), of('-image-pair(a)', 'isolation')].join('|')");
    // What moves meanwhile moves its end, and no animation begins again.
    try page.run("globalThis.before = document.getAnimations(); a.style.left = '500px';");
    try page.settle();
    try expect(page, "true matrix(1, 0, 0, 1, 300, 20)", "document.getAnimations().every((one, i) => one === before[i]) + ' ' + of('-group(a)', 'transform')");
    try expect(page, "", "said.join()");
    // They end, and it with them.
    try page.run("document.getAnimations().forEach((one) => one.finish());");
    try page.settle();
    try expect(page, "finished 0 null auto", "[said.splice(0).join(), document.getAnimations().length, String(document.activeViewTransition), of('-group(a)', 'width')].join(' ')");
    // One that goes and one that comes, each alone; and one that is turned.
    try page.run("a.className = ''; a.style.cssText = 'left: 0; top: 0; transform: translate(10.5px, 20.25px) rotate(90deg)'; go(() => { a.style.viewTransitionName = 'c'; }); one.ready.then(() => said.push(names(), of('-group(a)', 'transform', 'width', 'height'), of('-group(c)', 'transform')));");
    try page.settle();
    try expect(page, "ready|view-transition-fade-in of new(c), view-transition-fade-out of old(a)|matrix(0, 1, -1, 0, 10.5, 20.25) 100px 50px|matrix(0, 1, -1, 0, 10.5, 20.25)", "said.splice(0).join('|')");
    // A window of another size.
    try page.run("a.style.viewTransitionName = 'a';");
}

test "a view transition lasts as long as its animations, from where its elements were to where they are (GitHub #2504)" {
    try helpers.onFreshThread(lasts);
}

fn holds() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    // No frame, and no animation, while the callback has not answered; and a pointer finds nothing but the page.
    try page.run(
        \\document.head.firstChild.sheet.insertRule('@keyframes k { from { color: red } }'); document.head.firstChild.sheet.insertRule('.k { animation: k 1ms }'); root.addEventListener('animationend', (e) => { if (e.animationName === 'k') said.push('animated'); });
        \\go(() => new Promise((done) => { said.push('called ' + document.elementFromPoint(150, 30).localName); a.classList.add('k'); requestAnimationFrame(() => said.push('frame')); setTimeout(() => { said.push('answered'); done(); }, 100); }));
    );
    try page.settle();
    try expect(page, "called html,answered,ready", "said.slice(0, 3).join()");
    // (What is over the page then are the boxes of the transition, which are the document element's: GitHub #2506.)
    try expect(page, "animated,frame html", "said.slice(3).sort().join() + ' ' + document.elementFromPoint(150, 30).localName");
    // One that is skipped lets the page go on at once.
    try page.run("said.length = 0; go(() => new Promise(() => {})); setTimeout(() => { said.push('skipped'); one.skipTransition(); requestAnimationFrame(() => said.push('frame')); }, 100);");
    try page.settle();
    try expect(page, "skipped,AbortError,frame", "said.filter((one) => !one.startsWith('finished')).join()");
}

test "a view transition holds the page while its update callback works (GitHub #2504)" {
    try helpers.onFreshThread(holds);
}

/// Each of them is over before the next, and what the page is laid out for is not done again for it.
fn skips() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<iframe id=f style=\"width: 300px; height: 200px\"></iframe>'; globalThis.said = []; globalThis.doc = f.contentDocument; doc.documentElement.innerHTML = '<style>::view-transition-group(*) { animation-duration: 600s }</style>';");
    try page.settle();
    // Another size of the window while the callback works, and one while it is shown.
    try page.run("globalThis.go = (update) => { const one = doc.startViewTransition(update); one.ready.then(() => said.push('ready'), (e) => said.push(e.name)); one.finished.then(() => said.push('finished')); return one; }; go(() => { f.style.width = '200px'; });");
    try page.settle();
    try expect(page, "InvalidStateError,finished", "said.splice(0).sort().join()");
    try page.run("go(() => {}).ready.then(() => { f.style.width = '100px'; });");
    try page.settle();
    try expect(page, "ready,finished", "said.splice(0).join()");
}

test "a window of another size skips a view transition (GitHub #2504)" {
    try helpers.onFreshThread(skips);
}
