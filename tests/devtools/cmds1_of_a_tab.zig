//! What a client gives one tab of a Browser in place of the machine's - its time zone
//! (GitHub #718), its locale (GitHub #1306) - is the tab's in every realm of it: its
//! frames', isolated worlds' and ShadowRealms', and those of the workers that its pages
//! started. No other tab hears of it, not the window that a page of it opened, which may
//! have its own; another Browser of the process does not either. It outlives the page,
//! and ends with the session that gave it. `Of(Given)` is the tests of that, with what is
//! given:
//!
//!   command          the command that gives it
//!   params(value)    its parameters; an empty value takes it back
//!   js               makes `said()`: one line of all that asks for it
//!   one, two         two values, each with its line
//!   taken_words      the words with which a second session is refused
//!   same_is_taken    whether it is refused when it asks for the one that is in force
//!   made             run in the page before anything is given
//!   keeps(page, machine)   asked after each change

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

pub const Value = struct { value: []const u8, line: []const u8 };

const isolated_headers = "Cross-Origin-Embedder-Policy: require-corp\r\n";

/// Two pages answer each other's messages, each saying its line as the message comes,
/// after an `await`, in a timer's task and in a frame's, until each has said it a dozen
/// times: `turns()` is what a page said, each line once.
const turns_js =
    \\globalThis.turns = (post, first) => new Promise(done => {
    \\  const all = new Set();
    \\  let left = 12;
    \\  const say = async () => {
    \\    all.add(said()); await null; all.add(said()); await Promise.resolve().then(() => all.add(said()));
    \\    await new Promise(r => setTimeout(r)); all.add(said());
    \\    await new Promise(r => requestAnimationFrame(() => r(all.add(said())))); queueMicrotask(() => all.add(said()));
    \\  };
    \\  globalThis.answer = async () => { await say(); left -= 1; if (left >= 0) post(); if (left == 0) done([...all].join(' and ')) };
    \\  if (first) post();
    \\});
;

pub fn Of(comptime Given: type) type {
    return struct {
        const a = Given.one.value;
        const b = Given.two.value;

        /// The pages of the site, each with `said()`.
        pub const pages = [_]events.Page{
            .{ "/said.js", Given.js, "" },
            .{ "/page", "<!doctype html><title>page</title><script src=/said.js></script><script src=/ask.js></script><iframe src=/frame></iframe>", "" },
            .{ "/frame", "<!doctype html><title>frame</title><script src=/said.js></script>", "" },
            .{ "/other", "<!doctype html><title>other</title><script src=/said.js></script>", "" },
            // A page that gives the tab a new browsing context group.
            .{ "/apart", "<!doctype html><title>apart</title><script src=/said.js></script><script src=/ask.js></script>", "Cross-Origin-Opener-Policy: same-origin\r\n" },
            // What a worker says when it is asked.
            .{ "/ask.js", "const ask = port => new Promise(answered => { port.onmessage = e => answered(e.data); port.postMessage('say') });", "" },
            .{ "/worker.js", "importScripts('/said.js'); const first = said(); onmessage = e => { if (e.data == 'first') return postMessage(first); if (e.data != 'say') { const until = Atomics.load(new Int32Array(e.data), 0); postMessage('at work'); while (Atomics.load(new Int32Array(e.data), 0) == until); } postMessage(said()) };", "" },
            .{ "/nest.js", "const inner = new Worker('/worker.js'); inner.onmessage = e => postMessage(e.data); onmessage = e => inner.postMessage(e.data);", "" },
            .{ "/shared.js", "importScripts('/said.js'); onconnect = e => { const port = e.ports[0]; port.onmessage = () => port.postMessage(said()) };", "" },
            .{ "/service.js", "importScripts('/said.js'); oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim()); onmessage = e => e.source.postMessage(said());", "" },
        };
        const isolated_pages = blk: {
            var all = pages;
            for (&all) |*one| one[2] = isolated_headers;
            break :blk all;
        };

        pub fn lineOf(value: []const u8, machine: []const u8) []const u8 {
            return if (value.len == 0) machine else if (std.mem.eql(u8, value, a)) Given.one.line else Given.two.line;
        }

        pub fn give(tab: Tab, value: []const u8) !void {
            _ = try tab.ok(Given.command, Given.params(value));
        }

        /// Every realm of the page has what the client gives, and an empty value takes it back.
        pub fn inEveryRealm() !void {
            var fx: events.Fixture = .{};
            try fx.start(.{}, &pages);
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/page");
            const machine = try page.says("said()");
            try testing.expect(!std.mem.eql(u8, machine, Given.one.line) and !std.mem.eql(u8, machine, Given.two.line));

            // An isolated world, as Playwright's of its own, and workers that run before the
            // client says anything.
            const tree = try page.ok("Page.getFrameTree", .{});
            const world = cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = cdp.stringAt(tree, "frameTree.frame.id").?, .worldName = "client" }), "executionContextId").?.integer;
            try page.runIn(world, Given.js);
            try page.run(Given.made);
            try page.run("shadow = new ShadowRealm()");
            try page.run(try page.format("shadow.evaluate({f})", .{std.json.fmt(Given.js ++ "; 0", .{})}));
            _ = try page.says("ask(early = new Worker('/worker.js'))");
            _ = try page.says("ask(nested = new Worker('/nest.js'))");
            _ = try page.says("(shared = new SharedWorker('/shared.js'), ask(shared.port))");
            _ = try page.says("navigator.serviceWorker.register('/service.js').then(() => new Promise(taken => navigator.serviceWorker.controller ? taken() : navigator.serviceWorker.oncontrollerchange = taken))");

            for ([_][]const u8{ a, b, "", a, "" }) |value| {
                const line = lineOf(value, machine);
                try give(page, value);
                try page.expect(line, "said()");
                try page.expect(line, "frames[0].said()");
                try testing.expectEqualStrings(line, try page.saysIn(world, "said()"));
                try page.expect(line, "shadow.evaluate('said()')");
                try page.expect(line, "ask(early)");
                try page.expect(line, "ask(nested)");
                try page.expect(line, "ask(shared.port)");
                try page.expect(line, "ask(new Worker('/worker.js'))");
                try page.expect(line, "ask(new Worker('/nest.js'))");
                // A frame that comes later.
                try page.expect(line, "new Promise(there => { const f = document.createElement('iframe'); f.onload = () => there(f.contentWindow.said()); f.src = '/frame?' + Math.random(); document.body.append(f) })");
                // The service worker is of no tab: Chrome's is in a process of its own.
                try page.expect(machine, "new Promise(answered => { navigator.serviceWorker.onmessage = e => answered(e.data); navigator.serviceWorker.controller.postMessage('say') })");
                try Given.keeps(page, machine);
            }
        }

        /// It ends with the session that gave it, and a second session hears that one is in force.
        pub fn endsWithItsSession() !void {
            var fx: events.Fixture = .{};
            try fx.start(.{}, &pages);
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/page");
            const machine = try page.says("said()");
            const second = try page.another();
            try give(second, a);
            try page.refused(Given.command, Given.params(b), -32000, Given.taken_words);
            if (Given.same_is_taken) {
                try page.refused(Given.command, Given.params(a), -32000, Given.taken_words);
                try page.refused(Given.command, Given.params(""), -32000, Given.taken_words);
            } else {
                // The same one again is no change, and an empty one clears what the session
                // itself set: nothing.
                try give(page, a);
                try give(page, "");
            }
            try page.expect(Given.one.line, "said()");
            // Its own session gives another whenever it likes.
            try give(second, b);
            try page.expect(Given.two.line, "said()");
            try second.detach();
            try page.expect(machine, "said()");
            try give(page, b);
            try page.expect(Given.two.line, "said()");
        }

        /// Two tabs of one Browser each have their own, through messages, timers, frames and promises.
        pub fn twoTabs() !void {
            var fx: events.Fixture = .{};
            try fx.start(.{}, &pages);
            defer fx.stop();
            const one: Tab = .first(&fx);
            try one.go("/page");
            const two = try one.beside("/other");
            const machine = try two.says("said()");
            for ([_]Tab{ one, two }) |tab| {
                try tab.run(turns_js);
                try tab.run("channel = new BroadcastChannel('turns'); channel.onmessage = () => answer()");
            }
            for ([_][2][]const u8{ .{ a, "" }, .{ a, b }, .{ "", b }, .{ b, b }, .{ "", "" } }) |values| {
                try give(one, values[0]);
                try give(two, values[1]);
                const waiting = try two.begin("turns(() => channel.postMessage(0), false)");
                const first = try one.begin("turns(() => channel.postMessage(0), true)");
                try testing.expectEqualStrings(lineOf(values[0], machine), try one.end(first));
                try testing.expectEqualStrings(lineOf(values[1], machine), try two.end(waiting));
                try one.expect(lineOf(values[0], machine), "frames[0].said()");
            }
        }

        /// A page and the window that it opened, which have one agent, each have their own when one calls the other.
        pub fn anOpenedWindow() !void {
            var fx: events.Fixture = .{};
            try fx.start(.{}, &pages);
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/page");
            const machine = try page.says("said()");
            try give(page, a);
            _ = try page.says("(pop = open('/other'), new Promise(there => pop.addEventListener('load', there)))");
            const popup = try page.popup("/other");
            // The window has the machine's until its own session says another, as in Firefox.
            var its: []const u8 = machine;
            const mine = Given.one.line;
            for ([_][]const u8{ "", b, a, "" }) |value| {
                try give(popup, value);
                its = lineOf(value, machine);
                try popup.expect(its, "said()");
                // The page's script calls a listener of the window's, whose script calls one of
                // the page's: each hears its own, and what goes on after the call does too.
                try popup.run("onask = e => { heard = [said(), (opener.dispatchEvent(new Event('back')), said())].join(' and ') }; addEventListener('ask', onask)");
                try page.run("onback = () => { back = said() }; addEventListener('back', onback)");
                try page.expect(try page.format("{s} and {s} and {s} and {s} and {s}", .{ mine, its, its, mine, mine }), "[said(), (pop.dispatchEvent(new Event('ask')), pop.heard), back, said()].join(' and ')");
                try popup.run("removeEventListener('ask', onask)");
                try page.run("removeEventListener('back', onback)");
                // Their promises are settled by one script, and their reactions run in one
                // checkpoint.
                try popup.run("wait = new Promise(r => go = r).then(() => { heard = said() })");
                try page.expect(
                    try page.format("{s} and {s}", .{ mine, its }),
                    "(async () => { let mine; const own = new Promise(r => mine = r).then(() => said()); pop.go(); mine(); const line = await own; await pop.wait; return line + ' and ' + pop.heard })()",
                );
                // Messages, there and back.
                for ([_]Tab{ page, popup }) |tab| {
                    try tab.run(turns_js);
                    try tab.run("onmessage = () => answer()");
                }
                const waiting = try popup.begin("turns(() => opener.postMessage(0, '*'), false)");
                const first = try page.begin("turns(() => pop.postMessage(0, '*'), true)");
                try testing.expectEqualStrings(mine, try page.end(first));
                try testing.expectEqualStrings(its, try popup.end(waiting));
            }
            // The window goes, with one of its own; the page keeps its.
            try give(popup, b);
            _ = try page.says("(pop.close(), new Promise(gone => setTimeout(gone)))");
            try page.expect(mine, "said()");
        }

        /// The pages of another Browser of the process hear nothing of it.
        pub fn anotherBrowser() !void {
            var fx: events.Fixture = .{};
            try fx.start(.{}, &pages);
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/page");
            const machine = try page.says("said()");
            const context = cdp.stringAt(try Tab.browser(&fx).ok("Target.createBrowserContext", .{}), "browserContextId").?;
            const stranger = try page.opened("/page", context);
            // Each runs on a thread of its own, at the same time.
            const busy = "(async () => { const all = new Set(); for (let i = 0; i < 40; i++) { all.add(said()); await new Promise(r => setTimeout(r)) } return [...all].join(' and ') })()";
            for ([_][2][]const u8{ .{ a, "" }, .{ a, b }, .{ "", b }, .{ "", "" } }) |values| {
                try give(page, values[0]);
                try give(stranger, values[1]);
                const here = try page.begin(busy);
                const there = try stranger.begin(busy);
                try testing.expectEqualStrings(lineOf(values[0], machine), try page.end(here));
                try testing.expectEqualStrings(lineOf(values[1], machine), try stranger.end(there));
                try stranger.expect(lineOf(values[1], machine), "ask(new Worker('/worker.js'))");
            }
        }

        /// A worker at work hears of it when its task is over, and one that starts has it from its first line.
        pub fn aWorkerAtWork() !void {
            var fx: events.Fixture = .{};
            // The page and its worker share memory, with which the page ends the worker's task.
            try fx.start(.{}, &([_]events.Page{.{ "/isolated", "<!doctype html><title>isolated</title><script src=/said.js></script><script src=/ask.js></script>", "Cross-Origin-Opener-Policy: same-origin\r\n" ++ isolated_headers }} ++ isolated_pages));
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/isolated");
            const machine = try page.says("said()");
            try page.expect("at work", "(cell = new Int32Array(new SharedArrayBuffer(4)), new Promise(there => { w = new Worker('/worker.js'); w.onmessage = e => there(e.data); w.postMessage(cell.buffer) }))");
            try give(page, a);
            // Its task began before; the next one has it.
            try page.expect(machine, "new Promise(there => { w.onmessage = e => there(e.data); Atomics.store(cell, 0, 1) })");
            try page.expect(Given.one.line, "ask(w)");
            try page.expect(Given.one.line, "new Promise(there => { const w = new Worker('/worker.js'); w.onmessage = e => there(e.data); w.postMessage('first') })");
            try page.expect(Given.one.line, "new Promise(there => { const w = new Worker('/nest.js'); w.onmessage = e => there(e.data); w.postMessage('first') })");
        }

        /// It outlives a navigation, a reload and a page's stay in the back/forward cache.
        pub fn outlivesThePage() !void {
            var fx: events.Fixture = .{};
            try fx.start(.{}, &pages);
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/page");
            const machine = try page.says("(own = 'kept', said())");
            try give(page, a);
            try page.go("/other");
            try page.expect(Given.one.line, "said()");
            // Another site: another agent of the same Browser.
            try page.go(try page.format("http://localhost:{d}/other", .{fx.site.listener.port()}));
            try page.expect(Given.one.line, "said()");
            try give(page, b);
            try fx.goToEntry(-2);
            try page.expect(try page.format("kept {s}", .{Given.two.line}), "own + ' ' + said()");
            try give(page, "");
            try fx.goToEntry(1);
            try page.expect(machine, "said()");
            // Another browsing context group.
            try give(page, a);
            try page.go("/apart");
            try page.expect(Given.one.line, "said()");
            try page.expect(Given.one.line, "ask(new Worker('/worker.js'))");
            try give(page, b);
            try page.expect(Given.two.line, "said()");
            try page.go("/other");
            try page.expect(Given.two.line, "said()");
        }

        /// A tab that crashed has it again in its new page.
        pub fn afterACrash() !void {
            var fx: events.Fixture = .{};
            try fx.start(.{ .js_memory_limit = events.memory_limit }, &pages);
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/page");
            try give(page, a);
            try page.crash();
            try page.goOn("/page");
            try page.expect(Given.one.line, "said()");
            try page.expect(Given.one.line, "ask(new Worker('/worker.js'))");
            // It is still this session's, to change and to clear.
            try give(page, b);
            try page.expect(Given.two.line, "said()");
        }
    };
}
