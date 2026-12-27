//! Every number that a client may send, at the edges of its kind: each command and each tool answers, and the browser lives (GitHub #1860).
//!
//! The commands and their parameters are those that the server names itself, at /json/protocol, and the tools' those of tools/list: one that
//! comes to either is asked here too.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const devtools = @import("devtools");
const platform = @import("platform");
const browser_mod = @import("browser");
const Harness = @import("mcp1_harness.zig").Harness;
const Site = @import("evt657_mcp_site.zig").Site;

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Object = std.json.ObjectMap;

// What is beyond an int32 is refused in one place for all, which has its own test: here one of them says that a command reads there.
const integers = [_][]const u8{ "-2147483648", "-1", "0", "2147483647", "4294967295" };
const numbers = [_][]const u8{ "-1e308", "-1", "0.5", "2147483648", "1e308", "\"nan\"" };
/// With every optional parameter beside it.
const largest_integers = [_][]const u8{ "-2147483648", "2147483647" };
const largest_numbers = [_][]const u8{ "-1e308", "1e308" };

fn str(object: Object, name: []const u8) []const u8 {
    const value = object.get(name) orelse return "";
    return if (value == .string) value.string else "";
}

fn items(object: Object, name: []const u8) []const Value {
    const value = object.get(name) orelse return &.{};
    return if (value == .array) value.array.items else &.{};
}

/// The protocol as the server tells it.
const Protocol = struct {
    domains: std.StringArrayHashMapUnmanaged(Object) = .empty,

    fn read(arena: Allocator, port: u16) !Protocol {
        var response = try cdp.httpGet(testing.allocator, port, "/json/protocol", &.{"Host: 127.0.0.1"});
        defer response.deinit();
        const parsed = try std.json.parseFromSliceLeaky(Value, arena, try arena.dupe(u8, response.body), .{});
        var self: Protocol = .{};
        for (items(parsed.object, "domains")) |domain| try self.domains.put(arena, str(domain.object, "domain"), domain.object);
        return self;
    }

    const Type = struct { domain: []const u8, spec: Object };

    /// `spec` of a parameter or a property in `domain`, with the type that it refers to in its place.
    fn typeOf(self: *const Protocol, domain: []const u8, spec: Object) Type {
        const ref = str(spec, "$ref");
        if (ref.len == 0) return .{ .domain = domain, .spec = spec };
        const dot = std.mem.indexOfScalar(u8, ref, '.');
        const of = if (dot) |at| ref[0..at] else domain;
        const name = if (dot) |at| ref[at + 1 ..] else ref;
        for (items(self.domains.get(of).?, "types")) |one| if (std.mem.eql(u8, str(one.object, "id"), name)) return self.typeOf(of, one.object);
        unreachable;
    }
};

/// Where a number is in a command's parameters: the names on the way to it, "[]" for an array's item.
const Place = struct { path: []const []const u8, is_integer: bool };

/// How deep a type is followed: some have themselves in them.
const deepest = 5;

fn findPlaces(arena: Allocator, protocol: *const Protocol, domain: []const u8, properties: []const Value, path: []const []const u8, places: *std.ArrayList(Place)) !void {
    if (path.len > deepest) return;
    for (properties) |property| {
        var here = try std.mem.concat(arena, []const u8, &.{ path, &.{str(property.object, "name")} });
        var its = protocol.typeOf(domain, property.object);
        while (std.mem.eql(u8, str(its.spec, "type"), "array")) {
            here = try std.mem.concat(arena, []const u8, &.{ here, &.{"[]"} });
            its = protocol.typeOf(its.domain, its.spec.get("items").?.object);
        }
        const kind = str(its.spec, "type");
        if (std.mem.eql(u8, kind, "integer")) try places.append(arena, .{ .path = here, .is_integer = true });
        if (std.mem.eql(u8, kind, "number")) try places.append(arena, .{ .path = here, .is_integer = false });
        if (std.mem.eql(u8, kind, "object")) try findPlaces(arena, protocol, its.domain, items(its.spec, "properties"), here, places);
    }
}

/// What a command is asked with.
const Asked = struct {
    protocol: *const Protocol,
    /// Values by a parameter's name: ids of what is there.
    known: *const std.StringArrayHashMapUnmanaged([]const u8),
    /// The number at the end of `path` of the command's parameters. Null: one that is as good as any.
    edge: ?[]const u8,
    /// The optional parameters too.
    all: bool,
    /// Which of an enumeration's values, where the parameter is called `type`.
    type_index: usize,

    fn writeObject(self: *const Asked, w: *std.Io.Writer, domain: []const u8, properties: []const Value, path: ?[]const []const u8, depth: usize) std.Io.Writer.Error!void {
        try w.writeByte('{');
        var first = true;
        for (properties) |property| {
            const name = str(property.object, "name");
            const on_path = path != null and path.?.len != 0 and std.mem.eql(u8, path.?[0], name);
            const optional = if (property.object.get("optional")) |o| o.bool else false;
            if (optional and !on_path and !(self.all and depth < 2)) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try w.print("\"{s}\":", .{name});
            try self.writeValue(w, domain, property.object, name, if (on_path) path.?[1..] else null, depth);
        }
        try w.writeByte('}');
    }

    fn writeValue(self: *const Asked, w: *std.Io.Writer, domain: []const u8, spec: Object, name: []const u8, path: ?[]const []const u8, depth: usize) !void {
        const its = self.protocol.typeOf(domain, spec);
        const kind = str(its.spec, "type");
        if (path != null and path.?.len == 0) if (self.edge) |edge| return w.writeAll(edge);
        if (self.known.get(name)) |value| if (path == null) return w.writeAll(value);
        if (std.mem.eql(u8, kind, "object")) {
            if (depth > deepest) return w.writeAll("{}");
            return self.writeObject(w, its.domain, items(its.spec, "properties"), path, depth + 1);
        }
        if (std.mem.eql(u8, kind, "array")) {
            if (path == null) return w.writeAll("[]");
            try w.writeByte('[');
            try self.writeValue(w, its.domain, its.spec.get("items").?.object, "", path.?[1..], depth);
            return w.writeByte(']');
        }
        if (std.mem.eql(u8, kind, "boolean")) return w.writeAll("true");
        if (std.mem.eql(u8, kind, "integer") or std.mem.eql(u8, kind, "number") or std.mem.eql(u8, kind, "any")) return w.writeAll("1");
        const values = items(its.spec, "enum");
        if (values.len == 0) return w.writeAll("\"x\"");
        try w.print("\"{s}\"", .{values[if (std.mem.eql(u8, name, "type")) self.type_index % values.len else 0].string});
    }
};

/// What the page has when a command comes: things to be named by an id, listeners that read every number of an event, and a script that reads
/// every number of the page.
const page_script =
    \\if (!document.body) document.replaceChildren(document.implementation.createHTMLDocument().documentElement);
    \\document.body.innerHTML = '<div id=box style="overflow:auto;width:50px;height:50px"><p style="width:900px;height:900px">text</p></div><style>p{color:red}</style>';
    \\document.body.style.height = '5000px';
    \\for (const name of ['wheel', 'pointermove', 'pointerdown', 'pointerup', 'mousemove', 'mousedown', 'mouseup', 'touchstart', 'touchmove', 'touchend', 'keydown', 'dragover', 'scroll'])
    \\  window['on' + name] = (e) => { window.heard = [e.clientX, e.clientY, e.screenX, e.pageX, e.offsetX, e.movementX, e.deltaX, e.deltaY, e.tiltX, e.altitudeAngle, e.azimuthAngle, e.width, e.pressure, e.twist, e.detail, e.keyCode, e.location, e.touches?.[0]?.radiusX, e.touches?.[0]?.identifier, e.timeStamp, e.getCoalescedEvents?.().length]; };
    \\1
;
const look_script =
    \\(() => {
    \\  document.querySelector('link')?.remove();
    \\  const root = document.documentElement;
    \\  (document.head ?? root)?.append(Object.assign(document.createElement('link'), {rel: 'icon', href: '/icon'}));
    \\  const box = document.querySelector('#box') ?? root;
    \\  if (!box) return 0;
    \\  matchMedia('(min-width: 10px) and (max-height: 5000px) and (min-resolution: 2dppx) and (min-device-aspect-ratio: 1/2)').matches;
    \\  return [innerWidth, innerHeight, outerWidth, outerHeight, screenX, screenY, screen.width, screen.availHeight, screen.colorDepth, devicePixelRatio, visualViewport.width, visualViewport.scale, scrollX, scrollY,
    \\    navigator.hardwareConcurrency, navigator.maxTouchPoints, getComputedStyle(box).width, box.scrollTop, box.getBoundingClientRect().width, document.elementFromPoint(5, 5)?.id].length;
    \\})()
;

/// Commands that are not asked, and why.
const left_out = [_][]const u8{
    // Each entry has a small number, so that an edge is one of them: the page would go.
    "Page.navigateToHistoryEntry",
    // A page that is slowed down without end stands for ten seconds at each turn (event_loop.zig, `max_throttle_debt_ns`).
    "Emulation.setCPUThrottlingRate",
};

/// An id that the server gives out is one that it takes: an int32, as every `integer` of a client's.
fn idsComeBack(value: Value) !void {
    switch (value) {
        .array => |array| for (array.items) |item| try idsComeBack(item),
        .object => |object| for (object.keys(), object.values()) |name, item| {
            if (item == .integer and (std.ascii.endsWithIgnoreCase(name, "id"))) try testing.expect(std.math.cast(i32, item.integer) != null);
            try idsComeBack(item);
        },
        else => {},
    }
}

const Client = struct {
    client: *cdp.Client,
    session: []const u8,

    fn ask(self: *const Client, method: []const u8, params: []const u8) !std.json.Parsed(Value) {
        const answer = self.client.call(method, params, self.session) catch |err| {
            std.debug.print("{s} {s}: {t}\n", .{ method, params, err });
            return err;
        };
        for (self.client.queued.items) |text| self.client.allocator.free(text);
        self.client.queued.clearRetainingCapacity();
        errdefer {
            std.debug.print("{s} {s}\n", .{ method, params });
            answer.deinit();
        }
        try idsComeBack(answer.value);
        return answer;
    }

    fn tell(self: *const Client, method: []const u8, params: []const u8) !void {
        (try self.ask(method, params)).deinit();
    }

    /// The JSON text of what is at `path` of the answer, in `arena`.
    fn get(self: *const Client, arena: Allocator, method: []const u8, params: []const u8, path: []const u8) ![]const u8 {
        const answer = try self.ask(method, params);
        defer answer.deinit();
        return std.json.Stringify.valueAlloc(arena, cdp.at(answer.value, path) orelse return error.NoSuchAnswer, .{});
    }

    fn evaluate(self: *const Client, script: []const u8) !void {
        var buffer: [4096]u8 = undefined;
        const answer = try self.ask("Runtime.evaluate", try std.fmt.bufPrint(&buffer, "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(script, .{})}));
        defer answer.deinit();
        if (cdp.at(answer.value, "result.result.type") == null or cdp.at(answer.value, "result.exceptionDetails") != null) return error.ScriptFailed;
    }
};

test "each number of each DevTools command at its edges: every command is answered, and the browser lives" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const site = try Site.start(allocator);
    defer site.stop();
    const host = try browser_mod.BrowserHost.start(allocator, .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    var url_buffer: [64]u8 = undefined;
    allocator.free(try host.navigate(allocator, tab, try std.fmt.bufPrint(&url_buffer, "http://127.0.0.1:{d}/other", .{site.port()}), .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));
    const server = try devtools.Server.start(allocator, .{ .port = 0, .default_host = host });
    defer server.stop();
    const protocol: Protocol = try .read(arena, server.port);
    var path_buffer: [96]u8 = undefined;
    const socket = try cdp.Client.openWebSocket(allocator, server.port, try std.fmt.bufPrint(&path_buffer, "/devtools/browser/{s}", .{server.browser_id.slice()}), null);
    defer socket.close();
    const browser: Client = .{ .client = socket, .session = "" };
    const target = try browser.get(arena, "Target.getTargets", "{\"filter\":[{\"type\":\"page\"}]}", "result.targetInfos");
    const targets = try std.json.parseFromSliceLeaky(Value, arena, target, .{});
    const frame = str(targets.array.items[targets.array.items.len - 1].object, "targetId");
    const session = try browser.get(arena, "Target.attachToTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{frame}), "result.sessionId");
    const page: Client = .{ .client = socket, .session = session[1 .. session.len - 1] };
    for ([_][]const u8{ "Page", "Runtime", "DOM", "CSS", "Log", "Network", "Debugger", "Overlay", "Animation", "Accessibility", "DOMStorage", "IndexedDB", "Audits", "WebAuthn", "HeapProfiler", "Profiler", "Security" }) |domain| {
        try page.tell(try std.fmt.allocPrint(arena, "{s}.enable", .{domain}), "{}");
    }
    var known: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try known.put(arena, "frameId", try std.fmt.allocPrint(arena, "\"{s}\"", .{frame}));
    try known.put(arena, "targetId", known.get("frameId").?);
    try known.put(arena, "origin", try std.fmt.allocPrint(arena, "\"http://127.0.0.1:{d}\"", .{site.port()}));
    try known.put(arena, "expression", "\"1\"");
    try known.put(arena, "functionDeclaration", "\"() => 1\"");
    try known.put(arena, "url", "\"about:blank\"");

    var asked_places: usize = 0;
    for (protocol.domains.keys(), protocol.domains.values()) |domain, its| for (items(its, "commands")) |command| {
        const method = try std.fmt.allocPrint(arena, "{s}.{s}", .{ domain, str(command.object, "name") });
        const parameters = items(command.object, "parameters");
        for (left_out) |name| {
            if (std.mem.eql(u8, name, method)) break;
        } else {
            var places: std.ArrayList(Place) = .empty;
            try findPlaces(arena, &protocol, domain, parameters, &.{}, &places);
            if (places.items.len == 0) continue;
            {
                const answer = try page.ask(method, "{}");
                defer answer.deinit();
                // Crane has no such command.
                if (cdp.at(answer.value, "error.code")) |code| if (code.integer == -32601) continue;
            }
            const reaches_page = for ([_][]const u8{ "Emulation", "Input", "Page", "CSS", "DOM", "Animation" }) |one| (if (std.mem.eql(u8, one, domain)) break true) else false;
            const edits_page = std.mem.eql(u8, domain, "DOM") or std.mem.eql(u8, domain, "CSS") or std.mem.eql(u8, domain, "Page");
            var is_first = true;
            const kinds: usize = if (std.mem.eql(u8, domain, "Input")) 4 else 1;
            for (0..kinds) |type_index| for ([_]bool{ false, true }) |all| for (places.items) |place| {
                asked_places += 1;
                // What the last command left of the page may be nothing, where it edits the page.
                if (is_first or edits_page) {
                    is_first = false;
                    try page.evaluate(page_script);
                    try page.tell("DOM.getDocument", "{\"depth\":-1}");
                    const object = try page.get(arena, "Runtime.evaluate", "{\"expression\":\"document.querySelector('#box')\"}", "result.result.objectId");
                    try known.put(arena, "objectId", object);
                    try known.put(arena, "nodeId", try page.get(arena, "DOM.requestNode", try std.fmt.allocPrint(arena, "{{\"objectId\":{s}}}", .{object}), "result.nodeId"));
                    try known.put(arena, "backendNodeId", try page.get(arena, "DOM.describeNode", try std.fmt.allocPrint(arena, "{{\"objectId\":{s}}}", .{object}), "result.node.backendNodeId"));
                }
                for (if (place.is_integer) (if (all) &largest_integers else &integers) else if (all) &largest_numbers else &numbers) |edge| {
                    const asked: Asked = .{ .protocol = &protocol, .known = &known, .edge = edge, .all = all, .type_index = type_index };
                    var params: std.Io.Writer.Allocating = .init(testing.allocator);
                    defer params.deinit();
                    try asked.writeObject(&params.writer, domain, parameters, place.path, 0);
                    errdefer std.debug.print("after {s} {s}\n", .{ method, params.written() });
                    const answer = try page.ask(method, params.written());
                    defer answer.deinit();
                    // Of a tab that it opened, nothing more is wanted.
                    if (std.mem.eql(u8, method, "Target.createTarget")) if (cdp.stringAt(answer.value, "result.targetId")) |opened| try browser.tell("Target.closeTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\"}}", .{opened}));
                    // What the page sees of it, where it sees any.
                    if (reaches_page) try page.evaluate(look_script);
                }
                if (std.mem.eql(u8, domain, "Emulation")) for ([_][]const u8{ "Emulation.clearDeviceMetricsOverride", "Emulation.clearGeolocationOverride", "Emulation.clearIdleOverride" }) |undo| try page.tell(undo, "{}");
                if (std.mem.eql(u8, domain, "Network")) try page.tell("Network.emulateNetworkConditions", "{\"offline\":false,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}");
                if (std.mem.eql(u8, domain, "HeapProfiler")) try page.tell("HeapProfiler.stopSampling", "{}");
            };
        }
    };
    // The protocol was walked: it has more than two hundred such numbers in the commands that Crane has.
    try testing.expect(asked_places > 400);
}

/// A tool's argument that is a number, at `edge`, with what the tool cannot do without beside it.
fn argumentsOf(arena: Allocator, definition: Object, name: []const u8, edge: []const u8, known: *const std.StringArrayHashMapUnmanaged([]const u8)) ![]const u8 {
    const schema = definition.get("inputSchema").?.object;
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.print("{{\"{s}\":{s}", .{ name, edge });
    for (items(schema, "required")) |one| if (!std.mem.eql(u8, one.string, name)) {
        try out.writer.print(",\"{s}\":{s}", .{ one.string, known.get(one.string) orelse "\"x\"" });
    };
    try out.writer.writeByte('}');
    return out.written();
}

test "each number of each MCP tool at its edges: every tool answers, and the browser lives" {
    var h: Harness = .{ .options = .{ .memory_debugging = true, .category_network_mocks = true, .category_experimental_third_party = true, .experimental_vision = true, .category_webauthn = true, .experimental_structured_content = true } };
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    _ = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,<p>here</p>\"}");
    const snapshot = (try h.tool("take_snapshot", "{\"pageId\":1}")).text;
    const uid = snapshot[(std.mem.indexOf(u8, snapshot, "uid=") orelse return error.NoSnapshot) + 4 ..];
    var known: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try known.put(a, "pageId", "1");
    try known.put(a, "uid", try std.fmt.allocPrint(a, "\"{s}\"", .{uid[0..std.mem.indexOfScalar(u8, uid, ' ').?]}));
    try known.put(a, "text", "[\"here\"]");
    try known.put(a, "events", "[{\"type\":\"text\",\"text\":\"here\"}]");
    try known.put(a, "function", "\"() => 1\"");
    var nonce: [8]u8 = undefined;
    platform.fillRandom(&nonce);
    // In the temporary folder, where the server may write.
    const directory = try std.fmt.allocPrint(a, "{s}/cmds1-numbers-{x}", .{ try platform.realPath(a, platform.Str.from(try platform.tempDirectory(a))), std.mem.readInt(u64, &nonce, .little) });
    try platform.makeDirectoryPath(platform.Str.from(directory));
    defer platform.deleteTree(platform.Str.from(directory)) catch {};
    const heap = try std.fmt.allocPrint(a, "\"{s}/one.heapsnapshot\"", .{directory});
    try testing.expect(!(try h.tool("take_heapsnapshot", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"filePath\":{s}}}", .{heap}))).is_error);
    try known.put(a, "filePath", heap);
    var asked: usize = 0;
    for (try h.listed()) |definition| {
        const name = str(definition.object, "name");
        const properties = definition.object.get("inputSchema").?.object.get("properties").?.object;
        for (properties.keys(), properties.values()) |argument, spec| {
            const kind = str(spec.object, "type");
            if (!std.mem.eql(u8, kind, "integer") and !std.mem.eql(u8, kind, "number")) continue;
            for (numbers) |edge| {
                asked += 1;
                const arguments = try argumentsOf(a, definition.object, argument, edge, &known);
                errdefer std.debug.print("{s} {s}\n", .{ name, arguments });
                const answer = try h.send("tools/call", try std.fmt.allocPrint(a, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ name, arguments }));
                try testing.expect(answer.object.get("result") != null or answer.object.get("error") != null);
            }
        }
    }
    try testing.expect(asked > 200);
    const last = try h.tool("evaluate_script", "{\"pageId\":1,\"waitForStableDom\":false,\"function\":\"() => 1 + 1\"}");
    try testing.expect(std.mem.startsWith(u8, last.text, "Script ran on page and returned:\n```json\n2\n```"));
}

/// A base64 VLQ of 56 bits, more than a source map's number has.
const huge_vlq = "gggggggggggf";

fn repeated(comptime text: []const u8, comptime count: usize) []const u8 {
    comptime var all: []const u8 = "";
    inline for (0..count) |_| all = all ++ text;
    return all;
}

const good = "\"sources\":[\"src/far.ts\"],\"sourcesContent\":[\"far()\"],\"names\":[\"far\"],\"mappings\":\"AAAA\"";
const Map = struct { map: []const u8, is_set: bool };

const maps = [_]Map{
    .{ .map = "{\"version\":3," ++ good ++ "}", .is_set = true },
    .{ .map = "{\"version\":3,\"ignoreList\":[1e308,-1e308,9223372036854775807,1e400]," ++ good ++ "}", .is_set = true },
    // The first mapping is before the script's first character.
    .{ .map = "{\"version\":3,\"sections\":[{\"offset\":{\"line\":1e308,\"column\":0},\"map\":{" ++ good ++ "}}]}", .is_set = false },
    .{ .map = "{\"version\":3,\"sections\":[{\"offset\":{\"line\":0,\"column\":-1e308},\"map\":{" ++ good ++ "}}]}", .is_set = false },
    .{ .map = "{\"version\":3,\"sections\":[{\"offset\":{\"line\":9223372036854775807,\"column\":-9223372036854775808},\"map\":{" ++ good ++ "}}]}", .is_set = false },
    // Sums past 64 bits: of the columns, the sources, the lines and the names.
    .{ .map = "{\"version\":3,\"sources\":[\"src/far.ts\"],\"mappings\":\"AAAA," ++ repeated(huge_vlq ++ ",", 40) ++ "AAAA\"}", .is_set = false },
    .{ .map = "{\"version\":3,\"sources\":[\"src/far.ts\"],\"names\":[],\"mappings\":\"AAAA," ++ repeated("A" ++ repeated(huge_vlq, 4) ++ ",", 40) ++ "AAAA\"}", .is_set = false },
};

test "a page's own source map may say any number: set_logpoints answers, and the browser lives" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    _ = try h.tool("list_console_messages", "{\"pageId\":1}");
    for (maps, 0..) |case, i| {
        errdefer std.debug.print("{s}\n", .{case.map});
        const encoded = try a.alloc(u8, std.base64.standard.Encoder.calcSize(case.map.len));
        try h.evaluateBetweenCalls(try std.fmt.allocPrint(a, "window.far = () => 1;\n//# sourceURL=http://a{d}.test/far.js\n//# sourceMappingURL=data:application/json;base64,{s}", .{ i, std.base64.standard.Encoder.encode(encoded, case.map) }));
        const answer = try h.tool("set_logpoints", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"logpoints\":[\"http://a{d}.test/src/far.ts:1 1\"]}}", .{i}));
        errdefer std.debug.print("{s}\n", .{answer.text});
        try testing.expectEqual(case.is_set, std.mem.startsWith(u8, answer.text, "1 logpoint(s) set on the page:"));
    }
}

test "a heap snapshot's file may say any number: the tool refuses it, and the browser lives" {
    var h: Harness = .{ .options = .{ .memory_debugging = true } };
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    var nonce: [8]u8 = undefined;
    platform.fillRandom(&nonce);
    const directory = try std.fmt.allocPrint(a, "{s}/cmds1-numbers-{x}", .{ try platform.realPath(a, platform.Str.from(try platform.tempDirectory(a))), std.mem.readInt(u64, &nonce, .little) });
    try platform.makeDirectoryPath(platform.Str.from(directory));
    defer platform.deleteTree(platform.Str.from(directory)) catch {};
    for ([_][]const u8{ "node_count", "edge_count", "root_index" }, 0..) |name, i| {
        const path = try std.fmt.allocPrint(a, "{s}/{d}.heapsnapshot", .{ directory, i });
        const meta = "\"meta\":{\"node_fields\":[\"type\",\"name\",\"id\",\"self_size\",\"edge_count\"],\"node_types\":[[\"hidden\"],\"string\",\"number\",\"number\",\"number\"],\"edge_fields\":[\"type\",\"name_or_index\",\"to_node\"],\"edge_types\":[[\"context\"],\"string_or_number\",\"node\"]}";
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = try std.fmt.allocPrint(a, "{{\"snapshot\":{{{s},\"{s}\":18446744073709551615}},\"nodes\":[],\"edges\":[],\"strings\":[]}}", .{ meta, name }) });
        const answer = try h.tool("get_heapsnapshot_summary", try std.fmt.allocPrint(a, "{{\"filePath\":\"{s}\"}}", .{path}));
        try testing.expect(answer.is_error);
    }
}
