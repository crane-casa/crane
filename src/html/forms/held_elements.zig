//! The elements that have one form owner (HTML 4.10.18.3), in tree order: the controls and the images a form holds, or those
//! that no form does.
//!
//! Which form owns an element is worked out, not kept (html.form_associated), so what a form holds is found by a walk. The names
//! V8 asks a form for before every member read, `form.elements`, checkValidity(), reset(), a FormData, a submission, :valid,
//! :default and a radio button's group had a walk each, of every node of the form's document: beside 20,000 other elements a
//! form's first read was a million instructions, a checkValidity() 25 million and a submission 48 million, where Chrome 160 took
//! some thousands (lane bind621, GitHub #798).
//!
//! An element that can be held is known by its name, a load and a test for each one that is passed (dom.form_watch). And what a
//! form holds is below it, but for a control that names it (`form=`) and what the parser gave it (HTML 13.2.6.1 "create an
//! element for a token", step 15). A form that has such an element elsewhere is marked (NodeBase.ChildFacts `holds_outside`): by
//! the parser's association, and by the walk of the whole document that the first question there makes. A form with no mark is
//! walked alone, until a mutation that can give a form another such control ends what that walk said (dom.refcount
//! `formsKnown`); in a tree that is in no document no control names a form at all. Blink marks a form for the same two reasons
//! and never takes the mark back, but when the control comes to it, for it keeps each control's owner (html_form_element.cc:
//! Associate sets has_elements_associated_by_form_attribute_, DidAssociateNonDescendantByParser
//! has_elements_associated_by_parser_, and GetListedElementsScope chooses by them between the form and the root of its tree).
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const form_associated = @import("../form_associated.zig");

const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;
const View = dom.element_data.View;
const elementAfter = dom.descendant_elements.elementAfter;

/// What `form` holds: each listed element and each image whose form owner it is.
pub fn heldBy(form: *Instance) Held {
    const node = nodeOf(form);
    return .begin(node, node);
}

/// Each listed element and each image of `element`'s tree that has the form owner `element` has, or has none as it has: a radio
/// button's group is some of these, and it is one itself.
pub fn ownedAs(element: *Instance) Held {
    return if (form_associated.formOwner(element)) |form| heldBy(form) else .begin(null, nodeOf(element));
}

/// What `heldBy` finds, by a walk of the whole tree that asks each element for its form owner: what a Debug build compares.
pub fn heldByAsking(form: *Instance) Held {
    var held: Held = .begin(nodeOf(form), nodeOf(form));
    if (held.at == null) return held;
    while (held.root.parent_node) |parent| held.root = parent;
    held.at = held.root;
    held.turn = null;
    held.inside = true;
    held.asks = true;
    held.marks = false;
    return held;
}

/// Such a walk: `next` until it says null. No script runs meanwhile, and nothing enters the tree or leaves it.
pub const Held = struct {
    /// Null for the elements that have no owner.
    form: ?*NodeBase,
    root: *NodeBase,
    reader: dom.element_data.NodeReader,
    /// The element passed last, the root before the first; null when the walk has ended.
    at: ?*NodeBase,
    /// The root is an element, in no document, and may be one of them.
    asks_root: bool = false,
    /// The next element is below the form, or no form is asked for.
    inside: bool,
    /// Where that changes: at the form, and then at the first element past what is below it.
    turn: ?*NodeBase = null,
    /// The tree is in a document, where a form attribute counts ("reset the form owner", step 4).
    connected: bool,
    /// Each element is asked for its owner: the parser gave some of this document one that their place does not say.
    asks: bool,
    /// The walk is of a whole document of which nobody knows which forms hold an element elsewhere: it marks them.
    marks: bool,
    /// The IDs the controls it passed name their forms by (dom.form_watch.idBit).
    ids: u32 = 0,

    fn begin(form: ?*NodeBase, of: *NodeBase) Held {
        const instance = of.instance();
        var root = of;
        while (root.parent_node) |parent| root = parent;
        const whole = root.node_type == NodeBase.DOCUMENT_NODE;
        const known = whole and dom.refcount.formsKnown(root.instance());
        const given = if (of.documentBase()) |document|
            // Nearly no document has an element the parser gave to a form, and one that has says so.
            (if (document.documentBitsConst().form_owners_seen) dom.document_internals.parserFormAssociations(document.instance()) else null)
        else
            null;
        const connected = of.is_connected;
        const alone = if (form) |node| !node.child_facts.of_type.holds_outside and (known or !connected) else false;
        const top = if (alone) of else root;
        const reader = dom.element_data.NodeReader.in(runtime.BrowserScope.ofInstance(instance));
        return .{
            .form = form,
            .root = top,
            .reader = reader,
            // No Element installed its data: a test's tree, which has no control.
            .at = if (reader.exists()) top else null,
            .asks_root = form == null and root.node_type == NodeBase.ELEMENT_NODE,
            .inside = form == null or form == top,
            .turn = if (form == top) null else form,
            .connected = connected,
            .asks = if (given) |list| list.items.len != 0 else false,
            .marks = whole and !known,
        };
    }

    pub fn next(self: *Held) ?*Instance {
        var at = self.at orelse return null;
        if (self.asks_root) {
            self.asks_root = false;
            if (dom.form_watch.nameMatters(self.reader.viewOf(at).name) and self.takes(at)) return at.instance();
        }
        while (elementAfter(at, self.root)) |node| {
            at = node;
            if (node == self.turn) self.cross(node);
            if (!dom.form_watch.nameMatters(self.reader.viewOf(node).name)) continue;
            if (!self.takes(node)) continue;
            self.at = node;
            return node.instance();
        }
        self.at = null;
        if (self.marks) dom.refcount.knowForms(self.root.instance(), self.ids);
        return null;
    }

    /// What is below the form comes in one run.
    fn cross(self: *Held, node: *NodeBase) void {
        self.inside = !self.inside;
        self.turn = if (self.inside) dom.descendant_elements.elementPast(node, self.root) else null;
    }

    noinline fn takes(self: *Held, node: *NodeBase) bool {
        const data = self.reader.viewOf(node);
        const names = if (self.connected) data.indexOfLocal("form") else null;
        // An element elsewhere that names no form, and was given to none, is not this form's.
        if (!self.inside and names == null and !self.asks) return false;
        const element = node.instance();
        switch (kindOf(data, element)) {
            .listed => if (names) |index| return self.takesByName(node, element, data.valueIdAt(index) orelse .empty),
            // An image's form attribute says nothing.
            .image => {},
            .neither => return false,
        }
        if (self.asks) return form_associated.formOwner(element) == self.owner();
        return self.formAbove(node) == self.form;
    }

    /// The control names its form by `id`: a form is that one only if it has the ID.
    fn takesByName(self: *Held, node: *NodeBase, element: *Instance, id: dom.attribute_values.ValueId) bool {
        self.ids |= dom.form_watch.idBit(id);
        if (!self.marks and !self.asks) if (self.form) |form| if (self.reader.viewOf(form).idValueId() != id) return false;
        const found = form_associated.formOwner(element);
        if (self.marks) if (found) |form| holdsOutside(nodeOf(form), node);
        return found == self.owner();
    }

    fn owner(self: *const Held) ?*Instance {
        return if (self.form) |form| form.instance() else null;
    }

    /// The nearest form above `node`.
    fn formAbove(self: *const Held, node: *const NodeBase) ?*NodeBase {
        var at = node.parent_node;
        while (at) |ancestor| : (at = ancestor.parent_node) {
            if (ancestor.node_type != NodeBase.ELEMENT_NODE) return null;
            const name = self.reader.viewOf(ancestor).name;
            if (dom.form_watch.nameMatters(name) and name.is(.html, "form")) return ancestor;
        }
        return null;
    }
};

const Kind = enum { listed, image, neither };

/// What an element is whose name says it can be held.
inline fn kindOf(data: View, element: *Instance) Kind {
    if (data.name.is_static) {
        if (data.name.is(.html, "img")) return .image;
        return if (data.name.is(.html, "form")) .neither else .listed;
    }
    // A custom element, which its definition makes a control, or a name with a prefix.
    if (form_associated.isListed(element)) return .listed;
    return if (element.stateAs(interfaces.HTMLImageElement.State) != null) .image else .neither;
}

/// `form` has the control `node`: marked, unless `node` is below it, where a walk of the form finds it.
pub fn holdsOutside(form: *NodeBase, node: *const NodeBase) void {
    var at = node.parent_node;
    while (at) |ancestor| : (at = ancestor.parent_node) if (ancestor == form) return;
    form.child_facts.of_type.holds_outside = true;
}

fn nodeOf(instance: *Instance) *NodeBase {
    return dom.node_base.ofState(instance.state);
}
