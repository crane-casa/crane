//! DOM § 4.9 an element's attribute list, as the hook the rest of the engine
//! reaches it through where no IDL member fits.
//!
//! The list is Element's state (its type is `dom.element_data.ElementData`,
//! which the tree reads in place). Every WRITE goes through here, into
//! Element, so that "handle attribute changes" runs for it: the mutation
//! record, the custom element reaction and the attribute change steps.
//! `set` and `remove` are DOM's "set an attribute value" and "remove an
//! attribute by namespace and local name" - the steps HTML's reflection
//! ("set / delete the content attribute", HTML 2.6.1) and other algorithms
//! name - so an algorithm calls them, not the [CEReactions] IDL members,
//! whose generated functions would open a reaction scope of their own inside
//! the outer algorithm (tmp/plans/impls-boundary-design.md 3.1).
//!
//! "Clone a single node" - in the Node impl, an ancestor of Element - must
//! copy the list exactly: namespace,
//! prefix, local name and value, with none of the validation or lowercasing
//! that `setAttribute` and `setAttributeNS` apply to script's input, which
//! would reject or alter names the list legitimately holds (`setAttribute`
//! stores "a:b" as a local name; `setAttributeNS(null, "FOO", v)` keeps its
//! case). An Attr node reads and changes its attribute here, and a
//! NamedNodeMap walks the list by index. None of them may call into the
//! Element impl, so the Element impl installs the implementation here once,
//! at process start (its installHooks).
//!
//! lint-impls: hook for Element
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const std = @import("std");
const runtime = @import("runtime");
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");
const work_counts = @import("work_counts.zig");
const Copies = @import("attribute_change_steps.zig").Copies;
const CallText = @import("call_text.zig").CallText;
const NameId = attribute_names.NameId;
const ValueId = attribute_values.ValueId;
const NodeBase = @import("node_base.zig").NodeBase;
const Property = @import("css").properties.Property;

/// The shared attribute blocks a parser's elements take theirs from
/// (dom.element_data.SharingCache): its document's cache, which the parser
/// reaches through its run (`ParserRun.blocks()`) for each element it
/// creates.
pub const SharingCache = @import("element_data.zig").SharingCache;

/// A parser run's share in its document's cache (dom.attribute_block_cache.
/// Run): `begin` with the document when the run starts, `blocks()` for
/// `setParsed`, `end` on every path the run ends by.
pub const ParserRun = @import("attribute_block_cache.zig").Run;

pub const Error = error{ InvalidStateError, OutOfMemory };

/// One attribute of a list. Borrowed from its name and value records: valid
/// until that attribute next changes or goes (dom.element_data).
pub const Attribute = struct {
    namespace: ?[]const u8,
    prefix: ?[]const u8,
    local_name: []const u8,
    value: []const u8,
    /// `append` copies it from the node a clone is made of (DOM "clone a
    /// single node" step 3), which some attribute change steps tell apart -
    /// the style attribute's CSP check (Element). Never set by a list read.
    by_cloning: bool = false,
};

/// An attribute of a parser's list (html_core.parser.fast_fragment): in no namespace and with no
/// prefix, its name in lower case, both BORROWED from the parse.
pub const ScannedAttribute = struct { name: []const u8, value: []const u8 };

/// The most attributes an element of a parser's list has: the scan leaves one with more to the
/// tokenizer.
pub const max_scanned = 16;

/// The ids in its Browser's tables of the attribute names and values that one parser's list met last:
/// a list's rows repeat both, and the table is asked once for a run of them. No id is counted here,
/// and an element of the list may have let go of its own since (an allocation failed half way
/// through its attributes; the parser inserted it and its nonce was hidden): the table says whether
/// the id is still good (`retainIf`).
pub const ScannedIds = struct {
    names: [slots]Name = @splat(.{}),
    values: [slots]Value = @splat(.{}),

    const slots = 8;
    const Name = struct { word: u64 = 0, id: attribute_names.NameId = @fromBackingInt(0) };
    const Value = struct { word: u64 = 0, id: attribute_values.ValueId = .empty };

    /// The id of `bytes` as an attribute's name in no namespace, a counted reference.
    pub inline fn name(self: *ScannedIds, scope: *runtime.BrowserScope, bytes: []const u8) error{OutOfMemory}!attribute_names.NameId {
        if (bytes.len > 8) return attribute_names.intern(scope, null, null, bytes);
        const word = wordOf(bytes);
        const kept = &self.names[slotOf(word)];
        if (kept.word == word and attribute_names.retainIf(scope, kept.id, bytes)) return kept.id;
        const id = try attribute_names.intern(scope, null, null, bytes);
        kept.* = .{ .word = word, .id = id };
        return id;
    }

    /// The id of `bytes` as an attribute's value, a counted reference.
    pub inline fn value(self: *ScannedIds, scope: *runtime.BrowserScope, bytes: []const u8) error{OutOfMemory}!attribute_values.ValueId {
        if (bytes.len == 0) return .empty;
        const first = wordOf(bytes[0..@min(bytes.len, 8)]);
        const word = if (bytes.len <= 8) first else first ^ std.math.rotl(u64, wordOf(bytes[bytes.len - 8 ..]), 21);
        const kept = &self.values[slotOf(word)];
        if (kept.word == word and attribute_values.retainIf(scope, kept.id, bytes)) return kept.id;
        const id = try attribute_values.intern(scope, bytes);
        kept.* = .{ .word = word, .id = id };
        return id;
    }

    inline fn slotOf(word: u64) usize {
        // The high bits of a product by the golden ratio: Fibonacci hashing.
        const bits = comptime @as(usize, std.math.log2_int(usize, slots));
        return @intCast((word *% 0x9E37_79B9_7F4A_7C15) >> (64 - bits));
    }

    /// One to eight bytes as one word. Two names give one word only when they are one name: neither
    /// has a zero byte (the scan takes no NUL).
    inline fn wordOf(bytes: []const u8) u64 {
        const n = bytes.len;
        if (n >= 4) return @as(u64, std.mem.readInt(u32, bytes[0..4], .little)) | @as(u64, std.mem.readInt(u32, bytes[n - 4 ..][0..4], .little)) << @intCast(8 * (n - 4));
        return @as(u64, bytes[0]) | @as(u64, bytes[n / 2]) << @intCast(8 * (n / 2)) | @as(u64, bytes[n - 1]) << @intCast(8 * (n - 1));
    }
};

/// Who changes an attribute the direct way, and so what becomes of the one thing a custom element is told of it: the reaction
/// of an element whose definition observes the name (HTML 4.13.6, "enqueue a custom element callback reaction").
pub const Writer = enum {
    /// A direct member (codegen's direct_members.zig): no [CEReactions] scope is open for it, and its own exit runs the reaction
    /// (custom_elements.oweReaction).
    member,
    /// A step of an algorithm: the reaction waits where any other of that algorithm's does.
    algorithm,
};

/// What the Element impl supplies.
pub const Implementation = struct {
    at: *const fn (element: *runtime.Instance, index: usize) ?Attribute,
    count: *const fn (element: *runtime.Instance) usize,
    append: *const fn (element: *runtime.Instance, attribute: Attribute) Error!void,
    change: *const fn (element: *runtime.Instance, namespace: ?[]const u8, local_name: []const u8, value: []const u8) Error!void,
    set: *const fn (element: *runtime.Instance, local_name: []const u8, value: []const u8, prefix: ?[]const u8, namespace: ?[]const u8) Error!void,
    set_directly: *const fn (element: *NodeBase, name: NameId, value: *CallText) error{AskGeneric}!void,
    set_value_directly: *const fn (element: *NodeBase, name: NameId, value: ValueId, writer: Writer) error{AskGeneric}!void,
    set_class_directly: *const fn (element: *NodeBase, value: ValueId) error{AskGeneric}!void,
    set_named_directly: *const fn (element: *NodeBase, name: *CallText, value: *CallText) error{AskGeneric}!void,
    remove: *const fn (element: *runtime.Instance, namespace: ?[]const u8, local_name: []const u8) void,
    remove_directly: *const fn (element: *NodeBase, name: NameId, writer: Writer) error{AskGeneric}!void,
    node_at: *const fn (element: *runtime.Instance, index: usize) Error!?*runtime.Instance,
    existing_node_at: *const fn (element: *runtime.Instance, index: usize) ?*runtime.Instance,
    set_parsed: *const fn (element: *runtime.Instance, attributes: []const Attribute, cache: ?*SharingCache) Error!void,
    set_scanned: *const fn (element: *runtime.Instance, attributes: []const ScannedAttribute, cache: ?*SharingCache, copies: *Copies, ids: *ScannedIds) Error!void,
    run_new_steps: *const fn (element: *runtime.Instance, copies: *Copies) void,
    clone_from: *const fn (copy: *runtime.Instance, node: *runtime.Instance) Error!void,
    style_write: *const fn (element: *runtime.Instance) ?StyleWrite,
    style_set: *const fn (write: *const StyleWrite, plain: bool) Error!void,
    set_style_directly: *const fn (element: *runtime.Instance, property: Property, given: *const StyleGiven) error{ AskGeneric, OutOfMemory }!void,
};

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by Element's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// The attribute at `index` in `element`'s attribute list, in order; null
/// past the end, or for a node that is not an element.
pub fn at(element: *runtime.Instance, index: usize) ?Attribute {
    const impl = implementation.get() orelse return null;
    return impl.at(element, index);
}

/// The number of attributes in `element`'s list; 0 for a non-element.
pub fn count(element: *runtime.Instance) usize {
    const impl = implementation.get() orelse return 0;
    return impl.count(element);
}

/// DOM "append an attribute": a new attribute with exactly these fields,
/// appended to `element` - "handle attribute changes" and all.
pub fn append(element: *runtime.Instance, attribute: Attribute) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.append(element, attribute);
}

/// HTML 13.2.6.1 "create an element for a token": "Append each attribute in
/// the given token to element", for an element the parser just created,
/// with no attributes yet. The list is set at once - from `cache`, its
/// document's (`ParserRun.blocks()`), shared with every element whose set is
/// equal - and then "handle attribute changes" runs for each attribute, in
/// order. Blink (Element::
/// ParserSetAttributes) and WebKit (Element::parserSetAttributes) do the
/// same: their elements' change steps see the whole token's list.
pub fn setParsed(element: *runtime.Instance, attributes: []const Attribute, cache: ?*SharingCache) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.set_parsed(element, attributes, cache);
}

/// `setParsed` for an element of a parser's list that was just made (dom.node_copy.ScannedBirth): it
/// has no parent and no rare data, and nothing observes it. "Handle attribute changes" runs for each
/// attribute whose name has a step that can act on such an element, as for a clone's copy
/// (attribute_change_steps.actsOnCopy); for any other name each of its steps does nothing.
pub fn setScanned(element: *runtime.Instance, attributes: []const ScannedAttribute, cache: ?*SharingCache, copies: *Copies, ids: *ScannedIds) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.set_scanned(element, attributes, cache, copies, ids);
}

/// The change steps of `setScanned` for `element`, which was given its whole list (`ParserRun.texts`).
pub fn runNewSteps(element: *runtime.Instance, copies: *Copies) void {
    const impl = implementation.get() orelse return;
    impl.run_new_steps(element, copies);
}

/// DOM "clone a single node" step 3 for element `copy`, which has no
/// attributes yet: a copy of each attribute of `node`'s list, appended to
/// `copy` - the list SHARED with `node` until either writes it (Blink's
/// Element::CloneAttributesFrom, WebKit's Element::
/// cloneAttributesFromElement), then "handle attribute changes" for each, as
/// a copied attribute (`Attribute.by_cloning`).
pub fn cloneFrom(copy: *runtime.Instance, node: *runtime.Instance) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.clone_from(copy, node);
}

/// DOM "change an attribute": the one with this namespace and local name,
/// to `value` - "handle attribute changes" and all.
pub fn change(element: *runtime.Instance, namespace: ?[]const u8, local_name: []const u8, value: []const u8) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.change(element, namespace, local_name, value);
}

/// "Set an attribute value"'s optional arguments.
pub const SetOptions = struct {
    /// The prefix an attribute made for the value gets; null by default.
    prefix: ?[]const u8 = null,
    /// The attribute's namespace; null by default.
    namespace: ?[]const u8 = null,
};

/// DOM "set an attribute value": change the attribute with this namespace
/// and local name to `value`, or append a new one (with `options.prefix`)
/// when there is none - "handle attribute changes" and all. The setter steps
/// of a reflected content attribute (HTML 2.6.1 "set the content
/// attribute").
///
/// Spec: https://dom.spec.whatwg.org/#concept-element-attributes-set-value
pub fn set(element: *runtime.Instance, local_name: []const u8, value: []const u8, options: SetOptions) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    if (options.prefix == null and options.namespace == null and setQuietly(element, &impl, local_name, value)) return;
    return impl.set(element, local_name, value, options.prefix, options.namespace);
}

/// `set` of a static name where nobody is told of the change, as a direct member makes it (`setDirectly`): most of what a page
/// sets through a property - `a.href`, `label.htmlFor`, `button.disabled` - is such an attribute. False, and nothing done, for
/// any other change.
fn setQuietly(element: *runtime.Instance, impl: *const Implementation, local_name: []const u8, value: []const u8) bool {
    const node = quietElement(element) orelse return false;
    const name = attribute_names.staticLocalId(local_name) orelse return false;
    const scope = runtime.BrowserScope.ofInstance(element);
    const number = attribute_values.intern(scope, value) catch return false;
    impl.set_value_directly(node, name, number, .algorithm) catch {
        attribute_values.release(scope, number);
        return false;
    };
    work_counts.add(.quiet_attributes);
    return true;
}

/// `element`'s node, for a change made the direct way; null where a test wants none so (node_steps.overrideDirectForTest).
inline fn quietElement(element: *runtime.Instance) ?*NodeBase {
    if (!@import("node_steps.zig").directWritesNow()) return null;
    const node = @import("node_base.zig").ofLiveNode(element) orelse return null;
    return if (node.node_type == NodeBase.ELEMENT_NODE) node else null;
}

/// `set` for a direct member (codegen's direct_members.zig): the static name `name`, in no
/// namespace, of `element`, an element, to `value`. error.AskGeneric with nothing done when
/// anything but the element's tree is told of the change, or no memory is left for it.
pub fn setDirectly(element: *NodeBase, name: NameId, value: *CallText) error{AskGeneric}!void {
    // Read in place: a call of every direct writer but Element's own.
    if (implementation.read().*) |*impl| return impl.set_directly(element, name, value);
    return error.AskGeneric;
}

/// `setDirectly` for a value that has a number already: the element's list takes the caller's
/// reference on it, which stays the caller's when the answer is error.AskGeneric.
pub fn setValueDirectly(element: *NodeBase, name: NameId, value: ValueId) error{AskGeneric}!void {
    if (implementation.read().*) |*impl| return impl.set_value_directly(element, name, value, .member);
    return error.AskGeneric;
}

/// `setValueDirectly` of the attribute `class`, which a class list writes: with its name known where the code is made, half of
/// what a direct writer asks of a name is no question.
pub fn setClassDirectly(element: *NodeBase, value: ValueId) error{AskGeneric}!void {
    if (implementation.read().*) |*impl| return impl.set_class_directly(element, value);
    return error.AskGeneric;
}

/// An element whose declarations CSSOM is about to change, and what the change
/// and the steps after it read of it, found once for all of them. BORROWED,
/// and good until script runs.
pub const StyleWrite = struct {
    element: *runtime.Instance,
    node: *NodeBase,
    /// Its node document's own node.
    document: *NodeBase,
    data: *@import("element_data.zig").ElementData,
    /// Where its style state is, when it has one.
    style: *?*@import("style/element_style.zig").ElementStyle,
};

/// `element`, when nothing would be given the value of its style attribute if
/// it changed now: `styleSet` may then set it to one that is written for its
/// first reader. Null for an element that has no style attribute (none of
/// HTML, SVG or MathML), and with no Element installed.
pub fn styleWrite(element: *runtime.Instance) ?StyleWrite {
    const impl = implementation.get() orelse return null;
    return impl.style_write(element);
}

/// CSSOM "update style attribute for" the element of `write`, which `styleWrite`
/// answered before its declaration block changed: its style attribute is set -
/// appended when it has none - with no text yet (dom.element_data
/// `ElementData.writeOut` makes it), and "handle attribute changes" runs for
/// what does not read the text. `plain`: what was written names no resource
/// (css.plain_values).
pub fn styleSet(write: *const StyleWrite, plain: bool) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.style_set(write, plain);
}

/// What a script gives a CSS property attribute, `element.style.left = '10px'`: a text, or a Number whose text mostly need not be made.
pub const StyleGiven = union(enum) { text: []const u8, number: f64 };

/// A CSS property attribute's setter (CSSOM 6.6.2) for the inline style of `element`, an element, when what it does is no more than to
/// write a value that is read at one look, or to take the property out: the declaration, and the style attribute's value left for its first
/// reader. Nothing of that runs script or makes an object of the engine's, so its caller opens no bracket for it. error.AskGeneric with
/// nothing done for any other text, for an element with reactions, and for one that an observer watches. Out of memory it ends as the
/// generic setter does.
pub fn setStyleDirectly(element: *runtime.Instance, property: Property, given: *const StyleGiven) error{ AskGeneric, OutOfMemory }!void {
    if (implementation.read().*) |*impl| return impl.set_style_directly(element, property, given);
    return error.AskGeneric;
}

/// "Remove an attribute by namespace and local name" of the static name `name` in no namespace, for a direct member: as
/// `setDirectly`. Nothing when there is no such attribute.
pub fn removeDirectly(element: *NodeBase, name: NameId) error{AskGeneric}!void {
    if (implementation.read().*) |*impl| return impl.remove_directly(element, name, .member);
    return error.AskGeneric;
}

/// `setDirectly` of the name `name`, whatever it is: a name with a letter to lowercase, or one that is no attribute's, is
/// error.AskGeneric too.
pub fn setNamedDirectly(element: *NodeBase, name: *CallText, value: *CallText) error{AskGeneric}!void {
    if (implementation.read().*) |*impl| return impl.set_named_directly(element, name, value);
    return error.AskGeneric;
}

/// DOM "remove an attribute by namespace and local name" (a namespace of ""
/// is null): nothing when there is no such attribute. HTML's "delete the
/// content attribute" of a reflected attribute, with a null namespace.
///
/// Spec: https://dom.spec.whatwg.org/#concept-element-attributes-remove-by-namespace
pub fn remove(element: *runtime.Instance, namespace: ?[]const u8, local_name: []const u8) void {
    const impl = implementation.get() orelse return;
    if (namespace == null) if (quietElement(element)) |node| if (attribute_names.staticLocalId(local_name)) |name| {
        if (impl.remove_directly(node, name, .algorithm)) return work_counts.add(.quiet_attributes) else |_| {}
    };
    impl.remove(element, namespace, local_name);
}

/// The Attr node for the attribute at `index` - the same node every time -
/// or null past the end.
pub fn nodeAt(element: *runtime.Instance, index: usize) Error!?*runtime.Instance {
    const impl = implementation.get() orelse return null;
    return impl.node_at(element, index);
}

/// The Attr node already made for the attribute at `index` - what script was
/// handed - or null when none was (or past the end). Never makes one: the
/// adopt steps set the node document of an element's Attr nodes through this,
/// and adopting a tree must not make an Attr for every attribute in it.
pub fn existingNodeAt(element: *runtime.Instance, index: usize) ?*runtime.Instance {
    const impl = implementation.get() orelse return null;
    return impl.existing_node_at(element, index);
}

test "without an installed implementation there is nothing to read or append to" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation the calls do not reach it.
    var element: runtime.Instance = undefined;
    try std.testing.expect(at(&element, 0) == null);
    try std.testing.expectError(error.InvalidStateError, append(&element, .{
        .namespace = null,
        .prefix = null,
        .local_name = "a",
        .value = "",
    }));
    try std.testing.expectError(error.InvalidStateError, set(&element, "a", "", .{}));
    remove(&element, null, "a");
}
