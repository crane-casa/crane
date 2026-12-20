//! Lane gebn1 (GitHub #551, #595): a node interface's member reads its
//! receiver's node through the wrapper's anchor (v8_FunctionCallbackInfo_
//! ThisNodeSlot, nodeAnchorOf), asking first whether the receiver is a
//! wrapper - nearly every node receiver is - and only then looking through a
//! legacy platform object's proxy (a form, a select, a document) to its
//! target. These pin what each kind of receiver reads, through an attribute
//! getter and an operation, and that a proxy a script made, a plain object
//! and another interface's object are no node: a characterization that holds
//! before the order changed as after.
//!
//! Real V8, a real agent and a Window realm of it, as
//! tests/v8/gebn1_string_argument_test.zig.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const protocol = @import("engine");
const interfaces = @import("interfaces");

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

const no_hooks: protocol.HostHooks = .{};

fn windowRealm(agent: *protocol.Agent) !runtime.Context {
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://gebn1.test",
        .create_global_object = WindowHost.createGlobalObject,
    });
}

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        return .{ .agent = agent, .realm = try windowRealm(agent) };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    /// Run `source` in `realm`; it must complete with `expected`.
    fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
        var reports: Reports = .{};
        const got = protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter()) catch |err| {
            std.debug.print("evaluating failed ({s}, {d} reported): {s}\n", .{ @errorName(err), reports.count, source });
            return err;
        };
        defer testing.allocator.free(got);
        try testing.expectEqual(@as(usize, 0), reports.count);
        try testing.expectEqualStrings(expected, got);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        try expectIn(self.realm, source, expected);
    }
};

test "a node member reads its node through a plain wrapper and through a legacy platform object's proxy, and no other receiver" {
    const page = try Page.open();
    defer page.close();
    try page.expect(
        \\(() => {
        \\  const doc = new Document().implementation.createHTMLDocument('');
        \\  const div = doc.createElement('div');
        \\  const form = doc.createElement('form');
        \\  const select = doc.createElement('select');
        \\  form.id = 'f'; select.id = 's'; div.id = 'd';
        \\  doc.body.append(div, form, select);
        \\  const nodeType = Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType').get;
        \\  const id = Object.getOwnPropertyDescriptor(Element.prototype, 'id').get;
        \\  const contains = Node.prototype.contains;
        \\  const read = [nodeType.call(div), nodeType.call(form), nodeType.call(select), nodeType.call(doc),
        \\    id.call(div), id.call(form), id.call(select),
        \\    contains.call(doc, form), contains.call(form, form), contains.call(select, div)].join();
        \\  if (read !== '1,1,1,9,d,f,s,true,true,false') return 'read ' + read;
        \\  for (const [name, receiver] of [['a proxy a script made', new Proxy(div, {})], ['a proxy around a form', new Proxy(form, {})],
        \\      ['a plain object', {}], ['another interface', new AbortController()], ['a form\'s elements', form.elements]]) {
        \\    try { nodeType.call(receiver); return name + ' read as a node'; } catch (e) { if (!(e instanceof TypeError)) return name + ' threw ' + e; }
        \\    try { contains.call(receiver, div); return name + ' called as a node'; } catch (e) { if (!(e instanceof TypeError)) return name + ' threw ' + e; }
        \\  }
        \\  return 'ok';
        \\})()
    , "ok");
}
