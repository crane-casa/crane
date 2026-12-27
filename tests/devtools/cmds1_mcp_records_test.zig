//! What a tool of the MCP server has of the server's records of a page is its own while it asks the page something (GitHub #1851): the page
//! goes on meanwhile, and what it says takes the place of what was kept of it.
//!
//! A page says things when it likes. `Between` says them for it, at one point of a tool's work, so that each run has the same order.

const std = @import("std");
const testing = std.testing;
const devtools = @import("devtools");
const mcp = devtools.mcp;
const Harness = @import("mcp1_harness.zig").Harness;
const Site = @import("evt657_mcp_site.zig").Site;

const Between = struct {
    h: *Harness,
    session: *mcp.session.Session,
    page: *mcp.session.Page,
    /// The session's own ear.
    own: mcp.client.EventSink,
    /// Whether the moment has come, as a command begins or, of the name `method`, an event has been heard. It is asked while a tool has the page.
    now: *const fn (self: *const Between, method: ?[]const u8) bool,
    says: *const fn (self: *Between) anyerror!void,
    said: bool = false,

    /// It stays where it is until `stop`.
    fn start(self: *Between, h: *Harness, now: @FieldType(Between, "now"), says: @FieldType(Between, "says")) void {
        const session = h.hold();
        defer h.letGo();
        self.* = .{ .h = h, .session = session, .page = session.pages.items[0], .own = session.client.sink.?, .now = now, .says = says };
        session.client.sink = .{ .context = self, .on_event = heard, .fate = fate };
    }

    fn stop(self: *Between) !void {
        _ = self.h.hold();
        self.session.client.sink = self.own;
        self.h.letGo();
        try testing.expect(self.said);
    }

    fn look(self: *Between, method: ?[]const u8) void {
        if (self.said or self.page.held == 0 or !self.now(self, method)) return;
        self.said = true;
        self.says(self) catch |err| std.debug.panic("{t}", .{err});
    }

    fn heard(context: *anyopaque, method: []const u8, params: std.json.Value, session_id: []const u8) void {
        const self: *Between = @ptrCast(@alignCast(context));
        self.own.on_event(self.own.context, method, params, session_id);
        self.look(method);
    }

    fn fate(context: *anyopaque, session_id: []const u8) mcp.client.Fate {
        const self: *Between = @ptrCast(@alignCast(context));
        self.look(null);
        return self.own.fate.?(self.own.context, session_id);
    }

    /// The browser says it, of the page or, with `of_page` false, on its own session.
    fn event(self: *Between, of_page: bool, method: []const u8, comptime params: []const u8, args: anytype) !void {
        const a = self.h.arena.allocator();
        const value = try std.json.parseFromSliceLeaky(std.json.Value, a, try std.fmt.allocPrint(a, params, args), .{});
        self.own.on_event(self.own.context, method, value, if (of_page) self.page.session_id else "");
    }

    fn commandBegins(_: *const Between, method: ?[]const u8) bool {
        return method == null;
    }

    /// As many messages and requests as the page has kept, so that none of those is.
    fn floods(self: *Between) !void {
        self.page.console.max_per_navigation = 2;
        self.page.network.requests.max_per_navigation = 2;
        for (0..2) |i| {
            try self.event(true, "Runtime.consoleAPICalled", "{{\"type\":\"log\",\"args\":[{{\"type\":\"string\",\"value\":\"later {d}\"}}],\"executionContextId\":{d}}}", .{ i, self.page.main_context_id.? });
            try self.event(true, "Network.requestWillBeSent", "{{\"requestId\":\"later.{d}\",\"loaderId\":\"later\",\"type\":\"Fetch\",\"frameId\":\"later\",\"request\":{{\"url\":\"http://a.test/later\",\"method\":\"GET\",\"headers\":{{}}}}}}", .{i});
        }
    }

    fn universeEnds(self: *Between) !void {
        try self.event(false, "Target.detachedFromTarget", "{{\"sessionId\":{f}}}", .{std.json.fmt(self.page.debugger_session_id.?, .{})});
    }

    fn documentGoes(self: *Between) !void {
        try self.event(true, "Runtime.executionContextsCleared", "{{}}", .{});
    }
};

/// tools/call's whole result, as JSON text.
fn result(h: *Harness, name: []const u8, arguments: []const u8) ![]const u8 {
    const a = h.arena.allocator();
    const answer = try h.send("tools/call", try std.fmt.allocPrint(a, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ name, arguments }));
    return std.json.Stringify.valueAlloc(a, answer.object.get("result") orelse return error.NoResult, .{});
}

fn expectPart(text: []const u8, part: []const u8) !void {
    errdefer std.debug.print("{s}\nhas no\n{s}\n", .{ text, part });
    try testing.expect(std.mem.indexOf(u8, text, part) != null);
}

/// A script of the page's at `url`, of one line, with a map of its own that says it was src/nonames.ts.
const mapped_script = "function calcTax(x){const y=x*2;return y}window.minNoNames=calcTax;";
const map =
    \\{"version":3,"sources":["src/nonames.ts"],"sourcesContent":["export function calcTax(subtotal: number) {\n  const tax = subtotal * 2;\n  return tax;\n}\n"],"names":[],"mappings":"AAAA,oBACE,MAAM,CAAG,CAAG,CAAQ,GACpB,OAAO,CAAG"}
;

fn addMappedScript(h: *Harness) !void {
    var encoded: [std.base64.standard.Encoder.calcSize(map.len)]u8 = undefined;
    try h.evaluateBetweenCalls(try std.fmt.allocPrint(h.arena.allocator(), "{s}\n//# sourceURL=http://a.test/nonames.js\n//# sourceMappingURL=data:application/json;base64,{s}", .{ mapped_script, std.base64.standard.Encoder.encode(&encoded, map) }));
}

const mapped_logpoint = "{\"pageId\":1,\"logpoints\":[\"src/nonames.ts:3 'tax', tax, subtotal\"]}";
const mapped_answer = "1 logpoint(s) set on the page:\n- http://a.test/src/nonames.ts:3:3 logging `'tax', tax, subtotal` [bound via source map at http://a.test/nonames.js:1:33]\n";

test "get_console_message has its message while the page is asked what it logged" {
    var h: Harness = .{ .options = .{ .experimental_structured_content = true } };
    try h.start();
    defer h.stop();
    // The page is set up with the first tool.
    _ = try h.tool("list_console_messages", "{\"pageId\":1}");
    try h.evaluateBetweenCalls("console.log('first', {a: 1})");
    const before = try result(&h, "get_console_message", "{\"pageId\":1,\"msgid\":1}");
    try expectPart(before, "Arg #1: {\\\"a\\\":1}");
    var between: Between = undefined;
    between.start(&h, Between.commandBegins, Between.floods);
    const after = try result(&h, "get_console_message", "{\"pageId\":1,\"msgid\":1}");
    try between.stop();
    try testing.expectEqualStrings(before, after);
}

test "list_console_messages has its messages while the page is asked for their errors' causes" {
    var h: Harness = .{ .options = .{ .experimental_structured_content = true } };
    try h.start();
    defer h.stop();
    _ = try h.tool("list_console_messages", "{\"pageId\":1}");
    try h.evaluateBetweenCalls("reportError(new Error('one', {cause: new TypeError('why')})); reportError(new Error('two'))");
    const arguments = "{\"pageId\":1,\"includeStackTraces\":true}";
    const before = try result(&h, "list_console_messages", arguments);
    try expectPart(before, "Caused by: TypeError: why");
    try expectPart(before, "msgid=2 [error] Uncaught Error: two");
    var between: Between = undefined;
    between.start(&h, Between.commandBegins, Between.floods);
    const after = try result(&h, "list_console_messages", arguments);
    try between.stop();
    try testing.expectEqualStrings(before, after);
}

test "get_network_request has its request while the browser is asked for the body, and says when nobody knows any more whether it is whole" {
    var h: Harness = .{ .options = .{ .experimental_structured_content = true } };
    try h.start();
    defer h.stop();
    const site = try Site.start(h.gpa.allocator());
    defer site.stop();
    const a = h.arena.allocator();
    _ = try h.tool("navigate_page", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"url\":\"http://127.0.0.1:{d}/other\"}}", .{site.port()}));
    const before = try result(&h, "get_network_request", "{\"pageId\":1,\"reqid\":1}");
    try expectPart(before, "### Response Body\\n<!doctype html><title>other</title>");
    {
        var between: Between = undefined;
        between.start(&h, Between.commandBegins, Between.floods);
        const after = try result(&h, "get_network_request", "{\"pageId\":1,\"reqid\":1}");
        try between.stop();
        try testing.expectEqualStrings(before, after);
    }
    // The body of this one has begun, and does not end. The page speaks, so that the tool hears something while it waits.
    _ = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"async () => { setInterval(() => console.debug('tick'), 1); await fetch('/stream'); }\"}");
    const listed = (try h.tool("list_network_requests", "{\"pageId\":1,\"resourceTypes\":[\"fetch\"]}")).text;
    const ends = std.mem.indexOf(u8, listed, "/stream [200]") orelse return error.NoStream;
    const at = std.mem.lastIndexOf(u8, listed[0..ends], "reqid=").? + "reqid=".len;
    const id = listed[at..std.mem.indexOfScalarPos(u8, listed, at, ' ').?];
    var between: Between = undefined;
    between.start(&h, struct {
        fn heard(_: *const Between, method: ?[]const u8) bool {
            return method != null;
        }
    }.heard, Between.floods);
    const streamed = try h.tool("get_network_request", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"reqid\":{s}}}", .{id}));
    try between.stop();
    try expectPart(streamed.text, "/stream\nStatus: 200\n");
    try testing.expect(std.mem.endsWith(u8, streamed.text, "### Response Body\n<not available anymore>"));
}

test "set_logpoints goes on when a script goes, or the session it asks on, while the script's text is fetched" {
    for ([_]@FieldType(Between, "says"){ Between.documentGoes, Between.universeEnds }) |says| {
        var h: Harness = .{};
        try h.start();
        defer h.stop();
        _ = try h.tool("list_console_messages", "{\"pageId\":1}");
        try addMappedScript(&h);
        var between: Between = undefined;
        between.start(&h, struct {
            fn textAsked(self: *const Between, method: ?[]const u8) bool {
                if (method != null) return false;
                for (self.page.logpoints.scripts.items) |*script| if (script.source_fetched) return true;
                return false;
            }
        }.textAsked, says);
        const r = try h.tool("set_logpoints", mapped_logpoint);
        try between.stop();
        try testing.expectEqualStrings(mapped_answer, r.text[0..@min(mapped_answer.len, r.text.len)]);
        try testing.expect(!r.is_error);
    }
}

test "set_logpoints has its first script's URL while it waits for the second one's source map" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const site = try Site.start(h.gpa.allocator());
    defer site.stop();
    _ = try h.tool("list_console_messages", "{\"pageId\":1}");
    try h.evaluateBetweenCalls("window.a = () => 1;\n//# sourceURL=http://a.test/first.js");
    // The map is on its way for as long as the site is there. The page speaks, so that the tool hears something while it waits.
    try h.evaluateBetweenCalls(try std.fmt.allocPrint(h.arena.allocator(), "window.b = () => 2;\n//# sourceURL=http://a.test/second.js\n//# sourceMappingURL=http://127.0.0.1:{d}/held", .{site.port()}));
    try h.evaluateBetweenCalls("setInterval(() => console.debug('tick'), 1)");
    var between: Between = undefined;
    between.start(&h, struct {
        fn mapAwaited(self: *const Between, method: ?[]const u8) bool {
            if (method == null) return false;
            for (self.page.logpoints.scripts.items) |*script| if (script.map_state == .loading) return true;
            return false;
        }
    }.mapAwaited, struct {
        /// The same document again.
        fn reloads(self: *Between) !void {
            const universe = try self.h.arena.allocator().dupe(u8, self.page.debugger_session_id.?);
            try self.documentGoes();
            for ([_][]const u8{ "first", "second" }, 9001..) |name, id| {
                const a = self.h.arena.allocator();
                const params = try std.json.parseFromSliceLeaky(std.json.Value, a, try std.fmt.allocPrint(a, "{{\"scriptId\":\"{d}\",\"url\":\"http://a.test/{s}.js\",\"startLine\":0,\"startColumn\":0,\"endLine\":3,\"endColumn\":0,\"executionContextId\":9,\"hasSourceURL\":true}}", .{ id, name }), .{});
                self.own.on_event(self.own.context, "Debugger.scriptParsed", params, universe);
            }
        }
    }.reloads);
    const r = try h.tool("set_logpoints", "{\"pageId\":1,\"logpoints\":[\"first.js:1 'one'\",\"second.js:1 'two'\"]}");
    try between.stop();
    try expectPart(r.text, "2 logpoint(s) set on the page:\n- http://a.test/first.js:1:1 logging `'one'` [bound]\n- http://a.test/second.js:1:1 logging `'two'` [bound]\n");
    try testing.expect(!r.is_error);
}

test "a page's first tool goes on when the session of its scripts is over before it is set up" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try h.evaluateBetweenCalls("window.a = () => 1;\n//# sourceURL=http://a.test/first.js");
    var between: Between = undefined;
    between.start(&h, struct {
        fn scriptTold(_: *const Between, method: ?[]const u8) bool {
            return std.mem.eql(u8, method orelse return false, "Debugger.scriptParsed");
        }
    }.scriptTold, Between.universeEnds);
    const r = try h.tool("list_network_requests", "{\"pageId\":1}");
    try between.stop();
    try testing.expectEqualStrings("## Network requests\nNo requests found.", r.text);
}

test "configure_webauthn goes on when the session it asks on is over" {
    var h: Harness = .{ .options = .{ .category_webauthn = true } };
    try h.start();
    defer h.stop();
    _ = try h.tool("list_console_messages", "{\"pageId\":1}");
    var between: Between = undefined;
    between.start(&h, struct {
        fn isEnabled(self: *const Between, method: ?[]const u8) bool {
            return method == null and self.page.webauthn.enabled;
        }
    }.isEnabled, Between.universeEnds);
    const r = try h.tool("configure_webauthn", "{\"pageId\":1,\"enabled\":true}");
    try between.stop();
    try testing.expectEqualStrings("## Virtual authenticator\nprotocol=ctap2, transport=internal, hasResidentKey=true, hasUserVerification=true, isUserVerified=true\nNo credentials.", r.text);
}
