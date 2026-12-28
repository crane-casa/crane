//! A streaming parse that has stopped wakes its agent (engine_protocol.zig ScriptStream; GitHub #1285, #569). It runs on a thread of the
//! adapter's own, and whoever waits for it asks once a turn of the agent's event loop: a loop that sleeps hears of the end only through
//! the agent's wake target (AgentOptions.engine_task_sink), as it hears of an engine's task.
//!
//! The parse waits here until the test has read the target's wake word, so its end always comes after that look. What is counted is the
//! word, never a time.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const runtime = @import("runtime");
const test_process = @import("test_process.zig");
const script_stream = @import("v8").protocol_script_stream;

extern fn crane_test_hold_script_streams(agent: *anyopaque, hold: ?*const runtime.task_sink.Hold) void;

const hooks: engine.HostHooks = .{};

/// Keeps the parses of an agent back until the test lets them go.
const Gate = struct {
    open: std.atomic.Value(bool) = .init(false),

    fn hold(self: *Gate) runtime.task_sink.Hold {
        return .{ .context = self, .call = wait };
    }

    fn wait(context: *anyopaque) void {
        const self: *Gate = @ptrCast(@alignCast(context));
        const waiting: give_up.Deadline = .default();
        while (!self.open.load(.acquire)) {
            if (!waiting.on("the test to let the parse run")) return;
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }
};

/// A loop's wait: until the word has moved since `seen`. False: nothing woke it.
fn woken(sink: *runtime.TaskSink, seen: u32, what: []const u8) bool {
    const waiting: give_up.Deadline = .default();
    while (sink.wakeWord() == seen) {
        if (!waiting.on(what)) return false;
        sink.waitForWorkSince(seen, std.time.ns_per_s);
    }
    return true;
}

const Case = struct { what: []const u8, text: []const u8, ends: bool, state: engine.ScriptStreamState };

test "evt657 scriptStream: a parse that stops wakes its agent, whether it read the end or stopped at an error of a text that is still open" {
    test_process.start();
    const sink = try runtime.TaskSink.create(testing.allocator);
    defer sink.release();
    defer sink.close();
    {
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .allocator = std.heap.c_allocator, .engine_task_sink = sink });
        defer engine.destroyAgent(agent);
        for ([_]Case{
            .{ .what = "a script that ends", .text = "data", .ends = true, .state = .ended },
            // Long enough for the scanner, which reads some letters ahead.
            .{ .what = "an error in a text that goes on", .text = "................................................................", .ends = false, .state = .rejected },
        }) |case| {
            var gate: Gate = .{};
            crane_test_hold_script_streams(agent, &gate.hold());
            const stream = try engine.scriptStreamBegin(agent, .script, null);
            defer engine.scriptStreamRelease(agent, stream);
            try engine.scriptStreamPush(stream, case.text);
            if (case.ends) engine.scriptStreamEnd(stream);
            while (engine.runEngineTasks(agent)) {}
            // A loop's turn: the word, the look, the wait.
            const seen = sink.wakeWord();
            try testing.expectEqual(engine.ScriptStreamState.parsing, engine.scriptStreamState(stream));
            gate.open.store(true, .release);
            try testing.expect(woken(sink, seen, case.what));
            // What the wake says is there to be read.
            try testing.expectEqual(case.state, engine.scriptStreamState(stream));
        }
        // And one that nobody waits for any more: its slot is free for the next with the turn that the wake makes.
        var gate: Gate = .{};
        crane_test_hold_script_streams(agent, &gate.hold());
        const dropped = try engine.scriptStreamBegin(agent, .script, null);
        engine.scriptStreamRelease(agent, dropped);
        while (engine.runEngineTasks(agent)) {}
        const seen = sink.wakeWord();
        try testing.expectEqual(@as(usize, 1), script_stream.liveStreams(agent));
        gate.open.store(true, .release);
        try testing.expect(woken(sink, seen, "the end of a parse that was let go"));
        _ = engine.runEngineTasks(agent);
        try testing.expectEqual(@as(usize, 0), script_stream.liveStreams(agent));
        crane_test_hold_script_streams(agent, null);
    }
    // The streams and the agent gave the target back.
    try testing.expectEqual(@as(u32, 1), sink.refs.load(.acquire));
}
