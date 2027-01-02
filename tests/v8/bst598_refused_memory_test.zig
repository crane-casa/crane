//! A script that asks for memory outside its heap and does not get it - a buffer, shared or not, a resizable one, a WebAssembly memory - hears of it, a RangeError,
//! and goes on (GitHub #1941).
//!
//! Before V8 gives such a piece up it collects, and in its last resort it calls the callback of a heap at its limit, as it does for a piece of the heap
//! (src/heap/heap-allocator.cc RetryCustomAllocate, src/heap/heap.cc CollectAllAvailableGarbage). It does not say which of the two it is. The callback took
//! each for a full heap and killed the agent: the script had its RangeError, caught it, and its page was gone when it ended.
//!
//! - Each kind of memory outside the heap, refused twenty times: twenty RangeErrors, and nobody is killed.
//! - A heap that really is full is as before: right after a refusal, by small arrays or by one piece, and while another agent has nothing but refusals.
//! - For a piece that may be one of the heap's an agent has room past its limit, 1 GiB: until the script goes on, and in one long call no more than once.
//! - When buffers have all the memory there is for them, V8 has what it needs for itself (GitHub #1955): the digits of a BigInt, the matches of an expression,
//!   the buffer of a typed array that it kept in its heap. For these it knows no way to go on without: it ends the process, with every page in it.
//!
//! What the pieces take is addresses: nobody writes into them.

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

const mb = 1024 * 1024;

/// The agents' own limit: several times what a Window realm takes, and a script fills it in no time.
const memory_limit = 32 * mb;

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// How often an agent's host heard that the agent was killed at its limit.
const Heard = struct {
    kills: std.atomic.Value(u32) = .init(0),

    fn killed(host: ?*anyopaque, _: *engine.Agent) void {
        const self: *Heard = @ptrCast(@alignCast(host.?));
        _ = self.kills.fetchAdd(1, .monotonic);
    }
};

const hooks: engine.HostHooks = .{ .scriptExceededMemoryLimit = Heard.killed };

/// An agent with a Window realm of a cross-origin isolated page, which has a SharedArrayBuffer.
const Agent = struct {
    heard: Heard = .{},
    scope: runtime.BrowserScope,
    agent: *engine.Agent,
    realm: runtime.Context,

    fn init(self: *Agent, limit: ?usize) !void {
        self.* = .{ .scope = runtime.BrowserScope.init(std.testing.allocator), .agent = undefined, .realm = undefined };
        errdefer self.scope.deinit();
        self.agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .host = &self.heard, .allocator = std.testing.allocator, .memory_limit = limit });
        errdefer engine.destroyAgent(self.agent);
        self.realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = self.agent, .allocator = std.testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://refused.test", .browser_scope = &self.scope, .create_global_object = createGlobal });
    }

    fn deinit(self: *Agent) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
        self.scope.deinit();
    }

    /// `source`'s value as a string, or the error that ended it.
    fn run(self: *Agent, source: []const u8) ![]u8 {
        return engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "refused.js", null, std.testing.allocator, .{ .report = report });
    }

    /// `source`'s value is the string `expected`.
    fn expect(self: *Agent, expected: []const u8, source: []const u8) !void {
        const got = self.run(source) catch |err| {
            if (self.heard.kills.load(.monotonic) != 0) std.debug.print("the agent was killed as if its heap were full\n", .{});
            return err;
        };
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings(expected, got);
    }

    /// `source` never comes to its end, for the agent is killed, once.
    fn expectKilledBy(self: *Agent, source: []const u8) !void {
        if (self.run(source)) |value| {
            std.testing.allocator.free(value);
            return error.TheScriptWentPastItsLimit;
        } else |_| {}
        try std.testing.expectEqual(@as(u32, 1), self.heard.kills.load(.monotonic));
        if (self.run("6 * 7")) |value| {
            std.testing.allocator.free(value);
            return error.ScriptRanAfterTheKill;
        } else |_| {}
    }
};

/// `check` on a thread of its own, whose agent it makes.
fn onThread(comptime check: fn () anyerror!void) !void {
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            test_process.start();
            result.* = check();
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.thread, .{&result});
    thread.join();
    try result;
}

/// How many of twenty times `ask` threw a RangeError; anything else that it throws ends the script. A first statement of its own takes what there is.
fn refusals(comptime first: []const u8, comptime ask: []const u8) []const u8 {
    return "globalThis.kept = []; globalThis.refused = 0; " ++ first ++ "for (let i = 0; i < 20; i++) try { " ++ ask ++ "; } catch (error) { if (!(error instanceof RangeError)) throw error; refused++; } String(refused)";
}

/// Takes pieces until there is none left, and more than one.
fn takesAll(comptime piece: []const u8) []const u8 {
    return "try { for (;;) kept.push(" ++ piece ++ "); } catch (error) { if (kept.length < 2) throw new Error(kept.length + ' and then ' + error); } ";
}

fn refusedAndGoesOn(comptime first: []const u8, comptime ask: []const u8) !void {
    try onThread(struct {
        fn check() !void {
            // With the smallest limit too, and with V8's own.
            for ([_]?usize{ memory_limit, null }) |limit| {
                var agent: Agent = undefined;
                try agent.init(limit);
                defer agent.deinit();
                try agent.expect("20", comptime refusals(first, ask));
                try std.testing.expectEqual(@as(u32, 0), agent.heard.kills.load(.monotonic));
                // The page is there still, with all that it had.
                try agent.expect("true 42", "String(kept.length >= 0) + ' ' + 6 * 7");
            }
        }
    }.check);
}

test "a script that is refused a buffer goes on" {
    try refusedAndGoesOn("", "new ArrayBuffer(2 ** 34)");
}

test "a script that is refused one more buffer when it has many goes on" {
    try refusedAndGoesOn(takesAll("new ArrayBuffer(2 ** 30)"), "kept.push(new ArrayBuffer(2 ** 30))");
}

test "a script that is refused a shared buffer goes on" {
    try refusedAndGoesOn(takesAll("new SharedArrayBuffer(2 ** 30)"), "kept.push(new SharedArrayBuffer(2 ** 30))");
}

test "a script that is refused a larger copy of its buffer goes on" {
    try refusedAndGoesOn("kept.push(new ArrayBuffer(1024)); " ++ takesAll("new ArrayBuffer(2 ** 30)"), "kept[0].transfer(2 ** 30)");
}

test "a script that is refused a resizable buffer goes on" {
    try refusedAndGoesOn(takesAll("new ArrayBuffer(8, { maxByteLength: 2 ** 32 })"), "kept.push(new ArrayBuffer(8, { maxByteLength: 2 ** 32 }))");
}

test "a script that is refused a WebAssembly memory goes on" {
    // A memory whose maximum V8 cannot have becomes one with a smaller one, down to what it begins with: these begin with all they may have.
    try refusedAndGoesOn(takesAll("new WebAssembly.Memory({ initial: 65536, maximum: 65536 })"), "kept.push(new WebAssembly.Memory({ initial: 65536, maximum: 65536 }))");
}

test "a script whose WebAssembly memory cannot grow goes on" {
    try refusedAndGoesOn("kept.push(new WebAssembly.Memory({ initial: 1, maximum: 100 })); ", "kept[0].grow(100)");
}

/// All memory that there is for buffers: pieces of every size, until there is not a byte left for one more.
const every_byte = "globalThis.kept = []; for (const size of [2 ** 30, 2 ** 20, 2 ** 12, 64, 1]) try { for (;;) kept.push(new ArrayBuffer(size)); } catch (error) { if (!(error instanceof RangeError)) throw error; } ";

/// `source`'s value is `expected` when buffers have all the memory there is for them, for the page that has them and for one that is made then.
fn goesOnBesideBuffers(comptime expected: []const u8, comptime source: []const u8) !void {
    try onThread(struct {
        fn check() !void {
            var agent: Agent = undefined;
            try agent.init(memory_limit);
            defer agent.deinit();
            try agent.expect(expected, every_byte ++ "String(" ++ source ++ ")");
            try onThread(struct {
                fn check() !void {
                    var other: Agent = undefined;
                    try other.init(memory_limit);
                    defer other.deinit();
                    try other.expect(expected, "String(" ++ source ++ ")");
                }
            }.check);
            // What they have it from is not for buffers, however small.
            try agent.expect("0", "let made = 0; for (const size of [1, 8, 64, 65, 2 ** 20]) try { new ArrayBuffer(size); made++; } catch {} String(made)");
        }
    }.check);
}

test "the digits of a BigInt have their memory when buffers have all of theirs" {
    try goesOnBesideBuffers("422550200076076467165567735125", "2n ** 100n / 3n");
}

test "the matches of an expression with many groups have their memory when buffers have all of theirs" {
    try goesOnBesideBuffers("301", "new RegExp('(a)?'.repeat(300)).exec('aaaa').length");
}

test "a typed array of a few bytes has its buffer when buffers have all the memory there is for them" {
    // V8 keeps so small a one in its heap until its buffer is asked for, and cannot say then that there is none.
    try goesOnBesideBuffers("8 64", "new Uint8Array(8).buffer.byteLength + ' ' + new Float64Array(8).buffer.byteLength");
}

/// The figures of the range of addresses that V8 has for itself.
fn ownRange() !v8.sandbox_allocator.Stats {
    var out: v8.sandbox_allocator.Stats = .{};
    if (!v8.sandbox_allocator_exports.v8_test_SandboxAllocator_OwnStats(&out)) return error.V8HasNoRangeForItself;
    return out;
}

test "the memory that V8 has for itself is nothing but addresses until buffers have all of theirs" {
    try onThread(struct {
        fn check() !void {
            var agent: Agent = undefined;
            try agent.init(memory_limit);
            defer agent.deinit();
            try agent.expect("42", "globalThis.kept = []; for (let i = 0; i < 64; i++) kept.push(new ArrayBuffer(2 ** 20), new Uint8Array(8).buffer); 2n ** 100n / 3n; String(6 * 7)");
            v8.sandbox_allocator_exports.v8_test_SandboxAllocator_ReleaseRetained();
            const before = try ownRange();
            // Two gigabytes of them, and not a page that could be written to.
            try std.testing.expectEqual(@as(u64, 2048), before.reserved_chunks);
            try std.testing.expectEqual(@as(u64, 0), before.high_water_chunks);
            try agent.expect("8", every_byte ++ "String(new Uint8Array(8).buffer.byteLength)");
            const after = try ownRange();
            try std.testing.expectEqual(@as(u64, 1), after.live_blocks);
            try std.testing.expectEqual(@as(u64, 1), after.high_water_chunks);
        }
    }.check);
}

/// Buffers until one is refused.
const refused_once = "globalThis.kept = []; try { for (;;) kept.push(new ArrayBuffer(2 ** 30)); } catch (error) { if (!(error instanceof RangeError)) throw error; } ";

test "a heap that fills right after a refusal is full all the same" {
    try onThread(struct {
        fn check() !void {
            var agent: Agent = undefined;
            try agent.init(memory_limit);
            defer agent.deinit();
            try agent.expectKilledBy(refused_once ++ "const arrays = []; for (;;) arrays.push(new Array(8192).fill(0));");
        }
    }.check);
}

test "a piece of the heap that is more than its limit ends the agent right after a refusal too" {
    // One flat text of a gigabyte, after which nothing more is asked for.
    try onThread(struct {
        fn check() !void {
            var agent: Agent = undefined;
            try agent.init(memory_limit);
            defer agent.deinit();
            try agent.expectKilledBy(refused_once ++ "const text = '\\u0100'.repeat((1 << 29) - 24); text.charCodeAt(3); for (;;) ;");
        }
    }.check);
}

/// What V8 says of an agent's heap: how much it holds, and the most that it may come to.
const Heap = struct {
    limit: usize = 0,
    used: usize = 0,

    fn of(agent: *engine.Agent) Heap {
        var heap: Heap = .{};
        ffi.v8_Isolate_HeapSizeLimit(@ptrCast(@alignCast(agent)), &heap.limit, &heap.used);
        return heap;
    }
};

/// `look()`: the heap's limit, each time that the script calls it.
const Look = struct {
    agent: *engine.Agent,
    limits: [3]usize = @splat(0),
    count: usize = 0,

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Look = @ptrCast(@alignCast(data.?));
        self.limits[self.count] = Heap.of(self.agent).limit;
        self.count += 1;
        return .undefined;
    }
};

test "the room for a piece is one piece's, and it ends as the script goes on" {
    try onThread(struct {
        fn check() !void {
            var agent: Agent = undefined;
            try agent.init(memory_limit);
            defer agent.deinit();
            var look: Look = .{ .agent = agent.agent };
            const function: runtime.BuiltinFunction = .{ .steps = Look.steps, .data = &look };
            try engine.defineBuiltinFunction(agent.realm, "look", 0, &function);
            // Nothing between the refusal and the second look asks for interrupts, and a call of a function of script's does.
            try agent.expect("3", "globalThis.kept = []; const goOn = () => 3; look(); try { for (;;) kept.push(new ArrayBuffer(2 ** 30)); } catch { look(); } goOn(); look(); String(goOn())");
            // V8 leaves a heap a quarter above its objects (Heap::RestoreHeapLimit), and that can be a little more than its limit was.
            const before, const refused, const after = look.limits;
            errdefer std.debug.print("the heap's limit: {d}, right after the refusal {d}, when the script had gone on {d}\n", .{ before, refused, after });
            try std.testing.expect(refused > before and refused - before <= 1024 * mb);
            try std.testing.expect(after < before + memory_limit);
        }
    }.check);
}

test "one long call that takes more than the heap may have ends the agent when it comes back, right after a refusal too" {
    // JSON.parse() looks for no interrupt. Three million arrays are 48 MB, and what lists them 12: half as much again as the heap may have.
    const parse = "JSON.parse('[' + '[],'.repeat(3e6) + '[]]'); for (let i = 0; i < 1000; i++) ; 'the script went on'";
    try onThread(struct {
        fn check() !void {
            inline for (.{ parse, "globalThis.kept = []; try { for (;;) kept.push(new ArrayBuffer(2 ** 30)); } catch { " ++ parse ++ " }" }) |source| {
                var agent: Agent = undefined;
                try agent.init(memory_limit);
                defer agent.deinit();
                try agent.expectKilledBy(source);
                try std.testing.expect(Heap.of(agent.agent).used <= memory_limit + 1024 * mb);
            }
        }
    }.check);
}

/// Two agents, each on its thread: one is refused buffers for as long as the other fills its heap.
const Beside = struct {
    refused: std.atomic.Value(bool) = .init(false),
    full: std.atomic.Value(bool) = .init(false),
    refused_result: anyerror!void = {},
    full_result: anyerror!void = {},

    fn refusedOnes(self: *Beside) void {
        test_process.start();
        self.refused_result = self.refusedSteps();
        self.refused.store(true, .release);
    }

    fn refusedSteps(self: *Beside) !void {
        var agent: Agent = undefined;
        try agent.init(memory_limit);
        defer agent.deinit();
        // What it has it keeps, so that all of it at once is never there.
        try agent.expect("true", refused_once ++ "globalThis.held = kept; String(held.length > 0)");
        var ended = false;
        while (!ended) {
            ended = self.full.load(.acquire);
            try agent.expect("20", comptime refusals("", "new ArrayBuffer(2 ** 33)"));
            self.refused.store(true, .release);
        }
        try std.testing.expectEqual(@as(u32, 0), agent.heard.kills.load(.monotonic));
    }

    fn fullOne(self: *Beside) void {
        test_process.start();
        while (!self.refused.load(.acquire)) std.Thread.yield() catch {};
        self.full_result = fullSteps();
        self.full.store(true, .release);
    }

    fn fullSteps() !void {
        var agent: Agent = undefined;
        try agent.init(memory_limit);
        defer agent.deinit();
        try agent.expectKilledBy("const arrays = []; for (;;) arrays.push(new Array(8192).fill(0));");
    }
};

test "an agent whose heap is full is killed, whatever another one is refused at the time, and the other goes on" {
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    // The process starts here, and not on two threads at once.
    test_process.start();
    var beside: Beside = .{};
    const refused = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Beside.refusedOnes, .{&beside});
    const full = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Beside.fullOne, .{&beside});
    full.join();
    refused.join();
    try beside.refused_result;
    try beside.full_result;
}
