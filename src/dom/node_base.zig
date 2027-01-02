//! NodeBase - a node's own data: the tree links, the node document, the type
//! and flags, the counts, the wrapper slot.
//!
//! One layout for every node type, kept BY VALUE in the node's State block
//! (Node's embedded state, at `offset_in_state` of the block): the block is
//! the node, as a Blink or WebKit Node is one object. A NodeBase exists
//! nowhere else - no test and no helper type builds one by value (lane wb1
//! retired the ElementWithBase / TextWithBase / AttrWithBase types and the
//! owner-less NodeBases: node-memory plan v2, X3), so a NodeBase is never
//! cast to or recovered from a surrounding struct. A node's type-specific
//! data is its interface's State, reached through its Instance
//! (`instance()`), never through the NodeBase's address.
//!
//! Spec: https://dom.spec.whatwg.org/#interface-node

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const builtin = @import("builtin");
const infra = @import("infra");
const runtime = @import("runtime");
const engine = @import("engine");
const Allocator = std.mem.Allocator;
const interfaces = @import("interfaces");
const custom_elements = @import("custom_elements.zig");
const rare_data = @import("node_rare_data.zig");
const child_index = @import("child_index.zig");
const work_counts = @import("work_counts.zig");
const event_listener_list = @import("event_listener_list.zig");

pub const RegisteredObserverType = @import("registered_observer.zig").RegisteredObserver;

/// A node's own data: the tree links, the node document, the type and flags,
/// the counts, the wrapper slot. Every node type's State keeps one by value
/// (Node's embedded state), at `offset_in_state` of its block.
///
/// An `extern struct` (lane nm1's layout batch; tmp/redesign/
/// node-memory-plan-v2.md X4, I1, I3): its field order is this declaration's,
/// whatever Zig's auto layout would choose - code computes into the block
/// (`ofState`, the planned 32-bit links and folded Instance), and an auto
/// struct's order is a sort by alignment that Zig does not promise (the deep
/// review's Z2). Every offset is pinned in tests/dom/
/// nm1_node_layout_pins_test.zig; a new field is added THERE first.
///
/// The order is by use, in 32-byte windows, each half a cache line (the
/// research review's R5: on x86-64 a cold scattered walk ran 1.1-1.8x faster
/// with its fields in one window than spread over 40 bytes; Chilimbi,
/// Davidson and Larus, PLDI 1999; Blink reordered Node's fields for the same
/// reason after pointer compression, Chrome 108):
///
///     +0  the WALK: parent, first child, next sibling, then 8 bytes of
///         type and flags - what `querySelector`, a collection, a tree
///         walker and a mutation's ancestor checks read on every node
///     +32 what a link, an adoption and a wrap read: the previous link, the
///         node document, the rare data, the wrapper slot
///     +64 the owner and the two counts
///
/// The type and flags stay bytes of their own, at pinned offsets: one packed
/// 32-bit word (the plan's N7) saves nothing until the links are 32-bit, and
/// `traces_held` must not share a word the node's thread rewrites while a
/// collector reads it (the deep review's Z7). The eight bytes are full: the
/// node type, the State chain's live bits (lane nm3), and six of flags.
pub const NodeBase = extern struct {
    // ========================================================================
    // +0: the walk's window
    // ========================================================================

    // Parent pointer. Written only through `setParent`.
    parent_node: ?*NodeBase = null,

    // The tree links. The first child and `next_sibling` are what they say;
    // there is no `last_child` (lane perf2 batch 6): a node's previous link
    // holds its previous sibling, or - for a first child - its parent's LAST
    // child, as Gecko's nsIContent::mPreviousOrLastSibling does
    // (nsINode::GetLastChild reads mFirstChild->mPreviousOrLastSibling;
    // GetPreviousSibling returns null when the link's target has no next
    // sibling, which only the last child lacks). 8 bytes a node. Read
    // through `previousSibling()` and `lastChild()`, written only by
    // `linkChildBefore` and `unlinkChild`.
    //
    // The first-child word is shared (lane nm2, the design's N9): a node
    // that can have children keeps its first child in it; a LEAF - a
    // CharacterData node, which DOM lets have none - keeps a word of its own
    // data there (`leaf`, `claimLeafWord`). So nothing reads it as a child
    // but `firstChild()`, which answers null for a leaf; the field's name
    // says so, and `zig build lint-refcount` holds that no file but this
    // one names it. Blink and WebKit keep the pointer in ContainerNode only
    // (ContainerNode::first_child_, m_firstChild) and their
    // Node::firstChild() answers null for any other node.
    child_or_leaf: ChildOrLeaf = .{ .first_child = null },
    next_sibling: ?*NodeBase = null,

    // No child list (lane perf2 batch 5, R6 part 2): the links above ARE the
    // children, as in Blink, WebKit, Gecko and Lightpanda - `children()`,
    // `childCount()`, `childAt()`, `index()`. Script's indexed reads go over
    // the links from a kept cursor: childNodes' through dom.child_index,
    // which a change to the children moves, every other collection's through
    // live_collections.IndexCache (Blink's CollectionIndexCache).

    /// DOM 4.4 nodeType: 1 to 12 (the constants below), in one byte since
    /// lane nm3 - it was a u16 whose high byte was always 0. WebKit keeps it
    /// in four bits of a 16-bit word of flags (Node::m_typeBitFields).
    node_type: u8,

    /// The live bits of this node's State chain (runtime.OwnState): bit `d`
    /// is set while the level `d` steps above Node's (Node's own is bit 0,
    /// Element's or CharacterData's bit 1, ...) has its impl's state made
    /// and not torn down. The byte `node_type` gave up (lane nm3, plan v2
    /// I1): it was a 4-byte word of EventTarget's level, which a node's
    /// State no longer nests - Blink keeps such facts in Node::node_flags_.
    /// Nothing in src/dom reads it: Node's impl hands its address to the
    /// runtime (its InternalState's `liveBits`), and Node's release keeps it
    /// across the poison it writes over the rest of this struct.
    live: u8 = 0,

    /// Connection status - true when root is a document
    /// Used by isConnected getter
    is_connected: bool = false,

    /// Whether this element is a shadow host: set by "attach a shadow root"
    /// (Element's attachShadow, the one step every shadow root attaches
    /// through), never cleared - a shadow root is never detached. A guard
    /// for the insert and remove steps' slot steps, so a tree with no shadow
    /// root pays a field test for them (Blink's HasShadowRoot bit); the
    /// shadow root itself is the Element state's, which stays the source of
    /// truth (dom.shadow_hosts.rootForHost).
    is_shadow_host: bool = false,

    /// What the walk (dom.wrapper_tracing) asks this node for where it
    /// visits it, with no VTable read for every other node (`TracesHeld`).
    /// A byte of its own: nothing rewrites it while a collector's walk reads
    /// it (its writers run on the agent's thread, outside a collection).
    traces_held: TracesHeld = .{},

    /// The reference counting state that is not a number (see RcFlags).
    rc_flags: RcFlags = .{},

    /// An element's flags (`ElementBits`): the custom element state, where
    /// its registry is, click()'s in-progress flag. On a DocumentFragment, the
    /// same byte is the fragment's own flags (`FragmentBits`, `fragmentBits`):
    /// it is never an element, and Element's impl reaches this byte only
    /// through an element's state. All zero on every other node.
    /// Element's impl reads and writes them (`elementBits`); they are
    /// here, not in Element's own state, because five bytes there cost 8
    /// with its padding and one byte here costs none - Blink keeps the
    /// custom element state in Node::node_flags_ (kCustomElementStateMask),
    /// WebKit an element's state flags in Node (Node::ElementStateFlag).
    element: ElementBits = .{},

    /// What is known of this node's first-child word and of the children it
    /// starts (`ChildFacts`), and a Document's one fact that `DocumentBits`
    /// has no room for. It took the spare byte: the struct still has no
    /// padding (tests/dom/nm1_node_layout_pins_test.zig).
    child_facts: ChildFacts = .{},

    // ========================================================================
    // +32: links, document, rare data, wrapper
    // ========================================================================

    previous_or_last: ?*NodeBase = null,

    /// The node document, in ONE word (lane nm1's layout batch; the design's
    /// N4). Read through `documentInstance`, `documentBase`, `documentKey`;
    /// written through `setDocumentInstance` (Node's impl, the one setter of
    /// a node's document).
    ///
    /// - 0: none (a Document, which is its own; a node not yet given one).
    /// - otherwise the Document's runtime.Instance. With bit 0 set too: the
    ///   Document had no live NodeBase when the word was set - `documentBase`
    ///   then answers null, as the NodeBase copy this word replaced was null
    ///   there.
    ///
    /// It was two fields: this one as the Document's NodeBase, which
    /// src/dom's algorithms read with no check, and the Document's Instance
    /// in Node's own state, with a slab generation as the net under "a node
    /// keeps its document". One setter wrote both. Blink and WebKit keep one
    /// (Node::tree_scope_, Node::m_treeScope), Gecko one (the NodeInfo's).
    /// Until lane wb1 the word had a third form, a bare NodeBase as the
    /// document of a tree no Instance owned (the tests' fixtures and the
    /// WithBase types), and a tag bit to tell it from an Instance.
    document_word: usize = 0,

    /// The node's ONE rare word (lane nm2): the fields few nodes use, in one
    /// sparse block (dom.node_rare_data) - the node's own (the registered
    /// observer list, the node name, a Text's slottable state) and, on an
    /// element, Element's and HTMLElement's - or empty while none has been
    /// needed. The block MOVES when it grows: read it by value, write it
    /// through this field's address, never keep a pointer into it. It was a
    /// pointer to a fixed 104-byte NodeRareData, beside a second rare word
    /// in every element's state. Blink keeps one (Node::data_), WebKit one
    /// (Node::m_rareDataWithBitfields).
    rare: rare_data.Holder = .{},

    /// The node's one wrapper per agent, whatever realm asks for it (DOM
    /// identity: `===` across realms, a MutationObserver's addedNodes[0] the
    /// element script made) - the engine's own inline slot
    /// (engine.NodeWrapperSlot; the wrapper redesign's P1,
    /// tmp/redesign/wrapper-redesign-design.md section 3.3). The node owns
    /// the bytes and asks only `wrapper.isEmpty()` ("is it wrapped"); the
    /// engine adapter owns what is in them and reaches them only through
    /// runtime.lifetime.slotOf (dom.refcount's hook). Blink keeps the main
    /// world's wrapper on the object (ScriptWrappable::wrapper_), WebKit
    /// likewise (ScriptWrappable::m_wrapper).
    wrapper: engine.NodeWrapperSlot = .empty,

    // ========================================================================
    // +64: the owner and the counts
    // ========================================================================

    /// The runtime.Instance whose node this is, in one word (lane perf2
    /// batch 6), or 0: a node before its registration and after its release
    /// (dom.instance_bridge's register and unregister write it). Read through
    /// `instance()` - by code that holds a live node - and
    /// `registeredInstance()`, the liveness test.
    ///
    /// The owner is a property OF the node, so it belongs on the node: it
    /// replaced the global `nodebase_to_instance` map in
    /// src/dom/instance_bridge.zig (process-wide, on page_allocator, "NOT
    /// thread-safe", consulted 37 times on the DOM hot path), and it dies
    /// with the node. It also names the node's allocator, so the node keeps
    /// no copy of one (`allocator`): its Browser's, found from the
    /// Instance's address (runtime.allocatorOf), which is the allocator it
    /// was made with - asserted where every node is made (Node's initOwn).
    /// 16 bytes a node.
    ///
    /// Until lane wb1 the word could also name an allocator, tagged in bit 0,
    /// for a NodeBase no Instance owned (the tests' fixtures and the WithBase
    /// types): every node is an Instance's now (node-memory plan v2, X3), and
    /// the plan's H3 folds the Instance into the node block, where this word
    /// becomes address arithmetic.
    owner: usize = 0,

    /// The reference count word, WebKit's encoding (Source/WebCore/dom/Node.h
    /// `m_refCountAndParentBit`): bit 0 is the parent bit (this node has a
    /// parent), the rest is the count of references held through `Ref`, in
    /// units of `rc_one`. A node is born with one reference, its creator's.
    /// Maintained only through src/dom/refcount.zig; nothing reads it for
    /// lifetime yet (docs/refcount-design.md, steps 2 to 6: shadow mode).
    /// Non-atomic: nodes belong to one agent's thread.
    rc: u32 = rc_one,

    /// Whether this node's host-including subtree holds anything, as a number
    /// that is zero when it does not: one for the node itself when it is held -
    /// its count is not zero - and one for each child, shadow root and template
    /// contents whose own word is not zero. Decision D1 (a held node keeps its
    /// whole tree) as arithmetic: a tree is garbage when its root's word is 0.
    /// It is NOT how many nodes below are held: a change below goes up only as
    /// far as it takes a word from zero or back to it (dom.refcount). A node is
    /// born held (`rc_one`), so it starts at 1.
    subtree_holds: u32 = 1,

    /// The slab generation of the node document's Instance when
    /// `document_word` was set to it: the net under the rule that a node
    /// keeps its document (its referencing-node count, and for its wrappers
    /// the walk's D6 rule, dom.wrapper_tracing). A document freed under a
    /// node that names it - a hole in that rule - reads as none
    /// (`documentBase`, Node's ownerDocument), never as the freed object or
    /// whatever took its slot. It was Node's own field, beside the Instance
    /// pointer; with the pointer here, src/dom's readers pass the net too.
    /// 0 while the node names no document. A Document, which never names one,
    /// keeps its own facts here (`DocumentBits`): nothing reads or writes a
    /// Document's word but `documentBits`.
    document_generation: u64 = 0,

    comptime {
        // The tests pin every offset; these two are what this file itself
        // computes with.
        std.debug.assert(@sizeOf(NodeBase) == 88);
        std.debug.assert(@alignOf(NodeBase) == 8);
    }

    /// The first-child word: a container's first child, or a leaf's own
    /// word. `extern`, so it has no hidden tag in safe builds: 8 bytes.
    pub const ChildOrLeaf = extern union {
        first_child: ?*NodeBase,
        leaf_word: usize,
    };

    /// The facts of `child_facts`.
    pub const ChildFacts = packed struct(u8) {
        /// This node is a LEAF: its first-child word (`child_or_leaf`) holds
        /// a word of the node's own data, not a child. Set once, by the node
        /// type that takes the word (`claimLeafWord`: CharacterData, at its
        /// construction), and never cleared - a node's type is fixed. False
        /// on every node that can have children.
        leaf: bool = false,
        /// One fact of the node's own type, which says what it is a fact of;
        /// false on every node not named here.
        of_type: packed union(u1) {
            /// On a Document: it is an HTML document (DOM 4.5 "type"), what
            /// the Document's state says (document_state doc_type), kept here
            /// for a read of an element's node document (Element.tagName).
            html_document: bool,
            /// On a form: it holds, or held, a control or an image that is
            /// not below it - one that named it, or one the parser gave it
            /// (html.forms.held_elements; never cleared).
            holds_outside: bool,
            /// On an SVG element: a `use` element was built from it, so a
            /// change of what it holds may be one of an icon
            /// (dom.svg_use_shadow; never cleared).
            shown_by_use: bool,
        } = .{ .html_document = false },
        /// On an element: its style state was made (dom.style.element_style.of), so its removal
        /// has a style and transitions to end. `DocumentBits.element_styles_seen` says that some
        /// element of the document has one. Never cleared, like the document's.
        styled: bool = false,
        /// On an element: a pointer state, the focused area, a pointer capture or the top layer
        /// named it (dom.pointer_states.markDesignation, dom.top_layer), so it may be one still when
        /// it is removed. `DocumentBits.designations_seen` and `top_layer_seen` say that some
        /// element of the document was. Never cleared, like the document's.
        designated: bool = false,
        /// Where this node's `children` collection found the names script
        /// asked it for is where they are now (HTMLCollection's
        /// `namesKnown`): since then no child came or went, and none was given,
        /// lost or changed an id or a name attribute (Element's attribute
        /// change). Blink and WebKit forget a `children` collection's names from
        /// the same places (ContainerNode::ChildrenChanged,
        /// ContainerNode::childrenChanged).
        names_known: bool = false,
        /// On an element whose names script reads as its properties, a form:
        /// script gave a wrapper of it a property of its own, which may hide
        /// a name (the engine adapter's, at each write; never cleared).
        own_names: bool = false,
        /// A live range started or ended in this node once
        /// (range_boundaries.noteContainer). Never cleared. A change of the
        /// children or the data of a node that no range ever did moves no
        /// boundary point, and asks none of its document's ranges.
        range_point: bool = false,
        /// The layout of this node's document reads this node's child list, or this Text's data, before it answers anything from it again
        /// (protocol 6.9 invalidateLayout), so nobody tells it of another change there. Set by what the layout answered to a report, and
        /// ended where it reads (dom.layout_source `tell`, `readNow`). The first change of a page's parent costs the report, and the ones
        /// after it this bit (GitHub #1125): Blink returns at the bit of a parent that is marked (LayoutObject::SetChildNeedsLayout,
        /// Node::SetNeedsReattachLayoutTree), as Gecko (NS_FRAME_HAS_DIRTY_CHILDREN) and WebKit (childNeedsStyleRecalc, needsLayout) do.
        layout_told: bool = false,

        inline fn childrenChanged(self: *ChildFacts) void {
            self.names_known = false;
        }
    };

    /// DOM: the node's first child, or null - for a node with no children,
    /// and for a leaf, whose word is its own data. The one read of the word
    /// as a child (Blink's Node::firstChild(): "DynamicTo<ContainerNode>",
    /// else nullptr; WebKit's the same).
    pub fn firstChild(self: *const NodeBase) callconv(hot) ?*NodeBase {
        if (self.child_facts.leaf) return null;
        return self.child_or_leaf.first_child;
    }

    /// The address of the first child of a node known to be no leaf (`child_facts.leaf`), 0 for none: a loop over nodes that
    /// are alike has asked their flags together (dom.plain_teardown).
    pub inline fn firstChildAddress(self: *const NodeBase) usize {
        if (builtin.mode == .debug and self.child_facts.leaf) @panic("NodeBase.firstChildAddress on a leaf");
        return @intFromPtr(self.child_or_leaf.first_child);
    }

    /// The node type that owns this node's leaf word takes it, once, at the
    /// node's construction - before the node can be linked anywhere, so the
    /// word is still null: from here `firstChild()` answers null and the
    /// word is the caller's (CharacterData keeps its data's word in it:
    /// dom.character_data.Data). Zeroed.
    pub fn claimLeafWord(self: *NodeBase) *usize {
        invariant.assert(!self.child_facts.leaf and self.child_or_leaf.first_child == null, @src());
        self.child_facts.leaf = true;
        self.child_or_leaf = .{ .leaf_word = 0 };
        return &self.child_or_leaf.leaf_word;
    }

    /// A leaf's own word, for the node type that claimed it. The check is
    /// Debug only (`builtin.mode`, never std.debug.assert, which ReleaseSafe
    /// keeps: the deep review's Z3): every read of a text node's data
    /// passes here.
    pub inline fn leafWord(self: *NodeBase) *usize {
        if (builtin.mode == .debug and !self.child_facts.leaf) @panic("NodeBase.leafWord on a node that claimed no leaf word");
        return &self.child_or_leaf.leaf_word;
    }

    /// An element's flags, in NodeBase's `element` byte. Zero is an element
    /// as its State block is made: custom element state "undefined" (HTML
    /// "create an element" sets it), no registry place, nothing in progress.
    pub const ElementBits = packed struct(u8) {
        /// HTML: the element's custom element state, as
        /// dom.custom_elements.State's integer value (`customElementState`).
        custom_element_state: u3 = 0,
        /// Whether a custom element reaction was ever enqueued for the
        /// element (its queue must be cancelled at its teardown).
        custom_element_ever_enqueued: bool = false,
        /// Set only while Element's `appendAttributeHook` appends a style
        /// attribute copied by cloning, and consumed by the style
        /// attribute's change steps, which then skip their CSP check.
        appending_clone: bool = false,
        /// DOM: where the element's custom element registry is - none, its
        /// node document's, or its rare data's association
        /// (dom.custom_elements.RegistryPlace, lane perf3 E1).
        registry_place: custom_elements.RegistryPlace = .none,
        /// HTMLElement's: HTML click() steps 2-5's "click in progress flag"
        /// (lane rare1: the one bool that would make a rare block on its
        /// own; Blink and WebKit keep it out of the element too -
        /// EventDispatcher::DispatchSimulatedClick's and simulateClick's
        /// set of elements).
        click_in_progress: bool = false,

        comptime {
            std.debug.assert(@typeInfo(custom_elements.State).@"enum".field_names.len <= 8);
        }

        pub fn customElementState(self: ElementBits) custom_elements.State {
            return @fromBackingInt(@intCast(self.custom_element_state));
        }

        pub fn setCustomElementState(self: *ElementBits, state: custom_elements.State) void {
            self.custom_element_state = @backingInt(state);
        }
    };

    /// A Document's own facts, one bit each: read where a pointer load must do, with no lookup of
    /// the Document's state (Blink keeps such document facts as bits too,
    /// Document::document_classes_ and the like). Each is STICKY - set at the one place its thing
    /// is first made, never cleared - and zero says that thing never was: a mutation's step that
    /// acts on nothing else is skipped with no call.
    ///
    /// They are the word a Document leaves unused: its `document_generation`, the net for the node
    /// document a Document does not have (its `document_word` is 0, and every reader of the
    /// generation tests that word first; `setDocumentInstance` writes neither on a Document). They
    /// were the `element` byte, full at eight, until lane ins653's D17 ([ruling ins653-30]).
    /// Reached only through `documentBits()`.
    pub const DocumentBits = packed struct(u64) {
        // The first are the facts dom.node_steps' generic steps filter on: one shift and one
        // mask take them together (`StepFacts`).

        /// Whether the document's top-layer state was ever made - what an
        /// element entering its top layer (a modal dialog, a popover, a
        /// fullscreen element) makes first (dom.top_layer.ofDocument with
        /// `create`; carried on adopt). Until it is, the fullscreen
        /// removing steps look up no top-layer state ([ruling ins653-10]).
        top_layer_seen: bool = false,
        /// Whether a pointer state (:hover, :active, the pointed element) or
        /// the focused area ever named an element of the document
        /// (dom.pointer_states.set, dom.focused_area.set; carried on
        /// adopt). Until one has, the pointer-state and focus removing steps
        /// look up no designation ([ruling ins653-16]).
        designations_seen: bool = false,
        /// Whether the document ever recorded a <use> element's shadow tree
        /// (dom.svg_use_shadow; carried on adopt): until it has, an
        /// attribute or child change skips the use-tree invalidation check.
        use_trees_seen: bool = false,
        /// Whether the document's style engine ever kept style resources
        /// (dom.style.engine ensureResourceState; the state is the document's, so
        /// adoption carries nothing): until it does, a children change has
        /// no resource selection to make stale ([ruling ins653-30]).
        style_resources_seen: bool = false,
        /// Whether an element of the document ever had a style state
        /// (dom.style.element_style.of, where every one is made; carried on
        /// adopt): until one has, a removed element has no before-change
        /// style and no transition or CSS animation to end ([ruling ins653-30]).
        element_styles_seen: bool = false,
        /// Whether an expect link ever blocked the document's rendering
        /// (dom.document_rendering.blockExpectLink, the one place one joins the
        /// render-blocking set): until one has, no insertion, ID change or name
        /// change has an internal resource link to process (HTML 4.6.8.6). About the
        /// document's own set, so not carried on adopt (lane ins653 D19).
        expect_links_seen: bool = false,
        /// Whether script scrolled an element of the document (dom.layout_source `markScrolled`): what leaves may have a place that ends with it.
        /// Its layout has the places, so not carried on adopt.
        scrolled_seen: bool = false,
        /// Whether a shadow root of the document ever adopted a style sheet
        /// (dom.style.adopted; carried on adopt, for the roots that keep theirs): until one
        /// has, no shadow root that comes into the document or leaves it brings any.
        adopting_roots_seen: bool = false,

        /// Whether the document ever had an element with a headingoffset or
        /// headingreset attribute (dom.heading_offsets; carried on adopt): until it
        /// has, :heading skips HTML's computed heading offset walk.
        heading_offsets_seen: bool = false,
        /// Whether the document's style engine ever built its active sheets
        /// (dom.style.engine ensureActive): until it has, no style of
        /// the document is cached, and a mutation's style invalidation hook
        /// returns at this bit with no call (dom/style/invalidation.zig
        /// readEngine; tests/perf's dom.* rows mutate documents never read).
        styles_read: bool = false,
        /// Whether a MutationObserver was ever registered on a node of the
        /// document, a transient registration included (carried on
        /// adopt): set by `appendRegisteredObserver`, which every
        /// registration passes through. Until it is, a mutation's record
        /// and transient-observer steps ask no observer list (dom.mutation,
        /// mutation_observer_algorithms.hasInterestedObservers; Blink's and
        /// WebKit's Document::hasMutationObserversOfType; lane ins653 D6).
        mutation_observers_seen: bool = false,
        /// Whether a live range was ever registered with the document
        /// (document_internals.registerRange; carried on adopt):
        /// until it is, insert and remove run no live range steps.
        live_ranges_seen: bool = false,
        /// Whether a NodeIterator was ever registered with the document
        /// (document_internals.registerNodeIterator; carried on
        /// adopt): until it is, remove runs no NodeIterator pre-removing steps.
        node_iterators_seen: bool = false,
        /// Whether a shadow root was ever attached to an element of the document
        /// (Element's "attach a shadow root", where the host's `is_shadow_host` is
        /// set; carried on adopt): until one is, no node is in a shadow tree and
        /// none is a host's child, so insert's and remove's slot steps have nothing
        /// to assign or signal ([ruling ins653-30]).
        shadow_trees_seen: bool = false,
        /// Whether the document ever had something whose form owner is KEPT, not
        /// computed on each read: an association the parser made
        /// (document_internals.addParserFormAssociation), a form with past names
        /// (dom.form_past_names), or a form-associated custom element (Element's
        /// custom element definition; carried on adopt, as all three can move).
        /// Until it has, an insertion, a removal or an attribute change resets no
        /// form owner ([ruling ins653-30]).
        form_owners_seen: bool = false,
        /// Whether something in a frame of the document hears of the size of
        /// that frame's viewport at a rendering opportunity
        /// (dom.update_the_rendering, `watchAround`), as the last update found
        /// it: a change of the document's boxes is then looked at for it. About
        /// the document's own frames, so not carried on adopt.
        frame_viewports_heard: bool = false,
        /// Whether something in a frame of the document hears whether the frame has a box, as the last update found it: a page that
        /// declares a CSS animation or a transition, which runs while the frame is shown (dom.style.engine `observeFrame`), or one whose
        /// images and fonts are asked for when it is (dom.style.resource_loading `State.unshown`). A change of the document's styles is then
        /// looked at for it. Not carried on adopt either.
        frame_boxes_heard: bool = false,
        /// Whether the document's layout read a style with a `zoom` in it or around it (dom.zoom `used`): until it has, a box's own px are those of the page.
        zoom_laid_out: bool = false,
        /// Whether a static list counts on a tree of the document to keep its nodes (node_holds.TreeLists, which sets the two and
        /// clears them): while none does, an element that leaves its tree is no list's to hold first. Not a fact of the nodes, so not
        /// carried on adopt: the lists hold each of their nodes first (dom.mutation carryDocumentBits).
        tree_lists: bool = false,
        /// Whether one counted on a tree that was in no document when the list was made. No other is of such a tree now: what
        /// leaves the document's own tree has each list hold its nodes.
        detached_tree_lists: bool = false,
        /// An ID that a `use` element of the document names came to a tree of it, or left one, and nobody has asked yet which element has it now
        /// (dom.svg_use_shadow `idMoved`, whose next look ends it). About the document's own `use` elements, so not carried on adopt.
        use_ids_moved: bool = false,
        /// The IDs that the document's `use` elements name, each as the bit that its number chooses (dom.svg_use_shadow `bitOf`): an ID with none of
        /// these bits is no icon's. Not carried on adopt either.
        use_ids: u32 = 0,
        /// Whether a foreignObject element ever came to a tree of the document (SVGForeignObjectElement's insertion steps): until one has,
        /// no drawing is searched for one when it is laid out (dom.layout_source `foreignObjects`; GitHub #1117), and no HTML element asks for
        /// one around it (dom.svg_geometry `isDrawable`; GitHub #1420). One that is adopted is inserted too, so not carried on adopt.
        foreign_objects_seen: bool = false,
        /// ... and whether an outermost svg element did, which gets a `load` with the document's (dom.svg_load_event).
        svg_seen: bool = false,
        /// ... and whether a table did (HTMLTableElement's insertion steps): a document in quirks mode gives its tables the color of the body from then on (dom.style.engine `settleTableColor`).
        table_seen: bool = false,

        /// A navigation canceled what the document loads while its rendering waited for that, and the render-blocking set no longer says for what (dom.document_rendering.leave). Not carried on adopt.
        left_blocked: bool = false,
        /// Whether the document ever had an element with a contenteditable attribute, or was in design mode (dom.editors_seen; carried on adopt): until it
        /// was, no node of it is in an editing host, and nobody walks up to look for one.
        editors_seen: bool = false,

        _unused: u6 = 0,

        /// The generic steps' eight facts, as one number (dom.node_steps' `Facts`).
        pub const StepFacts = u8;

        pub fn stepFacts(self: DocumentBits) callconv(hot) StepFacts {
            return @truncate(@as(u64, @bitCast(self)));
        }

        /// What adoption carries from the old document to the new one: every fact about the nodes
        /// themselves, which move. `styles_read` and `style_resources_seen` are about the
        /// document's own style engine and `expect_links_seen` about its own render-blocking set,
        /// which do not.
        pub const carried_by_adoption: DocumentBits = .{
            .top_layer_seen = true,
            .designations_seen = true,
            .use_trees_seen = true,
            .element_styles_seen = true,
            .heading_offsets_seen = true,
            .mutation_observers_seen = true,
            .live_ranges_seen = true,
            .node_iterators_seen = true,
            .shadow_trees_seen = true,
            .form_owners_seen = true,
            .adopting_roots_seen = true,
            .editors_seen = true,
        };

        /// DOM "adopt": what `old` has seen, a document its nodes move into has from now on.
        pub inline fn adopt(self: *DocumentBits, old: DocumentBits) void {
            self.* = @bitCast(@as(u64, @bitCast(self.*)) | (@as(u64, @bitCast(old)) & @as(u64, @bitCast(carried_by_adoption))));
        }

        /// Whether a static list may count on the tree of `node`, a node of this document (`tree_lists`).
        pub inline fn listsCountOn(self: DocumentBits, node: *const NodeBase) bool {
            return if (node.is_connected or node.node_type == DOCUMENT_NODE) self.tree_lists else self.detached_tree_lists;
        }

        /// Whether `adopt` of `old` would change nothing of `new`.
        pub inline fn carriedBy(old: DocumentBits, new: DocumentBits) bool {
            return @as(u64, @bitCast(old)) & @as(u64, @bitCast(carried_by_adoption)) & ~@as(u64, @bitCast(new)) == 0;
        }

        comptime {
            const step_facts = [_][]const u8{ "top_layer_seen", "designations_seen", "use_trees_seen", "style_resources_seen", "element_styles_seen", "expect_links_seen", "scrolled_seen", "adopting_roots_seen" };
            if (step_facts.len != @bitSizeOf(StepFacts)) @compileError("NodeBase.DocumentBits: `StepFacts` has a bit for each of the generic steps' facts");
            for (step_facts, 0..) |name, bit| {
                if (@bitOffsetOf(DocumentBits, name) != bit) @compileError("NodeBase.DocumentBits: " ++ name ++ " is one of the bits `stepFacts` takes together");
            }
        }
    };

    // The word the bits take, and the struct they are in: neither moved for them.
    comptime {
        if (@bitSizeOf(DocumentBits) != @bitSizeOf(@FieldType(NodeBase, "document_generation"))) @compileError("NodeBase.DocumentBits is a Document's `document_generation` word");
        if (@alignOf(DocumentBits) != @alignOf(u64)) @compileError("NodeBase.DocumentBits is read through `document_generation`'s address");
        if (@offsetOf(NodeBase, "document_word") != 40 or @offsetOf(NodeBase, "document_generation") != 80) @compileError("NodeBase: the node document's two words moved (tests/dom/nm1_node_layout_pins_test.zig pins every offset)");
    }

    /// A Document's facts (`DocumentBits`), in the word where every other node keeps its
    /// document's generation. The check is Debug only, as `leafWord`'s.
    pub inline fn documentBits(self: *NodeBase) *DocumentBits {
        if (builtin.mode == .debug and self.node_type != DOCUMENT_NODE) @panic("NodeBase.documentBits on a node that is not a Document");
        return @ptrCast(&self.document_generation);
    }

    /// Mark `field` of this node's document (a Document's is its own): one of the things the bit
    /// says "never" about has just been made for this node. Nothing for a node that names no live
    /// document: the document its nodes come to later takes every fact as seen (dom.mutation's
    /// carryDocumentBits).
    pub fn noteInDocument(self: *NodeBase, comptime field: []const u8) void {
        const document = self.getNodeDocument() orelse return;
        @field(document.documentBits(), field) = true;
    }

    /// `documentBits`, read off a const Document.
    pub fn documentBitsConst(self: *const NodeBase) callconv(hot) DocumentBits {
        if (builtin.mode == .debug and self.node_type != DOCUMENT_NODE) @panic("NodeBase.documentBitsConst on a node that is not a Document");
        return @bitCast(self.document_generation);
    }

    /// A DocumentFragment's flags, in NodeBase's `element` byte (which only an element's
    /// state uses as ElementBits): zero on every fragment as it is made, a shadow root and a
    /// template's contents included.
    pub const FragmentBits = packed struct(u8) {
        /// The fragment holds children no script can reach, whose insertion no step has
        /// seen, so DOM insert step 4.1 takes them out with the unlink alone: every other
        /// step of "remove" does nothing there (dom.mutation's
        /// `forgetUnnotifiedChildren`; GitHub #677). Set only by the fast fragment
        /// parser's build for a caller that inserts the fragment at once and then
        /// destroys it (html.dom_parser.parseFragmentForInsertion), and cleared by the
        /// insertion that takes the children. Blink keeps the same flag
        /// (DocumentFragment::HoldsUnnotifiedChildren, document_fragment.h), set where
        /// its fast path built an innerHTML or outerHTML fragment
        /// (serialization.cc CreateFragmentForInnerOuterHTML). Its createContextualFragment
        /// never takes that path (Range passes a content policy CanUseFastPath refuses);
        /// Crane's does, so here the caller that consumes the fragment asks for the mark.
        holds_unnotified_children: bool = false,
        _unused: u7 = 0,
    };

    /// A DocumentFragment's flags (`FragmentBits`), in this node's `element` byte.
    /// The check is Debug only, as `leafWord`'s.
    pub inline fn fragmentBits(self: *NodeBase) *FragmentBits {
        if (builtin.mode == .debug and self.node_type != DOCUMENT_FRAGMENT_NODE) @panic("NodeBase.fragmentBits on a node that is not a DocumentFragment");
        return @ptrCast(&self.element);
    }

    /// The address of click()'s in-progress flag in an element's NodeBase
    /// (`&node.element.click_in_progress`): a bit - bit 7 of its one-byte
    /// host - so a bit pointer.
    pub const ClickInProgress = *align(1:7:1) bool;

    // ========================================================================
    // Reference counting (docs/refcount-design.md section 1)
    // ========================================================================

    /// One reference in `rc`'s units (WebKit `s_refCountIncrement`).
    pub const rc_one: u32 = 2;
    /// `rc`'s parent bit (WebKit `s_refCountMask` is its complement).
    pub const rc_parent_bit: u32 = 1;

    /// The booleans the count machinery keeps beside the numbers.
    /// `traces_held`'s bits.
    pub const TracesHeld = packed struct(u8) {
        /// The node's type holds nodes for script itself - its VTable's
        /// `trace_held_nodes` (the wrapper redesign's P6: a Document's active
        /// parser, top layer and autofocus candidates, a dialog's saved
        /// focus). Set once, when the node is registered
        /// (dom.instance_bridge.register).
        by_type: bool = false,
        /// The node keeps values for script the walk traces (refcount step
        /// 8): its event listener list, or the observers registered on it
        /// (dom.wrapper_tracing.noteNodeHoldsValues). Never cleared.
        values: bool = false,
        /// Script read a live list of the node's own children, `childNodes` or
        /// `children`, which its rare data names: the walk names each to the
        /// collector (dom.same_object_cache, `keepByWalk`). Never cleared.
        child_lists: bool = false,
        /// Something waits for this node's wrapper: a pending-activity keep
        /// (engine.keepPlatformObjectAlive), an edge or a value traced from
        /// the node before script saw it. The engine's wrap has it to find
        /// then, and does not take its short way (`wrapsPlainly`). Set by
        /// dom.wrapper_tracing.noteWrapWaits, for every source; never
        /// cleared: such a node is wrapped the long way for its life.
        waits: bool = false,
        /// How many IntersectionObservers and ResizeObservers observe the
        /// node: they hold it weakly and are told when it goes, so its
        /// teardown runs whole while there is one (dom.plain_teardown). A
        /// count that reached the most it can say stays there. Kept by
        /// dom.intersection_targets.
        observed: u2 = 0,
        /// The node keeps an object for script that the engine alone has
        /// (one of node_rare_data's `object_holds`), traced from it
        /// (dom.wrapper_tracing.keepsObject). Never cleared. The object keeps
        /// the node's wrapper, so this asks nothing of a young collection: a
        /// wrapper one takes had no object that anything could tell from the
        /// next.
        objects: bool = false,
        /// The node keeps values and is, or was, below another: its wrapper,
        /// now or whenever it gets one, stays through young-generation
        /// collections (runtime.lifetime's `keeps_values`), or the walk would
        /// not come to it (dom.wrapper_tracing.stay). A tree's root is where
        /// the walk begins, so one is dropped like any other's. Never cleared.
        stays: bool = false,

        /// Whether the walk asks the node for anything.
        pub inline fn any(self: TracesHeld) bool {
            return @as(u8, @bitCast(self)) != 0;
        }
    };

    pub const RcFlags = packed struct(u8) {
        /// The node is the root of a tree nothing holds any more, which is
        /// queued for teardown: a `Ref` taken on it is a bug, and a `WeakRef`
        /// reads it as gone.
        garbage: bool = false,
        /// The node is being torn down (WebKit
        /// `applyRefDuringDestructionCheck`): a `Ref` taken on it is a bug.
        destroying: bool = false,
        /// A parentless shadow root or template contents whose host is
        /// alive: its host's word counts it as a child's does (design 1.4,
        /// the host-including chain). Set and cleared only by refcount.zig.
        hosted: bool = false,
        /// A parentless, unhosted node that is not a Document and has a
        /// node document: the root of a detached tree, one of its document's
        /// `foreign_holds` while its `subtree_holds` is not zero (decision
        /// D6). Set and cleared only by refcount.zig.
        foreign: bool = false,
        /// The reference the node was born with (`rc_one`) is still its
        /// creator's, offered to whoever takes the node on first
        /// (refcount7; refcount design 1.2, "the creator of a node until it
        /// hands the node on"): its first wrapper adopts it - WebKit's
        /// binding moves the `Ref` a create function returned into the new
        /// wrapper (bindings/js/JSDOMWrapperCache.h `createWrapper`,
        /// "domObject is moved into the wrapper") - or, inserted first, the
        /// tree takes the node over and the creator's reference ends, as a
        /// WebKit creator's `Ref` ends at its scope after the append (the
        /// parent bit keeps the node). A Document offers it too (refcount
        /// step 5i): the holder it is made for takes it over
        /// (`refcount.takeOverCreatorReference`: a Window, a template's
        /// owner document's holder, an SVG resource), or its first wrapper
        /// does. Cleared once a creator that hands its reference on itself
        /// has claimed it (the HTML parser, decision D-A). Set and cleared
        /// only by refcount.zig.
        creator: bool = true,
        /// The zombie audit (refcount step 6, dom.refcount_audit): the root
        /// of a tree the counts called garbage, queued for its re-check at
        /// the agent's next teardown slice. Set and cleared only there.
        audit_pending: bool = false,
        /// The zombie audit: a node of a tree that re-check found garbage -
        /// one step 7 would have freed. A read of it is reported.
        zombie: bool = false,
        /// A remover holds the node across what follows its removal: one
        /// counted reference taken at the unlink (`refcount.unlinkChildHeld`;
        /// WebKit's `Ref protectedOldChild`, insert's NodeVector of
        /// Ref<Node>), ended by its next link (`refcount.linkChild`) or by
        /// the remover (`refcount.endRemovalHold`). Set and cleared only by
        /// refcount.zig.
        removal_held: bool = false,
    };

    // ========================================================================
    // The node document (lane nm1: one word)
    // ========================================================================

    /// With the Document's Instance in `document_word`: the Document had no
    /// live NodeBase when the word was set. An Instance is 8-aligned, so the
    /// bit is free.
    const document_no_base_tag: usize = 1;

    /// The node document's Instance - what Node's impl hands script and every
    /// caller outside src/dom - or null when none is set. NOT checked against
    /// the net: Node's impl checks `documentIsLive` where it did before.
    pub inline fn documentInstance(self: *const NodeBase) ?*runtime.Instance {
        return @ptrFromInt(self.document_word & ~document_no_base_tag);
    }

    /// Whether the node document's Instance is still the one that was set:
    /// its slot was not freed (or freed and reissued) under this node. True
    /// for a node that names no document.
    pub inline fn documentIsLive(self: *const NodeBase) bool {
        const document = self.documentInstance() orelse return true;
        return runtime.SlabAllocator.generationOf(document) == self.document_generation;
    }

    /// The node document's own NodeBase, for src/dom's algorithms, or null:
    /// none set, the document had no NodeBase when it was set, or - the net -
    /// its Instance was freed under this node (this was a dangling pointer
    /// then). A Document's own answer is null: `getNodeDocument` is DOM's
    /// "node document", which for a document is itself.
    pub inline fn documentBase(self: *const NodeBase) ?*NodeBase {
        if (builtin.is_test) document_reads.ran();
        return self.documentBaseUncounted();
    }

    inline fn documentBaseUncounted(self: *const NodeBase) ?*NodeBase {
        const word = self.document_word;
        if (word == 0 or word & document_no_base_tag != 0) return null;
        const document: *const runtime.Instance = @ptrFromInt(word);
        if (runtime.SlabAllocator.generationOf(document) != self.document_generation) return null;
        return ofState(document.state);
    }

    /// Whether `other` names the node document this node names (neither is a Document).
    pub inline fn documentWordEquals(self: *const NodeBase, other: *const NodeBase) bool {
        return self.document_word == other.document_word and self.document_generation == other.document_generation;
    }

    /// The node document's identity, for `==`, `!= 0` and cache keys: equal
    /// for two nodes exactly when `documentBase` named one document for both,
    /// and 0 where it was null. Reads nothing through the word and never
    /// asks the net, so the counts' bookkeeping at a teardown - where a
    /// document can go before a node that names it - compares what it always
    /// compared. A Document's own key is `keyAsDocument`.
    pub inline fn documentKey(self: *const NodeBase) usize {
        const word = self.document_word;
        if (word & document_no_base_tag != 0) return 0;
        return word;
    }

    /// This node's key as a node document - what `documentKey` answers for
    /// the nodes that name it: its Instance. For a Document already
    /// released, whose owner word no longer names one (a teardown's
    /// bookkeeping can still ask), its own address as before - a key no node
    /// names.
    pub inline fn keyAsDocument(self: *const NodeBase) usize {
        if (self.registeredInstance()) |document| return @intFromPtr(document);
        return @intFromPtr(self);
    }

    /// Node's impl, the one setter of a node's document: name `document`'s
    /// Instance, with its generation. `has_base` is whether the document has
    /// a live NodeBase now (its Node state is made and not torn down);
    /// without one `documentBase` answers null.
    ///
    /// Never for a Document: it is its own node document, and the word this would write the
    /// generation in holds its facts (`DocumentBits`).
    pub fn setDocumentInstance(self: *NodeBase, document: ?*runtime.Instance, has_base: bool) void {
        if (self.node_type == DOCUMENT_NODE) {
            if (builtin.mode == .debug and document != null) @panic("NodeBase.setDocumentInstance: a Document names no node document");
            return;
        }
        const named = document orelse {
            self.document_word = 0;
            self.document_generation = 0;
            return;
        };
        invariant.assert(@intFromPtr(named) & document_no_base_tag == 0, @src());
        self.document_word = @intFromPtr(named) | if (has_base) @as(usize, 0) else document_no_base_tag;
        self.document_generation = runtime.SlabAllocator.generationOf(named);
    }

    /// Name the node document that `other`, no Document, names: a node just made for its place under it, which the caller
    /// counts (refcount.copiesMade).
    pub inline fn nameDocumentOf(self: *NodeBase, other: *const NodeBase) void {
        invariant.assert(self.node_type != DOCUMENT_NODE and other.node_type != DOCUMENT_NODE and self.document_word == 0, @src());
        self.document_word = other.document_word;
        self.document_generation = other.document_generation;
    }

    // ========================================================================
    // The owner word (lane perf2 batch 6; one meaning since lane wb1)
    // ========================================================================

    /// Set in the owner word of no live node: an Instance is 8-aligned, and
    /// the poison the arena writes over a freed State block
    /// (runtime.ArenaAllocator.poison_byte) has it set - so a release build
    /// that poisons freed state never follows the poison as an Instance's
    /// address. It was the owner-less tag. A RELEASED node's word is 0 in
    /// every build since lane uaf1 (Node's release keeps it across its own
    /// poison), so the poison in this word means one thing, a freed block,
    /// and a Debug build panics on it (`freed_owner_word`). Pinned below and
    /// in tests/dom/wb1_withbase_retired_test.zig.
    const not_an_instance_bit: usize = 1;

    comptime {
        std.debug.assert(runtime.ArenaAllocator.poison_byte & not_an_instance_bit != 0);
        std.debug.assert(@alignOf(runtime.Instance) > not_an_instance_bit);
    }

    /// THE LIVENESS TEST: the Instance this node is, or null - a node not
    /// yet registered (inside Node's initOwn) or one its teardown released.
    /// For code that can be handed a node after its release and must do
    /// nothing then: the teardown's own bookkeeping, the collector's walk,
    /// the audit, and dom.instance_bridge.getInstance, whose callers ask
    /// exactly this. Everything else holds a live node and calls
    /// `instance()`. The plan's H3 (the Instance folded into the node block)
    /// makes this a "registered" bit of the block's stamp: the callers of
    /// this function are its list.
    pub fn registeredInstance(self: *const NodeBase) callconv(hot) ?*runtime.Instance {
        self.checkBlockNotFreed();
        if (self.owner & not_an_instance_bit != 0) return null;
        return @ptrFromInt(self.owner);
    }

    /// Whether the owner word can be an Instance's address: not 0 - a node
    /// not registered, or released by its teardown - and none of the upper
    /// sixteen bits set, which no user-space address has and every poison an
    /// allocator writes over freed memory does (0xaaaa..., 0xdead...). For
    /// the binding's direct members (engines/v8 direct_members.zig, lane
    /// bind621), which read a node with no Instance: the one test they make
    /// of it before they read it, in every build ([ruling lean1-5]).
    pub fn ownerIsAddress(self: *const NodeBase) callconv(hot) bool {
        self.checkBlockNotFreed();
        return (self.owner -% 1) >> 48 == 0;
    }

    // ========================================================================
    // A read of a FREED node block (lane uaf1)
    // ========================================================================

    /// The owner word of a node block the arena FREED, in a build that
    /// poisons freed state (runtime.ArenaAllocator.poison_freed: every Debug
    /// build, the bug-finding WPT runner): the poison byte in every byte.
    /// The three things the word says there:
    ///
    /// - an Instance's address: the node is registered;
    /// - 0: not registered - a node inside its construction, or one its
    ///   teardown RELEASED. Node's release keeps the 0 across the poison it
    ///   writes over the rest of the NodeBase (as it keeps `live`): the
    ///   block is still this node's own, and a holder of the address may
    ///   ask (the dispatch walk's `stands`, the teardown's own bookkeeping);
    /// - this word: the State block went back to the arena
    ///   (runtime.gc.releaseStorage). Whoever reads it kept a raw NodeBase
    ///   pointer past the node's free. In production the same read finds 0
    ///   until the arena reissues the block - at once, for the next node of
    ///   its size - and then the NEW node's Instance: "registered", as
    ///   another node.
    ///
    /// Before this lane a released node's word was poisoned too, and the
    /// poison's low bit read as "no Instance" (`not_an_instance_bit`): a
    /// liveness test of a freed block answered "gone" by accident, and no
    /// gate saw the read.
    pub const freed_owner_word: usize = @as(usize, runtime.ArenaAllocator.poison_byte) * (std.math.maxInt(usize) / 0xff);

    /// THE RULE, as a function a test can pin for every build mode (the
    /// panic itself ends the process): whether a liveness test of a NodeBase
    /// whose owner word is `owner` panics in a build of `mode`. Crane's Debug
    /// modules only - the unit tests and the bug-finding WPT runner - and
    /// never a release build: the liveness tests are on the DOM's hot paths,
    /// and there the comparison is compiled out.
    pub fn freedBlockReadPanics(mode: std.builtin.OptimizeMode, owner: usize) callconv(hot) bool {
        return mode == .debug and owner == freed_owner_word;
    }

    /// Every liveness test of a NodeBase passes here first
    /// (`registeredInstance`, and through it `instance`, `allocator`,
    /// `keyAsDocument`; `stands`): a freed block is a panic that names the
    /// read, in the builds that can tell.
    fn checkBlockNotFreed(self: *const NodeBase) callconv(hot) void {
        if (freedBlockReadPanics(builtin.mode, self.owner)) freedBlockRead(self);
    }

    fn freedBlockRead(self: *const NodeBase) noreturn {
        @branchHint(.cold);
        std.debug.panic("NodeBase: a liveness test read a FREED node block at {x} (its owner word is the arena's poison): a raw NodeBase pointer was kept past the node's free. The holder must test the node's slab generation first (dom.slot_helpers.NodeRef.get, dom.refcount.WeakRef.get) or hold a counted reference; in production this read finds 0 or, once the block is reissued, another node's Instance.", .{@intFromPtr(self)});
    }

    /// The Instance this node is, for code that holds a LIVE node: an
    /// argument a caller just read through its Instance, or a node reached
    /// from one by a tree link (a node linked to a live node is not released
    /// before it: a held node keeps its whole tree, and a teardown releases a
    /// tree only once nothing holds any node of it). A released or
    /// unregistered node here is a bug in the caller, and a panic in every
    /// build - one predictable test, where `ownerInstance() orelse return`
    /// was one too, and silently did nothing.
    pub fn instance(self: *const NodeBase) callconv(hot) *runtime.Instance {
        return self.registeredInstance() orelse deadNode();
    }

    /// `instance` of a node its caller has just made: the word is read as what was written there, with nothing asked of it.
    pub inline fn instanceOfNew(self: *const NodeBase) *runtime.Instance {
        if (builtin.mode == .debug) invariant.assert(self.registeredInstance() != null, @src());
        return @as(*const *runtime.Instance, @ptrCast(&self.owner)).*;
    }

    fn deadNode() noreturn {
        @branchHint(.cold);
        @panic("NodeBase.instance: the node is not registered (released by its teardown, or not made yet) - code that holds a live node was handed a dead one");
    }

    /// dom.instance_bridge's register and unregister: the Instance this
    /// node is from now on, or none.
    pub fn setOwnerInstance(self: *NodeBase, registered: ?*runtime.Instance) void {
        invariant.assert(@intFromPtr(registered) & not_an_instance_bit == 0, @src());
        self.owner = @intFromPtr(registered);
    }

    /// What this node allocates and frees from - its rare data, its observer
    /// records, a mutation's scratch lists: its Browser's allocator
    /// (runtime.allocatorOf, the allocator it was made with). Never called
    /// on a node that is not registered (before its registration, after its
    /// release): a panic.
    pub fn allocator(self: *const NodeBase) Allocator {
        const owner = self.registeredInstance() orelse @panic("a NodeBase with no Instance allocates: not registered yet, or released");
        return runtime.allocatorOf(owner);
    }

    /// The satellite allocator of this node's Browser (allocator-hardening
    /// batch B2): allocates node-linked satellites in the cage's `.satellite`
    /// partition (window agent's thread only, lock-free).
    pub inline fn satelliteAllocator(self: *const NodeBase) Allocator {
        const owner = self.registeredInstance() orelse @panic("a NodeBase with no Instance allocates: not registered yet, or released");
        return runtime.satelliteAllocatorOf(owner);
    }

    // ========================================================================
    // Rare data (lane perf2 batch 4, R6 part 1; one sparse block since lane nm2)
    // ========================================================================

    /// The allocator the node's rare data comes from and the DOM memory it
    /// is counted in: what dom.node_rare_data's writers take. Never
    /// called on a node that is not registered (`allocator`).
    pub fn rareContext(self: *const NodeBase) rare_data.Context {
        return .{ .allocator = self.allocator(), .satellite = self.satelliteAllocator(), .memory = self.domMemory() };
    }

    /// The DOM memory of this node's Browser (runtime.BrowserScope.dom_memory),
    /// which counts what the node holds so V8 can schedule collections by it
    /// (runtime.own_state.nodeDomMemory): its rare data and its registered
    /// observer entries are counted here, as they are made and freed. Null
    /// after the node's teardown unregistered it - nothing is counted for it
    /// then (Node's release frees the rare data before it unregisters, so
    /// this is a net, not a path).
    fn domMemory(self: *const NodeBase) ?*runtime.gc.ExternalMemory {
        const owner = self.registeredInstance() orelse return null;
        return &runtime.BrowserScope.ofInstance(owner).dom_memory;
    }

    /// The node's teardown, after its registered observers were released
    /// (dom.observer_registrations.releaseList): frees the rare block and
    /// what its fields still own - an owned node name, a Text's slottable
    /// state (an element's own fields went with Element's part of the
    /// teardown, before this). Nothing may be registered on the node any
    /// more.
    pub fn deinitRareData(self: *NodeBase) void {
        if (self.rare.isEmpty()) return;
        rare_data.destroy(self.rareContext(), &self.rare);
    }

    /// The node name a node type gave its NodeBase, or "" - every node but
    /// the SVG script, iframe, embed, object and frame elements.
    /// Not DOM's nodeName: a brand the
    /// insertion, removing and post-connection steps dispatch on. Read only
    /// through here, so a tag of its own (Z4/R12) changes only this.
    pub fn nodeName(self: *const NodeBase) []const u8 {
        const record = rare_data.get(self.rare, .node_name) orelse return "";
        return record.name;
    }

    /// Whether the node owns its name (`setOwnedNodeName`).
    pub fn hasOwnedNodeName(self: *const NodeBase) bool {
        const record = rare_data.get(self.rare, .node_name) orelse return false;
        return record.allocated;
    }

    /// Name the node with `name`, which outlives it (a literal).
    pub fn setStaticNodeName(self: *NodeBase, name: []const u8) error{OutOfMemory}!void {
        const record = try rare_data.ensureOwn(self.rareContext(), &self.rare, .node_name);
        if (record.allocated) self.allocator().free(record.name);
        record.* = .{ .name = name, .allocated = false };
    }

    /// Name the node with `name`, allocated from the node's allocator: the
    /// node owns it from here and frees it with its rare data. On failure
    /// the caller still owns it.
    pub fn setOwnedNodeName(self: *NodeBase, name: []const u8) error{OutOfMemory}!void {
        const record = try rare_data.ensureOwn(self.rareContext(), &self.rare, .node_name);
        if (record.allocated) self.allocator().free(record.name);
        record.* = .{ .name = name, .allocated = true };
    }

    // ========================================================================
    // The event listener list (lane nm3: a field of the rare block)
    // ========================================================================

    /// Whether this NodeBase - an Instance's - still stands: Node's teardown
    /// has not released it (Node's own bit of `live`, which the release
    /// clears and keeps readable across the poison it writes). For a holder
    /// of the address that may be asked again after a callback tore the
    /// node down under it (EventTarget's dispatch walk): the State block's
    /// bytes outlive the release, the fields in them do not.
    pub inline fn stands(self: *const NodeBase) bool {
        self.checkBlockNotFreed();
        return self.live & node_level_live_bit != 0;
    }

    /// Whether an engine's wrap of this node is nothing but the object and
    /// its link (the V8 adapter's plain_node_wrap.zig): it stands, its
    /// teardown has not begun, it has no wrapper, no value it keeps asks for
    /// one young collections leave alone, and nothing waits for one. False is
    /// the safe answer: the long way finds out what there is to do.
    pub inline fn wrapsPlainly(self: *const NodeBase) bool {
        self.checkBlockNotFreed();
        // The flags are bytes of one word: one read and one comparison.
        const word: u64 = @bitCast(@as(*const [8]u8, @ptrCast(&self.node_type)).*);
        const plainly = word & wraps_plainly.asked == wraps_plainly.answer and self.wrapper.isEmpty();
        if (comptime builtin.mode == .debug) invariant.assert(plainly == (self.stands() and !self.traces_held.stays and
            !self.traces_held.waits and !self.rc_flags.destroying and self.wrapper.isEmpty()), @src());
        return plainly;
    }

    /// `wrapsPlainly`'s flags in the word that starts at `node_type`: the bits it asks, and what they are for yes.
    const wraps_plainly = flags: {
        var asked: [8]u8 = @splat(0);
        var answer: [8]u8 = @splat(0);
        const start = @offsetOf(NodeBase, "node_type");
        answer[@offsetOf(NodeBase, "live") - start] = node_level_live_bit;
        asked[@offsetOf(NodeBase, "live") - start] = node_level_live_bit;
        asked[@offsetOf(NodeBase, "traces_held") - start] = @bitCast(TracesHeld{ .stays = true, .waits = true });
        // A new node's `creator` is set by default: it is not asked.
        asked[@offsetOf(NodeBase, "rc_flags") - start] = @bitCast(RcFlags{ .destroying = true, .creator = false });
        break :flags .{ .asked = @as(u64, @bitCast(asked)), .answer = @as(u64, @bitCast(answer)) };
    };

    /// DOM 2.7: the node's event listener list, BY VALUE - the list is the
    /// address of its one block (dom.event_listener_list.List), kept in a
    /// slot of the node's rare block; empty for a node that never had a
    /// listener, an event handler or a watching owner, which is nearly every
    /// node. The copy is good until the list next grows or is freed: read it
    /// again after anything that can add a listener (a callback, a step that
    /// can run script), and give a list that grew back with
    /// `setEventListeners`. Only EventTarget's impl reads and writes it.
    pub inline fn eventListeners(self: *const NodeBase) event_listener_list.List {
        return .{ .header = rare_data.get(self.rare, .event_listeners) };
    }

    /// Whether the node has an event listener list block - with listeners or
    /// without (a list whose last listener was removed keeps its block).
    pub inline fn hasEventListenerBlock(self: *const NodeBase) bool {
        return rare_data.get(self.rare, .event_listeners) != null;
    }

    /// Give the list its slot in the rare block before the list is made or
    /// grown, so that keeping it after (`setEventListeners`) cannot fail: a
    /// step that must change nothing when it fails reserves first.
    pub fn reserveEventListeners(self: *NodeBase) error{OutOfMemory}!void {
        try rare_data.reserveIn(self.instance(), &self.rare, .event_listeners);
    }

    /// Keep `list` - the node's list after it was made or grew (its block
    /// moved), in the slot `reserveEventListeners` gave it - or forget a
    /// list that was freed (empty: the slot keeps its bit and reads null).
    /// Never allocates.
    pub fn setEventListeners(self: *NodeBase, list: event_listener_list.List) void {
        if (list.header) |header| {
            rare_data.putReserved(&self.rare, .event_listeners, header);
        } else rare_data.clear(&self.rare, .event_listeners);
    }

    /// DOM 4.3: the node's registered observer list, in order - registration
    /// order, transient registered observers appended like any other.
    pub fn registeredObservers(self: *const NodeBase) RegisteredObserverIterator {
        return .{ .following = rare_data.get(self.rare, .registered_observers) };
    }

    /// Whether anything is registered on the node.
    pub fn hasRegisteredObservers(self: *const NodeBase) bool {
        return rare_data.get(self.rare, .registered_observers) != null;
    }

    /// Append `registered` to the node's registered observer list (observe()
    /// step 8, "remove" step 15): one record, allocated from the node's
    /// allocator, that stays where it is until it is removed.
    pub fn appendRegisteredObserver(self: *NodeBase, registered: RegisteredObserverType) error{OutOfMemory}!*RegisteredObserverType {
        const record = try self.satelliteAllocator().create(ObserverRegistration);
        errdefer self.satelliteAllocator().destroy(record);
        record.* = .{ .registered = registered };
        try self.linkRegisteredObserver(record);
        return &record.registered;
    }

    /// Append `record`, whose memory is its observer's, to the node's
    /// registered observer list (node650, GitHub #650: an observer's first
    /// registration is in its own block). It stays where it is until it is
    /// out of the list again (`unlinkRegisteredObserver`): its observer takes
    /// it out before that block goes, and the node when it goes itself
    /// (dom.observer_registrations.releaseList). In the DOM's memory it counts
    /// with the node's, as one of the node's own does.
    pub fn linkRegisteredObserver(self: *NodeBase, record: *ObserverRegistration) error{OutOfMemory}!void {
        // Every registration - observe()'s and a removal's transient copy -
        // tells its node document that observers may be asked for
        // (DocumentBits.mutation_observers_seen; never cleared).
        if (if (self.node_type == DOCUMENT_NODE) self else self.documentBase()) |document| document.documentBits().mutation_observers_seen = true;
        if (rare_data.get(self.rare, .registered_observers)) |first| {
            const last = first.previous;
            last.next = record;
            record.previous = last;
            first.previous = record;
        } else {
            try rare_data.reserveIn(self.instance(), &self.rare, .registered_observers);
            rare_data.putReserved(&self.rare, .registered_observers, record);
            record.previous = record;
        }
        record.next = null;
        if (self.domMemory()) |memory| memory.add(@sizeOf(ObserverRegistration));
    }

    /// Take `registered` - one of this node's - out of its registered
    /// observer list; its record stays whose it is. Constant time.
    pub fn unlinkRegisteredObserver(self: *NodeBase, registered: *RegisteredObserverType) void {
        const first = rare_data.get(self.rare, .registered_observers).?;
        const record: *ObserverRegistration = @fieldParentPtr("registered", registered);
        if (record != first) {
            record.previous.next = record.next;
            (record.next orelse first).previous = record.previous;
        } else {
            // The next is the first, and names the last.
            if (record.next) |next| next.previous = record.previous;
            rare_data.putReserved(&self.rare, .registered_observers, record.next);
        }
        if (self.domMemory()) |memory| memory.sub(@sizeOf(ObserverRegistration));
    }

    /// Free the record of `registered`, which `appendRegisteredObserver` made
    /// on this node and which is in its list no more.
    pub fn freeRegisteredObserver(self: *NodeBase, registered: *RegisteredObserverType) void {
        const record: *ObserverRegistration = @fieldParentPtr("registered", registered);
        self.satelliteAllocator().destroy(record);
    }

    /// Remove `registered` - one of this node's, of `appendRegisteredObserver`
    /// - from its registered observer list and free its record. Constant time.
    pub fn removeRegisteredObserver(self: *NodeBase, registered: *RegisteredObserverType) void {
        self.unlinkRegisteredObserver(registered);
        self.freeRegisteredObserver(registered);
    }

    /// The one write of `parent_node` (WebKit `Node::setParentNode`): the
    /// pointer and the parent bit of `rc` together. The holds a link moves
    /// are refcount.zig's (`linkChild`, `unlinkChild`, `moveChild`); this is
    /// only the write, which `zig build lint-refcount` allows nowhere else.
    pub fn setParent(self: *NodeBase, parent: ?*NodeBase) void {
        self.parent_node = parent;
        self.rc = (self.rc & ~rc_parent_bit) | @intFromBool(parent != null);
        // Listened to while it was a tree's root, and that no more.
        if (self.traces_held.values and parent != null) @import("wrapper_tracing.zig").stay(self);
    }

    // ========================================================================
    // Children: the sibling links (lane perf2 batch 5, R6 part 2)
    // ========================================================================

    /// DOM: the node's previous sibling, or null for a first child (or a
    /// node with no parent): the previous link of a first child is its
    /// parent's last child, the one child with no next sibling (Gecko's
    /// nsINode::GetPreviousSibling, "do not expose circular linked list").
    pub inline fn previousSibling(self: *const NodeBase) ?*NodeBase {
        const link = self.previous_or_last orelse return null;
        if (link.next_sibling == null) return null;
        return link;
    }

    /// DOM: the node's last child, or null: its first child's previous link
    /// (Gecko's nsINode::GetLastChild).
    pub inline fn lastChild(self: *const NodeBase) ?*NodeBase {
        const first = self.firstChild() orelse return null;
        return first.previous_or_last;
    }

    /// Link `child` - in no tree's links - into this node's children before
    /// `before` (one of them), or after the last with null. The links only:
    /// the parent pointer and its holds are the caller's (`setParent`,
    /// refcount.linkChild). Constant time.
    pub fn linkChildBefore(self: *NodeBase, child: *NodeBase, before: ?*NodeBase) void {
        // A parent with a rare block may keep its child count and cursor. Apart, and called last: what
        // moves them, in line, had every link and unlink save six registers on x86-64.
        if (self.rare.block() != null) return self.linkCounted(child, before);
        self.linkIn(child, before);
    }

    /// `linkChildBefore(child, null)` in line, for a list's nodes, linked one after another.
    pub inline fn linkLast(self: *NodeBase, child: *NodeBase) void {
        if (self.rare.block() != null) return self.linkCounted(child, null);
        self.linkIn(child, null);
    }

    noinline fn linkCounted(self: *NodeBase, child: *NodeBase, before: ?*NodeBase) void {
        self.linkIn(child, before);
        // Last, over the links as they are then (dom.child_index).
        child_index.linked(self, child);
    }

    /// What every link writes, and the one place that does (tools/lint_refcount.zig `link-write`).
    inline fn linkIn(self: *NodeBase, child: *NodeBase, before: ?*NodeBase) void {
        // In every build: a link written under a leaf would overwrite its
        // data's word. DOM refuses the insert long before (4.2.3 "ensure
        // pre-insert validity" step 1), so this is one predictable test.
        if (self.child_facts.leaf) @panic("a child linked under a leaf node (a CharacterData node has no children)");
        invariant.assert(child.previous_or_last == null and child.next_sibling == null, @src());
        self.child_facts.childrenChanged();
        if (before) |next| {
            invariant.assert(next.parent_node == self, @src());
            child.next_sibling = next;
            if (next.previousSibling()) |previous| {
                previous.next_sibling = child;
                child.previous_or_last = previous;
            } else {
                // `child` becomes the first child: its previous link holds
                // the last child, which `next`'s held until now.
                child.previous_or_last = next.previous_or_last;
                self.child_or_leaf.first_child = child;
            }
            next.previous_or_last = child;
            return;
        }
        if (self.child_or_leaf.first_child) |first| {
            const last = first.previous_or_last.?;
            last.next_sibling = child;
            child.previous_or_last = last;
            first.previous_or_last = child;
        } else {
            // The only child is its own last child.
            self.child_or_leaf.first_child = child;
            child.previous_or_last = child;
        }
    }

    /// Unlink `child` - one of this node's children - from its siblings. The
    /// links only: the parent pointer is the caller's. Constant time.
    pub fn unlinkChild(self: *NodeBase, child: *NodeBase) void {
        if (self.rare.block() != null) return self.unlinkCounted(child);
        self.unlinkOut(child, .stands);
    }

    /// `unlinkChild` of `child`, the last child of this node of a dead tree, which is freed next (dom.plain_teardown), so
    /// its own links stay as they were. Answers the last child there is now.
    pub inline fn unlinkDead(self: *NodeBase, child: *NodeBase) ?*NodeBase {
        invariant.assert(child.next_sibling == null, @src());
        const previous = child.previousSibling();
        if (self.rare.block() != null) self.unlinkCounted(child) else self.unlinkOut(child, .last_and_freed);
        return previous;
    }

    noinline fn unlinkCounted(self: *NodeBase, child: *NodeBase) void {
        // First, while the links still say where the child is (`linkCounted`).
        child_index.unlinking(self, child);
        self.unlinkOut(child, .stands);
    }

    /// What every unlink writes, and the one place that does.
    inline fn unlinkOut(self: *NodeBase, child: *NodeBase, comptime then: enum { stands, last_and_freed }) void {
        if (builtin.mode == .debug) @import("node_holds.zig").TreeLists.checkLeaving(self, child);
        // A leaf has no child to unlink (`linkIn` refuses one).
        const first = self.firstChild().?;
        self.child_facts.childrenChanged();
        const next: ?*NodeBase = if (then == .stands) child.next_sibling else null;
        if (child == first) {
            self.child_or_leaf.first_child = next;
            // The new first child holds the last child (null if none left).
            if (next) |n| n.previous_or_last = child.previous_or_last;
        } else {
            const previous = child.previous_or_last.?;
            previous.next_sibling = next;
            if (next) |n| {
                n.previous_or_last = previous;
            } else {
                // `child` was the last: the first child holds the new last.
                first.previous_or_last = previous;
            }
        }
        if (then == .last_and_freed) {
            // Its free is checked against its destruction chain, which finds it in no tree (dom.plain_teardown audits).
            if (builtin.mode == .debug) child.previous_or_last = null;
            return;
        }
        child.previous_or_last = null;
        child.next_sibling = null;
    }

    /// The node's children in tree order, read off its links. The next child
    /// is read before the current one is yielded, so a walk may remove or
    /// move the child it is at - not a later one.
    pub fn children(self: *const NodeBase) ChildIterator {
        return .{ .next_child = self.firstChild() };
    }

    /// The node's children in reverse tree order; the previous child is read
    /// before the current one is yielded.
    pub fn childrenReversed(self: *const NodeBase) ReverseChildIterator {
        return .{ .previous_child = self.lastChild() };
    }

    /// DOM 4.2.1: how many children the node has - a walk of its links.
    pub fn childCount(self: *const NodeBase) usize {
        var count: usize = 0;
        var child = self.firstChild();
        while (child) |c| : (child = c.next_sibling) count += 1;
        return count;
    }

    /// The node's child at `index` in tree order, or null past the last one:
    /// a walk of its links.
    pub fn childAt(self: *const NodeBase, index_wanted: usize) ?*NodeBase {
        var at: usize = 0;
        var child = self.firstChild();
        while (child) |c| : (child = c.next_sibling) {
            if (at == index_wanted) return c;
            at += 1;
        }
        return null;
    }

    /// DOM 4.2.1: "the index of an object is its number of preceding
    /// siblings, or 0 if it has none" - a walk of its previous links, counted
    /// only where the spec asks for an index (live ranges, positions).
    pub fn index(self: *const NodeBase) usize {
        var count: usize = 0;
        var sibling = self.previousSibling();
        while (sibling) |s| : (sibling = s.previousSibling()) {
            work_counts.add(.children_walked);
            count += 1;
        }
        return count;
    }

    pub const ChildIterator = struct {
        next_child: ?*NodeBase,

        pub fn next(self: *ChildIterator) ?*NodeBase {
            const child = self.next_child orelse return null;
            self.next_child = child.next_sibling;
            return child;
        }
    };

    pub const ReverseChildIterator = struct {
        previous_child: ?*NodeBase,

        pub fn next(self: *ReverseChildIterator) ?*NodeBase {
            const child = self.previous_child orelse return null;
            self.previous_child = child.previousSibling();
            return child;
        }
    };

    // ========================================================================
    // Node Type Constants (DOM Spec §5.1)
    // ========================================================================

    // u16, as WebIDL's `unsigned short nodeType`: a comparison with the
    // field (a u8) widens it, and each value fits it.
    pub const ELEMENT_NODE: u16 = 1;
    pub const ATTRIBUTE_NODE: u16 = 2;
    pub const TEXT_NODE: u16 = 3;
    pub const CDATA_SECTION_NODE: u16 = 4;
    pub const ENTITY_REFERENCE_NODE: u16 = 5; // Historical
    pub const ENTITY_NODE: u16 = 6; // Historical
    pub const PROCESSING_INSTRUCTION_NODE: u16 = 7;
    pub const COMMENT_NODE: u16 = 8;
    pub const DOCUMENT_NODE: u16 = 9;
    pub const DOCUMENT_TYPE_NODE: u16 = 10;
    pub const DOCUMENT_FRAGMENT_NODE: u16 = 11;
    pub const NOTATION_NODE: u16 = 12; // Historical

    // ========================================================================
    // Document Position Constants (DOM Spec §5.8)
    // ========================================================================

    pub const DOCUMENT_POSITION_DISCONNECTED: u16 = 0x01;
    pub const DOCUMENT_POSITION_PRECEDING: u16 = 0x02;
    pub const DOCUMENT_POSITION_FOLLOWING: u16 = 0x04;
    pub const DOCUMENT_POSITION_CONTAINS: u16 = 0x08;
    pub const DOCUMENT_POSITION_CONTAINED_BY: u16 = 0x10;
    pub const DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC: u16 = 0x20;

    /// The node types whose nodes implement the interface named `interface`,
    /// a bit per type (`1 << node_type`), where the type says so: DOM 4.4's
    /// nodeType getter gives each interface, or family of them, a value of
    /// its own. `every_type` for Node itself. Null
    /// for an interface the type does not decide - HTMLElement, ShadowRoot -
    /// whose answer is the instance's ancestry (runtime.Instance.implements).
    pub fn typesImplementing(comptime interface: []const u8) ?u16 {
        const bit = struct {
            fn of(node_type: u16) u16 {
                return @as(u16, 1) << @intCast(node_type);
            }
        }.of;
        const character_data = bit(TEXT_NODE) | bit(CDATA_SECTION_NODE) | bit(PROCESSING_INSTRUCTION_NODE) | bit(COMMENT_NODE);
        const table = .{
            .{ "Node", every_type },
            .{ "Element", bit(ELEMENT_NODE) },
            .{ "Attr", bit(ATTRIBUTE_NODE) },
            .{ "CharacterData", character_data },
            .{ "Text", bit(TEXT_NODE) | bit(CDATA_SECTION_NODE) },
            .{ "CDATASection", bit(CDATA_SECTION_NODE) },
            .{ "ProcessingInstruction", bit(PROCESSING_INSTRUCTION_NODE) },
            .{ "Comment", bit(COMMENT_NODE) },
            .{ "Document", bit(DOCUMENT_NODE) },
            .{ "DocumentType", bit(DOCUMENT_TYPE_NODE) },
            .{ "DocumentFragment", bit(DOCUMENT_FRAGMENT_NODE) },
        };
        inline for (table) |row| {
            if (std.mem.eql(u8, interface, row[0])) return row[1];
        }
        return null;
    }

    pub const every_type: u16 = std.math.maxInt(u16);

    /// The first of this node's children, and the last, that is an element;
    /// the nearest element before and after it among its siblings; or null.
    pub fn firstElementChild(self: *const NodeBase) ?*NodeBase {
        return elementFrom(self.firstChild(), .next);
    }

    pub fn lastElementChild(self: *const NodeBase) ?*NodeBase {
        return elementFrom(self.lastChild(), .previous);
    }

    pub fn nextElementSibling(self: *const NodeBase) ?*NodeBase {
        return elementFrom(self.next_sibling, .next);
    }

    pub fn previousElementSibling(self: *const NodeBase) ?*NodeBase {
        return elementFrom(self.previousSibling(), .previous);
    }

    inline fn elementFrom(start: ?*NodeBase, comptime direction: enum { next, previous }) ?*NodeBase {
        var at = start;
        while (at) |node| : (at = if (direction == .next) node.next_sibling else node.previousSibling()) {
            if (node.node_type == ELEMENT_NODE) return node;
        }
        return null;
    }

    // ========================================================================
    // Common Node Operations
    // ========================================================================

    /// Get the root node (walk up to parent until we reach the root)
    /// DOM Spec: https://dom.spec.whatwg.org/#concept-tree-root
    pub fn getRoot(self: *NodeBase) *NodeBase {
        var current = self;
        while (current.parent_node) |parent| {
            current = parent;
        }
        return current;
    }

    /// Check if this node contains another node
    /// DOM Spec: https://dom.spec.whatwg.org/#dom-node-contains
    pub fn contains(self: *const NodeBase, other: ?*const NodeBase) bool {
        if (other == null) return false;
        const other_node = other.?;
        if (self == other_node) return true;

        var current = other_node.parent_node;
        while (current) |parent| {
            if (parent == self) return true;
            current = parent.parent_node;
        }
        return false;
    }

    /// Whether it is a Text node, as a CDATASection is one too (DOM 4.12).
    pub fn isText(self: *const NodeBase) bool {
        return self.node_type == TEXT_NODE or self.node_type == CDATA_SECTION_NODE;
    }

    /// Check if node is connected (root is a document)
    /// DOM Spec: https://dom.spec.whatwg.org/#connected
    pub fn isConnected(self: *const NodeBase) bool {
        var current = self;
        while (current.parent_node) |parent| {
            current = parent;
        }
        return current.node_type == DOCUMENT_NODE;
    }

    /// DOM "node document" (https://dom.spec.whatwg.org/#concept-node-document),
    /// as its own NodeBase: a Document's is itself, every other node's is the
    /// one it was given at creation and that only "adopt" changes
    /// (`documentBase`). Null before a node is given one, and for a document
    /// freed under its node.
    pub fn getNodeDocument(self: *NodeBase) ?*NodeBase {
        if (self.node_type == DOCUMENT_NODE) return self;
        return self.documentBase();
    }

    /// `getNodeDocument` for a Debug build's checks, which no test counts as a step's read (`document_reads`).
    pub fn nodeDocumentUncounted(self: *NodeBase) ?*NodeBase {
        return if (self.node_type == DOCUMENT_NODE) self else self.documentBaseUncounted();
    }

    /// `getNodeDocument` for a const node.
    pub fn getNodeDocumentConst(self: *const NodeBase) ?*const NodeBase {
        if (self.node_type == DOCUMENT_NODE) return self;
        return self.documentBase();
    }
};

/// A test's count of the times a node document was read from a node that names it
/// (`NodeBase.documentBase`): how often one change of the tree asks for what it was told already
/// (tests/dom/ins653_one_read_test.zig). It exists in test builds only: a build that is not a test
/// has neither the variable nor the add.
pub const document_reads = if (builtin.is_test) struct {
    // process-wide: a test build's pointer to the count its test owns, null but while that test's override lives (hook.zig restores it); no other build has it
    var counter: @import("hook.zig").Hook(?*u64) = .init(null);

    pub fn overrideForTest(count: *u64) @TypeOf(counter).Override {
        return counter.overrideForTest(count);
    }

    inline fn ran() void {
        if (counter.get()) |count| count.* += 1;
    }
} else struct {};

/// Where a node's NodeBase sits in its State block: in Node's embedded state,
/// which every node interface's State nests at offset 0. One number for all
/// of them - tests/dom/nm1_node_layout_pins_test.zig pins it over every node
/// interface (Zig alone promises neither part: the deep review's Z2).
pub const offset_in_state: usize = @offsetOf(interfaces.Node.State, "_embedded") +
    @offsetOf(@FieldType(interfaces.Node.State, "_embedded"), "base");

/// The NodeBase of the node whose State block starts at `state` - any level's
/// State of a node, since each starts at the block's first byte. Only for a
/// State the caller knows is a node's (an impl holding its own node's
/// state): nothing is checked.
pub fn ofState(state: *const anyopaque) callconv(hot) *NodeBase {
    return @ptrFromInt(@intFromPtr(state) + offset_in_state);
}

/// The NodeBase of the node `instance` is, while it stands: null once Node's
/// teardown released it (Node's own live bit, bit 0 of `NodeBase.live` -
/// Node's level is the root of a node's State chain, checked below). Only
/// for an instance the caller knows is a node in a live slot - its vtable's
/// `counted` is set (runtime.lifetime) and its slab stamp is not the dead
/// one: nothing is checked here. What dom.instance_bridge.getNodeBase
/// answers through Node's hook, for a caller that reads a node's field on a
/// hot path (EventTarget's listener list on every dispatch).
pub inline fn ofLiveNode(instance: *const runtime.Instance) ?*NodeBase {
    const base = ofState(instance.state);
    if (!base.stands()) return null;
    return base;
}

/// Node's own bit of `NodeBase.live`: runtime.OwnState gives a level the bit
/// of its depth from the chain's root, and Node's State is that root.
const node_level_live_bit: u8 = 1;

comptime {
    // Node's State nests no base State (its EventTarget level is absent:
    // lane nm3), which is what makes its level bit 0.
    std.debug.assert(@FieldType(interfaces.Node.State, "base") == void);
}

/// One entry of a node's registered observer list: the registered observer
/// (or transient registered observer), and the entries beside it. It never
/// moves while it is in the list: a block of the node's own, or in its
/// observer's.
pub const ObserverRegistration = struct {
    /// Null in the last.
    next: ?*ObserverRegistration = null,
    /// The one before; in the first, the last. The list needs nothing beside
    /// its entries then, and a node that is observed is its rare data's word
    /// (dom.node_rare_data.Holder): most have one entry and nothing else rare.
    previous: *ObserverRegistration = undefined,
    registered: RegisteredObserverType,
};

/// A walk of a node's registered observer list, head to tail. It reads each
/// entry's successor before handing the entry out, so the entry it handed out
/// last may be removed (NodeBase.removeRegisteredObserver) during the walk.
pub const RegisteredObserverIterator = struct {
    following: ?*ObserverRegistration,

    pub fn next(self: *RegisteredObserverIterator) ?*RegisteredObserverType {
        const record = self.following orelse return null;
        self.following = record.next;
        return &record.registered;
    }
};

// ============================================================================
// Tests
// ============================================================================
// NodeBase is tested via the concrete node types (Element, CharacterData, etc.)
// See tests/dom/ for comprehensive node hierarchy tests
