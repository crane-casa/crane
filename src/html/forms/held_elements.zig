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
//! element for a token", step 15). So a form is walked alone, and what the forms of a document hold that is not below them is found
//! by one walk of the document, for all of them, which the first question there makes: it lists those elements by their form
//! (dom.document_internals `heldElsewhere`), and marks the form (NodeBase.ChildFacts `holds_outside`), which has its list to read
//! besides. The lists stand until a change can give a form another such element or take one away (dom.refcount `formsKnown`). In a
//! tree that is in no document no control names a form at all, and only a form that the parser gave a control has the whole tree
//! walked; in a shadow tree each form has.
//!
//! A table with a form for each row is a page where every form has such a list: no form can hold cells, so the parser puts it beside
//! them and gives it their controls, or the controls name it. Each form had the document walked: 400 rows took 0.2 to 1.4 seconds
//! for one question of each form (Chrome 160: half a millisecond). Blink marks a form for the same two reasons (html_form_element.cc:
//! Associate sets has_elements_associated_by_form_attribute_, DidAssociateNonDescendantByParser has_elements_associated_by_parser_),
//! but keeps each control's owner, so a control tells its form when it comes or goes; Crane works the owners out when a form is asked.
const std = @import("std");
const sorting = @import("sorting");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const form_associated = @import("../form_associated.zig");

const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;
const View = dom.element_data.View;
const HeldElsewhere = dom.document_internals.HeldElsewhere;
const elementAfter = dom.descendant_elements.elementAfter;

/// What `form` holds: each listed element and each image whose form owner it is.
pub fn heldBy(form: *Instance) Held {
    const node = nodeOf(form);
    return .begin(node, node);
}

/// Each listed element and each image of `element`'s tree that has the form owner `element` has, or has none as it has: a radio
/// button's group is some of these, and it is one itself (radio_group.zig).
pub fn ownedAs(element: *Instance) Held {
    return if (form_associated.formOwner(element)) |form| heldBy(form) else .begin(null, nodeOf(element));
}

/// What `heldBy` finds, by a walk of the whole tree that asks each element for its form owner: what a Debug build compares.
pub fn heldByAsking(form: *Instance) Held {
    var held: Held = .ofTree(nodeOf(form), nodeOf(form));
    held.turn = null;
    held.inside = true;
    held.given = true;
    return held;
}

/// Such a walk: `next` until it says null. No script runs meanwhile, and nothing enters the tree or leaves it.
pub const Held = struct {
    /// Null for the elements that have no owner.
    form: ?*NodeBase,
    root: *NodeBase,
    reader: dom.element_data.NodeReader,
    /// The element passed last, the root before the first; null when the walk has ended, or has not begun.
    at: ?*NodeBase,
    /// What is left of what the form holds that is not below it, the form among it (dom.document_internals `HeldElsewhere`).
    elsewhere: []const HeldElsewhere = &.{},
    /// The root is an element, in no document, and may be one of them.
    asks_root: bool,
    /// The next element is below the form, or no form is asked for.
    inside: bool,
    /// Where that changes: at the form, and then at the first element past what is below it.
    turn: ?*NodeBase,
    /// The tree is in a document, where a form attribute counts ("reset the form owner", step 4).
    connected: bool,
    /// Each element is asked for its owner: the parser gave some of this document one that their place does not say.
    given: bool,
    /// The IDs the controls it passed name their forms by (dom.form_watch.idBit).
    ids: u32 = 0,
    /// How many elements it passed.
    passed: usize = 0,

    fn begin(form: ?*NodeBase, of: *NodeBase) Held {
        var held: Held = .ofTree(form, of);
        const node = form orelse return held;
        if (held.root.node_type == NodeBase.DOCUMENT_NODE) {
            const document = held.root.instance();
            // No memory to list what the forms hold: this one has the whole document walked.
            if (!dom.refcount.formsKnown(document)) learn(held.root) catch return held;
            if (node.child_facts.of_type.holds_outside) held.elsewhere = listOf(dom.document_internals.heldElsewhere(document), node);
        } else if (held.connected or node.child_facts.of_type.holds_outside) return held;
        held.root = node;
        held.turn = null;
        held.inside = true;
        // With a list, the walk begins at the form's place in it.
        if (held.at != null) held.at = if (held.elsewhere.len == 0) node else null;
        return held;
    }

    /// Of all of `of`'s tree.
    fn ofTree(form: ?*NodeBase, of: *NodeBase) Held {
        var root = of;
        while (root.parent_node) |parent| root = parent;
        const reader = dom.element_data.NodeReader.in(runtime.BrowserScope.ofInstance(of.instance()));
        return .{
            .form = form,
            .root = root,
            .reader = reader,
            // No Element installed its data: a test's tree, which has no control.
            .at = if (reader.exists()) root else null,
            .asks_root = form == null and root.node_type == NodeBase.ELEMENT_NODE,
            .inside = form == null or form == root,
            .turn = if (form == root) null else form,
            .connected = of.is_connected,
            .given = dom.parser_form_owners.of(of) != null,
        };
    }

    pub fn next(self: *Held) ?*Instance {
        while (true) {
            if (self.nextOfTree()) |element| return element;
            if (self.elsewhere.len == 0) return null;
            const held = self.elsewhere[0];
            self.elsewhere = self.elsewhere[1..];
            if (held.node != held.form) return held.node.instance();
            self.at = held.form;
        }
    }

    inline fn nextOfTree(self: *Held) ?*Instance {
        var at = self.at orelse return null;
        if (self.asks_root) {
            self.asks_root = false;
            if (dom.form_watch.nameMatters(self.reader.viewOf(at).name) and self.takes(at)) return at.instance();
        }
        while (elementAfter(at, self.root)) |node| {
            at = node;
            self.passed += 1;
            if (node == self.turn) self.cross(node);
            if (!dom.form_watch.nameMatters(self.reader.viewOf(node).name)) continue;
            if (!self.takes(node)) continue;
            self.at = node;
            return node.instance();
        }
        self.at = null;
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
        if (!self.inside and names == null and !self.given) return false;
        const element = node.instance();
        switch (kindOf(data, element)) {
            .listed => if (names) |index| return self.takesByName(element, data.valueIdAt(index) orelse .empty),
            // An image's form attribute says nothing.
            .image => {},
            .neither => return false,
        }
        if (self.given) return form_associated.formOwner(element) == self.owner();
        return self.formAbove(node) == self.form;
    }

    /// The control names its form by `id`: a form is that one only if it has the ID.
    fn takesByName(self: *Held, element: *Instance, id: dom.attribute_values.ValueId) bool {
        self.ids |= dom.form_watch.idBit(id);
        if (!self.given) if (self.form) |form| if (self.reader.viewOf(form).idValueId() != id) return false;
        return form_associated.formOwner(element) == self.owner();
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

/// One walk of `document`'s tree finds what each form there holds that is not below it: listed by the form, which is marked.
noinline fn learn(document: *NodeBase) error{ OutOfMemory, InvalidStateError }!void {
    const instance = document.instance();
    const allocator = instance.ctx.allocator;
    const given = dom.parser_form_owners.in(document) != null;
    const reader = dom.element_data.NodeReader.in(runtime.BrowserScope.ofInstance(instance));
    var held: std.ArrayListUnmanaged(HeldElsewhere) = .empty;
    defer held.deinit(allocator);
    var any = false;
    var ids: u32 = 0;
    var at = document;
    if (reader.exists()) while (elementAfter(at, document)) |node| {
        at = node;
        const data = reader.viewOf(node);
        if (!dom.form_watch.nameMatters(data.name)) continue;
        // Each form, for its place among what it holds.
        if (data.name.is(.html, "form")) {
            try held.append(allocator, .{ .form = node, .node = node });
            continue;
        }
        const names = data.indexOfLocal("form");
        if (names == null and !given) continue;
        const element = node.instance();
        switch (kindOf(data, element)) {
            .listed => if (names) |index| {
                ids |= dom.form_watch.idBit(data.valueIdAt(index) orelse .empty);
            },
            .image => if (!given) continue,
            .neither => continue,
        }
        const form = nodeOf(form_associated.formOwner(element) orelse continue);
        if (isBelow(node, form)) continue;
        form.child_facts.of_type.holds_outside = true;
        any = true;
        try held.append(allocator, .{ .form = form, .node = node });
    };
    if (any) {
        // Tree order among each form's own, and no form that has none.
        sorting.stable(HeldElsewhere, held.items, {}, byForm);
        var kept: usize = 0;
        var i: usize = 0;
        while (i < held.items.len) {
            const end = i + listOf(held.items[i..], held.items[i].form).len;
            if (end - i > 1) {
                std.mem.copyForwards(HeldElsewhere, held.items[kept..], held.items[i..end]);
                kept += end - i;
            }
            i = end;
        }
        held.shrinkRetainingCapacity(kept);
    } else held.clearRetainingCapacity();
    try dom.document_internals.keepHeldElsewhere(instance, held.items);
    dom.refcount.knowForms(instance, ids);
}

fn byForm(_: void, a: HeldElsewhere, b: HeldElsewhere) bool {
    return @intFromPtr(a.form) < @intFromPtr(b.form);
}

/// What `form` has of `held`, which is in the order of `byForm`.
fn listOf(held: []const HeldElsewhere, form: *const NodeBase) []const HeldElsewhere {
    const first = std.sort.lowerBound(HeldElsewhere, held, @intFromPtr(form), addressOrder);
    var end = first;
    while (end < held.len and held[end].form == form) end += 1;
    return held[first..end];
}

fn addressOrder(form: usize, held: HeldElsewhere) std.math.Order {
    return std.math.order(form, @intFromPtr(held.form));
}

fn isBelow(node: *const NodeBase, form: *const NodeBase) bool {
    var at = node.parent_node;
    while (at) |ancestor| : (at = ancestor.parent_node) if (ancestor == form) return true;
    return false;
}

fn nodeOf(instance: *Instance) *NodeBase {
    return dom.node_base.ofState(instance.state);
}
