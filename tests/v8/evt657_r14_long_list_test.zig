//! GitHub #891 (lane evt657): what a page does with a target costs the same whatever listeners the target has.
//!
//! addEventListener() went over every listener there was for one of the same type, callback and capture (DOM "add an event
//! listener" step 5), 80 instructions each, and a dispatch over every listener for those of its type, 25 each in either pass: an
//! object that a whole application talks through, or a signal that all of a page's requests share, made each step dearer than the
//! one before it. Blink, WebKit and Gecko search one after the other as well (event_listener_map.cc AddListenerToVector,
//! EventListenerMap.cpp findListener, EventListenerManager.cpp AddEventListenerInternal).
//!
//! The first test counts what a step takes on a target with few listeners and on one with many. The others hold a long list to what
//! the standard says of a list, step by step beside an array that takes the standard's own steps: a list that is searched another
//! way has to answer the same.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const instruction_count = @import("instruction_count");
const ffi = @import("v8").ffi;
const fixture = @import("evt657_page.zig");

/// What a step may do, over and over: `on` has `held.length` listeners when the first begins, and `n` counts the steps.
const library =
    \\globalThis.sink = 0;
    \\globalThis.fresh = () => () => { sink++; };
    \\globalThis.nobody = () => {};
    \\globalThis.begin = (size, one) => {
    \\  globalThis.on = new EventTarget(); globalThis.held = []; globalThis.n = 0; globalThis.controller = new AbortController();
    \\  globalThis.event = new Event('type-' + (size >> 1));
    \\  for (let i = 0; i < size; i++) { const f = fresh(); held.push(f); one(i, f); }
    \\  return 'ok';
    \\};
;

const of_one_type = "(i, f) => on.addEventListener('changed', f)";
const each_its_own = "(i, f) => on.addEventListener('type-' + i, f)";

const steps = [_]struct { what: []const u8, one: []const u8 = of_one_type, step: []const u8 }{
    .{ .what = "a listener comes", .step = "on.addEventListener('changed', fresh())" },
    .{ .what = "a listener of a type the platform has comes", .one = "(i, f) => on.addEventListener('click', f)", .step = "on.addEventListener('click', fresh())" },
    .{ .what = "one callback comes for another type each time", .one = each_its_own, .step = "on.addEventListener('other-' + n++, nobody)" },
    .{ .what = "one that is there comes again", .step = "on.addEventListener('changed', held[(n++ * 7) % held.length])" },
    .{ .what = "one that is not there goes", .step = "on.removeEventListener('changed', nobody)" },
    .{ .what = "one comes and the oldest goes", .step = "const f = fresh(); held.push(f); on.addEventListener('changed', f); on.removeEventListener('changed', held[n++])" },
    .{ .what = "one comes and the newest goes", .step = "const f = fresh(); on.addEventListener('changed', f); on.removeEventListener('changed', f)" },
    .{ .what = "one comes and one from the middle goes", .step = "const f = fresh(), i = (n++ * 7) % held.length; on.addEventListener('changed', f); on.removeEventListener('changed', held[i]); held[i] = f" },
    .{
        .what = "one comes and the oldest goes, and all go with one signal",
        .one = "(i, f) => on.addEventListener('changed', f, { signal: controller.signal })",
        .step = "const f = fresh(); held.push(f); on.addEventListener('changed', f, { signal: controller.signal }); on.removeEventListener('changed', held[n++])",
    },
    .{ .what = "an event of a type that one of them has", .one = each_its_own, .step = "on.dispatchEvent(event)" },
    .{ .what = "an event that none of them hears", .one = each_its_own, .step = "on.dispatchEvent(new Event('unheard'))" },
    .{ .what = "a listener hears its event once", .one = each_its_own, .step = "on.addEventListener('ping', nobody, { once: true }); on.dispatchEvent(new Event('ping'))" },
};

/// How many steps a count is taken over: neither size's list grows its block in them.
const taken = 100;

fn stepCost(page: *fixture.Page, one: []const u8, step: []const u8, size: usize) !u64 {
    var source: [1024]u8 = undefined;
    var least: u64 = std.math.maxInt(u64);
    // A collection may fall into one of them.
    for (0..3) |_| {
        try fixture.ok(page.realm, try std.fmt.bufPrint(&source, "begin({d}, {s})", .{ size, one }));
        const script = try std.fmt.bufPrint(&source, "for (let k = 0; k < {d}; k++) {{ {s}; }} 'ok'", .{ taken, step });
        least = @min(least, try instruction_count.of(fixture.ok, .{ page.realm, script }) / taken);
    }
    return least;
}

test "evt657 r14: what is done with a target costs the same with 140 listeners and with 1,400" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "'ok'");
    var dearer: usize = 0;
    for (steps) |step| {
        const few = try stepCost(&page, step.one, step.step, 140);
        const many = try stepCost(&page, step.one, step.step, 1_400);
        if (many < few * 3 / 2) continue;
        dearer += 1;
        std.debug.print("{s}: {d} instructions with 140 listeners, {d} with 1,400\n", .{ step.what, few, many });
    }
    try testing.expectEqual(0, dearer);
}

/// A target beside an array that takes the standard's steps: `story` does the same to both, and answers what the two heard
/// differently. Every choice is `seed`'s.
const beside =
    \\globalThis.story = (on, seed, steps, many) => {
    \\  const pick = (n) => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >>> 8) % n; };
    \\  const types = ['ping', 'click', 'user-changed', 'user-removed', 'load'];
    \\  let list = [], heard = [], meanwhile = null;
    \\  const hear = (i) => { heard.push(i); if (meanwhile && --meanwhile.left < 0) { const { choices } = meanwhile; meanwhile = null; choices.forEach(target.take); } };
    \\  const callbacks = Array.from({ length: many }, (_, i) => i % 5 ? () => hear(i) : { handleEvent() { hear(i); } });
    \\  const controllers = [new AbortController(), new AbortController()];
    \\  // The steps a page has: to the target ...
    \\  const target = { take: ([what, type, i, capture, once, signal]) => {
    \\    if (what === 'add') on.addEventListener(type, callbacks[i], { capture, once, ...(signal === null ? {} : { signal: controllers[signal].signal }) });
    \\    else if (what === 'remove') on.removeEventListener(type, callbacks[i], capture);
    \\    else controllers[signal].abort();
    \\  } };
    \\  // ... and to the array.
    \\  const goes = (l) => { l.removed = true; list.splice(list.indexOf(l), 1); };
    \\  const model = { take: ([what, type, i, capture, once, signal]) => {
    \\    const there = list.find((l) => l.type === type && l.i === i && l.capture === capture);
    \\    if (what === 'add') { if (!there) list.push({ type, i, capture, once, signal, removed: false }); }
    \\    else if (what === 'remove') { if (there) goes(there); }
    \\    else for (const l of list.filter((l) => l.signal === signal)) goes(l);
    \\  } };
    \\  const order = (type, left, choices) => {
    \\    const called = [];
    \\    for (const capture of [true, false]) for (const l of list.slice()) {
    \\      if (l.removed || l.type !== type || l.capture !== capture) continue;
    \\      if (l.once) goes(l);
    \\      called.push(l.i);
    \\      if (choices && --left < 0) { choices.forEach(model.take); choices = null; }
    \\    }
    \\    return called;
    \\  };
    \\  let growing = true;
    \\  const choice = () => {
    \\    const add = pick(100) < (growing ? 75 : 25);
    \\    // Among those that are there, when it is to go.
    \\    const l = add || list.length === 0 || pick(8) === 0 ? null : list[pick(3) ? pick(list.length) : pick(2) ? 0 : list.length - 1];
    \\    if (l) return ['remove', l.type, l.i, l.capture, false, null];
    \\    return [add ? 'add' : 'remove', types[pick(types.length)], pick(many), pick(2) === 0, pick(10) === 0, pick(12) === 0 ? pick(2) : null];
    \\  };
    \\  const fire = (type, choices) => {
    \\    const left = pick(6), expected = order(type, left, choices);
    \\    heard = []; meanwhile = choices && { left, choices };
    \\    on.dispatchEvent(new Event(type));
    \\    meanwhile = null;
    \\    return heard.join() === expected.join() ? null : 'heard ' + heard.join() + ' instead of ' + expected.join();
    \\  };
    \\  for (let step = 0; step < steps; step++) {
    \\    if (step % 700 === 699) growing = !growing;
    \\    const what = pick(20);
    \\    if (what === 0) {
    \\      const wrong = fire(types[pick(types.length)], pick(2) ? null : Array.from({ length: pick(60) }, choice));
    \\      if (wrong) return 'step ' + step + ' of ' + list.length + ': ' + wrong;
    \\    } else if (what === 1 && pick(40) === 0) {
    \\      const signal = pick(2);
    \\      for (const side of [model, target]) side.take(['abort', '', 0, false, false, signal]);
    \\      controllers[signal] = new AbortController();
    \\    } else {
    \\      const one = choice();
    \\      model.take(one); target.take(one);
    \\    }
    \\  }
    \\  for (const type of types) { const wrong = fire(type, null); if (wrong) return 'at the end: ' + wrong; }
    \\  for (const l of list.slice()) { const one = ['remove', l.type, l.i, l.capture]; model.take(one); target.take(one); }
    \\  for (const type of types) { const wrong = fire(type, null); if (wrong) return 'with none left: ' + wrong; }
    \\  return 'same';
    \\};
;

test "evt657 r14: a long list says what the standard's own steps say, whatever comes and goes" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, beside ++ "'ok'");
    for ([_][]const u8{ "new EventTarget()", "document.createElement('div')", "window", "new AbortController().signal" }, 1..) |target, seed| {
        errdefer std.debug.print("target: {s}\n", .{target});
        var source: [256]u8 = undefined;
        // Few callbacks and many: lists that stay short, and lists of some hundreds.
        for ([_]usize{ 4, 90 }) |many| {
            const story = try std.fmt.bufPrint(&source, "story({s}, {d}, 4000, {d})", .{ target, seed * 97 + many, many });
            try fixture.expect(page.realm, story, "same");
        }
    }
}

fn collect(page: *fixture.Page, young: bool) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    if (young) ffi.v8_test_Isolate_MinorGC(isolate, 1) else ffi.v8_Isolate_RequestGarbageCollectionOwing(isolate);
}

test "evt657 r14: a callback is found in a long list wherever a collection moved it" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.heard = [];
        \\globalThis.targets = [new EventTarget(), document.body.appendChild(document.createElement('div')), window];
        \\globalThis.callbacks = Array.from({ length: 200 }, (_, i) => i % 3 ? () => heard.push(i) : { handleEvent() { heard.push(i); } });
        \\for (const on of targets) for (const f of callbacks) on.addEventListener('moved', f);
        \\// And some that only their list holds.
        \\for (const on of targets) for (let i = 200; i < 260; i++) on.addEventListener('moved', () => heard.push(i));
        \\'ok'
    );
    for ([_]bool{ true, true, false, true }, 0..) |young, round| {
        errdefer std.debug.print("round {d}, after a {s} collection\n", .{ round, if (young) "young" else "full" });
        collect(&page, young);
        var source: [512]u8 = undefined;
        // Each is there, so a second one is none; then a fourth of them goes.
        const check = try std.fmt.bufPrint(&source,
            \\for (const on of targets) for (let i = {d}; i < 200; i += 4) {{ on.addEventListener('moved', callbacks[i]); on.removeEventListener('moved', callbacks[i]); }}
            \\targets.map((on) => {{ heard = []; on.dispatchEvent(new Event('moved')); return heard.filter((i) => i % 4 > {d} || i >= 200).length + ' of ' + heard.length; }}).join()
        , .{ round, round });
        var answer: [64]u8 = undefined;
        const left = 260 - 50 * (round + 1);
        try fixture.expect(page.realm, check, try std.fmt.bufPrint(&answer, "{0d} of {0d},{0d} of {0d},{0d} of {0d}", .{left}));
    }
}

test "evt657 r14: an event handler has its place among a hundred listeners, and leaves it" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const el = document.body.appendChild(document.createElement('div')), heard = [], listeners = [];
        \\const listen = (from, to) => { for (let i = from; i < to; i++) el.addEventListener('click', listeners[i] = () => heard.push(i)); };
        \\const click = () => { heard.length = 0; el.dispatchEvent(new Event('click')); return heard.indexOf('on') + ' of ' + heard.length; };
        \\const say = [];
        \\listen(0, 50);
        \\el.onclick = () => heard.push('on');
        \\listen(50, 100);
        \\say.push(click());                                      // among them
        \\el.onclick = () => { heard.push('on'); };
        \\say.push(click(), typeof el.onclick);                   // another value: the same place
        \\for (let i = 0; i < 100; i += 2) el.removeEventListener('click', listeners[i]);
        \\say.push(click());                                      // with every other listener gone
        \\el.onclick = null;
        \\say.push(click(), el.onclick);
        \\el.onclick = () => heard.push('on');
        \\say.push(click());                                      // a new listener: the last
        \\el.setAttribute('onclick', 'this.told = event.type');
        \\click(); say.push(el.told, heard.length);
        \\say.join()
    , "50 of 101,50 of 101,function,25 of 51,-1 of 50,,50 of 51,click,50");
}

test "evt657 r14: DevTools is told of the listeners a long list has, in their order, and of none that left" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.on = new EventTarget(); globalThis.held = [];
        \\for (let i = 0; i < 80; i++) { const f = () => {}; held.push(f); on.addEventListener('t' + i, f, { capture: i % 2 === 0 }); }
        \\for (let i = 0; i < 80; i++) if (i % 3) on.removeEventListener('t' + i, held[i], { capture: i % 2 === 0 });
        \\'ok'
    );
    const on = try fixture.platformObject(page.realm, "on");
    const listeners = try dom.event_listener_types.snapshotListeners(on, testing.allocator);
    defer dom.event_listener_types.deinitSnapshot(testing.allocator, listeners);
    try testing.expectEqual(27, listeners.len);
    for (listeners, 0..) |listener, i| {
        var name: [8]u8 = undefined;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&name, "t{d}", .{3 * i}), listener.event_type);
        try testing.expect(dom.event_listener_types.hasListenersOfType(on, listener.event_type));
    }
    try testing.expect(!dom.event_listener_types.hasListenersOfType(on, "t1"));
}
