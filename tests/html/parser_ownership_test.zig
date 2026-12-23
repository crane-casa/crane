//! Who holds a document's parser, and when it ends.
//!
//! The run that began the parse holds it, its Document while it waits for more, and each call under way: one reference each
//! (DocumentParser.references). A test that holds one of its own reads what is left when another lets go; the test's allocator
//! finds a parser that stays.
const std = @import("std");
const html = @import("html");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const engine = @import("engine");
const DocumentParser = html.scripted_parser.DocumentParser;

/// A document with no engine, for the parser's native half alone.
const Native = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,

    fn open(self: *Native) !void {
        interfaces.process_hooks.startHooksForTest();
        const allocator = std.testing.allocator;
        runtime.initializeRuntime(allocator);
        errdefer runtime.deinitializeRuntime();
        self.ctx = try runtime.ContextData.init(allocator, .{});
        errdefer self.ctx.deinit();
        self.document = try interfaces.Document.initWith(allocator, &self.ctx, .{ .ready_state = ._loading_ });
    }

    fn close(self: *Native) void {
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    /// A parser of `input` that its Document holds, and the run that began it: the caller.
    fn begin(self: *Native, input: []const u8) !*DocumentParser {
        const parser = try DocumentParser.createComplete(std.testing.allocator, &self.ctx, self.document, input, .{});
        errdefer parser.release();
        try std.testing.expect(dom.document_lifecycle.associateParser(self.document, parser));
        return parser;
    }

    fn active(self: *Native) ?*DocumentParser {
        return dom.document_internals.getInternal(self.document).?.active_parser;
    }
};

test "a parser whose input is whole ends with its last token, whoever began it" {
    var page: Native = undefined;
    try page.open();
    defer page.close();
    defer interfaces.Document.deinit(page.document);
    const parser = try page.begin("<!doctype html><p>done");
    parser.retain();
    defer parser.release();
    parser.release();
    try std.testing.expectEqual(@as(usize, 2), parser.references);
    parser.input_stream.processInserted();
    try std.testing.expect(parser.input_stream.eof_processed);
    try std.testing.expect(page.active() == null);
    try std.testing.expectEqual(@as(usize, 1), parser.references);
}

test "a waiting parser is its Document's alone once the run that began it returned, and nobody's when it is canceled" {
    var page: Native = undefined;
    try page.open();
    defer page.close();
    defer interfaces.Document.deinit(page.document);
    const parser = try page.begin("<p>later");
    parser.retain();
    defer parser.release();
    parser.release();
    try std.testing.expectEqual(@as(usize, 2), parser.references);
    try std.testing.expect(page.active() == parser);
    dom.document_lifecycle.discardParser(page.document, null);
    try std.testing.expect(page.active() == null);
    try std.testing.expectEqual(@as(usize, 1), parser.references);
}

test "a Document that goes takes its waiting parser with it" {
    var page: Native = undefined;
    try page.open();
    defer page.close();
    const parser = try page.begin("<p>later");
    parser.release();
    try std.testing.expectEqual(@as(usize, 1), parser.references);
    // The parser holds the Document's nodes, so nobody outlives it here: one that stayed is found by the test's allocator.
    interfaces.Document.deinit(page.document);
}

test "a suspended parser reaches the end of its input after the run that began it returned" {
    var page: Native = undefined;
    try page.open();
    defer page.close();
    defer interfaces.Document.deinit(page.document);
    const parser = try page.begin("<p>later");
    parser.retain();
    defer parser.release();
    parser.input_stream.complete = false;
    parser.input_stream.processInserted();
    try std.testing.expect(!parser.input_stream.eof_processed);
    parser.release();
    try std.testing.expectEqual(@as(usize, 2), parser.references);
    parser.input_stream.complete = true;
    // Its pump holds it while the Document lets go at the end.
    parser.input_stream.processInserted();
    try std.testing.expect(parser.input_stream.eof_processed);
    try std.testing.expect(page.active() == null);
    try std.testing.expectEqual(@as(usize, 1), parser.references);
}

/// A window realm with an engine, made the way a page's is, for the adapter
/// tests below: its Document is the window's.
const EngineRealm = struct {
    host: @import("html_core").agent_host.AgentHost,
    agent: *engine.Agent,
    realm: runtime.Context,
    capture: WindowCapture,
    document: *runtime.Instance,

    fn open(self: *EngineRealm, allocator: std.mem.Allocator) !void {
        self.host = @import("html_core").agent_host.AgentHost.init(allocator);
        errdefer self.host.deinit();
        self.agent = try engine.createAgent(@import("dom").agent_hosts.agentOptions(&self.host, .{
            .can_block = false,
            .from_snapshot = false,
            .allocator = allocator,
            .hooks = &.{},
        }));
        errdefer engine.destroyAgent(self.agent);
        self.capture = .{};
        self.realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = self.agent,
            .allocator = allocator,
            .from_snapshot = false,
            .timer = null,
            .create_global_object = WindowCapture.create,
            .host = &self.capture,
        });
        const window = self.capture.window orelse return error.NoWindow;
        self.document = try interfaces.Document.initWith(allocator, self.realm, .{ .ready_state = ._loading_ });
        dom.window_globals.setDocument(window, self.document);
        dom.document_browsing_context.setWindow(self.document, window);
    }

    fn close(self: *EngineRealm) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
        self.host.deinit();
    }
};

fn expectTransientAdapterDefaults() !void {
    const allocator = std.testing.allocator;
    runtime.initializeRuntime(allocator);
    defer runtime.deinitializeRuntime();
    interfaces.process_hooks.startHooksForTest();
    try engine.initializeEngine(.{});
    var page: EngineRealm = undefined;
    try page.open(allocator);
    defer page.close();

    // An adapter no scripted parser owns: nothing is rooted on its behalf
    // (no adapter roots anything since the wrapper redesign's P6).
    var adapter = html.parser_script_execution.DomTreeAdapter.init(allocator, page.realm, page.document);
    var adapter_live = true;
    defer if (adapter_live) adapter.deinit();

    const TreeNode = @import("html_core").parser.TreeNode;
    var tree_nodes: [3]*TreeNode = undefined;
    var made: usize = 0;
    defer for (tree_nodes[0..made]) |tree_node| tree_node.deinit();
    var created: [3]*runtime.Instance = undefined;
    var generations: [3]u64 = undefined;
    for ([_][]const u8{ "div", "span", "p" }, 0..) |local_name, i| {
        tree_nodes[i] = try TreeNode.initElement(allocator, local_name, .html);
        made += 1;
        try adapter.onNodeCreated(tree_nodes[i]);
        created[i] = adapter.getDomNode(tree_nodes[i]) orelse return error.NoDOMNode;
        generations[i] = runtime.SlabAllocator.generationOf(created[i]);
        // No wrapper and no root per created node (parser holds design 5.1,
        // 5.4: only an element its creation wrapped is held, until its first
        // insertion attempt).
        try std.testing.expect(!engine.hasWrapper(created[i]));
    }
    try std.testing.expectEqual(@as(usize, 0), adapter.pending.items.len);

    // An aborted transient parse: nothing was inserted. Its unwrapped
    // orphans are the adapter's alone, and it frees them.
    adapter.deinit();
    adapter_live = false;
    for (created, generations) |node, generation| {
        try std.testing.expect(runtime.SlabAllocator.generationOf(node) != generation);
    }
}

test "an adapter no scripted parser owns roots nothing per node and frees its orphans" {
    const Run = struct {
        fn run(result: *?anyerror) void {
            expectTransientAdapterDefaults() catch |err| {
                result.* = err;
            };
        }
    };
    var result: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&result});
    thread.join();
    if (result) |err| return err;
}

const WindowCapture = struct {
    window: ?*runtime.Instance = null,

    fn create(realm: runtime.Context, _: runtime.JSValue, context: ?*anyopaque) ?*runtime.Instance {
        const self: *WindowCapture = @ptrCast(@alignCast(context orelse return null));
        self.window = interfaces.Window.init(std.testing.allocator, realm) catch return null;
        return self.window;
    }
};

fn expectDocumentTracedParser() !void {
    const allocator = std.testing.allocator;
    runtime.initializeRuntime(allocator);
    defer runtime.deinitializeRuntime();
    interfaces.process_hooks.startHooksForTest();
    try engine.initializeEngine(.{});
    var host = @import("html_core").agent_host.AgentHost.init(allocator);
    defer host.deinit();
    const agent = try engine.createAgent(@import("dom").agent_hosts.agentOptions(&host, .{
        .can_block = false,
        .from_snapshot = false,
        .allocator = allocator,
        .hooks = &.{},
    }));
    defer engine.destroyAgent(agent);
    var capture = WindowCapture{};
    const realm = try engine.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = allocator,
        .from_snapshot = false,
        .timer = null,
        .create_global_object = WindowCapture.create,
        .host = &capture,
    });
    defer engine.destroyWindowRealm(realm, .global_detached);
    const window = capture.window orelse return error.NoWindow;
    const document = try interfaces.Document.initWith(allocator, realm, .{ .ready_state = ._loading_ });
    dom.window_globals.setDocument(window, document);
    dom.document_browsing_context.setWindow(document, window);

    const parser = try html.scripted_parser.DocumentParser.createComplete(allocator, realm, document, "<!doctype html><html><body><div>waiting", .{});
    defer parser.release();
    try std.testing.expect(dom.document_lifecycle.associateParser(document, parser));
    parser.input_stream.complete = false;
    parser.input_stream.processInserted();
    try std.testing.expect(!parser.input_stream.eof_processed);
    const current = parser.tree_builder.currentNode() orelse return error.NoCurrentNode;
    const instance = parser.adapter.getDomNode(current) orelse return error.NoCurrentDOMNode;
    // The parser holds its open elements natively (parser holds design
    // 5.1), traced from its Document (the wrapper redesign's P6): no
    // wrapper, no pending hold, and so no independent root keeping the
    // suspended Document/parser graph.
    try std.testing.expect(!engine.hasWrapper(instance));
    try std.testing.expectEqual(@as(usize, 0), parser.adapter.pending.items.len);
}

test "a suspended DocumentParser holds its open elements with no wrapper and no root" {
    const Run = struct {
        fn run(result: *?anyerror) void {
            expectDocumentTracedParser() catch |err| {
                result.* = err;
            };
        }
    };
    var result: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&result});
    thread.join();
    if (result) |err| return err;
}
