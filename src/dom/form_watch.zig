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
//! - while a control names its form by an ID, any element's ID: it can be the one that is named, or stand in front of it, once
//!   it is given or once the element is linked. And a shadow host that is linked or unlinked: a form attribute counts in a
//!   document alone (HTML 4.10.18.3 "reset the form owner" step 4), and the host's shadow tree enters it or leaves it.
//!
//! A form holds elements of its own tree. While every form that was asked is in its document's own tree, a change in a tree that
//! is in no document touches none (`elsewhere`): a page builds much of what it shows before it shows it.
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
const NameId = attribute_names.NameId;

/// Whether an element named `name` can be a control, an image or a form.
pub inline fn nameMatters(name: *const ElementName) bool {
    return name.of_forms;
}

/// Whether linking `child` under `parent`, or unlinking it, can change what a form holds that was asked for anything. `by_id`: a
/// control names its form by an ID; `elsewhere`: a form that was asked is not in its document's own tree. In line as far as most
/// changes go: a page adds and takes away text, and builds what it shows in no document.
pub inline fn linkMatters(parent: *const NodeBase, child: *const NodeBase, by_id: bool, elsewhere: bool) bool {
    if (child.node_type != NodeBase.ELEMENT_NODE) return false;
    if (!parent.is_connected and !elsewhere) return false;
    return subtreeMatters(child, by_id);
}

/// Whether the element `child`, or one below it, can be one a form holds, or a form, or can change which form a control names.
noinline fn subtreeMatters(child: *const NodeBase, by_id: bool) bool {
    // No element's data installed: a test's tree, which has no form.
    const reader = element_data.NodeReader.of(@import("runtime").BrowserScope.ofInstance(child.registeredInstance() orelse return true)) orelse return false;
    const root: *NodeBase = @constCast(child);
    var at: ?*NodeBase = root;
    while (at) |element| : (at = descendant_elements.elementAfter(element, root)) {
        const data = reader.viewOf(element);
        if (nameMatters(data.name)) return true;
        if (by_id and (element.is_shadow_host or data.idValueId() != .empty)) return true;
    }
    return false;
}

/// Whether a change of `element`'s attribute `name` can change what a form holds; `by_id` and `elsewhere` as `linkMatters`' are.
pub inline fn attributeMatters(element: *const NodeBase, name: NameId, by_id: bool, elsewhere: bool) bool {
    const id = comptime attribute_names.comptimeLocalId("id");
    const others = comptime [_]NameId{ attribute_names.comptimeLocalId("name"), attribute_names.comptimeLocalId("form"), attribute_names.comptimeLocalId("type") };
    if (name != id and name != others[0] and name != others[1] and name != others[2]) return false;
    if (element.parent_node == null) return false;
    if (!element.is_connected and !elsewhere) return false;
    if (by_id and name == id) return true;
    const data = element_data.ofNode(element) orelse return true;
    return nameMatters(data.name);
}
