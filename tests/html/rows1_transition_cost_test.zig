//! What a transition costs that a page starts and nobody looks at (GitHub #1543): a list whose hundred rows fade at once, as every to-do
//! list of Speedometer has it. Counted in what is made for it, not in time.
//!
//! - The style that it gives its element is the one without it and its two values, which are known: no rule is cascaded again.
//! - The layout hears nothing of a color: it makes no box.
//! - Neither it nor its effect has a wrapper, and both go with their end, without a collection. What a script is handed of it then is what it always was.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

fn expect(page: Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, got);
}

const rows = 40;

/// A list of `rows` rows, whose labels have another color, and move to it, once the list has the class `on`. `more` is style.
fn open(more: []const u8) !Page {
    const page = try Page.open();
    errdefer page.close();
    const source = try std.mem.concat(testing.allocator, u8, &.{
        "document.head.innerHTML = `<style>li { border: 1px solid } label { color: rgb(0, 0, 0); transition: color 100s linear } .on label { color: rgb(200, 100, 0) }",
        more,
        "</style>`; document.body.innerHTML = '<ul id=l>' + '<li><label>a <b>row</b></label></li>'.repeat(40) + '</ul>'; globalThis.list = l; globalThis.labels = [...document.querySelectorAll('label')]; globalThis.styles = (e) => { const s = getComputedStyle(e); return [s.color, s.borderTopColor, s.textDecorationColor, s.backgroundColor].join(' ') }; l.offsetHeight;",
    });
    defer testing.allocator.free(source);
    try page.run(source);
    return page;
}

fn startsWithoutACascade() !void {
    const page = try open("");
    defer page.close();
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try expect(page, "l.className = 'on'; l.offsetHeight; labels.every((e) => getComputedStyle(e).color === 'rgb(0, 0, 0)')", "true");
    try testing.expectEqual(@as(u64, rows), counts.styles_moved);
    try testing.expectEqual(@as(u64, 0), counts.animated_styles);
    try testing.expectEqual(@as(u64, 0), counts.keyframe_cascades);
}

test "the style of an element whose transition starts is made without a cascade" {
    try helpers.onFreshThread(startsWithoutACascade);
}

/// How many styles the layout of `page` has read again for a change since it was made.
fn readAgain(page: Page) !u64 {
    const rechecks = platform.adapter.layoutStyleRechecks(html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoPlatform);
    return rechecks.full + rechecks.skipped;
}

fn isNothingToTheLayout() !void {
    var read: [3]u64 = undefined;
    for (&read, [_][]const u8{ "label { transition: none !important }", "", "label { transition: width 100s } .on label { width: 50px }" }) |*number, more| {
        const page = try open(more);
        defer page.close();
        const before = try readAgain(page);
        // It starts, runs in a frame, is turned round and ends.
        try page.run("l.className = 'on'; l.offsetHeight");
        try twoFrames(page);
        try page.run("l.offsetHeight; l.className = ''; l.offsetHeight");
        try twoFrames(page);
        try page.run("l.offsetHeight");
        number.* = try readAgain(page) - before;
    }
    errdefer std.debug.print("styles read again: {any}\n", .{read});
    try testing.expectEqual(read[0], read[1]);
    try testing.expect(read[2] >= read[0] + 2 * rows);
}

test "a color that has a transition has the layout read no more than one without" {
    try helpers.onFreshThread(isNothingToTheLayout);
}

/// Halfway through, everything that goes by the color has the one of now: what the element has of it, and what its children inherit. (That a style is the one that
/// the cascade makes, a Debug build looks at for each.)
fn whatGoesByTheColor() !void {
    for ([_][2][]const u8{
        .{ "", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        .{ "label { border: 2px solid; background: currentcolor }", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        // Two at once, of which one goes by the other.
        .{ "label { transition: color 100s linear, background-color 100s linear } .on label { background-color: currentcolor }", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(100, 50, 0, 0.5)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        // An important rule goes before no transition (CSS Transitions 2 4.2).
        .{ ".on label { color: rgb(200, 100, 0) !important }", "rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)|rgb(100, 50, 0) rgb(100, 50, 0) rgb(100, 50, 0) rgba(0, 0, 0, 0)" },
        // And an animation of the color before its transition: from what the rules say, where it has no beginning of its own.
        .{ "@keyframes k { to { color: rgb(0, 0, 50) } } label { animation: k 100s linear }", "rgb(100, 50, 25) rgb(100, 50, 25) rgb(100, 50, 25) rgba(0, 0, 0, 0)|rgb(100, 50, 25) rgb(100, 50, 25) rgb(100, 50, 25) rgba(0, 0, 0, 0)" },
    }) |case| {
        const page = try open(case[0]);
        defer page.close();
        try expect(page, "l.className = 'on'; l.offsetHeight; for (const a of document.getAnimations()) { a.pause(); a.currentTime = 50000 } styles(labels[3]) + '|' + styles(labels[3].firstElementChild)", case[1]);
    }
}

test "what goes by the color of an element has the one that its transition has now" {
    try helpers.onFreshThread(whatGoesByTheColor);
}

/// Two frames, and what they bring.
fn twoFrames(page: Page) !void {
    try page.run("globalThis.passed = false; requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(() => { passed = true })))");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("two frames")) {
        const got = try page.evaluate("passed");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

fn goesUnseen() !void {
    const page = try open("");
    defer page.close();
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    // It ends where the rule goes, where it is turned round before it has begun, and where its element goes.
    try page.run("l.className = 'on'; l.offsetHeight");
    try twoFrames(page);
    try page.run("l.style.display = 'none'; l.offsetHeight");
    try twoFrames(page);
    try testing.expectEqual(@as(u64, rows), counts.transitions_unseen);
    try page.run("l.className = ''; l.style.display = ''; l.offsetHeight; l.className = 'on'; l.offsetHeight");
    try twoFrames(page);
    try page.run("l.remove()");
    try twoFrames(page);
    try testing.expectEqual(@as(u64, 2 * rows), counts.transitions_unseen);
    // A script that no frame interrupts holds no more of them than there is room for.
    try page.run("document.body.append(list); for (let i = 0; i < 100; i++) { list.className = ''; list.offsetHeight; list.className = 'on'; list.offsetHeight }");
    try testing.expect(counts.transitions_unseen >= 90 * rows);
    try testing.expectEqual(@as(u64, 0), counts.transitions_shown);
}

test "a transition that nobody asks for ends with no wrapper ever made for it" {
    try helpers.onFreshThread(goesUnseen);
}

fn isWhatItWas() !void {
    const page = try open("");
    defer page.close();
    // Whoever asks gets the one that there is, as often as they ask, and a collection leaves it with what hangs on it.
    try expect(page,
        \\l.className = 'on'; l.offsetHeight; globalThis.first = labels[3].getAnimations()[0];
        \\const keys = first.effect.getKeyframes().map((k) => [k.offset, k.computedOffset, k.easing, k.composite, k.color].join(' ')).join('|');
        \\[first instanceof CSSTransition, first === labels[3].getAnimations()[0], first === document.getAnimations()[3], first.effect === first.effect, first.effect.target === labels[3],
        \\ first.timeline === document.timeline, first.transitionProperty, first.playState, first.pending, first.startTime, first.currentTime, first.effect.getTiming().duration, document.getAnimations().length, keys].join(', ')
    , "true, true, true, true, true, true, color, running, true, , 0, 100000, 40, 0 0 linear auto rgb(0, 0, 0)|1 1 linear auto rgb(200, 100, 0)");
    try page.run("globalThis.mark = {}; document.getAnimations()[7].mark = mark; document.getAnimations()[7].effect.mark = mark; globalThis.ready = []; first.ready.then((a) => ready.push(a === first)); first.finished.then((a) => ready.push(a === first ? 'over' : 'another'));");
    try page.run("collectNow()");
    try twoFrames(page);
    try page.run("collectNow()");
    try expect(page, "const a = labels[7].getAnimations()[0]; [ready.join(), a.mark === mark, a.effect.mark === mark, a.pending, a.startTime !== null, a.timeline === document.timeline].join()", "true,true,true,false,true,true");
    try page.run("first.finish()");
    try twoFrames(page);
    try expect(page, "[ready.join(), first.playState, labels[3].getAnimations().length, getComputedStyle(labels[3]).color, first.effect.getKeyframes().length].join('; ')", "true,over; finished; 0; rgb(200, 100, 0); 2");
}

test "a transition that a script asks for is the object that it always was" {
    try helpers.onFreshThread(isWhatItWas);
}

fn eventsBringIt() !void {
    const page = try open("");
    defer page.close();
    // The event is what hands it over, and what is listened for on it from there on is heard: the cancel that was queued before the event was sent, too.
    try page.run(
        \\globalThis.heard = []; globalThis.brought = new Set(); document.addEventListener('transitionrun', (e) => { const a = e.animation; if (e.target !== labels[2]) return; brought.add(a); a.addEventListener('cancel', () => heard.push('cancel')); heard.push([e.type, a instanceof CSSTransition, a.playState, a.effect.target === e.target, a.effect.getKeyframes()[1].color].join(' ')); });
        \\labels[2].addEventListener('transitioncancel', (e) => { brought.add(e.animation); heard.push([e.type, e.animation.playState, e.propertyName].join(' ')) });
        \\// It starts in a frame, whose end has the first event wait for the next one, and is ended before that.
        \\globalThis.ended = false; requestAnimationFrame(() => { l.className = 'on'; setTimeout(() => { labels[2].style.transition = 'none'; l.offsetHeight; ended = true }) });
    );
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the end of it")) {
        const got = try page.evaluate("ended");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) break;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    try twoFrames(page);
    // (In which order is the events' to say: all have the time of one frame.)
    try expect(page, "brought.size + ': ' + heard.sort().join('; ')", "1: cancel; transitioncancel idle color; transitionrun true idle true rgb(200, 100, 0)");
}

test "an event of a transition brings the transition, and what it is listened to for from there on" {
    try helpers.onFreshThread(eventsBringIt);
}

fn pagesGo() !void {
    // (Nothing is left of them: the allocator of these tests says so.)
    const page = try open("label::before { content: 'x'; margin-left: 0; --w: 1; transition: margin-left 100s, --w 100s allow-discrete } .on label::before { margin-left: 9px; --w: 2; display: inline-block }");
    defer page.close();
    try page.run("l.className = 'on'; l.offsetHeight; const f = document.createElement('iframe'); f.id = 'f'; f.srcdoc = '<style>p { color: red; transition: color 9s } .on p { color: blue }</style><p>a<p>b<p>c'; document.body.append(f); f.onload = () => { const d = f.contentDocument; d.body.offsetHeight; d.body.className = 'on'; d.body.offsetHeight; globalThis.loaded = true }");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the frame")) {
        const got = try page.evaluate("globalThis.loaded === true");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) break;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    try expect(page, "f.contentDocument.getAnimations().length + ' ' + document.getAnimations().length", "3 120");
    try page.run("f.contentDocument.body.className = ''; f.contentDocument.body.offsetHeight; f.contentDocument.body.className = 'on'; f.contentDocument.body.offsetHeight; f.remove()");
    try twoFrames(page);
    try page.run("l.className = ''; l.offsetHeight; l.className = 'on'; l.offsetHeight");
}

test "a page that goes takes the transitions along that run in it" {
    try helpers.onFreshThread(pagesGo);
}
