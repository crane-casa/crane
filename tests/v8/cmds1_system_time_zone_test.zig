//! engine.setSystemTimeZone [system_time_zone] (GitHub #718): the time zone that a
//! client gives a tab, or a worker's agent. V8 has one for the process - ICU's
//! default - and an isolate has many tabs, so each test asks in realms of several
//! tabs by turns, and of several agents: Date's offset, Intl.DateTimeFormat with no
//! `timeZone` and with one, and Temporal.
//!
//! Each test runs on a thread of its own, with an agent, tabs and realms on
//! std.testing.allocator.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const ffi = @import("v8").ffi;

const ask = "[new Date(1719835200000).getTimezoneOffset(), Intl.DateTimeFormat().resolvedOptions().timeZone, Intl.DateTimeFormat('en', { timeZone: 'Europe/Berlin' }).resolvedOptions().timeZone, Temporal.Now.timeZoneId()].join()";
const tokyo = "-540,Asia/Tokyo,Europe/Berlin,Asia/Tokyo";
const st_johns = "150,America/St_Johns,Europe/Berlin,America/St_Johns";

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

fn run(realm: runtime.Context, source: []const u8) !void {
    (try engine.evaluateClassicScript(realm, .{ .utf8 = source }, "cmds1.js", null, .{ .report = report })).release();
}

/// `source` in `realm`, as a string: OWNED.
fn say(realm: runtime.Context, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "cmds1.js", null, testing.allocator, .{ .report = report });
}

fn expect(expected: []const u8, realm: runtime.Context, source: []const u8) !void {
    const got = try say(realm, source);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(expected, got) catch |err| {
        std.debug.print("to {s}\n", .{source});
        return err;
    };
}

/// What a Browser has: its scope and its agent, on the thread that opened it, with
/// realms that are of its tabs.
const Page = struct {
    scope: *runtime.BrowserScope,
    agent: *engine.Agent,

    fn open() !Page {
        const scope = try testing.allocator.create(runtime.BrowserScope);
        errdefer testing.allocator.destroy(scope);
        scope.* = .init(testing.allocator);
        errdefer scope.deinit();
        return .{ .scope = scope, .agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .allocator = testing.allocator }) };
    }

    fn close(self: Page) void {
        engine.destroyAgent(self.agent);
        self.scope.deinit();
        testing.allocator.destroy(self.scope);
    }

    /// A Window realm of `tab`, in the window agent `key`; the Window's end lets the
    /// tab go (impls/Window.zig dropTab).
    fn realm(self: Page, tab: ?*runtime.TabScope, key: u64, parent: ?runtime.Context) !runtime.Context {
        const made = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = self.agent,
            .allocator = testing.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://cmds1.test",
            .browser_scope = self.scope,
            .parent = parent,
            .create_global_object = createGlobal,
            .agent_cluster = key,
        });
        if (tab) |t| made.tab_scope = t.retain();
        return made;
    }

    fn asks(self: Page) u64 {
        return ffi.v8_Debug_TimeZoneAsks(@ptrCast(@alignCast(self.agent)));
    }
};

/// `body` on a thread of its own.
fn onThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
            defer own_runtime.end();
            result.* = body();
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&result});
    thread.join();
    try result;
}

test "every realm of an agent has the time zone that the agent is given, as a worker's has, until it is given the machine's back" {
    try onThread(struct {
        fn body() !void {
            const page = try Page.open();
            defer page.close();
            const early = try page.realm(null, 1, null);
            defer engine.destroyWindowRealm(early, .global_detached);
            const machine = try say(early, ask);
            defer testing.allocator.free(machine);
            // A Date keeps the fields that were read off it, for the zone of then.
            try run(early, "kept = new Date(1719835200000); kept.getHours(); made = Intl.DateTimeFormat()");
            try engine.setSystemTimeZone(page.agent, null, "Asia/Tokyo");
            try expect(tokyo, early, ask);
            try expect("21,true", early, "[kept.getHours(), made.resolvedOptions().timeZone != 'Asia/Tokyo'].join()");
            const late = try page.realm(null, 2, null);
            defer engine.destroyWindowRealm(late, .global_detached);
            try expect(tokyo, late, ask);
            for ([_][]const u8{ "Foo/Bar", "", "asia/tokyo", "Asia/Tokyo\x00", "\xff" }) |name| {
                try testing.expectError(error.InvalidTimeZone, engine.setSystemTimeZone(page.agent, null, name));
                try expect(tokyo, late, ask);
            }
            try engine.setSystemTimeZone(page.agent, null, "America/St_Johns");
            try expect(st_johns, early, ask);
            try expect("9", early, "kept.getHours()");
            try engine.setSystemTimeZone(page.agent, null, null);
            try expect(machine, early, ask);
            try expect(machine, late, ask);
            // Each Date hears of every change that comes after it was made: V8 takes the
            // fields of one of the first zone for the second's (putTimeZoneInForce).
            try run(early, "dates = []");
            for (0..3) |_| for ([_]?[]const u8{ "Asia/Tokyo", "America/St_Johns", "Europe/Berlin", null }) |name| {
                try engine.setSystemTimeZone(page.agent, null, name);
                try run(early, "dates.push(new Date(1719835200000))");
                try expect("", early, "dates.map(date => date.getHours() - new Date(1719835200000).getHours()).filter(wrong => wrong)");
            };
            // The agent as a whole: nothing asks which realm it is.
            try testing.expectEqual(@as(u64, 0), page.asks());
        }
    }.body);
}

test "each tab of an agent has its own time zone, in its frames, isolated worlds and worklets" {
    try onThread(struct {
        fn body() !void {
            const page = try Page.open();
            defer page.close();
            var tabs: [3]*runtime.TabScope = undefined;
            for (&tabs, 1..) |*tab, id| tab.* = try runtime.TabScope.create(testing.allocator, id);
            defer for (tabs) |tab| tab.release();
            const one = try page.realm(tabs[0], 1, null);
            defer engine.destroyWindowRealm(one, .global_detached);
            const two = try page.realm(tabs[1], 2, null);
            defer engine.destroyWindowRealm(two, .global_detached);
            const three = try page.realm(tabs[2], 3, null);
            defer engine.destroyWindowRealm(three, .global_detached);
            const machine = try say(three, ask);
            defer testing.allocator.free(machine);

            const frame = try page.realm(tabs[0], 0, one);
            defer engine.destroyWindowRealm(frame, .navigable_destroyed);
            const world = try engine.createWorldRealm(one, &.{ .world = 7, .name = "client" });
            const worklet = try engine.createWorkletRealm(page.agent, &.{ .agent_cluster_cross_origin_isolated = true, .global = .paint, .owner = one, .api_base_url = "https://cmds1.test/", .allocator = testing.allocator });
            defer engine.destroyWorkletRealm(worklet.realm);
            worklet.realm.tab_scope = tabs[0];
            defer worklet.realm.tab_scope = null;

            const steps = [_][2]?[]const u8{ .{ "Asia/Tokyo", null }, .{ "Asia/Tokyo", "America/St_Johns" }, .{ null, "America/St_Johns" }, .{ "America/St_Johns", "America/St_Johns" }, .{ null, null } };
            for (steps) |names| {
                try engine.setSystemTimeZone(page.agent, tabs[0], names[0]);
                try engine.setSystemTimeZone(page.agent, tabs[1], names[1]);
                const lines = [_][]const u8{ lineOf(names[0], machine), lineOf(names[1], machine) };
                // By turns: each call is into another tab's realm than the last.
                for (0..3) |_| {
                    for ([_]runtime.Context{ one, frame, world, worklet.realm }) |realm| {
                        try expect(lines[0], realm, ask);
                        try expect(lines[1], two, ask);
                        try expect(machine, three, ask);
                    }
                }
            }
            // A new tab has the machine's, whatever the others have.
            try engine.setSystemTimeZone(page.agent, tabs[0], "Asia/Tokyo");
            const fourth = try runtime.TabScope.create(testing.allocator, 4);
            defer fourth.release();
            const four = try page.realm(fourth, 4, null);
            defer engine.destroyWindowRealm(four, .global_detached);
            try expect(tokyo, one, ask);
            try expect(machine, four, ask);
            // A name that the engine does not know changes nothing.
            try testing.expectError(error.InvalidTimeZone, engine.setSystemTimeZone(page.agent, tabs[0], "Foo/Bar"));
            try testing.expectError(error.InvalidTimeZone, engine.setSystemTimeZone(page.agent, fourth, "Foo/Bar"));
            try expect(tokyo, one, ask);
            try expect(machine, four, ask);
        }
    }.body);
}

fn lineOf(name: ?[]const u8, machine: []const u8) []const u8 {
    const given = name orelse return machine;
    return if (std.mem.eql(u8, given, "Asia/Tokyo")) tokyo else st_johns;
}

/// A builtin of one realm's whose steps run a script in another's, as a listener or an
/// event handler of another window's is run.
const Visit = struct {
    there: runtime.Context,
    source: []const u8,
    function: runtime.BuiltinFunction = undefined,

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Visit = @ptrCast(@alignCast(data.?));
        run(self.there, self.source) catch return runtime.EngineError.OperationFailed;
        return .undefined;
    }

    fn define(self: *Visit, realm: runtime.Context, name: []const u8) !void {
        self.function = .{ .steps = steps, .data = self };
        try engine.defineBuiltinFunction(realm, name, 0, &self.function);
    }
};

test "script that called into another tab's realm goes on in its own tab's time zone" {
    try onThread(struct {
        fn body() !void {
            const page = try Page.open();
            defer page.close();
            const first = try runtime.TabScope.create(testing.allocator, 1);
            defer first.release();
            const second = try runtime.TabScope.create(testing.allocator, 2);
            defer second.release();
            const one = try page.realm(first, 1, null);
            defer engine.destroyWindowRealm(one, .global_detached);
            const two = try page.realm(second, 1, null);
            defer engine.destroyWindowRealm(two, .global_detached);
            const machine = try say(two, ask);
            defer testing.allocator.free(machine);

            var there: Visit = .{ .there = two, .source = "said = [" ++ ask ++ ", (back(), " ++ ask ++ ")].join(' ')" };
            try there.define(one, "there");
            var back: Visit = .{ .there = one, .source = "heard = " ++ ask };
            try back.define(two, "back");
            for ([_]?[]const u8{ null, "America/St_Johns", null }) |name| {
                try engine.setSystemTimeZone(page.agent, first, "Asia/Tokyo");
                try engine.setSystemTimeZone(page.agent, second, name);
                try expect(tokyo ++ " " ++ tokyo ++ " " ++ tokyo, one, "[" ++ ask ++ ", (there(), " ++ ask ++ "), heard].join(' ')");
                const twice = try std.mem.join(testing.allocator, " ", &.{ lineOf(name, machine), lineOf(name, machine) });
                defer testing.allocator.free(twice);
                try expect(twice, two, "said");
            }
        }
    }.body);
}

test "a promise job has the time zone of its own realm, where a page and the window that it opened have one queue" {
    try onThread(struct {
        fn body() !void {
            const page = try Page.open();
            defer page.close();
            var tabs: [3]*runtime.TabScope = undefined;
            for (&tabs, 1..) |*tab, id| tab.* = try runtime.TabScope.create(testing.allocator, id);
            defer for (tabs) |tab| tab.release();
            // The first two have one window agent, and so one queue; the third its own.
            const opener = try page.realm(tabs[0], 1, null);
            defer engine.destroyWindowRealm(opener, .global_detached);
            const popup = try page.realm(tabs[1], 1, null);
            defer engine.destroyWindowRealm(popup, .global_detached);
            const other = try page.realm(tabs[2], 2, null);
            defer engine.destroyWindowRealm(other, .global_detached);
            const machine = try say(other, ask);
            defer testing.allocator.free(machine);
            const realms = [_]runtime.Context{ opener, popup, other };
            const steps = [_][3]?[]const u8{ .{ "Asia/Tokyo", null, "America/St_Johns" }, .{ "Asia/Tokyo", "America/St_Johns", null }, .{ "America/St_Johns", "America/St_Johns", "Asia/Tokyo" }, .{ null, null, null } };
            for (steps) |names| {
                for (tabs, names) |tab, name| try engine.setSystemTimeZone(page.agent, tab, name);
                for (realms) |realm| try run(realm, "said = new Set()");
                // Two rounds: the second's jobs are made with the first's settled.
                for (0..2) |_| {
                    // A script stays open, so that nothing checkpoints until all have
                    // queued: each queue holds jobs of both its realms, by turns.
                    const open = try engine.prepareToRunScript(opener);
                    for (0..3) |_| for (realms) |realm| try run(realm, "Promise.resolve().then(() => said.add(" ++ ask ++ ")).then(async () => { await null; said.add(" ++ ask ++ ") })");
                    engine.cleanUpAfterRunningScript(open);
                    try engine.performMicrotaskCheckpoint(page.agent);
                }
                for (realms, names) |realm, name| try expect(lineOf(name, machine), realm, "[...said].join(' ')");
            }
        }
    }.body);
}

test "an agent is asked for no time zone while no tab of it has one, whatever another agent's have" {
    try onThread(struct {
        fn body() !void {
            const page = try Page.open();
            defer page.close();
            const tab = try runtime.TabScope.create(testing.allocator, 1);
            defer tab.release();
            const realm = try page.realm(tab, 1, null);
            defer engine.destroyWindowRealm(realm, .global_detached);
            const machine = try say(realm, ask);
            defer testing.allocator.free(machine);

            // Another Browser of the process, on its own thread, with a zone all the while.
            const Other = struct {
                started: std.Io.Event = .unset,
                over: std.Io.Event = .unset,
                result: anyerror!void = {},

                fn thread(self: *@This()) void {
                    self.result = self.live();
                    self.started.set(testing.io);
                }

                fn live(self: *@This()) !void {
                    const theirs = try Page.open();
                    defer theirs.close();
                    const own = try runtime.TabScope.create(testing.allocator, 2);
                    defer own.release();
                    const window = try theirs.realm(own, 1, null);
                    defer engine.destroyWindowRealm(window, .global_detached);
                    try engine.setSystemTimeZone(theirs.agent, own, "Asia/Tokyo");
                    try expect(tokyo, window, ask);
                    try testing.expect(theirs.asks() > 0);
                    self.started.set(testing.io);
                    self.over.waitUncancelable(testing.io);
                    try expect(tokyo, window, ask);
                }
            };
            var other: Other = .{};
            const thread = try std.Thread.spawn(.{}, Other.thread, .{&other});
            other.started.waitUncancelable(testing.io);
            for (0..50) |_| try expect(machine, realm, ask);
            try testing.expectEqual(@as(u64, 0), page.asks());

            // It is asked while a tab of its own has one, and no longer.
            try engine.setSystemTimeZone(page.agent, tab, "America/St_Johns");
            for (0..50) |_| try expect(st_johns, realm, ask);
            const while_set = page.asks();
            try testing.expect(while_set >= 50);
            try engine.setSystemTimeZone(page.agent, tab, null);
            for (0..50) |_| try expect(machine, realm, ask);
            try testing.expectEqual(while_set, page.asks());
            other.over.set(testing.io);
            thread.join();
            try other.result;
        }
    }.body);
}

test "a tab's time zone ends with the tab, and with its agent" {
    try onThread(struct {
        fn body() !void {
            // The agent ends first, as in a Browser's end, whose tabs' records go after it.
            const outliving = try runtime.TabScope.create(testing.allocator, 1);
            defer outliving.release();
            {
                const page = try Page.open();
                defer page.close();
                const closing = try runtime.TabScope.create(testing.allocator, 2);
                const other = try runtime.TabScope.create(testing.allocator, 3);
                defer other.release();
                const gone = try page.realm(closing, 1, null);
                const realm = try page.realm(other, 2, null);
                defer engine.destroyWindowRealm(realm, .global_detached);
                const machine = try say(realm, ask);
                defer testing.allocator.free(machine);
                try engine.setSystemTimeZone(page.agent, closing, "Asia/Tokyo");
                try expect(tokyo, gone, ask);
                try expect(machine, realm, ask);
                engine.destroyWindowRealm(gone, .global_detached);
                closing.release();
                const then = page.asks();
                try expect(machine, realm, ask);
                try testing.expectEqual(then, page.asks());
                // A tab that has closed takes none.
                other.close();
                try engine.setSystemTimeZone(page.agent, other, "Asia/Tokyo");
                try expect(machine, realm, ask);
                try testing.expectEqual(then, page.asks());
                try engine.setSystemTimeZone(page.agent, outliving, "Asia/Tokyo");
            }
            outliving.close();
        }
    }.body);
}
