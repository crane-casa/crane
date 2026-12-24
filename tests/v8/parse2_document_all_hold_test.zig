//! A `document.all` that script holds keeps its document, as each other live collection keeps its root (GitHub #312).
//!
//! HTML 2.6.2.1: "All HTMLAllCollection objects are rooted at a Document". In the three browsers the collection holds that
//! document: WebKit's HTMLCollection has a `const Ref<ContainerNode> m_ownerNode`, Blink's LiveNodeListBase a traced
//! `Member<ContainerNode> owner_node_`, Gecko's HTMLAllCollection a `RefPtr<Document> mDocument`. Crane's named its document by a
//! weak link, and the document kept it for as long as it lived itself: with the document gone, a collection that script still
//! had was empty.
//!
//! What this file pins:
//! - script that keeps nothing of a document but its `all` reads every element of it, for as long as it keeps that;
//! - when it lets go, the document goes with it;
//! - the document keeps the collection that script saw, and what script put on it, and none that only native code read.
const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const ffi = @import("v8").ffi;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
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
};

/// A page whose platform objects are made in a BrowserScope of the test's own, which counts what its heap still has at its end.
const Page = struct {
    scope: *runtime.BrowserScope,
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open(leaked_heap_blocks: *usize) !Page {
        test_process.start();
        const scope = try std.heap.c_allocator.create(runtime.BrowserScope);
        errdefer std.heap.c_allocator.destroy(scope);
        scope.* = runtime.BrowserScope.init(std.heap.c_allocator);
        scope.heap_leak_count_out = leaked_heap_blocks;
        errdefer scope.deinit();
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
            .browser_scope = scope,
            .create_global_object = WindowHost.createGlobalObject,
        });
        return .{ .scope = scope, .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
        self.scope.deinit();
        std.heap.c_allocator.destroy(self.scope);
    }

    fn live(self: Page) usize {
        return self.scope.slab.stats().currently_allocated;
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        var reports: Reports = .{};
        const got = try protocol.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = Reports.report, .host = &reports });
        defer testing.allocator.free(got);
        try testing.expectEqual(@as(usize, 0), reports.count);
        testing.expectEqualStrings(expected, got) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }

    fn instance(self: Page, source: []const u8) !*runtime.Instance {
        var reports: Reports = .{};
        const held = try protocol.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, .{ .report = Reports.report, .host = &reports });
        defer held.release();
        try testing.expectEqual(@as(usize, 0), reports.count);
        return protocol.convertToPlatformObject(self.realm, held.value) orelse error.NotAPlatformObject;
    }

    /// All that nobody holds goes, and what that lets go, as handle_rounds.zig has it: a critical memory notice, a collection that takes
    /// no word of the stack for a reference, and the one that a host may ask for. That one alone does take them, and on macOS a word that a
    /// finished call had left there kept one object that nobody held.
    fn collect(self: Page) !void {
        const isolate: *ffi.Isolate = @ptrCast(@alignCast(self.agent));
        for (0..2) |_| {
            try protocol.performMicrotaskCheckpoint(self.agent);
            protocol.notifyMemoryPressure(self.agent, .critical);
            ffi.v8_Isolate_Enter(isolate);
            ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
            ffi.v8_Isolate_Exit(isolate);
            protocol.requestGarbageCollection(self.agent);
        }
    }
};

/// How script comes by a document that nothing but script keeps.
const kinds = [_][]const u8{
    "new Document().implementation.createHTMLDocument('t')",
    "new DOMParser().parseFromString('<title>t</title><body>', 'text/html')",
    "(() => { const d = new Document(), html = d.createElementNS('http://www.w3.org/1999/xhtml', 'html'); d.append(html); html.append(d.createElementNS(html.namespaceURI, 'head'), d.createElementNS(html.namespaceURI, 'body')); html.firstChild.append(d.createElementNS(html.namespaceURI, 'title')); return d; })()",
};

test "parse2 document.all: script that keeps only the collection keeps the document, and lets go of both" {
    var leaked_heap_blocks: usize = 0;
    {
        const page = try Page.open(&leaked_heap_blocks);
        defer page.close();
        inline for (kinds) |kind| {
            errdefer std.debug.print("of {s}\n", .{kind});
            const make = "globalThis.all = ((d) => { d.documentElement.lastChild.append(Object.assign(d.createElementNS('http://www.w3.org/1999/xhtml', 'p'), { id: 'x' })); return d.all; })(" ++ kind ++ "); 'made'";
            // What the fixture itself needs is made first.
            try page.expect(make, "made");
            try page.expect("void all.length; void all.x; globalThis.all = null; 'dropped'", "dropped");
            try page.collect();
            const before = page.live();
            try page.expect(make, "made");
            for (0..3) |_| {
                try page.collect();
                try page.expect("[all.length, all[0]?.localName, all.x?.localName, all.namedItem('x')?.ownerDocument?.all === all].join()", "5,html,p,true");
            }
            try page.expect("globalThis.all = null; 'dropped'", "dropped");
            try page.collect();
            try testing.expectEqual(before, page.live());
        }
    }
    try testing.expectEqual(@as(usize, 0), leaked_heap_blocks);
}

test "parse2 document.all: a document keeps what script put on its collection" {
    var leaked_heap_blocks: usize = 0;
    {
        const page = try Page.open(&leaked_heap_blocks);
        defer page.close();
        try page.expect("globalThis.d = " ++ kinds[0] ++ "; d.all.mark = 'kept'; 'made'", "made");
        for (0..3) |_| {
            try page.collect();
            try page.expect("[d.all.mark, d.all === d.all, typeof d.all, d.all.length].join()", "kept,true,undefined,4");
        }
    }
    try testing.expectEqual(@as(usize, 0), leaked_heap_blocks);
}

const NativeRead = struct {
    document: *runtime.Instance,
    which: Which,
    failure: ?anyerror = null,

    /// `document.all`, and the objects that a document keeps by itself for as long as it lives (dom.same_object KeptChild).
    const Which = enum { all, styleSheets, fonts, selection };

    fn steps(data: ?*anyopaque) void {
        const self: *NativeRead = @ptrCast(@alignCast(data.?));
        self.read() catch |err| {
            self.failure = err;
        };
    }

    fn read(self: *NativeRead) !void {
        switch (self.which) {
            .all => _ = try interfaces.Document.get_all(self.document),
            .styleSheets => _ = try interfaces.Document.get_styleSheets(self.document),
            .fonts => _ = try interfaces.Document.get_fonts(self.document),
            .selection => _ = try interfaces.Document.call_getSelection(self.document),
        }
    }
};

test "parse2 document.all: a native read on a document that no script has seen keeps nothing" {
    try expectNothingKept(.all);
}

test "parse2 document.all: nor does one of the other objects that a document hands out" {
    inline for (.{ .styleSheets, .fonts, .selection }) |which| {
        errdefer std.debug.print("of {s}\n", .{@tagName(which)});
        try expectNothingKept(which);
    }
}

fn expectNothingKept(which: NativeRead.Which) !void {
    var leaked_heap_blocks: usize = 0;
    {
        const page = try Page.open(&leaked_heap_blocks);
        defer page.close();
        // The document of a template's contents, which script has not asked for.
        const make = "globalThis.d = " ++ kinds[0] ++ "; d.body.innerHTML = '<template id=t><b></b></template>'; 'made'";
        try page.expect(make, "made");
        try page.expect("(({ all, styleSheets, fonts }) => void [all.length, styleSheets.length, fonts.size])(d.getElementById('t').content.ownerDocument); void d.getElementById('t').content.ownerDocument.getSelection(); globalThis.d = null; 'dropped'", "dropped");
        try page.collect();
        const before = page.live();
        for ([_]bool{ false, true }) |read| {
            try page.expect(make, "made");
            const document = try page.instance("d");
            const template = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("t"))) orelse return error.NoElement;
            const inert = (try interfaces.Node.get_ownerDocument(try interfaces.HTMLTemplateElement.get_content(template))) orelse return error.NoDocument;
            try testing.expect(!protocol.hasWrapper(inert));
            var native: NativeRead = .{ .document = inert, .which = which };
            if (read) for (0..3) |_| {
                try protocol.runInRealm(page.realm, NativeRead.steps, &native);
                try testing.expectEqual(@as(?anyerror, null), native.failure);
                // The collection that nobody has goes, and the next read makes another.
                try page.collect();
            };
            try page.expect("globalThis.d = null; 'dropped'", "dropped");
            try page.collect();
            errdefer std.debug.print("with a native read: {}\n", .{read});
            try testing.expectEqual(before, page.live());
        }
    }
    try testing.expectEqual(@as(usize, 0), leaked_heap_blocks);
}
