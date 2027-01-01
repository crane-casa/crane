//! The tools Crane's MCP server offers, by chrome-devtools-mcp's names
//! (design tmp/plans/mcp1-design.md 2.3 and 4), and the dispatch of a
//! tools/call to one: its page resolved from `pageId` (definePageTool under
//! --pageIdRouting, chrome-devtools-mcp's default), its answer assembled by
//! `response.Response`, a failure turned into the error result
//! chrome-devtools-mcp's ToolHandler answers (the message alone, isError).
//!
//! The definitions tools/list answers - names, descriptions, input schemas,
//! annotations - are chrome-devtools-mcp's own, copied (schemas/tools.json,
//! Apache-2.0; see that file's notice), for the tools Crane implements.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json_value = @import("json_value.zig");
const protocol = @import("protocol.zig");
const session_mod = @import("session.zig");
const Session = session_mod.Session;
const Page = session_mod.Page;
const Response = @import("response.zig").Response;
const url_check = @import("url_check.zig");
const validate = @import("validate.zig");
const collectors = @import("collectors.zig");

/// A tool's run: `page` is the one `pageId` named (null for a browser-wide
/// tool). It writes its answer into `response`, or fails with `ctx.fail`.
pub const Run = *const fn (ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void;

pub const Tool = struct {
    name: []const u8,
    /// Takes `pageId` and runs on that page (definePageTool, or a tool that
    /// resolves it itself as evaluate_script does).
    page_tool: bool,
    /// blockedByDialog: refused while the page has a dialog open.
    blocked_by_dialog: bool = false,
    /// The response shows the page's dialog (definePageTool's setPage);
    /// evaluate_script resolves its page without it.
    set_page: bool = true,
    /// It needs nothing of the page that is there: it does not wait for one
    /// that is still on its way as the client comes (pages.awaitStart).
    before_load: bool = false,
    /// verifyFilesSchema: the parameters that name the server's files,
    /// checked against the path policy before the page is resolved.
    files: []const FileParam = &.{},
    /// conditions: ['memoryDebugging'] — offered only when `--memoryDebugging`
    /// is enabled.
    memory_debugging: bool = false,
    /// category: networkMocks — offered only when `--categoryNetworkMocks` is
    /// enabled.
    category_network_mocks: bool = false,
    /// category: thirdParty — offered only when
    /// `--categoryExperimentalThirdParty` is enabled.
    category_experimental_third_party: bool = false,
    /// conditions: ['experimentalVision'] — offered only when
    /// `--experimentalVision` is enabled.
    experimental_vision: bool = false,
    /// category: webauthn — offered only when `--categoryWebauthn` is
    /// enabled (configure_webauthn).
    category_webauthn: bool = false,
    /// conditions: ['slim'] — offered ONLY in `--slim` mode.
    slim: bool = false,
    /// conditions: ['javascriptEvaluation'] — offered only while
    /// `--javascriptEvaluation` is on (its default): evaluate_script,
    /// set_logpoints, slim evaluate.
    javascript_evaluation: bool = false,
    /// A Crane addition, not a chrome-devtools-mcp tool: its definition is
    /// Crane's own (schemas/crane.json), listed after the copied ones
    /// (GitHub #465: get_page_markdown).
    crane: bool = false,
    /// Its answer has two parts that say the same, the text and
    /// structuredContent (Response.own_members). Of any other tool the text is
    /// the whole answer, unless --experimentalStructuredContent asks for more.
    always_structured: bool = false,
    /// The answer says which downloads began and ended since the last one
    /// (downloads.zig): not where the answer is a document of its own.
    tells_downloads: bool = true,
    /// It rests until something happens (`Session.rest`): others are served
    /// meanwhile, so stdio gives it a thread of its own (server.zig).
    waits: bool = false,
    run: Run,
};

/// Options controlling which tools `listJsonWithOptions` advertises (matching
/// chrome-devtools-mcp's category/condition CLI flags so `server.Options` can
/// forward them directly).
pub const ListOptions = struct {
    memory_debugging: bool = false,
    category_network_mocks: bool = false,
    category_experimental_third_party: bool = false,
    experimental_vision: bool = false,
    slim: bool = false,
    /// `--javascriptEvaluation` (default on).
    javascript_evaluation: bool = true,
    /// `--pageIdRouting` (default on): page tools take `pageId`.
    page_id_routing: bool = true,
    /// `--maxNavigationSaved` (default 3): named in the two
    /// includePreserved* descriptions.
    max_navigation_saved: u32 = 3,
    /// The default-on categories (`--no-category-<name>`).
    categories: Categories = .{},
    /// `--categoryWebauthn`.
    category_webauthn: bool = false,
    /// `--screenshotFormat`: take_screenshot's format default (null: png).
    screenshot_format: ?[]const u8 = null,
    /// `--experimentalStructuredContent`: a tool with an outputSchema promises
    /// by it that its answers have structuredContent.
    structured_content: bool = false,
};

/// chrome-devtools-mcp v1.13.0's default-on tool categories
/// (src/config/category-options.ts: every ToolCategory without
/// offByDefault), each a `--category<Name>` flag whose default is true;
/// `--no-category-<name>` disables the tools whose definition's
/// `annotations.category` names it. The off-by-default categories are flags
/// of their own (category_network_mocks, category_experimental_third_party),
/// or tools Crane does not have (extensions, pwa, webmcp); webauthn is
/// `ListOptions.category_webauthn`.
pub const Categories = struct {
    input: bool = true,
    navigation: bool = true,
    emulation: bool = true,
    performance: bool = true,
    network: bool = true,
    debugging: bool = true,
    memory: bool = true,
    /// Crane's own category (GitHub #465, [ruling md1-1] Q2): the page's
    /// content as Markdown. On by default, as the categories above;
    /// `--no-category-content` turns it off.
    content: bool = true,

    /// Whether the tools of `category` (an `annotations.category` value)
    /// are on: a category this set does not name is decided elsewhere.
    pub fn allows(self: Categories, category: []const u8) bool {
        inline for (@typeInfo(Categories).@"struct".field_names) |name| {
            if (std.mem.eql(u8, category, name)) return @field(self, name);
        }
        return true;
    }

    pub fn all(self: Categories) bool {
        inline for (@typeInfo(Categories).@"struct".field_names) |name| {
            if (!@field(self, name)) return false;
        }
        return true;
    }
};

/// `tool`'s `annotations.category`, read from the copied definition it
/// lists (schemas/tools.json, or slim.json for a slim tool): the
/// definition is the one place it is written. Null when it has none.
pub fn categoryOf(tool: Tool) ?[]const u8 {
    const source = if (tool.crane) @embedFile("schemas/crane.json") else if (tool.slim) @embedFile("schemas/slim.json") else @embedFile("schemas/tools.json");
    var buffer: [128]u8 = undefined;
    const needle = std.fmt.bufPrint(&buffer, "\"name\": \"{s}\"", .{tool.name}) catch return null;
    const at = std.mem.indexOf(u8, source, needle) orelse return null;
    // The definition ends where the next one's name starts.
    const end = std.mem.indexOfPos(u8, source, at + needle.len, "\"name\": \"") orelse source.len;
    const definition = source[at..end];
    const annotations = std.mem.indexOf(u8, definition, "\"annotations\": {") orelse return null;
    const key = "\"category\": \"";
    const start = (std.mem.indexOfPos(u8, definition, annotations, key) orelse return null) + key.len;
    const stop = std.mem.indexOfScalarPos(u8, definition, start, '"') orelse return null;
    return definition[start..stop];
}

/// Whether `tool` is offered under `flags`: ToolHandler's enabled check -
/// the tool's category on and its conditions met (chrome-devtools-mcp
/// v1.13.0 src/ToolHandler.ts #updateStatus). A tool not offered is
/// absent from tools/list, and a call to it is "Tool <name> disabled".
pub fn offered(tool: Tool, flags: ListOptions) bool {
    if (tool.javascript_evaluation and !flags.javascript_evaluation) return false;
    if (flags.slim != tool.slim) return false;
    // getDisabledReason: the category's flag, after the mode check (a
    // category this flag set does not name is one of the flags below).
    if (!flags.categories.all()) {
        if (categoryOf(tool)) |category| if (!flags.categories.allows(category)) return false;
    }
    if (flags.slim) return true;
    if (tool.memory_debugging and !flags.memory_debugging) return false;
    if (tool.category_network_mocks and !flags.category_network_mocks) return false;
    if (tool.category_experimental_third_party and !flags.category_experimental_third_party) return false;
    if (tool.experimental_vision and !flags.experimental_vision) return false;
    if (tool.category_webauthn and !flags.category_webauthn) return false;
    return true;
}

/// A copied definition as the flags make it (the reference builds its
/// schemas from the flags): --no-javascript-evaluation drops navigate_page's
/// initScript (src/tools/pages.ts); --no-page-id-routing drops a page tool's
/// pageId (src/tools/ToolDefinition.ts definePageTool, script.ts); the
/// includePreserved* descriptions name --maxNavigationSaved
/// (src/tools/console.ts, network.ts). evaluate_script gets the one parameter
/// Crane adds to a copied tool, its `timeout` (GitHub #708). A tool has its
/// outputSchema where its answers have structuredContent. Mutates `definition`
/// in place.
fn adjustDefinition(arena: Allocator, definition: *std.json.Value, tool: Tool, flags: ListOptions) !void {
    if (!flags.structured_content and !tool.always_structured) _ = definition.object.orderedRemove("outputSchema");
    const schema = definition.object.getPtr("inputSchema") orelse return;
    if (schema.* != .object) return;
    const properties = schema.object.getPtr("properties") orelse return;
    if (properties.* != .object) return;
    if (!flags.javascript_evaluation and std.mem.eql(u8, tool.name, "navigate_page")) {
        _ = properties.object.orderedRemove("initScript");
    }
    if (std.mem.eql(u8, tool.name, "evaluate_script")) {
        // The other tools' timeoutSchema, with what it bounds here.
        var timeout: std.json.ObjectMap = .empty;
        try timeout.put(arena, "description", .{ .string = "Maximum time in milliseconds for the whole evaluation, including the wait for a promise it returns. A script still running then is stopped. If set to 0, the default timeout will be used." });
        try timeout.put(arena, "type", .{ .string = "integer" });
        try timeout.put(arena, "minimum", .{ .integer = -9007199254740991 });
        try timeout.put(arena, "maximum", .{ .integer = 9007199254740991 });
        // The copied map belongs to the parse's arena: a grown copy of it
        // takes its place.
        var grown = try properties.object.clone(arena);
        try grown.put(arena, "timeout", .{ .object = timeout });
        properties.* = .{ .object = grown };
    }
    if (!flags.page_id_routing and tool.page_tool) {
        _ = properties.object.orderedRemove("pageId");
        if (schema.object.getPtr("required")) |required| if (required.* == .array) {
            var i: usize = 0;
            while (i < required.array.items.len) {
                const item = required.array.items[i];
                if (item == .string and std.mem.eql(u8, item.string, "pageId")) {
                    _ = required.array.orderedRemove(i);
                } else i += 1;
            }
            // zod's JSON Schema leaves `required` out when nothing is.
            if (required.array.items.len == 0) _ = schema.object.orderedRemove("required");
        };
    }
    // take_screenshot's format (src/tools/screenshot.ts): `defaultFormat =
    // screenshotFormat ?? 'png'` is the schema's default and its
    // description's last word.
    if (flags.screenshot_format) |format| if (std.mem.eql(u8, tool.name, "take_screenshot")) {
        if (properties.object.getPtr("format")) |prop| if (prop.* == .object) {
            // Both members are in the copied definition: replaced in place
            // (the map belongs to the parse's arena).
            if (prop.object.getPtr("default")) |default| default.* = .{ .string = format };
            if (prop.object.getPtr("description")) |description| description.* = .{ .string = try std.fmt.allocPrint(arena, "Type of format to save the screenshot as. Default is \"{s}\"", .{format}) };
        };
    };
    if (flags.max_navigation_saved != collectors.default_max_navigations) {
        for ([_][]const u8{ "includePreservedMessages", "includePreservedRequests" }) |param| {
            const prop = properties.object.getPtr(param) orelse continue;
            if (prop.* != .object) continue;
            const description = prop.object.getPtr("description") orelse continue;
            if (description.* != .string) continue;
            const old = "over the last 3 navigations.";
            if (std.mem.indexOf(u8, description.string, old)) |at| {
                description.string = try std.fmt.allocPrint(arena, "{s}over the last {d} navigations.{s}", .{ description.string[0..at], flags.max_navigation_saved, description.string[at + old.len ..] });
            }
        }
    }
}

/// One verifyFilesSchema entry. Crane's browser is always local (it is this
/// process), so `{local: true}` and `true` alike are checked.
pub const FileParam = struct {
    name: []const u8,
    /// allowUrl: an http(s) or ws(s) URL passes unchanged.
    allow_url: bool = false,
};

/// One call's context.
pub const Context = struct {
    session: *Session,
    arena: Allocator,
    /// The server's validateUrl options (its flags).
    url_options: url_check.Options = .{},
    /// The client's request, for a tool that waits.
    request: *protocol.Request,
    /// How long a page has to answer when it is asked for a text or an
    /// element: less for a tool that looks again and again, since others wait
    /// for the lock meanwhile.
    look_timeout_ms: u32 = session_mod.command_timeout_ms,
    /// The page did not answer in that time: what was looked for may be there.
    unanswered: bool = false,
    /// The message `fail` set.
    failure: ?[]const u8 = null,
    /// The call's last snapshot as structuredContent's `snapshot`
    /// (SnapshotFormatter.toJSON; tools/snapshot.zig capture), when the
    /// flag is on.
    snapshot_json: ?std.json.Value = null,
    /// `failPlain`: the failure is McpResponse.handle's own (a lookup it
    /// makes, as of an attached message or request), which ToolHandler
    /// answers as the message alone; a tool's own error is the response with
    /// "Error: <message>" last.
    plain: bool = false,

    /// The page that is this call's alone (`use`).
    used: ?*Page = null,

    /// `page` is this call's alone from here on: a tool of another client's that works on it goes first. (One client's come one
    /// after the other. A tool that `waits` takes no page.) It may be closed by then.
    pub fn use(self: *Context, page: *Page) !void {
        if (self.used == page) return;
        self.letGo();
        page.held += 1;
        errdefer page.held -= 1;
        while (page.in_use) {
            if (self.request.cancelled) return error.Cancelled;
            try self.session.pause(std.math.maxInt(u64));
        }
        page.in_use = true;
        self.used = page;
    }

    fn letGo(self: *Context) void {
        const page = self.used orelse return;
        self.used = null;
        page.in_use = false;
        page.held -= 1;
    }

    /// End the tool with an error the response reports ("Error: ...").
    pub fn fail(self: *Context, comptime format: []const u8, args: anytype) error{ToolFailed} {
        self.failure = std.fmt.allocPrint(self.arena, format, args) catch "Error";
        return error.ToolFailed;
    }

    /// End the tool with the message alone as its error result (ToolHandler's
    /// errorResult: a failure of the response's own handling).
    pub fn failPlain(self: *Context, comptime format: []const u8, args: anytype) error{ToolFailed} {
        self.plain = true;
        return self.fail(format, args);
    }
};

const pages = @import("tools/pages.zig");
const console_tools = @import("tools/console.zig");
const script = @import("tools/script.zig");
const network_tools = @import("tools/network.zig");
const input_tools = @import("tools/input.zig");
const snapshot_tools = @import("tools/snapshot.zig");
const emulation_tools = @import("tools/emulation.zig");
const logpoint_tools = @import("tools/logpoints.zig");
const memory_tools = @import("tools/memory.zig");
const css_tools = @import("tools/css.zig");
const renderer_tools = @import("tools/renderer.zig");
const performance_tools = @import("tools/performance.zig");
const third_party_tools = @import("tools/third_party.zig");
const webauthn_tools = @import("tools/webauthn.zig");
const slim_tools = @import("tools/slim.zig");
const content_tools = @import("tools/content.zig");
const download_tools = @import("tools/downloads.zig");
const event_tools = @import("tools/events.zig");
const logpoints = @import("logpoints.zig");

/// Every tool Crane offers (tools/list orders them as the copied
/// definitions do).
pub const all: []const Tool = &(pages.list ++ console_tools.list ++ script.list ++ network_tools.list ++ input_tools.list ++ snapshot_tools.list ++ emulation_tools.list ++ logpoint_tools.list ++ memory_tools.list ++ css_tools.list ++ renderer_tools.list ++ performance_tools.list ++ third_party_tools.list ++ webauthn_tools.list ++ slim_tools.list ++ event_tools.list ++ content_tools.list ++ download_tools.list);

/// The tools/list JSON array for `all` with default flags (memoryDebugging off).
pub fn listJson(allocator: Allocator) ![]u8 {
    return listJsonWithOptions(allocator, .{});
}

/// The tools/list JSON array for `all`, including `--memoryDebugging` tools
/// when `memory_debugging` is true.
pub fn listJsonWith(allocator: Allocator, memory_debugging: bool) ![]u8 {
    return listJsonWithOptions(allocator, .{ .memory_debugging = memory_debugging });
}

/// The tools/list JSON array for `--slim` mode (`evaluate`, `navigate`,
/// `screenshot` from `schemas/slim.json`).
pub fn listJsonSlim(allocator: Allocator) ![]u8 {
    return listSlimWith(allocator, .{ .slim = true });
}

fn listSlimWith(allocator: Allocator, flags: ListOptions) ![]u8 {
    const copied = @embedFile("schemas/slim.json");
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, copied, .{});
    defer parsed.deinit();
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("[");
    var first = true;
    for (parsed.value.object.get("tools").?.array.items) |definition| {
        const name = definition.object.get("name").?.string;
        const tool = find(name) orelse continue;
        if (!tool.slim or !offered(tool, flags)) continue;
        if (!first) try w.writeAll(",");
        first = false;
        try std.json.Stringify.value(definition, .{}, w);
    }
    try w.writeAll("]");
    return out.toOwnedSlice();
}

/// The tools/list JSON array for `all` under `options`.
pub fn listJsonWithOptions(allocator: Allocator, options: ListOptions) ![]u8 {
    if (options.slim) return listSlimWith(allocator, options);
    const copied = @embedFile("schemas/tools.json");
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, copied, .{});
    defer parsed.deinit();
    var adjust_arena = std.heap.ArenaAllocator.init(allocator);
    defer adjust_arena.deinit();
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("[");
    var first = true;
    for (parsed.value.object.get("tools").?.array.items) |*definition| {
        const name = definition.object.get("name").?.string;
        const tool = find(name) orelse continue;
        if (!offered(tool, options)) continue;
        try adjustDefinition(adjust_arena.allocator(), definition, tool, options);
        if (!first) try w.writeAll(",");
        first = false;
        try std.json.Stringify.value(definition.*, .{}, w);
    }
    // Crane's own tools, after chrome-devtools-mcp's (GitHub #465).
    const crane_parsed = try std.json.parseFromSlice(std.json.Value, allocator, @embedFile("schemas/crane.json"), .{});
    defer crane_parsed.deinit();
    for (crane_parsed.value.object.get("tools").?.array.items) |*definition| {
        const name = definition.object.get("name").?.string;
        const tool = find(name) orelse continue;
        if (!offered(tool, options)) continue;
        try adjustDefinition(adjust_arena.allocator(), definition, tool, options);
        if (!first) try w.writeAll(",");
        first = false;
        try std.json.Stringify.value(definition.*, .{}, w);
    }
    try w.writeAll("]");
    return out.toOwnedSlice();
}

/// What a server says of its tools, made when a client first asks for them or
/// calls one (`Session.definitions`): ninety kilobytes of JSON are read for it,
/// and a server that waits for its first client has no use for them.
pub const Definitions = struct {
    /// tools/list's array, as JSON text.
    text: []u8,
    /// The same, parsed: the input schemas that each call is checked against.
    parsed: std.json.Parsed(std.json.Value),

    pub fn init(allocator: Allocator, options: ListOptions) !Definitions {
        const text = try listJsonWithOptions(allocator, options);
        errdefer allocator.free(text);
        return .{ .text = text, .parsed = try std.json.parseFromSlice(std.json.Value, allocator, text, .{}) };
    }

    pub fn deinit(self: *Definitions, allocator: Allocator) void {
        self.parsed.deinit();
        allocator.free(self.text);
    }
};

/// protocol.Handler.list.
pub fn list(context: *anyopaque) anyerror![]const u8 {
    const session: *Session = @ptrCast(@alignCast(context));
    return (try session.definitions()).text;
}

/// The tools Crane offers with default flags (chrome-devtools-mcp v1.13.0's
/// 33 defaults minus Chrome-only `lighthouse_audit` = 32): every other copied
/// definition is a category's, a flag's, or Chrome-only (`lighthouse_audit`),
/// so `disabled()` reports `"Tool <name> disabled"` instead of `"not found"`.
const default_tools = [_][]const u8{
    "click",
    "close_page",
    "drag",
    "emulate",
    "evaluate_script",
    "fill",
    "fill_form",
    "get_console_message",
    "get_css_styles",
    "get_network_request",
    "handle_dialog",
    "hover",
    "list_console_messages",
    "list_network_requests",
    "list_pages",
    "navigate_page",
    "new_page",
    "performance_analyze_insight",
    "performance_start_trace",
    "performance_stop_trace",
    "press_key",
    "resize_page",
    "screencast_start",
    "screencast_stop",
    "select_page",
    "set_logpoints",
    "take_heapsnapshot",
    "take_screenshot",
    "take_snapshot",
    "type_text",
    "upload_file",
    "wait_for",
};

/// Handler.disabled: a tool Google's server has but Crane leaves off by
/// default (mock_network's category, the heap tools' flag, slim tools,
/// Chrome products including `lighthouse_audit`).
pub fn disabled(context: *anyopaque, name: []const u8) bool {
    const session: *Session = @ptrCast(@alignCast(context));
    return disabledWith(session.listOptions(), name);
}

/// `disabled` under `flags`: a tool Crane implements but does not offer
/// under them, or one Google's server has and Crane leaves off.
pub fn disabledWith(flags: ListOptions, name: []const u8) bool {
    // A tool Crane implements: disabled exactly when its flags leave it out.
    if (find(name)) |tool| return !offered(tool, flags);
    for (default_tools) |d| if (std.mem.eql(u8, d, name)) return false;
    var buffer: [128]u8 = undefined;
    const needle = std.fmt.bufPrint(&buffer, "\"name\": \"{s}\"", .{name}) catch return false;
    if (std.mem.indexOf(u8, @embedFile("schemas/tools.json"), needle) != null) return true;
    return std.mem.indexOf(u8, @embedFile("schemas/slim.json"), needle) != null;
}

// The tool files whose own tests src-devtools runs (lane core1): Zig
// collects a file's test blocks only when something analyzes its import.
test {
    _ = script;
    _ = console_tools;
    _ = network_tools;
    _ = renderer_tools;
    _ = performance_tools;
    _ = @import("trace_report.zig");
    _ = third_party_tools;
    _ = webauthn_tools;
    _ = slim_tools;
    _ = content_tools;
    _ = download_tools;
    _ = event_tools;
    _ = input_tools;
    _ = @import("heap_snapshot.zig");
    _ = @import("heap_formatter.zig");
    _ = @import("heap_regex.zig");
}

test "categoryOf: every tool's category is its copied definition's annotations.category" {
    for ([_][]const u8{ @embedFile("schemas/tools.json"), @embedFile("schemas/slim.json"), @embedFile("schemas/crane.json") }) |source| {
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, source, .{});
        defer parsed.deinit();
        for (parsed.value.object.get("tools").?.array.items) |definition| {
            const tool = find(definition.object.get("name").?.string) orelse continue;
            const want = definition.object.get("annotations").?.object.get("category").?.string;
            try std.testing.expectEqualStrings(want, categoryOf(tool).?);
        }
    }
}

test "a default-on category turned off disables its tools, slim ones included" {
    const off: Categories = .{ .emulation = false };
    try std.testing.expect(disabledWith(.{ .categories = off }, "emulate"));
    try std.testing.expect(disabledWith(.{ .categories = off }, "resize_page"));
    try std.testing.expect(!disabledWith(.{ .categories = off }, "click"));
    try std.testing.expect(disabledWith(.{ .slim = true, .categories = .{ .debugging = false } }, "evaluate"));
    try std.testing.expect(!disabledWith(.{ .slim = true, .categories = .{ .debugging = false } }, "navigate"));
    try std.testing.expect(disabledWith(.{ .memory_debugging = true, .categories = .{ .memory = false } }, "get_heapsnapshot_summary"));
    try std.testing.expect(disabledWith(.{ .categories = .{ .memory = false } }, "take_heapsnapshot"));
    try std.testing.expect(Categories.allows(.{}, "networkMocks"));
}

test "disabled: a copied tool off by default, not one offered by default or unknown" {
    try std.testing.expect(disabledWith(.{}, "mock_network"));
    try std.testing.expect(disabledWith(.{}, "install_extension"));
    try std.testing.expect(disabledWith(.{}, "lighthouse_audit"));
    try std.testing.expect(disabledWith(.{}, "click_at"));
    try std.testing.expect(disabledWith(.{}, "navigate"));
    try std.testing.expect(!disabledWith(.{}, "take_snapshot"));
    try std.testing.expect(!disabledWith(.{}, "take_screenshot"));
    try std.testing.expect(!disabledWith(.{}, "nope"));
    // A default tool whose condition is off.
    try std.testing.expect(disabledWith(.{ .javascript_evaluation = false }, "evaluate_script"));
    try std.testing.expect(!disabledWith(.{ .category_network_mocks = true }, "mock_network"));
}

/// Whether `message` may be a call to a tool that waits: its name is in it.
pub fn mayWait(message: []const u8) bool {
    for (all) |tool| if (tool.waits and std.mem.indexOf(u8, message, tool.name) != null) return true;
    return false;
}

pub fn find(name: []const u8) ?Tool {
    for (all) |tool| if (std.mem.eql(u8, tool.name, name)) return tool;
    return null;
}

/// What a tool says when its page is closed while it waits for it (GitHub
/// #1346); the next call finds no page.
const page_closed = "The page was closed before the tool was done.";

/// What a tool says of a page that crashed, in the call it crashed in and in
/// every one until it is back (GitHub #831). Crane's own words: Puppeteer's
/// calls on a crashed page wait for its protocol timeout.
fn pageCrashed(arena: Allocator, page: ?*const session_mod.Page) Allocator.Error![]const u8 {
    const advice = " Reload it with navigate_page (type \"reload\"), or open another page.";
    const end: session_mod.End = if (page) |it| it.end else .{};
    return switch (end.why) {
        .out_of_memory => "The page crashed: its script ran out of memory." ++ advice,
        .ended => std.fmt.allocPrint(arena, "The page crashed: the system ended its process (signal {d}), as it does when it is short of memory." ++ advice, .{end.code}),
        .fault => std.fmt.allocPrint(arena, "The page crashed: its process had a fault (signal {d})." ++ advice, .{end.code}),
        .exit => std.fmt.allocPrint(arena, "The page crashed: its process ended with code {d}." ++ advice, .{end.code}),
    };
}

/// protocol.Handler.call.
pub fn call(context: *anyopaque, arena: Allocator, name: []const u8, arguments: std.json.Value, request: *protocol.Request) anyerror!?protocol.ToolResult {
    const session: *Session = @ptrCast(@alignCast(context));
    const tool = find(name) orelse return null;
    if (!offered(tool, session.listOptions())) return null;
    session.dropClosed();
    const work = try session.beginWork();
    defer session.endWork(work);
    // Whatever came since the last call is recorded first.
    try session.client.hear();
    try session.initPages();
    // Whether the tool only looks: its definition's readOnlyHint.
    var looks = false;
    // ToolHandler: the arguments against the tool's schema, strictly.
    for ((try session.definitions()).parsed.value.array.items) |definition| {
        if (!std.mem.eql(u8, definition.object.get("name").?.string, name)) continue;
        if (definition.object.get("annotations")) |its| if (its == .object) if (its.object.get("readOnlyHint")) |hint| {
            looks = hint == .bool and hint.bool;
        };
        const schema = definition.object.get("inputSchema") orelse break;
        if (schema != .object) break;
        if (try validate.check(arena, name, schema.object, arguments)) |message| return errorResult(arena, message);
        break;
    }
    var ctx: Context = .{ .session = session, .arena = arena, .request = request, .url_options = .{
        .javascript_evaluation = session.javascript_evaluation,
        .file_navigations = session.file_navigations,
    } };
    defer ctx.letGo();
    var response: Response = .init(arena);
    response.is_own = tool.crane;
    response.always_structured = tool.always_structured;
    // validateToolFiles, inside ToolHandler's try and before the page is
    // resolved: a refusal is the response's "Error: ..." line.
    if (!try checkFiles(session, arena, tool, arguments)) {
        response.error_message = session.paths.message;
        return try response.finish(session);
    }
    var page: ?*Page = null;
    defer if (page) |held| {
        held.held -= 1;
    };
    if (tool.page_tool) {
        // routedPageId: an integer pageId names the page; any other number
        // means the selected one.
        // routedPageId: with --no-page-id-routing every page tool targets
        // the selected page (its schema has no pageId).
        const id_value: std.json.Value = if (!session.page_id_routing) .null else arguments.object.get("pageId") orelse return errorResult(arena, try std.fmt.allocPrint(arena, "Input validation error: Invalid arguments for tool {s}: pageId: Invalid input: expected number, received undefined", .{name}));
        const id: ?i64 = if (!session.page_id_routing) null else switch (id_value) {
            .integer => |i| i,
            .float => |f| if (f == @floor(f) and @abs(f) < 9.0e15) json_value.whole(i64, f) else null,
            else => return errorResult(arena, try std.fmt.allocPrint(arena, "Input validation error: Invalid arguments for tool {s}: pageId: Invalid input: expected number, received {s}", .{ name, jsonTypeName(id_value) })),
        };
        // ToolHandler's page resolution is inside its try: a failure is the
        // response's "Error: ..." line.
        const resolved = (if (id) |i| session.pageById(i) else session.selected) orelse {
            response.error_message = if (id != null) "No page found" else "No page selected";
            return try response.finish(session);
        };
        resolved.held += 1;
        page = resolved;
        if (!tool.waits) {
            try ctx.use(resolved);
            if (resolved.closed) {
                response.error_message = "No page found";
                return try response.finish(session);
            }
        }
        // What a wait_for_event after this one counts begins here.
        if (!looks) resolved.happenings.mark();
        // Not of a crashed page, which answers none of it.
        if (!resolved.crashed) {
            if (!tool.before_load) if (try pages.awaitStart(session, arena, resolved, timeoutArg(arguments.object))) |message| {
                response.error_message = message;
                return try response.finish(session);
            };
            // One that waits has the page to itself for that: another tool that has it has done it, or does.
            if (ctx.used == resolved or !resolved.in_use) {
                try ctx.use(resolved);
                defer if (tool.waits) ctx.letGo();
                try prepare(&ctx, resolved);
            }
        }
        if (tool.set_page) response.page = resolved;
        response.routed_page = resolved;
        if (tool.blocked_by_dialog) if (try resolved.dialogText(arena)) |text| {
            response.error_message = text;
            // Another page's is not to be guessed: the answer says how it is handled.
            if (resolved.dialog == null) response.page = resolved;
            return try response.finish(session);
        };
    }
    const crashes = if (page) |resolved| resolved.crashes else 0;
    tool.run(&ctx, arguments.object, page, &response) catch |err| switch (err) {
        // It opened one that the tool does not answer: whoever called has to.
        error.DialogOpen => if (page) |resolved| {
            response.page = resolved;
            response.error_message = try resolved.dialogText(arena) orelse "A dialog was open.";
        } else {
            response.error_message = "A dialog is open: handle_dialog answers it.";
        },
        error.ToolFailed, error.PageCrashed, error.PageClosed => {
            // Whatever the tool made of it, the crash or the end is why.
            const crashed = err == error.PageCrashed or (page != null and page.?.crashed);
            const message = if (err == error.PageClosed) page_closed else if (crashed) try pageCrashed(arena, page) else ctx.failure orelse "Error";
            if (ctx.plain) return errorResult(arena, message);
            response.error_message = message;
        },
        // (A tool writes into memory: what could not be written had no room.)
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.Cancelled => return error.Cancelled,
        else => response.error_message = try std.fmt.allocPrint(arena, "{t}", .{err}),
    };
    // A tool that did what it was asked may have ended by the crash all the same,
    // in a wait for what its action led to (wait.zig).
    if (page) |resolved| if (resolved.crashed and resolved.crashes != crashes and response.error_message == null) {
        response.error_message = try pageCrashed(arena, resolved);
    };
    if (page) |resolved| if (!resolved.closed and !resolved.crashed and (ctx.used == resolved or !resolved.in_use)) {
        try ctx.use(resolved);
        logpoint_tools.syncSourceMaps(&ctx, resolved) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory;
    };
    // McpResponse.handle's #handleThirdPartyDeveloperTools: the category
    // on, the tool asked, and the response has a page.
    if (session.category_experimental_third_party and response.list_third_party_tools) if (response.routed_page) |routed| if (!routed.closed and !routed.crashed) {
        if (third_party_tools.section(&ctx, routed)) |section| {
            response.third_party_tools = section.lines;
            response.third_party_json = section.json;
        } else |err| switch (err) {
            error.ToolFailed => response.error_message = ctx.failure orelse "Error",
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            else => response.error_message = try std.fmt.allocPrint(arena, "{t}", .{err}),
        }
    };
    // structuredContent's snapshot: the tree of the call's last capture.
    if (response.snapshot != null) response.snapshot_json = ctx.snapshot_json;
    try session.initPages();
    if (tool.tells_downloads) response.downloads = try session.downloads.news(arena, offered(find("list_downloads").?, session.listOptions()));
    return try response.finish(session);
}

/// McpPage.init: focused-page emulation, then the DevTools universe. The page is
/// this call's alone.
fn prepare(ctx: *Context, page: *Page) !void {
    try pages.emulateFocus(ctx, page);
    try logpoints.initUniverse(ctx.session, page);
    // Of a page that goes meanwhile, the tool's own first command says so.
    logpoint_tools.syncSourceMaps(ctx, page) catch |err| if (err != error.PageCrashed and err != error.PageClosed and err != error.DialogOpen) return err;
}

/// validateToolFiles (chrome-devtools-mcp v1.13.0 src/ToolHandler.ts): each
/// file parameter given as a string, or each string of an array, replaced
/// by what validateAndResolvePathOrUrl makes of it - its canonical path, a
/// file: URL of it, a remote URL kept where allowed - an empty one left out
/// (undefined). False when the policy refused one (its `message` says why).
fn checkFiles(session: *Session, arena: Allocator, tool: Tool, arguments: std.json.Value) !bool {
    if (arguments != .object) return true;
    for (tool.files) |param| {
        const slot = arguments.object.getPtr(param.name) orelse continue;
        switch (slot.*) {
            .string => |value| {
                const checked = session.paths.checkParam(arena, value, param.allow_url) catch |err| switch (err) {
                    error.Denied => return false,
                    error.OutOfMemory => return error.OutOfMemory,
                };
                slot.* = if (checked) |c| .{ .string = c } else .null;
            },
            .array => |items| {
                var kept = std.json.Array.init(arena);
                for (items.items) |item| {
                    // The schema has made every item a string.
                    if (item != .string) {
                        session.paths.message = "Unexpected non-string value as a file path or URL";
                        return false;
                    }
                    const checked = session.paths.checkParam(arena, item.string, param.allow_url) catch |err| switch (err) {
                        error.Denied => return false,
                        error.OutOfMemory => return error.OutOfMemory,
                    };
                    if (checked) |c| try kept.append(.{ .string = c });
                }
                slot.* = .{ .array = kept };
            },
            else => {},
        }
    }
    return true;
}

/// zod's name for a JSON value's type ("received <type>").
pub fn jsonTypeName(value: std.json.Value) []const u8 {
    return switch (value) {
        .null => "null",
        .bool => "boolean",
        .integer, .float, .number_string => "number",
        .string => "string",
        .array => "array",
        .object => "object",
    };
}

fn errorResult(arena: Allocator, text: []const u8) !?protocol.ToolResult {
    return .{ .content = try arena.dupe(protocol.Content, &.{.{ .text = text }}), .is_error = true };
}

/// A JSON string argument, or null when absent or not a string.
pub fn stringArg(args: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = args.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

pub fn boolArg(args: std.json.ObjectMap, key: []const u8) ?bool {
    const v = args.get(key) orelse return null;
    return if (v == .bool) v.bool else null;
}

/// The `timeout` argument in milliseconds (chrome-devtools-mcp's
/// timeoutSchema): 0 or less means the default (null).
pub fn timeoutArg(args: std.json.ObjectMap) ?u32 {
    const t = numberArg(args, "timeout") orelse return null;
    if (t <= 0) return null;
    return json_value.whole(u32, @min(t, 3_600_000));
}

/// A number of the call's as a whole number of the type `T` (json_value.whole).
pub fn wholeArg(comptime T: type, args: std.json.ObjectMap, key: []const u8) ?T {
    return json_value.whole(T, numberArg(args, key) orelse return null);
}

pub fn numberArg(args: std.json.ObjectMap, key: []const u8) ?f64 {
    const v = args.get(key) orelse return null;
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}
