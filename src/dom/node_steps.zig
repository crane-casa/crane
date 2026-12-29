//! A node type's DOM steps, dispatched by its kind (GitHub #653, #675, #676; lane ins653,
//! [ruling ins653-2]).
//!
//! DOM lets other specifications define insertion, removing, children changed, post-connection,
//! moving and cloning steps, and the HTML Standard defines its own BY LOCAL NAME: "if this standard
//! defines HTML element insertion steps for insertedNode's local name, then run the corresponding
//! HTML element insertion steps" (HTML 2.1.? "Interactions with the DOM": the insertion,
//! post-connection, removing and moving steps for the HTML Standard). Crane flattened them into
//! global lists of callbacks run for EVERY node, each re-deriving the node's kind (brand checks,
//! interface-name and local-name string compares, registry lookups): every inserted node called 24
//! insertion callbacks and every removed node 27 removing callbacks, which were 13-40% of the
//! tree-mutation rows (wpt-results/lanes/ins653/measure/split-main.log).
//!
//! Here a node type declares its steps where the type is defined, on its impl's InternalState:
//!
//!     pub const node_steps: dom.node_steps.Steps = .{ .insertion = &inserted, .removing = &removed };
//!
//! and runtime.buildVTable composes the declarations of every level of the type's State chain,
//! base first, into the type's one VTable entry (`VTable.node_steps`, runtime's `nodeStepsOf`), as
//! it composes `trace_held_nodes`. A node finds its steps with one load through its owner's vtable;
//! a node whose type declares none - div, span, li, a, p, Text - pays that load and a null test.
//! This is the dispatch of Blink's virtual Node::InsertedInto/RemovedFrom, WebKit's
//! Node::insertionSteps/removingSteps and Gecko's nsIContent::BindToTree/UnbindFromTree: one
//! virtual call per node, which only the types that override pay.
//!
//! A step that applies to every element whatever its kind (focus, fullscreen, popover, pointer
//! states, CSS transitions, internal resource links, nonce hiding) is a GENERIC step: registered
//! at process start with a `Filter` the dispatch tests inline before any call (#675: connected
//! only, elements only, the removal's subtree root only, ...), and a `Phase` - before or after the
//! node's kind steps.
//!
//! The per-node order is the HTML Standard's: the element's own steps, then the generic ones
//! (HTML insertion steps 1, then 2-4: form owner, process internal resource links); for removing,
//! the generic `before_kind` ones (HTML removing step 2, the focused area) before the element's
//! own (step 3) and the `after_kind` ones (step 6, popover) after. A step keyed on the PARENT's
//! kind (a media element's children: its source, track and cursor) runs right after the node's
//! own kind steps.
//!
//! Every step returns whether it acted: false from its guard (the kind or state test that made it
//! do nothing), true once it did anything. A Debug build calls every step the dispatch skipped -
//! the generic ones its filter rejected, and every other kind's - and fails if one would have
//! acted ([ruling ins653-2]'s safety net; `audit`). Each step therefore keeps its own guard.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const hook = @import("hook.zig");
const element_data = @import("element_data.zig");
const node_rare_data = @import("node_rare_data.zig");
const node_base = @import("node_base.zig");
const NodeBase = node_base.NodeBase;
const NameSet = @import("attribute_names.zig").NameSet;

const ELEMENT_NODE = NodeBase.ELEMENT_NODE;
const DOCUMENT_NODE = NodeBase.DOCUMENT_NODE;
const DOCUMENT_FRAGMENT_NODE = NodeBase.DOCUMENT_FRAGMENT_NODE;

/// Why a parent's children changed (DOM "children changed steps"); `moved`: a child left (for the
/// old parent) or joined (for the new one) by DOM "move".
pub const ChildrenChange = enum { inserted, removed, replaced_data, moved };

/// DOM insertion steps, given the inserted node (insert step 7.7.3).
pub const Insertion = *const fn (node: *NodeBase) bool;
/// DOM removing steps, given the removed node and the parent the subtree was removed from
/// (remove steps 13-14: the subtree root's parent, for every descendant too).
pub const Removing = *const fn (node: *NodeBase, old_parent: ?*NodeBase) bool;
/// DOM children changed steps, given the parent.
pub const ChildrenChanged = *const fn (parent: *NodeBase, change: ChildrenChange) bool;
/// DOM post-connection steps, given a connected inserted node (insert steps 10-12).
pub const PostConnection = *const fn (node: *NodeBase) bool;
/// DOM moving steps, given the moved node and, for the subtree root alone, its old parent
/// (isSubtreeRoot and oldAncestor in one argument: null for a descendant).
pub const Moving = *const fn (node: *NodeBase, old_parent: ?*NodeBase) bool;
/// DOM cloning steps, given the node, its copy and subtree ("clone a node" step 3).
pub const Cloning = *const fn (node: *runtime.Instance, copy: *runtime.Instance, subtree: bool) anyerror!bool;
/// What a node of the declaring kind has beside its children, given the node and its copy, where "clone a node" with its
/// subtree copies it (`Contents`); null for one with nothing there.
pub const CloningContents = *const fn (node: *NodeBase, copy: *NodeBase) anyerror!?Contents;
/// The root of a tree a node has beside its children, and its copy's, empty: a template's contents. HTML's cloning steps for a
/// template clone each child of the one, with its subtree, into the other. The clone's walk goes into it as into a shadow tree
/// (impls/Node.zig Clone), so templates in one another nest no calls (GitHub #836).
pub const Contents = struct { source: *NodeBase, copy: *NodeBase };
/// DOM adopting steps, given the node, which names its new node document, and the old one ("adopt" step 3.4). They
/// schedule work, and run no script (dom.mutation adoptTree). Those that are no kind's: dom.adopting_steps.
pub const Adopting = *const fn (node: *runtime.Instance, old_document: ?*runtime.Instance) void;
/// Whether the declaring kind's insertion steps have something to do for the node, as its attributes are (`Steps.insertion_when`).
pub const InsertionWhen = *const fn (node: *const NodeBase) bool;
/// Insertion steps for a node whose PARENT is of the declaring kind (the parent's kind decides).
pub const ChildInsertion = *const fn (child: *NodeBase, parent: *NodeBase) bool;
/// Removing steps for the removal's subtree root, removed from a parent of the declaring kind.
pub const ChildRemoving = *const fn (child: *NodeBase, old_parent: *NodeBase) bool;
/// Moving steps for a node whose new or old parent is of the declaring kind.
pub const ChildMoving = *const fn (child: *NodeBase, old_parent: ?*NodeBase) bool;
/// DOM attribute change steps for an element of the declaring kind, with the attributes they are for: in no namespace,
/// and for an SVG kind in one too (dom.attribute_change_steps).
pub const AttributeChanged = @import("attribute_change_steps.zig").TypeSteps;

/// A node type's steps. Every field is optional; a level of a State chain declares the ones it
/// defines, and `compose` joins the levels' declarations base first.
pub const Steps = struct {
    insertion: ?Insertion = null,
    /// `insertion` is for some elements of the kind alone, and this says for which: for any other its insertion is one of a kind
    /// without such steps. (An input's are a radio button's and an image button's, and a list of rows with a checkbox each was
    /// listed for them; GitHub #2251.) Of the level that declares them, which is then the only one that does.
    insertion_when: ?InsertionWhen = null,
    removing: ?Removing = null,
    children_changed: ?ChildrenChanged = null,
    /// How often `children_changed` runs for a parent "clone a node" gives its children: said by
    /// every level that declares those steps, or it does not compile.
    children_changed_in_clone: ?InClone = null,
    /// The kind's children changed steps read the text its element has once
    /// they run, and nothing else: so a lone Text may take new data where the
    /// standard replaces it with a new one, and the steps run once, for the
    /// text that stays, not twice (mutation.replaceOnlyText). A title's:
    /// `document.title = 'x'` tells of the new title, and never of none.
    /// Whom they tell is the engine's own - a DevTools client's targets - and
    /// they run no script, fail on nothing and free nothing: a direct writer
    /// runs them itself (`Telling.quiet`).
    children_changed_reads_text: bool = false,
    post_connection: ?PostConnection = null,
    moving: ?Moving = null,
    cloning: ?Cloning = null,
    /// One level of a chain declares it, at most, as `attribute_changed`.
    cloning_contents: ?CloningContents = null,
    /// One level of a chain declares it, at most, as `attribute_changed`.
    adopting: ?Adopting = null,
    child_insertion: ?ChildInsertion = null,
    child_removing: ?ChildRemoving = null,
    child_moving: ?ChildMoving = null,
    /// One level of a chain declares it, at most: `Composed` has no case for two.
    attribute_changed: ?AttributeChanged = null,
    /// `attribute_changed` finds nothing to do for a copy that is made from its source (dom.node_copy): its state is born with
    /// what those steps would write, for its attributes are the source's. Said by the level that declares them.
    copies_are_born_changed: bool = false,

    /// The steps of a State chain whose levels declare `levels`, base first: each field a function
    /// that runs every level's in that order (and acted if any did), or the one level's own, or
    /// null. runtime.buildVTable calls it through the declaration's type, so runtime names no DOM
    /// type.
    pub fn compose(comptime levels: []const Steps) Steps {
        comptime {
            var out: Steps = .{};
            for (levels) |level| {
                if ((level.children_changed == null) != (level.children_changed_in_clone == null))
                    @compileError("node_steps: a kind that declares children_changed says how often a clone runs it (children_changed_in_clone), and only such a kind does");
                if (level.children_changed_in_clone) |often| {
                    if (out.children_changed_in_clone != .each_insertion) out.children_changed_in_clone = often;
                }
            }
            // Every level that has such steps says so.
            out.children_changed_reads_text = for (levels) |level| {
                if (level.children_changed != null and !level.children_changed_reads_text) break false;
            } else true;
            for (levels) |level| if (level.copies_are_born_changed) {
                if (level.attribute_changed == null) @compileError("node_steps: a kind whose copies are born with what its attribute change steps would write has such steps (copies_are_born_changed)");
                out.copies_are_born_changed = true;
            };
            var inserting = 0;
            for (levels) |level| {
                if (level.insertion != null) inserting += 1 else if (level.insertion_when != null) @compileError("node_steps: insertion_when is of the level that declares the insertion steps");
            }
            if (inserting > 1) for (levels) |level| if (level.insertion_when != null) @compileError("node_steps: insertion_when speaks for one level's insertion steps, and two levels declare some");
            for (@typeInfo(Steps).@"struct".field_names) |name| {
                if (std.mem.eql(u8, name, "children_changed_in_clone") or std.mem.eql(u8, name, "children_changed_reads_text") or std.mem.eql(u8, name, "copies_are_born_changed")) continue;
                var list: []const @typeInfo(@FieldType(Steps, name)).optional.child = &.{};
                for (levels) |level| {
                    if (@field(level, name)) |f| list = list ++ .{f};
                }
                @field(out, name) = switch (list.len) {
                    0 => null,
                    1 => list[0],
                    else => if (std.mem.eql(u8, name, "attribute_changed") or std.mem.eql(u8, name, "adopting") or std.mem.eql(u8, name, "cloning_contents") or std.mem.eql(u8, name, "insertion_when"))
                        @compileError("node_steps: two levels of one type declare " ++ name)
                    else
                        &Composed(name, list[0..list.len].*).run,
                };
            }
            return out;
        }
    }

    /// Whether the kind's insertion or post-connection steps are for `node`, one of the kind.
    pub fn insertsFor(self: *const Steps, node: *const NodeBase) callconv(hot) bool {
        if (self.post_connection != null) return true;
        if (self.insertion == null) return false;
        return if (self.insertion_when) |when| when(node) else true;
    }
};

/// How often a kind's children changed steps run for a parent whose children "clone a node" copies
/// ([ruling ins653-35], item 3). DOM "clone a node" step 5 appends each child's copy, and each
/// append runs them (DOM "insert" step 9). Every kind there is runs them on a copy no document
/// holds and no script has seen, which is to say: they find nothing to do, or the last run finds
/// what all of them together would have left.
pub const InClone = enum {
    /// Once, after the last child: the result is what one run per child leaves. WebKit does this
    /// for every parent (ContainerNode::cloneChildNodesImpl: one childrenChanged with
    /// makeChildChangeForCloneInsertion, after all the children are linked). It is no departure
    /// from the DOM Standard, since nothing can tell: the kind's own test holds it to that
    /// (tests/dom/ins653_clone_core_test.zig).
    once,
    /// After each child, as the standard has it: a kind whose result would differ.
    each_insertion,
};

/// What "clone a node" asks of a copy's kind and of its parent's (dom.node_copy, dom.mutation
/// DetachedCopies): which of its declared steps can have something to do for a copy no document
/// holds. Known at compile time for a copy made from its source (`InterfaceKind.traits`).
pub const CopyTraits = packed struct(u8) {
    /// The kind has cloning steps, or contents to clone: "create an element" makes its copies.
    cloning: bool = false,
    /// It has insertion steps: its copies are appended with them.
    insertion: bool = false,
    /// It has steps for a child's insertion, or children changed steps for each one: its
    /// children's copies are appended with them.
    child_insertion: bool = false,
    /// It has children changed steps that a clone runs once (`InClone.once`).
    children_changed: bool = false,
    /// It has attribute change steps that a copy's attributes may have something for.
    attribute_changed: bool = false,
    _: u3 = 0,

    pub fn of(steps: ?*const Steps) CopyTraits {
        const own = steps orelse return .{};
        return .{
            .cloning = own.cloning != null or own.cloning_contents != null,
            .insertion = own.insertion != null,
            .child_insertion = own.child_insertion != null or own.children_changed_in_clone == .each_insertion,
            .children_changed = own.children_changed_in_clone == .once,
            .attribute_changed = own.attribute_changed != null and !own.copies_are_born_changed,
        };
    }
};

/// A field's composed function: every level's, in order.
fn Composed(comptime name: []const u8, comptime list: anytype) type {
    const F = @typeInfo(@FieldType(Steps, name)).optional.child;
    const Fn = @typeInfo(F).pointer.child;
    const params = @typeInfo(Fn).@"fn".param_types;
    return switch (params.len) {
        2 => struct {
            fn run(a: params[0].?, b: params[1].?) @typeInfo(Fn).@"fn".return_type.? {
                var acted = false;
                inline for (list) |f| {
                    if (@typeInfo(@typeInfo(Fn).@"fn".return_type.?) == .error_union) {
                        if (try f(a, b)) acted = true;
                    } else if (f(a, b)) acted = true;
                }
                return acted;
            }
        },
        1 => struct {
            fn run(a: params[0].?) bool {
                var acted = false;
                inline for (list) |f| {
                    if (f(a)) acted = true;
                }
                return acted;
            }
        },
        3 => struct {
            fn run(a: params[0].?, b: params[1].?, c: params[2].?) @typeInfo(Fn).@"fn".return_type.? {
                var acted = false;
                inline for (list) |f| {
                    if (try f(a, b, c)) acted = true;
                }
                return acted;
            }
        },
        else => @compileError("node_steps: no composition for " ++ name),
    };
}

/// The steps `node`'s type declares, or null: one load through the owner's vtable.
pub inline fn of(node: *const NodeBase) ?*const Steps {
    const instance = node.registeredInstance() orelse return null;
    return ofInstance(instance);
}

/// The steps `instance`'s type declares, or null.
pub fn ofInstance(instance: *const runtime.Instance) callconv(hot) ?*const Steps {
    const steps = instance.vtable.node_steps orelse return null;
    return @ptrCast(@alignCast(steps));
}

/// An interface, as a value: whether an instance implements it is one read of its vtable's
/// ancestry (runtime.Instance.implements, with the comptime answers kept).
pub const Kind = struct {
    id: runtime.TypeId,
    depth: usize,

    pub fn of(comptime State: type) Kind {
        return .{ .id = runtime.typeId(State), .depth = runtime.depthOf(State) };
    }

    pub fn matches(self: Kind, instance: *const runtime.Instance) bool {
        const ancestors = instance.vtable.ancestors.entries();
        return ancestors.len > self.depth and ancestors[ancestors.len - 1 - self.depth].id == self.id;
    }
};

/// When a generic step applies (#675). Each true field is one more test; all must pass. A step
/// for one kind of element is that kind's own step (`Steps`), never a generic one.
pub const Filter = struct {
    /// Only an element (the node; for children changed, the parent).
    elements: bool = false,
    /// Only a connected node - for removing, only a node removed from a connected parent; for
    /// children changed, only a connected parent (a document counts).
    connected: bool = false,
    /// Removing and moving: only the subtree root (a descendant keeps its parent).
    subtree_root: bool = false,
    /// Only a node whose rare data has a nonce field: an element that was ever given a nonce (its
    /// [[CryptographicNonce]]). Rare data alone says little - every shadow host has some.
    nonce: bool = false,
    /// Only an element that has a content attribute: a step that reads whatever attributes it has.
    attributes: bool = false,
    /// Only an element that has an attribute, in no namespace, one of these static names or one
    /// another step of the same kind names: the dispatch asks once for all of them
    /// (`Facts.named`), so a step may still run for an element with none of its own. Empty: any.
    named: NameSet = .{},
    /// Only a node of this node type (for children changed, the parent): DOCUMENT_NODE, the one a
    /// filter names - a Document is any node of that type, whatever its interface.
    node_type: ?u8 = null,
    /// Only in a document whose sticky bit of this name is set (NodeBase.DocumentBits): the step
    /// acts on nothing until something set it, so a document that never had one calls no step.
    /// The first two, `element_styles_seen` and `scrolled_seen` say it of some element of the document,
    /// and the node's own word stands with them (`Facts.ownOf`); `adopting_roots_seen` is asked of a
    /// shadow root alone.
    top_layer_seen: bool = false,
    designations_seen: bool = false,
    use_trees_seen: bool = false,
    style_resources_seen: bool = false,
    element_styles_seen: bool = false,
    expect_links_seen: bool = false,
    scrolled_seen: bool = false,
    adopting_roots_seen: bool = false,

    /// The facts this filter requires (`Facts`): its tests as one mask.
    fn requires(self: Filter) Facts.Set {
        var mask: Facts.Set = 0;
        if (self.elements) mask |= Facts.element;
        if (self.connected) mask |= Facts.connected;
        if (self.subtree_root) mask |= Facts.subtree_root;
        if (self.nonce) mask |= Facts.nonce;
        if (self.attributes) mask |= Facts.element | Facts.attributes;
        if (!self.named.isEmpty()) mask |= Facts.element | Facts.named;
        if (self.node_type) |node_type| {
            if (node_type != DOCUMENT_NODE) std.debug.panic("node_steps: a generic step's node_type filter names DOCUMENT_NODE or nothing, not {d}", .{node_type});
            mask |= Facts.document;
        }
        return mask | Facts.fromDocument(.{
            .top_layer_seen = self.top_layer_seen,
            .designations_seen = self.designations_seen,
            .use_trees_seen = self.use_trees_seen,
            .style_resources_seen = self.style_resources_seen,
            .element_styles_seen = self.element_styles_seen,
            .expect_links_seen = self.expect_links_seen,
            .scrolled_seen = self.scrolled_seen,
            .adopting_roots_seen = self.adopting_roots_seen,
        });
    }

    /// Whether `subject` passes - for tests; the dispatch reads its phase list's table.
    pub fn accepts(self: Filter, subject: *const NodeBase, connected: bool, subtree_root: bool) bool {
        const required = self.requires();
        var asks: Facts.Asks = .all;
        asks.names = self.named;
        return Facts.of(subject, connected, subtree_root, &asks) & required == required;
    }
};

/// What a filter can ask of a node without a call, as bits: computed once per node and step kind.
/// A node's own facts are the low bits, its document's the high ones; each half indexes a table of
/// the steps it passes (`Lists`).
const Facts = struct {
    /// A node's facts, as a set of the bits below.
    const Set = u15;
    const element: Set = 1;
    const connected: Set = 2;
    const subtree_root: Set = 4;
    const nonce: Set = 8;
    const document: Set = 16;
    /// The element has a content attribute (element_data.mayHaveAttributes).
    const attributes: Set = 32;
    /// The element has an attribute some step of the kind being dispatched names (`Filter.named`;
    /// element_data.mayHaveNamed).
    const named: Set = 64;
    /// The node's own facts take the bits below this one, and the node document's sticky bits a
    /// filter can name (NodeBase.DocumentBits.StepFacts) the bits from it.
    const node_bits = 7;
    const node_mask: Set = (1 << node_bits) - 1;
    const document_mask: Set = ~node_mask;
    /// How many values each half takes: its table has one entry each.
    const node_values = 1 << node_bits;
    const document_values = 1 << (@bitSizeOf(Set) - node_bits);

    /// The facts a document's bits give the nodes that name it.
    fn fromDocument(seen: NodeBase.DocumentBits) callconv(hot) Set {
        return @as(Set, seen.stepFacts()) << node_bits;
    }

    /// Some element of the document was named by a pointer state, the focused area or a pointer capture.
    const designations: Set = fromDocument(.{ .designations_seen = true });
    /// Some element of the document was scrolled, which is one of the designations (`child_facts.designated`).
    const scrolls: Set = fromDocument(.{ .scrolled_seen = true });
    /// Some element of the document was in its top layer, or pressed while a popover showed.
    const top_layer: Set = fromDocument(.{ .top_layer_seen = true });
    /// Some element of the document has a style state.
    const element_styles: Set = fromDocument(.{ .element_styles_seen = true });
    /// Some shadow root of the document adopted a style sheet.
    const adopting_roots: Set = fromDocument(.{ .adopting_roots_seen = true });
    /// The document's facts that are about one node or another, and not about the document.
    const of_elements: Set = designations | scrolls | top_layer | element_styles | adopting_roots;

    /// `facts`, those of `of_elements` only where they are so of `node` too: it has a style state;
    /// one of them named it. So in a page that somebody works in, the removal of any other node
    /// calls no step for them (lane ins653). The steps for the designations run for the root of
    /// what is removed alone, and look for one in it: a root that holds other nodes may hold it.
    inline fn ownOf(node: *const NodeBase, facts: Set) Set {
        if (facts & of_elements == 0) return facts;
        var not: Set = 0;
        if (!node.child_facts.styled) not |= element_styles;
        if (node.node_type != DOCUMENT_FRAGMENT_NODE) not |= adopting_roots;
        if (!node.child_facts.designated) {
            not |= top_layer;
            if (node.firstChild() == null and !node.is_shadow_host) not |= designations | scrolls;
        }
        return facts & ~not;
    }

    comptime {
        if (@bitSizeOf(Set) - node_bits != @bitSizeOf(NodeBase.DocumentBits.StepFacts)) @compileError("node_steps: the document's half of the facts is NodeBase.DocumentBits.StepFacts");
    }

    /// The facts that cost a load outside the node: computed only when some step of the kind being
    /// dispatched names one (`Lists.asks`).
    const Asks = struct {
        /// The facts of the document that some step names.
        document: Set = 0,
        /// What every step that reads an element's attributes requires beside them: only a node
        /// with these facts is asked for its attributes - with today's steps a connected element,
        /// so a detached insertion loads nothing. `never` while no step reads them.
        attributes_with: Set = never,
        /// The names the steps' filters name, all of them, and what every step that names one
        /// requires beside it, as `attributes_with`.
        names: NameSet = .{},
        names_with: Set = never,

        /// More than any node has (none is an element and a document).
        const never: Set = std.math.maxInt(Set);
        const all: Asks = .{ .document = document_mask, .attributes_with = element, .names_with = element };

        fn none(self: *const Asks) callconv(hot) bool {
            return self.document == 0 and self.nothingOfAttributes();
        }

        /// No step reads an element's attributes.
        inline fn nothingOfAttributes(self: *const Asks) bool {
            return self.attributes_with & self.names_with == never;
        }
    };

    /// `node`'s facts; its document's only the ones that `asks.document` has, so a kind whose steps
    /// name none never reads the document. A node that names no live document has them all: the step's own
    /// guard then decides.
    inline fn of(node: *const NodeBase, is_connected: bool, is_root: bool, asks: *const Asks) Set {
        return ofSeen(node, is_connected, is_root, asks, null);
    }

    /// `of`, for a node whose document's bits are `seen`.
    inline fn ofSeen(node: *const NodeBase, is_connected: bool, is_root: bool, asks: *const Asks, seen: Seen) Set {
        var bits: Set = 0;
        if (node.node_type == ELEMENT_NODE) bits |= element;
        if (node.node_type == DOCUMENT_NODE) bits |= document;
        if (is_connected) bits |= connected;
        if (is_root) bits |= subtree_root;
        if (node_rare_data.has(node.rare, .nonce)) bits |= nonce;
        if (asks.document != 0) bits |= ownOf(node, ofDocumentSeen(node, seen) & asks.document);
        return bits | ofAttributes(node, bits, asks);
    }

    /// What `node`'s attributes add to `facts`, its other facts: `attributes` and `named`, each
    /// only where some step asks for it of a node with these facts and it is not among them yet.
    inline fn ofAttributes(node: *const NodeBase, facts: Set, asks: *const Asks) Set {
        if (asks.nothingOfAttributes()) return 0;
        var bits: Set = 0;
        if (facts & (asks.attributes_with | attributes) == asks.attributes_with and element_data.mayHaveAttributes(node)) bits |= attributes;
        if (facts & (asks.names_with | named) == asks.names_with and element_data.mayHaveAttributes(node) and element_data.mayHaveNamed(node, &asks.names)) bits |= named;
        return bits;
    }
};

/// The facts a node takes from its node document (`Facts.of`): one shift of its word of bits.
inline fn ofDocument(node: *const NodeBase) Facts.Set {
    const document = node.getNodeDocumentConst() orelse return Facts.document_mask;
    return Facts.fromDocument(document.documentBitsConst());
}

/// The bits of the node document of the nodes a mutation is about, where it has read them (dom.
/// mutation Around); null where each node is asked for its own.
pub const Seen = ?NodeBase.DocumentBits;

/// `ofDocument`, of `seen` when it is known.
inline fn ofDocumentSeen(node: *const NodeBase, seen: Seen) Facts.Set {
    return if (seen) |bits| Facts.fromDocument(bits) else ofDocument(node);
}

/// Before or after the node's kind steps.
pub const Phase = enum { before_kind, after_kind };

/// What a generic step registers: its function, its filter and its phase.
pub fn Generic(comptime F: type) type {
    return struct {
        run: F,
        filter: Filter = .{},
        phase: Phase = .after_kind,
        /// The step tells nobody: what it changes, the engine keeps for itself. It runs no script,
        /// queues no reaction, record or tree for teardown, and fails on nothing. So a direct writer
        /// runs it too, as "insert" and "remove" do (dom.mutation insertDirectly); any other step
        /// that is due makes the change the generic callback's.
        tells_nobody: bool = false,
        /// A children changed step's: it has something to do where a child has new data and none came or went
        /// (`ChildrenChange.replaced_data`). One that says no does nothing for that change.
        reads_data: bool = true,
    };
}

/// A registered generic step as the dispatch keeps it: its filter folded into a mask.
fn Entry(comptime F: type) type {
    return struct {
        run: F,
        requires: Facts.Set,
        /// `Generic.tells_nobody`.
        tells_nobody: bool,
        /// `Generic.reads_data`.
        reads_data: bool,

        inline fn passes(self: *const @This(), facts: Facts.Set) bool {
            return facts & self.requires == self.requires;
        }
    };
}

const max_generic = 16;
/// A bit per step of a phase list.
const Mask = u16;
comptime {
    if (@bitSizeOf(Mask) != max_generic) @compileError("node_steps: a phase list's Mask has a bit per step");
}

/// One phase's generic steps, in registration order.
fn PhaseList(comptime F: type) type {
    return struct {
        const Self = @This();
        entries: [max_generic]Entry(F) = undefined,
        len: u8 = 0,

        fn slice(self: *const Self) []const Entry(F) {
            return self.entries[0..self.len];
        }

        /// The new entry's bit in a `Mask`; null when it is there already.
        fn append(self: *Self, entry: Entry(F)) ?Mask {
            for (self.slice()) |existing| {
                // Once per function: a repeated install (a test that installs again) adds nothing.
                if (std.meta.eql(existing, entry)) return null;
            }
            if (self.len == max_generic) std.debug.panic("node_steps: more than {d} generic steps in a phase", .{max_generic});
            self.entries[self.len] = entry;
            defer self.len += 1;
            return @as(Mask, 1) << @intCast(self.len);
        }
    };
}

/// The steps of a kind that some facts pass: a bit per step, the phase before the node's kind steps
/// in the low half and the phase after it in the high one - so one test says that there is none.
const Passed = packed struct(u32) {
    before: Mask = 0,
    after: Mask = 0,

    const all: Passed = @bitCast(@as(u32, std.math.maxInt(u32)));

    fn add(self: *Passed, steps: Passed) void {
        self.* = @bitCast(@as(u32, @bitCast(self.*)) | @as(u32, @bitCast(steps)));
    }

    fn none(self: Passed) callconv(hot) bool {
        return @as(u32, @bitCast(self)) == 0;
    }

    fn both(self: Passed, other: Passed) callconv(hot) Passed {
        return @bitCast(@as(u32, @bitCast(self)) & @as(u32, @bitCast(other)));
    }

    inline fn without(self: Passed, other: Passed) Passed {
        return @bitCast(@as(u32, @bitCast(self)) & ~@as(u32, @bitCast(other)));
    }

    /// What these steps come to, where `telling` are the ones that may tell somebody.
    inline fn tells(self: Passed, telling: Passed) Telling {
        if (self.none()) return .none;
        return if (self.both(telling).none()) .quiet else .telling;
    }
};

/// A step kind's generic steps, by phase, and its TABLES: for each value of a node's own facts the
/// steps whose filter's node half they pass, and for each value of its document's the steps whose
/// document half they pass. A filter's tests must all pass, so the steps a node runs are in both:
/// two loads and one `and`, and no test per step (a detached div's insertion reads one zero). The
/// tables get each step's bits as it is registered - the same write as the step's, which the hook
/// slot allows only while the process starts or into a test's override (hook.zig `installing`: a
/// registration after start panics in every build) - so no step registered is ever missing from
/// them; a Debug build checks them against the steps at every dispatch (`auditTable`).
fn Lists(comptime F: type) type {
    return struct {
        const Self = @This();
        before: PhaseList(F) = .{},
        after: PhaseList(F) = .{},
        by_node: [Facts.node_values]Passed = @splat(.{}),
        by_document: [Facts.document_values]Passed = @splat(.{}),
        /// Which of the facts that cost a load some step's filter names (`Facts.of`).
        asks: Facts.Asks = .{},
        /// The steps that may tell somebody: all but the ones that say they do not (`Generic.tells_nobody`).
        telling: Passed = .{},
        /// Of those, the ones for a node that has an attribute they name, and those names. `Facts.named` says that it has
        /// one some step of the kind names, so a direct writer asks for these again: an element with a `style`, which a
        /// step that tells nobody is for, is no candidate for the focus.
        telling_named: Passed = .{},
        telling_names: NameSet = .{},
        /// The steps that a node of a tree in no document may run: all but the ones that require it to be connected.
        detached: Passed = .{},
        /// The steps that new data of a child is for (`Generic.reads_data`).
        for_data: Passed = .{},

        /// The generic steps a node with `facts` runs.
        inline fn steps(self: *const Self, facts: Facts.Set) Passed {
            const of_node = self.by_node[facts & Facts.node_mask];
            return of_node.both(self.by_document[facts >> Facts.node_bits]);
        }

        /// Registers a step. The tables say of each step by itself whether some facts pass its filter, so a new one sets
        /// its own bit in them and asks for no other: every start of the program registers them all.
        fn add(self: *Self, phase: Phase, entry: Entry(F)) void {
            const own: Passed = switch (phase) {
                .before_kind => .{ .before = self.before.append(entry) orelse return },
                .after_kind => .{ .after = self.after.append(entry) orelse return },
            };
            const of_node = entry.requires & Facts.node_mask;
            for (&self.by_node, 0..) |*passed, facts| if (@as(Facts.Set, @intCast(facts)) & of_node == of_node) passed.add(own);
            const of_document = entry.requires & Facts.document_mask;
            for (&self.by_document, 0..) |*passed, facts| if ((@as(Facts.Set, @intCast(facts)) << Facts.node_bits) & of_document == of_document) passed.add(own);
            if (!entry.tells_nobody) self.telling.add(own);
            if (!entry.tells_nobody and entry.requires & Facts.named != 0) self.telling_named.add(own);
            if (entry.requires & Facts.connected == 0) self.detached.add(own);
            if (entry.reads_data) self.for_data.add(own);
        }

        /// What the generic steps come to that a node with `facts` and `attributes` runs.
        inline fn tellingFor(self: *const Self, node: *const NodeBase, facts: Facts.Set, attributes: element_data.Attributes) Telling {
            const due = self.steps(facts);
            const answer = due.tells(self.telling);
            if (answer != .telling or due.both(self.telling_named).none() or attributes.mayHaveNamed(node, &self.telling_names)) return answer;
            return due.without(self.telling_named).tells(self.telling);
        }
    };
}

// Process-wide, written once at start-up (hook.zig): the generic steps.
var generic_insertion: hook.Hook(Lists(Insertion)) = .init(.{});
var generic_removing: hook.Hook(Lists(Removing)) = .init(.{});
var generic_children_changed: hook.Hook(Lists(ChildrenChanged)) = .init(.{});
var generic_post_connection: hook.Hook(Lists(PostConnection)) = .init(.{});
var generic_moving: hook.Hook(Lists(Moving)) = .init(.{});
var generic_cloning: hook.Hook(Lists(Cloning)) = .init(.{});

fn register(comptime F: type, slot: anytype, step: Generic(F)) void {
    const lists = slot.installing();
    const entry: Entry(F) = .{ .run = step.run, .requires = step.filter.requires(), .tells_nobody = step.tells_nobody, .reads_data = step.reads_data };
    lists.asks.document |= entry.requires & Facts.document_mask;
    if (entry.requires & Facts.attributes != 0) lists.asks.attributes_with &= entry.requires & ~(Facts.attributes | Facts.named);
    if (entry.requires & Facts.named != 0) {
        lists.asks.names = lists.asks.names.with(step.filter.named);
        if (!step.tells_nobody) lists.telling_names = lists.telling_names.with(step.filter.named);
        lists.asks.names_with &= entry.requires & ~(Facts.attributes | Facts.named);
    }
    lists.add(step.phase, entry);
}

pub fn registerInsertion(step: Generic(Insertion)) void {
    register(Insertion, &generic_insertion, step);
}
pub fn registerRemoving(step: Generic(Removing)) void {
    register(Removing, &generic_removing, step);
}
pub fn registerChildrenChanged(step: Generic(ChildrenChanged)) void {
    register(ChildrenChanged, &generic_children_changed, step);
}
pub fn registerPostConnection(step: Generic(PostConnection)) void {
    register(PostConnection, &generic_post_connection, step);
}
pub fn registerMoving(step: Generic(Moving)) void {
    register(Moving, &generic_moving, step);
}
pub fn registerCloning(step: Generic(Cloning)) void {
    register(Cloning, &generic_cloning, step);
}

/// The step kinds a node gets while the fast fragment parser builds its tree (mutation.
/// appendParserBuilt) and when that tree's fragment gives its children up (forgetUnnotifiedChildren).
pub const DetachedStep = enum { insertion, removing, children_changed };

/// Whether a generic step of `which` could act on `node` - for children changed, the parent - in a
/// tree no document holds: a step whose filter `node` passes as a disconnected subtree root (the
/// most a filter can be passed by such a node). Its own kind's steps are `of(node)`'s. The fast
/// fragment parser's audit (mutation.fast_parser_audited_kinds) rests on the answer being false for
/// every kind it makes; tests/dom/ins653_node_steps_test.zig holds it to that.
pub fn genericMayActDetached(comptime which: DetachedStep, node: *const NodeBase) bool {
    return genericSteps(which, node, false, true) != 0;
}

/// How many generic steps of `which` the dispatch calls for `node` - for children changed, the
/// parent - given whether its tree is connected and whether it is the subtree root.
pub fn genericSteps(comptime which: DetachedStep, node: *const NodeBase, is_connected: bool, is_root: bool) usize {
    return switch (which) {
        .insertion => countOf(generic_insertion.read(), node, is_connected, is_root),
        .removing => countOf(generic_removing.read(), node, is_connected, is_root),
        .children_changed => countOf(generic_children_changed.read(), node, is_connected, is_root),
    };
}

fn countOf(lists: anytype, node: *const NodeBase, is_connected: bool, is_root: bool) usize {
    var asks: Facts.Asks = .all;
    asks.names = lists.asks.names;
    return @popCount(@as(u32, @bitCast(lists.steps(Facts.of(node, is_connected, is_root, &asks)))));
}

/// Whether no step would hear of a Text with no rare data that comes to `parent` as its child or
/// goes from it, in a document whose bits are `seen`: no generic removing, insertion or
/// post-connection step takes a Text there, and `parent`'s kind has no step for a child, nor for its
/// children's change but one that reads the text alone (a Text's own kind has none). The children
/// changed steps are the caller's to run (mutation.replaceOnlyText).
pub fn noStepForText(parent: *const NodeBase, seen: NodeBase.DocumentBits) bool {
    if (of(parent)) |steps| {
        if (steps.child_insertion != null or steps.child_removing != null) return false;
        if (steps.children_changed != null and !steps.children_changed_reads_text) return false;
    }
    // As the root of a removed subtree: the most any of the three kinds' filters asks of a Text,
    // which none of the document's designations names and which has no style state (`Facts.ownOf`).
    var facts = (Facts.fromDocument(seen) & ~Facts.of_elements) | Facts.subtree_root;
    if (connectedNode(parent)) facts |= Facts.connected;
    return generic_removing.read().steps(facts).none() and
        generic_insertion.read().steps(facts).none() and
        generic_post_connection.read().steps(facts).none();
}

/// A test's own copies of the generic registries, until `restore()`.
pub const RegistriesOverride = struct {
    insertion: @TypeOf(generic_insertion).Override,
    removing: @TypeOf(generic_removing).Override,
    children_changed: @TypeOf(generic_children_changed).Override,
    post_connection: @TypeOf(generic_post_connection).Override,
    moving: @TypeOf(generic_moving).Override,
    cloning: @TypeOf(generic_cloning).Override,

    pub fn restore(self: RegistriesOverride) void {
        self.cloning.restore();
        self.moving.restore();
        self.post_connection.restore();
        self.children_changed.restore();
        self.removing.restore();
        self.insertion.restore();
    }
};

pub fn overrideRegistriesForTest() RegistriesOverride {
    return .{
        .insertion = generic_insertion.overrideForTest(generic_insertion.get()),
        .removing = generic_removing.overrideForTest(generic_removing.get()),
        .children_changed = generic_children_changed.overrideForTest(generic_children_changed.get()),
        .post_connection = generic_post_connection.overrideForTest(generic_post_connection.get()),
        .moving = generic_moving.overrideForTest(generic_moving.get()),
        .cloning = generic_cloning.overrideForTest(generic_cloning.get()),
    };
}

inline fn connectedNode(node: *const NodeBase) bool {
    return node.is_connected or node.node_type == DOCUMENT_NODE;
}

// ============================================================================
// Which nodes a step is for
// ============================================================================

/// The steps a mutation runs over a whole subtree.
pub const SubtreeStep = enum { insertion, removing };

/// Whether any insertion step - or any removing step - is for a node of one subtree, asked in the
/// one walk that connects or disconnects it (dom.mutation insertedSubtree, removedSubtree; lane
/// ins653 D23). What the nodes share - whether they are connected, their node document's bits, the
/// steps those two leave - is read once (`init`), and a node is then asked for what is its own:
/// its kind, its nonce, its attributes. Most nodes of most subtrees answer no, so the walk
/// lists nothing and nothing is dispatched for them. Blink does this with a virtual call a node:
/// InsertedInto and RemovedFrom are what a kind overrides, and only the nodes that ask
/// for more are kept in a list (ContainerNode::NotifyNodeInsertedInternal's
/// post_insertion_notification_targets).
///
/// The answer is for the moment it is read. A step that runs later may change it for the nodes
/// after its own, so the walk's answer decides only where the list starts: no step runs before the
/// first node one is for. From there each node is asked again as it is reached (`runInsertion`,
/// `runRemoving`). A Debug build dispatches every node and fails if a step was for one that said no.
pub fn Due(comptime which: SubtreeStep) type {
    return struct {
        const Self = @This();
        const inserting = which == .insertion;

        lists: *const Lists(if (inserting) Insertion else Removing),
        /// An insertion's own answer covers insert steps 10-12 too (`runInsertion`'s result).
        post: if (inserting) *const Lists(PostConnection) else void,
        /// The facts every node of the subtree has: those of the document that are about one element
        /// or another (`Facts.of_elements`) among them, which each node is asked for itself.
        shared: Facts.Set,
        /// The steps their document half leaves.
        of_document: Passed,
        post_of_document: if (inserting) Passed else void,
        /// Whether some node of the subtree can pass a generic step at all: none, for the steps
        /// there are today, when the tree is not connected.
        generic: bool,
        /// Whether some step names an attribute a node of the subtree would be asked for.
        names: bool,
        /// Every node from here on has a step: `parent`'s kind has one for a child, or an
        /// ancestor's in the subtree has.
        all: bool,

        /// For the subtree of `node`, which is connected - for a removal, was, by its old parent -
        /// when `connected`. `parent` is the node its kind's child steps would be `parent`'s for:
        /// null where the caller asks for `node`'s descendants alone. `root`: for a removal,
        /// whether the nodes asked for are the subtree's root. `seen`: their document's bits.
        pub inline fn init(node: *const NodeBase, connected: bool, root: bool, parent: ?*const NodeBase, seen: Seen) Self {
            const lists = if (inserting) generic_insertion.read() else generic_removing.read();
            const post = if (inserting) generic_post_connection.read() else {};
            var shared: Facts.Set = ofDocumentSeen(node, seen);
            if (connected) shared |= Facts.connected;
            if (root) shared |= Facts.subtree_root;
            // A filter's tests must all pass, so a node with fewer facts passes no other step.
            const own = Facts.element | Facts.nonce | Facts.attributes | Facts.named;
            const most = lists.steps(shared | own);
            const post_most = if (inserting) post.steps(shared | own) else Passed{};
            const parent_steps = if (parent) |p| of(p) else null;
            return .{
                .lists = lists,
                .post = post,
                .shared = shared,
                .of_document = lists.by_document[shared >> Facts.node_bits],
                .post_of_document = if (inserting) post.by_document[shared >> Facts.node_bits] else {},
                .generic = !most.none() or !post_most.none(),
                .names = @as(u32, @bitCast(lists.steps(shared | (own & ~Facts.named)))) != @as(u32, @bitCast(most)),
                .all = if (parent_steps) |steps| childStep(steps) else false,
            };
        }

        inline fn childStep(steps: *const Steps) bool {
            return if (inserting) steps.child_insertion != null else steps.child_removing != null;
        }

        /// Whether a step is for `node`, whose attributes are `attributes`: false only when none is.
        pub inline fn hasStepFor(self: *Self, node: *const NodeBase, attributes: element_data.Attributes) bool {
            if (self.all) return true;
            const instance = node.registeredInstance() orelse return true;
            var due = false;
            if (ofInstance(instance)) |steps| {
                // A descendant's removal is no child step's (`runRemoving`).
                if (inserting) {
                    if (steps.child_insertion != null) self.all = true;
                    due = steps.insertsFor(node);
                } else {
                    due = steps.removing != null;
                }
            }
            if (self.generic) due = due or self.genericFor(node, attributes);
            return due;
        }

        inline fn genericFor(self: *const Self, node: *const NodeBase, attributes: element_data.Attributes) bool {
            var facts = self.shared;
            if (node.node_type == ELEMENT_NODE) facts |= Facts.element;
            if (node.node_type == DOCUMENT_NODE) facts |= Facts.document;
            if (node_rare_data.has(node.rare, .nonce)) facts |= Facts.nonce;
            if (attributes != .none) {
                facts |= Facts.attributes;
                if (self.names and attributes.mayHaveNamed(node, &self.lists.asks.names)) facts |= Facts.named;
            }
            const of_document = if (self.shared & Facts.of_elements == 0) self.of_document else self.lists.by_document[Facts.ownOf(node, facts) >> Facts.node_bits];
            if (!self.lists.by_node[facts & Facts.node_mask].both(of_document).none()) return true;
            if (!inserting) return false;
            // No post-connection step names an attribute today; one that did would take every
            // element that has any.
            if (attributes != .none) facts |= Facts.named;
            return !self.post.by_node[facts & Facts.node_mask].both(self.post_of_document).none();
        }
    };
}

/// What the steps a change would run come to: for a direct writer, which asks before it changes
/// anything (dom.mutation insertDirectly, removeDirectly).
pub const Telling = enum {
    /// There is none.
    none,
    /// Only ones that tell nobody (`Generic.tells_nobody`, a title's `children_changed_reads_text`): the
    /// direct writer runs them, with the function "insert" or "remove" runs them with.
    quiet,
    /// A node's kind's, or a generic one that may tell somebody.
    telling,
};

/// The insertion and post-connection steps for `node`, a root with `attributes`, were it `parent`'s
/// child now; for a shadow root of a tree that comes, with no parent.
pub inline fn insertionTelling(node: *const NodeBase, parent: ?*const NodeBase, connected: bool, attributes: element_data.Attributes, seen: NodeBase.DocumentBits) Telling {
    return tellingAlone(.insertion, node, connected, false, parent, attributes, seen);
}

/// The removing steps for `node`, `parent`'s child with `attributes`, were it removed now.
pub inline fn removalTelling(node: *const NodeBase, parent: *const NodeBase, connected: bool, attributes: element_data.Attributes, seen: NodeBase.DocumentBits) Telling {
    return tellingAlone(.removing, node, connected, true, parent, attributes, seen);
}

/// `removalTelling` for a node with others under it. `designated`: whether one of them all was ever named by a pointer state,
/// the focused area or a pointer capture, which the steps for those look for in the whole of what goes (`Facts.ownOf`).
pub inline fn subtreeRemovalTelling(node: *const NodeBase, parent: *const NodeBase, connected: bool, attributes: element_data.Attributes, seen: NodeBase.DocumentBits, designated: bool) Telling {
    var known = seen;
    if (!designated) {
        known.designations_seen = false;
        known.scrolled_seen = false;
    }
    return tellingAlone(.removing, node, connected, true, parent, attributes, known);
}

/// The removing steps for `node`, with `attributes`, were an ancestor of it removed now.
pub inline fn descendantRemovalTelling(node: *const NodeBase, connected: bool, attributes: element_data.Attributes, seen: NodeBase.DocumentBits) Telling {
    return tellingAlone(.removing, node, connected, false, null, attributes, seen);
}

/// Whether a generic removing step is for a node that goes from a tree in no document. Crane has none: each is for a connected
/// element.
pub inline fn removesDetached() bool {
    return !generic_removing.read().detached.none();
}

/// Whether `node`'s kind has a removing step: every one there is for a node that goes from a tree in no document, where
/// `removesDetached` is false. A Debug build asks the lists too.
pub inline fn removesKind(node: *const NodeBase) bool {
    if (of(node)) |steps| if (steps.removing != null) return true;
    if (auditingNow()) invariant.assert(tellingAlone(.removing, node, false, true, null, element_data.Attributes.of(node), null) == .none, @src());
    return false;
}

/// Whether one run of `parent`'s children changed steps, where they all tell nobody (`Telling.quiet`), is as good as one for
/// each of several changes with nothing between them that reads what the steps keep. A generic step that tells nobody notes
/// that something of the document is to be found again. A title's own step tells a DevTools client of each text it has had.
pub inline fn oneChildrenRunDoes(parent: *const NodeBase) bool {
    const steps = of(parent) orelse return true;
    return steps.children_changed == null;
}

/// The children changed steps for `parent`, whose document's bits are `seen`, where a child comes or goes.
pub inline fn childrenChangedTelling(parent: *const NodeBase, seen: NodeBase.DocumentBits) Telling {
    return changedTelling(parent, seen, .children);
}

/// `childrenChangedTelling` where a child has new data (`ChildrenChange.replaced_data`).
pub inline fn dataChangedTelling(parent: *const NodeBase, seen: NodeBase.DocumentBits) Telling {
    return changedTelling(parent, seen, .data);
}

inline fn changedTelling(parent: *const NodeBase, seen: NodeBase.DocumentBits, comptime what: enum { children, data }) Telling {
    const instance = parent.registeredInstance() orelse return .telling;
    var own: Telling = .none;
    if (ofInstance(instance)) |steps| if (steps.children_changed != null) {
        if (!steps.children_changed_reads_text) return .telling;
        own = .quiet;
    };
    const lists = generic_children_changed.read();
    const due = lists.steps(Facts.ofSeen(parent, connectedNode(parent), false, &lists.asks, seen));
    const generic = (if (what == .data) due.both(lists.for_data) else due).tells(lists.telling);
    return if (generic == .none) own else generic;
}

/// `Due.hasStepFor` for one node that is asked for alone: what the nodes of a subtree share is not
/// worked out, only this node's own facts and the steps they pass. A Debug build asks `Due` too.
inline fn hasStepAlone(
    comptime which: SubtreeStep,
    node: *const NodeBase,
    connected: bool,
    root: bool,
    parent: ?*const NodeBase,
    attributes: element_data.Attributes,
    seen: Seen,
) bool {
    return tellingAlone(which, node, connected, root, parent, attributes, seen) != .none;
}

/// What the steps `hasStepAlone` finds come to.
inline fn tellingAlone(
    comptime which: SubtreeStep,
    node: *const NodeBase,
    connected: bool,
    root: bool,
    parent: ?*const NodeBase,
    attributes: element_data.Attributes,
    seen: Seen,
) Telling {
    const answer = stepsAlone(which, node, connected, root, parent, attributes, seen);
    if (auditingNow()) {
        var due: Due(which) = .init(node, connected, root, parent, seen);
        invariant.assert((answer != .none) == due.hasStepFor(node, attributes), @src());
    }
    return answer;
}

inline fn stepsAlone(
    comptime which: SubtreeStep,
    node: *const NodeBase,
    connected: bool,
    root: bool,
    parent: ?*const NodeBase,
    attributes: element_data.Attributes,
    seen: Seen,
) Telling {
    const inserting = which == .insertion;
    if (parent) |p| if (of(p)) |steps| if (Due(which).childStep(steps)) return .telling;
    const instance = node.registeredInstance() orelse return .telling;
    if (ofInstance(instance)) |steps| {
        if (if (inserting) steps.insertsFor(node) else steps.removing != null) return .telling;
    }
    const lists = if (inserting) generic_insertion.read() else generic_removing.read();
    var facts: Facts.Set = Facts.ownOf(node, ofDocumentSeen(node, seen));
    if (connected) facts |= Facts.connected;
    if (root) facts |= Facts.subtree_root;
    if (node.node_type == ELEMENT_NODE) facts |= Facts.element;
    if (node.node_type == DOCUMENT_NODE) facts |= Facts.document;
    if (node_rare_data.has(node.rare, .nonce)) facts |= Facts.nonce;
    if (attributes != .none) {
        facts |= Facts.attributes;
        const asks = &lists.asks;
        if (facts & (asks.names_with | Facts.named) == asks.names_with and attributes.mayHaveNamed(node, &asks.names)) facts |= Facts.named;
    }
    const answer = lists.tellingFor(node, facts, attributes);
    if (!inserting or answer == .telling) return answer;
    // No post-connection step names an attribute today; one that did would take every element
    // that has any (`Due.genericFor`).
    if (attributes != .none) facts |= Facts.named;
    return if (generic_post_connection.read().steps(facts).none()) answer else .telling;
}

// ============================================================================
// The dispatch
// ============================================================================

/// Run the steps of `list` the tables named (`steps`, for `facts`), in registration order: no test
/// per step. Whether any acted. A Debug build audits the others (`auditedPhase`; `what` is the
/// list's name there).
inline fn runPhase(list: anytype, steps: Mask, facts: Facts.Set, args: anytype, comptime what: []const u8) bool {
    return runPhaseAmong(list, steps, std.math.maxInt(Mask), facts, args, what);
}

/// `runPhase` where what happened is for the steps of `among` alone (`Lists.for_data`): any other is skipped, whatever its
/// filter says, and has nothing to do, as the audit finds of every step that is skipped.
inline fn runPhaseAmong(list: anytype, steps: Mask, among: Mask, facts: Facts.Set, args: anytype, comptime what: []const u8) bool {
    if (auditingNow()) return auditedPhase(list, steps, among, facts, args, what);
    var acted = false;
    var bits = steps & among;
    while (bits != 0) : (bits &= bits - 1) {
        if (@call(.auto, list.entries[@ctz(bits)].run, args)) acted = true;
    }
    return acted;
}

/// `runPhase` for steps that can fail (cloning).
inline fn runPhaseTry(list: anytype, steps: Mask, facts: Facts.Set, args: anytype, comptime what: []const u8) !void {
    if (auditingNow()) return auditedPhaseTry(list, steps, facts, args, what);
    var bits = steps;
    while (bits != 0) : (bits &= bits - 1) {
        _ = try @call(.auto, list.entries[@ctz(bits)].run, args);
    }
}

/// DOM insertion steps for `node` (insert step 7.7.3): the generic steps before the kind's, the
/// node's kind's, its parent's kind's steps for a child, the generic steps after.
///
/// A step can give the element its first attribute, and a step after it may be one for elements
/// with an attribute (`Filter.attributes`): once a step has acted on an element that had none, its
/// attributes are asked for again (`askAgain`). Nothing is asked again where no step acted.
///
/// Returns whether insert steps 10-12 have something to look for because of `node`: it has
/// post-connection steps now (its kind declares some, or a generic one's filter takes the facts
/// just read), or a step acted, which may have changed what it or any node of the tree has. An
/// insertion whose nodes all answer false has no static node list to make (lane ins653 D18), as
/// Blink keeps the nodes whose InsertedInto returned kInsertionShouldCallDidNotifySubtreeInsertions.
pub fn runInsertion(node: *NodeBase) bool {
    return runInsertionFor(node, element_data.Attributes.of(node), null);
}

/// `runInsertion` for `node`, whose attributes the caller has read (`attributes`), and its
/// document's bits (`seen`).
pub inline fn runInsertionFor(node: *NodeBase, attributes: element_data.Attributes, seen: Seen) bool {
    // Nearly every node: no step is for it.
    if (hasStepAlone(.insertion, node, node.is_connected, false, node.parent_node, attributes, seen)) return runInsertionSteps(node);
    if (auditingNow()) invariant.assert(!runInsertionSteps(node), @src());
    return false;
}

fn runInsertionSteps(node: *NodeBase) bool {
    const lists = generic_insertion.read();
    var facts = Facts.of(node, node.is_connected, false, &lists.asks);
    var acted = runInsertionPhase(lists, .before_kind, node, &facts);
    const own = of(node);
    var due = false;
    if (own) |steps| {
        due = steps.post_connection != null;
        if (steps.insertion) |run| {
            const did = insertionStep(node, facts, &lists.asks, run, .{node});
            askAgain(node, &facts, &lists.asks, did);
            acted = acted or did;
        }
    }
    const parent = node.parent_node;
    const parent_steps = if (parent) |p| of(p) else null;
    if (parent_steps) |steps| if (steps.child_insertion) |run| {
        const did = insertionStep(node, facts, &lists.asks, run, .{ node, parent.? });
        askAgain(node, &facts, &lists.asks, did);
        acted = acted or did;
    };
    if (runInsertionPhase(lists, .after_kind, node, &facts)) acted = true;
    if (auditingNow()) auditInsertion(node);
    return acted or due or genericPostConnection(node, facts);
}

/// Whether a generic post-connection step takes `node`, whose `facts` its insertion read: enough
/// where the post-connection steps ask for no fact that costs a load, and read again otherwise.
inline fn genericPostConnection(node: *const NodeBase, facts: Facts.Set) bool {
    const lists = generic_post_connection.read();
    if (lists.asks.none()) return !lists.steps(facts).none();
    return !lists.steps(Facts.of(node, node.is_connected, false, &lists.asks)).none();
}

/// `runPhase` for the insertion steps, whose facts a step can change (`askAgain`): the steps after
/// it that the new facts let through run too, in registration order. Whether any acted.
inline fn runInsertionPhase(lists: *const Lists(Insertion), comptime phase: Phase, node: *NodeBase, facts: *Facts.Set) bool {
    if (auditingNow()) return auditedInsertionPhase(lists, phase, node, facts);
    var acted = false;
    const list = if (phase == .before_kind) &lists.before else &lists.after;
    var bits = phaseOf(lists.steps(facts.*), phase);
    while (bits != 0) {
        const i = @ctz(bits);
        bits &= bits - 1;
        const before = facts.*;
        const did = insertionStep(node, facts.*, &lists.asks, list.entries[i].run, .{node});
        askAgain(node, facts, &lists.asks, did);
        acted = acted or did;
        if (facts.* != before) bits |= phaseOf(lists.steps(facts.*), phase) & (@as(Mask, max_mask - 1) << @intCast(i));
    }
    return acted;
}

inline fn phaseOf(passed: Passed, comptime phase: Phase) Mask {
    return if (phase == .before_kind) passed.before else passed.after;
}

/// Every step of a phase list.
const max_mask: Mask = std.math.maxInt(Mask);

/// Ask again for the attributes a step may have given an element, once one `acted` on it.
inline fn askAgain(node: *const NodeBase, facts: *Facts.Set, asks: *const Facts.Asks, acted: bool) void {
    if (acted) facts.* |= Facts.ofAttributes(node, facts.*, asks);
}

/// Run one insertion step and return whether it acted. A step that gives an element an attribute
/// that `facts` says it has not - its first, or its first of the names the steps' filters name -
/// must say it acted, or the steps after it would not be asked for it: a Debug build fails the
/// ones that do not ([ruling ins653-21]).
inline fn insertionStep(node: *NodeBase, facts: Facts.Set, asks: *const Facts.Asks, run: anytype, args: anytype) bool {
    const acted = @call(.auto, run, args);
    if (auditingNow() and !acted and Facts.ofAttributes(node, facts, asks) != 0)
        invariant.fail(@src(), "an insertion step gave an element an attribute the steps after it are for and returned that it did not act: they never run");
    return acted;
}

/// DOM removing steps for `node`, removed from `old_parent` (the subtree root's parent, for every
/// descendant too; remove steps 13-14). Whether any acted: one that did may have changed the
/// tree, so a list of the subtree's descendants taken before is taken again.
pub fn runRemoving(node: *NodeBase, old_parent: ?*NodeBase) bool {
    return runRemovingFor(node, old_parent, element_data.Attributes.of(node), null);
}

/// `runRemoving` for `node`, whose attributes the caller has read (`attributes`), and its
/// document's bits (`seen`).
pub inline fn runRemovingFor(node: *NodeBase, old_parent: ?*NodeBase, attributes: element_data.Attributes, seen: Seen) bool {
    // Nearly every node: no step is for it.
    const root = node.parent_node == null;
    if (hasStepAlone(.removing, node, if (old_parent) |p| connectedNode(p) else false, root, if (root) old_parent else null, attributes, seen)) return runRemovingSteps(node, old_parent);
    if (auditingNow()) invariant.assert(!runRemovingSteps(node, old_parent), @src());
    return false;
}

fn runRemovingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    const root = node.parent_node == null;
    const lists = generic_removing.read();
    const facts = Facts.of(node, if (old_parent) |p| connectedNode(p) else false, root, &lists.asks);
    const generic = lists.steps(facts);
    var acted = runPhase(&lists.before, generic.before, facts, .{ node, old_parent }, "generic removing");
    if (of(node)) |steps| if (steps.removing) |run| {
        if (run(node, old_parent)) acted = true;
    };
    // A child step's removal is the subtree root's alone: a descendant kept its parent.
    const parent_steps = if (root) (if (old_parent) |p| of(p) else null) else null;
    if (parent_steps) |steps| if (steps.child_removing) |run| {
        if (run(node, old_parent.?)) acted = true;
    };
    if (runPhase(&lists.after, generic.after, facts, .{ node, old_parent }, "generic removing")) acted = true;
    if (auditingNow()) auditRemoving(node, old_parent, root);
    return acted;
}

/// DOM children changed steps for `parent`. Whether any acted.
pub fn runChildrenChanged(parent: *NodeBase, change: ChildrenChange) bool {
    return runChildrenChangedIn(parent, change, null);
}

/// `runChildrenChanged` for a parent whose document's bits are `seen`.
pub inline fn runChildrenChangedIn(parent: *NodeBase, change: ChildrenChange, seen: Seen) bool {
    const lists = generic_children_changed.read();
    const for_change: Passed = if (change == .replaced_data) lists.for_data else .all;
    var facts = Facts.ofSeen(parent, connectedNode(parent), false, &lists.asks, seen);
    var acted = runPhaseAmong(&lists.before, lists.steps(facts).before, for_change.before, facts, .{ parent, change }, "generic children changed");
    if (of(parent)) |steps| if (steps.children_changed) |run| if (run(parent, change)) {
        acted = true;
        // The kind's step may have given the document what a step after it is for: a script element's runs the page's
        // script, a style element's brings its first resource.
        facts = Facts.of(parent, connectedNode(parent), false, &lists.asks);
    };
    if (runPhaseAmong(&lists.after, lists.steps(facts).after, for_change.after, facts, .{ parent, change }, "generic children changed")) acted = true;
    if (auditingNow()) auditChildrenChanged(parent, change);
    return acted;
}

/// Whether `node` has post-connection steps to run: its kind declares some, or the table names a
/// generic step for its facts. Insert steps 10-12 snapshot only such nodes - and in a Debug build
/// every node, whose skipped steps runPostConnection audits.
pub fn hasPostConnection(node: *const NodeBase) bool {
    if (of(node)) |steps| if (steps.post_connection != null) return true;
    const lists = generic_post_connection.read();
    const facts = Facts.of(node, connectedNode(node), false, &lists.asks);
    return !lists.steps(facts).none();
}

/// DOM post-connection steps for `node`.
pub fn runPostConnection(node: *NodeBase) void {
    const lists = generic_post_connection.read();
    const facts = Facts.of(node, connectedNode(node), false, &lists.asks);
    const generic = lists.steps(facts);
    _ = runPhase(&lists.before, generic.before, facts, .{node}, "generic post-connection");
    if (of(node)) |steps| if (steps.post_connection) |run| {
        _ = run(node);
    };
    _ = runPhase(&lists.after, generic.after, facts, .{node}, "generic post-connection");
    if (auditingNow()) auditPostConnection(node);
}

/// DOM moving steps for `node`; `old_parent` is non-null for the subtree root alone.
pub fn runMoving(node: *NodeBase, old_parent: ?*NodeBase) void {
    const root = old_parent != null;
    const lists = generic_moving.read();
    const facts = Facts.of(node, node.is_connected, root, &lists.asks);
    const generic = lists.steps(facts);
    _ = runPhase(&lists.before, generic.before, facts, .{ node, old_parent }, "generic moving");
    if (of(node)) |steps| if (steps.moving) |run| {
        _ = run(node, old_parent);
    };
    // A child's steps, for its new parent's kind and, when it moved out of another, its old one's.
    const new_steps = if (node.parent_node) |p| of(p) else null;
    const new_run = if (new_steps) |steps| steps.child_moving else null;
    if (new_run) |run| _ = run(node, old_parent);
    const old_steps = if (old_parent) |p| of(p) else null;
    if (old_steps) |steps| if (steps.child_moving) |run| {
        if (new_run == null or new_run.? != run) _ = run(node, old_parent);
    };
    _ = runPhase(&lists.after, generic.after, facts, .{ node, old_parent }, "generic moving");
    if (auditingNow()) auditMoving(node, old_parent);
}

/// DOM cloning steps for `node` and its `copy` ("clone a node" step 3), both live nodes: the clone
/// algorithm reached `node` through its tree and has just made `copy`. The two have a nonce field if
/// EITHER has: a step that copies a field kept there copies from the one and clears the other.
pub fn runCloning(node: *runtime.Instance, copy: *runtime.Instance, subtree: bool) !void {
    const base = node_base.ofLiveNode(node) orelse return;
    const copy_base = node_base.ofLiveNode(copy) orelse return;
    const lists = generic_cloning.read();
    var facts = Facts.of(base, connectedNode(base), false, &lists.asks);
    if (node_rare_data.has(copy_base.rare, .nonce)) facts |= Facts.nonce;
    const generic = lists.steps(facts);
    try runPhaseTry(&lists.before, generic.before, facts, .{ node, copy, subtree }, "generic cloning");
    if (ofInstance(node)) |steps| if (steps.cloning) |run| {
        _ = try run(node, copy, subtree);
    };
    try runPhaseTry(&lists.after, generic.after, facts, .{ node, copy, subtree }, "generic cloning");
    if (auditingNow()) try auditCloning(node, copy, subtree, base);
}

/// What `node` has beside its children for a clone with its subtree to copy into `copy`'s, its copy; null for nearly every node.
pub fn contentsToClone(node: *NodeBase, copy: *NodeBase) !?Contents {
    const steps = of(node) orelse return null;
    const run = steps.cloning_contents orelse return null;
    return try run(node, copy);
}

/// Whether a generic children changed step may be for some element or fragment that no document
/// holds, in the document `node` is in: what a clone asks once, to run step 9 of its copies'
/// insertions for the kinds that declare such steps alone (dom.mutation DetachedCopies).
pub fn childrenChangedMayActDetached(node: *const NodeBase) bool {
    const most = ofDocument(node) | Facts.element | Facts.nonce | Facts.attributes | Facts.named;
    return !generic_children_changed.read().steps(most).none();
}

/// Whether a generic cloning step may be for some element or Text with no rare data in the document
/// `node` is, or is in: what a clone asks once, to run step 3 for its other sources alone
/// (dom.node_copy).
pub fn cloningMayActOnPlain(node: *const NodeBase) bool {
    const most = ofDocument(node) | Facts.element | Facts.connected | Facts.attributes | Facts.named;
    return !generic_cloning.read().steps(most).none();
}

// ============================================================================
// The Debug audit ([ruling ins653-2]): every step the dispatch skipped is called, and none may act.
// A generic step is called in its turn (`auditedPhase`), a kind's after the whole dispatch
// ============================================================================

/// Whether this build audits the dispatch: Debug, the unit tests and the bug-finding runner.
pub const audits = builtin.mode == .debug;

/// What a Debug build does, and only a test turns off.
const Debugging = struct {
    /// Audit the dispatch. Off in a test that counts how often a step of its own is called, which the
    /// audit's own calls of the steps it skipped would count too.
    audit: bool = true,
    /// Let the binding's direct writers write (dom.mutation insertDirectly; the engine's adapter
    /// asks). Off where a test compares what the generic members do.
    direct: bool = true,
};

/// Process-wide, written once at start-up (hook.zig).
var auditing: hook.Hook(Debugging) = .init(.{});

pub fn overrideAuditForTest(on: bool) @TypeOf(auditing).Override {
    return auditing.overrideForTest(.{ .audit = on, .direct = auditing.get().direct });
}

/// Give every write to the generic member, or let them be direct again.
pub fn overrideDirectForTest(on: bool) @TypeOf(auditing).Override {
    return auditing.overrideForTest(.{ .audit = auditing.get().audit, .direct = on });
}

/// Whether this build checks, now, what a dispatch skipped: Debug, unless a test turned it off.
pub fn auditingNow() callconv(hot) bool {
    return audits and auditing.get().audit;
}

/// Whether the binding may use a member's direct writer now: always, but where a test turned it off.
pub fn directWritesNow() callconv(hot) bool {
    return !audits or auditing.get().direct;
}

/// One of the steps that interfaces declare in their OWN impl level, as the field `field` of
/// `Steps`: the function, the kinds whose level declares it (one step function can serve two, as the
/// SMIL steps serve the svg element and the animation elements), and the first of those interfaces.
fn DeclaredStep(comptime field: Field) type {
    return struct {
        run: Run,
        kinds: []const Kind,
        name: []const u8,

        const Run = @typeInfo(@FieldType(Steps, @tagName(field))).optional.child;

        /// Whether the dispatch runs this step for `subject` (`registeredOf`): one of its kinds is
        /// `subject`'s.
        fn isFor(step: *const @This(), subject: ?*const runtime.Instance) bool {
            const instance = subject orelse return false;
            for (step.kinds) |kind| if (kind.matches(instance)) return true;
            return false;
        }
    };
}

const Field = std.meta.FieldEnum(Steps);

/// Every step that an interface's OWN impl level declares, each once, for the audit. By step and
/// not by interface: the audit asks of every node that comes and goes, for each of the sixty-odd
/// steps, whether it was the node's to run, and to look for its function through all levels each
/// time was most of what the tests of tests/dom took (GitHub #1943).
const Declared = struct {
    insertion: []const DeclaredStep(.insertion) = &.{},
    removing: []const DeclaredStep(.removing) = &.{},
    children_changed: []const DeclaredStep(.children_changed) = &.{},
    post_connection: []const DeclaredStep(.post_connection) = &.{},
    moving: []const DeclaredStep(.moving) = &.{},
    cloning: []const DeclaredStep(.cloning) = &.{},
    child_insertion: []const DeclaredStep(.child_insertion) = &.{},
    child_removing: []const DeclaredStep(.child_removing) = &.{},
    child_moving: []const DeclaredStep(.child_moving) = &.{},
};

/// Process-wide, written once at start-up (hook.zig): the declared steps, for the audit
/// (`installDeclared`). Installed by the interfaces' process start (Document's installHooks), never
/// computed here: listing them names every interface's steps, and so links every impl into whatever
/// links this file (src/dom's own tests link no engine).
var declared: hook.Hook(Declared) = .init(.{});

/// Install the audit's list of declared steps from the generated interfaces module (a Debug
/// build's; a release build lists none).
pub fn installDeclared(comptime Interfaces: type) void {
    if (!audits) return;
    declared.install(comptime declaredStepsOf(Interfaces));
}

/// Audit the steps that the interfaces of `Interfaces` declare, and no others, until it is restored: a
/// test's own, of which no node is one, stand for steps that the dispatch skipped.
pub fn overrideDeclaredForTest(comptime Interfaces: type) @TypeOf(declared).Override {
    return declared.overrideForTest(comptime declaredStepsOf(Interfaces));
}

/// The steps that the interfaces of `Interfaces` declare in their OWN impl levels: found through each
/// generated State's `internal_state` (runtime.FlattenedState), as runtime finds them, so nothing
/// names an impl.
fn declaredStepsOf(comptime Interfaces: type) Declared {
    const interfaces = Interfaces;
    comptime {
        @setEvalBranchQuota(4_000_000);
        var levels: []const Level = &.{};
        for (@typeInfo(interfaces).@"struct".decl_names) |decl_name| {
            const member = @field(interfaces, decl_name);
            if (@TypeOf(member) != type) continue;
            // hasdecl: a member of the generated interfaces module - an interface declares State and vtable, process_hooks and the other helpers do not
            if (@typeInfo(member) != .@"struct" or !@hasDecl(member, "State") or !@hasDecl(member, "vtable")) continue;
            const State = member.State;
            const Internal = ownInternal(State) orelse continue;
            // hasdecl: a level's impl InternalState (src/webidl/impls/*.zig) - the node types with DOM steps declare node_steps
            if (!@hasDecl(Internal, "node_steps")) continue;
            levels = levels ++ &[_]Level{.{ .kind = Kind.of(State), .steps = &Internal.node_steps, .name = decl_name }};
        }
        var out: Declared = .{};
        for (@typeInfo(Declared).@"struct".field_names) |field| @field(out, field) = stepsOf(@field(Field, field), levels);
        return out;
    }
}

/// One level's declared steps and the interface that declares them.
const Level = struct { kind: Kind, steps: *const Steps, name: []const u8 };

/// The steps that `levels` declare in the field `field`, each once, with all kinds that declare it.
fn stepsOf(comptime field: Field, comptime levels: []const Level) []const DeclaredStep(field) {
    comptime {
        var out: [levels.len]DeclaredStep(field) = undefined;
        var len: usize = 0;
        next: for (levels) |level| {
            const run = @field(level.steps.*, @tagName(field)) orelse continue;
            for (out[0..len]) |*step| if (step.run == run) {
                step.kinds = step.kinds ++ &[_]Kind{level.kind};
                continue :next;
            };
            out[len] = .{ .run = run, .kinds = &.{level.kind}, .name = level.name };
            len += 1;
        }
        const final = out[0..len].*;
        return &final;
    }
}

fn ownInternal(comptime State: type) ?type {
    comptime {
        // hasdecl: an interface's generated State (runtime.FlattenedState declares internal_state; a hand-written State does not)
        if (@typeInfo(State) != .@"struct" or !@hasDecl(State, "internal_state")) return null;
        const T = State.internal_state orelse return null;
        if (@typeInfo(T) != .@"struct") return null;
        return T;
    }
}

/// What the kinds of `node` are asked of (`DeclaredStep.isFor`): none for no node, and for one that
/// no interface holds.
fn registeredOf(node: ?*const NodeBase) ?*const runtime.Instance {
    return (node orelse return null).registeredInstance();
}

fn skippedActed(comptime what: []const u8, name: []const u8) noreturn {
    std.log.scoped(.node_steps).err("audit: a skipped {s} step ({s}) acted", .{ what, name });
    invariant.fail(@src(), "a DOM step the dispatch by kind or a generic step's filter skipped would have acted");
}

/// The steps of `list`, one phase of a kind's, that `facts` pass, by asking each filter, are the ones the
/// tables named (`named`). A table that missed a step would skip it; one that named another would run it.
fn auditTable(list: anytype, named: Mask, facts: Facts.Set) void {
    var expected: Mask = 0;
    for (list.slice(), 0..) |*entry, i| {
        if (entry.passes(facts)) expected |= @as(Mask, 1) << @intCast(i);
    }
    if (expected != named) invariant.fail(@src(), "a generic step's tables miss or add a step its filter decides");
}

inline fn has(steps: Mask, index: usize) bool {
    return steps & (@as(Mask, 1) << @intCast(index)) != 0;
}

/// `runPhase` with its audit: each step the tables left out is called too, and does nothing. It is
/// called IN ITS TURN, among the ones that run: what a step is skipped for is true when its turn
/// comes, and a step after it may change that. A style element's own children changed step gives its
/// document the first style resource, and the step for the documents that have one is before it, when
/// it had nothing to do; called after the whole dispatch, it acted.
fn auditedPhase(list: anytype, steps: Mask, among: Mask, facts: Facts.Set, args: anytype, comptime what: []const u8) bool {
    auditTable(list, steps, facts);
    var acted = false;
    for (list.slice(), 0..) |*entry, i| {
        if (!@call(.auto, entry.run, args)) continue;
        if (!has(steps & among, i)) skippedActed(what, "a generic step");
        acted = true;
    }
    return acted;
}

/// `auditedPhase` for steps that can fail (cloning).
fn auditedPhaseTry(list: anytype, steps: Mask, facts: Facts.Set, args: anytype, comptime what: []const u8) !void {
    auditTable(list, steps, facts);
    for (list.slice(), 0..) |*entry, i| {
        if (try @call(.auto, entry.run, args) and !has(steps, i)) skippedActed(what, "a generic step");
    }
}

/// `auditedPhase` for the insertion steps, whose facts a step can change (`runInsertionPhase`).
fn auditedInsertionPhase(lists: *const Lists(Insertion), comptime phase: Phase, node: *NodeBase, facts: *Facts.Set) bool {
    const list = if (phase == .before_kind) &lists.before else &lists.after;
    var steps = phaseOf(lists.steps(facts.*), phase);
    auditTable(list, steps, facts.*);
    var acted = false;
    for (list.slice(), 0..) |*entry, i| {
        if (!has(steps, i)) {
            if (entry.run(node)) skippedActed("generic insertion", "a generic step");
            continue;
        }
        const before = facts.*;
        const did = insertionStep(node, facts.*, &lists.asks, entry.run, .{node});
        askAgain(node, facts, &lists.asks, did);
        acted = acted or did;
        if (facts.* == before) continue;
        steps = phaseOf(lists.steps(facts.*), phase);
        auditTable(list, steps, facts.*);
    }
    return acted;
}

fn auditInsertion(node: *NodeBase) void {
    const steps = declared.get();
    const own = registeredOf(node);
    for (steps.insertion) |*step| if (!step.isFor(own) and step.run(node)) skippedActed("insertion", step.name);
    const p = node.parent_node orelse return;
    const parent = registeredOf(p);
    for (steps.child_insertion) |*step| if (!step.isFor(parent) and step.run(node, p)) skippedActed("child insertion", step.name);
}

fn auditRemoving(node: *NodeBase, old_parent: ?*NodeBase, root: bool) void {
    const steps = declared.get();
    const own = registeredOf(node);
    for (steps.removing) |*step| if (!step.isFor(own) and step.run(node, old_parent)) skippedActed("removing", step.name);
    const p = old_parent orelse return;
    const parent = if (root) registeredOf(p) else null;
    for (steps.child_removing) |*step| if (!step.isFor(parent) and step.run(node, p)) skippedActed("child removing", step.name);
}

fn auditChildrenChanged(parent: *NodeBase, change: ChildrenChange) void {
    const steps = declared.get();
    const own = registeredOf(parent);
    for (steps.children_changed) |*step| if (!step.isFor(own) and step.run(parent, change)) skippedActed("children changed", step.name);
}

fn auditPostConnection(node: *NodeBase) void {
    const steps = declared.get();
    const own = registeredOf(node);
    for (steps.post_connection) |*step| if (!step.isFor(own) and step.run(node)) skippedActed("post-connection", step.name);
}

fn auditMoving(node: *NodeBase, old_parent: ?*NodeBase) void {
    const steps = declared.get();
    const own = registeredOf(node);
    for (steps.moving) |*step| if (!step.isFor(own) and step.run(node, old_parent)) skippedActed("moving", step.name);
    const parent = registeredOf(node.parent_node);
    const before = registeredOf(old_parent);
    for (steps.child_moving) |*step| {
        if (!step.isFor(parent) and !step.isFor(before) and step.run(node, old_parent)) skippedActed("child moving", step.name);
    }
}

fn auditCloning(node: *runtime.Instance, copy: *runtime.Instance, subtree: bool, base: *NodeBase) !void {
    const steps = declared.get();
    const own = registeredOf(base);
    for (steps.cloning) |*step| if (!step.isFor(own) and try step.run(node, copy, subtree)) skippedActed("cloning", step.name);
}

test "a Kind matches the interface it was made from and its derived ones" {
    // Pinned with real interfaces in tests/dom/ins653_node_steps_test.zig.
    _ = Kind;
}
