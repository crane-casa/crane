//! A change that nothing waits for brings no update of the rendering, whoever waits in the page for another (GitHub #59).
//!
//! HTML 8.1.7.3 "update the rendering", step 4, leaves out a document for which "the user agent believes that updating the
//! rendering ... would have no visible effect". Chrome 160 updates nothing for an attribute that no rule and no attr() reads, a
//! class that no rule names, and a tree that is in no document (its own trace: no frame, no style, no layout for 250 changes of
//! each). Crane draws nothing and updates only for somebody who waits: a transition or an animation that a change of style may
//! start, an observer, an element that has the focus and may lose it. While one of them waited, every change of the document's
//! tree got the next frame: 62 a second in a page that kept its state in a data attribute, about 40,000 instructions each, and
//! 425,000 where the changed element had 3,000 children.
//!
//! What a task changed is looked at when the task is over (dom.update_the_rendering, `hasWork`): each who waits is asked whether
//! there is something for it. What this file pins:
//! - no update for the changes above, in a page with a focused element, a declared transition, or an observer;
//! - the update for the next change that matters, after any number that did not;
//! - Long Animation Frames, which asks at the same moment whether an update is coming, hears no.
//!
//! No page here calls requestAnimationFrame(), and none but the last part of one has a style that may name an image or a font: a
//! page whose sheet has a url(), a var() or an attr() is updated for each change of its children and its styles, to look for
//! what they use (dom.style resource_loading; GitHub #314).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const engine = @import("engine");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{s}\n  answered {s}, not {s}\n", .{ source, got, want });
    return error.TestExpectedEqual;
}

/// How many times the rendering of `page`'s tab was updated.
fn updates(page: Page) !u64 {
    const clocks = page.browser.event_loop.?.frame_clocks.items;
    try testing.expectEqual(@as(usize, 1), clocks.len);
    return clocks[0].frame_number;
}

const markup =
    \\document.body.innerHTML = `
    \\  <style>.named { color: rgb(1, 2, 3) } .gone { display: none } [data-read] { color: rgb(4, 5, 6) }</style>
    \\  <div id=box><p id=text>one</p><p id=other>two</p><p id=shown data-label=a>three</p></div>
    \\  <div id=around><input id=field></div>`;
    \\// Not by its ID, which a change below gives another value.
    \\globalThis.line = document.getElementById('text');
    \\globalThis.away = document.createElement('section');
    \\globalThis.n = 0;
;

/// Changes that nothing in the page reads, whoever waits.
const unread = [_][]const u8{
    "box.setAttribute('data-n', ++n)",
    "box.dataset.other = ++n",
    "box.removeAttribute('data-n')",
    "box.setAttribute('aria-label', 'label ' + ++n)",
    "box.className = 'unnamed' + ++n",
    "box.classList.add('unnamed')",
    "box.removeAttribute('class')",
    "line.id = 'text' + ++n",
    // What is in no document.
    "away.append(document.createElement('div'))",
    "away.firstChild.className = 'named'",
    "away.firstChild.style.color = 'red'",
    "away.firstChild.textContent = 'text'",
    "away.replaceChildren()",
    // The value that it has.
    "line.className = line.className",
};

/// Changes that alter what a page shows, and nothing that a transition or a focused element waits for.
const drawn = [_][]const u8{
    "line.firstChild.data = 'data ' + ++n",
    "line.textContent = 'content ' + ++n",
};

/// `changes`, each in a task of its own: none of them brings an update.
fn expectNone(page: Page, comptime changes: []const []const u8) !void {
    const before = try updates(page);
    var brought: usize = 0;
    inline for (changes) |change| {
        const at = try updates(page);
        try page.run("setTimeout(() => { " ++ change ++ "; }, 0);");
        try page.settle();
        if (try updates(page) != at) {
            std.debug.print("an update for: {s}\n", .{change});
            brought += 1;
        }
    }
    // And all of them made outside of any task, as a host's script is.
    const at = try updates(page);
    inline for (changes) |change| try page.run(change ++ ";");
    try page.settle();
    if (try updates(page) != at) brought += 1;
    try testing.expectEqual(@as(usize, 0), brought);
    try testing.expectEqual(before, try updates(page));
}

fn withTheFocus() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++ "field.focus();");
    try page.settle();
    try expectNone(page, &unread);
    try expectNone(page, &drawn);
    // Nor for what changes elsewhere, whether a rule names it or not: the field is as it was.
    try expectNone(page, &.{ "box.className = 'named'", "line.style.color = 'red'", "box.append(document.createElement('p'))", "box.lastChild.remove()", "line.className = 'gone'" });
    try expect(page, "document.activeElement.id", "field");
    // What makes the field no focusable area gets the update whose step 17 lets its focus go, after all of the others.
    const before = try updates(page);
    try page.run("around.className = 'gone';");
    try page.settle();
    try testing.expectEqual(before + 1, try updates(page));
    try expect(page, "document.activeElement.localName", "body");
}

test "parse2 unneeded: a page with a focused element is updated for what may take the focus from it, and for nothing else" {
    try helpers.onFreshThread(withTheFocus);
}

fn whatTakesTheFocus() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++ "globalThis.late = document.head.appendChild(Object.assign(document.createElement('style'), { textContent: '#late { color: red }' })).sheet;");
    try page.settle();
    inline for (.{
        "field.disabled = true",
        "field.hidden = true",
        "field.type = 'hidden'",
        "around.inert = true",
        "field.style.display = 'none'",
        "around.style.display = 'none'",
        "field.className = 'gone'",
        // A rule: no node of the document changes.
        "late.insertRule('input { display: none }', 0)",
        "late.insertRule('div { display: none }', 0)",
    }) |change| {
        try page.run("field.disabled = field.hidden = around.inert = false; field.type = 'text'; field.className = around.className = ''; field.style.display = around.style.display = ''; while (late.cssRules.length > 1) late.deleteRule(0); field.focus();");
        try page.settle();
        try expect(page, "document.activeElement.id", "field");
        // One that is no reason first, so that the one that is comes to a page that was looked at.
        try page.run("setTimeout(() => { box.dataset.n = ++n; }, 0);");
        try page.settle();
        try page.run("setTimeout(() => { " ++ change ++ "; }, 0);");
        try page.settle();
        errdefer std.debug.print("after: {s}\n", .{change});
        try expect(page, "document.activeElement.localName", "body");
    }
    // An element that has the focus by its tabindex alone.
    try page.run("line.tabIndex = 0; line.focus();");
    try page.settle();
    try page.run("line.removeAttribute('tabindex');");
    try page.settle();
    try expect(page, "document.activeElement.localName", "body");
}

test "parse2 unneeded: each change that makes the focused element no focusable area gets its update" {
    try helpers.onFreshThread(whatTakesTheFocus);
}

const transition = "document.head.insertAdjacentHTML('beforeend', '<style>#box { transition: margin-left 1ms; margin-left: 0px } #box.on { margin-left: 5px }</style>'); globalThis.heard = []; for (const type of ['transitionend', 'animationend']) document.addEventListener(type, (e) => heard.push(e.type + ' ' + e.target.id)); getComputedStyle(box).marginLeft;";

fn withATransition() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++ transition);
    try page.settle();
    try expectNone(page, &unread);
    try expectNone(page, &drawn);
    // With an element that has the focus too.
    try page.run("field.focus();");
    try page.settle();
    try expectNone(page, &unread);
    // The change that starts one.
    try page.run("heard.length = 0; box.className = 'on';");
    try page.settle();
    try expect(page, "heard.join()", "transitionend box");
    // An attribute that a rule or an attr() reads is read.
    var before = try updates(page);
    try page.run("setTimeout(() => { line.dataset.read = ''; }, 0);");
    try page.settle();
    try testing.expectEqual(before + 1, try updates(page));
    try page.run("document.head.insertAdjacentHTML('beforeend', '<style>#shown::after { content: attr(data-label) }</style>');");
    try page.settle();
    before = try updates(page);
    try page.run("setTimeout(() => { shown.dataset.label = 'b'; }, 0);");
    try page.settle();
    try testing.expectEqual(before + 1, try updates(page));
    try expect(page, "getComputedStyle(shown, '::after').content", "\"b\"");
    // Which is no reason for another element's.
    try expectNone(page, &.{"line.dataset.label = 'c'"});
}

test "parse2 unneeded: a page that declares a transition is updated for a change of style, and not for what no rule reads" {
    try helpers.onFreshThread(withATransition);
}

fn withObservers() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++
        \\globalThis.heard = [];
        \\globalThis.observers = [new ResizeObserver((entries) => heard.push('size ' + entries.length)), new IntersectionObserver((entries) => heard.push('place ' + entries.length))];
        \\for (const observer of observers) observer.observe(box);
    );
    try page.settle();
    try expect(page, "heard.sort().join()", "place 1,size 1");
    try expectNone(page, &unread);
    // What may give the box another size.
    try page.run("heard.length = 0; box.style.height = '77px';");
    try page.settle();
    try expect(page, "heard.join()", "size 1");
    // Script reads the box before its task is over: the layout is current, and no observer was asked by it.
    try page.run("heard.length = 0; setTimeout(() => { box.style.height = '76px'; heard.push(box.offsetHeight); }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "76,size 1");
    // And so the observers' own callbacks: what one of them changes is another one's news.
    try page.run("heard.length = 0; globalThis.follow = new ResizeObserver(() => { other.style.height = box.offsetHeight + 1 + 'px'; other.offsetHeight; }); observers.push(new ResizeObserver(() => heard.push('other ' + other.offsetHeight)), follow); follow.observe(box); observers[2].observe(other);");
    try page.settle();
    try page.run("heard.length = 0; box.style.height = '75px';");
    try page.settle();
    try expect(page, "heard.join()", "size 1,other 76");
    try page.run("follow.disconnect();");
    try expectNone(page, &unread);
    // The box takes what is in it along.
    try page.run("heard.length = 0; box.classList.add('gone');");
    try page.settle();
    try expect(page, "heard.sort().join()", "other 0,place 1,size 1");
    try page.run("heard.length = 0; setTimeout(() => { box.classList.remove('gone'); heard.push(box.offsetHeight); }, 0);");
    try page.settle();
    try expect(page, "heard.sort().join()", "75,other 76,place 1,size 1");
    // Nobody waits any more.
    try page.run("for (const observer of observers) observer.disconnect();");
    try page.settle();
    try expectNone(page, &.{ "box.className = ''", "box.style.height = '78px'", "line.textContent = 'x'" });
}

test "parse2 unneeded: a page with observers is updated for what may move a box, and not for what no layout reads" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(withObservers);
}

/// The one way from a data attribute to a box: an attr() in what a ::before generates. The style that reads it is made again, and
/// the layout, which is told of no such attribute, hears of the style.
fn anAttributeInABox() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++
        \\document.head.insertAdjacentHTML('beforeend', '<style>#shown::before { content: attr(data-more); display: block }</style>');
        \\globalThis.tall = shown.offsetHeight; globalThis.heard = [];
        \\globalThis.observer = new ResizeObserver(() => heard.push(shown.offsetHeight > tall ? 'taller' : 'as it was')); observer.observe(shown);
    );
    try page.settle();
    try expect(page, "heard.join()", "as it was");
    try page.run("heard.length = 0; setTimeout(() => { shown.dataset.more = 'x'; }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "taller");
    try expectNone(page, &.{"line.dataset.more = 'x'"});
}

test "parse2 unneeded: an observer hears of a data attribute that a generated text shows" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(anAttributeInABox);
}

fn oneTaskOfMany() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++ transition);
    try page.settle();
    const before = try updates(page);
    // A thousand changes that are read by nothing, and one in the middle of them that is.
    try page.run("heard.length = 0; setTimeout(() => { for (let i = 0; i < 1000; i++) { box.dataset.n = i; away.append(document.createElement('i')); if (i === 500) box.classList.add('on'); } }, 0);");
    try page.settle();
    try expect(page, "heard.join()", "transitionend box");
    try testing.expect(try updates(page) > before);
    // The document may be gone when the task that changed it is over.
    try page.run("{ const frame = document.createElement('iframe'); document.body.append(frame); const its = frame.contentDocument; its.body.innerHTML = '<style>p { transition: color 1s }</style><p id=p>x</p>'; frame.contentWindow.getComputedStyle(its.getElementById('p')).color; globalThis.frame = frame; }");
    try page.settle();
    try page.run("setTimeout(() => { frame.contentDocument.getElementById('p').className = 'x'; frame.remove(); }, 0);");
    try page.settle();
    try page.run("setTimeout(() => { box.dataset.n = 'after'; }, 0);");
    try page.settle();
}

test "parse2 unneeded: what a task changed is looked at once, when it is over" {
    try helpers.onFreshThread(oneTaskOfMany);
}

/// A class, an ID and an attribute that nothing names, given to `line` and taken away, and the selector that names it.
const names_later = [_]struct { on: []const u8, off: []const u8, selector: []const u8, other: []const u8 }{
    .{ .on = "line.className = 'later'", .off = "line.className = ''", .selector = ".later", .other = ".never" },
    .{ .on = "line.classList.add('later')", .off = "line.classList.remove('later')", .selector = "p.later", .other = "p.never" },
    .{ .on = "line.id = 'later'", .off = "line.id = 'text'", .selector = "#later", .other = "#never" },
    .{ .on = "line.dataset.later = 1", .off = "delete line.dataset.later", .selector = "[data-later]", .other = "[data-never]" },
};

/// What was said of a name is said of it anew when the rules are others (GitHub #1040).
fn rulesThatComeAndGo() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup ++ "field.focus(); globalThis.late = document.head.appendChild(Object.assign(document.createElement('style'), { textContent: '#nobody { color: red }' })).sheet; globalThis.color = () => getComputedStyle(line).color;");
    try page.settle();
    inline for (names_later) |name| {
        errdefer std.debug.print("{s}\n", .{name.selector});
        const turn = "[" ++ name.on ++ ", color(), " ++ name.off ++ ", color()].filter((x, i) => i % 2).join(' ')";
        const plain = "rgb(0, 0, 0) rgb(0, 0, 0)";
        const styled = "rgb(7, 0, 0) rgb(0, 0, 0)";
        // Asked more than once, with nothing that names it.
        for (0..3) |_| try expect(page, turn, plain);
        // A rule comes.
        try page.run("late.insertRule('" ++ name.selector ++ " { color: rgb(7, 0, 0) }', 0);");
        for (0..3) |_| try expect(page, turn, styled);
        // It names another, and this one again.
        try page.run("late.cssRules[0].selectorText = '" ++ name.other ++ "';");
        for (0..3) |_| try expect(page, turn, plain);
        try page.run("late.cssRules[0].selectorText = '" ++ name.selector ++ "';");
        for (0..3) |_| try expect(page, turn, styled);
        // It goes.
        try page.run("late.deleteRule(0);");
        for (0..3) |_| try expect(page, turn, plain);
        // So does a whole sheet, with an element that has the name while it does.
        try page.run(name.on ++ "; document.head.append(Object.assign(document.createElement('style'), { id: 'sheet', textContent: '" ++ name.selector ++ " { color: rgb(7, 0, 0) }' }));");
        try expect(page, "color()", "rgb(7, 0, 0)");
        for (0..3) |_| try expect(page, turn, styled);
        try page.run(name.on ++ "; document.getElementById('sheet').remove();");
        try expect(page, "color()", "rgb(0, 0, 0)");
        for (0..3) |_| try expect(page, turn, plain);
        try page.settle();
        const before = try updates(page);
        try page.run("setTimeout(() => { " ++ name.on ++ "; " ++ name.off ++ "; }, 0);");
        try page.settle();
        try testing.expectEqual(before, try updates(page));
    }
}

test "parse2 unneeded: a rule that comes, goes or names another class is heard of by the next change of a class" {
    try helpers.onFreshThread(rulesThatComeAndGo);
}

/// What a frame's document waits for: the focus of one of its elements, or a transition that it declares.
const waiting = [_][]const u8{
    "inside.getElementById('host').focus();",
    "inside.getElementById('host').focus(); inside.getSelection().collapse(inside.getElementById('host'), 1);",
    "inside.head.innerHTML = '<style>p { transition: margin-left 1s }</style>'; inside.defaultView.getComputedStyle(inside.getElementById('one')).marginLeft;",
    "globalThis.observer = new inside.defaultView.ResizeObserver(() => {}); observer.observe(inside.getElementById('one'));",
};

fn aFrameThatGoes() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.settle();
    inline for (waiting) |wait| inline for (.{ "host.dataset.n = 1", "host.firstChild.remove()", "one.firstChild.data = 'two'", "host.hidden = true" }) |change| {
        errdefer std.debug.print("in the frame: {s} then {s}\n", .{ wait, change });
        try page.run(
            \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
            \\globalThis.inside = frame.contentDocument;
            \\inside.body.innerHTML = '<p id=one>one</p><div id=host contenteditable><b>b</b><i>i</i></div>';
        );
        try page.settle();
        // All in one task: the document is changed, and its frame goes before anybody could look at it.
        try page.run("setTimeout(() => { " ++ wait ++ " { const host = inside.getElementById('host'), one = inside.getElementById('one'); " ++ change ++ "; } frame.remove(); }, 0);");
        try page.settle();
        // And in two, with a change of the document that is in no frame any more.
        try page.run("setTimeout(() => { inside.body.append('more'); inside.getElementById('host').dataset.n = 2; }, 0);");
        try page.settle();
        try expect(page, "[inside.defaultView, frame.isConnected].join()", ",false");
    };
    // The page itself is as it was.
    try page.run("field.focus();");
    try page.settle();
    try page.run("setTimeout(() => { field.disabled = true; }, 0);");
    try page.settle();
    try expect(page, "document.activeElement.localName", "body");
}

test "parse2 unneeded: a frame that goes in the task that changed its document takes what waited in it along" {
    try helpers.onFreshThread(aFrameThatGoes);
}

fn longFrames() !void {
    const page = try Page.open();
    defer page.close();
    // wall-clock: lower bound: a frame is a long one from 50 ms on, so its task takes that long at least.
    try page.run(markup ++ "field.focus(); globalThis.busy = (ms) => { const from = performance.now(); while (performance.now() - from < ms) {} };");
    try page.settle();
    const held = try page.browser.evaluateScript("document");
    defer held.release();
    const document = engine.convertToPlatformObject(page.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse return error.NoDocument;
    // Nothing waits for what the task changed, so its frame ends with it.
    var before = dom.frame_timing.completedFrames(document).len;
    try page.run("setTimeout(() => { box.dataset.n = ++n; busy(60); }, 0);");
    try page.settle();
    var frames = dom.frame_timing.completedFrames(document);
    try testing.expect(frames.len > before);
    try testing.expectEqual(@as(i64, 0), frames[frames.len - 1].update_the_rendering_start_time_ns);
    // The field loses its focus for what this one changed: the frame ends with the update that sees to it.
    before = frames.len;
    try page.run("setTimeout(() => { field.disabled = true; busy(60); }, 0);");
    try page.settle();
    frames = dom.frame_timing.completedFrames(document);
    try testing.expect(frames.len > before);
    try testing.expect(frames[frames.len - 1].update_the_rendering_start_time_ns != 0);
}

test "parse2 unneeded: a long task that changes nothing that is waited for ends its long animation frame" {
    try helpers.onFreshThread(longFrames);
}
