//! DOM Level 3 XPath 1.4, what XPathExpression and XPathEvaluatorBase (Document, XPathEvaluator) share: an expression compiled with a
//! page's namespace resolver, and the XPathResult of one evaluation. The language itself is dom.xpath's.
//!
//! No node and no callback outlives a call here: a result holds its own nodes.
const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const report_exception = @import("report_exception.zig");
const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const Compiled = dom.xpath.Compiled;
const Item = dom.xpath.Item;

/// `source` compiled for `realm`. `resolver` is BORROWED from the binding for the call: it is kept for the parse, which calls it, and
/// released after.
pub fn compile(allocator: Allocator, realm: runtime.Context, source: []const u8, resolver: ?runtime.BorrowedCallbackInterface) anyerror!Compiled {
    const given = resolver orelse return .parse(allocator, source, null);
    var asked: Asked = .{ .realm = realm, .callback = given.keep() };
    defer asked.callback.release();
    return .parse(allocator, source, .{ .context = &asked, .lookup = &Asked.lookup });
}

const Asked = struct {
    realm: runtime.Context,
    callback: engine.CallbackInterface,

    /// The namespace `prefix` stands for: XPathNSResolver.lookupNamespaceURI(). What it throws is reported (its return value's conversion
    /// too, WebIDL 3.11 step 14), and the expression has a NamespaceError, as in the browsers (WebKit XPathParser; WPT
    /// domxpath/resolver-callback-interface.html).
    fn lookup(context: *anyopaque, prefix: []const u8, allocator: Allocator) anyerror![]const u8 {
        const self: *Asked = @ptrCast(@alignCast(context));
        const realm = engine.currentRealm() orelse self.realm;
        const completion = try interfaces.XPathNSResolver.invoke_lookupNamespaceURI(
            realm,
            &self.callback,
            .undefined,
            runtime.DOMString.initInterned(prefix),
            .{ .report = .{ .report = report, .host = realm } },
            allocator,
        );
        const held = switch (completion) {
            .normal => |normal| normal,
            .throw => |thrown| {
                thrown.release();
                return error.NamespaceError;
            },
        };
        defer held.release(allocator);
        const text = held.value orelse return error.NamespaceError;
        return allocator.dupe(u8, text.asSlice());
    }
};

fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
    const fallback: runtime.Context = @ptrCast(@alignCast(host orelse return));
    const realm = info.realm orelse fallback;
    const record = realm.getRealm() orelse return;
    const global: *Instance = @ptrCast(@alignCast(record.global_object orelse return));
    // HTML "report an exception": Window realms have no host override; their global fires the ErrorEvent. The shared reporter does both.
    const extracted: runtime.ErrorInfo = .{
        .message = info.message,
        .filename = info.filename,
        .lineno = info.lineno,
        .colno = info.colno,
        .error_value = if (info.error_value == .undefined) null else info.error_value,
        .muted = info.muted,
    };
    _ = report_exception.reportErrorInfo(global, &extracted, .{});
}

/// XPathResult's types (DOM Level 3 XPath 1.4, resultType).
const Type = struct {
    const any = 0;
    const number = 1;
    const string = 2;
    const boolean = 3;
    const unordered_iterator = 4;
    /// The last two are one node: any one that there is, and the first.
    const any_unordered_node = 8;
    const last = 9;
};

/// evaluate() of a document or an XPathEvaluator: `source` at `node`. `node`'s document keeps the expression, compiled, for the next node
/// that a script asks it at. `owner` is the realm of the object that was asked, `realm` the result's.
pub fn evaluateSource(owner: runtime.Context, realm: runtime.Context, source: []const u8, resolver: ?runtime.BorrowedCallbackInterface, node: *Instance, kind: u16) anyerror!*Instance {
    const allocator = owner.allocator;
    const keeper = if (dom.live_collections.nodeDocument(node)) |document| dom.tree_ordered_map.keptExpressions(document) else null;
    if (keeper) |kept| if (kept[0].find(source)) |known| return evaluate(allocator, realm, known, node, kind);
    var compiled = try compile(allocator, owner, source, resolver);
    // The keeper is read again only where the page's resolver, which can do anything, was not asked.
    if (!compiled.asked_resolver) if (keeper) |kept| if (kept[0].keep(kept[1], compiled)) |known| return evaluate(allocator, realm, known, node, kind);
    defer compiled.deinit();
    return evaluate(allocator, realm, &compiled, node, kind);
}

/// evaluate(): `compiled` at `node`, converted to the type `kind`, as an XPathResult of `realm`.
pub fn evaluate(allocator: Allocator, realm: runtime.Context, compiled: *const Compiled, node: *Instance, kind: u16) anyerror!*Instance {
    const item = try itemOf(node);
    if (kind > Type.last) return error.NotSupportedError;
    var memory: dom.xpath.Memory = .init(allocator);
    defer memory.deinit();
    const answer = try dom.xpath.evaluate(compiled, &memory, item, switch (kind) {
        Type.any => null,
        Type.number => .number,
        Type.string => .string,
        Type.boolean => .boolean,
        else => .nodes,
    }, .{ .most = if (kind >= Type.any_unordered_node) 1 else std.math.maxInt(usize) });
    switch (answer) {
        .number => |number| return interfaces.XPathResult.initWith(realm.allocator, realm, .{ .result_type = @as(u16, Type.number), .number_value = number }),
        .string => |string| return interfaces.XPathResult.initWith(realm.allocator, realm, .{ .result_type = @as(u16, Type.string), .string_value = string }),
        .boolean => |boolean| return interfaces.XPathResult.initWith(realm.allocator, realm, .{ .result_type = @as(u16, Type.boolean), .boolean_value = boolean }),
        .nodes => |items| {
            var one: [1]*Instance = undefined;
            const nodes: []*Instance = if (items.len <= 1) one[0..items.len] else try memory.allocator().alloc(*Instance, items.len);
            for (items, nodes) |found, *out| out.* = try instanceOf(found);
            return interfaces.XPathResult.initWith(realm.allocator, realm, .{
                .result_type = if (kind == Type.any) @as(u16, Type.unordered_iterator) else kind,
                .nodes = @as([]const *Instance, nodes),
                .document = dom.live_collections.nodeDocument(node),
            });
        },
    }
}

/// `node` as XPath's data model has it. DOM Level 3 XPath 1.4: "NOT_SUPPORTED_ERR: The Node is not a type permitted as an XPath context
/// node", a doctype or a fragment.
fn itemOf(node: *Instance) anyerror!Item {
    const base = dom.instance_bridge.getNodeBase(node) orelse return error.InvalidStateError;
    switch (base.node_type) {
        dom.NodeBase.ELEMENT_NODE, dom.NodeBase.TEXT_NODE, dom.NodeBase.CDATA_SECTION_NODE, dom.NodeBase.PROCESSING_INSTRUCTION_NODE, dom.NodeBase.COMMENT_NODE, dom.NodeBase.DOCUMENT_NODE => {},
        dom.NodeBase.ATTRIBUTE_NODE => if (try interfaces.Attr.get_ownerElement(node)) |element| {
            for (0..dom.element_attributes.count(element)) |place| if (dom.element_attributes.existingNodeAt(element, place) == node)
                return .{ .node = dom.instance_bridge.getNodeBase(element) orelse return error.InvalidStateError, .attribute = @intCast(place) };
        },
        else => return error.NotSupportedError,
    }
    return .{ .node = base };
}

fn instanceOf(item: Item) anyerror!*Instance {
    const node = item.node.instance();
    if (!item.isAttribute()) return node;
    return try dom.element_attributes.nodeAt(node, item.attribute) orelse error.InvalidStateError;
}
