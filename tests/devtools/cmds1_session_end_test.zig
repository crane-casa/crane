//! A client's session of a page that ends while one of its commands runs the page's script, which stands at a breakpoint: the page goes on
//! when the debugger lets it, and so do the browser and its other clients (GitHub #1867).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><body style='height: 500px'><input><p>text</p>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

/// Stands at a breakpoint once.
const stand = "if (!self.stood) { self.stood = true; debugger }";

/// `<x-a>`, whose `member` stands.
fn element(comptime member: []const u8) []const u8 {
    return "customElements.define('x-a', class extends HTMLElement { static observedAttributes = ['b']; " ++ member ++ " { " ++ stand ++ " } }); " ++
        "document.querySelector('p').innerHTML = '<x-a c=1>in it</x-a><i></i>'";
}

fn listener(comptime target: []const u8, comptime kind: []const u8) []const u8 {
    return target ++ ".addEventListener('" ++ kind ++ "', () => { " ++ stand ++ " }, true)";
}

const Case = struct {
    /// What the page does before.
    prepares: []const u8,
    method: []const u8,
    /// `@@` is the id of the node that `node` names, `$$` the site.
    params: []const u8,
    node: []const u8 = "x-a",
    /// Commands of the same session before it, its parameters after a space.
    first: []const []const u8 = &.{},
};

const cases = [_]Case{
    .{ .prepares = listener("self", "beforeunload"), .method = "Page.navigate", .params = "{\"url\":\"$$/other\"}" },
    .{ .prepares = listener("navigation", "navigate"), .method = "Page.navigate", .params = "{\"url\":\"$$/page#there\"}" },
    .{ .prepares = listener("self", "beforeunload"), .method = "Page.reload", .params = "{}" },
    .{ .prepares = "0", .method = "Page.addScriptToEvaluateOnNewDocument", .params = "{\"source\":\"" ++ stand ++ "\",\"runImmediately\":true}" },
    .{ .prepares = listener("document", "focus"), .method = "DOM.focus", .params = "{\"nodeId\":@@}", .node = "input" },
    .{ .prepares = element("attributeChangedCallback()"), .method = "DOM.setAttributeValue", .params = "{\"nodeId\":@@,\"name\":\"b\",\"value\":\"1\"}" },
    .{ .prepares = element("attributeChangedCallback()"), .method = "DOM.setAttributesAsText", .params = "{\"nodeId\":@@,\"text\":\"b=1 d=2\"}" },
    .{ .prepares = element("disconnectedCallback()"), .method = "DOM.removeNode", .params = "{\"nodeId\":@@}" },
    .{ .prepares = element("disconnectedCallback()"), .method = "DOM.setOuterHTML", .params = "{\"nodeId\":@@,\"outerHTML\":\"<b>1</b>\"}" },
    .{ .prepares = element("disconnectedCallback()"), .method = "DOM.setNodeName", .params = "{\"nodeId\":@@,\"name\":\"b\"}" },
    .{ .prepares = element("disconnectedCallback()"), .method = "DOM.moveTo", .params = "{\"nodeId\":@@,\"targetNodeId\":##}" },
    .{ .prepares = "self.stood = true; " ++ element("connectedCallback()") ++ "; document.querySelector('p').innerHTML = '<b></b>'; self.stood = false", .method = "DOM.setOuterHTML", .params = "{\"nodeId\":@@,\"outerHTML\":\"<x-a></x-a>\"}", .node = "b" },
    .{ .prepares = element("disconnectedCallback()"), .method = "DOM.undo", .params = "{}", .first = &.{ "DOM.copyTo {\"nodeId\":@@,\"targetNodeId\":##}", "Runtime.evaluate {\"expression\":\"self.stood = false\"}" } },
    .{ .prepares = listener("document", "input"), .method = "Input.insertText", .params = "{\"text\":\"a\"}", .node = "input", .first = &.{"DOM.focus {\"nodeId\":@@}"} },
    .{ .prepares = listener("document", "mousedown"), .method = "Input.dispatchMouseEvent", .params = "{\"type\":\"mousePressed\",\"x\":5,\"y\":5,\"button\":\"left\",\"clickCount\":1}" },
    .{ .prepares = listener("document", "keydown"), .method = "Input.dispatchKeyEvent", .params = "{\"type\":\"keyDown\",\"key\":\"a\",\"text\":\"a\"}" },
    .{ .prepares = listener("document", "touchstart"), .method = "Input.dispatchTouchEvent", .params = "{\"type\":\"touchStart\",\"touchPoints\":[{\"x\":5,\"y\":5}]}" },
    .{ .prepares = "0", .method = "Runtime.evaluate", .params = "{\"expression\":\"" ++ stand ++ "\"}" },
};

const End = enum { detaches, connection_ends, another_closes_its_tab, another_closes_the_page };

/// A client of its own, with one session on `target`.
const Client = struct {
    socket: *cdp.Client,
    session: []const u8,
    arena: std.mem.Allocator,

    fn start(fx: *events.Fixture, target: []const u8) !Client {
        const arena = fx.arena_state.allocator();
        const socket = try cdp.Client.openWebSocket(fx.gpa.allocator(), fx.server.port, try std.fmt.allocPrint(arena, "/devtools/browser/{s}", .{fx.server.browser_id.slice()}), null);
        errdefer socket.close();
        var self: Client = .{ .socket = socket, .session = "", .arena = arena };
        self.session = try self.get("Target.attachToTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "result.sessionId");
        return self;
    }

    /// The member at `path` of `method`'s answer, as text.
    fn get(self: *Client, method: []const u8, params: []const u8, path: []const u8) ![]const u8 {
        return self.getOf(self.session, method, params, path);
    }

    /// `get` on the session `session`, or on the connection's own.
    fn getOf(self: *Client, session: []const u8, method: []const u8, params: []const u8, path: []const u8) ![]const u8 {
        const answer = try self.socket.call(method, params, session);
        defer answer.deinit();
        const value = cdp.at(answer.value, path) orelse {
            std.debug.print("{s} {s}: {f}\n", .{ method, params, std.json.fmt(answer.value, .{}) });
            return error.NoSuchAnswer;
        };
        return if (value == .string) self.arena.dupe(u8, value.string) else std.json.Stringify.valueAlloc(self.arena, value, .{});
    }

    fn node(self: *Client, root: []const u8, selector: []const u8) ![]const u8 {
        return self.get("DOM.querySelector", try std.fmt.allocPrint(self.arena, "{{\"nodeId\":{s},\"selector\":\"{s}\"}}", .{ root, selector }), "result.nodeId");
    }

    /// Its session goes, and its connection stays.
    fn detach(self: *Client) !void {
        _ = try self.getOf("", "Target.detachFromTarget", try std.fmt.allocPrint(self.arena, "{{\"sessionId\":\"{s}\"}}", .{self.session}), "result");
    }

    /// Send a command and go on.
    fn tell(self: *Client, method: []const u8, params: []const u8) !void {
        const id = self.socket.next_id;
        self.socket.next_id += 1;
        try self.socket.sendText(try std.fmt.allocPrint(self.arena, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s},\"sessionId\":\"{s}\"}}", .{ id, method, params, self.session }));
    }
};

fn replaced(arena: std.mem.Allocator, text: []const u8, what: []const u8, by: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, arena, text, what, by);
}

fn expectGoesOn(end: End) !void {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const beside: Tab = .first(&fx);
    try beside.go("/other");
    if (end == .connection_ends) _ = try Tab.browser(&fx).ok("Target.setDiscoverTargets", .{ .discover = true });
    for (cases) |case| try expectOne(&fx, beside, case, end);
}

fn expectOne(fx: *events.Fixture, beside: Tab, case: Case, end: End) !void {
    errdefer std.debug.print("{s} {s}, {t}\n", .{ case.method, case.params, end });
    const arena = fx.arena_state.allocator();
    const page = try beside.beside("/page");
    _ = try page.ok("Debugger.enable", .{});
    try page.run(case.prepares);

    var client: Client = try .start(fx, page.target);
    var open = true;
    defer if (open) client.socket.close();
    var params = try replaced(arena, case.params, "$$", fx.origin);
    var node: []const u8 = "1";
    var parent: []const u8 = "1";
    if (std.mem.startsWith(u8, case.method, "DOM.") or case.first.len != 0) {
        const root = try client.get("DOM.getDocument", "{\"depth\":-1}", "result.root.nodeId");
        node = try client.node(root, case.node);
        parent = try client.node(root, "i");
        params = try replaced(arena, try replaced(arena, params, "@@", node), "##", parent);
    }
    const browser: Tab = .browser(fx);
    // A page of a context that goes with the client's connection says when that has ended.
    var its_own: []const u8 = "";
    if (end == .connection_ends) {
        const context = try client.getOf("", "Target.createBrowserContext", "{\"disposeOnDetach\":true}", "result.browserContextId");
        its_own = try client.getOf("", "Target.createTarget", try std.fmt.allocPrint(arena, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{context}), "result.targetId");
    }
    for (case.first) |text| {
        const space = std.mem.indexOfScalar(u8, text, ' ').?;
        _ = try client.get(text[0..space], try replaced(arena, try replaced(arena, text[space + 1 ..], "@@", node), "##", parent), "result");
    }

    const from = fx.rec.log.items.len;
    try client.tell(case.method, params);
    _ = try page.hears("Debugger.paused", from, &.{});
    // Two more, which the pause runs: neither takes anything from the one that stands.
    try client.tell("DOM.getDocument", "{\"depth\":-1}");
    try client.tell("DOM.getOuterHTML", try std.fmt.allocPrint(arena, "{{\"nodeId\":{s}}}", .{node}));
    switch (end) {
        .detaches => try client.detach(),
        .connection_ends => {
            open = false;
            client.socket.close();
            _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = its_own }});
        },
        .another_closes_its_tab => _ = try browser.ok("Target.closeTarget", .{ .targetId = page.target }),
        .another_closes_the_page => _ = try page.tell("Page.close", .{}),
    }
    switch (end) {
        .detaches, .connection_ends => {
            // The session's end is on its way to the page's thread now, and this session's next command comes behind it.
            _ = try page.ok("Runtime.getHeapUsage", .{});
            const resumed = fx.rec.log.items.len;
            _ = try page.tell("Debugger.resume", .{});
            _ = try page.hears("Debugger.resumed", resumed, &.{});
            _ = try page.ok("Runtime.evaluate", .{ .expression = "1" });
            _ = try browser.ok("Target.closeTarget", .{ .targetId = page.target });
        },
        else => _ = try browser.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }}),
    }
    try beside.expect("other, a timer", "new Promise(done => setTimeout(() => done(document.title + ', a timer')))");
}

test "a session that ends while a command of it stands at a breakpoint ends nothing else: it detaches" {
    try expectGoesOn(.detaches);
}

test "a session that ends while a command of it stands at a breakpoint ends nothing else: its connection ends" {
    try expectGoesOn(.connection_ends);
}

test "a session that ends while a command of it stands at a breakpoint ends nothing else: another client closes its tab" {
    try expectGoesOn(.another_closes_its_tab);
}

test "a session that ends while a command of it stands at a breakpoint ends nothing else: another client closes the page" {
    try expectGoesOn(.another_closes_the_page);
}

/// A new document's script stands, and its client ends, or takes the scripts back, or adds one.
fn expectNewDocument(comptime meanwhile: []const []const u8) !void {
    errdefer std.debug.print("{s}\n", .{meanwhile[0]});
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const beside: Tab = .first(&fx);
    try beside.go("/other");
    const page = try beside.beside("/page");
    _ = try page.ok("Debugger.enable", .{});
    _ = try page.ok("Page.enable", .{});
    var client: Client = try .start(&fx, page.target);
    defer client.socket.close();
    for ([_][]const u8{ "self.ran = [1]; debugger", "ran.push(2)", "ran.push(3)" }) |source| {
        _ = try client.get("Page.addScriptToEvaluateOnNewDocument", try std.fmt.allocPrint(client.arena, "{{\"source\":\"{s}\"}}", .{source}), "result.identifier");
    }
    const from = fx.rec.log.items.len;
    _ = try page.tell("Page.navigate", .{ .url = try page.format("{s}/page", .{fx.origin}) });
    _ = try page.hears("Debugger.paused", from, &.{});
    for (meanwhile) |text| {
        const space = std.mem.indexOfScalar(u8, text, ' ').?;
        if (std.mem.startsWith(u8, text, "Target.")) {
            try client.detach();
        } else _ = try client.get(text[0..space], text[space + 1 ..], "result");
    }
    _ = try page.ok("Runtime.getHeapUsage", .{});
    _ = try page.tell("Debugger.resume", .{});
    _ = try page.hears("Page.loadEventFired", from, &.{});
    // Those that were there when the document began, and are there still.
    try page.expect(if (std.mem.startsWith(u8, meanwhile[0], "Target.")) "1" else "1,3", "String(ran)");
}

test "a new document's script stands at a breakpoint while its client ends, or changes the others" {
    try expectNewDocument(&.{"Target.detachFromTarget "});
    try expectNewDocument(&.{
        "Page.removeScriptToEvaluateOnNewDocument {\"identifier\":\"1\"}",
        "Page.removeScriptToEvaluateOnNewDocument {\"identifier\":\"2\"}",
        "Page.addScriptToEvaluateOnNewDocument {\"source\":\"ran.push(4)\"}",
        "Page.addScriptToEvaluateOnNewDocument {\"source\":\"ran.push(5)\"}",
        "Page.addScriptToEvaluateOnNewDocument {\"source\":\"ran.push(6)\"}",
        "Page.addScriptToEvaluateOnNewDocument {\"source\":\"ran.push(7)\"}",
        "Page.addScriptToEvaluateOnNewDocument {\"source\":\"ran.push(8)\"}",
        "Page.addScriptToEvaluateOnNewDocument {\"source\":\"ran.push(9)\"}",
    });
}
