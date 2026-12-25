//! Implementation for Attr interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-attr
//! WHATWG DOM Standard §4.9
//!
//! Attr nodes represent attributes on elements.
//! Attributes have a namespace, namespace prefix, local name, value, and element.
//!
//! Migrated from: webidl/src/dom/Attr.zig

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const Attr = interfaces.Attr;

// Import DOM algorithms
const dom = @import("dom");
const NodeBase = dom.NodeBase;

pub const State = Attr.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
};

const names = dom.attribute_names;
const values = dom.attribute_values;

/// Internal state for Attr implementation
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`): an attribute is one block.
    pub const embedded_in_state = true;

    /// One that is no element's holds its name and its value, and nothing
    /// else: how it is freed without its destruction chain
    /// (dom.plain_teardown).
    pub const plain_teardown: dom.plain_teardown.Level = .{ .attribute = .{
        .name = @offsetOf(InternalState, "name"),
        .value = @offsetOf(InternalState, "value"),
        .element = @offsetOf(InternalState, "element"),
    } };

    /// The attribute's namespace, namespace prefix and local name: the number
    /// that an element's list has for the three (dom.attribute_names).
    /// COUNTED. Blink's Attr has a QualifiedName, WebKit's too, Gecko's a
    /// NodeInfo: one record for every attribute of the name.
    name: names.NameId,

    /// The attribute's value while it is no element's (dom.attribute_values).
    /// COUNTED. While `element` is set the value lives in that element's
    /// attribute list, and this is unused.
    value: values.ValueId = .empty,

    /// The element this attribute belongs to (null or an element); the slab
    /// generation tells a live element from a freed slot in a teardown sweep.
    element: ?*runtime.Instance = null,
    element_generation: u64 = 0,
    /// Whether `element_slot`'s edge holds `element`.
    element_traced: bool = false,
};

const Registry = runtime.OwnState(State, InternalState);

fn getInternal(instance: *const runtime.Instance) ?*InternalState {
    return Registry.get(instance);
}

/// Its namespace, namespace prefix and local name. BORROWED: its Browser's
/// table's, while the attribute counts them.
fn nameOf(instance: *const runtime.Instance, internal: *const InternalState) *const names.QualifiedName {
    return names.record(names.tableOf(runtime.BrowserScope.ofInstance(instance)), internal.name);
}

/// The value it has of its own. BORROWED, as its name is.
fn ownValue(instance: *const runtime.Instance, internal: *const InternalState) []const u8 {
    return values.bytesIn(values.tableOf(runtime.BrowserScope.ofInstance(instance)), internal.value);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // The hook elements give and take their attribute nodes through.
    dom.attr_nodes.install(.{ .name = &nameHook, .attach = &attachHook, .detach = &detachHook });
}

/// What an attribute is given at construction (`initWith`): `named`, the
/// number of its name, with a reference on it that is the attribute's from
/// here (dom.attr_nodes.make). DOM 4.9.2 "new attribute"; there is none
/// without a name.
pub const construction_args = .{"named"};

/// Attr's own construction steps: the generated chain runs Node's first.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    Registry.createFor(StateType, instance).* = .{ .name = args.named };
}

/// The member an attribute keeps its element in (engine.traceChild): an Attr
/// script holds keeps its element, and through it the element's tree and
/// document, for as long as it is the element's. Blink: Attr::Trace visits
/// element_ (core/dom/attr.cc); WebKit's Attr holds a WeakPtr and keeps the
/// element through its wrapper's opaque root. It was a generation-checked
/// pointer, so `attr.ownerElement` read null once script let the element go
/// (lane ownerdoc, crane/od-attr-keeps-element-and-document.html). An Attr is
/// made when script asks for it (Element's ensureAttrNode, which wraps it
/// through the element's own edge to it); until its wrapper is made the edge
/// waits, the element held strongly, and `deinit` lets it go.
///
/// An edge and not a count (GitHub #785, dom.node_holds): native code asks for
/// Attr nodes of elements script never touched (an XPath attribute step), and
/// the element's own edge to the Attr is a strong hold until the element has a
/// wrapper or is torn down, which a count held here would put off for good
/// (tests/html/evt657_r7_untouched_owner_test.zig). This edge gives the
/// element its wrapper, and the two go together.
// traced-edges: to-node: the element keeps its Attr nodes, by an edge that is a strong hold while it has no wrapper: a count back is a cycle
const element_slot: engine.TracedSlot = .{ .name = "ownerElement", .to_node = .kept_by_the_node };

/// Keep `element` as `instance`'s element (`element_slot`), or let the one it
/// kept go.
fn keepElement(instance: *runtime.Instance, internal: *InternalState, element: ?*runtime.Instance) void {
    if (element) |el| {
        // traced-edges: leak-shape: the element is read only through liveElement, which checks its slab generation, so a lost edge reads as no element, never a freed one
        engine.traceChild(instance, el, element_slot);
        internal.element_traced = true;
    } else if (internal.element_traced) {
        internal.element_traced = false;
        engine.forgetTracedChild(instance, element_slot);
    }
}

/// This attribute's element, if it has one that is still alive.
fn liveElement(internal: *const InternalState) ?*runtime.Instance {
    const element = internal.element orelse return null;
    if (runtime.SlabAllocator.generationOf(element) != internal.element_generation) return null;
    return element;
}

/// `dom.attr_nodes.nameOf`.
fn nameHook(instance: *const runtime.Instance) ?names.NameId {
    return (getInternal(instance) orelse return null).name;
}

/// `dom.attr_nodes.attach`: "set attribute's element to element" and "set
/// attribute's node document to element's node document".
fn attachHook(instance: *runtime.Instance, element: *runtime.Instance) dom.attr_nodes.Error!void {
    setOwnerElement(instance, element) catch return error.InvalidStateError;
}

/// `dom.attr_nodes.detach`: "set attribute's element to null", keeping the
/// value the element's list held for it.
fn detachHook(instance: *runtime.Instance, value: []const u8) dom.attr_nodes.Error!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    try setDetachedValue(instance, internal, value);
    internal.element = null;
    internal.element_generation = 0;
    keepElement(instance, internal, null);
}

/// Attr's own teardown: the generated chain runs Node's after it. (One that
/// no deinit reaches leaves its name and its value to its Browser's tables,
/// which end with it.)
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (getInternal(instance)) |internal| {
        // An Attr its wrapper's collection frees has no edge left to end; one
        // freed unwrapped lets go of the element waiting for its wrapper.
        if (internal.element_traced) engine.forgetTracedChild(instance, element_slot);
        const scope = runtime.BrowserScope.ofInstance(instance);
        names.release(scope, internal.name);
        values.release(scope, internal.value);
    }
    Registry.remove(instance);
}

// =============================================================================
// Getters - DOM §4.9
// =============================================================================

// Direct members (codegen direct_members.zig): BORROWED, for the binding to hand over.

inline fn heldBy(attr: *const NodeBase) error{AskGeneric}!*const InternalState {
    return getInternal(attr.instance()) orelse error.AskGeneric;
}

inline fn nameHeldBy(attr: *const NodeBase) error{AskGeneric}!*const names.QualifiedName {
    return nameOf(attr.instance(), try heldBy(attr));
}

pub fn direct_namespaceURI(attr: *const NodeBase) error{AskGeneric}!?[]const u8 {
    return (try nameHeldBy(attr)).namespace_uri;
}

pub fn direct_prefix(attr: *const NodeBase) error{AskGeneric}!?[]const u8 {
    return (try nameHeldBy(attr)).prefix;
}

pub fn direct_localName(attr: *const NodeBase) error{AskGeneric}![]const u8 {
    return (try nameHeldBy(attr)).local_name;
}

/// The qualified name of an attribute with a prefix is put together, the getter's.
pub fn direct_name(attr: *const NodeBase) error{AskGeneric}![]const u8 {
    const name = try nameHeldBy(attr);
    if (name.prefix != null) return error.AskGeneric;
    return name.local_name;
}

pub fn direct_value(attr: *const NodeBase) error{AskGeneric}![]const u8 {
    return valueOf(attr.instance(), try heldBy(attr));
}

pub fn direct_ownerElement(attr: *const NodeBase) error{AskGeneric}!?*const runtime.Instance {
    return liveElement(try heldBy(attr));
}

/// An attribute with an element has its value in that element's list: read there, so that a change made through setAttribute shows.
fn valueOf(instance: *const runtime.Instance, internal: *const InternalState) []const u8 {
    const attributes = dom.element_data.of(liveElement(internal) orelse return ownValue(instance, internal)) orelse return ownValue(instance, internal);
    const name = nameOf(instance, internal);
    return attributes.findValue(name.namespace_uri, name.local_name) orelse ownValue(instance, internal);
}

/// Getter for namespaceURI
/// DOM §4.9 - Returns this's namespace.
pub fn get_namespaceURI(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // `DOMString?`: no namespace is null, not "".
    const ns = nameOf(instance, internal).namespace_uri orelse return null;
    // Clone to transfer ownership to caller (interface layer will free)
    return try runtime.DOMString.initDupe(instance.ctx.allocator, ns);
}

/// Getter for prefix
/// DOM §4.9 - Returns this's namespace prefix.
pub fn get_prefix(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // `DOMString?`: no prefix is null, not "".
    const p = nameOf(instance, internal).prefix orelse return null;
    // Clone to transfer ownership to caller (interface layer will free)
    return try runtime.DOMString.initDupe(instance.ctx.allocator, p);
}

/// Getter for localName
/// DOM §4.9 - Returns this's local name.
pub fn get_localName(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // Clone to transfer ownership to caller (interface layer will free)
    return try runtime.DOMString.initDupe(instance.ctx.allocator, nameOf(instance, internal).local_name);
}

/// Getter for name
/// DOM §4.9 - Returns this's qualified name.
/// The qualified name is local name if namespace prefix is null,
/// otherwise it's prefix + ":" + local name.
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const name = nameOf(instance, internal);
    if (name.prefix) |p| {
        // Use instance.ctx.allocator for returned strings (interface layer will free)
        return runtime.DOMString.initOwned(try std.fmt.allocPrint(instance.ctx.allocator, "{s}:{s}", .{ p, name.local_name }));
    }
    // No prefix, clone local name to transfer ownership to caller
    return try runtime.DOMString.initDupe(instance.ctx.allocator, name.local_name);
}

/// Getter for value
/// DOM §4.9 - Returns this's value.
pub fn get_value(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // Clone to transfer ownership to caller (interface layer will free)
    return try runtime.DOMString.initDupe(instance.ctx.allocator, valueOf(instance, internal));
}

/// Getter for ownerElement
/// DOM §4.9 - Returns this's element.
pub fn get_ownerElement(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return liveElement(internal);
}

/// Getter for specified
/// DOM §4.9 - Always returns true (this is a legacy attribute).
pub fn get_specified(instance: *runtime.Instance) anyerror!bool {
    _ = instance;
    return true;
}

// =============================================================================
// Setters - DOM §4.9
// =============================================================================

/// Setter for value
/// DOM §4.9 - Sets this's value.
/// Steps: Set an existing attribute value with this and the given value.
pub fn set_value(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const new_value = value.asSlice();

    // "Set an existing attribute value":
    // Step 1: "If attribute's element is null, then set attribute's value to
    // value and return."
    const element = liveElement(internal) orelse return setDetachedValue(instance, internal, new_value);

    // Step 2: "Let element be attribute's element."
    // Step 3: "Let verifiedValue be the result of calling get trusted type
    // compliant attribute value with attribute's local name, attribute's
    // namespace, element, and value." A default policy runs script, which
    // can move this attribute to another element or remove it. (Its name is
    // its own for good.)
    const allocator = runtime.allocatorOf(instance);
    const name = nameOf(instance, internal);
    const verified = try dom.trusted_types.getCompliantAttributeValue(allocator, name.local_name, name.namespace_uri, element, .{ .string = new_value });
    defer allocator.free(verified);

    // Step 4: "If attribute's element is null, then set attribute's value to
    // verifiedValue and return."
    const current = liveElement(internal) orelse return setDetachedValue(instance, internal, verified);

    // Step 5: "Change attribute to verifiedValue" - in its element's list,
    // which queues the record and runs the attribute change steps.
    try dom.element_attributes.change(current, name.namespace_uri, name.local_name, verified);
}

/// `set_value` of an attribute that is no element's (step 1 of "set an existing attribute value"), a direct member (codegen
/// direct_members.zig): its value is its own, and nobody is told. An element's is the setter's.
pub fn direct_set_value(attr: *NodeBase, value: *dom.CallText) error{AskGeneric}!void {
    const instance = attr.instance();
    const internal = getInternal(instance) orelse return error.AskGeneric;
    if (liveElement(internal) != null) return error.AskGeneric;
    const scope = runtime.BrowserScope.ofInstance(instance);
    const given = values.internText(scope, value) catch return error.AskGeneric;
    values.release(scope, internal.value);
    internal.value = given;
}

/// A detached attribute's value is its own.
fn setDetachedValue(instance: *const runtime.Instance, internal: *InternalState, value: []const u8) error{OutOfMemory}!void {
    const scope = runtime.BrowserScope.ofInstance(instance);
    const given = try values.intern(scope, value);
    values.release(scope, internal.value);
    internal.value = given;
}

// =============================================================================
// Helper Functions
// =============================================================================

/// Set the owner element
///
/// An attribute's node document is its element's (DOM "attribute" concept):
/// taken here, because every path that hands an element's attribute to script
/// creates the Attr and then sets its element. Without it `attr.baseURI`
/// threw InvalidStateError, having no document to ask.
pub fn setOwnerElement(instance: *runtime.Instance, element: ?*runtime.Instance) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    internal.element = element;
    internal.element_generation = if (element) |el| runtime.SlabAllocator.generationOf(el) else 0;
    keepElement(instance, internal, element);
    if (element) |el| {
        if (interfaces.Node.get_ownerDocument(el) catch null) |document| {
            try dom.node_document.set(instance, document);
        }
    }
}
