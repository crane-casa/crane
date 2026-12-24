//! Lane evt657, scheduler (GitHub #58): `scheduler.yield()`, and what the engine hands on from a task to what comes of it.
//!
//! The web tests of scheduler/tentative/yield/ ask for the order of continuations among posted tasks and timers. These ask for it in a
//! worker too, and for what is the engine's part: the state that a task has goes with each promise that comes of it, as long as it
//! takes to settle, and with nothing else.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const give_up = @import("give_up");

const Case = struct { what: []const u8, script: []const u8, answer: []const u8 };

const helpers =
    \\const order = [], note = (name) => () => { order.push(name); return name; };
    \\const rest = (ms = 20) => new Promise((done) => setTimeout(done, ms));
    \\const said = (promise) => promise.then((value) => 'gave ' + value, (error) => 'threw ' + (error?.name ?? error));
    \\// Another task of the page's, which the loop queues now: an observer hears of a mark. (Timers are looked at by the clock.)
    \\const ordinary = (name) => { const observer = new PerformanceObserver(() => { observer.disconnect(); order.push(name); }); observer.observe({ entryTypes: ['mark'] }); performance.mark(name); };
    \\// A task that yields before each of its parts.
    \\const parts = (name, count = 3) => async () => { for (let i = 1; i <= count; i++) { order.push(name + i); await scheduler.yield(); } order.push(name + ' ends'); };
;

const cases = [_]Case{
    .{
        .what = "what follows goes in front of the others of the task's own priority, and of the page's other tasks where that is not the background",
        .script =
        \\ordinary('another task');
        \\const all = [];
        \\for (const priority of ['background', 'user-visible', 'user-blocking']) {
        \\  all.push(scheduler.postTask(parts(priority), { priority }), scheduler.postTask(note(priority + ' other'), { priority }));
        \\}
        \\await Promise.all(all);
        \\return order.join(', ');
        ,
        .answer = "user-blocking1, user-blocking2, user-blocking3, user-blocking ends, user-blocking other, " ++
            "another task, user-visible1, user-visible2, user-visible3, user-visible ends, user-visible other, " ++
            "background1, background2, background3, background ends, background other",
    },
    .{
        .what = "with no task of the scheduler's below it, it is user-visible",
        .script =
        \\const all = [scheduler.postTask(note('blocking'), { priority: 'user-blocking' }), scheduler.postTask(note('visible')), scheduler.postTask(note('background'), { priority: 'background' })];
        \\ordinary('another task');
        \\const gave = await scheduler.yield();
        \\order.push('after ' + gave);
        \\await Promise.all(all);
        \\return order.join(', ');
        ,
        .answer = "blocking, after undefined, visible, another task, background",
    },
    .{
        .what = "the state goes with every promise that comes of the task, and with no other task",
        .script =
        \\const c = new TaskController({ priority: 'user-blocking' });
        \\const seen = [];
        \\// What a yield() would have: in front of a user-blocking task that waits, or behind it.
        \\const ask = async (name) => { let first = 'other'; const other = scheduler.postTask(() => { first ??= 'other'; }, { priority: 'user-blocking' }); first = null; const own = scheduler.yield().then(() => { first ??= 'own'; }); await Promise.all([other, own]); seen.push(name + ' ' + first); };
        \\await scheduler.postTask(async () => {
        \\  await null; await ask('microtask');
        \\  await new Promise((done) => setTimeout(done, 1)); await ask('timer');
        \\  await scheduler.postTask(() => {}, { priority: 'background' }); await ask('task');
        \\  await scheduler.yield(); await ask('yield');
        \\  await fetch('data:text/plain,a').then((r) => r.text()); await ask('fetch');
        \\  await (async () => { try { await Promise.reject(1); } catch { await Promise.all([null, Promise.resolve()]); } })(); await ask('caught');
        \\  // (No worker has one of these.)
        \\  if (globalThis.MutationObserver) await new Promise((done) => { const text = new Text('a'); new MutationObserver(() => ask('observer').then(done)).observe(text, { characterData: true }); text.data = 'b'; });
        \\  else seen.push('observer own');
        \\}, { signal: c.signal });
        \\await new Promise((done) => setTimeout(done, 1)); await ask('elsewhere');
        \\let promise;
        \\await scheduler.postTask(() => { promise = Promise.resolve(); }, { signal: c.signal });
        \\await promise.then(() => ask('made by the task, waited for elsewhere'));
        \\return seen.join(', ');
        ,
        .answer = "microtask own, timer own, task own, yield own, fetch own, caught own, observer own, elsewhere other, made by the task, waited for elsewhere other",
    },
    .{
        .what = "aborted with the task that it comes of, before and while it waits; and moved with its signal's priority",
        .script =
        \\const c = new TaskController({ priority: 'background' });
        \\let open; const gate = new Promise((done) => { open = done; });
        \\const waits = scheduler.postTask(async () => { order.push('starts'); await scheduler.yield(); order.push('goes on'); }, { signal: c.signal });
        \\const calls = scheduler.postTask(async () => { await gate; return said(scheduler.yield()); }, { signal: c.signal });
        \\await scheduler.postTask(note('last of the background'), { priority: 'background' });
        \\await scheduler.postTask(() => {}, { priority: 'background' });
        \\const d = new TaskController({ priority: 'background' });
        \\const moves = scheduler.postTask(async () => { const p = scheduler.yield().then(note('moved')); d.setPriority('user-blocking'); await p; }, { signal: d.signal });
        \\const other = scheduler.postTask(() => scheduler.postTask(note('blocking'), { priority: 'user-blocking' }), { priority: 'background' });
        \\await Promise.all([moves, other]);
        \\const e = new TaskController();
        \\const pending = scheduler.postTask(() => { const p = said(scheduler.yield()); e.abort('stopped'); return p; }, { signal: e.signal });
        \\const own = said(pending);
        \\c.abort('too late'); open();
        \\return [...order, '|', await said(waits), await said(calls), await own].join(', ');
        ,
        .answer = "starts, goes on, last of the background, moved, blocking, |, gave undefined, gave threw too late, threw stopped",
    },
};

fn answerOf(page: h.Page, source: []const u8) ![]u8 {
    const context = page.browser.current_context orelse return error.NoPage;
    return context.evaluateScriptToString(source, testing.allocator);
}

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

test "evt657 s3: yield() comes back in its place, with its task's signal and priority, on the page and in a worker" {
    try h.onFreshThread(everyCase);
}

/// `abortAgent()`: the abort that a script deadline and a worker's end ask for.
fn abortSteps(data: ?*anyopaque, _: []const h.runtime.JSValue) h.runtime.EngineError!h.runtime.JSValue {
    h.engine.abortRunningScript(@ptrCast(@alignCast(data.?)));
    return .undefined;
}

fn endsBadly() !void {
    const page = try h.Page.open();
    defer page.close();
    const agent = page.browser.getAgent() orelse return error.NoAgent;
    const abort: h.runtime.BuiltinFunction = .{ .steps = abortSteps, .data = agent };
    try h.engine.defineBuiltinFunction(page.browser.getRealm() orelse return error.NoRealm, "abortAgent", 0, &abort);
    // Whether the next task has a state of a blocking one: its yield() would come back in front of a blocking task that waits.
    try page.run(
        \\globalThis.blocking = { priority: 'user-blocking' };
        \\globalThis.next = () => { globalThis.answer = undefined; setTimeout(() => {
        \\  const order = [];
        \\  Promise.all([scheduler.postTask(() => { order.push('a blocking task'); }, blocking), scheduler.yield().then(() => { order.push('the next task'); })]).then(() => { answer = order.join(', '); });
        \\}); };
    );
    const ends = [_]struct { what: []const u8, script: []const u8 }{
        .{ .what = "a callback that throws", .script = "scheduler.postTask(() => { throw new Error('thrown'); }, blocking).catch(() => {}); next();" },
        .{ .what = "a callback whose promise is rejected", .script = "scheduler.postTask(async () => { await null; throw new Error('thrown'); }, blocking).catch(() => {}); next();" },
        .{ .what = "a callback whose script is ended", .script = "scheduler.postTask(() => { abortAgent(); for (;;) {} }, blocking).catch(() => {}); next();" },
        .{ .what = "a job of the task whose script is ended", .script = "scheduler.postTask(async () => { await null; abortAgent(); for (;;) {} }, blocking).catch(() => {}); next();" },
        .{ .what = "an idle callback that throws", .script = "requestIdleCallback(() => { next(); throw new Error('thrown'); });" },
        .{ .what = "an idle callback whose script is ended", .script = "requestIdleCallback(() => { next(); abortAgent(); for (;;) {} });" },
    };
    for (ends) |end| {
        errdefer std.debug.print("{s}\n", .{end.what});
        try page.run("globalThis.answer = undefined;");
        try page.run(end.script);
        const waiting: give_up.Deadline = .default();
        while (true) {
            // What ends the script leaves the agent so until its host says that it may go on.
            h.engine.resumeScripts(agent);
            const found = try answerOf(page, "String(globalThis.answer)");
            defer testing.allocator.free(found);
            if (!std.mem.eql(u8, found, "undefined")) {
                try testing.expectEqualStrings("a blocking task, the next task", found);
                break;
            }
            if (!waiting.on(end.what)) return error.TestUnexpectedResult;
            _ = try page.browser.runEventLoopBlocking(20);
        }
    }
    // A worker that is terminated in the middle of a task that has a state, and one that closes itself there.
    try page.run(
        \\globalThis.answer = undefined;
        \\(async () => {
        \\  const start = (body) => { const worker = new Worker(URL.createObjectURL(new Blob([`scheduler.postTask(() => { ${body} }, { priority: 'user-blocking' });`]))); return new Promise((said) => { worker.onmessage = () => said(worker); }); };
        \\  for (let i = 0; i < 3; i++) (await start('postMessage(1); for (;;) {}')).terminate();
        \\  for (let i = 0; i < 3; i++) await start('postMessage(1); close(); scheduler.yield();');
        \\  return 'ended';
        \\})().then((a) => { answer = a; }, (e) => { answer = 'failed: ' + e; });
    );
    try expectAnswer(page, "a worker that ends in a task with a state", "in a worker", "ended");
}

test "evt657 s3: the next task has no state, however the one before it ended" {
    try h.onFreshThread(endsBadly);
}

fn everyCaseInTwoBrowsers() !void {
    // Two agents at once, on a thread each, with a worker's beside them: the state is the agent's own.
    var failures: [2]?anyerror = @splat(null);
    const Run = struct {
        fn run(failure: *?anyerror) void {
            everyCase() catch |err| {
                failure.* = err;
            };
        }
    };
    var threads: [2]std.Thread = undefined;
    for (&threads, &failures) |*thread, *failure| thread.* = try std.Thread.spawn(.{}, Run.run, .{failure});
    for (threads) |thread| thread.join();
    for (failures) |failure| if (failure) |err| return err;
}

test "evt657 s3: two schedulers in two agents, and their workers', have their own states" {
    try everyCaseInTwoBrowsers();
}

fn windowsAndIdle() !void {
    const page = try h.Page.open();
    defer page.close();
    // Each window's scheduler has its own state: a task that calls another window's yield() hands it none. An idle callback's is of the
    // background, whoever made the scheduler.
    try page.run(
        \\globalThis.answer = undefined;
        \\(async () => {
        \\  const order = [], note = (name) => () => { order.push(name); };
        \\  const frame = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\  const other = scheduler.postTask(note('a visible task'));
        \\  await scheduler.postTask(async () => {
        \\    const waits = scheduler.postTask(note('a blocking task'), { priority: 'user-blocking' });
        \\    await Promise.all([frame.scheduler.yield().then(note('theirs')), scheduler.yield().then(note('ours')), waits]);
        \\  }, { priority: 'user-blocking' });
        \\  await other;
        \\  const idle = new Promise((done) => { requestIdleCallback(async () => {
        \\    const all = [scheduler.yield().then(note('the idle continuation')), new Promise((f) => setTimeout(f)).then(note('a timer')), scheduler.postTask(note('a background task'), { priority: 'background' })];
        \\    await Promise.all(all); done();
        \\  }); });
        \\  await idle;
        \\  return order.join(', ');
        \\})().then((a) => { answer = a; }, (e) => { answer = 'failed: ' + e; });
    );
    try expectAnswer(page, "two windows and an idle callback", "on the page", "ours, a blocking task, theirs, a visible task, a timer, the idle continuation, a background task");
    // A promise of the frame's that the frame resolves: what waits for it here goes on with our state. And one whose frame is gone when
    // its reaction runs, with the frame's state: our scheduler has none of it, and the frame's own says that it is detached.
    try page.run(
        \\globalThis.answer = undefined;
        \\(async () => {
        \\  const order = [], note = (name) => () => { order.push(name); };
        \\  const ask = async (name) => { const other = scheduler.postTask(note(name + ': a blocking task'), { priority: 'user-blocking' }); await Promise.all([other, scheduler.yield().then(note(name + ': ours'))]); };
        \\  const element = document.body.appendChild(document.createElement('iframe')), win = element.contentWindow;
        \\  await scheduler.postTask(async () => {
        \\    await new win.Promise((done) => { win.setTimeout(done, 1); });
        \\    await ask('theirs');
        \\    await win.eval('new Promise((done) => { setTimeout(() => scheduler.postTask(done, { priority: "background" })); })');
        \\    await ask('theirs, in a task of theirs');
        \\  }, { priority: 'user-blocking' });
        \\  let open; const gate = new Promise((done) => { open = done; });
        \\  const theirs = win.scheduler, signal = new win.TaskController({ priority: 'user-blocking' }).signal;
        \\  let begun; const began = new Promise((done) => { begun = done; });
        \\  const end = new Promise((ended) => { theirs.postTask(async () => { begun(); await gate; await ask('gone'); await theirs.yield().catch((e) => { order.push(e.name); }); ended(); }, { signal }); });
        \\  await began;
        \\  element.remove();
        \\  await new Promise((done) => setTimeout(done, 1));
        \\  TestUtils.gc();
        \\  open();
        \\  await end;
        \\  return order.join(', ');
        \\})().then((a) => { answer = a; }, (e) => { answer = 'failed: ' + e; });
    );
    try expectAnswer(page, "a promise of another realm, and a state whose frame is gone", "on the page", "theirs: ours, theirs: a blocking task, " ++
        "theirs, in a task of theirs: ours, theirs, in a task of theirs: a blocking task, gone: a blocking task, gone: ours, NotSupportedError");
    // The page's task and the worker's go on at the same time, each with its own, whatever they send each other.
    try page.run(
        \\globalThis.answer = undefined;
        \\(async () => {
        \\  const ask = `const ask = async (priority) => { const order = []; await Promise.all([scheduler.postTask(() => { order.push('a task'); }, { priority }), scheduler.yield().then(() => { order.push('own'); })]); return order.join(); };`;
        \\  const worker = new Worker(URL.createObjectURL(new Blob([`${ask} scheduler.postTask(async () => { for (let i = 0; i < 5; i++) { const message = new Promise((done) => { onmessage = done; }); postMessage('ready'); await message; postMessage([await ask('background'), await ask('user-visible')].join(' then ')); await new Promise((done) => { onmessage = done; }); } }, { priority: 'background' });`])));
        \\  const next = () => new Promise((done) => { worker.onmessage = (e) => done(e.data); });
        \\  const said = new Set();
        \\  await scheduler.postTask(async () => {
        \\    const ask = async (priority) => { const order = []; await Promise.all([scheduler.postTask(() => { order.push('a task'); }, { priority }), scheduler.yield().then(() => { order.push('own'); })]); return order.join(); };
        \\    let message = next();
        \\    for (let i = 0; i < 5; i++) {
        \\      await message; message = next(); worker.postMessage(1);
        \\      said.add('the page: ' + await ask('user-blocking'));
        \\      said.add('the worker: ' + await message); message = next(); worker.postMessage(2);
        \\    }
        \\  }, { priority: 'user-blocking' });
        \\  worker.terminate();
        \\  return [...said].join('; ');
        \\})().then((a) => { answer = a; }, (e) => { answer = 'failed: ' + e; });
    );
    // (In front of the other background tasks, and behind a visible one: the worker's own state is of the background.)
    try expectAnswer(page, "a page's task and its worker's at once", "on both", "the page: own,a task; the worker: own,a task then a task,own");
    // What waited to come back goes with its frame, and says nothing.
    try page.run(
        \\globalThis.answer = undefined;
        \\(function () {
        \\  globalThis.gone = [];
        \\  for (let i = 0; i < 3; i++) {
        \\    const f = document.body.appendChild(document.createElement('iframe')), win = f.contentWindow;
        \\    win.scheduler.postTask(async () => { const kept = win; gone.push(new WeakRef(win.document)); f.remove(); await win.scheduler.yield().catch(() => {}); kept.name; });
        \\  }
        \\})();
    );
    const waiting: give_up.Deadline = .default();
    while (true) {
        try page.collect();
        const left = try answerOf(page, "String(gone.length === 3 && !gone.some((one) => one.deref()))");
        defer testing.allocator.free(left);
        if (std.mem.eql(u8, left, "true")) break;
        if (!waiting.on("three frames that a continuation was all that had")) return error.TheFramesStay;
    }
}

test "evt657 s3: the state is one scheduler's own, an idle callback's is the background's, and a frame's continuations go with it" {
    try h.onFreshThread(windowsAndIdle);
}
