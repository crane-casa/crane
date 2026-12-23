//! The form owners the HTML parser gave that the tree does not say (HTML 13.2.6.1 "create an element for a token", step 15): the
//! controls in the cells of a table's row whose form the parser had to put beside them, or those after a misnested end tag. A
//! document's rare data, and empty for most documents; html/form_associated.zig has the rules.
//!
//! An association is found by its control: a walk for what a form holds asks it of the controls it passes, and a removal of those
//! that go. It was found in a list, searched from its start each time, and a removal asked after every one: in a table with a form
//! for each row both were the square of the rows (lane bind621, GitHub #798).
const std = @import("std");
const runtime = @import("runtime");
const document_internals = @import("document_internals.zig");
const element_data = @import("element_data.zig");
const form_watch = @import("form_watch.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const elementAfter = @import("descendant_elements.zig").elementAfter;
const Instance = runtime.Instance;

/// One of them: a control or an image and its form, with their slab generations when the parser made it. It keeps neither alive.
pub const Association = struct {
    control: *Instance,
    control_generation: u64,
    form: *Instance,
    form_generation: u64,

    /// Whether both are still the elements it was made for.
    fn stands(self: *const Association) bool {
        return runtime.SlabAllocator.generationOf(self.control) == self.control_generation and
            runtime.SlabAllocator.generationOf(self.form) == self.form_generation;
    }
};

pub const Associations = struct {
    by_control: std.AutoArrayHashMapUnmanaged(*Instance, Association) = .empty,
    of_form: std.AutoArrayHashMapUnmanaged(*Instance, Count) = .empty,

    /// How many a form has, and how many of them went with it in the removal that is being looked at.
    const Count = struct { all: u32 = 0, went: u32 = 0 };

    pub fn deinit(self: *Associations, allocator: std.mem.Allocator) void {
        self.by_control.deinit(allocator);
        self.of_form.deinit(allocator);
    }

    pub fn count(self: *const Associations) usize {
        return self.by_control.count();
    }

    /// Records `association`, the only one of its control.
    pub fn add(self: *Associations, allocator: std.mem.Allocator, association: Association) !void {
        try self.of_form.ensureUnusedCapacity(allocator, 1);
        const slot = try self.by_control.getOrPut(allocator, association.control);
        // Another element's, that had the same address.
        if (slot.found_existing) self.oneLess(slot.value_ptr.form);
        slot.value_ptr.* = association;
        const its = self.of_form.getOrPutAssumeCapacity(association.form);
        if (!its.found_existing) its.value_ptr.* = .{};
        its.value_ptr.all += 1;
    }

    /// The form the parser gave `control`, while that stands.
    pub fn formOf(self: *const Associations, control: *const Instance) ?*Instance {
        const found = self.by_control.getPtr(@constCast(control)) orelse return null;
        return if (found.stands()) found.form else null;
    }

    /// `control` has another owner, or none.
    pub fn end(self: *Associations, control: *Instance) void {
        const removed = self.by_control.fetchSwapRemove(control) orelse return;
        self.oneLess(removed.value.form);
    }

    fn oneLess(self: *Associations, form: *Instance) void {
        const its = self.of_form.getPtr(form) orelse return;
        its.all -= 1;
        if (its.all == 0) _ = self.of_form.swapRemove(form);
    }

    /// The element `root` was taken out of its tree with all that is below it: each association of which only the control or only
    /// the form went ends.
    pub fn part(self: *Associations, root: *NodeBase) void {
        const reader = element_data.NodeReader.of(runtime.BrowserScope.ofInstance(root.instance())) orelse return;
        var forms = false;
        var at: ?*NodeBase = root;
        while (at) |node| : (at = elementAfter(node, root)) {
            if (!form_watch.nameMatters(reader.viewOf(node).name)) continue;
            // Only a form is marked, and each that has an association is.
            if (node.child_facts.of_type.holds_outside) {
                forms = true;
                continue;
            }
            const control = node.instance();
            const form = self.formOf(control) orelse continue;
            if (topOf(nodeOf(form)) != root) {
                self.end(control);
            } else if (self.of_form.getPtr(form)) |its| its.went += 1;
        }
        if (!forms) return;
        at = root;
        while (at) |node| : (at = elementAfter(node, root)) if (node.child_facts.of_type.holds_outside) {
            const form = node.instance();
            const its = self.of_form.getPtr(form) orelse continue;
            const parted = its.went != its.all;
            its.went = 0;
            if (parted) self.partForm(form, root);
        };
    }

    /// `form` went and some of its controls stayed: they are looked for among all.
    fn partForm(self: *Associations, form: *Instance, root: *NodeBase) void {
        var i: usize = 0;
        while (i < self.by_control.count()) {
            const association = &self.by_control.values()[i];
            if (association.form != form or (association.stands() and topOf(nodeOf(association.control)) == root)) {
                i += 1;
            } else {
                self.by_control.swapRemoveAt(i);
                self.oneLess(form);
            }
        }
    }
};

/// The associations of `node`'s document; null when it has none. `node` is no document.
pub fn of(node: *const NodeBase) ?*Associations {
    return in(node.documentBase() orelse return null);
}

/// The associations of `document`; null when it has none.
pub fn in(document: *const NodeBase) ?*Associations {
    // A document that ever had one says so (document_internals.addParserFormAssociation).
    if (!document.documentBitsConst().form_owners_seen) return null;
    const associations = document_internals.parserFormAssociations(document.instance()) orelse return null;
    return if (associations.count() != 0) associations else null;
}

fn nodeOf(instance: *const Instance) *NodeBase {
    return @import("node_base.zig").ofState(instance.state);
}

/// The root of `node`'s tree.
pub fn topOf(node: *const NodeBase) *const NodeBase {
    var at = node;
    while (at.parent_node) |parent| at = parent;
    return at;
}
