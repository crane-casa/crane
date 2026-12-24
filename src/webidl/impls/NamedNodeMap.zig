//! Implementation for NamedNodeMap interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-namednodemap
//! WHATWG DOM Standard §4.9.1
//!
//! A NamedNodeMap represents a collection of Attr objects. It's used for
//! Element.attributes and provides both indexed and named access.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const infra = @import("infra");
const NamedNodeMap = interfaces.NamedNodeMap;
const dom = @import("dom");
const InternalStateAccessor = @import("webidl").utils.InternalStateAccessor;

pub const State = NamedNodeMap.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
    NotFoundError,
    InUseAttributeError,
};

/// Internal state for NamedNodeMap implementation
pub const InternalState = struct {
    allocator: std.mem.Allocator,

    /// The element whose attribute list this map is.
    owner_element: ?*runtime.Instance = null,

    pub fn init(allocator: std.mem.Allocator) InternalState {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *InternalState) void {
        _ = self;
    }
};

/// Get internal state from instance using shared accessor
const Accessor = InternalStateAccessor(InternalState, State, *runtime.Instance);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Accessor.get(instance);
}

/// The element whose attribute list this map is, given at construction
/// (Element's attributes getter): DOM's NamedNodeMap "has an associated
/// element".
pub const construction_args = .{"element"};

/// NamedNodeMap's own construction steps.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    const state = instance.getState(State);
    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = InternalState.init(allocator);
    if (@hasField(@TypeOf(args), "element")) internal.owner_element = args.element;
    state.own._internal = internal;

    // Initialize length to 0
    state.own.length = 0;
}

/// NamedNodeMap's own teardown.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        internal.deinit();
        // CRITICAL: Clear the pointer after deinit to prevent double-free.
        // Without this, a second call to deinit (e.g., from both Element cleanup
        // and wrapper_cache cleanup) would try to deinit already-freed memory,
        // causing integer overflow crashes when ArrayList tries to free its
        // heap storage with corrupted slice.len.
        runtime.arenaOf(instance).destroy(InternalState, internal);
        state.own._internal = null;
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// The element this map is the attribute list of - live while it is.
fn ownerOf(instance: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    return internal.owner_element;
}

/// Getter for length: "the attribute list's size".
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-length
///
/// A NamedNodeMap is its element's attribute list, not a copy of it: every
/// member below reads the element when it is called.
pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    return kept_get_length(ownerOf(instance) orelse return 0);
}

// The members named `kept_`, here and below, are the ones they stand beside, of the map that `element` is given: of the one that
// it keeps for the page with no instance (codegen held_results.zig, "Kept objects"), and of any other, whose element it is.

pub fn kept_get_length(element: *runtime.Instance) anyerror!u32 {
    return @intCast(dom.element_attributes.count(element));
}

/// Operation: item(index) - "If index is equal to or greater than this's
/// attribute list's size, then return null. Otherwise, return this's
/// attribute list[index]."
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-item
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    return kept_call_item(ownerOf(instance) orelse return null, index);
}

pub fn kept_call_item(element: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    return dom.element_attributes.nodeAt(element, index);
}

// ----------------------------------------------------------------------------
// Direct members (src/webidl/codegen/direct_members.zig; lane bind621, GitHub
// #621): the attribute list's size, and the Attr script was handed before, by
// its place or its name. An Attr not made yet is the generic callback's to make.
// ----------------------------------------------------------------------------

inline fn ownerOfState(state: *const State) error{AskGeneric}!*const dom.NodeBase {
    const internal = state.own._internal orelse return error.AskGeneric;
    return dom.node_base.ofState((internal.owner_element orelse return error.AskGeneric).state);
}

pub inline fn direct_length(state: *const State) error{AskGeneric}!u32 {
    return kept_direct_length(try ownerOfState(state));
}

pub inline fn kept_direct_length(element: *const dom.NodeBase) u32 {
    return @intCast(dom.element_data.ofElement(element).data.stored().len);
}

pub inline fn direct_item(state: *const State, index: u32) error{AskGeneric}!?*const dom.NodeBase {
    return kept_direct_item(try ownerOfState(state), index);
}

pub inline fn kept_direct_item(element: *const dom.NodeBase, index: u32) error{AskGeneric}!?*const dom.NodeBase {
    if (dom.element_attributes.existingNodeAt(@constCast(element.instance()), index)) |made| return dom.node_base.ofState(made.state);
    return if (index >= kept_direct_length(element)) null else error.AskGeneric;
}

/// getNamedItem(qualifiedName), and `map[qualifiedName]`: the supported property names are the attributes' qualified names.
/// A name with an upper case letter is another question for each of the two - getNamedItem lowercases it for an HTML element
/// of an HTML document (DOM 4.9 "get an attribute by name" step 1), which has no such property (`getSupportedPropertyNames`
/// step 2) - and is the generic callbacks'.
pub fn direct_getNamedItem(state: *const State, qualifiedName: *dom.CallText) error{AskGeneric}!?*const dom.NodeBase {
    return kept_direct_getNamedItem(try ownerOfState(state), qualifiedName);
}

pub inline fn kept_direct_getNamedItem(element: *const dom.NodeBase, qualifiedName: *dom.CallText) error{AskGeneric}!?*const dom.NodeBase {
    if (!qualifiedName.isLowercase()) return error.AskGeneric;
    const index = dom.element_data.ofElement(element).indexOfQualifiedName(qualifiedName.bytes()) orelse return null;
    return dom.node_base.ofState((dom.element_attributes.existingNodeAt(@constCast(element.instance()), index) orelse return error.AskGeneric).state);
}

/// Operation: getNamedItem(qualifiedName) - "getting an attribute given
/// qualifiedName and element".
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-getnameditem
pub fn call_getNamedItem(instance: *runtime.Instance, qualifiedName: runtime.DOMString) anyerror!?*runtime.Instance {
    return kept_call_getNamedItem(ownerOf(instance) orelse return null, qualifiedName);
}

pub fn kept_call_getNamedItem(element: *runtime.Instance, qualifiedName: runtime.DOMString) anyerror!?*runtime.Instance {
    return interfaces.Element.call_getAttributeNode(element, qualifiedName);
}

/// Operation: getNamedItemNS(namespace, localName)
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-getnameditemns
pub fn call_getNamedItemNS(instance: *runtime.Instance, namespace: ?runtime.DOMString, localName: runtime.DOMString) anyerror!?*runtime.Instance {
    return kept_call_getNamedItemNS(ownerOf(instance) orelse return null, namespace, localName);
}

pub fn kept_call_getNamedItemNS(element: *runtime.Instance, namespace: ?runtime.DOMString, localName: runtime.DOMString) anyerror!?*runtime.Instance {
    return interfaces.Element.call_getAttributeNodeNS(element, namespace, localName);
}

/// Operation: setNamedItem(attr) - "setting an attribute given attr and
/// element".
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-setnameditem
pub fn call_setNamedItem(instance: *runtime.Instance, attr: *runtime.Instance) anyerror!?*runtime.Instance {
    return kept_call_setNamedItem(ownerOf(instance) orelse return error.InvalidState, attr);
}

pub fn kept_call_setNamedItem(element: *runtime.Instance, attr: *runtime.Instance) anyerror!?*runtime.Instance {
    return interfaces.Element.call_setAttributeNode(element, attr);
}

/// Operation: setNamedItemNS(attr)
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-setnameditemns
pub fn call_setNamedItemNS(instance: *runtime.Instance, attr: *runtime.Instance) anyerror!?*runtime.Instance {
    return kept_call_setNamedItemNS(ownerOf(instance) orelse return error.InvalidState, attr);
}

pub fn kept_call_setNamedItemNS(element: *runtime.Instance, attr: *runtime.Instance) anyerror!?*runtime.Instance {
    return interfaces.Element.call_setAttributeNodeNS(element, attr);
}

/// Operation: removeNamedItem(qualifiedName)
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-removenameditem
///
/// "1. Let attr be the result of removing an attribute given qualifiedName
/// and element. 2. If attr is null, then throw a "NotFoundError"
/// DOMException. 3. Return attr." The node removing hands back is the one
/// getAttributeNode names, so the element's own members do both steps.
pub fn call_removeNamedItem(instance: *runtime.Instance, qualifiedName: runtime.DOMString) anyerror!*runtime.Instance {
    return kept_call_removeNamedItem(ownerOf(instance) orelse return error.NotFoundError, qualifiedName);
}

pub fn kept_call_removeNamedItem(element: *runtime.Instance, qualifiedName: runtime.DOMString) anyerror!*runtime.Instance {
    const attr = (try interfaces.Element.call_getAttributeNode(element, qualifiedName)) orelse return error.NotFoundError;
    return interfaces.Element.call_removeAttributeNode(element, attr);
}

/// Operation: removeNamedItemNS(namespace, localName) - the same, by
/// namespace and local name.
/// Spec: https://dom.spec.whatwg.org/#dom-namednodemap-removenameditemns
pub fn call_removeNamedItemNS(instance: *runtime.Instance, namespace: ?runtime.DOMString, localName: runtime.DOMString) anyerror!*runtime.Instance {
    return kept_call_removeNamedItemNS(ownerOf(instance) orelse return error.NotFoundError, namespace, localName);
}

pub fn kept_call_removeNamedItemNS(element: *runtime.Instance, namespace: ?runtime.DOMString, localName: runtime.DOMString) anyerror!*runtime.Instance {
    const attr = (try interfaces.Element.call_getAttributeNodeNS(element, namespace, localName)) orelse return error.NotFoundError;
    return interfaces.Element.call_removeAttributeNode(element, attr);
}

// ============================================================================
// Internal helper functions
// ============================================================================

/// The supported property names.
/// Spec: https://dom.spec.whatwg.org/#ref-for-dfn-supported-property-names
///
/// "1. Let names be the qualified names of the attributes in this NamedNodeMap
/// object's attribute list, with duplicates omitted, in order.
/// 2. If this NamedNodeMap object's element is in the HTML namespace and its
/// node document is an HTML document, then for each name of names: if name,
/// in ASCII lowercase, is not name, remove name from names."
pub fn getSupportedPropertyNames(instance: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
    return kept_getSupportedPropertyNames(ownerOf(instance) orelse return &[_]runtime.DOMString{}, allocator);
}

pub fn kept_getSupportedPropertyNames(element: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
    const lowercase_only = isHtmlElementInHtmlDocument(element);

    var names: std.ArrayList(runtime.DOMString) = .empty;
    errdefer {
        for (names.items) |*name| name.deinit(allocator);
        names.deinit(allocator);
    }

    var index: usize = 0;
    while (dom.element_attributes.at(element, index)) |attribute| : (index += 1) {
        const qualified = if (attribute.prefix) |prefix|
            try std.fmt.allocPrint(allocator, "{s}:{s}", .{ prefix, attribute.local_name })
        else
            try allocator.dupe(u8, attribute.local_name);
        var name = runtime.DOMString.initOwned(qualified);

        const has_upper = for (qualified) |c| {
            if (std.ascii.isUpper(c)) break true;
        } else false;
        const duplicate = for (names.items) |existing| {
            if (std.mem.eql(u8, existing.asSlice(), qualified)) break true;
        } else false;
        if (duplicate or (lowercase_only and has_upper)) {
            name.deinit(allocator);
            continue;
        }
        try names.append(allocator, name);
    }

    return names.toOwnedSlice(allocator);
}

/// "element is in the HTML namespace and its node document is an HTML
/// document", asked through Element's own members.
fn isHtmlElementInHtmlDocument(element: *runtime.Instance) bool {
    var namespace = (interfaces.Element.get_namespaceURI(element) catch return false) orelse return false;
    defer namespace.deinit(element.ctx.allocator);
    if (!std.mem.eql(u8, namespace.asSlice(), infra.namespaces.HTML_NAMESPACE)) return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch return false) orelse return false;
    return dom.document_internals.getDocumentType(document) == .html;
}
