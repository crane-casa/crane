//! A node's rare data: the fields few nodes ever set, in ONE sparse block per
//! node (lane rare1 batch 1 for an element's fields; lane nm2 batch 2 for the
//! node's own; node-memory plan v2, B7).
//!
//! The block is the NODE's since lane nm2: its one word is NodeBase's `rare`
//! (this module's `Holder`), and the node-level fields - DOM 4.3's
//! registered observer list, the node name brand, a Text's slottable state -
//! are fields of it like any element field. A node kept two rare pointers
//! before: NodeBase's, to a fixed 104-byte NodeRareData, and an element's
//! own. Blink keeps one (`Node::data_`, whose sparse NodeRareData holds the
//! mutation observer data and the element's fields alike), WebKit one
//! (`m_rareDataWithBitfields`; ElementRareData extends NodeRareData). The
//! module was dom.element_rare_data until lane nm3 renamed it with its users.
//!
//! An element's part of the story, as lane rare1 wrote it:
//!
//! Lane perf3 D2 moved these fields out of every element into one fixed
//! struct made on first use (WebKit's ElementRareData shape): 312 bytes, a
//! 320-byte malloc block, made for ANY one field. On the framework pages
//! (tmp/redesign/nodedata/framework-pages.md, table C) 99.8% of the blocks
//! held exactly one field - element.style's object, which React reads for
//! every element with a `style` prop - so most of each block was empty.
//!
//! Blink went the other way on 2026-01-19 (0585db0568ea, 898e83f1fc06,
//! a40f7da2f043, 6005cb94a596, 8e96795b7d9d): its NodeRareData and
//! ElementRareDataVector became one sparse block, read here at chromium
//! 44274363dc1a (core/dom/node_rare_data.h, node_rare_data.cc,
//! rare_data_update.h):
//!
//! - fixed flags and a u64 presence bitmap (`fields_bitfield_`), then one
//!   4-byte slot per present field in AdditionalBytes, sorted by field id and
//!   found by `std::popcount(fields_bitfield_ & LowerFieldIdsMask(id))`
//!   (node_rare_data.h:716-764); capacity is implicit, the popcount rounded
//!   up to a power of two with a minimum of 2, since fields are never deleted
//!   (:719-728; a cleared field keeps its bit, node_rare_data.cc:108-113);
//! - a set at a power of two reallocates the block and moves the slots
//!   (node_rare_data.cc:72-106), so every Set*/Ensure* returns the new block
//!   ([[nodiscard]] RareDataUpdate, node_rare_data.h:127-132), which only
//!   `Node::data_` may keep (5518d421af00 .. a1a3cceafc6d, bug 555647730);
//! - every field is an object of its own, even a scalar (DataFieldWrapper,
//!   node_rare_data.h:652-664), so a grow moves only pointers;
//! - the 2026 bug was a pointer held across a grow: a field's constructor
//!   re-entered the block, the block grew, and the outer call wrote through
//!   the old one (601c5205e1d5, bug 574757964). The fix builds the field
//!   first and inserts it after (SetDisplayLockContext takes a built
//!   context, node_rare_data.cc:427-432).
//!
//! Crane's block is the same design in Zig (the zig review's Z8, MEASURED in
//! tmp/redesign/review/zig/bench/shapes/s04_rare.zig):
//!
//! - an 8-byte `extern struct` header (Z2: a block other code computes into
//!   has an explicit layout) - a 56-bit presence bitmap and 8 bits of flags that
//!   belong to present fields - then one 8-byte `Slot` per present field, in
//!   field order. Capacity is implicit too: 1, 3, 7, 15... slots, so the
//!   block is 16, 32, 64, 128 bytes, each a whole 16-byte malloc quantum.
//!   The field that nearly every element with rare data has costs no block:
//!   element.style's object, which the engine alone keeps, by one word (GitHub
//!   #764). Nor does the one that every custom element has, its definition
//!   (GitHub #951). While an element has nothing else, that word is in the
//!   place of the block's address (`Holder`); the first other field takes it
//!   into the block.
//! - Field order is use (Z8; framework-pages.md note 3): classList at bit 0
//!   and element.style's object at bit 1 need no popcount (LLVM folds bit 0 to nothing and
//!   bit 1 to an AND). classList's [SameObject] cache and the other
//!   family-wide ones left the generated State for this block in N1 (lane
//!   cg1): the generated getters reach them through dom.same_object_cache.
//! - A slot holds a pointer or a scalar, copied when the block grows. Every
//!   multi-word field is a block of its own that the slot points at (the
//!   Attr node list, the slottable state, the registry association, the
//!   element references, the is value's and nonce's bytes), so nothing a
//!   caller holds moves with the block.
//! - Nothing hands out a pointer into the block. Readers take the element's
//!   `Holder` by value and get each field by value (`get`, `keptGet`,
//!   `getBytes`); writers pass the `*Holder` itself - the element's own
//!   word, which `write` refreshes when the block moves (Blink's
//!   RareDataUpdate::RefreshNodeAndUnwrap). A value is built fully before it
//!   is inserted, and an insert reads the holder after the build, so a build
//!   that re-enters and adds fields (601c5205e1d5's shape) is safe. A field
//!   whose object must not be made unless it can be kept reserves its bits
//!   first (`keptReserve`): the write after the build is then in place and
//!   cannot fail.
//! - A cleared field keeps its bit and a zero slot, as Blink's do: setting it
//!   again never moves the block.
//!
//! The block and its own blocks are the element's: allocated from its
//! Browser's allocator (runtime.allocatorOf), counted in its Browser's DOM
//! memory while they live, and freed at both of the element's exits - its
//! deinit and its Browser's teardown sweep (docs/lessons/
//! architecture-an-element-alive-at-teardown-is-swept-not-deinitd.md).
//! Element owns the holder and supplies its address through the hook slot it
//! already installs for its ElementData (dom.element_data's
//! `rare_holder`). What each field means is its owner's: Element's fields
//! are written only by Element; element_internals and its flags only by
//! HTMLElement; an HTML element's style only by the ElementCSSInlineStyle
//! mixin's impl, and every includer's nonce only by the
//! HTMLOrSVGOrMathMLElement mixin's (HTMLElement's teardown releases an HTML
//! element's style and nonce; this module's `destroy` frees any element's
//! nonce bytes).
const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const builtin = @import("builtin");
const NodeBase = @import("node_base.zig").NodeBase;
const ObserverRegistration = @import("node_base.zig").ObserverRegistration;

const runtime = @import("runtime");
const engine = @import("engine");
const element_data = @import("element_data.zig");
const same_object = @import("same_object.zig");
const custom_elements = @import("custom_elements.zig");
const element_references = @import("element_references.zig");
const slot_helpers = @import("slot_helpers.zig");
const event_listener_list = @import("event_listener_list.zig");
const origin_record = @import("origin_record.zig");
const NameAnswers = @import("name_answers.zig").NameAnswers;
const Found = @import("live_collections.zig").Found;

/// The fields, one presence bit each, in the order of their use.
pub const Field = enum(u6) {
    // The objects that the engine alone keeps, with no instance
    // (webidl/codegen/held_results.zig "Kept objects", GitHub #764, #945):
    // each the hold (engine.TracedHold) of what an attribute answers the page's
    // script. Written by the engine at the attribute's first read, traced from
    // the node (dom.wrapper_tracing.keepsObject), ended with it
    // (`releaseKeptObjects`). Empty once the collector took the object, and its
    // place the next one's. They are `object_holds`, below.
    /// Element's classList (Blink's kClassList). A grid reads it 58,137 times in
    /// 20 screens: bit 0, no popcount.
    class_list_object = 0,
    /// ElementCSSInlineStyle's `style` (Blink's kCssomWrapper).
    style_object = 1,
    /// HTMLOrSVGOrMathMLElement's dataset (Blink's kDataset).
    dataset_object,
    /// Element's attributes (Blink's kAttributeMap).
    attributes_object,
    /// The one list that an element of its kind has beside those of every element:
    /// the relList of an HTML a, area, link or form and of an SVG a; the rows of a
    /// table or a section of one; a row's cells; the labels of a control. No
    /// element has two of them (codegen's held_results.zig asks the IDL). A word of
    /// the element's own in Blink (HTMLAnchorElement::rel_list_), or an entry of its
    /// NodeListsNodeData (CachedCollection of kTableRows, kTrCells, kLabelsNodeList).
    own_list_object,
    /// Element's part (Blink's kPart).
    part_object,
    /// Node's childNodes, of whatever kind of node (Blink's kNodeLists, as the next).
    child_nodes_object,
    /// The children of an element, a document or a fragment.
    children_object,
    /// The second list of an element that has two of its kind: a table's tBodies.
    /// The one of the nine that is never alone in the element's word.
    more_list_object,
    /// classList's DOMTokenList with an instance ([SameObject]): an isolated
    /// world's, and every reader's in an engine that keeps no
    /// `class_list_object`. The generated getter's cache
    /// (dom.same_object_cache's element accessors; lane cg1, N1).
    class_list,
    /// An HTML element's element.style CSSStyleProperties with an instance
    /// ([SameObject]), with its generation below: an isolated world's, and
    /// every reader's in an engine that keeps no `style_object`. Made by the
    /// ElementCSSInlineStyle mixin's impl, released by HTMLElement's teardown.
    style,
    /// The slab generation `class_list` had when the element kept it. Each
    /// child a wrapper owns has one (`Kept`).
    class_list_generation,
    style_generation,
    /// What the lists of `own_list_object` and `more_list_object` found, and in which
    /// state of the tree: made by the first read of a list that has something to look
    /// for (Blink's CollectionItemsCache, in the collection; WebKit's
    /// CollectionIndexCache). Blocks of their own. Written only by HTMLCollection and
    /// NodeList, whose lists of a table and of a control these are.
    found_list,
    found_more,
    /// Element: the NamedNodeMap of `attributes` with an instance, as
    /// `class_list` is a list with one, with the slab generation that proves at
    /// the element's teardown that it is still that map.
    named_node_map,
    named_node_map_generation,
    /// Element: its shadow root (Blink's kShadowRoot), a node its host holds
    /// (dom.shadow_hosts), with its generation.
    shadow_root,
    shadow_root_generation,
    /// Element: the Attr nodes script was handed, by name record (Blink's
    /// kAttrNodeList). A block of its own.
    attr_nodes,
    /// HTML: its custom element definition, retained.
    custom_element_definition,
    /// DOM: its custom element registry when that is not its node document's
    /// (Element's `registry_place` is `.rare`): traced from the element
    /// (Blink's kCustomElementRegistry). A block of its own.
    custom_element_registry,
    /// HTML: its is value (Blink's kIsValue). Bytes of their own.
    is_value,
    /// The element references of the reflected element attributes (Blink's
    /// kExplicitlySetElementsForAttr). A block of its own.
    references,
    /// DOM 4.2.2.2: the element as a slottable - made only for an element a
    /// slot assigns; readers that find none read dom.slot_helpers.unassigned
    /// (Blink's FlatTreeNodeData). A block of its own.
    slottable,
    /// HTMLOrSVGOrMathMLElement: HTML 2.5.6 [[CryptographicNonce]] of an
    /// HTML, SVG or MathML element (Blink's kNonce). Null is unused/removed;
    /// an explicitly empty value may accompany a nonempty attribute that
    /// must hide on connection. Bytes of their own, freed by `destroy`.
    nonce,
    /// HTMLElement: the ElementInternals attachInternals() made (Blink's
    /// kElementInternals).
    element_internals,
    element_internals_generation,

    // The generated [SameObject] getters' caches (lane cg1, N1: they left
    // every element's generated State, 8 bytes each). Each holds the object
    // its impl made, owned by the object's wrapper and traced from the
    // element (dom.same_object_cache): nothing here frees it. After rare1's
    // fields, by measured use (framework-pages.md table E: dataset on
    // load-app, none of the rest on any page).
    /// HTMLOrSVGOrMathMLElement's dataset DOMStringMap with an instance, as
    /// `class_list` is a list with one.
    dataset,
    dataset_generation,
    /// ParentNode's children HTMLCollection, of an element, a Document or a
    /// DocumentFragment (Blink's NodeListsNodeData).
    children,
    /// Element's part DOMTokenList (Blink's kPart).
    part,
    part_generation,
    /// ElementCSSInlineStyle's attributeStyleMap (Blink's kCssomMapWrapper).
    attribute_style_map,
    attribute_style_map_generation,
    /// ElementCSSInlineStyle's style object of an SVG or MathML element:
    /// the generated cache's, owned by its wrapper - never an HTML element's
    /// `style`, which the element keeps and frees whole.
    inline_style,
    inline_style_generation,
    /// SVGElement's className SVGAnimatedString.
    svg_class_name,
    svg_class_name_generation,
    /// HTMLHyperlinkElementUtils (HTML a and area, SVG a): the origin of its
    /// url's blob URL entry, which "set the url" captured
    /// (dom.hyperlink_url_origin) - the entry's environment's origin, an
    /// opaque one's identity imported, never the Blob. A reference of the
    /// element's own, released when the url changes and at the element's
    /// teardown (`releaseField`). Only elements whose href named a live blob
    /// URL have it.
    hyperlink_url_origin,

    // The node's own fields (lane nm2: NodeBase's fixed NodeRareData became
    // fields of this block). Any node may have them; an element's teardown
    // part leaves them to its NodeBase's (`releaseElementFields`).
    /// DOM 4.3: the node's registered observer list (Blink's
    /// kMutationObserverData), by its first entry: the entries link to each
    /// other, and the first names the last. An entry is a block of its own or
    /// its observer's, and stays where it is. Written only by NodeBase
    /// (`NodeBase.linkRegisteredObserver`).
    registered_observers,
    /// NodeBase's node name brand (`NodeBase.nodeName`), on the few nodes
    /// that have one. A block of its own. Written only by NodeBase.
    node_name,
    /// Node's childNodes NodeList ([SameObject]; Blink's and WebKit's
    /// NodeListsNodeData child node list): the generated getter's cache
    /// (dom.same_object_cache's node accessors), owned by its wrapper.
    /// Cleared when the list is freed before its node (dom.refcount's
    /// childNodesFreed), so the next read makes a new one.
    child_nodes,
    /// DOM 2.7: the node's event listener list - its event handlers'
    /// listeners among them - as the address of the list's one block
    /// (dom.event_listener_list.List is that address; lane nm3, plan v2 X2).
    /// It was a word of every node's State, null on nearly all of them.
    /// The slot is read and written by value (`NodeBase.eventListeners`,
    /// `setEventListeners`): the list's block moves when it grows, this
    /// block moves when IT grows, and nothing keeps a pointer to either
    /// across a call that can run script. What the listeners own (engine
    /// values, type copies) is EventTarget's to release, before the node's
    /// teardown frees this block (dom.event_handlers.releaseNodeListeners).
    /// Gecko keeps a node's listener manager in the node's slots the same
    /// way - its rare data: nsINode::nsSlots::mListenerManager, and directly
    /// in the slots word, tagged, while the node has no slots
    /// (nsINode::mSlotsOrListenerManager, dom/base/nsINode.h at
    /// mozilla-firefox/firefox main, read 2026-11-15). Blink and WebKit pay
    /// a word in every EventTarget instead: Blink a member
    /// (EventTarget::data_, core/dom/events/event_target.h), WebKit the
    /// weak-pointer control block the listener map lives in
    /// (WeakPtrImplWithEventTargetData, dom/EventTarget.h).
    event_listeners,
    /// DOM 4.2.1: the kept number of the node's children and the index of
    /// its cursor (dom.child_index.Index): made when script counts or
    /// indexes more than a few (Blink's CollectionIndexCache, in the list
    /// Blink's NodeListsNodeData holds). Written only by dom.child_index.
    child_index,
    /// The child that cursor is at: a child of this node, moved or cleared
    /// before the child is unlinked (NodeBase.unlinkChild), so never one
    /// that left. Written only by dom.child_index.
    child_cursor,
    /// The same two of the children that are elements, for `children` (DOM
    /// 4.2.6) and childElementCount.
    element_index,
    element_cursor,
    /// Where script's names were found among those, for `children.header` and
    /// `children.namedItem('header')`: made when a second name is asked for in
    /// one state of them (Blink's NamedItemCache, in the collection its
    /// NodeListsNodeData holds). A block of its own. Written only by
    /// HTMLCollection, whose lists of a node's children share it.
    child_names,
};

/// A node's name brand: borrowed bytes (a literal), or bytes the node owns.
pub const NodeName = struct {
    name: []const u8 = "",
    allocated: bool = false,
};

/// The fields whose slot is the hold of an object that the engine alone keeps.
/// Most elements ever get one of them and no other field, whose hold is then in
/// the element's own word (`Holder`): the word has room for the number of eight,
/// the first ones here.
pub const object_holds = lone_holds ++ [_]Field{.more_list_object};
pub const lone_holds = [_]Field{ .class_list_object, .style_object, .dataset_object, .attributes_object, .own_list_object, .part_object, .child_nodes_object, .children_object };

/// `field`'s place among `lone_holds`; null for any other field.
fn holdNumber(comptime field: Field) ?comptime_int {
    return comptime for (lone_holds, 0..) |hold, number| {
        if (hold == field) break number;
    } else null;
}

/// What each field's slot holds.
pub fn Value(comptime field: Field) type {
    return switch (field) {
        .class_list_object, .style_object, .dataset_object, .attributes_object, .own_list_object, .part_object, .child_nodes_object, .children_object, .more_list_object => *anyopaque,
        .found_list, .found_more => *Found,
        .class_list, .style, .named_node_map, .shadow_root, .element_internals => *runtime.Instance,
        .dataset, .children, .part, .attribute_style_map, .inline_style, .svg_class_name, .child_nodes => *runtime.Instance,
        .class_list_generation, .style_generation, .named_node_map_generation, .shadow_root_generation => u64,
        .element_internals_generation, .dataset_generation, .part_generation => u64,
        .attribute_style_map_generation, .inline_style_generation, .svg_class_name_generation => u64,
        .child_index, .element_index => u64,
        .child_cursor, .element_cursor => *NodeBase,
        .attr_nodes => *element_data.AttrNodeList,
        .custom_element_definition => *custom_elements.Definition,
        .custom_element_registry => *custom_elements.RegistryAssociation,
        .is_value, .nonce => *Bytes,
        .references => *element_references.State,
        .slottable => *slot_helpers.SlottableState,
        .registered_observers => *ObserverRegistration,
        .child_names => *NameAnswers,
        .hyperlink_url_origin => *origin_record.OriginRecord,
        .node_name => *NodeName,
        .event_listeners => *event_listener_list.Header,
    };
}

/// One field's storage: a pointer or a scalar, copied when the block grows.
pub const Slot = u64;

/// Flags of present fields (they never make a block of their own).
pub const Flags = packed struct(u8) {
    /// The element's wrapper draws an edge to its style object.
    style_traced: bool = false,
    /// The element draws an edge to its ElementInternals.
    internals_traced: bool = false,
    /// attachInternals() was called (it can be only once).
    internals_attached: bool = false,
    /// HTML's parser made the element from a token that had a
    /// duplicate-attribute parse error (CSP 6.7.3.1 "Is element
    /// nonceable?" step 3; Blink's Element::HasDuplicateAttribute). Set only
    /// on an element that has a block when the parser appends its
    /// attributes - one with a nonce has one (its `nonce` field), and the
    /// step only asks about an element with a nonce
    /// (dom.csp_violations.markParsedDuplicateAttribute).
    parsed_duplicate_attribute: bool = false,
    _unused: u4 = 0,
};
pub const Flag = enum { style_traced, internals_traced, internals_attached, parsed_duplicate_attribute };

/// A bit per `Field`.
pub const Present = u56;

/// The block's header; the slots follow it.
pub const Block = extern struct {
    head: Head = .{},

    /// One word: the slots follow it directly.
    const Head = packed struct(u64) {
        /// One bit per present `Field`.
        present: Present = 0,
        flags: Flags = .{},
    };

    fn slots(self: *Block) [*]Slot {
        return @ptrCast(@alignCast(@as([*]u8, @ptrCast(self)) + @sizeOf(Block)));
    }

    fn count(self: *const Block) u32 {
        return @popCount(self.head.present);
    }
};

comptime {
    // Every field has a bit of `present`. The slots follow the 8-byte header
    // directly, aligned.
    std.debug.assert(@typeInfo(Field).@"enum".field_names.len <= @bitSizeOf(Present));
    std.debug.assert(@sizeOf(Block) == 8 and @alignOf(Block) >= @alignOf(Slot));
}

/// The block's capacity for `n` present fields: the slots that fill it to a
/// power of two with the header (1, 3, 7, 15, 31), 0 for none.
pub fn capacityFor(n: u32) u32 {
    if (n == 0) return 0;
    return (@as(u32, 2) << @intCast(31 - @clz(n))) - 1;
}

/// The bytes of a block holding `n` fields, as asked of its allocator: 16,
/// 32, 64, 128 ...; 0 for none.
pub fn blockBytesFor(n: u32) usize {
    const capacity = capacityFor(n);
    if (capacity == 0) return 0;
    return @sizeOf(Block) + capacity * @sizeOf(Slot);
}

/// What the node keeps, in one word: its block, once a field was set. Or,
/// with no block, what the one field that most nodes ever get would have in
/// it, while the node has nothing else rare: one of `lone_holds`, of an
/// element whose `classList`, `style` or other such attribute script read; the
/// block of `event_listeners`, of a node that is listened to; the first of
/// `registered_observers`, of a node that is observed; or the
/// `custom_element_definition` of a custom element. Readers take the holder by
/// value; writers pass its address, and a write that makes or moves the block
/// updates it.
pub const Holder = extern struct {
    /// The block's address; or with `lone` that of what the one field has, and in
    /// its low bits which field that is (`markOf`); null for nothing. A pointer,
    /// null in a new element, and no number: a document makes most of its elements
    /// as copies of one, and only of a type whose fields say so of themselves
    /// (prepared_elements.nullsOf).
    word: ?*align(1) anyopaque = null,

    /// The word's sign: set beside an address that is no block's, and clear in a block's,
    /// as it is in every address of a process. So one question tells a block from the
    /// others and from nothing, is the word more than 0, where the child count of a parent,
    /// the `children` of an element and its listeners are each read through it.
    const lone: usize = 1 << (@bitSizeOf(usize) - 1);
    /// Beside an address that is no hold's.
    const no_hold: usize = 1;
    /// With `no_hold`: it is a definition's, or the first registered observer's; with both clear a listener list's. All
    /// three are clear in an address of any of them, which is aligned to a word at the least.
    const is_definition: usize = 2;
    const is_observer: usize = 4;
    const kind: usize = no_hold | is_definition | is_observer;
    /// Without `no_hold`: whose of `lone_holds` the hold is. Clear in its address, for a hold is a cell of
    /// two words (engines/v8 HoldCell), one after another from a place that is aligned to more
    /// (`setWord` asserts it).
    const whose: usize = 0b1110;

    comptime {
        std.debug.assert(lone_holds.len <= (whose >> 1) + 1);
        for (.{ custom_elements.Definition, event_listener_list.Header, ObserverRegistration }) |T| std.debug.assert(@alignOf(T) > kind);
    }

    /// What the word is beside the address of a value that stands alone in it, and the bits that say so.
    const Mark = struct { bits: usize, is: usize };

    /// The mark of `field`'s value; null for a field whose value never stands alone.
    fn markOf(comptime field: Field) ?Mark {
        if (holdNumber(field)) |number| return .{ .bits = lone | no_hold | whose, .is = lone | @as(usize, number) << 1 };
        return switch (field) {
            .event_listeners => .{ .bits = lone | kind, .is = lone | no_hold },
            .registered_observers => .{ .bits = lone | kind, .is = lone | no_hold | is_observer },
            .custom_element_definition => .{ .bits = lone | kind, .is = lone | no_hold | is_definition },
            else => null,
        };
    }

    /// The bit of each of `lone_holds`' fields, by its number.
    const hold_present = bits: {
        var all: [lone_holds.len]Present = undefined;
        for (lone_holds, &all) |field, *each| each.* = bit(field);
        break :bits all;
    };

    /// The address of `field`'s value when it is all that the holder has.
    inline fn loneOf(self: Holder, comptime field: Field) ?usize {
        const mark = comptime markOf(field).?;
        return if (self.address() & mark.bits == mark.is) self.address() - mark.is else null;
    }

    /// Whether the element has nothing rare: no block, and no hold.
    pub inline fn isEmpty(self: Holder) bool {
        return self.word == null;
    }

    pub fn address(self: Holder) callconv(hot) usize {
        return @intFromPtr(self.word);
    }

    /// Where what the word names lies, the block or what stands alone, for one who asks the processor for it: the
    /// marks are all in the low four bits, and without them the address is in the same line of the cache.
    pub inline fn placeOf(self: Holder) ?*const u8 {
        return @ptrFromInt(self.address() & ~(lone | no_hold | whose));
    }

    /// The block, or null.
    pub fn block(self: Holder) callconv(hot) ?*Block {
        if (@as(isize, @bitCast(self.address())) <= 0) return null;
        // Read as what `setBlock` wrote: a cast would ask its alignment each time.
        const Word = extern union { word: ?*align(1) anyopaque, block: ?*Block };
        return (Word{ .word = self.word }).block;
    }

    /// The hold of whichever of `lone_holds` is all that the element has, or null.
    inline fn loneHold(self: Holder) ?*anyopaque {
        return if (self.address() & (lone | no_hold) == lone) @ptrFromInt(self.address() & ~(lone | whose)) else null;
    }

    /// The definition of a custom element that has nothing else, or null.
    pub inline fn loneDefinition(self: Holder) ?*custom_elements.Definition {
        return @ptrFromInt(self.loneOf(.custom_element_definition) orelse return null);
    }

    /// `event_listeners` of a node with no block, or null.
    inline fn loneList(self: Holder) ?*event_listener_list.Header {
        return @ptrFromInt(self.loneOf(.event_listeners) orelse return null);
    }

    /// Whether a list - of listeners, or of registered observers - is all that there is.
    inline fn isList(self: Holder) bool {
        return self.address() & (lone | no_hold | is_definition) == lone | no_hold;
    }

    /// The word of a holder whose element has `definition` and nothing else.
    pub inline fn ofDefinition(definition: *custom_elements.Definition) Holder {
        return .{ .word = @ptrFromInt(@intFromPtr(definition) | comptime markOf(.custom_element_definition).?.is) };
    }

    /// The bit of the field whose value the word itself is, and what its slot
    /// in a block would have.
    const Alone = struct { present: Present = 0, value: Slot = 0 };

    fn alone(self: Holder) Alone {
        const word = self.address();
        if (self.loneHold()) |hold| return .{ .present = hold_present[(word & whose) >> 1], .value = @intFromPtr(hold) };
        inline for (.{ .event_listeners, .registered_observers, .custom_element_definition }) |field| {
            if (self.loneOf(field)) |value| return .{ .present = comptime bit(field), .value = value };
        }
        return .{};
    }

    /// Whether `field`'s value is, or with nothing in the holder would be, the
    /// holder's word itself: there is no block, and no other's value there.
    inline fn isWordOf(self: Holder, comptime field: Field) bool {
        const mark = (comptime markOf(field)) orelse return false;
        return self.isEmpty() or self.address() & mark.bits == mark.is;
    }

    /// `slot`, `field`'s value or 0, in the place of the block (`isWordOf`).
    fn setWord(self: *Holder, comptime field: Field, slot: Slot) void {
        const at: usize = @intCast(slot);
        const mark = comptime markOf(field).?;
        invariant.assert(at & mark.bits == 0 and self.isWordOf(field), @src());
        self.word = if (at == 0) null else @ptrFromInt(at | mark.is);
    }

    fn setBlock(self: *Holder, b: *Block) void {
        // The sign alone tells a block: what else its address has, as `whose` in a hold's word, is asked with it.
        invariant.assert(@intFromPtr(b) & lone == 0, @src());
        self.word = b;
    }

    /// The block's bytes as its allocator was asked for them; 0 for none.
    pub fn blockBytes(self: Holder) usize {
        const b = self.block() orelse return 0;
        return blockBytesFor(b.count());
    }

    /// How many fields have a bit in the block (cleared ones included).
    pub fn fieldCount(self: Holder) u32 {
        const b = self.block() orelse return 0;
        return b.count();
    }
};

/// The allocator the element's rare data comes from, its satellite allocator
/// (cage `.satellite` partition, defaulting to `allocator` for standalone
/// unit tests), and the DOM memory it is counted in (null: not counted - a
/// Browser-less fixture).
pub const Context = struct {
    allocator: std.mem.Allocator,
    satellite: ?std.mem.Allocator = null,
    memory: ?*runtime.gc.ExternalMemory = null,

    inline fn sat(self: Context) std.mem.Allocator {
        return self.satellite orelse self.allocator;
    }
};

/// `scope`'s allocator, satellite allocator, and DOM memory.
pub fn contextOfScope(scope: *runtime.BrowserScope, memory: ?*runtime.gc.ExternalMemory) Context {
    return .{
        .allocator = scope.allocator,
        .satellite = scope.satelliteAllocator(),
        .memory = memory,
    };
}

/// `element`'s Browser's allocator, satellite allocator, and DOM memory.
pub fn contextOf(element: *runtime.Instance) Context {
    const scope = runtime.BrowserScope.ofInstance(element);
    return contextOfScope(scope, &scope.dom_memory);
}

/// An owned byte string in one allocation: its u32 length, then its bytes.
/// 4-byte aligned (below pointer alignment), so page-chosen bytes (`is`,
/// `nonce`) route to the `.bytes` partition (allocator-hardening design 1.2
/// row 8).
pub const Bytes = extern struct {
    len: u32,

    /// The explicitly empty value, shared and never freed: setting one
    /// allocates nothing, as copying an empty slice never did (HTML 2.5.6's
    /// hidden nonce sets "" where an allocation may fail:
    /// tests/html/cn_nonce_slot_test.zig).
    const empty: Bytes = .{ .len = 0 };

    pub fn create(allocator: std.mem.Allocator, value: []const u8) error{OutOfMemory}!*Bytes {
        if (value.len == 0) return @constCast(&empty);
        const len = std.math.cast(u32, value.len) orelse return error.OutOfMemory;
        const memory = try allocator.alignedAlloc(u8, .of(Bytes), @sizeOf(Bytes) + value.len);
        const self: *Bytes = @ptrCast(memory.ptr);
        self.len = len;
        @memcpy(memory[@sizeOf(Bytes)..], value);
        return self;
    }

    pub fn slice(self: *const Bytes) []const u8 {
        const base: [*]const u8 = @ptrCast(self);
        return base[@sizeOf(Bytes)..][0..self.len];
    }

    pub fn destroy(self: *Bytes, allocator: std.mem.Allocator) void {
        if (self == &empty) return;
        const base: [*]align(@alignOf(Bytes)) u8 = @ptrCast(self);
        allocator.free(base[0 .. @sizeOf(Bytes) + self.len]);
    }
};

fn bit(comptime field: Field) Present {
    return @as(Present, 1) << @backingInt(field);
}

fn toSlot(comptime field: Field, value: ?Value(field)) Slot {
    if (comptime @typeInfo(Value(field)) == .pointer) return if (value) |v| @intFromPtr(v) else 0;
    return value orelse 0;
}

fn fromSlot(comptime field: Field, slot: Slot) ?Value(field) {
    if (comptime @typeInfo(Value(field)) == .pointer) return @ptrFromInt(@as(usize, @intCast(slot)));
    return slot;
}

/// The index of `field`'s slot in a block whose bits are `present`.
fn indexOf(present: Present, comptime field: Field) u32 {
    return @popCount(present & (bit(field) - 1));
}

// ============================================================================
// Reading: by value, never a pointer into the block
// ============================================================================

/// `field`'s value, or null when it has no bit or was cleared.
pub fn get(holder: Holder, comptime field: Field) ?Value(field) {
    if (comptime Holder.markOf(field) != null) if (holder.loneOf(field)) |value| return fromSlot(field, value);
    const b = holder.block() orelse return null;
    if (b.head.present & bit(field) == 0) return null;
    return fromSlot(field, b.slots()[indexOf(b.head.present, field)]);
}

/// Whether the block has `field` - which stays once it was put, removed (null) or not: one bit of
/// the block, no slot found (dom.node_steps asks it of every node a mutation reaches) - or the
/// holder's word is its value.
pub inline fn has(holder: Holder, comptime field: Field) bool {
    comptime std.debug.assert(holdNumber(field) == null);
    if (comptime Holder.markOf(field) != null) if (holder.loneOf(field) != null) return true;
    const b = holder.block() orelse return false;
    return b.head.present & bit(field) != 0;
}

/// A flag of a present field.
pub fn flag(holder: Holder, comptime which: Flag) bool {
    const b = holder.block() orelse return false;
    return @field(b.head.flags, @tagName(which));
}

/// A bytes field's value, borrowed until it is set or cleared.
pub fn getBytes(holder: Holder, comptime field: Field) ?[]const u8 {
    comptime std.debug.assert(Value(field) == *Bytes);
    const bytes = get(holder, field) orelse return null;
    return bytes.slice();
}

// ============================================================================
// Writing: through the element's holder
// ============================================================================

/// Write `values` to `fields`' slots, adding the bits of those that have
/// none. The one place a block is made or moves: when the new count passes
/// the capacity, a new block takes every slot, the holder is updated and the
/// old block freed. The holder is read here, after the caller built every
/// value. Nothing allocates when every field already has its bit, nor for a
/// field whose value the holder's word is alone (`Holder.isWordOf`), which the
/// first other field takes with it into the block.
fn write(ctx: Context, holder: *Holder, comptime fields: []const Field, values: [fields.len]Slot) error{OutOfMemory}!void {
    comptime var adding: Present = 0;
    inline for (fields) |field| adding |= comptime bit(field);
    if (comptime fields.len == 1) if (holder.isWordOf(fields[0])) return holder.setWord(fields[0], values[0]);
    const old = holder.block();
    const alone: Holder.Alone = if (old == null) holder.alone() else .{};
    const old_present: Present = if (old) |b| b.head.present else alone.present;
    const present = old_present | adding;
    if (old) |b| if (present == old_present or capacityFor(@popCount(present)) == capacityFor(@popCount(old_present))) {
        // In place: the slots above each new bit move up, from the top down.
        if (present != old_present) {
            const slots = b.slots();
            var from: u32 = @popCount(old_present);
            var bits = old_present;
            while (bits != 0) {
                const top: Present = @as(Present, 1) << @intCast(@bitSizeOf(Present) - 1 - @clz(bits));
                bits &= ~top;
                from -= 1;
                slots[@popCount(present & (top - 1))] = slots[from];
            }
            b.head.present = present;
        }
        inline for (fields, 0..) |field, i| b.slots()[indexOf(present, field)] = values[i];
        return;
    };
    // A new block: every old slot to its new index, then the new values.
    const bytes = blockBytesFor(@popCount(present));
    const memory = try ctx.sat().alignedAlloc(u8, .of(Block), bytes);
    const b: *Block = @ptrCast(memory.ptr);
    b.* = .{ .head = .{ .present = present, .flags = if (old) |o| o.head.flags else .{} } };
    const slots = b.slots();
    @memset(slots[0..capacityFor(@popCount(present))], 0);
    if (old) |o| {
        var from: u32 = 0;
        var bits = old_present;
        while (bits != 0) : (from += 1) {
            const low = bits & (0 -% bits);
            bits &= bits - 1;
            slots[@popCount(present & (low - 1))] = o.slots()[from];
        }
    } else if (alone.present != 0) slots[@popCount(present & (alone.present - 1))] = alone.value;
    inline for (fields, 0..) |field, i| slots[indexOf(present, field)] = values[i];
    if (ctx.memory) |m| m.add(bytes);
    holder.setBlock(b);
    if (old) |o| freeBlock(ctx, o);
}

fn freeBlock(ctx: Context, b: *Block) void {
    const bytes = blockBytesFor(b.count());
    const memory: [*]align(@alignOf(Block)) u8 = @ptrCast(b);
    ctx.sat().free(memory[0..bytes]);
    if (ctx.memory) |m| m.sub(bytes);
}

/// Set `field` (a pointer field). Null clears it (its bit stays), which never
/// allocates, nor does the hold of a style object or a definition alone; any
/// other value for a field without a bit may grow the block.
pub fn put(ctx: Context, holder: *Holder, comptime field: Field, value: ?Value(field)) error{OutOfMemory}!void {
    if (value == null) return clear(holder, field);
    try write(ctx, holder, &.{field}, .{toSlot(field, value)});
}

/// Give `field` its bit (a cleared field) before its value is made, so that
/// keeping the value after (`putReserved`) cannot fail. A holder with nothing
/// in it has the place of one whose value its word is alone (`Holder.isWordOf`)
/// already, for as long as no other field is put there meanwhile.
pub fn reserve(ctx: Context, holder: *Holder, comptime field: Field) error{OutOfMemory}!void {
    if (holder.isWordOf(field)) return;
    if (holder.block()) |b| if (b.head.present & bit(field) != 0) return;
    try write(ctx, holder, &.{field}, .{0});
}

/// `reserve` in `element`'s own holder, whose memory (`contextOf`) is looked up
/// only where a block is to be made or read.
pub inline fn reserveIn(element: *runtime.Instance, holder: *Holder, comptime field: Field) error{OutOfMemory}!void {
    if (holder.isWordOf(field)) return;
    return reserve(contextOf(element), holder, field);
}

/// Set a field `reserve` gave its bit, in place: never allocates.
pub fn putReserved(holder: *Holder, comptime field: Field, value: ?Value(field)) void {
    if (holder.isWordOf(field)) return holder.setWord(field, toSlot(field, value));
    const b = holder.block().?;
    invariant.assert(b.head.present & bit(field) != 0, @src());
    b.slots()[indexOf(b.head.present, field)] = toSlot(field, value);
}

/// Clear `field`, keeping its bit (Blink's SetFieldToNullIfExists): what its
/// value owned is the caller's.
pub fn clear(holder: *Holder, comptime field: Field) void {
    if (holder.isWordOf(field)) return holder.setWord(field, 0);
    const b = holder.block() orelse return;
    if (b.head.present & bit(field) == 0) return;
    b.slots()[indexOf(b.head.present, field)] = 0;
}

/// Set a flag of a present field: a flag never makes a block.
pub fn setFlag(holder: *Holder, comptime which: Flag, value: bool) void {
    const b = holder.block() orelse {
        invariant.assert(!value, @src());
        return;
    };
    @field(b.head.flags, @tagName(which)) = value;
}

/// `field`'s value, made now when it has none: `make(context)` builds it
/// fully, then it is inserted - the holder is read after `make`, so a `make`
/// that adds fields to the same element moves nothing under it (Blink
/// 601c5205e1d5). If the insert fails, `discard` gets the value back.
pub fn ensureWith(
    ctx: Context,
    holder: *Holder,
    comptime field: Field,
    context: anytype,
    comptime make: fn (@TypeOf(context)) error{OutOfMemory}!Value(field),
    comptime discard: ?fn (@TypeOf(context), Value(field)) void,
) error{OutOfMemory}!Value(field) {
    if (get(holder.*, field)) |existing| return existing;
    const value = try make(context);
    write(ctx, holder, &.{field}, .{toSlot(field, value)}) catch |err| {
        if (discard) |f| f(context, value);
        return err;
    };
    return value;
}

/// The fields that are blocks of their own: made empty by `ensureOwn`,
/// freed by `destroy`.
fn isOwnBlock(comptime field: Field) bool {
    return switch (field) {
        .attr_nodes, .custom_element_registry, .references, .slottable, .node_name, .child_names, .found_list, .found_more => true,
        else => false,
    };
}

/// A block-of-its-own field, made empty (`.{}`) when it has none. Its
/// address stays good while the element lives, whatever the rare block does.
pub fn ensureOwn(ctx: Context, holder: *Holder, comptime field: Field) error{OutOfMemory}!Value(field) {
    comptime std.debug.assert(isOwnBlock(field));
    if (get(holder.*, field)) |existing| return existing;
    const T = @typeInfo(Value(field)).pointer.child;
    const own = try ctx.sat().create(T);
    errdefer ctx.sat().destroy(own);
    own.* = .{};
    try write(ctx, holder, &.{field}, .{@intFromPtr(own)});
    if (ctx.memory) |m| m.add(@sizeOf(T));
    return own;
}

fn destroyOwn(ctx: Context, comptime field: Field, own: Value(field)) void {
    const T = @typeInfo(Value(field)).pointer.child;
    ctx.sat().destroy(own);
    if (ctx.memory) |m| m.sub(@sizeOf(T));
}

/// Set a bytes field to a copy of `value` (an explicitly empty one too).
/// The copy is made first; the old bytes are freed after.
pub fn putBytes(ctx: Context, holder: *Holder, comptime field: Field, value: []const u8) error{OutOfMemory}!void {
    comptime std.debug.assert(Value(field) == *Bytes);
    const copy = try Bytes.create(ctx.allocator, value);
    errdefer copy.destroy(ctx.allocator);
    const old = get(holder.*, field);
    try write(ctx, holder, &.{field}, .{@intFromPtr(copy)});
    if (old) |bytes| bytes.destroy(ctx.allocator);
}

/// Clear a bytes field and free its bytes.
pub fn clearBytes(ctx: Context, holder: *Holder, comptime field: Field) void {
    const old = get(holder.*, field) orelse return;
    clear(holder, field);
    old.destroy(ctx.allocator);
}

/// Take a bytes field's value out, leaving it cleared (its bit stays): the
/// caller owns the bytes until `restoreBytes` gives them back.
pub fn takeBytes(holder: *Holder, comptime field: Field) ?*Bytes {
    const old = get(holder.*, field) orelse return null;
    clear(holder, field);
    return old;
}

/// Give back what `takeBytes` took, freeing whatever was set since. The bit
/// is still there, so this never allocates.
pub fn restoreBytes(ctx: Context, holder: *Holder, comptime field: Field, saved: *Bytes) void {
    if (get(holder.*, field)) |since| since.destroy(ctx.allocator);
    const b = holder.block().?;
    invariant.assert(b.head.present & bit(field) != 0, @src());
    b.slots()[indexOf(b.head.present, field)] = @intFromPtr(saved);
}

// ============================================================================
// Kept children: an object made once and handed out as the same object
// ============================================================================

/// The children an element keeps with their generations: dom.same_object's
/// KeptChild, as slots (a pointer and a generation) and a flag.
///
/// A child is its wrapper's: the wrapper cache of the realm it was wrapped in
/// frees it once the wrapper is collected - never while the element's wrapper
/// lives, an edge sees to that - or when that realm ends, which the element, a
/// node, can outlive. So a kept child is read through its generation
/// (`keptGet`): the next read makes another.
pub const Kept = enum { style, named_node_map, shadow_root, class_list, element_internals, dataset, part, attribute_style_map, inline_style, svg_class_name };

/// The kept child whose pointer `field` holds, or null for a field that is
/// none: the live collections (`children`, `child_nodes`) hold their node and
/// clear their slot as they are freed (same_object_cache.collectionFreed).
pub fn keptOf(comptime field: Field) ?Kept {
    for (@typeInfo(Kept).@"enum".field_names) |name| {
        const kept = @field(Kept, name);
        if (keptPointer(kept) == field) return kept;
    }
    return null;
}

fn keptPointer(comptime kept: Kept) Field {
    return @field(Field, @tagName(kept));
}

fn keptGeneration(comptime kept: Kept) Field {
    return @field(Field, @tagName(kept) ++ "_generation");
}

fn keptTraced(comptime kept: Kept) ?Flag {
    return switch (kept) {
        .style => .style_traced,
        .element_internals => .internals_traced,
        else => null,
    };
}

/// The child the element made, or null before it made one, after its
/// release, and once something else freed it (KeptChild.get).
pub fn keptGet(holder: Holder, comptime kept: Kept) ?*runtime.Instance {
    // A shadow root is a node its host holds: only the host's end lets it go.
    if (comptime kept == .shadow_root) return get(holder, .shadow_root);
    const link = keptLink(holder, kept) orelse return null;
    return if (link.isLive()) link.instance else null;
}

/// The child with the generation it had when it was made.
pub fn keptLink(holder: Holder, comptime kept: Kept) ?same_object.Link {
    const child = get(holder, keptPointer(kept)) orelse return null;
    return .{ .instance = child, .generation = get(holder, keptGeneration(kept)) orelse 0 };
}

/// Give the child's slots their bits before it is made, so that keeping it
/// after (`keptSet`) cannot fail: a child must not exist unless it can be
/// kept.
pub fn keptReserve(ctx: Context, holder: *Holder, comptime kept: Kept) error{OutOfMemory}!void {
    if (holder.block()) |b| if (b.head.present & bit(keptPointer(kept)) != 0) return;
    try write(ctx, holder, &.{ keptPointer(kept), keptGeneration(kept) }, .{ 0, 0 });
}

/// `child` was just made and its slots reserved: the element keeps it here,
/// and only here. Never allocates.
pub fn keptSet(holder: *Holder, comptime kept: Kept, child: *runtime.Instance) void {
    const b = holder.block().?;
    invariant.assert(b.head.present & bit(keptPointer(kept)) != 0, @src());
    b.slots()[indexOf(b.head.present, keptPointer(kept))] = @intFromPtr(child);
    b.slots()[indexOf(b.head.present, keptGeneration(kept))] = runtime.SlabAllocator.generationOf(child);
    if (comptime keptTraced(kept)) |traced| setFlag(holder, traced, false);
}

/// `child` was just made: keep it, reserving its slots now if need be.
pub fn keptMade(ctx: Context, holder: *Holder, comptime kept: Kept, child: *runtime.Instance) error{OutOfMemory}!void {
    try keptReserve(ctx, holder, kept);
    keptSet(holder, kept, child);
}

/// The member a handed-out kept child hangs from on its element's wrapper -
/// its IDL attribute's name - for `keptHandOut` and `keptEndHandOut` alike.
fn keptSlot(comptime kept: Kept) engine.TracedSlot {
    return switch (kept) {
        .style => .{ .name = "style" },
        else => @compileError(@tagName(kept) ++ "'s edge is drawn where it is made (dom.same_object_cache; HTMLElement's attachInternals)"),
    };
}

/// `child` is going out - to script, or to a native reader (editing reads
/// element.style): the element keeps it, in its member (`keptSlot`), for as
/// long as the element's wrapper lives. Once per child made
/// (KeptChild.handOut). An element with no wrapper yet has no member to
/// hang it from: the engine then holds the child's wrapper strongly until
/// the element gets one (engine.traceChildChecked), and the element's deinit
/// ends that hold (`keptEndHandOut`). Fails when the edge could not be drawn
/// (lane traceerr1), with the flag left clear: the caller does not hand the
/// child out, and the next hand-out tries again (KeptChild.handOut).
pub fn keptHandOut(holder: *Holder, comptime kept: Kept, owner: *runtime.Instance, child: *runtime.Instance) engine.Error!void {
    // A child handed out with an edge has a traced flag (named_node_map has none).
    const traced: Flag = comptime keptTraced(kept).?;
    if (flag(holder.*, traced)) return;
    try engine.traceChildChecked(owner, child, keptSlot(kept));
    // Read again: the trace may have run anything.
    setFlag(holder, traced, true);
}

/// The element is going - its deinit, never its Browser's exit sweep, which
/// runs after the engine is gone - and its kept child was handed out: end
/// the edge the hand-out drew. On an element with a wrapper the edge dies
/// with the wrapper, and this finds nothing; on one script never wrapped (a
/// native read: editing's typing-style reads of element.style made one per
/// element until they read the inline block natively) the engine still
/// holds the child's wrapper strongly, waiting for the element's, and only
/// engine.forgetTracedChild lets it go - as HTMLElement's deinit ends its
/// ElementInternals' wait. Without it the child's wrapper, and the storage
/// runtime.gc.releaseOwned leaves to that wrapper, outlived the element to
/// its realm's end: one CSSStyleProperties per element edit4's delete-join
/// row read, past the undo history's bound (lane mem1, gc_bench
/// --live-types: 11,003 alive after 16,000 joins with 5,003 HTML elements
/// alive). Safe in any teardown, the collector's included
/// (engine.forgetTracedChild). Before `keptRelease` / `keptReleaseOwned`,
/// which clear the traced flag.
pub fn keptEndHandOut(holder: Holder, comptime kept: Kept, owner: *runtime.Instance) void {
    const traced: Flag = comptime keptTraced(kept) orelse @compileError("a kept child with no traced flag draws no edge here");
    if (!flag(holder, traced)) return;
    engine.forgetTracedChild(owner, keptSlot(kept));
}

/// The element is going: its child, if it is still the object it made, is
/// severed from it (KeptChild.release); the slots are cleared.
pub fn keptRelease(holder: *Holder, comptime kept: Kept, sever: *const fn (*runtime.Instance) void) void {
    const link = keptLink(holder.*, kept) orelse return;
    keptClear(holder, kept);
    if (link.isLive()) sever(link.instance);
}

/// The element is going, and its child - if it is still the object it
/// made - goes WHOLE with it (KeptChild.releaseOwned, runtime.gc.releaseOwned).
pub fn keptReleaseOwned(holder: *Holder, comptime kept: Kept) void {
    const link = keptLink(holder.*, kept) orelse return;
    keptClear(holder, kept);
    if (link.isLive()) runtime.gc.releaseOwned(link.instance);
}

fn keptClear(holder: *Holder, comptime kept: Kept) void {
    clear(holder, keptPointer(kept));
    clear(holder, keptGeneration(kept));
    if (comptime keptTraced(kept)) |traced| if (holder.block() != null) setFlag(holder, traced, false);
}

// ============================================================================
// Teardown
// ============================================================================

/// The node's own fields: what an element's teardown part leaves in the
/// block (`releaseElementFields`) for its NodeBase's (`destroy`).
fn isNodeField(comptime field: Field) bool {
    return switch (field) {
        .registered_observers, .node_name, .child_nodes, .child_nodes_object, .event_listeners, .child_index, .child_cursor, .element_index, .element_cursor, .child_names => true,
        else => false,
    };
}

/// The presence bits of every field that is not the node's own.
const element_fields_mask: Present = blk: {
    var mask: Present = 0;
    for (@typeInfo(Field).@"enum".field_names) |name| {
        const field = @field(Field, name);
        if (!isNodeField(field)) mask |= bit(field);
    }
    break :blk mask;
};

/// Whether the block has a bit for any field but the node's own: whether an
/// element's teardown part has anything to do (`releaseElementFields`).
pub fn hasElementFields(holder: Holder) bool {
    const b = holder.block() orelse return !holder.isEmpty() and !holder.isList();
    return b.head.present & element_fields_mask != 0;
}

/// Free what one field's slot still owns (a block of its own, bytes of its
/// own) and clear the slot. A field whose value another owner frees (an
/// object its wrapper owns, the definition, the generations) is only cleared.
fn releaseField(ctx: Context, holder: *Holder, comptime field: Field) void {
    const value = get(holder.*, field) orelse return;
    switch (field) {
        .attr_nodes, .references => {
            value.deinit(ctx.allocator);
            destroyOwn(ctx, field, value);
        },
        .slottable, .custom_element_registry => destroyOwn(ctx, field, value),
        .is_value, .nonce => value.destroy(ctx.allocator),
        // The element's own reference (dom.hyperlink_url_origin.setTheUrl).
        .hyperlink_url_origin => value.release(),
        // The node's teardown released every entry first
        // (dom.observer_registrations.releaseList).
        .registered_observers => invariant.assert(false, @src()),
        .node_name => {
            if (value.allocated) ctx.allocator.free(value.name);
            destroyOwn(ctx, field, value);
        },
        .child_names => {
            value.deinit(ctx.allocator);
            destroyOwn(ctx, field, value);
        },
        .found_list, .found_more => {
            if (ctx.memory) |memory| memory.sub(value.outsideBytes());
            value.deinit(ctx.allocator);
            destroyOwn(ctx, field, value);
        },
        .class_list_object, .style_object, .dataset_object, .attributes_object, .own_list_object, .part_object, .child_nodes_object, .children_object, .more_list_object => {
            // The node's teardown ended the hold first (`releaseKeptObjects`):
            // what an engine keeps is not this step's to release. One still
            // here is that step skipped: a bug in every build's tests.
            if (builtin.mode == .debug) @panic("a node's rare data is freed with the hold of an object still in it that the engine alone keeps (dom.node_rare_data.releaseKeptObjects must run first)");
        },
        .event_listeners => {
            // The node's teardown had EventTarget release the list first
            // (dom.event_handlers.releaseNodeListeners): what a listener
            // owns - an engine value - is not this module's to release. A
            // list still here is that step skipped: a bug in every build's
            // tests (Debug), and elsewhere the block at least goes back.
            if (builtin.mode == .debug) @panic("a node's rare block is freed with its event listener list still in it (dom.event_handlers.releaseNodeListeners must run first)");
            var list: event_listener_list.List = .{ .header = value };
            list.deinit(ctx.sat());
        },
        else => {},
    }
    clear(holder, field);
}

/// The node is going, at either of its exits: the holds of the objects the
/// engine keeps for it alone end (`object_holds`; engine.TracedHold, which an
/// owner that outlives its agent ends all the same). An element's teardown asks
/// for it before `releaseElementFields`, and every node's before `destroy`. A
/// step of its own, because it is the one that needs an engine to link with.
pub fn releaseKeptObjects(holder: *Holder) void {
    const b = holder.block() orelse {
        const hold = holder.loneHold() orelse return;
        holder.* = .{};
        return (engine.TracedHold{ .handle = hold }).release();
    };
    if (b.head.present & object_holds_mask == 0) return;
    inline for (object_holds) |field| if (get(holder.*, field)) |hold| {
        clear(holder, field);
        (engine.TracedHold{ .handle = hold }).release();
    };
}

/// The presence bits of `object_holds`.
const object_holds_mask: Present = mask: {
    var mask: Present = 0;
    for (object_holds) |field| mask |= bit(field);
    break :mask mask;
};

/// `releaseField` of what a holder without a block has of an element's: a definition, or a hold, which ended first.
fn releaseLone(ctx: Context, holder: *Holder) void {
    inline for (lone_holds ++ [_]Field{.custom_element_definition}) |field| releaseField(ctx, holder, field);
}

/// An element's teardown part (Element's `end`, at both of its exits), once
/// each owner let go of what its fields refer to (the Attr nodes, the
/// NamedNodeMap, the shadow root, the style objects, the internals, the
/// definition, the registry's edge): free what the element's fields still
/// own - their own blocks (the Attr node list's storage, the slottable
/// state, the registry association, the element references) and the is
/// value's and nonce's bytes - and clear every one of them and the flags,
/// so they read as never set. The block stays: it is the node's, with the
/// node's own fields in it, and its NodeBase's teardown frees it
/// (`destroy`; the destruction chain runs Element's part before Node's).
pub fn releaseElementFields(ctx: Context, holder: *Holder) void {
    const b = holder.block() orelse return releaseLone(ctx, holder);
    inline for (comptime @typeInfo(Field).@"enum".field_names) |name| {
        const field = comptime @field(Field, name);
        if (comptime !isNodeField(field)) releaseField(ctx, holder, field);
    }
    b.head.flags = .{};
}

/// The node's teardown (NodeBase.deinitRareData), after its registered
/// observers were released: free the block and everything a field still
/// owns - the node's own fields, and an element's too where no element part
/// ran before it (a block used on its own).
pub fn destroy(ctx: Context, holder: *Holder) void {
    const b = holder.block() orelse {
        releaseField(ctx, holder, .event_listeners);
        releaseField(ctx, holder, .registered_observers);
        return releaseLone(ctx, holder);
    };
    inline for (comptime @typeInfo(Field).@"enum".field_names) |name| releaseField(ctx, holder, comptime @field(Field, name));
    holder.* = .{};
    freeBlock(ctx, b);
}

/// Whether nothing is to end with `holder`: it has nothing, or no block and the
/// hold of an object that the collector took. Script read the style or the class
/// list of an element and let both go, as a page does with nearly each element it
/// writes one to. A block is never spent: it was made for some other field, or
/// for a second object. Nor is a list of listeners, or a definition, which counts
/// its elements.
pub inline fn isSpent(holder: Holder) bool {
    if (holder.isEmpty()) return true;
    return (engine.TracedHold{ .handle = holder.loneHold() orelse return false }).isEmpty();
}

/// Whether a node's listeners are all that `holder` has.
pub inline fn hasListenersAlone(holder: Holder) bool {
    return holder.loneList() != null;
}

/// Whether a node's listeners, or its registered observers, are all that `holder` has.
pub inline fn hasListAlone(holder: Holder) bool {
    return holder.isList();
}

/// Whether a node with `holder` is freed the plain way, by its rare data (dom.plain_teardown): nothing is to end with it, or its
/// listeners alone or its registered observers alone, which that free releases.
pub inline fn endsPlainly(holder: Holder) bool {
    return hasListAlone(holder) or isSpent(holder);
}

/// The block of an element that has a shadow root and nothing else beside it.
const host_alone: u64 = @bitCast(Block.Head{ .present = bit(.shadow_root) | bit(.shadow_root_generation) });

/// Whether `holder` is a shadow host's whose shadow root is all it holds.
pub inline fn holdsShadowRootAlone(holder: Holder) bool {
    const b = holder.block() orelse return false;
    return @as(u64, @bitCast(b.head)) == host_alone;
}

/// The shadow root of a host went before the host (dom.plain_teardown Slice.freeShadowRoot): its place reads as never set,
/// and the block goes when it held nothing else, which leaves the host an element like another.
pub fn shadowRootGone(ctx: Context, holder: *Holder) void {
    const alone = holdsShadowRootAlone(holder.*);
    keptClear(holder, .shadow_root);
    if (!alone) return;
    const b = holder.block().?;
    holder.* = .{};
    freeBlock(ctx, b);
}

/// What the lists of a node leave in its block (`childNodes`, `children`, and the two that its kind of element has): the places of those with an
/// instance, empty once they went; the number of its children with a cursor among them (dom.child_index), and where their names were found; what the
/// other two found. And the holds of the objects that have no instance.
const of_lists: Present = bit(.child_nodes) | bit(.children) | bit(.child_index) | bit(.child_cursor) | bit(.element_index) | bit(.element_cursor) |
    bit(.child_names) | bit(.found_list) | bit(.found_more) | object_holds_mask;

/// Whether the block of a node that is about to be freed has nothing but what lists of its own made, none of which is left, and holds of objects
/// that the collector took: script asked a copy for its `childNodes`, a row for its `cells`, and dropped it. The block can go by itself
/// (`dropListsBlock`), and the node is one like another then.
pub fn holdsListsAlone(holder: Holder) bool {
    const b = holder.block() orelse return false;
    if (b.head.present & ~of_lists != 0 or @as(u8, @bitCast(b.head.flags)) != 0) return false;
    if (get(holder, .child_nodes) != null or get(holder, .children) != null) return false;
    if (b.head.present & object_holds_mask == 0) return true;
    inline for (object_holds) |field| if (get(holder, field)) |hold| if (!(engine.TracedHold{ .handle = hold }).isEmpty()) return false;
    return true;
}

/// The block of `holdsListsAlone` goes, whose holds have ended (`releaseKeptObjects`).
pub fn dropListsBlock(ctx: Context, holder: *Holder) void {
    const b = holder.block().?;
    invariant.assert(b.head.present & ~of_lists == 0, @src());
    inline for (.{ .child_names, .found_list, .found_more }) |field| releaseField(ctx, holder, field);
    holder.* = .{};
    freeBlock(ctx, b);
}

/// What the node-level fields hold of their Browser's DOM memory in blocks
/// of their own (the node name's record) - dom.tree_teardown's sum for a
/// dying tree. The sparse block
/// itself is not in it: an element's fields share it, and that sum has
/// never counted an element's rare block (it is a floor).
pub fn nodeFieldsOwnBytes(holder: Holder) usize {
    var bytes: usize = 0;
    if (get(holder, .node_name) != null) bytes += @sizeOf(NodeName);
    if (get(holder, .child_names) != null) bytes += @sizeOf(NameAnswers);
    return bytes;
}

// ============================================================================
// Through the element (Element's hook)
// ============================================================================

/// What Element hands this module for one element: the address of its rare
/// data's holder - its NodeBase's `rare` word (lane nm2) - and of click()'s in-progress
/// flag (HTMLElement's: HTML click() steps 2-5), a bit of the element's byte
/// in its NodeBase (dom.NodeBase.ElementBits; lane nm1) - both good for the
/// element's life. The flag is the one bool that would make a block on its
/// own; Blink and WebKit keep it out of the element too (the elements
/// dispatching a simulated click: Blink EventDispatcher::
/// DispatchSimulatedClick, WebKit simulateClick).
pub const Access = struct {
    holder: *Holder,
    click_in_progress: NodeBase.ClickInProgress,
};

pub const Error = error{ OutOfMemory, InvalidStateError };

/// `element`'s access, or null for an instance that is no element.
pub fn access(element: *runtime.Instance) ?Access {
    return element_data.rareHolderOf(element);
}

/// `element`'s holder by value (empty for none, or for no element): a
/// reader's path, which never allocates.
pub fn of(element: *runtime.Instance) Holder {
    const a = access(element) orelse return .{};
    return a.holder.*;
}

// ============================================================================
// Tests
// ============================================================================

test "capacity fills the block to a power of two with the header" {
    try std.testing.expectEqual(@as(u32, 0), capacityFor(0));
    try std.testing.expectEqual(@as(u32, 1), capacityFor(1));
    try std.testing.expectEqual(@as(u32, 3), capacityFor(2));
    try std.testing.expectEqual(@as(u32, 3), capacityFor(3));
    try std.testing.expectEqual(@as(u32, 7), capacityFor(4));
    try std.testing.expectEqual(@as(u32, 15), capacityFor(15));
    try std.testing.expectEqual(@as(u32, 31), capacityFor(16));
    try std.testing.expectEqual(@as(usize, 16), blockBytesFor(1));
    try std.testing.expectEqual(@as(usize, 32), blockBytesFor(3));
}

test "fields inserted out of order land at their popcount index and survive every grow and shift" {
    const allocator = std.testing.allocator;
    var memory: runtime.gc.ExternalMemory = .{};
    const ctx: Context = .{ .allocator = allocator, .memory = &memory };
    var holder: Holder = .{};
    defer destroy(ctx, &holder);
    var words: [3]u64 align(16) = @splat(0);
    const a: *runtime.Instance = @ptrCast(&words[0]);
    const b: *runtime.Instance = @ptrCast(&words[1]);
    const c: *runtime.Instance = @ptrCast(&words[2]);

    // The highest first, then lower ones: each insert shifts what is above.
    try put(ctx, &holder, .element_internals, a);
    try std.testing.expectEqual(@as(usize, 16), holder.blockBytes());
    try putBytes(ctx, &holder, .nonce, "n");
    try put(ctx, &holder, .style, b);
    try put(ctx, &holder, .shadow_root, c);
    try std.testing.expectEqual(@as(usize, 64), holder.blockBytes());
    try std.testing.expectEqual(holder.blockBytes(), memory.live);
    try std.testing.expect(get(holder, .element_internals).? == a);
    try std.testing.expect(get(holder, .style).? == b);
    try std.testing.expect(get(holder, .shadow_root).? == c);
    try std.testing.expectEqualStrings("n", getBytes(holder, .nonce).?);
    try std.testing.expect(get(holder, .named_node_map) == null);

    // A cleared field keeps its bit and reads null; setting it again moves nothing.
    const block = holder.word;
    try put(ctx, &holder, .style, null);
    try std.testing.expect(get(holder, .style) == null);
    try put(ctx, &holder, .style, c);
    try std.testing.expect(holder.word == block and get(holder, .style).? == c);

    // The flags are the block's and travel with it.
    setFlag(&holder, .internals_attached, true);
    try put(ctx, &holder, .element_internals, b);
    try std.testing.expect(flag(holder, .internals_attached));
}

test "an explicitly empty bytes value allocates nothing once its field has a bit" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const ctx: Context = .{ .allocator = failing.allocator() };
    var holder: Holder = .{};
    defer destroy(ctx, &holder);
    try putBytes(ctx, &holder, .nonce, "n");
    failing.fail_index = failing.alloc_index;
    try putBytes(ctx, &holder, .nonce, "");
    try std.testing.expectEqualStrings("", getBytes(holder, .nonce).?);
    try std.testing.expectError(error.OutOfMemory, putBytes(ctx, &holder, .nonce, "x"));
    try std.testing.expectEqualStrings("", getBytes(holder, .nonce).?);
}
