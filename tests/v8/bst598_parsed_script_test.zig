//! Lane bst598 (GitHub #1369): a script made from the parse that another thread made of its text (engine.ScriptSource.parsed, engine.ScriptStreamEnded).
//!
//! The contract pinned here:
//! - the script is that of the text: what it does, what it throws and where, its parse error, its muted errors; whether the parse has ended, was
//!   rejected or has not stopped, in which two the script is made from the text;
//! - its agent's thread does not parse a text whose parse has ended;
//! - the owner of a parse is told once that it has stopped, on the agent's turn, never after it let go of it, never after the agent's end; what it is told
//!   with may begin and release parses;
//! - nobody waits for the thread of a parse that has stopped: its owner is told, its script runs and its slot is another's before that thread has ended;
//! - a parse that has stopped holds no slot of the process, however long its script waits, and no copy of its text; and the copies of the process's parses
//!   stay under 16 MB together, but for a parse that Fetch waits for;
//! - V8 reads the text that was pushed, though it begins with the byte order mark that V8 passes over;
//! - a debugger hears of the script, its text and its places what it hears of one made from its text.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const instruction_count = @import("instruction_count");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const test_process = @import("test_process.zig");
const script_stream = @import("v8").protocol_script_stream;

extern fn crane_test_hold_script_streams(agent: *anyopaque, hold: ?*const runtime.task_sink.Hold) void;
extern fn crane_test_hold_script_stream_ends(agent: *anyopaque, hold: ?*const runtime.task_sink.Hold) void;

const hooks: engine.HostHooks = .{};
const url = "https://example.test/script.js";

/// An agent of its own with a Window's realm.
const Page = struct {
    agent: *engine.Agent,
    realm: runtime.Context,

    fn globalObject(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(std.heap.c_allocator, realm) catch null;
    }

    fn open() !Page {
        test_process.start();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer engine.destroyAgent(agent);
        return .{ .agent = agent, .realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://example.test",
            .create_global_object = globalObject,
        }) };
    }

    fn close(self: Page) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
    }

    /// The agent's turns until `told` has heard of `count` ends.
    fn turnUntil(self: Page, told: *const Told, count: usize) !void {
        const waiting: give_up.Deadline = .default();
        while (told.count < count) {
            if (!waiting.on("the end of a parse")) return error.TestUnexpectedResult;
            if (!engine.runEngineTasks(self.agent)) std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }

    /// `text` with its parse, which has stopped.
    fn parse(self: Page, text: []const u8) !*engine.ScriptStream {
        var told: Told = .{};
        const stream = try engine.scriptStreamBegin(self.agent, .script, told.ended());
        errdefer engine.scriptStreamRelease(self.agent, stream);
        try engine.scriptStreamPush(stream, text);
        engine.scriptStreamEnd(stream);
        try self.turnUntil(&told, 1);
        return stream;
    }

    fn run(self: Page, source: engine.ScriptSource, muted: bool, said: *Said) void {
        engine.runClassicScriptWithOptions(self.realm, source, url, .{ .muted_errors = muted }, .{ .report = Said.report, .host = said }) catch |err| switch (err) {
            error.ExceptionReported => {},
            else => said.write("not run: {t}", .{err}),
        };
    }

    fn read(self: Page, script: []const u8) ![]u8 {
        var said: Said = .{};
        return engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = script }, url, null, testing.allocator, .{ .report = Said.report, .host = &said });
    }
};

/// What was reported of a script.
const Said = struct {
    buffer: [512]u8 = undefined,
    len: usize = 0,

    fn write(self: *Said, comptime format: []const u8, args: anytype) void {
        self.len += (std.fmt.bufPrint(self.buffer[self.len..], format, args) catch return).len;
    }

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Said = @ptrCast(@alignCast(host.?));
        self.write("{s} at {s}:{d}:{d}{s}{s}; ", .{ info.message, info.filename, info.lineno, info.colno, if (info.parse_error) ", no script" else "", if (info.muted) ", muted" else "" });
    }

    fn text(self: *const Said) []const u8 {
        return self.buffer[0..self.len];
    }
};

/// Counts the ends it is told of.
const Told = struct {
    count: usize = 0,

    fn ended(self: *Told) engine.ScriptStreamEnded {
        return .{ .context = self, .steps = hear };
    }

    fn hear(context: *anyopaque) void {
        const self: *Told = @ptrCast(@alignCast(context));
        self.count += 1;
    }
};

/// Keeps the parses that an agent begins from now on back until it is opened.
const Gate = struct {
    agent: *engine.Agent,
    is_open: std.atomic.Value(bool) = .init(false),
    /// Some thread was held until it gave up: the test waited for it.
    gave_up: std.atomic.Value(bool) = .init(false),
    hold: runtime.task_sink.Hold = undefined,

    fn close(self: *Gate) void {
        self.hold = .{ .context = self, .call = wait };
        crane_test_hold_script_streams(self.agent, &self.hold);
    }

    /// Their threads instead, once each has parsed its text and told the agent's loop.
    fn closeEnds(self: *Gate) void {
        self.hold = .{ .context = self, .call = wait };
        crane_test_hold_script_stream_ends(self.agent, &self.hold);
    }

    fn open(self: *Gate) void {
        self.is_open.store(true, .release);
        crane_test_hold_script_streams(self.agent, null);
        crane_test_hold_script_stream_ends(self.agent, null);
    }

    fn wait(context: *anyopaque) void {
        const self: *Gate = @ptrCast(@alignCast(context));
        const waiting: give_up.Deadline = .default();
        while (!self.is_open.load(.acquire)) {
            if (!waiting.on("the test to let the parse run")) return self.gave_up.store(true, .release);
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }
};

/// A real script of at least `size` bytes with `end` after it: what a library is made of.
fn library(size: usize, end: []const u8) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(testing.allocator);
    var i: usize = 0;
    while (text.items.len < size) : (i += 1) {
        try text.print(testing.allocator,
            \\var v{d} = {{ a: [1, 2, {d}], b: `t${{{d}}}`, c: /x{d}+/g }}; /* é 中 😀 */
            \\function f{d}(x, y = {d}) {{ if (x > y) {{ return x - y; }} return f{d}(x + 1, y); }}
            \\
        , .{ i, i, i, i, i, i, i });
    }
    try text.appendSlice(testing.allocator, end);
    return text.toOwnedSlice(testing.allocator);
}

const ends = [_][]const u8{
    "globalThis.did = f3(9, 2);",
    "\n  throw new Error('thrown');",
    "\nfunction late() {\n  null.x;\n}\nlate();",
    "\nfunction unfinished() {",
    "\nvar a = ;\nvar b;",
    "\nlet twice = 1; let twice = 2;",
    "\n<!-- a comment of old\nglobalThis.did = 'after it';",
    "\n//# sourceURL=https://example.test/named.js\nthrow new Error('elsewhere');",
};

test "a script made from its parse is the script of its text" {
    const page = try Page.open();
    defer page.close();
    for (ends) |end| {
        errdefer std.debug.print("{s}\n", .{end});
        // The declarations of one script are the next one's: a realm's scripts share their names, but for `let`.
        const text = try library(150_000, end);
        defer testing.allocator.free(text);
        for ([_]bool{ false, true }) |muted| {
            const Way = enum { from_the_text, ended, not_stopped, without_a_stream_of_its_own };
            var said: [4]Said = @splat(.{});
            var did: [4][]u8 = undefined;
            for (std.enums.values(Way), &said, &did) |way, *one, *result| {
                const cleared = try page.read("globalThis.did = 'nothing'; did");
                testing.allocator.free(cleared);
                switch (way) {
                    .from_the_text => page.run(.{ .utf8 = text }, muted, one),
                    .ended => {
                        const stream = try page.parse(text);
                        defer engine.scriptStreamRelease(page.agent, stream);
                        page.run(.{ .parsed = .{ .utf8 = text, .stream = stream } }, muted, one);
                    },
                    .not_stopped => {
                        var gate: Gate = .{ .agent = page.agent };
                        gate.close();
                        defer gate.open();
                        var told: Told = .{};
                        const stream = try engine.scriptStreamBegin(page.agent, .script, told.ended());
                        defer engine.scriptStreamRelease(page.agent, stream);
                        try engine.scriptStreamPush(stream, text);
                        engine.scriptStreamEnd(stream);
                        page.run(.{ .parsed = .{ .utf8 = text, .stream = stream } }, muted, one);
                        try testing.expectEqual(@as(usize, 0), told.count);
                    },
                    // A parse makes one script. A second is made from the text.
                    .without_a_stream_of_its_own => {
                        const stream = try page.parse(text);
                        defer engine.scriptStreamRelease(page.agent, stream);
                        var first: Said = .{};
                        page.run(.{ .parsed = .{ .utf8 = text, .stream = stream } }, muted, &first);
                        try testing.expectEqualStrings(said[0].text(), first.text());
                        page.run(.{ .parsed = .{ .utf8 = text, .stream = stream } }, muted, one);
                    },
                }
                result.* = try page.read("String(did)");
            }
            defer for (did) |one| testing.allocator.free(one);
            for (said[1..], did[1..]) |one, result| {
                try testing.expectEqualStrings(said[0].text(), one.text());
                try testing.expectEqualStrings(did[0], result);
            }
        }
    }
}

test "the agent's thread does not parse a script whose parse has ended" {
    const page = try Page.open();
    defer page.close();
    const text = try library(1 << 20, "");
    defer testing.allocator.free(text);
    var said: Said = .{};
    const here = try instruction_count.ofThisThread(Page.run, .{ page, engine.ScriptSource{ .utf8 = text }, false, &said });
    const again = try library(1 << 20, "// another text");
    defer testing.allocator.free(again);
    const stream = try page.parse(again);
    defer engine.scriptStreamRelease(page.agent, stream);
    const finished = try instruction_count.ofThisThread(Page.run, .{ page, engine.ScriptSource{ .parsed = .{ .utf8 = again, .stream = stream } }, false, &said });
    std.debug.print("a script of 1 MB: {d} K instructions made from its text, {d} K from its parse\n", .{ here / 1000, finished / 1000 });
    try testing.expectEqualStrings("", said.text());
    // What is left is the string that V8 makes of the text, what it takes over from the other thread, and the run.
    try testing.expect(finished * 3 < here);
}

/// Begins another parse when it is told of one, and lets go of both.
const Chain = struct {
    page: Page,
    stream: ?*engine.ScriptStream = null,
    left: usize,

    fn begin(self: *Chain) !void {
        const stream = try engine.scriptStreamBegin(self.page.agent, .script, .{ .context = self, .steps = hear });
        self.stream = stream;
        engine.scriptStreamEnd(stream);
    }

    fn hear(context: *anyopaque) void {
        const self: *Chain = @ptrCast(@alignCast(context));
        self.left -= 1;
        engine.scriptStreamRelease(self.page.agent, self.stream.?);
        self.stream = null;
        if (self.left != 0) self.begin() catch {};
    }
};

test "the owner of a parse is told once that it has stopped, on the agent's turn, and not after it let go of it" {
    const page = try Page.open();
    defer page.close();
    // Not from an operation: a parse that has stopped is looked at by the next begin, and by the release.
    {
        var told: Told = .{};
        const stream = try engine.scriptStreamBegin(page.agent, .script, told.ended());
        engine.scriptStreamEnd(stream);
        const waiting: give_up.Deadline = .default();
        while (engine.scriptStreamState(stream) == .parsing) if (!waiting.on("a parse")) return error.TestUnexpectedResult;
        const next = try engine.scriptStreamBegin(page.agent, .script, null);
        engine.scriptStreamRelease(page.agent, next);
        try testing.expectEqual(@as(usize, 0), told.count);
        try testing.expect(engine.runEngineTasks(page.agent));
        try testing.expectEqual(@as(usize, 1), told.count);
        _ = engine.runEngineTasks(page.agent);
        try testing.expectEqual(@as(usize, 1), told.count);
        engine.scriptStreamRelease(page.agent, stream);
    }
    // Let go of while it runs, and once it has stopped.
    for ([_]bool{ true, false }) |runs| {
        var gate: Gate = .{ .agent = page.agent };
        if (runs) gate.close();
        var told: Told = .{};
        const stream = try engine.scriptStreamBegin(page.agent, .script, told.ended());
        engine.scriptStreamEnd(stream);
        const waiting: give_up.Deadline = .default();
        if (!runs) while (engine.scriptStreamState(stream) == .parsing) if (!waiting.on("a parse")) return error.TestUnexpectedResult;
        engine.scriptStreamRelease(page.agent, stream);
        gate.open();
        while (script_stream.liveStreams(page.agent) != 0) {
            if (!waiting.on("a parse to be let go")) return error.TestUnexpectedResult;
            _ = engine.runEngineTasks(page.agent);
        }
        try testing.expectEqual(@as(usize, 0), told.count);
    }
    // The steps begin and release.
    {
        var chain: Chain = .{ .page = page, .left = 9 };
        try chain.begin();
        const waiting: give_up.Deadline = .default();
        while (chain.left != 0) {
            if (!waiting.on("nine parses in a row")) return error.TestUnexpectedResult;
            _ = engine.runEngineTasks(page.agent);
        }
        try testing.expectEqual(@as(usize, 0), script_stream.liveStreams(page.agent));
    }
    try testing.expectEqual(@as(usize, 0), script_stream.slotsInUse());
}

test "nobody waits for the thread of a parse that has stopped" {
    const page = try Page.open();
    defer page.close();
    var gate: Gate = .{ .agent = page.agent };
    gate.closeEnds();
    var streams: [5]?*engine.ScriptStream = @splat(null);
    defer for (streams) |stream| if (stream) |one| engine.scriptStreamRelease(page.agent, one);
    // (A release does wait, since the thread has the stream until it ends.)
    defer gate.open();
    // One more than the process parses at a time, each with its thread not ended.
    for (&streams) |*stream| {
        stream.* = try page.parse("globalThis.did = (globalThis.did | 0) + 1;");
        try testing.expect(!gate.gave_up.load(.acquire));
        try testing.expectEqual(@as(usize, 0), script_stream.slotsInUse());
    }
    var said: Said = .{};
    for (streams) |stream| page.run(.{ .parsed = .{ .utf8 = "globalThis.did = (globalThis.did | 0) + 1;", .stream = stream.? } }, false, &said);
    try testing.expectEqualStrings("", said.text());
    const did = try page.read("String(did)");
    defer testing.allocator.free(did);
    try testing.expectEqualStrings("5", did);
    try testing.expect(!gate.gave_up.load(.acquire));
}

test "nobody is told after the agent's end, and what an owner still has is a shell" {
    var told: Told = .{};
    var streams: [2]*engine.ScriptStream = undefined;
    {
        const page = try Page.open();
        defer page.close();
        for (&streams, [_][]const u8{ "var a = 1;", "class C { m() {" }) |*stream, text| {
            stream.* = try engine.scriptStreamBegin(page.agent, .script, told.ended());
            try engine.scriptStreamPush(stream.*, text);
        }
        // One has its end, the other waits for more.
        engine.scriptStreamEnd(streams[0]);
    }
    try testing.expectEqual(@as(usize, 0), told.count);
    try testing.expectEqual(@as(usize, 0), script_stream.slotsInUse());
    try testing.expectEqual(@as(usize, 0), script_stream.bytesHeld());
    const other = try Page.open();
    defer other.close();
    for (streams) |stream| {
        try testing.expectEqual(engine.ScriptStreamState.rejected, engine.scriptStreamState(stream));
        engine.scriptStreamRelease(other.agent, stream);
    }
}

test "a parse that has stopped holds no slot and no copy of its text while its script waits" {
    const page = try Page.open();
    defer page.close();
    var streams: [9]*engine.ScriptStream = undefined;
    const text = try library(40_000, "globalThis.did = (globalThis.did | 0) + 1;");
    defer testing.allocator.free(text);
    const cleared = try page.read("globalThis.did = 0; ''");
    testing.allocator.free(cleared);
    // Nine wait at once, of which the process parses four at a time.
    for (&streams) |*stream| stream.* = try page.parse(text);
    try testing.expectEqual(@as(usize, 0), script_stream.slotsInUse());
    try testing.expectEqual(@as(usize, 0), script_stream.bytesHeld());
    try testing.expectEqual(@as(usize, streams.len), script_stream.liveStreams(page.agent));
    var said: Said = .{};
    for (streams) |stream| {
        page.run(.{ .parsed = .{ .utf8 = text, .stream = stream } }, false, &said);
        engine.scriptStreamRelease(page.agent, stream);
    }
    try testing.expectEqualStrings("", said.text());
    const did = try page.read("String(did)");
    defer testing.allocator.free(did);
    try testing.expectEqualStrings("9", did);
}

test "the copies of the texts being parsed stay under 16 MB in the process, but for a parse that Fetch waits for" {
    const page = try Page.open();
    defer page.close();
    const text = try testing.allocator.alloc(u8, 7 << 20);
    defer testing.allocator.free(text);
    @memset(text, ' ');
    var gate: Gate = .{ .agent = page.agent };
    gate.close();
    var told: Told = .{};
    var streams: [3]*engine.ScriptStream = undefined;
    for (&streams) |*stream| stream.* = try engine.scriptStreamBegin(page.agent, .script, told.ended());
    for (streams[0..2]) |stream| try engine.scriptStreamPush(stream, text);
    try testing.expectError(error.OutOfMemory, engine.scriptStreamPush(streams[2], text));
    // Nothing of what was refused is kept, and less than is left goes in.
    try testing.expectEqual(2 * text.len, script_stream.bytesHeld());
    try engine.scriptStreamPush(streams[2], text[0 .. 2 << 20]);
    try testing.expectError(error.OutOfMemory, engine.scriptStreamPush(streams[2], text[0..1]));
    const fetch = try engine.scriptStreamBegin(page.agent, .script, null);
    try engine.scriptStreamPush(fetch, text);
    engine.scriptStreamRelease(page.agent, fetch);
    for (streams) |stream| engine.scriptStreamEnd(stream);
    gate.open();
    try page.turnUntil(&told, streams.len);
    const waiting: give_up.Deadline = .default();
    while (script_stream.bytesHeld() != 0) {
        if (!waiting.on("the last copy to go")) return error.TestUnexpectedResult;
        _ = engine.runEngineTasks(page.agent);
    }
    for (streams) |stream| engine.scriptStreamRelease(page.agent, stream);
}

test "a text that begins with a byte order mark of its own is parsed as it is" {
    const page = try Page.open();
    defer page.close();
    // In a script the mark is white space, and one column.
    const text = "\u{feff}\u{feff}throw new Error('third column');";
    var from_text: Said = .{};
    page.run(.{ .utf8 = text }, false, &from_text);
    const stream = try page.parse(text);
    defer engine.scriptStreamRelease(page.agent, stream);
    var from_parse: Said = .{};
    page.run(.{ .parsed = .{ .utf8 = text, .stream = stream } }, false, &from_parse);
    try testing.expectEqualStrings(from_text.text(), from_parse.text());
    try testing.expect(std.mem.indexOf(u8, from_parse.text(), ":1:3; ") != null);
}

/// What a debugger hears, with the number of the script taken out.
const Debugger = struct {
    messages: std.ArrayList(u8) = .empty,
    /// The script that was told of last.
    script: [16]u8 = undefined,
    script_len: usize = 0,

    fn receive(context: ?*anyopaque, message: []const u8) void {
        const self: *Debugger = @ptrCast(@alignCast(context.?));
        const key = "\"scriptId\":\"";
        const at = (std.mem.indexOf(u8, message, key) orelse message.len - key.len) + key.len;
        const len = std.mem.indexOfScalar(u8, message[at..], '"') orelse 0;
        if (len != 0 and std.mem.startsWith(u8, message, "{\"method\":\"Debugger.script")) {
            self.script_len = @min(len, self.script.len);
            @memcpy(self.script[0..self.script_len], message[at..][0..self.script_len]);
        }
        for ([_][]const u8{ message[0..at], message[at + len ..], "\n" }) |part| self.messages.appendSlice(testing.allocator, part) catch @panic("out of memory");
    }

    fn ask(self: *Debugger, session: *engine.InspectorSession, method: []const u8, params: []const u8) !void {
        self.messages.clearRetainingCapacity();
        const command = try std.fmt.allocPrint(testing.allocator, "{{\"id\":7,\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        defer testing.allocator.free(command);
        engine.inspectorDispatch(session, command);
    }
};

test "a debugger hears of a script made from its parse what it hears of one made from its text" {
    if (engine.capabilities.inspector_protocol == .unsupported) return error.SkipZigTest;
    for ([_][]const u8{ "\nfunction last() {\n  return 'x';\n}\n//# sourceMappingURL=https://example.test/script.js.map", "\nvar a = ;" }) |end| {
        const text = try library(60_000, end);
        defer testing.allocator.free(text);
        // A page each, so that both have the same scripts before this one.
        var heard: [2]Debugger = @splat(.{});
        defer for (&heard) |*one| one.messages.deinit(testing.allocator);
        for (&heard, 0..) |*one, way| {
            const page = try Page.open();
            defer page.close();
            const session = try engine.inspectorConnect(page.agent, 1, .{ .context = one, .send = Debugger.receive });
            defer engine.inspectorDisconnect(session);
            _ = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://example.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
            try one.ask(session, "Debugger.enable", "{}");
            const line = std.mem.count(u8, text, "\n") - 2;
            const breakpoint = try std.fmt.allocPrint(testing.allocator, "{{\"lineNumber\":{d},\"url\":\"" ++ url ++ "\"}}", .{line});
            defer testing.allocator.free(breakpoint);
            try one.ask(session, "Debugger.setBreakpointByUrl", breakpoint);
            one.messages.clearRetainingCapacity();
            var said: Said = .{};
            if (way == 0) page.run(.{ .utf8 = text }, false, &said) else {
                const stream = try page.parse(text);
                defer engine.scriptStreamRelease(page.agent, stream);
                page.run(.{ .parsed = .{ .utf8 = text, .stream = stream } }, false, &said);
            }
            try testing.expect(std.mem.indexOf(u8, one.messages.items, url) != null);
            const told = try testing.allocator.dupe(u8, one.messages.items);
            defer testing.allocator.free(told);
            const source = try std.fmt.allocPrint(testing.allocator, "{{\"scriptId\":\"{s}\"}}", .{one.script[0..one.script_len]});
            defer testing.allocator.free(source);
            try one.ask(session, "Debugger.getScriptSource", source);
            const wanted = try std.fmt.allocPrint(testing.allocator, "\"scriptSource\":{f}", .{std.json.fmt(text, .{ .escape_unicode = true })});
            defer testing.allocator.free(wanted);
            try testing.expect(std.mem.indexOf(u8, one.messages.items, wanted) != null);
            try one.messages.insertSlice(testing.allocator, 0, told);
        }
        try testing.expectEqualStrings(heard[0].messages.items, heard[1].messages.items);
    }
}

test "a module made from the parse that another thread made of its text is that of the text" {
    const page: Page = try .open();
    defer page.close();
    const texts = [_][]const u8{ "export const answer = 42; export default function named() {}", "import './a.js'; import x from './b.js' with { type: 'json' }; export * from './c.js';", "export let = ;", "export { nobody };", "\u{feff}export const mark = '\u{e9}\u{4e2d}\u{1f600}';", "" };
    for (texts) |text| {
        errdefer std.debug.print("'{s}'\n", .{text});
        const stream = stream: {
            var told: Told = .{};
            const stream = try engine.scriptStreamBegin(page.agent, .module, told.ended());
            errdefer engine.scriptStreamRelease(page.agent, stream);
            try engine.scriptStreamPush(stream, text);
            engine.scriptStreamEnd(stream);
            try page.turnUntil(&told, 1);
            break :stream stream;
        };
        defer engine.scriptStreamRelease(page.agent, stream);
        const made = try engine.parseStreamedModule(page.realm, text, stream, url, null);
        const plain = try engine.parseModule(page.realm, text, .{}, url, null);
        try testing.expectEqual(std.meta.activeTag(plain), std.meta.activeTag(made));
        // Once more: the parse is taken, and the text is parsed here.
        const again = try engine.parseStreamedModule(page.realm, text, stream, url, null);
        try testing.expectEqual(std.meta.activeTag(plain), std.meta.activeTag(again));
        for ([_]engine.ParseResult{ made, plain, again }) |result| switch (result) {
            .record => |record| {
                const requests = try engine.moduleRequests(record, testing.allocator);
                defer {
                    for (requests) |request| {
                        testing.allocator.free(request.specifier);
                        if (request.type_attribute) |attribute| testing.allocator.free(attribute);
                    }
                    testing.allocator.free(requests);
                }
                try testing.expectEqual(@as(usize, if (std.mem.startsWith(u8, text, "import")) 3 else 0), requests.len);
                engine.releaseModuleRecord(record);
            },
            .parse_error => |value| value.release(),
        };
    }
}
