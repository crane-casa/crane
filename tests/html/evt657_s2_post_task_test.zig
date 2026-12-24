//! Lane evt657, scheduler (GitHub #58): `scheduler.postTask()`, TaskController and TaskSignal, beside the page's other tasks.
//!
//! What the web tests of scheduler/ do not ask: where such tasks go among timers and messages, on the page and in a worker; what a task
//! that waits keeps, and what goes with it when its frame does; and what a signal that nobody but its source could tell of anything
//! has to outlive.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const give_up = @import("give_up");

const Case = struct {
    what: []const u8,
    /// An async function's body, that answers with a text.
    script: []const u8,
    answer: []const u8,
};

const helpers =
    \\const order = [], note = (name) => () => { order.push(name); return name; };
    \\const rest = (ms = 20) => new Promise((done) => setTimeout(done, ms));
    \\const said = (promise) => promise.then((value) => 'gave ' + value, (error) => 'threw ' + (error?.name ?? error));
;

/// Those that a worker answers as a page does.
const cases = [_]Case{
    .{
        .what = "the three priorities, behind a script, among timers and messages",
        .script =
        \\const { port1, port2 } = new MessageChannel();
        \\port1.onmessage = note('message');
        \\setTimeout(note('timer'), 0);
        \\const observer = new PerformanceObserver(note('an entry'));
        \\observer.observe({ entryTypes: ['mark'] });
        \\const background = scheduler.postTask(note('background'), { priority: 'background' });
        \\const visible = scheduler.postTask(note('visible'));
        \\performance.mark('here');
        \\port2.postMessage(1);
        \\const named = scheduler.postTask(note('visible too'), { priority: 'user-visible' });
        \\const blocking = scheduler.postTask(note('blocking'), { priority: 'user-blocking' });
        \\queueMicrotask(note('microtask'));
        \\order.push('script');
        \\const gave = await Promise.all([background, visible, named, blocking]);
        \\port1.close(); observer.disconnect();
        \\// (Timers are looked at by the clock, and a port's messages come by the loop's post: anywhere behind the blocking one, and in front
        \\// of the one of the background.)
        \\const elsewhere = ['timer', 'message'], in_front = elsewhere.every((name) => order.indexOf(name) > order.indexOf('blocking') && order.indexOf(name) < order.indexOf('background'));
        \\return [...order.filter((name) => !elsewhere.includes(name)), '|', ...gave, '|', in_front ? 'so do they' : order].join(', ');
        ,
        .answer = "script, microtask, blocking, visible, an entry, visible too, background, |, background, visible, visible too, blocking, |, so do they",
    },
    .{
        .what = "a chain of user-blocking tasks goes in front of what waits, with a microtask checkpoint after each",
        .script =
        \\setTimeout(note('timer'), 0);
        \\const chain = async () => { for (let i = 0; i < 4; i++) await scheduler.postTask(note(i), { priority: 'user-blocking' }).then(note('then ' + i)); };
        \\await Promise.all([chain(), rest()]);
        \\return order.join(', ');
        ,
        .answer = "0, then 0, 1, then 1, 2, then 2, 3, then 3, timer",
    },
    .{
        .what = "what the callback gives, throws or is",
        .script =
        \\const all = [scheduler.postTask(() => 1), scheduler.postTask(() => { throw new RangeError('x'); }), scheduler.postTask(async () => 'later'), scheduler.postTask(() => Promise.reject('no'))];
        \\const wrong = [scheduler.postTask(), scheduler.postTask(1), scheduler.postTask(() => 1, { priority: 'urgent' }), scheduler.postTask(() => 1, { delay: -1 }), scheduler.postTask(() => 1, { signal: {} })];
        \\return (await Promise.all([...all, ...wrong].map(said))).join(', ');
        ,
        .answer = "gave 1, threw RangeError, gave later, threw no, threw TypeError, threw TypeError, threw TypeError, threw TypeError, threw TypeError",
    },
    .{
        .what = "a controller aborts what waits, what is delayed and what runs, and no more",
        .script =
        \\const c = new TaskController({ priority: 'background' }), { signal } = c;
        \\const other = scheduler.postTask(note('other'), { priority: 'background' });
        \\const waits = scheduler.postTask(note('waits'), { signal });
        \\const delayed = scheduler.postTask(note('delayed'), { signal, delay: 5 });
        \\const own = new AbortController(), runs = scheduler.postTask(() => { order.push('runs'); own.abort(); return 1; }, { signal: own.signal });
        \\const over = await said(scheduler.postTask(note('over'), { signal, priority: 'user-blocking' }));
        \\c.abort('reason');
        \\const after = scheduler.postTask(note('after'), { signal });
        \\const answers = await Promise.all([waits, delayed, runs, after, other].map(said));
        \\await rest();
        \\return [...order, '|', over, ...answers].join(', ');
        ,
        .answer = "over, runs, other, |, gave over, threw reason, threw reason, threw AbortError, threw reason, gave other",
    },
    .{
        .what = "the signal's priority: the tasks that wait move with it, each to the place it had been queued at",
        .script =
        \\const a = new TaskController({ priority: 'background' }), b = new TaskController();
        \\const all = [
        \\  scheduler.postTask(note('a1'), { signal: a.signal }), scheduler.postTask(note('b1'), { signal: b.signal }), scheduler.postTask(note('visible')),
        \\  scheduler.postTask(note('a2'), { signal: a.signal }), scheduler.postTask(note('b2'), { signal: b.signal }), scheduler.postTask(note('fixed'), { signal: a.signal, priority: 'user-blocking' }),
        \\];
        \\const seen = [];
        \\a.signal.onprioritychange = (e) => { seen.push(e.previousPriority + ' to ' + e.target.priority + (e.isTrusted && e instanceof TaskPriorityChangeEvent)); };
        \\b.signal.addEventListener('prioritychange', () => { try { b.setPriority('user-visible'); } catch (e) { seen.push(e.name); } });
        \\a.setPriority('user-visible'); a.setPriority('user-visible'); b.setPriority('background');
        \\await Promise.all(all);
        \\return [...order, '|', ...seen, a.signal.priority, b.signal.priority].join(', ');
        ,
        .answer = "fixed, a1, visible, a2, b1, b2, |, background to user-visibletrue, NotAllowedError, user-visible, background",
    },
    .{
        .what = "TaskSignal.any(): aborted with any of some, and of its own priority or another's",
        .script =
        \\const c = new TaskController({ priority: 'background' }), stop = new AbortController();
        \\const own = TaskSignal.any([stop.signal], { priority: 'user-blocking' }), follows = TaskSignal.any([stop.signal, c.signal], { priority: c.signal }), again = TaskSignal.any([], { priority: follows }), plain = TaskSignal.any([]);
        \\const told = [];
        \\for (const [name, s] of Object.entries({ own, follows, again, plain })) s.onprioritychange = () => { told.push(name + ' is ' + s.priority); };
        \\const waits = scheduler.postTask(note('follows'), { signal: again }), first = scheduler.postTask(note('visible'));
        \\c.setPriority('user-blocking');
        \\await Promise.all([waits, first]);
        \\stop.abort('stopped');
        \\return [own instanceof TaskSignal && own instanceof AbortSignal, own.priority, plain.priority, ...told, ...order, own.reason, follows.reason, again.aborted, c.signal instanceof TaskSignal].join(', ');
        ,
        .answer = "true, user-blocking, user-visible, follows is user-blocking, again is user-blocking, follows, visible, stopped, stopped, false, true",
    },
    .{
        .what = "a delay counts first, and the task has the priority that its signal has then",
        .script =
        \\// (Nothing here goes by how long something takes: on a busy machine all that is counted may be over when the loop looks again. One
        \\// with a delay is queued behind one that has none, whenever that is over.)
        \\const c = new TaskController({ priority: 'background' });
        \\await Promise.all([scheduler.postTask(note('now'), { delay: 0 }), scheduler.postTask(note('soon'), { delay: 1 })]);
        \\// Beside timers of the page's as long as it is, which are due in the order that they were made in, in one look or in three: one
        \\// before it, and one after, in front of which it goes, for it is raised by then.
        \\setTimeout(note('a timer before it'), 15);
        \\const late = scheduler.postTask(note('late'), { delay: 15, signal: c.signal });
        \\const after = new Promise((done) => setTimeout(() => { order.push('a timer after it'); done(); }, 15));
        \\c.setPriority('user-blocking');
        \\await Promise.all([late, after]);
        \\return order.join(', ');
        ,
        .answer = "now, soon, a timer before it, late, a timer after it",
    },
    .{
        .what = "one object of each global, that a page may replace",
        .script =
        \\const first = scheduler, same = scheduler === first && first instanceof Scheduler && Object.prototype.toString.call(first) === '[object Scheduler]';
        \\self.scheduler = 7;
        \\const replaced = self.scheduler;
        \\self.scheduler = first;
        \\return [same, replaced, typeof Scheduler.prototype.postTask, typeof TaskController.prototype.setPriority, TaskController.length, TaskSignal.any.length].join(', ');
        ,
        .answer = "true, 7, function, function, 0, 1",
    },
};

fn answerOf(page: h.Page, source: []const u8) ![]u8 {
    const context = page.browser.current_context orelse return error.NoPage;
    return context.evaluateScriptToString(source, testing.allocator);
}

/// Wait for `globalThis.answer`, and compare it.
fn expectAnswer(page: h.Page, what: []const u8, where: []const u8, answer: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (true) {
        const found = try answerOf(page, "String(globalThis.answer)");
        defer testing.allocator.free(found);
        if (!std.mem.eql(u8, found, "undefined")) {
            errdefer std.debug.print("{s}, {s}\n", .{ what, where });
            return testing.expectEqualStrings(answer, found);
        }
        if (!waiting.on(what)) return error.TestUnexpectedResult;
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

fn everyCase() !void {
    const page = try h.Page.open();
    defer page.close();
    var failed = false;
    for (cases) |case| {
        const body = try std.fmt.allocPrint(testing.allocator, "(async () => {{ {s} {s} }})()", .{ helpers, case.script });
        defer testing.allocator.free(body);
        const here = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; {s}.then((a) => {{ answer = a; }}, (e) => {{ answer = 'failed: ' + e; }});", .{body});
        defer testing.allocator.free(here);
        try page.run(here);
        expectAnswer(page, case.what, "on the page", case.answer) catch {
            failed = true;
        };
        const text = try std.fmt.allocPrint(testing.allocator, "{s}.then(postMessage, (e) => postMessage('failed: ' + e));", .{body});
        defer testing.allocator.free(text);
        const there = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; globalThis.worker = new Worker(URL.createObjectURL(new Blob([{f}]))); worker.onmessage = (e) => {{ answer = e.data; worker.terminate(); }}; worker.onerror = (e) => {{ answer = 'failed: ' + e.message; }};", .{std.json.fmt(text, .{})});
        defer testing.allocator.free(there);
        try page.run(there);
        expectAnswer(page, case.what, "in a worker", case.answer) catch {
            failed = true;
        };
    }
    try testing.expect(!failed);
}

test "evt657 s2: tasks of the page's scheduler, their promises, their signals and their priorities, on the page and in a worker" {
    try h.onFreshThread(everyCase);
}

fn detached() !void {
    const page = try h.Page.open();
    defer page.close();
    // A frame's tasks go with it, whatever they wait for, and with them all that they kept: a frame that nobody has is collected.
    try page.run(
        \\globalThis.ran = [];
        \\globalThis.gone = [];
        \\(function () {
        \\  for (let i = 0; i < 4; i++) {
        \\    const f = document.body.appendChild(document.createElement('iframe')), win = f.contentWindow;
        \\    const c = new win.TaskController({ priority: 'background' });
        \\    win.eval('const kept = window; globalThis.task = () => { parent.ran.push(kept.name); };');
        \\    win.scheduler.postTask(win.task); win.scheduler.postTask(win.task, { priority: 'user-blocking' }); win.scheduler.postTask(win.task, { signal: c.signal });
        \\    win.scheduler.postTask(win.task, { delay: 1 }); win.scheduler.postTask(win.task, { delay: 100000, signal: c.signal });
        \\    gone.push(new WeakRef(win.document));
        \\    const scheduler = win.scheduler;
        \\    f.remove();
        \\    if (i === 0) scheduler.postTask(() => { ran.push('detached'); }).catch((e) => { globalThis.answer = e.name + ': ' + e.message; });
        \\  }
        \\})();
    );
    try expectAnswer(page, "a detached scheduler's answer", "on the page", "NotSupportedError: Current window is detached");
    const waiting: give_up.Deadline = .default();
    while (true) {
        try page.collect();
        const left = try answerOf(page, "String(gone.filter((one) => one.deref()).length)");
        defer testing.allocator.free(left);
        if (std.mem.eql(u8, left, "0")) break;
        if (!waiting.on("four frames that nobody has")) return error.TheFramesStay;
    }
    try page.run("if (ran.length) throw new Error(ran.join());");
}

test "evt657 s2: a frame's tasks go with the frame" {
    try h.onFreshThread(detached);
}

fn kept() !void {
    const page = try h.Page.open();
    defer page.close();
    // A task keeps its signal until it has run; a signal that follows another's priority, and has a listener for that, stays while the
    // other does, and goes with it.
    try page.run(
        \\globalThis.told = []; globalThis.gone = []; globalThis.answer = undefined;
        \\globalThis.c = new TaskController({ priority: 'background' });
        \\(function () {
        \\  for (let i = 0; i < 6; i++) {
        \\    const s = TaskSignal.any([], { priority: c.signal });
        \\    if (i % 2) s.onprioritychange = (e) => { told.push(i + ' ' + e.target.priority); };
        \\    gone.push(new WeakRef(s));
        \\  }
        \\  let own = new TaskController({ priority: 'background' });
        \\  const task = scheduler.postTask(() => 'ran at ' + own.signal.priority, { signal: own.signal, delay: 5 });
        \\  own.setPriority('user-blocking');
        \\  task.then((a) => { answer = a; });
        \\})();
    );
    try page.collect();
    try expectAnswer(page, "a task that alone has its signal", "on the page", "ran at user-blocking");
    try page.collect();
    try page.run("if (gone.map((one) => one.deref() ? 1 : 0).join('') !== '010101') throw new Error('stay: ' + gone.map((one) => one.deref() ? 1 : 0).join(''));");
    try page.run("c.setPriority('user-visible'); if (told.join() !== '1 user-visible,3 user-visible,5 user-visible') throw new Error(told.join());");
    try page.run("globalThis.c = null;");
    const waiting: give_up.Deadline = .default();
    while (true) {
        try page.collect();
        const left = try answerOf(page, "String(gone.filter((one) => one.deref()).length)");
        defer testing.allocator.free(left);
        if (std.mem.eql(u8, left, "0")) break;
        if (!waiting.on("three signals whose source is gone")) return error.TheSignalsStay;
    }
}

test "evt657 s2: what a task and a priority's source keep, and no longer" {
    try h.onFreshThread(kept);
}
