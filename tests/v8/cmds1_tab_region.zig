//! What a client gives a tab of an agent, or a worker's agent, in place of the
//! machine's: its time zone (engine.setSystemTimeZone, GitHub #718) and its locale
//! (engine.setDefaultLocale, GitHub #1306). An isolate has one of each in force and many
//! tabs, so each test asks in realms of several tabs by turns, and of several agents:
//! `Of(Given)`, with what is given:
//!
//!   set(agent, tab, name)   the operation, and `wrong` its error for `unknown`
//!   ask                     a script's expression: one line of all that asks for it
//!   one, two                two names, each with its line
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

pub const Value = struct { name: []const u8, line: []const u8 };

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

pub fn run(realm: runtime.Context, source: []const u8) !void {
    (try engine.evaluateClassicScript(realm, .{ .utf8 = source }, "cmds1.js", null, .{ .report = report })).release();
}

/// `source` in `realm`, as a string: OWNED.
pub fn say(realm: runtime.Context, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "cmds1.js", null, testing.allocator, .{ .report = report });
}

pub fn expect(expected: []const u8, realm: runtime.Context, source: []const u8) !void {
    const got = try say(realm, source);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(expected, got) catch |err| {
        std.debug.print("to {s}\n", .{source});
        return err;
    };
}

/// What a Browser has: its scope and its agent, on the thread that opened it, with
/// realms that are of its tabs.
pub const Page = struct {
    scope: *runtime.BrowserScope,
    agent: *engine.Agent,

    pub fn open() !Page {
        const scope = try testing.allocator.create(runtime.BrowserScope);
        errdefer testing.allocator.destroy(scope);
        scope.* = .init(testing.allocator);
        errdefer scope.deinit();
        return .{ .scope = scope, .agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .allocator = testing.allocator }) };
    }

    pub fn close(self: Page) void {
        engine.destroyAgent(self.agent);
        self.scope.deinit();
        testing.allocator.destroy(self.scope);
    }

    /// A Window realm of `tab`, in the window agent `key`; the Window's end lets the
    /// tab go (impls/Window.zig dropTab).
    pub fn realm(self: Page, tab: ?*runtime.TabScope, key: u64, parent: ?runtime.Context) !runtime.Context {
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

    /// How often it was asked for what a realm's tab has.
    pub fn asks(self: Page) u64 {
        return ffi.v8_Debug_RegionAsks(@ptrCast(@alignCast(self.agent)));
    }
};

/// `body` on a thread of its own.
pub fn onThread(comptime body: fn () anyerror!void) !void {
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

pub fn Of(comptime Given: type) type {
    return struct {
        const a = Given.one.name;
        const b = Given.two.name;
        const line_a = Given.one.line;
        const line_b = Given.two.line;

        fn lineOf(name: ?[]const u8, machine: []const u8) []const u8 {
            const given = name orelse return machine;
            return if (std.mem.eql(u8, given, a)) line_a else line_b;
        }

        /// Each tab of an agent has its own, in its frames, isolated worlds and worklets.
        pub fn eachTabHasItsOwn() !void {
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
            const machine = try say(three, Given.ask);
            defer testing.allocator.free(machine);

            const frame = try page.realm(tabs[0], 0, one);
            defer engine.destroyWindowRealm(frame, .navigable_destroyed);
            const world = try engine.createWorldRealm(one, &.{ .world = 7, .name = "client" });
            const worklet = try engine.createWorkletRealm(page.agent, &.{ .agent_cluster_cross_origin_isolated = true, .global = .paint, .owner = one, .api_base_url = "https://cmds1.test/", .allocator = testing.allocator });
            defer engine.destroyWorkletRealm(worklet.realm);
            worklet.realm.tab_scope = tabs[0];
            defer worklet.realm.tab_scope = null;

            const steps = [_][2]?[]const u8{ .{ a, null }, .{ a, b }, .{ null, b }, .{ b, b }, .{ null, null } };
            for (steps) |names| {
                try Given.set(page.agent, tabs[0], names[0]);
                try Given.set(page.agent, tabs[1], names[1]);
                const lines = [_][]const u8{ lineOf(names[0], machine), lineOf(names[1], machine) };
                // By turns: each call is into another tab's realm than the last.
                for (0..3) |_| {
                    for ([_]runtime.Context{ one, frame, world, worklet.realm }) |realm| {
                        try expect(lines[0], realm, Given.ask);
                        try expect(lines[1], two, Given.ask);
                        try expect(machine, three, Given.ask);
                    }
                }
            }
            // A new tab has the machine's, whatever the others have.
            try Given.set(page.agent, tabs[0], a);
            const fourth = try runtime.TabScope.create(testing.allocator, 4);
            defer fourth.release();
            const four = try page.realm(fourth, 4, null);
            defer engine.destroyWindowRealm(four, .global_detached);
            try expect(line_a, one, Given.ask);
            try expect(machine, four, Given.ask);
            // A name that the engine does not know changes nothing.
            try testing.expectError(Given.wrong, Given.set(page.agent, tabs[0], Given.unknown));
            try testing.expectError(Given.wrong, Given.set(page.agent, fourth, Given.unknown));
            try expect(line_a, one, Given.ask);
            try expect(machine, four, Given.ask);
        }

        /// Script that called into another tab's realm goes on with its own tab's.
        pub fn afterACallIntoAnotherTab() !void {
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
            const machine = try say(two, Given.ask);
            defer testing.allocator.free(machine);

            var there: Visit = .{ .there = two, .source = "said = [" ++ Given.ask ++ ", (back(), " ++ Given.ask ++ ")].join(' ')" };
            try there.define(one, "there");
            var back: Visit = .{ .there = one, .source = "heard = " ++ Given.ask };
            try back.define(two, "back");
            for ([_]?[]const u8{ null, b, null }) |name| {
                try Given.set(page.agent, first, a);
                try Given.set(page.agent, second, name);
                try expect(line_a ++ " " ++ line_a ++ " " ++ line_a, one, "[" ++ Given.ask ++ ", (there(), " ++ Given.ask ++ "), heard].join(' ')");
                const twice = try std.mem.join(testing.allocator, " ", &.{ lineOf(name, machine), lineOf(name, machine) });
                defer testing.allocator.free(twice);
                try expect(twice, two, "said");
            }
        }

        /// A promise job has that of its own realm, where a page and the window that it opened have one queue.
        pub fn inAPromiseJob() !void {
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
            const machine = try say(other, Given.ask);
            defer testing.allocator.free(machine);
            const realms = [_]runtime.Context{ opener, popup, other };
            const steps = [_][3]?[]const u8{ .{ a, null, b }, .{ a, b, null }, .{ b, b, a }, .{ null, null, null } };
            for (steps) |names| {
                for (tabs, names) |tab, name| try Given.set(page.agent, tab, name);
                for (realms) |realm| try run(realm, "said = new Set()");
                // Two rounds: the second's jobs are made with the first's settled.
                for (0..2) |_| {
                    // A script stays open, so that nothing checkpoints until all have
                    // queued: each queue holds jobs of both its realms, by turns.
                    const open = try engine.prepareToRunScript(opener);
                    for (0..3) |_| for (realms) |realm| try run(realm, "Promise.resolve().then(() => said.add(" ++ Given.ask ++ ")).then(async () => { await null; said.add(" ++ Given.ask ++ ") })");
                    engine.cleanUpAfterRunningScript(open);
                    try engine.performMicrotaskCheckpoint(page.agent);
                }
                for (realms, names) |realm, name| try expect(lineOf(name, machine), realm, "[...said].join(' ')");
            }
        }

        /// An agent is asked for nothing while no tab of it has one, whatever another agent's have.
        pub fn askedForOnlyWhileThereIsOne() !void {
            const page = try Page.open();
            defer page.close();
            const tab = try runtime.TabScope.create(testing.allocator, 1);
            defer tab.release();
            const realm = try page.realm(tab, 1, null);
            defer engine.destroyWindowRealm(realm, .global_detached);
            const machine = try say(realm, Given.ask);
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
                    try Given.set(theirs.agent, own, a);
                    try expect(line_a, window, Given.ask);
                    try testing.expect(theirs.asks() > 0);
                    self.started.set(testing.io);
                    self.over.waitUncancelable(testing.io);
                    try expect(line_a, window, Given.ask);
                }
            };
            var other: Other = .{};
            const thread = try std.Thread.spawn(.{}, Other.thread, .{&other});
            other.started.waitUncancelable(testing.io);
            for (0..50) |_| try expect(machine, realm, Given.ask);
            try testing.expectEqual(@as(u64, 0), page.asks());

            // It is asked while a tab of its own has one, and no longer.
            try Given.set(page.agent, tab, b);
            for (0..50) |_| try expect(line_b, realm, Given.ask);
            const while_set = page.asks();
            try testing.expect(while_set >= 50);
            try Given.set(page.agent, tab, null);
            for (0..50) |_| try expect(machine, realm, Given.ask);
            try testing.expectEqual(while_set, page.asks());
            other.over.set(testing.io);
            thread.join();
            try other.result;
        }

        /// It ends with the tab, and with its agent.
        pub fn endsWithTheTab() !void {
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
                const machine = try say(realm, Given.ask);
                defer testing.allocator.free(machine);
                try Given.set(page.agent, closing, a);
                try expect(line_a, gone, Given.ask);
                try expect(machine, realm, Given.ask);
                engine.destroyWindowRealm(gone, .global_detached);
                closing.release();
                const then = page.asks();
                try expect(machine, realm, Given.ask);
                try testing.expectEqual(then, page.asks());
                // A tab that has closed takes none.
                other.close();
                try Given.set(page.agent, other, a);
                try expect(machine, realm, Given.ask);
                try testing.expectEqual(then, page.asks());
                try Given.set(page.agent, outliving, a);
            }
            outliving.close();
        }
    };
}
