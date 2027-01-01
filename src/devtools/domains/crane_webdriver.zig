//! Crane's private WebDriver method (GitHub #691): `Crane._webDriverCommand`, a command of W3C WebDriver's remote end on this session's page.
//!
//! Crane's WebDriver server is a client of this one in the same process (src/webdriver/session.zig), as chromedriver, geckodriver and
//! safaridriver are clients of a browser. What a command does in a document - find an element, run a script, press keys - is the remote end's
//! (webdriver_remote), which needs the page: it runs here, on the page's thread, in whatever process that is. Local-only, as
//! `Crane._craneDumpDocument` is (crane_content.zig): another client hears that there is no such method.
//!
//! Params: `command` (remote_end.Command, by name), `id` and `id2` (the variables of its URL), `parameters` (the body of its request), `script`
//! and `implicit` (the timeouts of the session in ms; `script` null: none), and `top`: the current browsing context is the tab's top-level one
//! from this command on, as after a navigation and Switch To Window; `strict`: the session has "strict file interactability". Result: what WebDriver answers, `{"value": <data>}`, or
//! `{"error": <code>, "message": <text>}`.
//!
//! One remote end for each session on a page, from its first command to the session's end.

const std = @import("std");
const json = std.json;
const remote_end = @import("webdriver_remote").remote_end;
const PageSession = @import("../page_session.zig").PageSession;
const SessionLink = @import("../outbound.zig").SessionLink;
const json_rpc = @import("../json_rpc.zig");

pub const method = "Crane._webDriverCommand";

/// The tab goes to an address of which no page comes: said by itself, to the WebDriver server alone, before the empty page that is shown in its place.
pub const NoPage = struct {
    pub const method = "Crane._craneNoPage";
    pub const Params = struct { errorText: []const u8 };
};

pub const State = struct {
    remote: ?*remote_end.RemoteEnd = null,
};

pub const Params = struct {
    command: remote_end.Command,
    id: []const u8 = "",
    id2: []const u8 = "",
    parameters: json.Value = .null,
    script: ?u64 = null,
    implicit: u64 = 0,
    top: bool = false,
    strict: bool = false,

    /// `said` as this; null where it is not. (No client but Crane's own says it, and its timeouts are
    /// of 53 bits, not of the protocol's 32: src/devtools/params.zig.)
    fn read(said: json.Value) ?Params {
        const its = if (said == .object) said.object else return null;
        const top = its.get("top") orelse json.Value{ .bool = false };
        const strict = its.get("strict") orelse json.Value{ .bool = false };
        return .{
            .command = std.meta.stringToEnum(remote_end.Command, textOf(its, "command") orelse return null) orelse return null,
            .id = textOf(its, "id") orelse return null,
            .id2 = textOf(its, "id2") orelse return null,
            .parameters = its.get("parameters") orelse .null,
            .script = if (its.get("script")) |script| if (script == .null) null else timeOf(script) orelse return null else null,
            .implicit = if (its.get("implicit")) |implicit| timeOf(implicit) orelse return null else 0,
            .top = if (top == .bool) top.bool else return null,
            .strict = if (strict == .bool) strict.bool else return null,
        };
    }

    fn textOf(object: json.ObjectMap, name: []const u8) ?[]const u8 {
        const value = object.get(name) orelse return "";
        return if (value == .string) value.string else null;
    }

    fn timeOf(value: json.Value) ?u64 {
        return if (value == .integer) std.math.cast(u64, value.integer) else null;
    }
};

/// Run the command `id` with `params`: it is answered here or later, once.
pub fn command(session: *PageSession, id: i64, said: json.Value) !void {
    const its = Params.read(said) orelse return session.fail("Invalid parameters");
    const browser = session.browser orelse return session.fail("Not attached to an active page");
    const state = &session.states.Crane.webdriver;
    const remote = state.remote orelse made: {
        const made: *remote_end.RemoteEnd = try .create(session.allocator, browser);
        made.setCurrentTopLevel(session.tab);
        state.remote = made;
        break :made made;
    };
    if (its.top) remote.setCurrentTopLevel(session.tab);
    const answer = try session.allocator.create(Answer);
    answer.* = .{ .allocator = session.allocator, .link = session.link.retain(), .id = id };
    remote.run(.{
        .command = its.command,
        .id = its.id,
        .id2 = its.id2,
        .parameters = its.parameters,
        .timeouts = .{ .script = its.script, .implicit = its.implicit },
        .strict_file_interactability = its.strict,
    }, .{ .context = answer, .done = Answer.done });
}

/// The session ends: what waits is answered, and hears nothing more.
pub fn sessionEnded(session: *PageSession) void {
    const state = &session.states.Crane.webdriver;
    const remote = state.remote orelse return;
    state.remote = null;
    remote.destroy();
}

/// Who waits for one command.
const Answer = struct {
    allocator: std.mem.Allocator,
    link: *SessionLink,
    id: i64,

    fn done(context: *anyopaque, result: remote_end.Answer) void {
        const self: *Answer = @ptrCast(@alignCast(context));
        defer {
            self.link.release();
            self.allocator.destroy(self);
        }
        // (Without the memory for it the client's own limit ends its wait.)
        const reply = self.encoded(result) catch return;
        self.link.send(reply);
    }

    fn encoded(self: *const Answer, result: remote_end.Answer) std.mem.Allocator.Error![]u8 {
        if (result == .success) return json_rpc.encodeRawResultOf(self.link.allocator, self.id, &.{ "{\"value\":", result.success, "}" }, self.link.sessionId());
        var text: std.Io.Writer.Allocating = .init(self.allocator);
        defer text.deinit();
        write(&text.writer, result) catch return error.OutOfMemory;
        return json_rpc.encodeRawResult(self.link.allocator, self.id, text.written(), self.link.sessionId());
    }
};

fn write(out: *std.Io.Writer, result: remote_end.Answer) std.Io.Writer.Error!void {
    switch (result) {
        .success => |data| try out.print("{{\"value\":{s}}}", .{data}),
        .failure => |failure| try out.print("{{\"error\":{f},\"message\":{f}}}", .{ json.fmt(@tagName(failure.code), .{}), json.fmt(failure.message, .{}) }),
    }
}

/// What the client reads out of an answer's `text`.
pub const Read = union(enum) {
    /// The data, as JSON text. BORROWED from the answer's.
    value: []const u8,
    failure: remote_end.Failure,
    /// It is no answer of this command: the protocol's own error, say.
    neither,

    /// The strings of a failure stand in `arena`.
    pub fn of(arena: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Read {
        const begin = "\"result\":{\"value\":";
        const at = std.mem.indexOf(u8, text[0..@min(text.len, 64)], begin);
        if (at) |found| {
            const tail = std.mem.lastIndexOf(u8, text, "},\"sessionId\":\"") orelse text.len - 2;
            return .{ .value = text[found + begin.len .. tail] };
        }
        const Failed = struct { result: struct { @"error": remote_end.ErrorCode, message: []const u8 } };
        const failed = json.parseFromSliceLeaky(Failed, arena, text, .{ .ignore_unknown_fields = true }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .neither;
        return .{ .failure = .{ .code = failed.result.@"error", .message = failed.result.message } };
    }
};

test "an answer is read as it was written" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ "null", "{\"a\":[1,\"},\\\"sessionId\\\":\\\"\"]}", "\"text\"" }) |data| for ([_][]const u8{ "", "5B1C" }) |session| {
        var out: std.Io.Writer.Allocating = .init(arena);
        try write(&out.writer, .{ .success = data });
        try std.testing.expectEqualStrings(data, (try Read.of(arena, try json_rpc.encodeRawResult(arena, 12345, out.written(), session))).value);
    };
    var out: std.Io.Writer.Allocating = .init(arena);
    try write(&out.writer, .{ .failure = .{ .code = .no_such_element, .message = "there is \"none\"" } });
    const read = (try Read.of(arena, try json_rpc.encodeRawResult(arena, 7, out.written(), "5B1C"))).failure;
    try std.testing.expectEqual(.no_such_element, read.code);
    try std.testing.expectEqualStrings("there is \"none\"", read.message);
    try std.testing.expectEqual(.neither, try Read.of(arena, try json_rpc.encodeError(arena, 7, -32000, "no", null, "5B1C")));
}
