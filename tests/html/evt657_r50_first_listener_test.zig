//! Lane evt657 round 50 (GitHub #927, #947): the first listener of a target that is no node is kept in the target.
//!
//! A target that is no node is there to be listened to, and mostly by one: a signal, a request, a port, an emitter of a page's own.
//! Its list was a block made with the first listener and freed with the target: 900 of the 4,600 instructions of a target that is
//! made, listened to and dropped, and as many of a signal's that somebody listens to.
//!
//! The first test counts the blocks that the Browser's heap was asked for, with the listener and without. The others hold the lists to
//! what a page may see, through what they grow to and shrink to, with collections between, on the page and in a worker.

const h = @import("refcount_holders_helpers.zig");
const give_up = @import("give_up");
const std = h.std;
const testing = h.testing;

const Made = struct { what: []const u8, make: []const u8, hear: []const u8 };

const made = [_]Made{
    .{ .what = "a target, by a function", .make = "const t = new EventTarget();", .hear = "t.addEventListener('ping', f);" },
    .{ .what = "a target, by an object", .make = "const t = new EventTarget();", .hear = "t.addEventListener('ping', o);" },
    .{ .what = "a page's own emitter", .make = "const t = new Emitter();", .hear = "t.addEventListener('ping', f);" },
    .{ .what = "a signal, by a function", .make = "const t = new AbortController().signal;", .hear = "t.addEventListener('abort', f);" },
    .{ .what = "a signal, by its handler", .make = "const t = new AbortController().signal;", .hear = "t.onabort = f;" },
    .{ .what = "a request", .make = "const t = new XMLHttpRequest();", .hear = "t.onload = f;" },
    .{ .what = "a file's reader", .make = "const t = new FileReader();", .hear = "t.onload = f;" },
};

const targets = 500;

/// The blocks of general memory that were asked for so far: a list's is one, where the target and its State are none.
fn blocksMade(page: h.Page) !usize {
    const stats = (try page.browser.scope.heapEngine()).stats();
    return stats.general_objects.total_allocations + stats.bytes.total_allocations + stats.satellite.total_allocations;
}

fn askedFor() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.f = () => {}; globalThis.o = { handleEvent() {} }; globalThis.Emitter = class extends EventTarget {}; globalThis.kept = [];");
    var failed = false;
    for (made) |case| {
        // What each of them costs without a listener, and with one; the first round makes what the counts begin with.
        var counts: [3]usize = undefined;
        for ([_][]const u8{ case.hear, "", case.hear }, &counts) |hear, *count| {
            const source = try std.fmt.allocPrint(testing.allocator, "kept.length = 0; (function () {{ for (let i = 0; i < {d}; i++) {{ {s} {s} kept.push(t); }} }})();", .{ targets, case.make, hear });
            defer testing.allocator.free(source);
            const before = try blocksMade(page);
            try page.run(source);
            count.* = try blocksMade(page) - before;
        }
        const for_it = counts[2] -| counts[1];
        if (for_it > targets / 10) {
            std.debug.print("{s}: {d} blocks for the first listeners of {d}\n", .{ case.what, for_it, targets });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r50: a target that is no node asks for no memory with its first listener" {
    try h.onFreshThread(askedFor);
}

/// Targets that gain and lose listeners at random - functions, objects, an event handler - beside a list that this keeps of them: each
/// hears what is its own, in the order it came, whatever its list grew to, with listeners that nothing but the list holds.
const beside =
    \\globalThis.wrong = [];
    \\let seed = 12345;
    \\const below = (n) => { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor(seed / 65536) % n; };
    \\const Emitter = class extends EventTarget {};
    \\const kinds = [() => new EventTarget(), () => new Emitter(), () => new AbortController().signal, () => new XMLHttpRequest()];
    \\let heard = [];
    \\globalThis.round = (n) => {
    \\  const all = [];
    \\  for (let i = 0; i < n; i++) all.push({ target: kinds[i % kinds.length](), model: [], handler: null });
    \\  const most = [1, 1, 2, 3, 5, 12, 80];
    \\  for (let step = 0; step < n * 12; step++) {
    \\    const one = all[below(n)], limit = most[one.limit ??= below(most.length)];
    \\    const kind = below(10), id = step;
    \\    if (kind < 5 && one.model.length < limit) {
    \\      const callback = below(3) ? (e) => { heard.push(id); } : { handleEvent() { heard.push(id); } };
    \\      const once = below(6) === 0;
    \\      one.target.addEventListener('abort', callback, { once });
    \\      one.model.push({ id, callback: below(2) ? new WeakRef(callback) : callback, once });
    \\    } else if (kind < 7 && one.model.length) {
    \\      const at = below(one.model.length), gone = one.model[at];
    \\      if (gone.handler) one.target.onabort = null;
    \\      else one.target.removeEventListener('abort', gone.callback instanceof WeakRef ? gone.callback.deref() : gone.callback);
    \\      one.model.splice(at, 1);
    \\    } else if (kind === 7 && 'onabort' in one.target && one.model.length < limit) {
    \\      const at = one.model.findIndex((other) => other.handler);
    \\      one.target.onabort = () => { heard.push(id); };
    \\      if (at < 0) one.model.push({ id, handler: true }); else one.model[at].id = id;
    \\    } else {
    \\      heard = [];
    \\      one.target.dispatchEvent(new Event('abort'));
    \\      const own = one.model.map((other) => other.id);
    \\      one.model = one.model.filter((other) => !other.once);
    \\      if (heard.join() !== own.join()) wrong.push(step + ': ' + heard.join() + ' for ' + own.join());
    \\    }
    \\  }
    \\  // Those whose turn it was not, and the ones that nobody listens to any more: nothing of theirs is another's.
    \\  for (const one of all) {
    \\    heard = [];
    \\    one.target.dispatchEvent(new Event('abort'));
    \\    if (heard.join() !== one.model.map((other) => other.id).join()) wrong.push('last: ' + heard.join());
    \\  }
    \\};
;

fn eachItsOwn() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(beside);
    // The collections that V8 thinks of come between, and one of all.
    for (0..4) |_| {
        try page.run("round(400);");
        try page.run("TestUtils.gc();");
    }
    try page.run("if (wrong.length) throw new Error(wrong.length + ' wrong: ' + wrong.slice(0, 3).join('; '));");
}

test "evt657 r50: a target hears what is its own, wherever its list is" {
    try h.onFreshThread(eachItsOwn);
}

fn keptThroughCollections() !void {
    const page = try h.Page.open();
    defer page.close();
    // Listeners that nothing holds but their targets' lists: in the target's own place, in a list that grew out of it, and in one that
    // lost its first and got another.
    try page.run(
        \\globalThis.told = [];
        \\globalThis.kept = [];
        \\(function () {
        \\  for (let i = 0; i < 60; i++) {
        \\    const t = i % 2 ? new EventTarget() : new AbortController().signal, mark = { i };
        \\    const gone = () => { told.push('gone'); };
        \\    if (i % 5 === 0) t.addEventListener('abort', gone);
        \\    t.addEventListener('abort', () => { told.push(mark.i); });
        \\    if (i % 3 === 0) t.addEventListener('abort', { handleEvent() { told.push(mark.i); } });
        \\    if (i % 5 === 0) t.removeEventListener('abort', gone);
        \\    kept.push(t);
        \\  }
        \\})();
        \\TestUtils.gc(); TestUtils.gc();
        \\for (const t of kept) t.dispatchEvent(new Event('abort'));
        \\const want = [];
        \\for (let i = 0; i < 60; i++) { want.push(i); if (i % 3 === 0) want.push(i); }
        \\if (told.join() !== want.join()) throw new Error(told.join());
        \\// A target that a dispatch is at loses its last listener, and gets one while it runs: that one is for the next event.
        \\told.length = 0;
        \\const t = new EventTarget();
        \\t.addEventListener('ping', function first() { told.push('first'); t.removeEventListener('ping', first); TestUtils.gc(); t.addEventListener('ping', () => { told.push('second'); }); });
        \\t.dispatchEvent(new Event('ping')); told.push('|'); t.dispatchEvent(new Event('ping'));
        \\if (told.join() !== 'first,|,second') throw new Error(told.join());
        \\// One whose list grows while its first listener runs: they are for the next event too, in their order.
        \\told.length = 0;
        \\const grows = new EventTarget();
        \\grows.addEventListener('ping', () => { told.push('a'); for (let k = told.length === 1 ? 0 : 9; k < 9; k++) grows.addEventListener('ping', () => { told.push(k); }); });
        \\grows.dispatchEvent(new Event('ping')); told.push('|'); grows.dispatchEvent(new Event('ping'));
        \\if (told.join() !== 'a,|,a,0,1,2,3,4,5,6,7,8') throw new Error(told.join());
    );
}

test "evt657 r50: what only a list holds stays through collections, and a list changes under its own dispatch" {
    try h.onFreshThread(keptThroughCollections);
}

fn inAWorker() !void {
    const page = try h.Page.open();
    defer page.close();
    const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answers = []; const text = `{s}\nround(200); round(200); postMessage(wrong.length ? wrong.slice(0, 3).join('; ') : 'right'); close();`;\n" ++
        "for (let i = 0; i < 2; i++) {{ const worker = new Worker(URL.createObjectURL(new Blob([text]))); worker.onmessage = (e) => {{ answers.push(e.data); }}; worker.onerror = (e) => {{ answers.push(e.message); }}; }}", .{beside});
    defer testing.allocator.free(source);
    try page.run(source);
    const waiting: give_up.Deadline = .default();
    const context = page.browser.current_context orelse return error.NoPage;
    while (true) {
        const both = try context.evaluateScriptToString("String(answers.length === 2)", testing.allocator);
        defer testing.allocator.free(both);
        if (std.mem.eql(u8, both, "true")) break;
        if (!waiting.on("two workers' answers")) return error.TheWorkersAreSilent;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try page.run("if (answers.join() !== 'right,right') throw new Error(answers.join());");
}

test "evt657 r50: a worker's targets hear what is their own" {
    try h.onFreshThread(inAWorker);
}
