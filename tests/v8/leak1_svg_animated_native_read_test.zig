//! A native read of an SVGAnimated* child on an element that no script world wrapped keeps nothing
//! (GitHub #151 measured it, GitHub #282 ended it).
//!
//! What it looks for (docs/lessons/architecture-an-edge-from-an-
//! unwrapped-owner-to-a-child-that-counts-it-is-a-cycle.md): an edge from an owner
//! with no wrapper waits in the realm's wrapper cache and holds the child's wrapper STRONGLY until
//! the owner is wrapped or its teardown ends it. Every SVGAnimated* child holds its element by a counted
//! reference (dom.node_holds.MemberHold), so that teardown never came: 14 objects, the whole
//! document, stayed until the realm ended. The generated getters keep such a child as a live
//! collection is kept (dom.same_object_cache.keepCollection): weakly, by its own wrapper, until
//! script reads it.
//!
//! Each on a document no script keeps, its element found natively (never wrapped), then the document
//! dropped and collected - the page's live platform objects before and after:
//! - the production native path: HTML's extract-an-origin on an SVG a
//!   element (dom.extract_origin.extract), which Origin.from() and the
//!   hyperlink steps reach;
//! - the generated getters themselves, read natively: SVGAElement.href
//!   (SVGURIReference), SVGAElement.target, SVGElement.className (the
//!   element's rare block), SVGRectElement.x (SVGAnimatedLength) and
//!   SVGGradientElement.gradientUnits (SVGAnimatedEnumeration);
//! - every [SameObject] attribute of every SVG and HTML element, and of what each of them answers
//!   (an SVGAnimatedLength's baseVal and animVal), by the generated lists of them.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");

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
        _ = info;
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

/// A page whose platform objects are made in a BrowserScope of the test's
/// own, which counts its heap blocks at its end (keptchild1's Page).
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
        const got = try protocol.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter());
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }

    fn instance(self: Page, source: []const u8) !*runtime.Instance {
        var reports: Reports = .{};
        const held = try protocol.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, reports.reporter());
        defer held.release();
        try testing.expectEqual(@as(usize, 0), reports.count);
        return protocol.convertToPlatformObject(self.realm, held.value) orelse error.NotAPlatformObject;
    }

    /// A full collection, twice.
    fn collect(self: Page) !void {
        try protocol.performMicrotaskCheckpoint(self.agent);
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                protocol.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        try protocol.runInRealm(self.realm, Collect.steps, self.agent);
        try protocol.runInRealm(self.realm, Collect.steps, self.agent);
    }
};

/// A document of its own whose SVG elements script never wraps (only the
/// document and its body are wrapped, by the script that fills it).
const make_unwrapped_svg = "globalThis.d = new Document().implementation.createHTMLDocument('t');" ++
    "d.body.innerHTML = '<svg><a id=e xlink:href=\"https://example.test/x\" target=_blank class=c><text>t</text></a>" ++
    "<rect id=r x=1 width=2 height=2></rect><linearGradient id=g gradientUnits=userSpaceOnUse></linearGradient></svg>'; 'made'";

const Read = enum { origin, href, target, className, rect_x, gradientUnits };

/// The element `read` reads, by id.
fn idOf(comptime read: Read) []const u8 {
    return switch (read) {
        .origin, .href, .target, .className => "e",
        .rect_x => "r",
        .gradientUnits => "g",
    };
}

/// What a script read of the same member is (warms every template first).
fn scriptReadOf(comptime read: Read) []const u8 {
    return switch (read) {
        .origin => "void Origin.from(d.getElementById('e'))",
        .href => "void d.getElementById('e').href",
        .target => "void d.getElementById('e').target",
        .className => "void d.getElementById('e').className",
        .rect_x => "void d.getElementById('r').x",
        .gradientUnits => "void d.getElementById('g').gradientUnits",
    };
}

const NativeRead = struct {
    element: *runtime.Instance,
    which: Read,
    failure: ?anyerror = null,

    fn steps(data: ?*anyopaque) void {
        const self: *NativeRead = @ptrCast(@alignCast(data.?));
        self.read() catch |err| {
            self.failure = err;
        };
    }

    fn read(self: *NativeRead) !void {
        switch (self.which) {
            .origin => {
                const record = (try dom.extract_origin.extract(self.element)) orelse return error.NoOrigin;
                record.release();
            },
            .href => _ = try interfaces.SVGAElement.get_href(self.element),
            .target => _ = try interfaces.SVGAElement.get_target(self.element),
            .className => _ = try interfaces.SVGElement.get_className(self.element),
            .rect_x => _ = try interfaces.SVGRectElement.get_x(self.element),
            .gradientUnits => _ = try interfaces.SVGGradientElement.get_gradientUnits(self.element),
        }
    }
};

fn unwrappedElement(page: Page, comptime read: Read) !*runtime.Instance {
    const document = try page.instance("d");
    const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(idOf(read)))) orelse return error.NoElement;
    try testing.expect(!protocol.hasWrapper(element));
    return element;
}

/// The live platform objects a native `read` leaves once its document is
/// dropped and collected, beyond what the same page leaves without it.
fn measure(comptime read: Read) !i64 {
    var leaked_heap_blocks: usize = 0;
    var kept: i64 = 0;
    {
        const page = try Page.open(&leaked_heap_blocks);
        defer page.close();
        // Every template the read needs, made by a script read first.
        try page.expect(make_unwrapped_svg, "made");
        try page.expect(comptime scriptReadOf(read) ++ "; globalThis.d = null; 'dropped'", "dropped");
        try page.collect();
        const before = page.live();
        // The fixture alone leaves nothing.
        try page.expect(make_unwrapped_svg, "made");
        _ = try unwrappedElement(page, read);
        try page.expect("globalThis.d = null; 'dropped'", "dropped");
        try page.collect();
        try testing.expectEqual(before, page.live());
        // The native read, then the same drop.
        try page.expect(make_unwrapped_svg, "made");
        var native: NativeRead = .{ .element = try unwrappedElement(page, read), .which = read };
        try protocol.runInRealm(page.realm, NativeRead.steps, &native);
        try testing.expectEqual(@as(?anyerror, null), native.failure);
        try page.expect("globalThis.d = null; 'dropped'", "dropped");
        try page.collect();
        const after = page.live();
        kept = @as(i64, @intCast(after)) - @as(i64, @intCast(before));
        std.debug.print("leak1 #151 MEASURE: native {s} on an unwrapped SVG element: platform objects {d} -> {d} after its document was dropped and collected ({d} kept)\n", .{ @tagName(read), before, after, kept });
    }
    std.debug.print("leak1 #151 MEASURE: native {s}: {d} heap block(s) left at the realm's end\n", .{ @tagName(read), leaked_heap_blocks });
    return kept;
}

test "leak1 MEASURE (#151): extract-an-origin's native read of an unwrapped SVG a element keeps nothing" {
    try testing.expectEqual(@as(i64, 0), try measure(.origin));
}

test "leak1 (#151, #282): the generated SVGAnimated* getters read natively on an unwrapped element keep nothing" {
    inline for (.{ Read.href, Read.target, Read.className, Read.rect_x, Read.gradientUnits }) |read| {
        try testing.expectEqual(@as(i64, 0), try measure(read));
    }
}

// ============================================================================
// Every [SameObject] attribute of every element
// ============================================================================

/// The interfaces whose [SameObject] children this file reads: an element's, and what an element's child answers.
const owners = owners: {
    @setEvalBranchQuota(10_000_000);
    const all = @typeInfo(interfaces).@"struct".decl_names;
    var names: [all.len][]const u8 = undefined;
    var count: usize = 0;
    for (all) |name| {
        const Interface = @field(interfaces, name);
        // hasdecl: Interface is a generated interface; codegen writes Meta as `pub const`.
        if (@TypeOf(Interface) != type or @typeInfo(Interface) != .@"struct" or !@hasDecl(Interface, "Meta")) continue;
        // hasdecl: the same; codegen writes Meta.same_object_attributes, a `pub const`, where there are any.
        if (!@hasDecl(Interface.Meta, "same_object_attributes") or Interface.Meta.same_object_attributes.len == 0) continue;
        if (!isElement(Interface) and !std.mem.startsWith(u8, name, "SVG")) continue;
        names[count] = name;
        count += 1;
    }
    const found = names[0..count].*;
    break :owners found;
};

fn isElement(comptime Interface: type) bool {
    if (Interface == interfaces.Element) return true;
    // hasdecl: Interface is a generated interface; codegen writes Meta.ParentInterface, a `pub const`, where it has a parent.
    return @hasDecl(Interface.Meta, "ParentInterface") and isElement(Interface.Meta.ParentInterface);
}

/// Whether Crane has the attribute that `getter` is of (webidl.exposure): the generated list names each that the IDL has.
fn isImplemented(comptime Interface: type, comptime getter: []const u8) bool {
    return @hasField(@TypeOf(Interface.implemented), getter) and @field(Interface.implemented, getter);
}

/// Native reads of the [SameObject] attributes of some elements.
const Sweep = struct {
    elements: []const *runtime.Instance,
    /// One attribute of each element, the `only`th that it has: some reads give the element its wrapper (attributeStyleMap, a
    /// control's validity, a media element's textTracks), and what another keeps of an element with none is not seen then. Null
    /// for all of them.
    only: ?usize = null,
    count: usize = 0,
    /// The attributes that the element in hand had so far, and the last one read.
    had: usize = 0,
    name: []const u8 = "",
    failure: ?anyerror = null,

    fn steps(data: ?*anyopaque) void {
        const self: *Sweep = @ptrCast(@alignCast(data.?));
        self.count = 0;
        for (self.elements) |element| {
            self.had = 0;
            self.read(element) catch |err| {
                self.failure = err;
                return;
            };
        }
    }

    fn read(self: *Sweep, owner: *runtime.Instance) anyerror!void {
        @setEvalBranchQuota(1_000_000);
        inline for (owners) |name| {
            const Interface = @field(interfaces, name);
            if (owner.stateAs(Interface.State) != null) {
                inline for (Interface.Meta.same_object_attributes) |attribute| try self.one(owner, Interface, attribute, name ++ "." ++ attribute);
            }
        }
    }

    fn one(self: *Sweep, owner: *runtime.Instance, comptime Interface: type, comptime attribute: []const u8, comptime name: []const u8) anyerror!void {
        const getter = "get_" ++ attribute;
        if (comptime !isImplemented(Interface, getter)) return;
        // A path has one of its own (SVG Paths), which is what script reads of it.
        if (comptime std.mem.eql(u8, name, "SVGGeometryElement.pathLength")) if (owner.stateAs(interfaces.SVGPathElement.State) != null) return;
        defer self.had += 1;
        if (self.only) |only| if (only != self.had) return;
        self.count += 1;
        self.name = name;
        errdefer std.debug.print("{s} could not be read natively\n", .{name});
        const answered: ?*runtime.Instance = switch (@TypeOf(@field(Interface, getter)(owner))) {
            anyerror!*runtime.Instance, anyerror!?*runtime.Instance => try @field(Interface, getter)(owner),
            else => return,
        };
        // What a child of the element has in its turn, its baseVal and animVal, is read with it.
        if (comptime std.mem.eql(u8, attribute, "baseVal") or std.mem.eql(u8, attribute, "animVal")) return;
        var below: Sweep = .{ .elements = &.{} };
        try below.read(answered orelse return);
    }
};

/// The elements that have [SameObject] attributes, or nearly: in an svg element, and beside it.
const svg_tags = "a animate animateMotion animateTransform circle clipPath defs desc ellipse feBlend feColorMatrix feComponentTransfer feComposite " ++
    "feConvolveMatrix feDiffuseLighting feDisplacementMap feDistantLight feDropShadow feFlood feFuncA feFuncB feFuncG feFuncR feGaussianBlur feImage feMerge " ++
    "feMergeNode feMorphology feOffset fePointLight feSpecularLighting feSpotLight feTile feTurbulence filter foreignObject g image line linearGradient marker " ++
    "mask metadata mpath path pattern polygon polyline radialGradient rect script set stop style svg switch symbol text textPath title tspan use view";
const html_tags = "a area button canvas datalist details dialog div embed fieldset form iframe img input label link map meter object output progress script select slot source " ++
    "style table tbody td template textarea tfoot thead tr track video audio";

/// A document of its own, which script keeps as `d`: one of each of `html`, and an svg element with one of each of `svg`, in a
/// copy that no script has seen but for the element around all of them.
fn fill(page: Page, svg: []const u8, html: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    try page.expect(try std.fmt.bufPrint(&buffer,
        \\globalThis.d = new Document().implementation.createHTMLDocument('t');
        \\(() => {{
        \\  const make = (parent, ns, tags) => tags.split(' ').filter(Boolean).forEach((tag) => parent.append(d.createElementNS(ns, tag)));
        \\  const around = d.createElement('div'), svg = d.createElementNS('http://www.w3.org/2000/svg', 'svg');
        \\  make(svg, svg.namespaceURI, '{s}');
        \\  around.append(svg);
        \\  make(around, d.body.namespaceURI, '{s}');
        \\  d.body.append(around.cloneNode(true));
        \\}})();
        \\'made'
    , .{ svg, html }), "made");
}

/// The elements of `d`'s body that no script has seen, in `buffer`: the svg element, those in it, and the others.
fn unwrappedElements(page: Page, buffer: []*runtime.Instance) ![]*runtime.Instance {
    const document = try page.instance("d");
    const body = (try interfaces.Document.get_body(document)) orelse return error.NoBody;
    const root = dom.instance_bridge.getNodeBase(body) orelse return error.NoBody;
    var count: usize = 0;
    var node: ?*dom.NodeBase = root.firstChild();
    while (node) |here| {
        if (here.node_type == dom.NodeBase.ELEMENT_NODE and !protocol.hasWrapper(here.instance())) {
            buffer[count] = here.instance();
            count += 1;
        }
        node = here.firstChild() orelse next: {
            var up: ?*dom.NodeBase = here;
            while (up) |above| : (up = above.parent_node) {
                if (above == root) break :next null;
                if (above.next_sibling) |sibling| break :next sibling;
            }
            break :next null;
        };
    }
    return buffer[0..count];
}

/// How many platform objects of each interface the page has.
const Census = struct {
    counts: std.StringArrayHashMapUnmanaged(i64) = .empty,

    /// When a collection frees nothing more: what is only garbage goes in some of them, a large tree in more than a small one.
    fn of(page: Page) !Census {
        var live = page.live();
        while (true) {
            try page.collect();
            const left = page.live();
            if (left == live) break;
            live = left;
        }
        var self: Census = .{};
        errdefer self.deinit();
        var each = page.scope.slab.iterateLive();
        while (each.next()) |instance| (try self.counts.getOrPutValue(testing.allocator, instance.vtable.name, 0)).value_ptr.* += 1;
        return self;
    }

    fn deinit(self: *Census) void {
        self.counts.deinit(testing.allocator);
    }

    /// How many more there are than in `before`; which, where some are.
    fn more(self: *const Census, before: *const Census, what: []const u8) i64 {
        var total: i64 = 0;
        for (self.counts.keys(), self.counts.values()) |name, count| total += count - (before.counts.get(name) orelse 0);
        if (total == 0) return 0;
        std.debug.print("{s}: {d} objects kept:", .{ what, total });
        for (self.counts.keys(), self.counts.values()) |name, count| {
            const new = count - (before.counts.get(name) orelse 0);
            if (new != 0) std.debug.print(" {d} {s}", .{ new, name });
        }
        std.debug.print("\n", .{});
        return total;
    }
};

/// `sweep` run over the elements of a document of `svg` and `html`, which is dropped then: what the page keeps of it.
fn keptOf(page: Page, sweep: *Sweep, svg: []const u8, html: []const u8, what: []const u8) !i64 {
    var before: Census = try .of(page);
    defer before.deinit();
    {
        var buffer: [256]*runtime.Instance = undefined;
        try fill(page, svg, html);
        const elements = try unwrappedElements(page, &buffer);
        var made: usize = 1;
        inline for (.{ svg, html }) |tags| {
            var each = std.mem.tokenizeScalar(u8, tags, ' ');
            while (each.next()) |_| made += 1;
        }
        try testing.expectEqual(made, elements.len);
        // Of one element alone: not of the svg element around it.
        sweep.elements = if (made == 2) elements[1..] else elements;
        try protocol.runInRealm(page.realm, Sweep.steps, sweep);
        if (sweep.failure) |err| return err;
        try page.expect("globalThis.d = null; 'dropped'", "dropped");
    }
    var after: Census = try .of(page);
    defer after.deinit();
    return after.more(&before, what);
}

/// Which elements' `only`th attribute keeps its document.
fn nameKeepers(page: Page, only: usize) !void {
    inline for (.{ svg_tags, html_tags }, .{ true, false }) |tags, svg| {
        var each = std.mem.tokenizeScalar(u8, tags, ' ');
        while (each.next()) |tag| {
            var sweep: Sweep = .{ .elements = &.{}, .only = only };
            if (try keptOf(page, &sweep, if (svg) tag else "", if (svg) "" else tag, tag) != 0) std.debug.print("  by {s}\n", .{sweep.name});
        }
    }
}

test "leak1 (#282): each [SameObject] attribute of each element read natively on one that no script has seen keeps nothing" {
    var leaked_heap_blocks: usize = 0;
    {
        const page = try Page.open(&leaked_heap_blocks);
        defer page.close();
        // Every template the reads need, made first, and what the fixture leaves by itself.
        for (0..2) |_| {
            try fill(page, svg_tags, html_tags);
            try page.expect("for (const e of d.querySelectorAll('*')) for (const name in e) try { void e[name] } catch {} globalThis.d = null; 'dropped'", "dropped");
        }
        var read: usize = 0;
        var only: usize = 0;
        var failed: std.ArrayList(usize) = .empty;
        defer failed.deinit(testing.allocator);
        while (true) : (only += 1) {
            var sweep: Sweep = .{ .elements = &.{}, .only = only };
            const kept = try keptOf(page, &sweep, svg_tags, html_tags, "all elements");
            if (sweep.count == 0) break;
            read += sweep.count;
            if (kept != 0) try failed.append(testing.allocator, only);
        }
        std.debug.print("{d} native reads of [SameObject] attributes, {d} each of an element at the most; {d} of these rounds kept something\n", .{ read, only, failed.items.len });
        // By name, after all that is said on the way: those of the last few rounds.
        for (failed.items[failed.items.len -| 3..]) |round| try nameKeepers(page, round);
        try testing.expectEqual(@as(usize, 0), failed.items.len);
        // Each element has some: the class name of an SVG one, the class list and the data set of any.
        try testing.expect(read > 800);
    }
    try testing.expectEqual(@as(usize, 0), leaked_heap_blocks);
}

test "leak1 (#282): what a native read made is what script finds, and what script finds it keeps" {
    var leaked_heap_blocks: usize = 0;
    {
        const page = try Page.open(&leaked_heap_blocks);
        defer page.close();
        try fill(page, svg_tags, html_tags);
        var buffer: [256]*runtime.Instance = undefined;
        var sweep: Sweep = .{ .elements = try unwrappedElements(page, &buffer) };
        // Read again after a collection, which took what nobody has: made again, never read freed.
        for (0..3) |_| {
            try protocol.runInRealm(page.realm, Sweep.steps, &sweep);
            try testing.expectEqual(@as(?anyerror, null), sweep.failure);
            try page.collect();
        }
        try protocol.runInRealm(page.realm, Sweep.steps, &sweep);
        try testing.expectEqual(@as(?anyerror, null), sweep.failure);
        // Every attribute that answers one object twice is given a mark, and has it after two collections.
        try page.expect(
            \\globalThis.each = (visit) => {
            \\  const found = [];
            \\  const attributes = (object) => { const names = new Set(); for (const name in object) names.add(name); return names; };
            \\  for (const element of d.body.querySelectorAll('*')) for (const name of attributes(element)) {
            \\    let value; try { value = element[name]; if (value === null || typeof value !== 'object' || value instanceof Node || value !== element[name]) continue; } catch { continue; }
            \\    found.push(visit(value, element.localName + '.' + name));
            \\    for (const inner of ['baseVal', 'animVal']) if (typeof value[inner] === 'object' && value[inner] === value[inner]) found.push(visit(value[inner], element.localName + '.' + name + '.' + inner));
            \\  }
            \\  return found;
            \\};
            \\globalThis.marked = each((value, name) => { if (!Object.isExtensible(value) || value.mark !== undefined && typeof value.mark !== 'string') return 0; value.mark ??= name; return 1; }).filter(Boolean).length;
            \\marked > 400 ? 'marked' : 'only ' + marked
        , "marked");
        try page.collect();
        try page.collect();
        try page.expect("each((value, name) => value.mark === undefined ? name : '').filter(Boolean).join() || 'kept'", "kept");
    }
    try testing.expectEqual(@as(usize, 0), leaked_heap_blocks);
}
