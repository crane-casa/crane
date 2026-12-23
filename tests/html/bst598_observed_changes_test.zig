//! A change that an observer of the page waits for brings the rendering
//! opportunity that tells it, and a page with no observer gets none for it
//! (GitHub #882).
//!
//! HTML 8.1.7.3 "update the rendering" gathers the resize observations (step
//! 16) and the intersection observations (step 19) of each document whose
//! rendering is updated, and the rendering is updated when a change makes the
//! last one stale: Blink's Document::ScheduleLayoutTreeUpdateIfNeeded and
//! LocalFrameView::ScheduleRelayout ask for the next frame, Gecko's
//! PresShell::SetNeedStyleFlush and SetNeedLayoutFlush its refresh driver, and
//! WebKit's LocalFrameView asks for the ResizeObservations and
//! IntersectionObservations steps after each layout. Crane reads styles and
//! boxes only when somebody asks and draws nothing, so it asks for a frame only
//! where somebody would hear of it.
//!
//! No page here calls requestAnimationFrame(), and none reads a box after its
//! change.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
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
    \\  <style id=own>#box { width: 100px } .wide { width: 300px !important } #mark:checked ~ #box { width: 90px }</style>
    \\  <input id=mark type=checkbox>
    \\  <div id=box><p id=text style="margin: 0">one</p></div>`;
    \\globalThis.line = box.getBoundingClientRect().height;
    \\globalThis.more = new CSSStyleSheet();
    \\globalThis.tall = document.createElement('div');
    \\tall.style.height = '50px';
;

/// A change, and the size it gives the box: as script, of `line`, the height of
/// a line of text.
const Change = struct { []const u8, []const u8 };

const changes = [_]Change{
    // The element's own style and class.
    .{ "box.style.width = '150px'", "[150, line]" },
    .{ "box.setAttribute('style', 'width: 160px')", "[160, line]" },
    .{ "box.style.cssText = 'width: 165px'", "[165, line]" },
    .{ "box.removeAttribute('style')", "[100, line]" },
    .{ "box.className = 'wide'", "[300, line]" },
    .{ "box.classList.remove('wide')", "[100, line]" },
    // Its content.
    .{ "box.append(tall)", "[100, line + 50]" },
    .{ "tall.remove()", "[100, line]" },
    .{ "text.firstChild.data = ''", "[100, 0]" },
    .{ "text.textContent = 'two'", "[100, line]" },
    .{ "text.hidden = true", "[100, 0]" },
    .{ "text.hidden = false", "[100, line]" },
    // A sheet, of which the tree has no change.
    .{ "own.sheet.cssRules[0].style.width = '110px'", "[110, line]" },
    .{ "own.sheet.insertRule('#box { width: 120px }', 3)", "[120, line]" },
    .{ "own.sheet.deleteRule(3)", "[110, line]" },
    .{ "own.sheet.disabled = true", "[innerWidth - 16, line]" },
    .{ "own.sheet.disabled = false", "[110, line]" },
    .{ "own.sheet.media.mediaText = 'print'", "[innerWidth - 16, line]" },
    .{ "own.sheet.media.mediaText = ''", "[110, line]" },
    .{ "more.replaceSync('#box { width: 130px }'); document.adoptedStyleSheets = [more]", "[130, line]" },
    .{ "more.replaceSync('#box { width: 131px }')", "[131, line]" },
    .{ "document.adoptedStyleSheets = []", "[110, line]" },
    // A state of another element.
    .{ "mark.checked = true", "[90, line]" },
    .{ "mark.checked = false", "[110, line]" },
    // A property that a page registers.
    .{ "box.style.width = 'var(--own, 111px)'", "[111, line]" },
    .{ "CSS.registerProperty({ name: '--own', syntax: '<length>', inherits: false, initialValue: '44px' })", "[44, line]" },
};
/// How many of them, the last, are of a property that the page registers.
const of_a_registered_property = 2;

const observe =
    \\globalThis.heard = [];
    \\globalThis.observer = new ResizeObserver((entries) => { for (const e of entries) heard.push([e.contentRect.width, e.contentRect.height]); });
    \\observer.observe(box);
;

fn everyChangeIsHeard() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.run(observe);
    try page.settle();
    try expect(page, "JSON.stringify(heard) === JSON.stringify([[100, line]]) ? 'heard' : JSON.stringify(heard)", "heard");
    var unheard: usize = 0;
    inline for (changes) |change| {
        try page.run("heard.length = 0; " ++ change[0] ++ ";");
        try page.settle();
        expect(page, "JSON.stringify(heard) === JSON.stringify([" ++ change[1] ++ "]) ? 'heard' : JSON.stringify(heard)", "heard") catch {
            std.debug.print("  after: {s}\n", .{change[0]});
            unheard += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), unheard);
}

test "bst598 observed: a ResizeObserver hears of each change of a box, of a style, a sheet, a state or a node, with no frame asked for by the page" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(everyChangeIsHeard);
}

fn noObserverNoFrame() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.settle();
    const before = try updates(page);
    // But for a value with var() in it, whose document looks for the resources that its
    // styles use from there on, at a frame of its own (dom.style resource_loading).
    inline for (changes[0 .. changes.len - of_a_registered_property]) |change| {
        try page.run(change[0] ++ ";");
        try page.settle();
        errdefer std.debug.print("after: {s}\n", .{change[0]});
        try testing.expectEqual(before, try updates(page));
    }
    // An observer that observes nothing any more is none.
    try page.run("const once = new ResizeObserver(() => once.disconnect()); once.observe(box);");
    try page.settle();
    try testing.expectEqual(before + 1, try updates(page));
    try page.run("box.style.width = '71px';");
    try page.settle();
    const after = try updates(page);
    try testing.expect(after <= before + 2);
    for (0..4) |_| {
        try page.run("box.style.width = box.style.width === '72px' ? '73px' : '72px';");
        try page.settle();
        try testing.expectEqual(after, try updates(page));
    }
}

test "bst598 observed: a page with no observer gets no frame for a change" {
    try helpers.onFreshThread(noObserverNoFrame);
}

fn oneFrameForOneTask() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.run(observe);
    try page.settle();
    const before = try updates(page);
    try page.run("heard.length = 0; for (let i = 0; i < 200; i++) { box.style.width = i + 'px'; text.firstChild.data = 'line ' + i; box.append(tall); }");
    try page.settle();
    try expect(page, "heard.length + ':' + heard[0][0]", "1:199");
    // One for the lot, and none after it: a page at rest asks for nothing.
    try testing.expectEqual(before + 1, try updates(page));
    try page.settle();
    try testing.expectEqual(before + 1, try updates(page));
    // A change that may move a box and moves none is looked at once and tells nobody.
    try page.run("heard.length = 0; box.style.color = 'red';");
    try page.settle();
    try expect(page, "String(heard.length)", "0");
    try testing.expectEqual(before + 2, try updates(page));
    // One that no box reads brings no update (GitHub #59).
    try page.run("document.body.dataset.a = 'b';");
    try page.settle();
    try testing.expectEqual(before + 2, try updates(page));
}

test "bst598 observed: the changes of one task bring one frame" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(oneFrameForOneTask);
}

fn focusComesAndGoes() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.run(observe);
    try page.run("mark.focus();");
    try page.settle();
    // The document is watched for its focused element too; that this ends does not end the other.
    try page.run("mark.blur();");
    try page.settle();
    try page.run("heard.length = 0; box.style.width = '81px';");
    try page.settle();
    try expect(page, "JSON.stringify(heard) === JSON.stringify([[81, line]]) ? 'heard' : JSON.stringify(heard)", "heard");
}

test "bst598 observed: the observer hears of a change after the focus went" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(focusComesAndGoes);
}

fn changesInCallbacks() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    // Each callback of the first makes the box of the second another: one that
    // is not deeper than the first's, so it is heard of at the next frame.
    try page.run(
        \\document.body.insertAdjacentHTML('beforeend', '<div id=other></div>');
        \\globalThis.heard = [];
        \\new ResizeObserver(() => { other.style.height = box.style.width || '5px'; }).observe(box);
        \\new ResizeObserver((entries) => { heard.push(entries[0].contentRect.height); }).observe(other);
        \\addEventListener('error', (e) => e.preventDefault());
    );
    try page.settle();
    try expect(page, "heard.at(-1) + ''", "5");
    try page.run("heard.length = 0; box.style.width = '60px';");
    try page.settle();
    try expect(page, "heard.join()", "60");
}

test "bst598 observed: a change that a callback makes is heard of too" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(changesInCallbacks);
}

fn slottedNodes() !void {
    const page = try Page.open();
    defer page.close();
    // The direction of the slot is its text's, which every style below it hears of: the change of one element does not say whom it
    // reaches. No rule names the attributes that change here.
    try page.run(
        \\document.body.innerHTML = '<div id=box><p id=child slot=a style="margin: 0">one</p></div>';
        \\box.attachShadow({ mode: 'open' }).innerHTML = '<slot name=a dir=auto></slot>';
        \\globalThis.slot = box.shadowRoot.firstChild;
        \\globalThis.line = box.getBoundingClientRect().height;
    );
    try page.run(observe);
    try page.settle();
    try expect(page, "line > 0 && heard.length === 1 && heard[0][1] === line ? 'heard' : JSON.stringify(heard)", "heard");
    inline for (.{ .{ "child.slot = 'b'", "0" }, .{ "child.slot = 'a'", "line" }, .{ "slot.name = 'c'", "0" }, .{ "slot.name = 'a'", "line" } }) |change| {
        errdefer std.debug.print("after: {s}\n", .{change[0]});
        try page.run("heard.length = 0; " ++ change[0] ++ ";");
        try page.settle();
        try expect(page, "heard.length === 1 && heard[0][1] === " ++ change[1] ++ " ? 'heard' : JSON.stringify(heard)", "heard");
    }
}

test "bst598 observed: an observer hears of a node that goes to another slot, where the slot's direction is its text's" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(slottedNodes);
}

fn framesAndTheirObservers() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<iframe id=frame style="border: 0; width: 200px; height: 100px"></iframe>';
        \\frame.contentDocument.body.innerHTML = '<p id=inner style="width: 50px; margin: 0">x</p>';
        \\globalThis.inner = frame.contentDocument.getElementById('inner');
        \\globalThis.heard = [];
        \\const hear = (entries) => { for (const e of entries) heard.push(e.target.localName + ' ' + e.contentRect.width); };
        \\new ResizeObserver(hear).observe(inner);
        \\new frame.contentWindow.ResizeObserver(hear).observe(frame.contentDocument.documentElement);
    );
    try page.settle();
    try expect(page, "heard.sort().join()", "html 200,p 50");
    // The page's observer of an element of the frame.
    try page.run("heard.length = 0; inner.style.width = '60px';");
    try page.settle();
    try expect(page, "heard.join()", "p 60");
    // The frame's observer, whose viewport is a box of the page.
    try page.run("heard.length = 0; frame.style.width = '300px';");
    try page.settle();
    try expect(page, "heard.join()", "html 300");
}

test "bst598 observed: an observer hears of a change in another document of its tab" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(framesAndTheirObservers);
}

fn intersections() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style id=own>.far { height: 9000px } .near { height: 0px }</style><div id=space class=far></div><div id=target style="height: 10px"></div>';
        \\globalThis.space = document.getElementById('space');
        \\globalThis.heard = [];
        \\new IntersectionObserver((entries) => { for (const e of entries) heard.push(e.isIntersecting); }).observe(target);
    );
    try page.settle();
    try expect(page, "heard.join()", "false");
    inline for (.{
        .{ "space.className = 'near'", "true" },
        .{ "space.className = 'far'", "false" },
        .{ "own.sheet.cssRules[0].style.height = '1px'", "true" },
        .{ "space.style.height = '8000px'", "false" },
        .{ "space.remove()", "true" },
        .{ "target.before(space)", "false" },
    }) |change| {
        try page.run("heard.length = 0; " ++ change[0] ++ ";");
        try page.settle();
        errdefer std.debug.print("after: {s}\n", .{change[0]});
        try expect(page, "heard.join()", change[1]);
    }
}

test "bst598 observed: an IntersectionObserver hears of a change that brings its target into view" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(intersections);
}

fn transitions() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style id=own>#a { transition: margin-left 1ms; margin-left: 0px } .on { margin-left: 5px !important } @keyframes k { from { margin-top: 0px } to { margin-top: 1px } }</style><p id=a></p><p id=b></p><p id=c></p>';
        \\globalThis.heard = [];
        \\for (const type of ['transitionend', 'animationend']) document.addEventListener(type, (e) => heard.push(e.type + ' ' + e.target.id));
        \\getComputedStyle(a).marginLeft;
    );
    try page.settle();
    inline for (.{
        .{ "a.className = 'on'", "transitionend a" },
        .{ "a.style.setProperty('margin-left', '9px', 'important')", "transitionend a" },
        .{ "b.style.animation = 'k 1ms'", "animationend b" },
        .{ "own.sheet.insertRule('#c { animation: k 1ms }', 0)", "animationend c" },
    }) |change| {
        try page.run("heard.length = 0; " ++ change[0] ++ ";");
        try page.settle();
        errdefer std.debug.print("after: {s}\n", .{change[0]});
        try expect(page, "heard.join()", change[1]);
    }
}

test "bst598 observed: a transition and an animation that a change of style starts run to their end" {
    try helpers.onFreshThread(transitions);
}
