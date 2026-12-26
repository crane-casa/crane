//! An object whose interface's template finds no room in its agent's list (GitHub #1289).
//!
//! An agent makes an interface's template when it first wraps an object of that interface, and lists it (template_registry.register).
//! Where the list had to grow and there was no memory, the wrap said what it says of an object that can have no wrapper at all: no
//! template. An edge to one of those draws nothing and is no failure (engine.traceChildChecked: a realm that ends wraps nothing more),
//! so an owner that asked for an edge took its child for kept, and nobody freed it. It was the NavigateEvent and the AbortController of
//! a frame's navigation, in the one run of seventeen of an out-of-memory sweep in which the list was full just then.
//!
//! The room is taken before the first template is made, for the interface and for all that it inherits from: a template that is made
//! and not listed is lost with its handle, and the next one of that interface is another.
const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const registry = v8.template_registry;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const no_hooks: protocol.HostHooks = .{};
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        const realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://example.test",
            .create_global_object = WindowHost.createGlobalObject,
        });
        return .{ .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn isolate(self: Page) *v8.ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    /// The platform object that `source` completes with (BORROWED), or null when it completes with something else.
    fn instance(self: Page, source: []const u8) !?*runtime.Instance {
        const held = try protocol.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, .{ .report = report, .host = null });
        defer held.release();
        return protocol.convertToPlatformObject(self.realm, held.value);
    }

    fn report(_: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        std.debug.panic("the script failed: {s}", .{info.message});
    }

    fn handleBytes(self: Page) !usize {
        const Read = struct {
            isolate: *v8.ffi.Isolate,
            bytes: usize = 0,

            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                read.bytes = v8.ffi.v8_Isolate_GetGlobalHandleBytes(read.isolate);
            }
        };
        var read: Read = .{ .isolate = self.isolate() };
        try protocol.runInRealm(self.realm, Read.steps, &read);
        return read.bytes;
    }
};

/// The agent's list with no place left in it, and an allocator behind it that refuses the first `refusals` times it is asked.
const FullList = struct {
    storage: *v8.IsolateTemplates,
    saved: std.mem.Allocator,
    refusals: usize,

    /// Interfaces that inherit from none: the first read of one takes one place.
    const fillers = [_][]const u8{
        "Blob",           "FileList",          "TextEncoder",         "TextDecoder",    "URLSearchParams",      "ReadableStream",
        "WritableStream", "TransformStream",   "Selection",           "XPathEvaluator", "XMLSerializer",        "DOMParser",
        "MessageChannel", "CompressionStream", "DecompressionStream", "FormData",       "DataTransfer",         "MutationObserver",
        "ResizeObserver", "MediaList",         "StyleSheetList",      "ValidityState",  "NamedNodeMap",         "DOMTokenList",
        "CSSRuleList",    "IdleDeadline",      "XSLTProcessor",       "Response",       "IntersectionObserver", "CustomElementRegistry",
        "Request",        "URL",               "TrustedTypePolicy",
    };

    fn fill(self: *FullList, page: Page, refusals: usize) !void {
        self.* = .{ .storage = v8.getTemplateStorage(page.isolate()).?, .saved = undefined, .refusals = refusals };
        inline for (fillers) |name| {
            if (self.storage.registered.available == 0) break;
            _ = try page.instance("self." ++ name ++ "; null");
        }
        if (self.storage.registered.available != 0) return error.TestTheListHasRoom;
        self.saved = self.storage.allocator;
        self.storage.allocator = .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = std.mem.Allocator.noResize, .remap = std.mem.Allocator.noRemap, .free = free } };
    }

    fn end(self: *FullList) void {
        self.storage.allocator = self.saved;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
        const self: *FullList = @ptrCast(@alignCast(context));
        if (self.refusals != 0) {
            self.refusals -= 1;
            return null;
        }
        return self.saved.rawAlloc(len, alignment, address);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, address: usize) void {
        const self: *FullList = @ptrCast(@alignCast(context));
        self.saved.rawFree(memory, alignment, address);
    }
};

test "evt657 template room: an edge to an object whose interface finds no place in the list is out of memory, and leaves nothing behind" {
    const page = try Page.open();
    defer page.close();
    const owner = (try page.instance("globalThis.owner = new Headers(); owner")).?;
    const child = try interfaces.AbortController.init(testing.allocator, page.realm);
    const slot: protocol.TracedSlot = .{ .name = "evt657-child" };
    try testing.expectEqual(null, registry.getTemplateForIsolate("AbortController", page.isolate()));

    var list: FullList = undefined;
    try list.fill(page, std.math.maxInt(usize));
    const before = try page.handleBytes();
    var answers: [3]protocol.Error!void = undefined;
    for (&answers) |*answer| answer.* = protocol.traceChildChecked(owner, child, slot);
    const after = try page.handleBytes();
    list.end();

    for (answers) |answer| try testing.expectError(error.OutOfMemory, answer);
    try testing.expect(!protocol.hasWrapper(child));
    try testing.expectEqual(before, after);

    // With memory the same call draws it.
    try protocol.traceChildChecked(owner, child, slot);
    try testing.expect(protocol.hasWrapper(child));
}

test "evt657 template room: no interface inherits from one that the list did not keep" {
    const page = try Page.open();
    defer page.close();
    const owner = (try page.instance("globalThis.owner = new Headers(); owner")).?;
    const child = try interfaces.DOMPoint.init(testing.allocator, page.realm);
    const slot: protocol.TracedSlot = .{ .name = "evt657-point" };
    try testing.expectEqual(null, registry.getTemplateForIsolate("DOMPointReadOnly", page.isolate()));

    // The one time that there is no memory is where the parent's template is listed.
    var list: FullList = undefined;
    try list.fill(page, 1);
    const first = protocol.traceChildChecked(owner, child, slot);
    list.end();
    first catch |err| {
        try testing.expectEqual(error.OutOfMemory, err);
        try protocol.traceChildChecked(owner, child, slot);
    };
    try testing.expect(try page.instance("Object.getPrototypeOf(DOMPoint.prototype) === DOMPointReadOnly.prototype ? owner : null") != null);
}

test "evt657 template room: a script's read of an interface that finds no place throws, and the next read gives the interface" {
    const page = try Page.open();
    defer page.close();
    _ = try page.instance("globalThis.owner = new Headers(); owner");

    var list: FullList = undefined;
    try list.fill(page, std.math.maxInt(usize));
    const threw = try page.instance("(() => { try { self.DOMPoint } catch (e) { return owner } return null })()");
    list.end();
    try testing.expect(threw != null);
    try testing.expect(try page.instance("new DOMPoint() instanceof DOMPointReadOnly && Object.getPrototypeOf(DOMPoint.prototype) === DOMPointReadOnly.prototype ? owner : null") != null);
}
