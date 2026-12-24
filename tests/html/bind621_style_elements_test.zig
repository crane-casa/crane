//! Lane bind621: a style element costs the same however many others wait for their load events.
//!
//! The load of a style element's sheet is one of its realm's until the task that fires `load` at the element has run, and nothing runs that
//! before the script that made the element ends. Each element that came went over all of those that waited, and so did each that went and each
//! whose event fired: a script that makes style elements one after another, as libraries that write CSS do for each component and tools do for
//! each module, paid for them in the square. With 14,000 waiting an element took 400,000 instructions (Chrome 160: 27,000).
//!
//! - an element that comes, one that goes before its event, and an event cost the same with few and with many waiting;
//! - what a load is asked for by its element is still the element's own load, and every load that waits keeps its element for itself: an
//!   element that came twice in one script hears two events, though nobody holds it.
const std = @import("std");
const testing = std.testing;
const loop_settle = @import("loop_settle.zig");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

/// How many steps a count is taken over.
const taken = 50;

/// What each element that waits may add to a step: nothing goes over them. A walk of them takes 8 instructions or more for each, which are few
/// beside what a style element costs in a Debug build, so they are held to this and not to a share of it. (A thread-checked build has a limit of its
/// own, as for every number of instructions: `budget`.)
const most_for_each = instruction_count.budget(6);

/// What the sheets behind the one that goes add to a step beside that. A document has its sheets in one block, in their owners' order
/// (dom/style/engine.zig `SheetOwner`): those behind move up by one place, in one copy of the memory. No element is looked at for it, and what the
/// copy takes is the compiler's, so it is counted here, with a list like that one.
fn moveCost(behind: usize) !u64 {
    var list: std.ArrayList([3]u64) = .empty;
    defer list.deinit(testing.allocator);
    try list.appendNTimes(testing.allocator, @splat(1), behind + taken);
    return try instruction_count.of(takeFirst, .{&list}) / taken;
}

fn takeFirst(list: *std.ArrayList([3]u64)) error{Moved}!void {
    for (0..taken) |_| if (list.orderedRemove(0)[0] != 1) return error.Moved;
}

const library = std.fmt.comptimePrint(
    \\globalThis.fired = 0;
    \\globalThis.made = (text) => {{ const e = document.createElement('style'); e.textContent = text; return e; }};
    \\globalThis.wait = (count) => {{
    \\  globalThis.n = 0; globalThis.box ??= document.head.appendChild(document.createElement('div')); globalThis.fresh = Array.from({{ length: {d} }}, () => made('.a {{ color: red }}'));
    \\  globalThis.waiting = Array.from({{ length: count }}, (_, i) => box.appendChild(made('.b' + i + ' {{ top: 1px }}'))); return 'ok';
    \\}};
    \\'ok'
, .{taken});

/// `moved`: how many halves of those that wait are behind the one that the step takes out.
const steps = [_]struct { what: []const u8, step: []const u8, moved: usize = 0 }{
    .{ .what = "one more comes", .step = "box.append(fresh[n++])" },
    .{ .what = "the oldest goes", .step = "waiting[n++].remove()", .moved = 2 },
    .{ .what = "one from the middle goes", .step = "waiting[(waiting.length >> 1) + n++].remove()", .moved = 1 },
    .{ .what = "one comes and goes", .step = "const e = fresh[n++]; box.append(e); e.remove()" },
};

fn stepCost(fixture: *Fixture, step: []const u8, count: usize) !u64 {
    var source: [512]u8 = undefined;
    var least: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        try fixture.expectOk(try std.fmt.bufPrint(&source, "wait({d})", .{count}));
        const script = try std.fmt.bufPrint(&source, "for (let k = 0; k < {d}; k++) {{ {s}; }} 'ok'", .{ taken, step });
        least = @min(least, try instruction_count.of(Fixture.expectOk, .{ fixture, script }) / taken);
        try fixture.expectOk("box.textContent = ''; 'ok'");
        try loop_settle.settle(fixture.browser);
    }
    return least;
}

test "a style element comes and goes in as many steps, however many wait for their load events" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(library);
    var dearer: usize = 0;
    for (steps) |step| {
        const few = try stepCost(&fixture, step.step, 150);
        const many = try stepCost(&fixture, step.step, 3_000);
        const moved = if (step.moved == 0) 0 else try moveCost(3_000 / 2 * step.moved);
        if (many < few + moved + most_for_each * (3_000 - 150)) continue;
        dearer += 1;
        std.debug.print("{s}: {d} instructions with 150 waiting, {d} with 3,000, of which moving the list takes {d}\n", .{ step.what, few, many, moved });
    }
    try testing.expectEqual(0, dearer);
}

test "the load event of a style element takes as many steps, however many come after it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // (Elements that no script saw: each goes with its event, as nothing else holds it.)
    try fixture.expectOk("globalThis.box = document.head.appendChild(document.createElement('div')); 'ok'");
    var each: [2]u64 = undefined;
    for ([_]usize{ 200, 3_000 }, &each) |count, *instructions| {
        instructions.* = std.math.maxInt(u64);
        for (0..3) |_| {
            var source: [256]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "box.innerHTML = '<style>.c {{ left: 0 }}</style>'.repeat({d}); box.textContent = ''; 'ok'", .{count}));
            instructions.* = @min(instructions.*, try instruction_count.of(loop_settle.settle, .{fixture.browser}) / count);
        }
    }
    errdefer std.debug.print("{d} instructions an event of 200, {d} of 3,000\n", .{ each[0], each[1] });
    // (Half of them wait yet, when an event fires.)
    try testing.expect(each[1] < each[0] + most_for_each * (3_000 - 200) / 2);
}

test "each load of a style element keeps the element for its own event" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(library);
    // Of one element, that nothing holds but its loads: they are as many as the times it came, and it is still there for the last.
    try fixture.expectOk(
        \\globalThis.heard = [];
        \\(() => {
        \\  const twice = made('.d { top: 0 }'); twice.mark = 'twice'; twice.onload = (event) => heard.push(event.target.mark);
        \\  document.head.append(twice); twice.remove(); document.head.append(twice); twice.remove();
        \\  const stays = made('.e { top: 0 }'); stays.onload = () => heard.push('stays'); document.head.append(stays); stays.textContent = '.f { top: 0 }';
        \\  const never = made('.g { top: 0 }'); never.onload = () => heard.push('never');
        \\})();
        \\'ok'
    );
    try fixture.collect();
    try fixture.expectOk("heard.length === 0 ? 'ok' : heard.join()");
    try loop_settle.settle(fixture.browser);
    // (A text that takes another's place makes two sheets: one of no text, when that goes. Chrome's elements hear as many events.)
    try fixture.expectOk("heard.join() === 'twice,twice,stays,stays,stays' ? 'ok' : heard.join()");
    try fixture.collect();
}

test "a style element that goes while its import is fetched hears nothing of it, among many that wait" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(library);
    for ([_]usize{ 0, 40 }) |others| {
        var source: [256]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "wait({d})", .{others}));
        // (A data: sheet is there at once, and its event waits as any other; the port that nobody listens on answers later, with an error.)
        try fixture.expectOk(
            \\globalThis.heard = [];
            \\globalThis.say = (name, text) => { const e = made(text); e.onload = () => heard.push(name + ' load'); e.onerror = () => heard.push(name + ' error'); return box.appendChild(e); };
            \\say('gone', '@import url(http://127.0.0.1:1/gone.css);').remove();
            \\say('kept', '@import url(http://127.0.0.1:1/kept.css);');
            \\say('data', '@import url("data:text/css,.h{top:1px}");').remove();
            \\say('new', '@import url(http://127.0.0.1:1/new.css);').textContent = '.i { top: 0 }';
            \\'ok'
        );
        try loop_settle.settle(fixture.browser);
        try fixture.expectOk("heard.sort().join() === 'data load,kept error,new load,new load' ? 'ok' : heard.join()");
        try fixture.expectOk("box.textContent = ''; 'ok'");
        try loop_settle.settle(fixture.browser);
    }
}
