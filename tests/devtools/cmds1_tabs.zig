//! What the tests of the commands that Playwright and Puppeteer send share
//! (cmds1_*_test.zig; GitHub #718, #1001): sessions on tabs over
//! page_events.zig's site and fixture, each asked for what its page says.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Check = @import("cdpr_replay.zig").Check;

/// A session on one tab, or the connection's own (`browser`).
pub const Tab = struct {
    fx: *events.Fixture,
    target: []const u8 = "",
    session: []const u8 = "",

    /// The fixture's own tab, on its session.
    pub fn first(fx: *events.Fixture) Tab {
        return .{ .fx = fx, .target = fx.target, .session = fx.session };
    }

    /// The connection's own session, which is on no tab.
    pub fn browser(fx: *events.Fixture) Tab {
        return .{ .fx = fx };
    }

    fn arena(self: Tab) std.mem.Allocator {
        return self.fx.arena_state.allocator();
    }

    pub fn format(self: Tab, comptime text: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.arena(), text, args);
    }

    /// Another session on the same tab.
    pub fn another(self: Tab) !Tab {
        const attached = try browser(self.fx).ok("Target.attachToTarget", .{ .targetId = self.target, .flatten = true });
        return .{ .fx = self.fx, .target = self.target, .session = cdp.stringAt(attached, "sessionId").? };
    }

    /// A tab that the fixture's own Browser opens beside its first, at `path`:
    /// the two have one agent. (Each has its own where each page has a process.)
    pub fn beside(self: Tab, path: []const u8) !Tab {
        if (self.fx.inProcesses()) return self.opened(path, null);
        const id = try self.fx.host.createTab(.{});
        const loaded = try self.fx.host.navigate(testing.allocator, id, try self.format("{s}{s}", .{ self.fx.origin, path }), .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) });
        testing.allocator.free(loaded);
        return self.of(id);
    }

    /// A session on the tab of the fixture's Browser whose id is `id`.
    fn of(self: Tab, id: u64) !Tab {
        const wanted = try self.format("{X:0>16}", .{id});
        const listed = try browser(self.fx).ok("Target.getTargets", .{});
        for (cdp.at(listed, "targetInfos").?.array.items) |info| {
            const target = cdp.stringAt(info, "targetId").?;
            if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "page") or !std.mem.endsWith(u8, target, wanted)) continue;
            return (Tab{ .fx = self.fx, .target = target }).another();
        }
        return error.NoSuchTab;
    }

    /// A tab that `Target.createTarget` opens at `path`, in `context` where one is
    /// given.
    pub fn opened(self: Tab, path: []const u8, context: ?[]const u8) !Tab {
        const made = try browser(self.fx).ok("Target.createTarget", .{ .url = "about:blank", .browserContextId = context });
        const tab = try (Tab{ .fx = self.fx, .target = cdp.stringAt(made, "targetId").? }).another();
        try tab.go(path);
        return tab;
    }

    /// The page that the page's own script has just opened, by its address.
    pub fn popup(self: Tab, path: []const u8) !Tab {
        const url = try self.format("{s}{s}", .{ self.fx.origin, path });
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            const listed = try browser(self.fx).ok("Target.getTargets", .{});
            for (cdp.at(listed, "targetInfos").?.array.items) |info| {
                if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "page") or !std.mem.eql(u8, cdp.stringAt(info, "url").?, url)) continue;
                const target = cdp.stringAt(info, "targetId").?;
                if (std.mem.eql(u8, target, self.target)) continue;
                return (Tab{ .fx = self.fx, .target = target }).another();
            }
        }
        return error.NoPopup;
    }

    /// Send `method` and go on; its id, for `answerAt`.
    pub fn tell(self: Tab, method: []const u8, params: anytype) !i64 {
        // An empty literal is a tuple, whose JSON is an array.
        const none = comptime @typeInfo(@TypeOf(params)).@"struct".field_names.len == 0;
        const text = if (none) "{}" else try self.format("{f}", .{std.json.fmt(params, .{ .emit_null_optional_fields = false })});
        return self.fx.rec.send(method, text, self.session);
    }

    /// Where in the log the answer to the command `id` is, for as long as a test waits.
    pub fn answerAt(self: Tab, id: i64) !usize {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("an answer")) {
            if (self.fx.rec.responseIndex(id)) |index| return index;
            try self.listen();
        }
        return error.NeverAnswered;
    }

    /// The whole answer of `method`, an error among them.
    pub fn ask(self: Tab, method: []const u8, params: anytype) !std.json.Value {
        return self.fx.rec.at(try self.fx.rec.awaitResponse(try self.tell(method, params)));
    }

    /// `method`'s result; an error fails the test, printed.
    pub fn ok(self: Tab, method: []const u8, params: anytype) !std.json.Value {
        const answer = try self.ask(method, params);
        return cdp.at(answer, "result") orelse {
            std.debug.print("{s}: {f}\n", .{ method, std.json.fmt(answer, .{}) });
            return error.CommandFailed;
        };
    }

    /// `method` is refused with `code` and `words`.
    pub fn refused(self: Tab, method: []const u8, params: anytype, code: i64, words: []const u8) !void {
        const answer = try self.ask(method, params);
        const said = cdp.stringAt(answer, "error.message") orelse {
            std.debug.print("{s} was not refused: {f}\n", .{ method, std.json.fmt(answer, .{}) });
            return error.NotRefused;
        };
        try testing.expectEqualStrings(words, said);
        try testing.expectEqual(code, cdp.at(answer, "error.code").?.integer);
    }

    /// The first event `method` on this session at or after `from` that passes `checks`, for
    /// as long as a test waits.
    pub fn hears(self: Tab, method: []const u8, from: usize, checks: []const Check) !usize {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(method)) {
            if (self.fx.rec.eventIndex(method, self.session, from, checks)) |index| return index;
            try self.listen();
        }
        return error.NeverTold;
    }

    /// Read all that the client has been told until now: an answer that needs no page
    /// comes after it.
    fn listen(self: Tab) !void {
        _ = try browser(self.fx).ok("Browser.getVersion", .{});
        std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
    }

    pub fn detach(self: Tab) !void {
        _ = try browser(self.fx).ok("Target.detachFromTarget", .{ .sessionId = self.session });
    }

    /// Navigate to `to`, a path of the site or a URL, until it has loaded.
    pub fn go(self: Tab, to: []const u8) !void {
        _ = try self.ok("Page.enable", .{});
        return self.goOn(to);
    }

    /// `go`, for a session whose Page domain is enabled: a tab that has crashed
    /// answers nothing before it is navigated.
    pub fn goOn(self: Tab, to: []const u8) !void {
        const url = if (to[0] == '/') try self.format("{s}{s}", .{ self.fx.origin, to }) else to;
        const from = self.fx.rec.log.items.len;
        const answer = try self.ok("Page.navigate", .{ .url = url });
        // Its own load, and not that of the page that it leaves: a new tab's about:blank may load behind all of this (GitHub #2400).
        const shown = if (cdp.stringAt(answer, "loaderId")) |loader| try self.fx.rec.awaitEvent("Page.frameNavigated", self.session, from, &.{.{ .path = "params.frame.loaderId", .equals = loader }}) else from;
        _ = try self.fx.rec.awaitEvent("Page.loadEventFired", self.session, shown, &.{});
    }

    /// The page takes all the memory that it may (page_events.zig `memory_limit`), and
    /// its renderer is gone.
    pub fn crash(self: Tab) !void {
        const from = self.fx.rec.log.items.len;
        _ = try self.ok("Inspector.enable", .{});
        _ = try self.fx.rec.send("Runtime.evaluate", "{\"expression\":\"const keep = []; for (;;) keep.push(new Array(8192).fill(0));\"}", self.session);
        _ = try self.fx.rec.awaitEvent("Inspector.targetCrashed", self.session, from, &.{});
    }

    /// What `expression` comes to in the page, as a string, a promise awaited. The
    /// client has pressed: a page may open a window.
    pub fn says(self: Tab, expression: []const u8) ![]const u8 {
        return self.saysIn(null, expression);
    }

    /// `says`, in the execution context `context`.
    pub fn saysIn(self: Tab, context: ?i64, expression: []const u8) ![]const u8 {
        const answer = try self.ok("Runtime.evaluate", .{
            .expression = try self.format("(async () => String(await ({s})))()", .{expression}),
            .contextId = context,
            .awaitPromise = true,
            .returnByValue = true,
            .userGesture = true,
        });
        if (cdp.at(answer, "exceptionDetails")) |details| {
            std.debug.print("{s}: {f}\n", .{ expression, std.json.fmt(details, .{}) });
            return error.ScriptThrew;
        }
        return cdp.stringAt(answer, "result.value") orelse error.NoValue;
    }

    /// Run `script` in the page, for what it leaves there.
    pub fn run(self: Tab, script: []const u8) !void {
        return self.runIn(null, script);
    }

    /// `run`, in the execution context `context`.
    pub fn runIn(self: Tab, context: ?i64, script: []const u8) !void {
        const answer = try self.ok("Runtime.evaluate", .{ .expression = script, .contextId = context, .silent = true });
        if (cdp.at(answer, "exceptionDetails")) |details| {
            std.debug.print("{s}: {f}\n", .{ script, std.json.fmt(details, .{}) });
            return error.ScriptThrew;
        }
    }

    /// Ask for what `expression` comes to, and go on: `end` waits for it.
    pub fn begin(self: Tab, expression: []const u8) !i64 {
        const text = try self.format("{f}", .{std.json.fmt(.{ .expression = expression, .awaitPromise = true, .returnByValue = true }, .{})});
        return self.fx.rec.send("Runtime.evaluate", text, self.session);
    }

    pub fn end(self: Tab, id: i64) ![]const u8 {
        const answer = self.fx.rec.at(try self.fx.rec.awaitResponse(id));
        return cdp.stringAt(answer, "result.result.value") orelse {
            std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
            return error.NoValue;
        };
    }

    /// The page says `expected` to `expression`.
    pub fn expect(self: Tab, expected: []const u8, expression: []const u8) !void {
        testing.expectEqualStrings(expected, try self.says(expression)) catch |err| {
            std.debug.print("to {s}\n", .{expression});
            return err;
        };
    }
};

/// A client on a connection of its own, with a session on one target. It reads only what a test has it wait for.
pub const Client = struct {
    socket: *cdp.Client,
    session: []const u8,
    arena: std.mem.Allocator,

    pub fn start(fx: *events.Fixture, target: []const u8) !Client {
        const arena = fx.arena_state.allocator();
        return over(arena, try cdp.Client.openWebSocket(fx.gpa.allocator(), fx.server.port, try std.fmt.allocPrint(arena, "/devtools/browser/{s}", .{fx.server.browser_id.slice()}), null), target);
    }

    /// The client over `socket`, which it closes if it cannot start.
    pub fn over(arena: std.mem.Allocator, socket: *cdp.Client, target: []const u8) !Client {
        errdefer socket.close();
        var self: Client = .{ .socket = socket, .session = "", .arena = arena };
        self.session = try self.attach(target);
        return self;
    }

    /// A session on `target` beside its own.
    pub fn attach(self: *Client, target: []const u8) ![]const u8 {
        return self.getOf("", "Target.attachToTarget", try std.fmt.allocPrint(self.arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "result.sessionId");
    }

    /// The member at `path` of `method`'s answer, as text.
    pub fn get(self: *Client, method: []const u8, params: []const u8, path: []const u8) ![]const u8 {
        return self.getOf(self.session, method, params, path);
    }

    /// `get` on the session `session`, or on the connection's own.
    pub fn getOf(self: *Client, session: []const u8, method: []const u8, params: []const u8, path: []const u8) ![]const u8 {
        const answer = try self.socket.call(method, params, session);
        defer answer.deinit();
        const value = cdp.at(answer.value, path) orelse {
            std.debug.print("{s} {s}: {f}\n", .{ method, params, std.json.fmt(answer.value, .{}) });
            return error.NoSuchAnswer;
        };
        return if (value == .string) self.arena.dupe(u8, value.string) else std.json.Stringify.valueAlloc(self.arena, value, .{});
    }

    pub fn node(self: *Client, root: []const u8, selector: []const u8) ![]const u8 {
        return self.get("DOM.querySelector", try std.fmt.allocPrint(self.arena, "{{\"nodeId\":{s},\"selector\":\"{s}\"}}", .{ root, selector }), "result.nodeId");
    }

    /// Its session goes, and its connection stays.
    pub fn detach(self: *Client) !void {
        _ = try self.getOf("", "Target.detachFromTarget", try std.fmt.allocPrint(self.arena, "{{\"sessionId\":\"{s}\"}}", .{self.session}), "result");
    }

    /// Send a command and go on.
    pub fn tell(self: *Client, method: []const u8, params: []const u8) !void {
        const id = self.socket.next_id;
        self.socket.next_id += 1;
        try self.socket.sendText(try std.fmt.allocPrint(self.arena, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s},\"sessionId\":\"{s}\"}}", .{ id, method, params, self.session }));
    }
};
