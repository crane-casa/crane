//! A radio button's group (HTML 4.10.5.1.16): the radio buttons of its tree that have the form owner it has, or none as it has none,
//! and a `name` with the same value, which is not empty.
//!
//! A button that is checked unchecks its group, so a group is asked for by each `checked = true`, by each click, and by each
//! checked button that comes into a page; and :indeterminate and the validation of a required button ask for it. It was found by a
//! walk of all that the button's form holds, and for a button of no form of the whole page: 400 groups beside 20,000 other elements
//! took 32 ms of an innerHTML and 76 ms of clicks (Chrome 160: 0.8 and 1.8).
//!
//! The engines keep the groups: a button is registered by its name with its form or its tree scope, and moves when its name, its
//! type or its owner changes (Blink RadioButtonGroupScope, WebKit RadioButtonGroups, Gecko RadioGroupContainer). Crane works a
//! control's owner out when it is asked for, so nothing says that one changed. But a document's query index has the elements of an
//! attribute name by their value, and follows the page (dom.query_index): a group is what that list has for the button's name, of
//! the buttons with its owner. The list is made once the walks for groups paid for it, as a query's is by the queries: after one
//! walk of a document. A shadow tree and a tree of no document have no such list, and are walked.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const form_associated = @import("../form_associated.zig");
const held_elements = @import("held_elements.zig");

const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;
const Index = dom.query_index.Index;
const ValueId = dom.attribute_values.ValueId;

/// A button that has a form is looked for among the document's elements of its name if they are this few: a table with a form for
/// each row gives every row's buttons the same names, and then what the form holds is the shorter way.
const most = 64;

const name_attribute = dom.attribute_names.comptimeLocalId("name");
const by_name: dom.query_index.Key = .name(name_attribute, name_attribute);

/// `button`'s group with itself, in tree order; null when it has none, for it has no name.
pub fn of(button: *Instance) ?RadioGroup {
    const node = nodeOf(button);
    const name = nameOf(node) orelse return null;
    const owner = form_associated.formOwner(button);
    var group: RadioGroup = .{ .name = name, .owner = owner, .from = undefined };
    if (documentOf(node)) |document| {
        group.document = document;
        if (listed(document, name)) |candidates| if (owner == null or candidates.count() <= most) {
            group.from = .{ .listed = candidates.iterator() };
            return group;
        };
    }
    group.from = .{ .walked = held_elements.ownedAs(button) };
    return group;
}

/// `next` until it says null. No script runs meanwhile, and nothing changes in the page.
pub const RadioGroup = struct {
    name: ValueId,
    owner: ?*Instance,
    /// The document in whose tree the group is.
    document: ?*Instance = null,
    from: union(enum) {
        listed: dom.query_index.Candidates.Iterator,
        walked: held_elements.Held,
    },

    pub fn next(self: *RadioGroup) ?*Instance {
        switch (self.from) {
            .listed => |*candidates| while (candidates.next()) |node| {
                if (isRadio(node) and form_associated.formOwner(node.instance()) == self.owner) return node.instance();
            },
            .walked => |*held| {
                while (held.next()) |element| {
                    const node = nodeOf(element);
                    if (nameOf(node) == self.name and isRadio(node)) return element;
                }
                // (A walk of the whole document pays for the list at once: query_index.Index.whole_document.)
                self.pay(if (self.owner == null) Index.whole_document else held.passed);
            },
        }
        return null;
    }

    /// A walk that passed `elements` came to its end, and counts toward the list that would have saved it.
    fn pay(self: *RadioGroup, elements: usize) void {
        const index = dom.tree_ordered_map.queryIndex(self.document orelse return) orelse return;
        index.pay(by_name, elements);
        index.earn(elements);
        self.document = null;
    }
};

/// The elements of `document`'s own tree whose name attribute has the value `name`, from its query index; null while that has no
/// list of the names.
fn listed(document: *Instance, name: ValueId) ?dom.query_index.Candidates {
    const index = dom.tree_ordered_map.queryIndex(document) orelse return null;
    switch (index.standing(by_name)) {
        .made => {},
        .paid => {
            if (!index.affords()) return null;
            _ = index.make(&.{by_name}, null) catch return null;
        },
        .unpaid => return null,
    }
    return index.withValue(by_name, name_attribute, name);
}

/// The document whose own tree `node` is in: null in a shadow tree, and in a tree of its own.
fn documentOf(node: *const NodeBase) ?*Instance {
    if (!node.is_connected) return null;
    const top = dom.parser_form_owners.topOf(node);
    return if (top.node_type == NodeBase.DOCUMENT_NODE) top.instance() else null;
}

/// `node`'s name, which is not the empty string.
fn nameOf(node: *const NodeBase) ?ValueId {
    const data = dom.element_data.ofNode(node) orelse return null;
    const name = data.valueIdAt(data.indexOfLocal("name") orelse return null) orelse return null;
    return if (name == .empty) null else name;
}

fn isRadio(node: *const NodeBase) bool {
    const data = dom.element_data.ofNode(node) orelse return false;
    const kind = data.valueAt(data.indexOfLocal("type") orelse return false) orelse return false;
    return std.ascii.eqlIgnoreCase(kind, "radio") and form_associated.isInput(node.instance());
}

fn nodeOf(instance: *const Instance) *NodeBase {
    return dom.node_base.ofState(instance.state);
}
