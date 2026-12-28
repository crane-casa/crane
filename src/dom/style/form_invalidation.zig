//! Whom a change of a form's controls reaches beside what the selectors read of the tree itself (GitHub #1408; invalidation.zig).
//!
//! HTML has one element ask others for its state:
//!
//! - a form is :valid or :invalid by the controls that it owns, and a fieldset by those that are in it (HTML 4.16.3). A form owns
//!   what is in it, and a control elsewhere that names it by an ID or that the parser gave it (HTML 4.10.18.3);
//! - a form's default button is the first submit button in tree order that it owns (HTML 4.10.22.2): with another submit button
//!   before it, it is :default no more;
//! - a radio button is :indeterminate while none of its group is checked, and each one of a group of which one is required is
//!   :invalid as long (HTML 4.10.5.1.16);
//! - a disabled fieldset disables the controls in it, but for those in its first legend (HTML 4.10.15);
//! - a select is :valid by the option that is chosen, and its options are those that are in it (HTML 4.10.7).
//!
//! So a control that comes or goes, or one with another attribute or another value, has other elements styled again. Each had the
//! whole document styled again: 745 million instructions among 20,000 elements for a button that is disabled, wherever some rule
//! asks for :invalid, as one of Bootstrap's does; and for a legend, and for an option, with no such rule.
//!
//! The browsers tell those elements alone. Blink has a control tell its form and the fieldsets around it (ListedElement::
//! FormOwnerSetNeedsValidityCheck, FieldSetAncestorsSetNeedsValidityCheck), a form its default button (HTMLFormElement::
//! InvalidateDefaultButtonStyle), a group its buttons (RadioButtonGroup::SetNeedsValidityCheckForAllButtons), and a fieldset the
//! controls in its legends when its children change (HTMLFieldSetElement::ChildrenChanged). In WebKit a control that is not valid
//! is counted at its form and at each fieldset around it (ValidatedFormListedElement, addInvalidDescendant), and in Gecko too
//! (HTMLFormElement::UpdateValidity, HTMLFieldSetElement::UpdateValidity), which tells the controls of a fieldset only when its
//! first legend is another one (NotifyElementsForFirstLegendChange). All three keep at each control the form that owns it, and at
//! a form or a tree the groups of its radio buttons.
//!
//! Crane keeps neither: who owns a control is worked out where it is asked (html.form_associated). So the change says who hears:
//! what is around the control is found by the links above it, and what is not - the form that it names, the other submit buttons,
//! the other radio buttons of its group - by one walk, which asks each element for its name (some forty instructions): of the
//! form around the control, where that owns nothing elsewhere, and else of the tree. It is made only where some rule asks for such
//! a state and the change has a part in it, and once for all changes between two styles (`Known.walked`): what it found is marked,
//! and stays so until a style is made. A radio button that is chosen has its group from the document's query index, where that has
//! a list of the names (html.forms.radio_group has it made).
//!
//! No state is compared with what it was: who may be another hears, and is styled again.
const std = @import("std");
const runtime = @import("runtime");
const NodeBase = @import("../node_base.zig").NodeBase;
const node_base = @import("../node_base.zig");
const element_data = @import("../element_data.zig");
const attribute_names = @import("../attribute_names.zig");
const attribute_values = @import("../attribute_values.zig");
const descendant_elements = @import("../descendant_elements.zig");
const form_watch = @import("../form_watch.zig");
const parser_form_owners = @import("../parser_form_owners.zig");
const query_index = @import("../query_index.zig");
const refcount = @import("../refcount.zig");
const tree_helpers = @import("../tree_helpers.zig");
const tree_ordered_map = @import("../tree_ordered_map.zig");
const invalidation = @import("invalidation.zig");
const Features = invalidation.Features;
const View = element_data.View;
const NameId = attribute_names.NameId;
const ValueId = attribute_values.ValueId;
const elementAfter = descendant_elements.elementAfter;

/// The states that are asked of other elements than the one that has them.
pub const shared_states: invalidation.PseudoGroups = .{ .validity = true, .default = true, .indeterminate = true };
const name_attribute = attribute_names.comptimeLocalId("name");
const by_name: query_index.Key = .name(name_attribute, name_attribute);

/// What a disabled fieldset has a part in, for each control in it (`Readers` of the attribute has the same for the control itself).
const disabled_states: invalidation.PseudoGroups = .{ .disabled = true, .read_write = true, .validity = true, .range = true };

/// Some of the IDs of a tree's forms, or of the names of its groups of radio buttons; or all of them.
const Names = struct {
    all: bool = false,
    len: u8 = 0,
    some: [capacity]ValueId = undefined,

    const capacity = 8;

    fn isEmpty(self: *const Names) bool {
        return !self.all and self.len == 0;
    }

    fn has(self: *const Names, name: ValueId) bool {
        if (self.all) return true;
        for (self.some[0..self.len]) |known| if (known == name) return true;
        return false;
    }

    /// One more than there is room for is all of them.
    fn add(self: *Names, name: ValueId) void {
        if (name == .empty or name == ValueId.none or self.has(name)) return;
        if (self.len == capacity) {
            self.all = true;
            return;
        }
        self.some[self.len] = name;
        self.len += 1;
    }

    fn addAll(self: *Names, others: *const Names) void {
        if (others.all) self.all = true;
        for (others.some[0..others.len]) |name| self.add(name);
    }

    /// Those that `known` has not.
    fn without(self: *const Names, known: *const Names) Names {
        if (known.all) return .{};
        if (self.all) return self.*;
        var left: Names = .{};
        for (self.some[0..self.len]) |name| if (!known.has(name)) left.add(name);
        return left;
    }
};

/// Whom a walk of a tree looks for.
const Sought = struct {
    /// The forms with these IDs.
    forms: Names = .{},
    /// The radio buttons with these names.
    radios: Names = .{},
    /// Every submit button.
    submits: bool = false,

    const everybody: Sought = .{ .forms = .{ .all = true }, .radios = .{ .all = true }, .submits = true };

    fn isEmpty(self: *const Sought) bool {
        return self.forms.isEmpty() and self.radios.isEmpty() and !self.submits;
    }

    fn addAll(self: *Sought, other: *const Sought) void {
        self.forms.addAll(&other.forms);
        self.radios.addAll(&other.radios);
        self.submits = self.submits or other.submits;
    }

    fn without(self: *const Sought, known: *const Sought) Sought {
        return .{ .forms = self.forms.without(&known.forms), .radios = self.radios.without(&known.radios), .submits = self.submits and !known.submits };
    }
};

/// What the changes of controls know of a document's trees, beside its `Features`.
pub const Known = struct {
    /// A bit for each ID that a control of the document, or of a shadow tree in it, names its form by (form_watch.idBit): one walk
    /// finds them, and what comes later adds its own. None is taken out.
    named: u32 = 0,
    /// The document's changes that nobody handled, when that walk was made: each is one that this did not see.
    named_at: ?u64 = null,
    /// Until a style is made, or one of those named here goes (`memo`): the forms, the fieldsets and the selects that have heard, and
    /// whom the walks of what is in `root` have found. Addresses are compared, never followed.
    memo: invalidation.WalkMemo = .{},
    held: [held_capacity]usize = undefined,
    held_len: u8 = 0,
    root: usize = 0,
    walked: Sought = .{},

    const held_capacity = 8;

    /// What still stands of it, now that a change is handled.
    fn of(features: *Features) *Known {
        const self = &features.forms;
        const memo = features.memo();
        if (!memo.usable() or !self.memo.eql(memo)) {
            self.memo = memo;
            self.held_len = 0;
            self.root = 0;
        }
        return self;
    }

    /// Whom the walks of what is in `root`, a form or the root of a tree, have found.
    fn walkedOf(self: *Known, features: *Features, root: *NodeBase) *Sought {
        if (self.root != @intFromPtr(root)) {
            self.root = @intFromPtr(root);
            self.walked = .{};
            // A document stays; a shadow root goes with its host.
            if (invalidation.shadowHostOf(root)) |host| features.noteMemoRoot(@intFromPtr(host)) else if (root.node_type == NodeBase.ELEMENT_NODE) features.noteMemoRoot(self.root);
        }
        return &self.walked;
    }

    /// Whether `holder` has not heard yet.
    fn isNews(self: *Known, features: *Features, holder: *const NodeBase) bool {
        const address = @intFromPtr(holder);
        for (self.held[0..self.held_len]) |known| if (known == address) return false;
        if (self.held_len == held_capacity) return true;
        self.held[self.held_len] = address;
        self.held_len += 1;
        features.noteMemoRoot(address);
        return true;
    }

    /// Whether some control of `document` may name its form by an ID whose bit is in `ids`. `moves`: how often the document's tree version has moved for the
    /// change that is being handled.
    fn names(self: *Known, document: *NodeBase, ids: u32, moves: u64) bool {
        if (ids == 0) return false;
        const counts = refcount.countsOfDocumentNode(document) orelse return true;
        const engine = invalidation.engineOfNode(document) orelse return true;
        const at = engine.styleTreeVersionFrom(counts.version.tree) -% moves;
        if (self.named_at == null or self.named_at.? != at) {
            self.named_at = at;
            self.named = namesIn(document);
        }
        return self.named & ids != 0;
    }

    /// The bits of the IDs that the controls in `root` name their forms by, with those in its shadow trees.
    fn namesIn(root: *NodeBase) u32 {
        var named: u32 = 0;
        var walk: tree_helpers.ShadowIncludingWalk = .init(root);
        while (walk.next()) |node| if (element_data.ofNode(node)) |view| if (formNamedBy(node, view)) |id| {
            named |= form_watch.idBit(id);
        };
        return named;
    }

    /// `node` names its form from here on.
    fn noteName(self: *Known, node: *const NodeBase, view: View) void {
        if (formNamedBy(node, view)) |id| self.named |= form_watch.idBit(id);
    }
};

/// The ID that `node` names its form by, a control or what may come to be one: null for no attribute, and for an empty one.
fn formNamedBy(node: *const NodeBase, view: View) ?ValueId {
    if (view.name.styling.reaches != .form and node.element.customElementState() == .uncustomized) return null;
    const id = view.valueIdAt(view.indexOfLocal("form") orelse return null) orelse return null;
    return if (id == .empty) null else id;
}

/// Whether a form and the fieldsets around it are valid by an element of this name: a control that constraint validation is for
/// (HTML 4.10.21.1), or one of a page's own (`invalidation.reachedBy` says that it is one).
fn isValidated(view: View) bool {
    inline for (.{ "input", "button", "select", "textarea" }) |name| if (view.name.is(.html, name)) return true;
    return view.name.styling.reaches == .nothing;
}

fn isRadio(view: View) bool {
    if (!view.name.is(.html, "input")) return false;
    const kind = view.valueAt(view.indexOfLocal("type") orelse return false) orelse return false;
    return std.ascii.eqlIgnoreCase(kind, "radio");
}

/// The name of the group of a radio button; null for one that has no name, which is in no group, and for any other element.
fn groupOf(view: View) ?ValueId {
    return if (isRadio(view)) nameOf(view) else null;
}

fn nameOf(view: View) ?ValueId {
    const name = view.valueIdAt(view.indexOfLocal("name") orelse return null) orelse return null;
    return if (name == .empty) null else name;
}

/// Whether the element may be a submit button (html.form_associated `isSubmitButton`, which asks some more of a button without a
/// type).
fn isSubmit(view: View) bool {
    const kind = if (view.indexOfLocal("type")) |index| view.valueAt(index) orelse "" else "";
    if (view.name.is(.html, "button")) return !std.ascii.eqlIgnoreCase(kind, "button") and !std.ascii.eqlIgnoreCase(kind, "reset");
    return view.name.is(.html, "input") and isSubmitType(kind);
}

fn isSubmitType(kind: []const u8) bool {
    return std.ascii.eqlIgnoreCase(kind, "submit") or std.ascii.eqlIgnoreCase(kind, "image");
}

fn nodeOf(instance: *const runtime.Instance) *NodeBase {
    return node_base.ofState(instance.state);
}

/// Whom one change reaches.
const Change = struct {
    features: *Features,
    document: *NodeBase,
    /// The root of the tree that the change is in.
    tree: *NodeBase,
    /// A control has a part in it: what is around it may be valid, or be so no more.
    validated: bool = false,
    sought: Sought = .{},
    /// Some control among them has a form that is not around it, or had one: whom it owns may be anywhere in the tree.
    anywhere: bool = false,
    /// How often the tree version has moved for it. Where it has not, nothing of the tree is on its way, and its query index may be asked.
    moves: u1 = 1,
    /// The bits of the IDs of the elements that come or go, and of those that the controls among them name their forms by.
    ids: u32 = 0,
    named: u32 = 0,

    fn of(features: *Features, document: *NodeBase, at: *NodeBase) Change {
        return .{ .features = features, .document = document, .tree = @constCast(parser_form_owners.topOf(at)) };
    }

    /// The control `node`, whose validity may be another, or which comes or goes. False when a style cannot be marked.
    fn addControl(self: *Change, node: *NodeBase, view: View) bool {
        if (!isValidated(view)) return true;
        self.validated = true;
        return self.addOwner(node, view);
    }

    /// The form that owns `node` and need not be around it.
    fn addOwner(self: *Change, node: *NodeBase, view: View) bool {
        if (formNamedBy(node, view)) |id| self.sought.forms.add(id);
        if (!self.document.documentBitsConst().form_owners_seen) return true;
        const given = parser_form_owners.in(self.document) orelse return true;
        const form = nodeOf(given.formOf(node.instance()) orelse return true);
        // One that goes with its control has nobody to be told.
        return parser_form_owners.topOf(form) != self.tree or invalidation.stateReaches(self.features, form, .{ .validity = true });
    }

    /// The control has another place among the submit buttons and in the groups, or none there now.
    fn addPlace(self: *Change, view: View) void {
        if (groupOf(view)) |name| self.sought.radios.add(name) else if (isSubmit(view)) self.sought.submits = true else return;
        if (view.indexOfLocal("form") != null) self.anywhere = true;
    }

    /// The controls in `root`: each may be valid now, or be so no more.
    fn addControls(self: *Change, root: *NodeBase) bool {
        var at = root;
        while (elementAfter(at, root)) |node| {
            at = node;
            if (invalidation.reachedBy(node) == .form and !self.addControl(node, element_data.ofNode(node) orelse return false)) return false;
        }
        return true;
    }

    /// The element `root`, which came or went, and what is in it. False where a style of any element may hang on one of them, or one cannot be marked.
    fn addSubtree(self: *Change, root: *NodeBase) bool {
        const given = self.document.documentBitsConst().form_owners_seen;
        // In a form that comes or goes itself: what it owns has no place anywhere else.
        var in_form = false;
        var past: ?*NodeBase = null;
        var at: ?*NodeBase = root;
        while (at) |node| : (at = elementAfter(node, root)) {
            if (in_form and node == past) in_form = false;
            const view = element_data.ofNode(node) orelse return false;
            const id = view.idValueId();
            if (id != .empty) self.ids |= form_watch.idBit(id);
            if (formNamedBy(node, view)) |form| self.named |= form_watch.idBit(form);
            if (node.is_shadow_host) if (tree_helpers.shadowRootForHost(node)) |shadow| {
                self.named |= Known.namesIn(shadow);
            };
            switch (invalidation.reachedBy(node)) {
                .nothing => continue,
                .document_metadata, .root => {
                    if (invalidation.reachesDocument(node)) return false;
                    continue;
                },
                .form => {},
            }
            if (!self.addControl(node, view)) return false;
            if (view.name.is(.html, "form")) {
                if (!in_form) {
                    in_form = true;
                    past = descendant_elements.elementPast(node, root);
                }
                // It may go from controls that the parser gave it (parser_form_owners.Associations.part), and nobody has looked whose they are then.
                if (given and node.child_facts.of_type.holds_outside) self.sought = .everybody;
            } else if (!in_form or view.indexOfLocal("form") != null) self.addPlace(view);
        }
        return true;
    }

    /// The controls of the tree that name their form by an ID that `whose` has: each may have another form than before, or none.
    /// Those that are in what comes or goes itself have been counted.
    fn addNaming(self: *Change, whose: Whose) void {
        var next = elementAfter(self.tree, self.tree);
        while (next) |node| {
            if (whose == .subtree and node == whose.subtree) {
                next = descendant_elements.elementPast(node, self.tree);
                continue;
            }
            next = elementAfter(node, self.tree);
            const view = element_data.ofNode(node) orelse continue;
            const id = formNamedBy(node, view) orelse continue;
            if (!whose.has(id)) continue;
            self.sought.forms.add(id);
            self.addPlace(view);
        }
        self.anywhere = true;
    }

    const Whose = union(enum) {
        /// The element that comes or goes, with what is in it.
        subtree: *NodeBase,
        /// The ID that an element had, and the one that it has.
        ids: [2]ValueId,

        fn has(self: Whose, id: ValueId) bool {
            const root = switch (self) {
                .ids => |ids| return id == ids[0] or id == ids[1],
                .subtree => |root| root,
            };
            var at: ?*NodeBase = root;
            while (at) |node| : (at = elementAfter(node, root)) if (element_data.ofNode(node)) |view| if (view.idValueId() == id) return true;
            return false;
        }
    };

    /// All that hear of it, `above` and what is above that among them. False when a style cannot be marked.
    fn tell(self: *Change, above: ?*NodeBase) bool {
        const features = self.features;
        const known = Known.of(features);
        if (self.validated and features.asksFor(.{ .validity = true })) if (!self.tellHolders(known, above)) return false;
        if (!features.asksFor(.{ .validity = true })) self.sought.forms = .{};
        if (!features.asksFor(.{ .validity = true, .indeterminate = true })) self.sought.radios = .{};
        if (!features.asksFor(.{ .default = true })) self.sought.submits = false;
        if (self.sought.isEmpty()) return true;
        const root = self.rootOfPlaces(above);
        const walked = known.walkedOf(features, root);
        var sought = self.sought.without(walked);
        if (sought.isEmpty()) return true;
        walked.addAll(&sought);
        // More names than there is room for: this walk is the last.
        sought.forms.all = walked.forms.all;
        sought.radios.all = walked.radios.all;
        if (self.moves == 0 and root == self.document and sought.forms.isEmpty() and !sought.submits) if (self.tellListed(known, &sought.radios)) |told| return told;
        return self.walk(known, root, &sought);
    }

    /// What the other submit buttons and the others of the groups are in: the form around the change if it owns nothing that is not in it, and else the tree.
    fn rootOfPlaces(self: *const Change, above: ?*NodeBase) *NodeBase {
        if (self.anywhere or !self.sought.forms.isEmpty() or self.document.documentBitsConst().form_owners_seen) return self.tree;
        var at = above;
        while (at) |node| : (at = node.parent_node) {
            const view = element_data.ofNode(node) orelse break;
            if (view.name.styling.reaches != .form or !view.name.is(.html, "form")) continue;
            const id = view.idValueId();
            return if (id != .empty and self.features.forms.names(self.document, form_watch.idBit(id), self.moves)) self.tree else node;
        }
        return self.tree;
    }

    /// The forms, the fieldsets and the selects from `from` up, each of which is valid by what is in it.
    fn tellHolders(self: *Change, known: *Known, from: ?*NodeBase) bool {
        var at = from;
        while (at) |node| : (at = node.parent_node) {
            const view = element_data.ofNode(node) orelse break;
            if (view.name.styling.reaches != .form) continue;
            if (view.name.is(.html, "select")) {
                // It is a control itself.
                if (!self.addOwner(node, view)) return false;
            } else if (!view.name.is(.html, "form") and !view.name.is(.html, "fieldset")) continue;
            if (known.isNews(self.features, node) and !invalidation.stateReaches(self.features, node, .{ .validity = true })) return false;
        }
        return true;
    }

    /// `node`, a radio button, may be of a group in which another one is on, or none.
    fn tellRadio(self: *Change, known: *Known, node: *NodeBase) bool {
        if (!invalidation.stateReaches(self.features, node, .{ .validity = true, .indeterminate = true })) return false;
        return !self.features.asksFor(.{ .validity = true }) or self.tellHolders(known, node.parent_node);
    }

    /// The radio buttons of the document's own tree that have one of `names`, from its query index. Null where that has no list of the names.
    fn tellListed(self: *Change, known: *Known, names: *const Names) ?bool {
        const document = self.document.instance();
        if (names.all) return null;
        const index = tree_ordered_map.queryIndex(document) orelse return null;
        if (index.standing(by_name) != .made) return null;
        for (names.some[0..names.len]) |name| {
            const candidates = index.withValue(by_name, name_attribute, name) orelse return null;
            var each = candidates.iterator();
            while (each.next()) |node| if (isRadio(element_data.ofNode(node) orelse continue) and !self.tellRadio(known, node)) return false;
        }
        return true;
    }

    fn walk(self: *Change, known: *Known, root: *NodeBase, sought: *const Sought) bool {
        const reader = element_data.NodeReader.of(runtime.BrowserScope.ofInstance(self.document.instance())) orelse return false;
        var at = root;
        while (elementAfter(at, root)) |node| {
            at = node;
            const view = reader.viewOf(node);
            if (view.name.styling.reaches != .form) continue;
            if (view.name.is(.html, "form")) {
                if (sought.forms.has(view.idValueId()) and !invalidation.stateReaches(self.features, node, .{ .validity = true })) return false;
            } else if (groupOf(view)) |name| {
                if (sought.radios.has(name) and !self.tellRadio(known, node)) return false;
            } else if (sought.submits and isSubmit(view)) {
                if (!invalidation.stateReaches(self.features, node, .{ .default = true })) return false;
            }
        }
        return true;
    }
};

/// The element `node` came to `parent` with what is in it, or went from there. False where every style of the document may be another, or a style cannot be
/// marked.
pub fn elementMoved(features: *Features, document: *NodeBase, parent: *NodeBase, node: *NodeBase) bool {
    if (features.asksFor(shared_states)) {
        var change: Change = .of(features, document, parent);
        if (!change.addSubtree(node)) return false;
        const known = &features.forms;
        if (known.names(document, change.ids, change.moves)) change.addNaming(.{ .subtree = node });
        known.named |= change.named;
        if (!change.tell(parent)) return false;
    } else if (reachesDocument(node)) return false;
    return legendMoved(features, document, parent, node);
}

/// Whether every style of the document may be another by `root` or an element in it.
fn reachesDocument(root: *NodeBase) bool {
    const reader = element_data.NodeReader.of(runtime.BrowserScope.ofInstance(root.instance())) orelse return true;
    var at: ?*NodeBase = root;
    while (at) |node| : (at = elementAfter(node, root)) switch (reader.viewOf(node).name.styling.reaches) {
        .nothing, .form => {},
        .document_metadata, .root => if (invalidation.reachesDocument(node)) return true,
    };
    return false;
}

/// A legend that comes to a disabled fieldset, or goes from it: the controls in the legend that was the first, or is it now, are disabled with the others, or
/// no more. (Those in one behind it are, before and after.)
fn legendMoved(features: *Features, document: *NodeBase, parent: *NodeBase, node: *NodeBase) bool {
    const moved = element_data.ofNode(node) orelse return true;
    if (moved.name.styling.reaches != .form or !moved.name.is(.html, "legend")) return true;
    const fieldset = element_data.ofNode(parent) orelse return true;
    if (!fieldset.name.is(.html, "fieldset") or fieldset.indexOfLocal("disabled") == null) return true;
    var at = parent.firstChild();
    const other = while (at) |child| : (at = child.next_sibling) {
        if (child != node) if (element_data.ofNode(child)) |view| if (view.name.is(.html, "legend")) break child;
    } else return true;
    const relation = features.pseudoRelation(disabled_states);
    if (relation.document) return false;
    if (relation.in_has and !invalidation.stateInsideReaches(features, other, disabled_states)) return false;
    if (!invalidation.invalidate(other, false)) return false;
    if (!features.asksFor(shared_states)) return true;
    var change: Change = .of(features, document, parent);
    return change.addControls(other) and change.tell(parent);
}

/// The attribute `name` of `node`, an element of a form's, went from `old` to `new`. `inside`: what is in it asks for it too (a fieldset's `disabled`). False
/// when a style cannot be marked.
pub fn attributeChanged(features: *Features, document: *NodeBase, node: *NodeBase, name: NameId, old: ValueId, new: ValueId, inside: bool) bool {
    if (!features.asksFor(shared_states)) return true;
    const view = element_data.ofNode(node) orelse return false;
    var change: Change = .of(features, document, node);
    change.anywhere = view.indexOfLocal("form") != null;
    if (!change.addControl(node, view)) return false;
    // What an option says is a part of its select.
    if (view.name.is(.html, "option") or view.name.is(.html, "optgroup")) change.validated = true;
    if (inside and view.name.is(.html, "fieldset") and !change.addControls(node)) return false;
    switch (name) {
        attribute_names.comptimeLocalId("type") => {
            const values = attribute_values.tableOf(view.scope);
            const button = view.name.is(.html, "button");
            const input = view.name.is(.html, "input");
            for ([_]ValueId{ old, new }) |value| {
                const kind = if (value != ValueId.none) attribute_values.bytesIn(values, value) else "";
                if (input and std.ascii.eqlIgnoreCase(kind, "radio")) if (nameOf(view)) |group| change.sought.radios.add(group);
                if (button or input and isSubmitType(kind)) change.sought.submits = true;
            }
        },
        attribute_names.comptimeLocalId("name") => if (isRadio(view)) {
            change.sought.radios.add(old);
            change.sought.radios.add(new);
        },
        attribute_names.comptimeLocalId("form") => {
            features.forms.noteName(node, view);
            change.sought.forms.add(old);
            change.addPlace(view);
            change.anywhere = true;
        },
        attribute_names.comptimeLocalId("checked"), attribute_names.comptimeLocalId("required") => if (groupOf(view)) |group| change.sought.radios.add(group),
        else => {},
    }
    return change.tell(node.parent_node);
}

/// `node`, an element of a form's or one that has come to be one, has another state that no attribute and no place says: its value, whether it is checked or
/// valid. False when a style cannot be marked.
pub fn stateChanged(features: *Features, document: *NodeBase, node: *NodeBase) bool {
    if (!features.asksFor(shared_states)) return true;
    const view = element_data.ofNode(node) orelse return false;
    features.forms.noteName(node, view);
    var change: Change = .of(features, document, node);
    change.moves = 0;
    change.anywhere = view.indexOfLocal("form") != null;
    if (!change.addControl(node, view)) return false;
    if (view.name.is(.html, "option")) change.validated = true;
    if (groupOf(view)) |group| change.sought.radios.add(group);
    return change.tell(node.parent_node);
}

/// `node`, a control, has another form owner, or is a control from here on, and stands where it stood. False when a style cannot be marked.
pub fn ownerChanged(features: *Features, document: *NodeBase, node: *NodeBase) bool {
    if (!features.asksFor(shared_states)) return true;
    const view = element_data.ofNode(node) orelse return false;
    features.forms.noteName(node, view);
    var change: Change = .of(features, document, node);
    if (!change.addControl(node, view)) return false;
    change.addPlace(view);
    change.anywhere = true;
    return change.tell(node.parent_node);
}

/// What is in `select` came or went, or has another text: an option, or a part of one. (An option that is chosen now, or is no more, says so itself:
/// `stateChanged`.) False when a style cannot be marked.
pub fn selectChanged(features: *Features, document: *NodeBase, select: *NodeBase) bool {
    if (!features.asksFor(.{ .validity = true })) return true;
    var change: Change = .of(features, document, select);
    change.validated = true;
    return change.tell(select);
}

/// The ID of `node` went from `old` to `new`, where some rule asks for one of `shared_states`: whether a control may have another form by that, whose styles are
/// marked then. Null when one cannot be.
pub fn idChanged(features: *Features, document: *NodeBase, node: *NodeBase, old: ValueId, new: ValueId) ?bool {
    var ids: u32 = 0;
    for ([_]ValueId{ old, new }) |id| if (id != .empty and id != ValueId.none) {
        ids |= form_watch.idBit(id);
    };
    if (!features.forms.names(document, ids, 1)) return false;
    var change: Change = .of(features, document, node);
    change.addNaming(.{ .ids = .{ old, new } });
    if (change.sought.isEmpty()) return false;
    // The form that had the ID is not found by it any more.
    if (element_data.ofNode(node)) |view| if (view.name.is(.html, "form") and !invalidation.stateReaches(features, node, .{ .validity = true })) return null;
    return if (change.tell(null)) true else null;
}
