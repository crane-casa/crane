//! Crane's own domain of the DevTools protocol (docs/devtools.md; GitHub #691, #2610): `Crane.webDriverCommand`, a command of W3C WebDriver's remote end on
//! this session's page, and what such a session hears after `Crane.enable`.
//!
//! Crane's WebDriver server is a client of this one (src/webdriver/session.zig), as chromedriver, geckodriver and safaridriver are clients of a browser.
//! What a command does in a document - find an element, run a script, press keys - is the remote end's (webdriver_remote), which needs the page: it runs
//! here, on the page's thread, in whatever process that is. geckodriver and safaridriver have it so too: Firefox and Safari do WebDriver's commands
//! themselves and take them by a protocol of their own. chromedriver has Chrome's methods and scripts in the page, which the page can be in the way of.
//!
//! Every client has the domain, over a port as over a pipe (the ruling driver-1): a client runs scripts and presses keys as it is.
//!
//! Params: `command` (remote_end.Command, by name), `id` and `id2` (the variables of its URL), `parameters` (the body of its request), `script`
//! and `implicit` (the timeouts of the session in ms; `script` null: none), and `top`: the current browsing context is the tab's top-level one
//! from this command on, as after a navigation and Switch To Window; `strict`: the session has "strict file interactability". Result: what WebDriver answers, `{"value": <data>}`, or
//! `{"error": <code>, "message": <text>}`.
//!
//! `Crane.bidiCommand` is the same for a command of WebDriver BiDi, `method` with its `params`, and the client hears the events that it subscribed to
//! as `Crane.bidiEvent` while the domain is enabled (GitHub #2040). BiDi's own way to a browser, a WebSocket, is #297.
//!
//! One remote end for each session on a page, from its first command to the session's end.

const std = @import("std");
const json = std.json;
const remote_end = @import("webdriver_remote").remote_end;
const wire = @import("webdriver_remote").wire;
const PageSession = @import("../page_session.zig").PageSession;
const SessionLink = @import("../outbound.zig").SessionLink;
const json_rpc = @import("../json_rpc.zig");
const dispatch_mod = @import("../dispatch.zig");

pub const method = wire.method;
pub const bidi_method = wire.bidi_method;
pub const enable = wire.enable;
pub const disable = wire.disable;

/// The tab goes to an address of which no page comes, by whatever way it went: said before the empty page that is shown in its place.
pub const NavigationFailed = struct {
    pub const method = wire.Event.navigation_failed;
    pub const Params = struct { errorText: []const u8 };
};

/// The page's thread stands in the dialog of another page, `targetId`, and the page answers nothing until that is closed, which is said without one
/// (Server.tellHeld).
pub const HeldByDialog = struct {
    pub const method = wire.Event.held_by_dialog;
    pub const Params = struct { targetId: ?[]const u8 = null };
};

pub const State = struct {
    /// The client hears the domain's events.
    is_enabled: bool = false,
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

    /// `said` as this; null where it is not. (Its timeouts are of 53 bits, not of the protocol's 32: src/devtools/params.zig.)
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

/// Whether `said` is `Crane.enable` or `Crane.disable`, and which; null for another method.
pub fn enables(said: []const u8) ?bool {
    return if (std.mem.eql(u8, said, enable)) true else if (std.mem.eql(u8, said, disable)) false else null;
}

/// The methods that every client has. False: it is none of them.
pub fn dispatch(session: *PageSession, said: *const json_rpc.Command) bool {
    if (enables(said.method)) |is_on| {
        session.states.Crane.webdriver.is_enabled = is_on;
        session.link.send(json_rpc.encodeRawResult(session.link.allocator, said.id, "{}", session.link.sessionId()) catch return true);
        return true;
    }
    const is_bidi = std.mem.eql(u8, said.method, bidi_method);
    if (!is_bidi and !std.mem.eql(u8, said.method, method)) return false;
    (if (is_bidi) bidiCommand(session, said.id, said.params) else command(session, said.id, said.params)) catch |err| {
        const text = if (err == error.Protocol and session.failure.len != 0) session.failure.message() else @errorName(err);
        dispatch_mod.sendError(session.link, said.id, if (err == error.Protocol) session.failure.code else @backingInt(json_rpc.Code.server_error), text, null);
        session.failure.len = 0;
    };
    return true;
}

/// Run the command `id` with `params`: it is answered here or later, once.
fn command(session: *PageSession, id: i64, said: json.Value) !void {
    const its = Params.read(said) orelse return session.fail("Invalid parameters");
    const remote = try remoteOf(session);
    if (its.top) remote.setCurrentTopLevel(session.tab);
    const answer = try Answer.create(session, id);
    remote.run(.{
        .command = its.command,
        .id = its.id,
        .id2 = its.id2,
        .parameters = its.parameters,
        .timeouts = .{ .script = its.script, .implicit = its.implicit },
        .strict_file_interactability = its.strict,
    }, .{ .context = answer, .done = Answer.done });
}

/// Run the BiDi command `id` with `params`: it is answered here or later, once.
fn bidiCommand(session: *PageSession, id: i64, said: json.Value) !void {
    const its = if (said == .object) said.object else return session.fail("Invalid parameters");
    const name = its.get("method") orelse return session.fail("Invalid parameters");
    if (name != .string) return session.fail("Invalid parameters");
    const remote = try remoteOf(session);
    const answer = try Answer.create(session, id);
    remote.runBidi(name.string, its.get("params") orelse .null, .{ .context = answer, .done = Answer.done });
}

/// The session's remote end on its page, from its first command on.
fn remoteOf(session: *PageSession) !*remote_end.RemoteEnd {
    const state = &session.states.Crane.webdriver;
    if (state.remote) |remote| return remote;
    const remote: *remote_end.RemoteEnd = try .create(session.allocator, session.browser orelse return session.fail("Not attached to an active page"));
    remote.setCurrentTopLevel(session.tab);
    remote.setEventSink(.{ .context = session, .emit = tellBidi });
    state.remote = remote;
    return remote;
}

/// An event of BiDi's for the client, on the page's thread.
fn tellBidi(context: *anyopaque, name: []const u8, params: []const u8) void {
    const session: *PageSession = @ptrCast(@alignCast(context));
    if (!session.states.Crane.webdriver.is_enabled) return;
    const text = std.fmt.allocPrint(session.allocator, "{{\"method\":{f},\"params\":{s}}}", .{ json.fmt(name, .{}), params }) catch return;
    defer session.allocator.free(text);
    session.link.send(json_rpc.encodeRawEvent(session.link.allocator, wire.Event.bidi, text, session.link.sessionId()) catch return);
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

    fn create(session: *PageSession, id: i64) std.mem.Allocator.Error!*Answer {
        const self = try session.allocator.create(Answer);
        self.* = .{ .allocator = session.allocator, .link = session.link.retain(), .id = id };
        return self;
    }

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

/// What the client reads out of an answer.
pub const Read = wire.Read;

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
