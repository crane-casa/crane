//! The Model Context Protocol's envelope for Crane's MCP server (lane mcp1;
//! design tmp/plans/mcp1-design.md 1 and 3): JSON-RPC 2.0 messages of both
//! eras the specification lets one server serve on one endpoint
//! (https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning,
//! "A dual-era server MAY serve both eras concurrently"):
//!
//! - legacy (2025-11-25 and before): `initialize` negotiates a version ("If the
//!   server supports the requested protocol version, it MUST respond with the
//!   same version. Otherwise, the server MUST respond with another protocol
//!   version it supports. This SHOULD be the latest version supported by the
//!   server."), then `notifications/initialized`;
//! - modern (2026-07-28): no handshake; every request carries
//!   `_meta["io.modelcontextprotocol/protocolVersion"]` and
//!   `["io.modelcontextprotocol/clientCapabilities"]` (missing: -32602),
//!   `server/discover` ("Servers MUST implement it"), and every result carries
//!   `resultType`; tools/list adds `ttlMs` and `cacheScope`.
//!
//! What a tool does is not this file's: `Handler` runs a tools/call and
//! answers its content. Nothing here reads a transport; a transport hands in
//! one message's text and writes back what `handle` returns.

const std = @import("std");
const json_reader = @import("../json_reader.zig");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const json = std.json;
const json_value = @import("json_value.zig");
const writeString = json_value.writeString;
const feed = @import("feed.zig");

/// Every version this server speaks, newest first. The legacy ones are the
/// versions chrome-devtools-mcp 1.13.0's SDK (@modelcontextprotocol/core
/// 2.4.0) supports, so any client of that server can speak to this one.
pub const supported_versions = [_][]const u8{ modern_version, "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };
pub const modern_version = "2026-07-28";
pub const latest_legacy_version = "2025-11-25";

/// JSON-RPC 2.0 error codes (and MCP's own).
pub const Code = enum(i32) {
    parse_error = -32700,
    invalid_request = -32600,
    method_not_found = -32601,
    invalid_params = -32602,
    internal_error = -32603,
    /// 2026-07-28: the MCP-Protocol-Version header and `_meta` disagree.
    header_mismatch = -32020,
    missing_required_client_capability = -32021,
    unsupported_protocol_version = -32022,
    /// 2025-11-25 and before: "Resource not found". 2026-07-28 has -32602 for it.
    resource_not_found = -32002,
};

/// One item of a tool result's `content`.
pub const Content = union(enum) {
    text: []const u8,
    /// Base64 data and its MIME type.
    image: struct { data: []const u8, mime_type: []const u8 },
};

/// A tools/call's answer: an execution error is a result with `isError`
/// (so the model can correct itself), never a JSON-RPC error.
pub const ToolResult = struct {
    content: []const Content,
    is_error: bool = false,
    /// McpResponse.format's structuredContent, under
    /// `--experimentalStructuredContent` (src/ToolHandler.ts: only then is
    /// it on the result); null: none.
    structured: ?json.Value = null,
    /// The result's `_meta`: none by default.
    meta: ?json.Value = null,
};

/// A client's request while it is served. A tool that waits reads it.
pub const Request = struct {
    id: json.Value,
    /// The client has taken it back (notifications/cancelled): it is not answered. Under the server's lock, as the list it is in.
    cancelled: bool = false,
    idle: ?Idle = null,
    next: ?*Request = null,

    /// What a transport does when a call begins to rest, and now and then while it does: without the server's lock, on the call's own thread.
    /// An error says that the client has gone.
    pub const Idle = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque) error{Gone}!void,
    };
};

/// What runs the tools.
pub const Handler = struct {
    context: *anyopaque,
    /// tools/list's `tools` array, as JSON text (the enabled tools' copied
    /// definitions). Asked for each time that a client does, and good for as
    /// long as the server.
    list: *const fn (context: *anyopaque) anyerror![]const u8,
    /// Run tool `name` with `arguments` (an object); null: no such tool.
    /// Allocations in `arena` live until the answer is written.
    /// error.Cancelled: the client does not wait for it any more.
    call: *const fn (context: *anyopaque, arena: Allocator, name: []const u8, arguments: json.Value, request: *Request) anyerror!?ToolResult,
    /// A request was taken back: the calls that rest look at theirs.
    cancelled: ?*const fn (context: *anyopaque) void = null,
    /// A tool the server has but does not offer (a category or a flag off):
    /// a call to it is "Tool <name> disabled", not "not found". Given
    /// `context`, which holds the server's flags.
    disabled: ?*const fn (context: *anyopaque, name: []const u8) bool = null,
    /// Told of each message of a client's before anything is done about it.
    heard: ?*const fn (context: *anyopaque) void = null,
    /// What there is to read beside the tools. Null: nothing, and no such capability.
    resources: ?Resources = null,
};

/// What serves the methods for resources (resources.zig, feed.zig), under the server's lock.
pub const Resources = struct {
    context: *anyopaque,
    /// The arrays of resources/list and resources/templates/list, as JSON text.
    list: *const fn (context: *anyopaque, arena: Allocator) anyerror![]const u8,
    templates: *const fn (context: *anyopaque, arena: Allocator) anyerror![]const u8,
    /// resources/read's `contents`. Null: there is no such resource.
    read: *const fn (context: *anyopaque, arena: Allocator, uri: []const u8) anyerror!?[]const u8,
    /// `subscriber` hears of `uri` - null: of the list - or no more.
    subscribe: *const fn (context: *anyopaque, subscriber: *feed.Subscriber, uri: ?[]const u8) feed.Feed.Error!void,
    unsubscribe: *const fn (context: *anyopaque, subscriber: *feed.Subscriber, uri: []const u8) void,
    /// It is to be freed.
    drop: *const fn (context: *anyopaque, subscriber: *feed.Subscriber) void,
};

pub const ServerInfo = struct {
    name: []const u8,
    version: []const u8,
};

/// One entry of a client's roots/list answer.
pub const RootEntry = @import("paths.zig").Root;

/// Where the client's roots go (the path policy's client roots).
pub const RootsHooks = struct {
    context: *anyopaque,
    set: *const fn (context: *anyopaque, roots: []const RootEntry) void,
};

/// How long a tool call waits for the client's roots (index.ts
/// ROOTS_REQUEST_TIMEOUT: "matching the 5s default used for page
/// operations").
pub const roots_timeout_ms = 5_000;

/// One client's protocol state (stdio: the process's; HTTP: per request in
/// the modern era, per session in the legacy one).
pub const Protocol = struct {
    handler: Handler,
    info: ServerInfo,
    /// Legacy: the version `initialize` settled on (null before it).
    negotiated: ?[]const u8 = null,
    initialized: bool = false,
    /// The client's roots (chrome-devtools-mcp src/index.ts: roots/list
    /// after `initialized` and on notifications/roots/list_changed when the
    /// client offers the capability; a tool call waits for the first list).
    roots: ?RootsHooks = null,
    /// initialize's capabilities named `roots`.
    client_roots: bool = false,
    /// The id of the next request this server sends.
    next_request_id: i64 = 0,
    /// roots/list requests not answered yet.
    pending_roots: [8]?i64 = @splat(null),
    /// A roots/list answer came (#lastClientRoots is set).
    roots_listed: bool = false,
    /// The first tool call's wait for roots is over (#initialRoots settled):
    /// later calls never wait.
    roots_waited: bool = false,
    /// The request that wait is for, until it is answered.
    roots_wait_id: ?i64 = null,
    /// The tool calls that are being served, the newest first: more than one while some rest.
    serving: ?*Request = null,
    /// What a client of an older version has subscribed to. Null: the transport has no way to tell it anything.
    subscriber: ?*feed.Subscriber = null,
    /// The `subscriptions/listen` of one channel: stdio's. Over HTTP each has its own response, which the transport serves.
    listens: ?*Listens = null,

    /// Answer one message (`text`, a JSON-RPC request or notification).
    /// Null: nothing to send (a notification, or a response a client sent).
    /// The answer is allocated in `arena`.
    pub fn handle(self: *Protocol, arena: Allocator, text: []const u8) Allocator.Error!?[]u8 {
        return self.handleWith(arena, text, null);
    }

    /// `handle`, for a transport that does something while a call rests. Null as well: the client has taken the request back.
    pub fn handleWith(self: *Protocol, arena: Allocator, text: []const u8, idle: ?Request.Idle) Allocator.Error!?[]u8 {
        if (self.handler.heard) |heard| heard(self.handler.context);
        const parsed = json_reader.parse(arena, text) catch {
            return try errorMessage(arena, .null, .parse_error, "Parse error", null);
        };
        if (parsed != .object) return try errorMessage(arena, .null, .invalid_request, "Invalid Request", null);
        const object = parsed.object;
        const id: json.Value = object.get("id") orelse .null;
        const has_id = object.get("id") != null;
        const method_value = object.get("method") orelse {
            // A response or something else a client sent: nothing to answer.
            if (has_id and (object.get("result") != null or object.get("error") != null)) {
                self.response(arena, id, object.get("result"));
                return null;
            }
            return try errorMessage(arena, id, .invalid_request, "Invalid Request", null);
        };
        if (method_value != .string or !isId(id)) return try errorMessage(arena, id, .invalid_request, "Invalid Request", null);
        const method = method_value.string;
        const params: json.Value = object.get("params") orelse .{ .object = .empty };
        if (!has_id) {
            // A notification: never answered - but the client's roots are
            // asked for once it is initialized and whenever they change.
            if (std.mem.eql(u8, method, "notifications/initialized")) {
                self.initialized = true;
                if (self.client_roots) return try self.rootsRequest(arena);
            }
            if (std.mem.eql(u8, method, "notifications/roots/list_changed") and self.client_roots) return try self.rootsRequest(arena);
            if (std.mem.eql(u8, method, "notifications/cancelled")) self.cancel(params);
            return null;
        }
        return self.request(arena, id, method, params, idle);
    }

    /// notifications/cancelled: a request that is taken back is worked on no longer and gets no answer, and one that nobody knows is passed
    /// over (2025-11-25 basic/utilities/cancellation, 2026-07-28 basic/patterns/cancellation). A tool that does not wait is done before the
    /// next message is read.
    fn cancel(self: *Protocol, params: json.Value) void {
        if (params != .object) return;
        const id = params.object.get("requestId") orelse return;
        var next = self.serving;
        while (next) |one| : (next = one.next) if (sameId(one.id, id)) {
            one.cancelled = true;
            if (self.handler.cancelled) |tell| tell(self.handler.context);
            return;
        };
        if (self.listens) |listens| listens.end(self.handler.resources.?, id);
    }

    /// A roots/list request to the client (#updateRoots), its id kept.
    fn rootsRequest(self: *Protocol, arena: Allocator) Allocator.Error![]u8 {
        const id = self.next_request_id;
        self.next_request_id += 1;
        for (&self.pending_roots) |*slot| if (slot.* == null) {
            slot.* = id;
            break;
        };
        return std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"roots/list\"}}", .{id});
    }

    /// A response the client sent: a roots/list answer gives the client's
    /// roots (a failed one changes nothing, as #updateRoots logs and moves
    /// on).
    fn response(self: *Protocol, arena: Allocator, id: json.Value, result: ?json.Value) void {
        if (id != .integer) return;
        var ours = false;
        for (&self.pending_roots) |*slot| if (slot.* == id.integer) {
            slot.* = null;
            ours = true;
        };
        if (!ours) return;
        if (self.roots_wait_id == id.integer) self.roots_wait_id = null;
        const value = result orelse return;
        if (value != .object) return;
        const list = value.object.get("roots") orelse return;
        if (list != .array) return;
        const entries = arena.alloc(RootEntry, list.array.items.len) catch return;
        var count: usize = 0;
        for (list.array.items) |item| {
            if (item != .object) continue;
            const uri = item.object.get("uri") orelse continue;
            if (uri != .string) continue;
            const name: []const u8 = if (item.object.get("name")) |n| (if (n == .string) n.string else "") else "";
            entries[count] = .{ .uri = uri.string, .name = name };
            count += 1;
        }
        self.roots_listed = true;
        if (self.roots) |hooks| hooks.set(hooks.context, entries[0..count]);
    }

    /// McpServer #getContext before a tool call: when `text` is a tools/call
    /// and the client offers roots that have not come, the roots/list
    /// request to send - its answer is waited for, up to roots_timeout_ms,
    /// once (#initialRoots); null when the call need not wait.
    pub fn rootsWaitRequest(self: *Protocol, arena: Allocator, text: []const u8) Allocator.Error!?[]u8 {
        if (!self.client_roots or self.roots_listed or self.roots_waited) return null;
        const parsed = json_reader.parse(arena, text) catch return null;
        if (parsed != .object) return null;
        const method = parsed.object.get("method") orelse return null;
        if (method != .string or !std.mem.eql(u8, method.string, "tools/call") or parsed.object.get("id") == null) return null;
        const request_text = try self.rootsRequest(arena);
        self.roots_wait_id = self.next_request_id - 1;
        return request_text;
    }

    /// Whether the wait `rootsWaitRequest` started is still on.
    pub fn waitingForRoots(self: *const Protocol) bool {
        return self.roots_wait_id != null;
    }

    /// The wait is over (answered or timed out): no call waits again.
    pub fn endRootsWait(self: *Protocol) void {
        self.roots_waited = true;
        self.roots_wait_id = null;
    }

    fn request(self: *Protocol, arena: Allocator, id: json.Value, method: []const u8, params: json.Value, idle: ?Request.Idle) Allocator.Error!?[]u8 {
        if (params != .object) return try errorMessage(arena, id, .invalid_params, "Invalid params", null);
        // The era: a modern request names its version in _meta.
        const meta: ?json.ObjectMap = if (params.object.get("_meta")) |m| (if (m == .object) m.object else null) else null;
        const modern_requested: ?[]const u8 = if (meta) |m| (if (m.get("io.modelcontextprotocol/protocolVersion")) |v| (if (v == .string) v.string else null) else null) else null;

        if (std.mem.eql(u8, method, "initialize")) return try self.initialize(arena, id, params.object);
        if (modern_requested) |version| {
            if (!isSupported(version)) return try unsupportedVersion(arena, id, version);
            if (meta.?.get("io.modelcontextprotocol/clientCapabilities") == null) {
                return try errorMessage(arena, id, .invalid_params, "Missing required _meta field: io.modelcontextprotocol/clientCapabilities", null);
            }
        }
        const modern = modern_requested != null;
        if (std.mem.eql(u8, method, "server/discover")) return try self.discover(arena, id);
        if (std.mem.eql(u8, method, "ping")) return try resultMessage(arena, id, if (modern) "{\"resultType\":\"complete\"}" else "{}");
        if (std.mem.eql(u8, method, "tools/list")) return try self.toolsList(arena, id, modern);
        if (std.mem.eql(u8, method, "tools/call")) return self.toolsCall(arena, id, params.object, modern, idle);
        if (self.handler.resources) |its| if (try self.resourcesRequest(arena, id, method, params.object, modern, its)) |answer| return answer;
        return try errorMessage(arena, id, .method_not_found, "Method not found", null);
    }

    /// The methods for resources, each in the versions that have it. Null: `method` is none of them.
    fn resourcesRequest(self: *Protocol, arena: Allocator, id: json.Value, method: []const u8, params: json.ObjectMap, modern: bool, its: Resources) Allocator.Error!?[]u8 {
        // "MUST NOT vary per-connection", and is another one with the next page: nothing to keep.
        const around: [2][]const u8 = if (modern) .{ "\"resultType\":\"complete\",", ",\"ttlMs\":0,\"cacheScope\":\"private\"" } else .{ "", "" };
        const lists = [_]struct { method: []const u8, member: []const u8, get: *const fn (context: *anyopaque, arena: Allocator) anyerror![]const u8 }{
            .{ .method = "resources/list", .member = "resources", .get = its.list },
            .{ .method = "resources/templates/list", .member = "resourceTemplates", .get = its.templates },
        };
        for (lists) |list| if (std.mem.eql(u8, method, list.method)) {
            const array = list.get(its.context, arena) catch |err| return try failure(arena, id, err);
            // Who has asked for the list hears when it is another one.
            if (list.get == its.list) if (self.subscriber) |subscriber| its.subscribe(its.context, subscriber, null) catch {};
            return try resultMessage(arena, id, try std.fmt.allocPrint(arena, "{{{s}\"{s}\":{s}{s}}}", .{ around[0], list.member, array, around[1] }));
        };
        if (modern and std.mem.eql(u8, method, "subscriptions/listen")) {
            const listens = self.listens orelse return null;
            return try listens.begin(arena, id, params, its);
        }
        const reads = std.mem.eql(u8, method, "resources/read");
        const subscribes = !modern and std.mem.eql(u8, method, "resources/subscribe");
        const unsubscribes = !modern and std.mem.eql(u8, method, "resources/unsubscribe");
        if (!reads and !subscribes and !unsubscribes) return null;
        const uri = switch (params.get("uri") orelse .null) {
            .string => |text| text,
            else => return try errorMessage(arena, id, .invalid_params, "Invalid params: uri must be a string", null),
        };
        if (reads) {
            const contents = (its.read(its.context, arena, uri) catch |err| return try failure(arena, id, err)) orelse return try notFound(arena, id, uri, modern);
            return try resultMessage(arena, id, try std.fmt.allocPrint(arena, "{{{s}\"contents\":{s}{s}}}", .{ around[0], contents, around[1] }));
        }
        const subscriber = self.subscriber orelse return try errorMessage(arena, id, .invalid_request, "A subscription needs a session", null);
        if (unsubscribes) its.unsubscribe(its.context, subscriber, uri) else its.subscribe(its.context, subscriber, uri) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NoSuchResource => return try notFound(arena, id, uri, modern),
            error.TooMany => return try errorMessage(arena, id, .invalid_params, too_many, null),
        };
        return try resultMessage(arena, id, "{}");
    }

    const too_many = std.fmt.comptimePrint("{d} resources are the most that one client can subscribe to", .{feed.most_resources});

    fn notFound(arena: Allocator, id: json.Value, uri: []const u8, modern: bool) Allocator.Error![]u8 {
        const data = json.Stringify.valueAlloc(arena, .{ .uri = uri }, .{}) catch return error.OutOfMemory;
        return errorMessage(arena, id, if (modern) .invalid_params else .resource_not_found, "Resource not found", data);
    }

    /// The resource is there, and cannot be read now.
    fn failure(arena: Allocator, id: json.Value, err: anyerror) Allocator.Error![]u8 {
        const why = switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DialogOpen => "A dialog holds the page: answer it with handle_dialog",
            error.PageCrashed => "The page crashed: reload it with navigate_page",
            error.PageClosed => "The page was closed",
            error.Timeout => "The page did not answer",
            else => try std.fmt.allocPrint(arena, "{t}", .{err}),
        };
        return errorMessage(arena, id, .internal_error, why, null);
    }

    /// Legacy `initialize`: the requested version when supported, else the
    /// latest legacy one (a modern client never sends it).
    fn initialize(self: *Protocol, arena: Allocator, id: json.Value, params: json.ObjectMap) Allocator.Error![]u8 {
        const requested: []const u8 = if (params.get("protocolVersion")) |v| (if (v == .string) v.string else "") else "";
        const version = if (requested.len != 0 and isSupported(requested) and !std.mem.eql(u8, requested, modern_version)) requested else latest_legacy_version;
        self.negotiated = version;
        // getClientCapabilities()?.roots.
        if (params.get("capabilities")) |caps| if (caps == .object) {
            if (caps.object.get("roots")) |r| self.client_roots = r != .null;
        };
        var out: std.Io.Writer.Allocating = .init(arena);
        const w = &out.writer;
        w.writeAll("{\"protocolVersion\":") catch return error.OutOfMemory;
        writeString(w, version) catch return error.OutOfMemory;
        w.print(",\"capabilities\":{s},\"serverInfo\":", .{self.capabilities()}) catch return error.OutOfMemory;
        self.writeInfo(w) catch return error.OutOfMemory;
        w.writeAll("}") catch return error.OutOfMemory;
        return resultMessage(arena, id, out.written());
    }

    /// 2026-07-28 `server/discover`.
    fn discover(self: *Protocol, arena: Allocator, id: json.Value) Allocator.Error![]u8 {
        var out: std.Io.Writer.Allocating = .init(arena);
        const w = &out.writer;
        w.writeAll("{\"resultType\":\"complete\",\"supportedVersions\":[") catch return error.OutOfMemory;
        for (supported_versions, 0..) |v, i| {
            if (i != 0) w.writeAll(",") catch return error.OutOfMemory;
            writeString(w, v) catch return error.OutOfMemory;
        }
        w.print("],\"capabilities\":{s},\"_meta\":{{\"io.modelcontextprotocol/serverInfo\":", .{self.capabilities()}) catch return error.OutOfMemory;
        self.writeInfo(w) catch return error.OutOfMemory;
        w.writeAll("},\"ttlMs\":3600000,\"cacheScope\":\"public\"}") catch return error.OutOfMemory;
        return resultMessage(arena, id, out.written());
    }

    fn toolsList(self: *Protocol, arena: Allocator, id: json.Value, modern: bool) Allocator.Error![]u8 {
        // What a server has compiled in fails for memory alone.
        const tools = self.handler.list(self.handler.context) catch return error.OutOfMemory;
        const body = if (modern)
            try std.fmt.allocPrint(arena, "{{\"resultType\":\"complete\",\"tools\":{s},\"ttlMs\":300000,\"cacheScope\":\"public\"}}", .{tools})
        else
            try std.fmt.allocPrint(arena, "{{\"tools\":{s}}}", .{tools});
        return resultMessage(arena, id, body);
    }

    /// The answer of a tool that had not the memory for what it was asked.
    const no_memory_left: ToolResult = .{ .content = &.{.{ .text = "Error: There is not enough memory for this." }}, .is_error = true };

    fn toolsCall(self: *Protocol, arena: Allocator, id: json.Value, params: json.ObjectMap, modern: bool, idle: ?Request.Idle) Allocator.Error!?[]u8 {
        const name_value = params.get("name") orelse return try errorMessage(arena, id, .invalid_params, "Invalid params: name is required", null);
        if (name_value != .string) return try errorMessage(arena, id, .invalid_params, "Invalid params: name must be a string", null);
        const arguments: json.Value = params.get("arguments") orelse .{ .object = .empty };
        if (arguments != .object) return try errorMessage(arena, id, .invalid_params, "Invalid params: arguments must be an object", null);
        var served: Request = .{ .id = id, .idle = idle, .next = self.serving };
        self.serving = &served;
        defer {
            // Others may have come and gone since.
            var link = &self.serving;
            while (link.*.? != &served) link = &link.*.?.next;
            link.* = served.next;
        }
        const result = self.handler.call(self.handler.context, arena, name_value.string, arguments, &served) catch |err| switch (err) {
            // What it had goes with this call, and the next one has it again. The server goes on (GitHub #1870).
            error.OutOfMemory => no_memory_left,
            error.Cancelled => return null,
            // A failure the tool did not turn into its own error text: an
            // execution error the model can read.
            else => ToolResult{ .content = try arena.dupe(Content, &.{.{ .text = try std.fmt.allocPrint(arena, "Error: {t}", .{err}) }}), .is_error = true },
        } orelse {
            // chrome-devtools-mcp's tools/call handler and ToolHandler.handle
            // (viaMcp): InvalidParams, "not found" or "disabled".
            const off = if (self.handler.disabled) |f| f(self.handler.context, name_value.string) else false;
            const message = try std.fmt.allocPrint(arena, "Tool {s} {s}", .{ name_value.string, if (off) "disabled" else "not found" });
            return try errorMessage(arena, id, .invalid_params, message, null);
        };
        if (served.cancelled) return null;
        var out: std.Io.Writer.Allocating = .init(arena);
        writeToolResult(arena, &out.writer, result, modern) catch return error.OutOfMemory;
        return try resultMessage(arena, id, out.written());
    }

    fn capabilities(self: *const Protocol) []const u8 {
        return if (self.handler.resources == null) "{\"tools\":{\"listChanged\":false}}" else "{\"tools\":{\"listChanged\":false},\"resources\":{\"subscribe\":true,\"listChanged\":true}}";
    }

    fn writeInfo(self: *const Protocol, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll("{\"name\":");
        try writeString(w, self.info.name);
        try w.writeAll(",\"version\":");
        try writeString(w, self.info.version);
        try w.writeAll("}");
    }
};

/// The `subscriptions/listen` requests that go on over one channel (2026-07-28 basic/patterns/subscriptions).
pub const Listens = struct {
    allocator: Allocator,
    list: std.ArrayList(*feed.Subscriber) = .empty,

    const most = 32;

    /// Begin one: what is answered is `notifications/subscriptions/acknowledged`, "the first message carrying the subscription's ID", with
    /// "the subset the server agreed to honor". The request itself is answered when the server ends it.
    fn begin(self: *Listens, arena: Allocator, id: json.Value, params: json.ObjectMap, its: Resources) Allocator.Error![]u8 {
        if (self.list.items.len == most) return errorMessage(arena, id, .invalid_params, std.fmt.comptimePrint("{d} subscriptions are open already", .{most}), null);
        try self.list.ensureUnusedCapacity(self.allocator, 1);
        const subscriber = try self.allocator.create(feed.Subscriber);
        errdefer self.allocator.destroy(subscriber);
        const acknowledged = try listen(self.allocator, arena, id, params, its, subscriber);
        self.list.appendAssumeCapacity(subscriber);
        return acknowledged;
    }

    /// The one of the request `id` is taken back, if there is one.
    fn end(self: *Listens, its: Resources, id: json.Value) void {
        const text = json_value.text(self.allocator, id, .compact) catch return;
        defer self.allocator.free(text);
        for (self.list.items, 0..) |subscriber, i| if (std.mem.eql(u8, subscriber.id.?, text)) {
            _ = self.list.orderedRemove(i);
            its.drop(its.context, subscriber);
            subscriber.deinit();
            self.allocator.destroy(subscriber);
            return;
        };
    }

    pub fn deinit(self: *Listens, its: ?Resources) void {
        for (self.list.items) |subscriber| {
            its.?.drop(its.?.context, subscriber);
            subscriber.deinit();
            self.allocator.destroy(subscriber);
        }
        self.list.deinit(self.allocator);
    }
};

/// Make `subscriber` the listen request `id`: what it asks for that there is, and the notification that says so.
pub fn listen(allocator: Allocator, arena: Allocator, id: json.Value, params: json.ObjectMap, its: Resources, subscriber: *feed.Subscriber) Allocator.Error![]u8 {
    subscriber.* = .{ .allocator = allocator, .id = try json_value.text(allocator, id, .compact) };
    errdefer {
        its.drop(its.context, subscriber);
        subscriber.deinit();
    }
    const asked: json.ObjectMap = switch (params.get("notifications") orelse .null) {
        .object => |object| object,
        else => .empty,
    };
    var honored: json.ObjectMap = .empty;
    if (asked.get("resourcesListChanged")) |on| if (on == .bool and on.bool) {
        its.subscribe(its.context, subscriber, null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // (Of addresses.)
            error.NoSuchResource, error.TooMany => invariant.unexpected(err, @src()),
        };
        try honored.put(arena, "resourcesListChanged", .{ .bool = true });
    };
    if (asked.get("resourceSubscriptions")) |uris| if (uris == .array) {
        var there: json.Array = .init(arena);
        for (uris.array.items) |uri| if (uri == .string) {
            its.subscribe(its.context, subscriber, uri.string) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.NoSuchResource, error.TooMany => continue,
            };
            try there.append(uri);
        };
        try honored.put(arena, "resourceSubscriptions", .{ .array = there });
    };
    const notifications = json_value.text(arena, .{ .object = honored }, .compact) catch return error.OutOfMemory;
    return std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"method\":\"notifications/subscriptions/acknowledged\",\"params\":{{\"_meta\":{{\"io.modelcontextprotocol/subscriptionId\":{s}}},\"notifications\":{s}}}}}", .{ subscriber.id.?, notifications });
}

/// The answer to a listen request, by which the server says that it ends it.
pub fn listenEnded(arena: Allocator, subscriber: *const feed.Subscriber) Allocator.Error![]u8 {
    const id = subscriber.id.?;
    return std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"resultType\":\"complete\",\"_meta\":{{\"io.modelcontextprotocol/subscriptionId\":{s}}}}}}}", .{ id, id });
}

pub fn isSupported(version: []const u8) bool {
    for (supported_versions) |v| if (std.mem.eql(u8, v, version)) return true;
    return false;
}

pub fn unsupportedVersion(arena: Allocator, id: json.Value, requested: []const u8) Allocator.Error![]u8 {
    var data: std.Io.Writer.Allocating = .init(arena);
    const w = &data.writer;
    w.writeAll("{\"supported\":[") catch return error.OutOfMemory;
    for (supported_versions, 0..) |v, i| {
        if (i != 0) w.writeAll(",") catch return error.OutOfMemory;
        writeString(w, v) catch return error.OutOfMemory;
    }
    w.writeAll("],\"requested\":") catch return error.OutOfMemory;
    writeString(w, requested) catch return error.OutOfMemory;
    w.writeAll("}") catch return error.OutOfMemory;
    return errorMessage(arena, id, .unsupported_protocol_version, "Unsupported protocol version", data.written());
}

/// A tool result's JSON: `content` (and `isError` when set; `resultType`
/// in the modern era).
pub fn writeToolResult(arena: Allocator, w: *std.Io.Writer, result: ToolResult, modern: bool) (Allocator.Error || std.Io.Writer.Error)!void {
    try w.writeAll("{");
    if (modern) try w.writeAll("\"resultType\":\"complete\",");
    try w.writeAll("\"content\":[");
    for (result.content, 0..) |item, i| {
        if (i != 0) try w.writeAll(",");
        switch (item) {
            .text => |t| {
                try w.writeAll("{\"type\":\"text\",\"text\":");
                try writeString(w, t);
                try w.writeAll("}");
            },
            .image => |img| {
                try w.writeAll("{\"type\":\"image\",\"data\":");
                try writeString(w, img.data);
                try w.writeAll(",\"mimeType\":");
                try writeString(w, img.mime_type);
                try w.writeAll("}");
            },
        }
    }
    try w.writeAll("]");
    if (result.is_error) try w.writeAll(",\"isError\":true");
    if (result.structured) |value| {
        try w.writeAll(",\"structuredContent\":");
        try json_value.write(arena, w, value, .compact);
    }
    if (result.meta) |value| {
        try w.writeAll(",\"_meta\":");
        try json_value.write(arena, w, value, .compact);
    }
    try w.writeAll("}");
}

/// JSON-RPC 2.0, section 4: an id "MUST contain a String, Number, or NULL value
/// if included".
fn isId(id: json.Value) bool {
    return switch (id) {
        .string, .integer, .float, .number_string, .null => true,
        .bool, .array, .object => false,
    };
}

/// The tools/call that `text` is, if it is one: whose, and of which version.
pub fn toolCalled(arena: Allocator, text: []const u8) ?struct { id: json.Value, tool: []const u8, modern: bool } {
    const parsed = json_reader.parse(arena, text) catch return null;
    if (parsed != .object) return null;
    const method = parsed.object.get("method") orelse return null;
    if (method != .string or !std.mem.eql(u8, method.string, "tools/call")) return null;
    const params = parsed.object.get("params") orelse return null;
    if (params != .object) return null;
    const name = params.object.get("name") orelse return null;
    if (name != .string) return null;
    const meta: json.Value = params.object.get("_meta") orelse .null;
    const modern = meta == .object and meta.object.get("io.modelcontextprotocol/protocolVersion") != null;
    return .{ .id = parsed.object.get("id") orelse return null, .tool = name.string, .modern = modern };
}

/// Whether two ids are one: a String, or a Number.
fn sameId(a: json.Value, b: json.Value) bool {
    return switch (a) {
        .string => |text| b == .string and std.mem.eql(u8, text, b.string),
        .integer => |number| b == .integer and number == b.integer,
        .float => |number| b == .float and number == b.float,
        else => false,
    };
}

/// A message's `id`; null for what is none (section 5: "If there was an error in
/// detecting the id in the Request object (e.g. Parse error/Invalid Request), it
/// MUST be Null").
fn writeId(arena: Allocator, w: *std.Io.Writer, id: json.Value) Allocator.Error!void {
    json_value.write(arena, w, if (isId(id)) id else .null, .compact) catch return error.OutOfMemory;
}

/// `{"jsonrpc":"2.0","id":<id>,"result":<result_json>}`.
pub fn resultMessage(arena: Allocator, id: json.Value, result_json: []const u8) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"jsonrpc\":\"2.0\",\"id\":") catch return error.OutOfMemory;
    try writeId(arena, w, id);
    w.writeAll(",\"result\":") catch return error.OutOfMemory;
    w.writeAll(result_json) catch return error.OutOfMemory;
    w.writeAll("}") catch return error.OutOfMemory;
    return out.written();
}

/// `{"jsonrpc":"2.0","id":<id>,"error":{"code":..,"message":..,"data":..}}`.
pub fn errorMessage(arena: Allocator, id: json.Value, code: Code, message: []const u8, data_json: ?[]const u8) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"jsonrpc\":\"2.0\",\"id\":") catch return error.OutOfMemory;
    try writeId(arena, w, id);
    w.print(",\"error\":{{\"code\":{d},\"message\":", .{@backingInt(code)}) catch return error.OutOfMemory;
    writeString(w, message) catch return error.OutOfMemory;
    if (data_json) |d| {
        w.writeAll(",\"data\":") catch return error.OutOfMemory;
        w.writeAll(d) catch return error.OutOfMemory;
    }
    w.writeAll("}}") catch return error.OutOfMemory;
    return out.written();
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;

const Echo = struct {
    fn call(context: *anyopaque, arena: Allocator, name: []const u8, arguments: json.Value, _: *Request) anyerror!?ToolResult {
        _ = context;
        if (!std.mem.eql(u8, name, "echo")) return null;
        const text = if (arguments.object.get("text")) |t| t.string else "";
        if (std.mem.eql(u8, text, "fail")) return error.SomethingBroke;
        return .{ .content = try arena.dupe(Content, &.{.{ .text = text }}) };
    }

    fn list(_: *anyopaque) anyerror![]const u8 {
        return "[{\"name\":\"echo\",\"inputSchema\":{\"type\":\"object\"}}]";
    }
};

/// A fixture server. Its version is one no Crane release has soon (9.8.7,
/// tools/lint_version_literals.zig's fixture convention): the protocol
/// states whatever its host gives it, and Crane's own is
/// server.zig's `server_version`.
fn testProtocol(dummy: *u8) Protocol {
    return .{
        .handler = .{ .context = dummy, .list = Echo.list, .call = Echo.call },
        .info = .{ .name = "crane", .version = "9.8.7" },
    };
}

test "legacy: initialize answers the requested supported version, else the latest legacy one; the notification is not answered" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var dummy: u8 = 0;
    var p = testProtocol(&dummy);
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"tools\":{\"listChanged\":false}},\"serverInfo\":{\"name\":\"crane\",\"version\":\"9.8.7\"}}}",
        (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{}}}")).?,
    );
    const other = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":\"a\",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\"}}")).?;
    try testing.expect(std.mem.indexOf(u8, other, "\"protocolVersion\":\"2025-11-25\"") != null);
    try testing.expect(std.mem.indexOf(u8, other, "\"id\":\"a\"") != null);
    try testing.expectEqual(@as(?[]u8, null), try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"));
    try testing.expect(p.initialized);
}

test "tools/list and tools/call, legacy and modern; an unknown tool is a JSON-RPC error, a failing one a result with isError" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var dummy: u8 = 0;
    var p = testProtocol(&dummy);
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"echo\",\"inputSchema\":{\"type\":\"object\"}}]}}",
        (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}")).?,
    );
    const meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}";
    const modern_list = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}")).?;
    try testing.expect(std.mem.indexOf(u8, modern_list, "\"resultType\":\"complete\"") != null);
    try testing.expect(std.mem.indexOf(u8, modern_list, "\"cacheScope\":\"public\"") != null);
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"hi\"}]}}",
        (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"hi\"}}}")).?,
    );
    const failed = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"fail\"}}}")).?;
    try testing.expect(std.mem.indexOf(u8, failed, "\"isError\":true") != null);
    const unknown = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}")).?;
    try testing.expect(std.mem.indexOf(u8, unknown, "\"code\":-32602") != null);
    try testing.expect(std.mem.indexOf(u8, unknown, "Tool nope not found") != null);
}

test "modern: server/discover; an unsupported version is -32022 naming the supported ones; missing client capabilities -32602; unknown methods -32601; bad JSON -32700" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var dummy: u8 = 0;
    var p = testProtocol(&dummy);
    const discover = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/discover\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}")).?;
    try testing.expect(std.mem.indexOf(u8, discover, "\"supportedVersions\":[\"2026-07-28\",\"2025-11-25\"") != null);
    try testing.expect(std.mem.indexOf(u8, discover, "\"io.modelcontextprotocol/serverInfo\":{\"name\":\"crane\"") != null);
    const bad_version = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"1900-01-01\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}")).?;
    try testing.expect(std.mem.indexOf(u8, bad_version, "\"code\":-32022") != null);
    try testing.expect(std.mem.indexOf(u8, bad_version, "\"requested\":\"1900-01-01\"") != null);
    const no_caps = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"}}}")).?;
    try testing.expect(std.mem.indexOf(u8, no_caps, "\"code\":-32602") != null);
    try testing.expect(std.mem.indexOf(u8, (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"resources/list\"}")).?, "\"code\":-32601") != null);
    try testing.expect(std.mem.indexOf(u8, (try p.handle(arena, "{not json")).?, "\"code\":-32700") != null);
}

test "roots: asked for once initialized when the client offers them, again on list_changed; an answer sets them; the first tool call waits once" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var dummy: u8 = 0;
    var p = testProtocol(&dummy);
    const Seen = struct {
        count: usize = 0,
        first: [64]u8 = undefined,
        first_len: usize = 0,
        fn set(context: *anyopaque, roots: []const RootEntry) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.count = roots.len;
            if (roots.len > 0) {
                self.first_len = @min(roots[0].uri.len, self.first.len);
                @memcpy(self.first[0..self.first_len], roots[0].uri[0..self.first_len]);
            }
        }
    };
    var seen: Seen = .{};
    p.roots = .{ .context = &seen, .set = Seen.set };
    _ = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"roots\":{\"listChanged\":true}}}}")).?;
    try testing.expect(p.client_roots);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"roots/list\"}", (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")).?);
    // A tool call before the answer waits, on a request of its own.
    const call = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{}}}";
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"roots/list\"}", (try p.rootsWaitRequest(arena, call)).?);
    try testing.expect(p.waitingForRoots());
    try testing.expectEqual(@as(?[]u8, null), try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"roots\":[{\"uri\":\"file:///work\",\"name\":\"work\"}]}}"));
    try testing.expect(!p.waitingForRoots());
    try testing.expectEqual(@as(usize, 1), seen.count);
    try testing.expectEqualStrings("file:///work", seen.first[0..seen.first_len]);
    p.endRootsWait();
    try testing.expectEqual(@as(?[]u8, null), try p.rootsWaitRequest(arena, call));
    // A change asks again; a response to an id it never sent is ignored.
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"roots/list\"}", (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/roots/list_changed\"}")).?);
    try testing.expectEqual(@as(?[]u8, null), try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":77,\"result\":{\"roots\":[]}}"));
    try testing.expectEqual(@as(usize, 1), seen.count);
}

test "roots: a client may have as many as it likes" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var dummy: u8 = 0;
    var p = testProtocol(&dummy);
    const Seen = struct {
        fn set(context: *anyopaque, roots: []const RootEntry) void {
            const last: *u32 = @ptrCast(@alignCast(context));
            for (roots, 0..) |root, i| {
                const number = std.fmt.parseInt(u32, root.uri["file:///".len..], 10) catch return;
                if (number != i) return;
                last.* = number;
            }
        }
    };
    var last: u32 = 0;
    p.roots = .{ .context = &last, .set = Seen.set };
    _ = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"roots\":{}}}}")).?;
    _ = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")).?;
    var answer: std.ArrayList(u8) = .empty;
    try answer.appendSlice(arena, "{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{\"roots\":[");
    for (0..70) |i| try answer.print(arena, "{s}{{\"uri\":\"file:///{d}\"}}", .{ if (i == 0) "" else ",", i });
    try answer.appendSlice(arena, "]}}");
    _ = try p.handle(arena, answer.items);
    try testing.expectEqual(69, last);
}

test "roots: a client that does not offer them is never asked and no call waits" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var dummy: u8 = 0;
    var p = testProtocol(&dummy);
    _ = (try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{}}}")).?;
    try testing.expectEqual(@as(?[]u8, null), try p.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"));
    try testing.expectEqual(@as(?[]u8, null), try p.rootsWaitRequest(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\"}}"));
}
