//! No realm ends below a script (GitHub #1842).
//!
//! A function runs to its end whatever happens to its realm: V8 keeps what is on its stack. Whoever called it goes on behind it with the realm's
//! Window, its wrappers and its context - the microtask checkpoint of "clean up after running script", the event that was the window's current
//! one, the report of what was thrown, the conversion of what was returned, the next step of a sequence or a dictionary, the object that a
//! constructor made - and all of them go with the realm.
//!
//! So a realm that is given up below a script stops there, and the rest of its end comes behind the checkpoint of the task, where no script stands.
//! Each way into script is gone here with a function that gives up the frame it is of, twice over: as a realm that ends at once, and as a frame that
//! is removed; and with a function of an isolated world of it. The frame has a document that is shown, for only then is a function of it called, and
//! the page around it has a window agent of its own, for only then is there a queue to find. Right behind the end a few dozen handles are made, which
//! have the places of those that went. (That what waits to run in it does not: realm_microtask_test.zig, evt657_r6_microtask_run_test.zig.)
//!
//! Who closes a page, or ends its Browser, asks first whether a script stands, and is refused where one does: the last test asks there.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");
const Page = fixture.Page;

const How = enum {
    /// As a realm that ends at once.
    ended,
    /// As the realm of a frame that is removed.
    detached,
};

/// A page, a realm of its agent with a document that is shown and a window agent of its own, and `endIt()` in that realm.
const Frame = struct {
    page: *Page,
    realm: runtime.Context,
    how: How,
    /// What shows the realm's document: null once let go of.
    shown: ?*dom.browser_state.BrowsingContext = null,
    /// The frame's document.
    document: *runtime.Instance = undefined,
    builtin: runtime.BuiltinFunction = undefined,
    /// An isolated world of the frame, with an `endIt()` of its own.
    world: ?runtime.Context = null,
    worlds_builtin: runtime.BuiltinFunction = undefined,
    ended: bool = false,
    /// What was made right behind the end.
    later: [64]?*ffi.Value = @splat(null),

    fn open(self: *Frame, page: *Page, how: How) !void {
        self.* = .{ .page = page, .realm = try page.realmWith(.{ .agent_cluster = 2, .parent = page.realm }), .how = how };
        errdefer self.close();
        const window, const document = try Page.giveDocument(self.realm);
        self.shown = try dom.browser_state.BrowsingContext.initTopLevel(testing.allocator, dom.browser_state.navigablesOf(self.realm) orelse return error.NoNavigables);
        self.shown.?.setActiveDocument(document, window);
        self.document = document;
        self.builtin = .{ .steps = &endIt, .data = self };
        try engine.defineBuiltinFunction(self.realm, "endIt", 0, &self.builtin);
        // Something of the page's for the frame's script to put its functions on, which outlives it.
        try fixture.ok(page.realm, "globalThis.target = new EventTarget(); globalThis.event = new Event('x'); globalThis.given = {}; globalThis.root = document.createElement('p'); root.append('a', 'b'); 'ok'");
        for ([_][]const u8{ "target", "given", "root" }) |name| {
            const value = try fixture.global(page.realm, name);
            defer ffi.v8_Global_Dispose(value);
            try fixture.setGlobal(self.realm, name, value);
        }
    }

    fn makeWorld(self: *Frame) !runtime.Context {
        const world = try engine.createWorldRealm(self.realm, &.{ .world = 7, .name = "node650" });
        self.world = world;
        self.worlds_builtin = .{ .steps = &endIt, .data = self };
        try engine.defineBuiltinFunction(world, "endIt", 0, &self.worlds_builtin);
        return world;
    }

    fn endIt(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Frame = @ptrCast(@alignCast(data.?));
        if (self.ended) return .undefined;
        const kept = fixture.global(self.page.realm, "given") catch return error.OperationFailed;
        defer ffi.v8_Global_Dispose(kept);
        self.ended = true;
        self.hide();
        engine.destroyWindowRealm(self.realm, switch (self.how) {
            .ended => .global_detached,
            .detached => .navigable_destroyed,
        });
        for (&self.later) |*one| one.* = ffi.v8_Global_Clone(kept);
        return .undefined;
    }

    fn hide(self: *Frame) void {
        const shown = self.shown orelse return;
        self.shown = null;
        shown.releaseByOwner();
    }

    /// The realm was given up, and has ended behind the task's checkpoint; the page and its agent go on.
    fn check(self: *Frame) !void {
        testing.expect(self.ended) catch |err| {
            std.debug.print("nothing ended the realm\n", .{});
            return err;
        };
        try engine.performMicrotaskCheckpoint(self.page.agent);
        // (A frame's that is removed lives as long as script has something of it, and so do its worlds: GitHub #2215.)
        if (self.how == .ended) {
            try testing.expect(!self.realm.hasEngine());
            if (self.world) |world| try testing.expect(!world.hasEngine());
        }
        ffi.v8_Isolate_RequestGarbageCollection(@ptrCast(@alignCast(self.page.agent)));
        try fixture.ok(self.page.realm, "globalThis.later = 0; Promise.resolve().then(() => { later = 1; }); 'ok'");
        try engine.performMicrotaskCheckpoint(self.page.agent);
        try fixture.ok(self.page.realm, "later === 1 ? 'ok' : 'the page runs no microtask any more'");
    }

    fn close(self: *Frame) void {
        for (&self.later) |*one| {
            if (one.*) |value| ffi.v8_Global_Dispose(value);
            one.* = null;
        }
        self.hide();
        // (Where the collector has not taken it, it ends here, with no script below.)
        engine.destroyWindowRealm(self.realm, .global_detached);
    }
};

/// Run `body` for a frame that is given up each way inside the call that `body` makes.
fn eachWay(comptime body: fn (*Page, *Frame) anyerror!void) !void {
    for ([_]How{ .ended, .detached }) |how| {
        errdefer std.debug.print("the realm was {t}\n", .{how});
        var page = try Page.makeWith(.{ .agent_cluster = 1 });
        defer page.end();
        var frame: Frame = undefined;
        try frame.open(&page, how);
        defer frame.close();
        try body(&page, &frame);
        try frame.check();
    }
}

/// What a listener that the user agent calls, with no script below it, leaves: `add`, in the frame, puts it on the page's target.
fn heard(comptime add: []const u8) !void {
    try eachWay(struct {
        fn body(page: *Page, frame: *Frame) !void {
            try fixture.ok(frame.realm, add ++ "; 'ok'");
            _ = try fixture.fireFromNative(page.realm, "target", "event");
        }
    }.body);
}

test "node650 a realm ends inside: its listener returns" {
    try heard("target.addEventListener('x', () => { endIt(); })");
}

test "node650 a realm ends inside: its listener queues a microtask behind the end" {
    try heard("target.addEventListener('x', () => { endIt(); Promise.resolve().then(() => {}); })");
}

test "node650 a realm ends inside: its listener throws, and that is reported" {
    try heard("target.addEventListener('x', () => { endIt(); throw new Error('behind the end'); })");
}

test "node650 a realm ends inside: its listener throws a value with no place of its own" {
    try heard("target.addEventListener('x', () => { endIt(); throw 1; })");
}

test "node650 a realm ends inside: its listener is an object whose handleEvent ends it" {
    try heard("target.addEventListener('x', { handleEvent() { endIt(); } })");
}

test "node650 a realm ends inside: the read of its listener's handleEvent ends it" {
    try heard("target.addEventListener('x', { get handleEvent() { endIt(); return () => {}; } })");
}

test "node650 a realm ends inside: its listener is a bound function" {
    try heard("target.addEventListener('x', function () { endIt(); }.bind(null))");
}

test "node650 a realm ends inside: its listener is an async function" {
    try heard("target.addEventListener('x', async () => { endIt(); await 1; })");
}

test "node650 a realm ends inside: a listener that the page's own script calls" {
    try eachWay(struct {
        fn body(page: *Page, frame: *Frame) !void {
            try fixture.ok(frame.realm, "target.addEventListener('x', () => { endIt(); throw new Error('behind the end'); }); target.addEventListener('x', { handleEvent() { throw 2; } }); 'ok'");
            const got = engine.evaluateClassicScriptToString(page.realm, .{ .utf8 = "target.dispatchEvent(new Event('x')); 'ok'" }, "", null, testing.allocator, .{ .report = quiet, .host = null }) catch return;
            testing.allocator.free(got);
        }
    }.body);
}

fn quiet(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// A script of the frame's own, evaluated by the host.
fn evaluated(comptime source: []const u8) !void {
    try eachWay(struct {
        fn body(_: *Page, frame: *Frame) !void {
            const got = engine.evaluateClassicScriptToString(frame.realm, .{ .utf8 = source }, "https://evt657.test/a.js", null, testing.allocator, .{ .report = quiet, .host = null }) catch return;
            testing.allocator.free(got);
        }
    }.body);
}

test "node650 a realm ends inside: a script ends it and has a value" {
    try evaluated("endIt(); 'a value'");
}

test "node650 a realm ends inside: a script ends it and has an object for its value, which is made a string" {
    try evaluated("({ toString() { endIt(); return 'a value'; } })");
}

test "node650 a realm ends inside: a script ends it and throws" {
    try evaluated("endIt(); throw new Error('behind the end')");
}

test "node650 a realm ends inside: a microtask behind a script ends it, and another one waits" {
    try evaluated("queueMicrotask(() => { endIt(); }); queueMicrotask(() => {}); Promise.resolve().then(() => {}); 'a value'");
}

test "node650 a realm ends inside: a promise job behind a script ends it, and throws" {
    try evaluated("Promise.resolve().then(() => { endIt(); throw new Error('behind the end'); }); 'a value'");
}

test "node650 a realm ends inside: a script's sequence ends it between two of its steps" {
    try evaluated("const blob = new Blob({ *[Symbol.iterator]() { yield 'a'; endIt(); yield 'b'; } }); String(blob.size)");
}

test "node650 a realm ends inside: a script's dictionary ends it as one member is read, and the next one follows" {
    try evaluated("const event = new Event('x', { get bubbles() { endIt(); return true; }, get cancelable() { return { valueOf() { return 1; } }; } }); String(event.bubbles)");
}

/// A callback function of the realm's that native code invokes, as a timer's is.
fn invoked(comptime function: []const u8) !void {
    try eachWay(struct {
        fn body(page: *Page, frame: *Frame) !void {
            const value = try engine.evaluateClassicScript(frame.realm, .{ .utf8 = "(" ++ function ++ ")" }, "", null, .{ .report = quiet, .host = null });
            const callback: engine.CallbackFunction = .{ .function = value, .context = null };
            defer callback.function.release();
            switch (engine.invokeCallbackFunction(page.realm, "", &callback, .undefined, &.{}, .{ .report = .{ .report = quiet, .host = null } }) catch return) {
                .normal => |answer| answer.release(),
                .throw => |thrown| thrown.release(),
            }
        }
    }.body);
}

test "node650 a realm ends inside: a callback function that native code invokes ends it and answers" {
    try invoked("() => { endIt(); return {}; }");
}

test "node650 a realm ends inside: a callback function that native code invokes ends it and throws" {
    try invoked("() => { endIt(); throw new Error('behind the end'); }");
}

/// The same with `source`, a script of an isolated world of the frame's.
fn inItsWorld(comptime source: []const u8, comptime then: ?[]const u8) !void {
    try eachWay(struct {
        fn body(page: *Page, frame: *Frame) !void {
            const world = try frame.makeWorld();
            const got = engine.evaluateClassicScriptToString(world, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = quiet, .host = null }) catch null;
            if (got) |text| testing.allocator.free(text);
            if (then) |event| _ = try dom.fire_event.dispatchTrusted(frame.document, try fixture.platformObject(page.realm, event));
        }
    }.body);
}

test "node650 a realm ends inside: a script of an isolated world of the frame's ends it and has a value" {
    try inItsWorld("endIt(); 'a value'", null);
}

test "node650 a realm ends inside: a listener of an isolated world of the frame's ends it, and throws" {
    try inItsWorld("document.addEventListener('x', () => { endIt(); throw new Error('behind the end'); }); 'a value'", "event");
}

/// The page has an iterator whose filter is of the frame's: `filter` in the frame.
fn filtered(comptime filter: []const u8) !void {
    try eachWay(struct {
        fn body(page: *Page, frame: *Frame) !void {
            try fixture.ok(frame.realm, "given.filter = " ++ filter ++ "; 'ok'");
            try fixture.ok(page.realm, "globalThis.iterator = document.createNodeIterator(root, NodeFilter.SHOW_ALL, given.filter); 'ok'");
            _ = interfaces.NodeIterator.call_nextNode(try fixture.platformObject(page.realm, "iterator")) catch {};
        }
    }.body);
}

test "node650 a realm ends inside: a node filter ends it and answers" {
    try filtered("() => { endIt(); return 1; }");
}

test "node650 a realm ends inside: a node filter ends it and answers with an object" {
    try filtered("() => ({ valueOf() { endIt(); return 1; } })");
}

test "node650 a realm ends inside: a node filter that is an object ends it" {
    try filtered("({ acceptNode() { endIt(); return 1; } })");
}

test "node650 a realm ends inside: a node filter ends it and throws" {
    try filtered("() => { endIt(); throw new Error('behind the end'); }");
}

test "node650 a realm ends inside: an event handler ends it and answers" {
    try eachWay(struct {
        fn body(page: *Page, frame: *Frame) !void {
            try fixture.ok(frame.realm, "root.onclick = () => { endIt(); return false; }; 'ok'");
            try fixture.ok(page.realm, "globalThis.event = new Event('click', { cancelable: true }); 'ok'");
            _ = try fixture.fireFromNative(page.realm, "root", "event");
        }
    }.body);
}

/// What each end of each realm is told, asked by a function of the page's.
const Asked = struct {
    realms: [3]runtime.Context,
    builtin: runtime.BuiltinFunction = undefined,
    times: usize = 0,
    answers: [3][4]Ending = undefined,

    const Ending = v8.protocol_realms.Ending;
    /// `answers`' columns.
    const hows = [4]engine.WindowRealmEnd{ .global_detached, .navigable_destroyed, .page_closed, .browser_ended };

    fn ask(self: *Asked) void {
        self.times += 1;
        for (&self.answers, self.realms) |*answers, realm| {
            for (answers, hows) |*answer, how| answer.* = v8.protocol_realms.endingOf(realm, how);
        }
    }

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        @as(*Asked, @ptrCast(@alignCast(data.?))).ask();
        return .undefined;
    }

    /// It was asked `times` times by now, and told `expected` for a page's own realm, a frame's and a popup's.
    fn expect(self: *Asked, times: usize, expected: [3][4]Ending) !void {
        try testing.expectEqual(times, self.times);
        for (expected, self.answers) |wanted, got| try testing.expectEqualSlices(Ending, &wanted, &got);
    }
};

test "node650 a realm ends inside: none ends below a script, and who closes a page or ends its Browser is refused there" {
    var page = try Page.make();
    defer page.end();
    var asked: Asked = .{ .realms = .{ page.realm, try page.realmWith(.{ .parent = page.realm }), try page.realmWith(.{ .parent = page.realm, .auxiliary = true }) } };
    defer engine.destroyWindowRealm(asked.realms[2], .global_detached);
    asked.builtin = .{ .steps = &Asked.steps, .data = &asked };
    try engine.defineBuiltinFunction(page.realm, "ask", 0, &asked.builtin);

    const below: [3][4]Asked.Ending = .{ .{ .give_up, .give_up, .refuse, .refuse }, .{ .give_up, .detach, .refuse, .refuse }, .{ .give_up, .detach, .refuse, .refuse } };
    const behind: [3][4]Asked.Ending = .{ .{ .now, .now, .now, .now }, .{ .now, .detach, .now, .now }, .{ .now, .detach, .now, .now } };
    // A script's own call, a promise's job, a listener that the user agent calls.
    try fixture.ok(page.realm, "ask(); 'ok'");
    try asked.expect(1, below);
    try fixture.ok(page.realm, "Promise.resolve().then(() => { ask(); }); 'ok'");
    try asked.expect(2, below);
    try fixture.ok(page.realm, "globalThis.target = new EventTarget(); globalThis.event = new Event('x'); target.addEventListener('x', () => { ask(); }); 'ok'");
    _ = try fixture.fireFromNative(page.realm, "target", "event");
    try asked.expect(3, below);
    // The host has prepared to run one.
    {
        const scope = try engine.prepareToRunScript(page.realm);
        defer engine.cleanUpAfterRunningScript(scope);
        asked.ask();
        try asked.expect(4, below);
    }
    // And no script stands.
    asked.ask();
    try asked.expect(5, behind);
    try testing.expect(!engine.hasRunningScript(page.agent));
    // A detached one is its owner's to end.
    engine.destroyWindowRealm(asked.realms[1], .navigable_destroyed);
    asked.ask();
    try testing.expectEqual(.now, asked.answers[1][0]);
    try fixture.ok(page.realm, "ask(); 'ok'");
    try testing.expectEqual(.give_up, asked.answers[1][0]);
}

test "node650 a realm ends inside: one that is given up ends before its agent, with no checkpoint between" {
    for ([_]bool{ false, true }) |has_world| {
        var page = try Page.make();
        defer page.end();
        var frame: Frame = undefined;
        try frame.open(&page, .ended);
        if (has_world) _ = try frame.makeWorld();
        // (A page's own, of its agent, which nobody ends again.)
        const other = try page.realmWith(.{});
        var ends: Ends = .{ .realm = other };
        ends.builtin = .{ .steps = &Ends.steps, .data = &ends };
        try engine.defineBuiltinFunction(frame.realm, "endOther", 0, &ends.builtin);
        const scope = try engine.prepareToRunScript(page.realm);
        {
            // No clean up of a script's performs a checkpoint inside another.
            defer engine.cleanUpAfterRunningScript(scope);
            try fixture.ok(frame.realm, "endOther(); endIt(); 'ok'");
            try testing.expect(other.hasEngine() and frame.realm.hasEngine());
        }
        for (&frame.later) |*one| {
            if (one.*) |value| ffi.v8_Global_Dispose(value);
            one.* = null;
        }
    }
}

const Ends = struct {
    realm: runtime.Context,
    builtin: runtime.BuiltinFunction = undefined,

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Ends = @ptrCast(@alignCast(data.?));
        engine.destroyWindowRealm(self.realm, .global_detached);
        return .undefined;
    }
};
