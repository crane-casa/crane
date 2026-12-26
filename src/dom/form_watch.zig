//! Which mutations can change what a document's forms hold (lane bind621, GitHub #621): a form's controls and images, and their
//! names.
//!
//! V8 asks a form's named getter before every member read of a form ([LegacyOverrideBuiltIns]), `form.nodeType` and a framework's
//! own expando too, and the getter answers from the names of the form's controls. Which form owns a control is worked out, not
//! kept (html.form_associated), so finding a form's controls is one walk of its tree. It was made again after every mutation of
//! the document: 432,000 instructions of `form.nodeType` after a class was set on an unrelated element of a page of 2,000
//! (Chrome 160: 3,600), and as much again for each event React hands down past a form.
//!
//! What is found now is kept until a mutation that can change it, by the questions here (dom.refcount asks them while something
//! is kept: DocumentCounts.forms):
//!
//! - an element that is linked or unlinked, with all below it: when a control, an image or a form is among them. Another
//!   element has no owner and is none, and moving it moves no control's nearest form;
//! - an attribute of an element in a tree: `id` and `name` of a control or an image are its names, `form` and `type` say whose
//!   and what it is. An element with no parent is no form's and no list's: what holds a control is above it;
//! - while a control names its form by an ID, that ID, of whichever element: it can be the one that is named, or stand in front of
//!   it, once it is given or once the element is linked. The document keeps a bit for each ID so named (`idBit`);
//! - while a form that was asked is in a shadow tree, a shadow host that is linked or unlinked: a form attribute counts in a
//!   document alone (HTML 4.10.18.3 "reset the form owner" step 4), and the host's shadow tree enters it or leaves it.
//!
//! A form holds elements of its own tree. While every form that was asked is in its document's own tree, a change in a tree that
//! is in no document touches none (`elsewhere`): a page builds much of what it shows before it shows it.
//!
//! And what a form holds is below it, unless the form is marked (html.forms.held_elements). A walk of the whole document marks
//! the forms that need it, and lists what each of them holds elsewhere; `known` says that one did, and that nothing changed since
//! that can give a control another form, or take away or move a form or a control of that list.
//!
//! The browsers keep each form's list and mark it at an owner's change: Blink HTMLFormElement::Associate and Disassociate
//! (listed_elements_are_dirty_), with the names dropped for a change of an id, name, for, form or type attribute
//! (LiveNodeListBase::ShouldInvalidateTypeOnAttributeChange, kInvalidateForFormControls); WebKit registerFormListedElement;
//! Gecko a sorted list of controls a form (HTMLFormControlsCollection::mElements).
const NodeBase = @import("node_base.zig").NodeBase;
const element_data = @import("element_data.zig");
const attribute_names = @import("attribute_names.zig");
const descendant_elements = @import("descendant_elements.zig");
const ElementName = @import("element_name.zig").ElementName;
const parser_form_owners = @import("parser_form_owners.zig");
const NameId = attribute_names.NameId;
const ValueId = @import("attribute_values.zig").ValueId;

/// Whether an element named `name` can be a control, an image or a form.
pub inline fn nameMatters(name: *const ElementName) bool {
    return name.of_forms;
}

/// What the forms watch knows of the document (refcount.DocumentCounts), for the questions here.
pub const Watch = struct {
    /// The IDs that controls name their forms by (`idBit`).
    ids: u32,
    /// A form that was asked is not in its document's own tree.
    elsewhere: bool,
    /// It is known what each form of the document's own tree holds that is not below it.
    known: bool,
};

/// What a change can do to what the forms hold.
pub const Effect = enum {
    none,
    /// A form may hold other elements, or one another name.
    moves,
    /// And what a form holds that is not below it.
    names_form,
};

/// The bit a document keeps of an ID that a control names its form by: another ID may have the same one, and is then taken for it.
pub inline fn idBit(id: ValueId) u32 {
    return @as(u32, 1) << @intCast((@backingInt(id) *% 0x9E3779B1) >> 27);
}

/// Whether `id` may be one of `ids`. No control names its form by the empty string.
inline fn isNamed(ids: u32, id: ValueId) bool {
    return id != .empty and ids & idBit(id) != 0;
}

/// What linking `child` under `parent`, or unlinking it, can do to what a form holds that was asked for anything. In line as far
/// as most changes go: a page adds and takes away text, and builds what it shows in no document.
pub inline fn linkMatters(parent: *const NodeBase, child: *const NodeBase, watch: Watch) Effect {
    if (child.node_type != NodeBase.ELEMENT_NODE) return .none;
    // (A Document is not `is_connected` itself, and its root element is in it: GitHub #1756.)
    if (!parent.is_connected and parent.node_type != NodeBase.DOCUMENT_NODE and !watch.elsewhere) return .none;
    return subtreeMatters(child, watch);
}

/// Of the element `child` and those below it: whether one can be what a form holds, or a form, or can change which form a control
/// names. The first one answers, unless what the others are matters too (`Watch.known`).
noinline fn subtreeMatters(child: *const NodeBase, watch: Watch) Effect {
    // No element's data installed: a test's tree, which has no form.
    const reader = element_data.NodeReader.of(@import("runtime").BrowserScope.ofInstance(child.registeredInstance() orelse return .names_form)) orelse return .none;
    const root: *NodeBase = @constCast(child);
    const given = if (watch.known) parser_form_owners.of(child) else null;
    var effect: Effect = .none;
    var at: ?*NodeBase = root;
    while (at) |element| : (at = descendant_elements.elementAfter(element, root)) {
        const data = reader.viewOf(element);
        if (watch.ids != 0 and isNamed(watch.ids, data.idValueId())) return .names_form;
        if (nameMatters(data.name)) {
            if (watch.known and (element.child_facts.of_type.holds_outside or data.indexOfLocal("form") != null)) return .names_form;
            if (given) |associations| if (associations.formOf(element.instance()) != null) return .names_form;
        } else if (!(watch.elsewhere and element.is_shadow_host)) continue;
        if (!watch.known) return .moves;
        effect = .moves;
    }
    return effect;
}

/// What a change of `element`'s attribute `name`, whose value was `old`, can do to what a form holds.
pub inline fn attributeMatters(element: *const NodeBase, name: NameId, old: ?ValueId, watch: Watch) Effect {
    const id = comptime attribute_names.comptimeLocalId("id");
    const form = comptime attribute_names.comptimeLocalId("form");
    const others = comptime [_]NameId{ attribute_names.comptimeLocalId("name"), attribute_names.comptimeLocalId("type") };
    if (name != id and name != form and name != others[0] and name != others[1]) return .none;
    if (element.parent_node == null) return .none;
    if (!element.is_connected and !watch.elsewhere) return .none;
    const data = element_data.ofNode(element) orelse return .names_form;
    if (name == id and watch.ids != 0 and (isNamed(watch.ids, old orelse .empty) or isNamed(watch.ids, data.idValueId()))) return .names_form;
    if (!nameMatters(data.name)) return .none;
    return if (name == form) .names_form else .moves;
}
