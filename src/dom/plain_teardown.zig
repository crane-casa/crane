//! Freeing a node whose teardown has nothing to do (lane parse2, GitHub #680): what a tree's
//! teardown (dom.tree_teardown) runs for a node in place of its destruction chain, when the
//! node's type AND the node itself say that every step of that chain would change nothing but
//! what every node of the type holds.
//!
//! A cloned list, a parsed fragment, a replaced innerHTML, an element made and looked at once:
//! nearly every node script drops was never listened to and never observed. Its chain ran all the
//! same - a deinit per interface level, each finding its own State in the ancestry to see that it
//! holds nothing, the engine asked about a wrapper that never was, four counters moved by one -
//! about 1,260 instructions of a node that owns a name and a handful of attributes.
//!
//! TWO QUESTIONS, both answered "no" unless something says "yes":
//!
//! - THE TYPE (`Plain`, VTable.plain_teardown): every level of its State chain declares what its
//!   own teardown does (`Level`). One level that says nothing, and the type has none.
//! - THE NODE (`refusedBy`), by its own words, never by a table outside it. Each fact that gives
//!   a node something more to end leaves a mark in one of five words, and a node with any mark
//!   goes through its chain:
//!     `slot`   - its slab slot's lifecycle flags. An engine object is bound to it in some realm
//!                or world, or its teardown has begun. One that was bound and is gone left
//!                nothing (below).
//!     `rare`   - its rare block: an Attr node, a shadow root, a custom element definition. Not
//!                its event listeners, or its registered observers, where it has nothing rare
//!                beside them (dom.node_rare_data.hasListAlone), which are its content, as its
//!                attributes are; nor the hold of an object that the engine alone kept for it -
//!                its style, class list, attributes, data set or a list of its children - and
//!                the collector took (dom.node_rare_data.isSpent): it ends with the node.
//!     `counts` - its references and its subtree's: a live range's boundary, an undelivered
//!                mutation record, any native holder.
//!     `flags`  - its eight flag bytes: a custom element state other than "uncustomized" and "undefined", a
//!                shadow host, a level's state made on first use (a table's `rows`), its place in
//!                the reference counting, an intersection or a resize observer's target.
//!     `object` - on a type that keeps one in its State, the object a [SameObject] attribute
//!                answers (an a's relList), once something read it; or a level's state made on
//!                first use in a block of its own (a button's validity).
//!
//! A NODE THAT HAD A WRAPPER (GitHub #650) goes this way like any other once the wrapper is gone:
//! no more can be true of it than of a node script never reached, or a word says so. What the full
//! teardown does for a node, step by step, and what makes a step matter for one that was wrapped:
//!     its wrapper is severed (engine.platformObjectDestroyed): a wrapper holds a counted reference,
//!       the main world's in the node's slot and every other world's alike - `counts`; and the flags
//!       of `slot` say that none is bound now;
//!     a pending-activity keep's root goes: the keep holds the wrapper, so again `counts`;
//!     intersection and resize observers are told their target went (dom.intersection_targets):
//!       they hold it weakly, and only script gives them one - `flags`, a mark its own
//!       (NodeBase.TracesHeld.observed), a count of those that observe it;
//!     mutation observers registered on it, and transient ones: in the rare block - `rare`;
//!     its event listeners and event handlers: `rare`, or its content (`releaseContent`);
//!     its custom element reactions are cancelled: its flags say one was ever enqueued - `flags`. A custom element that none was
//!       enqueued for lets go of its definition and is an element like another (`customPlainOf`, GitHub #951);
//!     its scoped registry, its shadow root's back link, its element references, the edges of its
//!       NamedNodeMap, inline style and ElementInternals objects: `rare`;
//!     the object of a [SameObject] attribute in its State: `object`;
//!     its document's counts, the Browser's nodes and bytes, its content, its storage: here.
//! Nothing else is told. A live range, a node iterator's reference, the top layer, a mutation
//! record, a computed style hold the node by a count (`counts`), and what names it weakly - an
//! animation's target, the focused area, a slot's manual assignment, DevTools' node ids - compares
//! its slab generation, for either way of freeing it.
//!
//! What such a node does hold is released here as its chain releases it - an element's name,
//! attributes and style state, a CharacterData node's text - and its storage goes back at once,
//! for no engine object reaches its slot. Its document's count of referencing nodes, the
//! Browser's count of live nodes and its DOM memory move once a `Slice`, not once a node.
//!
//! The browsers: WebKit's Node::~Node and Gecko's nsINode::LastRelease test the same kind of
//! flags in place of a call per feature (`hasRareData`, `hasEventTargetData`,
//! `isUncustomizedCustomElement`; NODE_HAS_LISTENERMANAGER, HasProperties), and Blink's collector
//! runs no destructor at all for a type that declares no need of one. Crane asks once for the
//! whole chain, because its levels are asked at compile time.
//!
//! A DEBUG BUILD CHECKS EVERY PLAIN FREE (`audit`): once the node's own content is released it
//! runs the whole destruction chain, compares everything the chain can reach with what a plain
//! free assumes, puts it back and frees the node the plain way. A level that comes to own
//! something, or a fact with no mark in those words, stops the first test that frees such a node.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");
const node_base = @import("node_base.zig");
const NodeBase = node_base.NodeBase;
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");
const character_data = @import("character_data.zig");
const custom_elements = @import("custom_elements.zig");
const ElementData = @import("element_data.zig").ElementData;
const rare_data = @import("node_rare_data.zig");
const element_name = @import("element_name.zig");
const ElementStyle = @import("style/root.zig").ElementStyle;
const instance_bridge = @import("instance_bridge.zig");
const refcount = @import("refcount.zig");
const refcount_audit = @import("refcount_audit.zig");
const tree_helpers = @import("tree_helpers.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");

const SlabAllocator = runtime.SlabAllocator;

/// What one level of a node type's State chain does in its own teardown: its impl's InternalState
/// declares it (`pub const plain_teardown`, runtime.plainTeardownOf). A level whose teardown does
/// anything not named here declares nothing, and no type with that level is plain.
pub const Level = union(enum) {
    /// Nothing: no field of the level's state owns anything, whatever the node went through.
    nothing,
    /// Nothing while its state is not made. The level makes it on first use: in the State (a
    /// table's `rows`), so that its live bit is clear on every other node, or in a block of its own
    /// (a button's validity), so that its pointer to one is null.
    nothing_until_made,
    /// The same, and a state that was made can keep what its Browser's figure (runtime.BrowserScope.dom_memory) has beside the
    /// node and loses with it: an img's picture that nothing else holds. This says how many bytes, of a node whose tree is
    /// weighed (dom.tree_teardown `measureUpTo`): inside the collector's pause, so it reads and does nothing else.
    counted_when_made: *const fn (instance: *const runtime.Instance) usize,
    /// As `nothing_until_made`, and a state that was made is ended by this, the level's own teardown, with nothing of the chain beside it, where
    /// the engine has no part in it: false, and nothing done, where it has. A text that script gave a control, or that it checked
    /// one, is no reason to run the chain of a whole element.
    ended_by: *const fn (instance: *runtime.Instance) bool,
    /// HTMLTemplateElement's: the same, of a state that is there for its contents, which goes when they do. They go before it, with
    /// what is in them (`Slice.intoContents`).
    contents: ContentsFields,
    /// Nothing while a word of its state is 0, which stands this many bytes from the state's start: a level whose state is
    /// made with the node, and which owns nothing before something writes that word (a slot's lists).
    nothing_until_marked: usize,
    /// Node's: what `Slice` and the node's words cover, and what an object that the engine kept for the node left it.
    node: NodeFields,
    /// CharacterData's: the text in the leaf word goes.
    text,
    /// Element's: its name record, its attribute list and its style state go.
    element: ElementFields,
    /// DocumentFragment's: nothing. A template's contents are not freed so while their template has them: their flags say
    /// that they are hosted.
    fragment,
    /// Attr's: its name and its value go, while it is no element's. One that is says so by a word of its state.
    attribute: AttributeFields,
    /// ShadowRoot's: its tree scope's maps and its slots' index go, and nothing else while it holds nothing else
    /// (`ShadowFields`). It is freed so with its host alone (`Slice.freeShadowRoot`): its flags are no node's (`Plain.flags`).
    shadow_root: ShadowFields,

    pub const Composed = Plain;

    /// Whether a new node of the type has no state of the level's yet.
    pub fn madeLater(comptime self: Level) bool {
        return switch (self) {
            .nothing_until_made, .counted_when_made, .ended_by, .contents => true,
            else => false,
        };
    }

    /// `runtime.plainTeardownOf`'s: the teardown of a State chain whose levels declare `levels`,
    /// base first. Null for a chain that is no node's, for a node that is none of an element, character
    /// data and a fragment, for one with a level that makes a block of its own with the node, and for a
    /// shadow root with more words than its two (its children, its style sheets).
    pub fn compose(comptime levels: []const Level, comptime shape: runtime.PlainTeardownShape) ?Plain {
        comptime {
            var node_level: ?usize = null;
            var node_fields: NodeFields = undefined;
            var content: ?Plain.Content = null;
            // The live bits a node of the type has from its construction to its teardown.
            var live: u8 = 0;
            // The words of its State that are null in a new node and until something asks for what they name.
            var asked: []const usize = shape.objects;
            var ends: ?*const fn (instance: *runtime.Instance) bool = null;
            var ends_live: u8 = 0;
            var contents: ContentsFields = .{};
            var beside: ?*const fn (instance: *const runtime.Instance) usize = null;
            for (levels, shape.blocks, 0..) |level, block, i| {
                if (block) |at| {
                    if (!level.madeLater()) return null;
                    asked = asked ++ [_]usize{at};
                }
                switch (level) {
                    .nothing, .nothing_until_made => {},
                    .counted_when_made => |of| {
                        if (beside != null) @compileError("dom.plain_teardown: two levels of one type each count what they keep beside the node");
                        beside = of;
                    },
                    .ended_by => |end| {
                        if (ends != null) @compileError("dom.plain_teardown: two levels of one type each end their own state");
                        ends = end;
                        if (shape.kept[i]) ends_live = @as(u8, 1) << @intCast(i - (node_level orelse return null));
                    },
                    .contents => |fields| contents = fields.from((shape.states[i] orelse return null) - node_base.offset_in_state, i - (node_level orelse return null)),
                    .nothing_until_marked => |word| asked = asked ++ [_]usize{(shape.states[i] orelse return null) + word},
                    .node => |fields| {
                        node_level = i;
                        node_fields = fields;
                    },
                    .text => content = .text,
                    .element => |fields| content = .{ .element = fields },
                    .fragment => content = .fragment,
                    .attribute => |fields| {
                        const at = shape.states[i] orelse return null;
                        content = .{ .attribute = fields.from(at - node_base.offset_in_state) };
                        asked = asked ++ [_]usize{at + fields.element};
                    },
                    .shadow_root => |fields| content = .{ .shadow_root = fields.from((shape.states[i] orelse return null) - node_base.offset_in_state) },
                }
                const above = i - (node_level orelse continue);
                if (shape.kept[i] and !level.madeLater()) live |= @as(u8, 1) << @intCast(above);
            }
            if (node_level == null) return null;
            const what = content orelse return null;
            if (what == .shadow_root and asked.len > 2) return null;
            // Two have a word of their own in `Plain`. An SVG element's others, `transform` and a rect's `x`, are a list.
            const own_words = @min(asked.len, 2);
            var others: [asked.len - own_words]u32 = undefined;
            for (asked[own_words..], &others) |at, *other| other.* = at - node_base.offset_in_state;
            const more = others;
            // The audit keeps a copy of the State on its stack.
            if (shape.size > max_state_bytes) @compileError(std.fmt.comptimePrint("a plain node type's State is {d} bytes: raise dom.plain_teardown.max_state_bytes", .{shape.size}));
            return .{
                .content = what,
                .release_kept = node_fields.release_kept,
                .storage_bytes = SlabAllocator.nodeBytes(shape.size, shape.alignment),
                .object = if (asked.len == 0) 0 else asked[0] - node_base.offset_in_state,
                .second = if (own_words < 2) 0 else asked[1] - node_base.offset_in_state,
                .more = &more,
                .ends = ends,
                .ends_live = ends_live,
                .contents = contents,
                .beside = beside,
                .flags = @bitCast(Flags{
                    .live = live,
                    .child_facts = if (what == .text) a_leaf else 0,
                    .element = if (what == .element) uncustomized else 0,
                    .rc_flags = if (what == .shadow_root) hosted_and_foreign else 0,
                }),
            };
        }
    }
};

/// What Node's level says of every node.
pub const NodeFields = struct {
    /// dom.node_rare_data.releaseKeptObjects, which only a module that links an
    /// engine may name.
    release_kept: *const fn (holder: *rare_data.Holder) void,
};

/// Where an element keeps what its teardown releases, in bytes from its NodeBase: Element's own
/// offsets, which its impl computes from its own types.
pub const ElementFields = struct {
    /// Its ElementData: the name record and the attribute list.
    data: usize,
    /// Its `?*ElementStyle`.
    style: usize,
};

/// Where an Attr keeps what its teardown lets go of, both counted in its Browser's tables, and what says that it is an element's: in
/// bytes from its level's state, as its impl declares them, and from its NodeBase in a `Plain`.
pub const AttributeFields = struct {
    /// Its attribute_names.NameId.
    name: usize,
    /// Its attribute_values.ValueId.
    value: usize,
    /// Its `?*runtime.Instance`, null while it is no element's.
    element: usize,

    fn from(comptime self: AttributeFields, comptime state: usize) AttributeFields {
        return .{ .name = state + self.name, .value = state + self.value, .element = state + self.element };
    }

    pub inline fn nameOf(self: *const AttributeFields, node: *const NodeBase) *attribute_names.NameId {
        return @ptrFromInt(@intFromPtr(node) + self.name);
    }

    pub inline fn valueOf(self: *const AttributeFields, node: *const NodeBase) *attribute_values.ValueId {
        return @ptrFromInt(@intFromPtr(node) + self.value);
    }
};

/// Where a shadow root keeps what its own teardown ends: in bytes from its level's state, as its impl declares them, and from its
/// NodeBase in a `Plain`.
pub const ShadowFields = struct {
    /// Its tree scope's maps (tree_ordered_map.Maps), which end before its tree goes, since they name elements by their
    /// addresses, and with it where it has none.
    maps: usize,
    /// The first slots of its tree (slot_helpers.RootSlots): memory, which goes with it.
    slots: usize,
    /// The three that are for its destruction chain to end once they hold something: its adopted style sheets, the edge to a
    /// custom element registry that its document does not keep, and its StyleSheetList.
    adopted: usize,
    registry: usize,
    sheets: usize,

    fn from(comptime self: ShadowFields, comptime state: usize) ShadowFields {
        var fields = self;
        for (@typeInfo(ShadowFields).@"struct".field_names) |name| @field(fields, name) += state;
        return fields;
    }

    inline fn at(self: *const ShadowFields, node: *const NodeBase, comptime T: type, comptime name: []const u8) *T {
        return @ptrFromInt(@intFromPtr(node) + @field(self, name));
    }

    /// Whether `shadow` holds none of the three.
    fn holdNothing(self: *const ShadowFields, shadow: *const NodeBase) bool {
        return self.at(shadow, @import("style/adopted.zig").AdoptedSheets, "adopted").records.capacity == 0 and
            !self.at(shadow, custom_elements.RegistryAssociation, "registry").traced and
            self.at(shadow, @import("same_object.zig").KeptChild, "sheets").link == null;
    }
};

/// A node type's plain teardown (VTable.plain_teardown).
pub const Plain = struct {
    content: Content,
    /// `NodeFields.release_kept`.
    release_kept: *const fn (holder: *rare_data.Holder) void,
    /// What the node's storage counts for in its Browser's DOM memory
    /// (instance_bridge.storageBytes).
    storage_bytes: usize,
    /// Where the type keeps the object its [SameObject] attribute answers, or the pointer to a
    /// level's state made on first use in a block of its own, or the word a level says by that it
    /// owns something, in bytes from the NodeBase; 0 for a type that keeps none of them.
    object: usize,
    /// As `object`, of a type that has two: a shadow root's, a form's (its relList and its own state), and an SVG element's that keeps
    /// several (`Level.compose`). 0 for any other.
    second: usize,
    /// As `object`, those beyond the first two, of an SVG element's; none where `second` is 0.
    more: []const u32,
    /// What ends the state that one of these words points at, or that is in the node's State (`Level.ended_by`), of a type that has
    /// such a level; and that one's live bit, 0 of a state in a block of its own.
    ends: ?*const fn (instance: *runtime.Instance) bool,
    ends_live: u8,
    /// A template's (`Level.contents`), nothing of any other type.
    contents: ContentsFields,
    /// What the node's figure has beside it (`Level.counted_when_made`), of a type that has such a level.
    beside: ?*const fn (instance: *const runtime.Instance) usize,
    /// What the node's flag bytes read, under `flags_mask`. A shadow root's say that it has its host and is a detached tree of
    /// its document's, which no node is: so nothing that goes by itself, with its wrapper or its tree, is taken for one that may
    /// go (`plainOf`), while its host stands or once that has gone. Its host's end asks for it, and for more
    /// (`hostedPlainOf`).
    flags: u64,

    pub const Content = union(enum) { text, element: ElementFields, fragment, attribute: AttributeFields, shadow_root: ShadowFields };

    /// `instance`'s type's, or null.
    pub inline fn of(instance: *const runtime.Instance) ?*const Plain {
        return @ptrCast(@alignCast(instance.vtable.plain_teardown orelse return null));
    }

    /// Whether `node`, of the type, keeps the object of its [SameObject] attribute, or has made the state that is made on
    /// first use, or owns something: a pointer to either, or that word, is no longer 0.
    inline fn keepsObject(self: *const Plain, node: *const NodeBase) bool {
        if (self.object == 0) return false;
        return isSet(node, self.object) or (self.second != 0 and (isSet(node, self.second) or for (self.more) |at| {
            if (isSet(node, at)) break true;
        } else false));
    }

    inline fn isSet(node: *const NodeBase, at: usize) bool {
        return @as(*const ?*anyopaque, @ptrFromInt(@intFromPtr(node) + at)).* != null;
    }
};

/// Where a template keeps its contents, in bytes from its state's start as its impl says them, from its NodeBase once composed.
pub const ContentsFields = struct {
    /// `?*runtime.Instance`, and its slab generation when they were made.
    pointer: usize = 0,
    generation: usize = 0,
    /// The live bit (NodeBase.live) of the state they are in; 0 for a type that has none.
    live: u8 = 0,

    fn from(comptime self: ContentsFields, comptime at: usize, comptime above: usize) ContentsFields {
        return .{ .pointer = at + self.pointer, .generation = at + self.generation, .live = 1 << above };
    }

    /// The contents of `node`, a template, or null while it has none.
    fn of(self: *const ContentsFields, node: *const NodeBase) ?*runtime.Instance {
        if (self.live == 0 or node.live & self.live == 0) return null;
        const pointer: *const ?*runtime.Instance = @ptrFromInt(@intFromPtr(node) + self.pointer);
        const generation: *const u64 = @ptrFromInt(@intFromPtr(node) + self.generation);
        const contents = pointer.* orelse return null;
        return if (SlabAllocator.generationOf(contents) == generation.*) contents else null;
    }

    /// `node`, a template, has none from here on.
    fn gone(self: *const ContentsFields, node: *NodeBase) void {
        const pointer: *?*runtime.Instance = @ptrFromInt(@intFromPtr(node) + self.pointer);
        pointer.* = null;
        node.live &= ~self.live;
    }
};

const max_state_bytes = 512;

/// The eight flag bytes of a NodeBase, read as one word.
const Flags = packed struct(u64) {
    node_type: u8 = 0,
    live: u8 = 0,
    is_connected: u8 = 0,
    is_shadow_host: u8 = 0,
    traces_held: u8 = 0,
    rc_flags: u8 = 0,
    element: u8 = 0,
    child_facts: u8 = 0,

    comptime {
        isWordOf(Flags, "node_type");
    }
};

/// `Packed` is the word of a NodeBase that starts with its field `first`: each of
/// its fields is the NodeBase's of that name, at the same place.
fn isWordOf(comptime Packed: type, comptime first: []const u8) void {
    if (builtin.cpu.arch.endian() != .little) @compileError("dom.plain_teardown reads a NodeBase's fields as the bits of one little-endian word");
    const start = @offsetOf(NodeBase, first);
    if (start % @alignOf(u64) != 0) @compileError("NodeBase." ++ first ++ " starts no aligned word");
    for (@typeInfo(Packed).@"struct".field_names) |name| {
        if (@offsetOf(NodeBase, name) * 8 != start * 8 + @bitOffsetOf(Packed, name) or @sizeOf(@FieldType(NodeBase, name)) != @sizeOf(@FieldType(Packed, name)))
            @compileError("NodeBase." ++ name ++ " is not where dom.plain_teardown reads it");
    }
}

/// An element that is no custom element, its registry its node document's or none: its state is "uncustomized", or "undefined" - of a valid custom
/// element name that nobody has defined (DOM "create an element" step 6), and nothing else sets it apart, for its `is` value, if it has one,
/// is in its rare block. The one bit that is the difference is not asked (`undefined_or_not`).
const uncustomized: u8 = @bitCast(NodeBase.ElementBits{ .custom_element_state = @backingInt(custom_elements.State.undefined) });
const undefined_or_not: u8 = uncustomized ^ @as(u8, @bitCast(NodeBase.ElementBits{ .custom_element_state = @backingInt(custom_elements.State.uncustomized) }));

comptime {
    if (@popCount(undefined_or_not) != 1) @compileError("dom.custom_elements.State moved: dom.plain_teardown leaves the one bit between \"undefined\" and \"uncustomized\" out");
    for (@typeInfo(custom_elements.State).@"enum".field_names, @typeInfo(custom_elements.State).@"enum".field_values) |name, value| {
        const state: u8 = @bitCast(NodeBase.ElementBits{ .custom_element_state = @intCast(value) });
        const is_either = std.mem.eql(u8, name, "undefined") or std.mem.eql(u8, name, "uncustomized");
        if ((state & ~undefined_or_not == uncustomized) != is_either) @compileError("dom.custom_elements.State moved: \"" ++ name ++ "\" reads as a state it is not");
    }
}

/// What sets a custom element apart from another in its flags: its state. A reaction of its was never enqueued: that is a flag of its own.
const customized: u64 = @bitCast(Flags{ .element = (uncustomized ^ @as(u8, @bitCast(NodeBase.ElementBits{ .custom_element_state = @backingInt(custom_elements.State.custom) }))) & ~undefined_or_not });

/// A node whose first-child word is its own data's.
const a_leaf: u8 = @bitCast(NodeBase.ChildFacts{ .leaf = true });

/// The bits of the flag bytes that say how a node is freed. Not asked: its node type (its type
/// answers), whether it was connected (nothing in a teardown reads it), and what the wrapper walk
/// and the engine's wrap ask it (`traces_held`: the values behind those bits are in the rare
/// block) - but whether an observer observes it is asked. Nor what is known of its children beside
/// that it can have any, or which of the two unremarkable places an element's registry is in, or states an element that is no custom
/// element's.
const flags_mask: u64 = @bitCast(Flags{
    .live = 0xff,
    .traces_held = @bitCast(NodeBase.TracesHeld{ .observed = std.math.maxInt(@FieldType(NodeBase.TracesHeld, "observed")) }),
    .is_shadow_host = 0xff,
    .rc_flags = 0xff,
    .element = ~(@as(u8, @bitCast(NodeBase.ElementBits{ .registry_place = .node_document })) | undefined_or_not),
    .child_facts = a_leaf,
});

/// The mark a detached tree's root carries (its document counts it): its own to lose.
const foreign_root: u64 = @bitCast(Flags{ .rc_flags = @bitCast(NodeBase.RcFlags{ .foreign = true, .creator = false }) });
const root_mask: u64 = flags_mask & ~foreign_root;

/// The marks of a shadow root in `Plain.flags`; the one it has while it has its host is the first alone.
const hosted_and_foreign: u8 = @bitCast(NodeBase.RcFlags{ .hosted = true, .foreign = true, .creator = false });

/// The mark of a template's contents while they are that.
const a_hosted: u64 = @bitCast(Flags{ .rc_flags = @bitCast(NodeBase.RcFlags{ .hosted = true, .creator = false }) });

/// The mark of a shadow host, which goes when its shadow root goes before it.
const a_host: u64 = @bitCast(Flags{ .is_shadow_host = 1 });

comptime {
    // The one bit of `registry_place` left out of the mask is node_document's alone.
    if (@backingInt(custom_elements.RegistryPlace.none) != 0 or @backingInt(custom_elements.RegistryPlace.node_document) != 1 or @backingInt(custom_elements.RegistryPlace.rare) != 2)
        @compileError("dom.custom_elements.RegistryPlace moved: dom.plain_teardown leaves one of its bits out");
}

/// `rc` and `subtree_holds`, read as one word.
const Counts = packed struct(u64) {
    rc: u32,
    subtree_holds: u32,

    comptime {
        isWordOf(Counts, "rc");
    }
};

/// The counts of a node that is a whole tree and that one reference holds: no parent, nothing held
/// below it.
const lone_counts: u64 = @bitCast(Counts{ .rc = NodeBase.rc_one, .subtree_holds = 1 });

/// The counts of a template that is a whole tree, and that nothing holds but what holds its contents.
const counts_of_contents_alone: u64 = @bitCast(Counts{ .rc = 0, .subtree_holds = 1 });

/// Everything of the counts but the parent bit: no reference on the node, no held node below it.
const counts_mask: u64 = @bitCast(Counts{ .rc = ~@as(u32, NodeBase.rc_parent_bit), .subtree_holds = std.math.maxInt(u32) });

inline fn flagsOf(node: *const NodeBase) u64 {
    return @as(*const u64, @ptrCast(@alignCast(&node.node_type))).*;
}

inline fn countsOf(node: *const NodeBase) u64 {
    return @as(*const u64, @ptrCast(@alignCast(&node.rc))).*;
}

inline fn setCounts(node: *NodeBase, counts: u64) void {
    @as(*u64, @ptrCast(@alignCast(&node.rc))).* = counts;
}

/// The lifecycle flags of a slot whose node had a wrapper, in whatever realm or world, and has none
/// now (runtime.instance_lifecycle.markWrapperGone).
const wrapper_gone: u8 = @bitCast(runtime.instance_lifecycle.LifecycleFlags{ .wrapped = true, .wrapper_gone = true });

/// Whether the lifecycle flags of a node's slot leave its teardown nothing to do.
inline fn nothingBound(flags: u8) bool {
    return flags == 0 or flags == wrapper_gone;
}

/// What decides how a node is freed: its type and its own words.
pub const Word = enum { type, slot, rare, counts, flags, object };
pub const Words = std.EnumSet(Word);

/// The words that send `node` through its destruction chain: none for a node freed the plain way, and the flags alone for a
/// shadow root that goes so with its host (`Plain.flags`). The one check, spelled out - `plainOf` is it, run together - for the
/// tests and the Debug check of every free.
pub fn refusedBy(node: *const NodeBase) Words {
    var words: Words = .empty;
    const instance = node.registeredInstance() orelse return .initOne(.type);
    if (Plain.of(instance)) |plain| {
        const mask = if (node.parent_node == null) root_mask else flags_mask;
        if (flagsOf(node) & mask != plain.flags) words.insert(.flags);
        if (plain.keepsObject(node)) words.insert(.object);
    } else words.insert(.type);
    if (!nothingBound(SlabAllocator.lifecycleBitsOf(instance))) words.insert(.slot);
    if (!rare_data.endsPlainly(node.rare)) words.insert(.rare);
    if (countsOf(node) & counts_mask != 0) words.insert(.counts);
    return words;
}

/// `refusedBy` in one: how `node` is freed when nothing refuses it.
inline fn plainOf(node: *const NodeBase, instance: *const runtime.Instance, comptime mask: u64) ?*const Plain {
    const plain = Plain.of(instance) orelse return null;
    if (flagsOf(node) & mask != plain.flags) return null;
    return if (hasNothingElse(node, instance, plain)) plain else null;
}

/// All that `refusedBy` asks but the flags.
inline fn hasNothingElse(node: *const NodeBase, instance: *const runtime.Instance, plain: *const Plain) bool {
    if (plain.keepsObject(node)) return false;
    if (!rare_data.endsPlainly(node.rare)) return false;
    if (countsOf(node) & counts_mask != 0) return false;
    return nothingBound(SlabAllocator.lifecycleBitsOf(instance));
}

/// How `node`, a custom element that is a detached tree of its own, is freed when its definition is all that sets it apart from an
/// element that goes the plain way (GitHub #951): the definition is let go of first (`definitionGoes`), as Element's own teardown
/// does, and it is an element like another from there on. Null for any other: one that a reaction was ever enqueued for, or that has
/// listeners, a shadow root, an is value or ElementInternals, whose rare data has a block.
fn customPlainOf(node: *const NodeBase, instance: *const runtime.Instance) ?*const Plain {
    if (node.rare.loneDefinition() == null) return null;
    const plain = Plain.of(instance) orelse return null;
    if (flagsOf(node) & root_mask != plain.flags ^ customized or plain.keepsObject(node)) return null;
    return if (countsOf(node) & counts_mask == 0 and nothingBound(SlabAllocator.lifecycleBitsOf(instance))) plain else null;
}

fn definitionGoes(node: *NodeBase) void {
    const definition = node.rare.loneDefinition().?;
    node.rare = .{};
    node.element.setCustomElementState(.uncustomized);
    definition.deinit();
}

/// How `shadow`, a shadow root whose host goes with it, is freed when nothing hangs from it but its tree, which goes before it,
/// and its slots' index. Null for any other.
fn hostedPlainOf(shadow: *const NodeBase) ?*const Plain {
    const instance = shadow.registeredInstance() orelse return null;
    const plain = Plain.of(instance) orelse return null;
    const fields = switch (plain.content) {
        .shadow_root => |*fields| fields,
        else => return null,
    };
    if (flagsOf(shadow) & flags_mask != plain.flags & ~foreign_root or !hasNothingElse(shadow, instance, plain)) return null;
    return if (fields.holdNothing(shadow)) plain else null;
}

/// Whether `host`, a shadow host and the root of a tree nobody holds, is freed the plain way with its shadow root
/// (`Slice.freeShadowRoot`): nothing else hangs from either. Asked before the first of its tree goes.
fn isPlainHost(host: *NodeBase, instance: *const runtime.Instance) bool {
    const plain = Plain.of(instance) orelse return false;
    if (flagsOf(host) & root_mask != plain.flags | a_host or plain.keepsObject(host) or !rare_data.holdsShadowRootAlone(host.rare)) return false;
    if (countsOf(host) & counts_mask != 0 or !nothingBound(SlabAllocator.lifecycleBitsOf(instance))) return false;
    return hostedPlainOf(tree_helpers.shadowRootForHost(host) orelse return false) != null;
}

/// Whether `node` is an element as its type's construction and "create an element" leave it: the root of a detached tree
/// its creator alone holds, with no child, no attribute and no style, and nothing of it anywhere but in its State. A copy
/// of that State is another one like it (dom.prepared_elements).
pub fn isAsMade(node: *const NodeBase) bool {
    // An interned name counts its elements; a static one is every element's (dom.element_name).
    const name = nameOfNew(node, 0) orelse return false;
    return node.rare.isEmpty() and name.is_static;
}

/// `isAsMade` for an element of a name that has no static record - none of HTML's, SVG's and MathML's: a copy counts in its record.
pub fn isAsNamed(node: *const NodeBase) bool {
    const name = nameOfNew(node, 0) orelse return false;
    return node.rare.isEmpty() and !name.is_static;
}

/// `isAsMade` for the custom element that the HTML element constructors made for a definition, which it names beside its name: a copy
/// counts in both.
pub fn isAsConstructed(node: *const NodeBase) bool {
    const name = nameOfNew(node, customized) orelse return false;
    return node.rare.loneDefinition() != null and !name.is_static;
}

/// Whether `node` is a fragment as `createDocumentFragment` leaves it: nothing of it is anywhere but in its State, as `isAsMade` says it of
/// an element.
pub fn isNewFragment(node: *const NodeBase) bool {
    const plain = plainOfNew(node, 0) orelse return false;
    return plain.content == .fragment and node.rare.isEmpty();
}

/// Whether `node` is a text or a comment as `createTextNode` and `createComment` leave it, whatever its data.
pub fn isNewLeaf(node: *const NodeBase) bool {
    const plain = plainOfNew(node, 0) orelse return false;
    return plain.content == .text and node.rare.isEmpty();
}

/// Whether `node` is an attribute as `createAttribute` leaves it: nothing of it is anywhere but in its State and, by its name's number, in
/// its Browser's table of names.
pub fn isNewAttribute(node: *const NodeBase) bool {
    const plain = plainOfNew(node, 0) orelse return false;
    return plain.content == .attribute and node.rare.isEmpty() and plain.content.attribute.valueOf(node).* == .empty;
}

/// The name of `node` when it is a new element, whose flags are its type's but for `apart`, and has nothing beside its rare data.
fn nameOfNew(node: *const NodeBase, apart: u64) ?*const element_name.ElementName {
    const plain = plainOfNew(node, apart) orelse return null;
    const fields = switch (plain.content) {
        .element => |fields| fields,
        .text, .fragment, .attribute, .shadow_root => return null,
    };
    const style: *const ?*ElementStyle = @ptrFromInt(@intFromPtr(node) + fields.style);
    const data: *const ElementData = @ptrFromInt(@intFromPtr(node) + fields.data);
    return if (style.* == null and data.attrs == null) data.name else null;
}

/// How `node` is freed when it is the root of a detached tree of its own that its creator alone holds, its flags its type's but for
/// `apart`: it was given no wrapper, no child and no listener, and is in nobody's hand.
fn plainOfNew(node: *const NodeBase, apart: u64) ?*const Plain {
    const instance = node.registeredInstance() orelse return null;
    const plain = Plain.of(instance) orelse return null;
    const made: NodeBase.RcFlags = .{ .creator = true, .foreign = true };
    const flags = flagsOf(node);
    const own_flags: u64 = comptime @bitCast(Flags{ .rc_flags = 0xff });
    if (flags & flags_mask & ~own_flags != plain.flags ^ apart or @as(u8, @bitCast(node.rc_flags)) != @as(u8, @bitCast(made))) return null;
    if (node.traces_held.values or node.traces_held.waits or node.is_connected or plain.keepsObject(node)) return null;
    if (countsOf(node) != lone_counts or node.firstChild() != null) return null;
    return if (SlabAllocator.lifecycleBitsOf(instance) == 0 and node.wrapper.isEmpty()) plain else null;
}

/// How `node`, whose Instance is `instance`, below the root of a tree, is freed when nothing was ever added to it: when it
/// is of a kind that owns nothing beside its name, attributes, style and text, and was never wrapped, referenced, listened
/// to or observed. So nobody can tell its removal from its never having been there (dom.mutation dropChildren). Null for
/// any other.
pub inline fn untouched(node: *const NodeBase, instance: *const runtime.Instance) ?*const Plain {
    if (rare_data.hasListAlone(node.rare)) return null;
    return plainOf(node, instance, flags_mask);
}

/// Whether a node may be freed the plain way at all, now: an engine that marks every object it
/// binds to an instance ([wrap_tracking]: without the mark, "nothing is bound" is not known); no
/// realm's coordinated teardown under way, whose later phases still read the storage; and no audit
/// of the counts, which looks at each node as it goes.
fn allowed() bool {
    if (comptime engine.capabilities.wrap_tracking == .unsupported) return false;
    return !runtime.cleanup_coordinator.isContextTearingDown() and !refcount_audit.on();
}

/// The plain frees of one walk over a tree (dom.tree_teardown), or of the lone nodes a collection
/// let go of (dom.refcount_teardown.releaseDead): what they owe the books outside their nodes,
/// settled together.
pub const Slice = struct {
    scope: *runtime.BrowserScope,
    allowed: bool,
    /// Nodes freed the plain way: the one count kept for each. The Browser counts those past `settled` still, with `bytes`,
    /// their storage and the texts' blocks; the last one's document, those past `left`.
    plain: usize = 0,
    settled: usize = 0,
    bytes: usize = 0,
    /// The node document of the last one, by its slab generation (0 for none), and its counts while it lives.
    document: u64 = 0,
    counts: ?*refcount.DocumentCounts = null,
    left: usize = 0,
    /// Of its nodes, the ones that were detached trees of it, held until now (`freeLone`, `freeTree`), and
    /// its own node, which may have waited for them.
    lone: u32 = 0,
    document_node: ?*NodeBase = null,
    /// The document that had its turn before this one: a template and what is in it are of two, and go by turns.
    before: Turn = .{},
    /// Whether each node freed was a tree no queue ever had (`beginLone`).
    whole_trees: bool = false,
    /// Where the lone nodes of the last document and type leave their storage (dom.prepared_elements), null for the heap.
    kept_type: ?*const runtime.VTable = null,
    kept_in: ?*runtime.DeadStorage = null,
    /// The name of the last lone element that held nothing, a static record: no element of it lets go of one.
    static_name: ?*const element_name.ElementName = null,
    /// The last lone node was an element like the one before it, or a text, a comment or a fragment as that one was, and left its storage where
    /// that one did: the next may be like them (`freeAlike`). What it had beside its storage: nothing, or what its rare word names (`Beside`).
    alike: enum { no, bare, with_a_word } = .no,
    /// How many `freeAlike` freed.
    in_a_loop: usize = 0,
    /// How many whole trees `freeLone`, `freeTree` and `freeAlike` freed.
    trees: usize = 0,
    /// How many nodes `freeTree` may still free beside the roots.
    below: usize = most_below,
    /// The least generation of a node that `freeTree` may free: in a callback, of what was made inside it
    /// (DeferredTeardown.firstOfCallback). A frame below it may have an older one in its hand, counted or not.
    oldest: u64 = 0,
    /// The nodes freed whose storage is still to go back to the heap, `waiting` of them.
    storage: [16]*runtime.Instance = undefined,
    waiting: usize = 0,

    /// What the slice knows of a document while another has its turn, and how many of its nodes it has freed that the document was
    /// not told of.
    const Turn = struct {
        document: u64 = 0,
        counts: ?*refcount.DocumentCounts = null,
        nodes: usize = 0,
        lone: u32 = 0,
        document_node: ?*NodeBase = null,
        kept_type: ?*const runtime.VTable = null,
        kept_in: ?*runtime.DeadStorage = null,

        fn ofDocument(node: *const NodeBase) Turn {
            return .{ .document = node.document_generation, .counts = documentCountsOf(node), .document_node = node.documentBase() };
        }

        fn tell(self: *Turn) void {
            // A document freed before its nodes took its counts with it.
            if (self.counts) |counts| if (self.nodes != 0) {
                refcount.nodesFreed(counts, @intCast(self.nodes));
                if (self.lone != 0) refcount.loneTreesFreed(counts, self.document_node, self.lone);
            };
            self.nodes = 0;
            self.lone = 0;
        }
    };

    /// For a walk below `root`, a node that stands.
    pub fn begin(root: *const NodeBase) Slice {
        return .{ .scope = runtime.BrowserScope.ofInstance(root.instance()), .allowed = allowed() };
    }

    /// For the lone nodes (`freeLone`) of `instance`'s Browser.
    pub fn beginLone(instance: *const runtime.Instance) Slice {
        return .{ .scope = runtime.BrowserScope.ofInstance(instance), .allowed = allowed(), .whole_trees = true };
    }

    /// Free `node`, `parent`'s last child, of the walk's tree, with no children left, the plain
    /// way. Answers where the walk goes on: at the child before it, or at `parent`, which has none
    /// now. Null, and nothing changed, when the node has to go through its chain.
    pub inline fn free(self: *Slice, parent: *NodeBase, node: *NodeBase, instance: *runtime.Instance) ?*NodeBase {
        if (!self.allowed) return null;
        const plain = plainOf(node, instance, flags_mask) orelse self.withoutWhatItMade(node, instance, flags_mask) orelse {
            if (builtin.mode == .debug) invariant.assert(refusedBy(node).count() != 0, @src());
            return null;
        };
        if (builtin.mode == .debug) invariant.assert(refusedBy(node).count() == 0, @src());
        const before = parent.unlinkDead(node);
        if (audits) refcount.unlinkForTeardown(node);
        self.owe(node, plain.storage_bytes + releaseContent(node, plain, self.scope));
        if (self.whole_trees and self.leaveStorage(instance)) return before orelse parent;
        self.freeNode(instance);
        return before orelse parent;
    }

    /// Free `node`, `instance`'s, a detached tree of its own that one reference holds and that
    /// reference is the caller's to end - a dead wrapper's - the plain way; false, and nothing
    /// changed, when there is more of it, or more to it. Where the queue of dead trees would be let
    /// free it (DeferredTeardown.freesHere).
    pub inline fn freeLone(self: *Slice, node: *NodeBase, instance: *runtime.Instance) bool {
        if (!self.allowed or countsOf(node) != lone_counts or node.firstChild() != null) return false;
        if (node.rc_flags.hosted) return self.freeWithItsTemplate(node, instance);
        // The rest is asked of the node with that reference gone.
        const holds = countsOf(node);
        setCounts(node, 0);
        var had_more = false;
        const plain = plainOf(node, instance, root_mask) orelse custom: {
            const plain = customPlainOf(node, instance) orelse break :custom null;
            definitionGoes(node);
            break :custom plain;
        } orelse more: {
            had_more = true;
            break :more self.withoutWhatItMade(node, instance, root_mask);
        } orelse {
            setCounts(node, holds);
            return false;
        };
        if (builtin.mode == .debug) invariant.assert(node.wrapper.isEmpty() and node.parent_node == null and refusedBy(node).count() == 0, @src());
        self.owe(node, plain.storage_bytes);
        self.trees += 1;
        self.lone += @intFromBool(node.rc_flags.foreign);
        self.alike = if ((plain.content == .text or plain.content == .fragment) and instance.vtable == self.kept_type) .bare else .no;
        const beside = self.besideStorage(node, plain);
        // So have the next ones, whom the loop would refuse one by one.
        if (had_more) self.alike = .no;
        // The Debug audit wants every level's teardown run.
        if (audits or beside != .nothing) {
            const held = releaseContent(node, plain, self.scope);
            // The node's storage was predicted dead, or was not (ExternalMemory.freeDead): its text's block is taken off by itself.
            if (held != 0) self.scope.dom_memory.sub(held);
        }
        if (self.leaveStorage(instance)) return true;
        self.alike = .no;
        self.freeNode(instance);
        return true;
    }

    /// `freeLone` of `contents`, a template's that nothing is in: they go with it, when it is a detached tree of its own that nothing
    /// else holds and nothing hangs from. A page asked a new template for its contents, and let go of both; its own wrapper went
    /// where the collection found it (refcount.wrapperLeaves), for its contents held it still. As a tree of two that nobody holds
    /// any more they were weighed, walked and asked what they had made: 820 instructions of 3,200 (GitHub #963).
    noinline fn freeWithItsTemplate(self: *Slice, contents: *NodeBase, instance: *runtime.Instance) bool {
        const template = @import("template_contents.zig").hostOf(contents, instance) orelse return false;
        if (countsOf(template) != counts_of_contents_alone or template.parent_node != null or template.firstChild() != null) return false;
        const owner = template.registeredInstance() orelse return false;
        if (SlabAllocator.generationOf(owner) < self.oldest) return false;
        const plain = Plain.of(owner) orelse return false;
        const of_contents = Plain.of(instance) orelse return false;
        const with_contents = plain.flags | @as(u64, @bitCast(Flags{ .live = plain.contents.live }));
        if (plain.contents.live == 0 or flagsOf(template) & root_mask != with_contents or flagsOf(contents) & flags_mask != of_contents.flags | a_hosted) return false;
        // The rest is asked of the two with what held them gone.
        setCounts(contents, 0);
        setCounts(template, 0);
        if (!hasNothingElse(template, owner, plain) or !hasNothingElse(contents, instance, of_contents)) {
            setCounts(contents, lone_counts);
            setCounts(template, counts_of_contents_alone);
            return false;
        }
        if (builtin.mode == .debug) invariant.assert(contents.wrapper.isEmpty() and template.wrapper.isEmpty(), @src());
        refcount.hostedGoes(contents);
        plain.contents.gone(template);
        if (builtin.mode == .debug) invariant.assert(refusedBy(template).count() == 0 and refusedBy(contents).count() == 0, @src());
        if (!self.leaveBeside(contents, instance, of_contents.storage_bytes + releaseContent(contents, of_contents, self.scope))) self.freeNode(instance);
        self.owe(template, plain.storage_bytes + releaseContent(template, plain, self.scope));
        self.trees += 1;
        self.lone += @intFromBool(template.rc_flags.foreign);
        self.alike = .no;
        if (!self.leaveStorage(owner)) self.freeNode(owner);
        return true;
    }

    /// `plainOf` of `node`, which it refused, once what script had it make has gone that can go by itself: a template's contents that
    /// nothing is in, the block that lists of
    /// its own made and that is there for none any more (node_rare_data.holdsListsAlone: script read `childNodes` of a copy
    /// that it dropped, or a row's `cells`), and its level's own state (`Level.ended_by`: script checked a box).
    noinline fn withoutWhatItMade(self: *Slice, node: *NodeBase, instance: *runtime.Instance, comptime mask: u64) ?*const Plain {
        const plain = Plain.of(instance) orelse return null;
        // (A template's that something is in go another way: `intoContents`.)
        if (node.live & plain.contents.live != 0) return if (self.emptyContentsGo(plain, node)) plainOf(node, instance, mask) else null;
        if (rare_data.holdsListsAlone(node.rare)) {
            plain.release_kept(&node.rare);
            rare_data.dropListsBlock(rare_data.contextOfScope(self.scope, &self.scope.dom_memory), &node.rare);
            if (plainOf(node, instance, mask)) |now| return now;
        }
        const ends = plain.ends orelse return null;
        // Last, and of a node that nothing else sends through its chain, which would find the state gone.
        const its_state: u64 = @bitCast(Flags{ .live = plain.ends_live });
        if (flagsOf(node) & mask & ~its_state != plain.flags or !rare_data.isSpent(node.rare) or countsOf(node) & counts_mask != 0 or !nothingBound(SlabAllocator.lifecycleBitsOf(instance))) return null;
        return if (ends(instance)) plainOf(node, instance, mask) else null;
    }

    /// Where the walk goes on at `host`, which `plainOf` refused: into its template contents, at the last node in them. Null, and nothing
    /// changed, for what is no template with something in its contents, and for contents that take their chain or that something holds.
    noinline fn intoContents(self: *Slice, host: *const NodeBase, instance: *const runtime.Instance) ?*NodeBase {
        const plain = Plain.of(instance) orelse return null;
        const contents = plain.contents.of(host) orelse return null;
        _ = self.plainContents(contents) orelse return null;
        return node_base.ofState(contents.state).lastChild();
    }

    /// The contents of `host`, a template, go before it, which has none any more, when nothing is in them. False, and nothing changed, for
    /// contents that have a child, that take their chain, or that something holds.
    inline fn emptyContentsGo(self: *Slice, plain: *const Plain, host: *NodeBase) bool {
        const contents = plain.contents.of(host) orelse return false;
        const of_contents = self.plainContents(contents) orelse return false;
        const root = node_base.ofState(contents.state);
        if (root.firstChild() != null) return false;
        if (builtin.mode == .debug) invariant.assert(root.wrapper.isEmpty() and root.parent_node == null and root.subtree_holds == 0, @src());
        refcount.hostedGoes(root);
        plain.contents.gone(host);
        if (!self.leaveBeside(root, contents, of_contents.storage_bytes + releaseContent(root, of_contents, self.scope))) self.freeNode(contents);
        return true;
    }

    /// How `contents`, a template's, go with it: as any fragment that goes, but for their mark. Null for contents that take their chain,
    /// that something holds, or that are too old to go here (`oldest`).
    inline fn plainContents(self: *const Slice, contents: *const runtime.Instance) ?*const Plain {
        if (SlabAllocator.generationOf(contents) < self.oldest) return null;
        const root = node_base.ofLiveNode(contents) orelse return null;
        const plain = Plain.of(contents) orelse return null;
        return if (flagsOf(root) & flags_mask == plain.flags | a_hosted and hasNothingElse(root, contents, plain)) plain else null;
    }

    /// Free the shadow root of `host`, whose light children and whose shadow tree have gone, the plain way: the last of what goes
    /// before the host, which is an element like another from here on (`free`, `freeRoot`), unless more hangs from it. False, and
    /// nothing changed, when the shadow root has to go through its chain, or lives on: something holds it (`goes`:
    /// refcount.goesWithItsHost), which the caller of `freeTree` knows of its whole tree.
    pub noinline fn freeShadowRoot(self: *Slice, host: *NodeBase, goes: enum { ask, all_of_the_tree }) bool {
        if (!self.allowed) return false;
        const shadow = tree_helpers.shadowRootForHost(host) orelse return false;
        if (goes == .ask and !refcount.goesWithItsHost(shadow)) return false;
        const plain = hostedPlainOf(shadow) orelse return false;
        const instance = shadow.instance();
        if (builtin.mode == .debug) invariant.assert(shadow.firstChild() == null and shadow.parent_node == null and shadow.subtree_holds == 0 and shadow.wrapper.isEmpty() and refusedBy(shadow).eql(.initOne(.flags)), @src());
        // Its host's no more, and nobody's: `refcount.hostTornDown`'s answer for one that goes with its host.
        refcount.hostedGoes(shadow);
        rare_data.shadowRootGone(rare_data.contextOfScope(self.scope, &self.scope.dom_memory), &host.rare);
        host.is_shadow_host = false;
        self.owe(shadow, plain.storage_bytes + releaseContent(shadow, plain, self.scope));
        if (!self.whole_trees or !self.leaveStorage(instance)) self.freeNode(instance);
        return true;
    }

    /// The storage of a node whose content is released is where its document's next one of the type is written; false when
    /// it has to go back to the heap. Of a lone node, or one of a tree beside them (`whole_trees`).
    inline fn leaveStorage(self: *Slice, instance: *runtime.Instance) bool {
        return leaveWith(self, instance);
    }

    /// `leaveStorage` with the document whose nodes `of` counts: a `Slice`, whose last one's is, or a `Turn`.
    inline fn leaveWith(of: anytype, instance: *runtime.Instance) bool {
        if (instance.vtable != of.kept_type) {
            of.kept_type = instance.vtable;
            of.kept_in = if (of.document_node) |document| @import("prepared_elements.zig").storageIn(document, instance.vtable) else null;
        }
        const storage = of.kept_in orelse return false;
        return storage.keep(instance);
    }

    /// `owe`, and `leaveStorage` where whole trees go, for `node`, a template's contents, whose document is another than its template's:
    /// that one keeps its turn, which it has again with the template, and the other's is the one before it.
    inline fn leaveBeside(self: *Slice, node: *const NodeBase, instance: *runtime.Instance, bytes: usize) bool {
        // Of a template that is in another one's contents.
        if (node.document_generation == self.document) {
            self.owe(node, bytes);
            return self.whole_trees and self.leaveStorage(instance);
        }
        if (node.document_generation != self.before.document) self.changeBefore(node);
        self.plain += 1;
        // None of the last one's document.
        self.left += 1;
        self.before.nodes += 1;
        self.bytes += bytes;
        return self.whole_trees and leaveWith(&self.before, instance);
    }

    noinline fn changeBefore(self: *Slice, node: *const NodeBase) void {
        self.before.tell();
        self.before = .ofDocument(node);
    }

    /// Free the whole tree of `root`, a detached one that a dead wrapper's reference was the last hold of
    /// (refcount.wrapperReleaseHere), where `freeLone` frees a lone node: leaves first, as the queue's slices would. A copy of
    /// a template's row that script put nowhere or took out again, or a list it made and dropped, with a wrapper for each row.
    ///
    /// So is a component: a host, what is in it, and its shadow tree, which goes before it.
    ///
    /// False when there is more of it than goes in one go, a node that takes its chain, or one that is too old to go here
    /// (`oldest`): the nodes freed by then have left the tree, and the rest, `root` among it, is the caller's to queue.
    pub noinline fn freeTree(self: *Slice, root: *NodeBase) bool {
        if (!self.allowed) return false;
        const instance = root.registeredInstance() orelse return false;
        if (SlabAllocator.generationOf(instance) < self.oldest) return false;
        const has_contents = if (Plain.of(instance)) |plain| plain.contents.of(root) != null else false;
        if (if (root.is_shadow_host) !isPlainHost(root, instance) else !has_contents and plainOf(root, instance, root_mask) == null and self.withoutWhatItMade(root, instance, root_mask) == null) return false;
        var left: usize = @min(most_of_a_tree, self.below);
        var at = root;
        while (true) {
            while (at.lastChild()) |child| at = child;
            if (at.is_shadow_host) {
                const shadow = tree_helpers.shadowRootForHost(at) orelse return false;
                if (shadow.lastChild()) |child| {
                    // The tree scope that it is ends here.
                    tree_ordered_map.scopeEnds(shadow);
                    at = child;
                    continue;
                }
                if (left == 0 or SlabAllocator.generationOf(shadow.instance()) < self.oldest or !self.freeShadowRoot(at, .all_of_the_tree)) return false;
                left -= 1;
                self.below -= 1;
                continue;
            }
            if (at == root) {
                if (!has_contents) break;
                at = self.intoContents(root, instance) orelse break;
                continue;
            }
            const parent = at.parent_node orelse {
                // A shadow root, or a template's contents, whose tree has gone: the host is next.
                at = refcount.hostIncludingParent(at) orelse return false;
                continue;
            };
            const of_node = at.registeredInstance() orelse return false;
            if (left == 0 or SlabAllocator.generationOf(of_node) < self.oldest) return false;
            at = self.free(parent, at, of_node) orelse self.intoContents(at, of_node) orelse return false;
            left -= 1;
            self.below -= 1;
        }
        // Asked again: a host is none any more, and nothing is in a template's contents.
        const plain = plainOf(root, instance, root_mask) orelse self.withoutWhatItMade(root, instance, root_mask) orelse return false;
        if (builtin.mode == .debug) invariant.assert(root.wrapper.isEmpty() and root.parent_node == null and refusedBy(root).count() == 0, @src());
        self.owe(root, plain.storage_bytes + releaseContent(root, plain, self.scope));
        self.trees += 1;
        self.lone += @intFromBool(root.rc_flags.foreign);
        self.alike = .no;
        if (!self.leaveStorage(instance)) self.freeNode(instance);
        return true;
    }

    /// How many nodes beside its root `freeTree` frees of one tree, and of all the trees of one safe point. The time a safe
    /// point takes to let the dead wrappers' references go is bounded by their number, and what is in the trees below them is
    /// not: it is as much as the queue itself frees in one go when it has too much (DeferredTeardown.high_water). A tree of
    /// more, a page's own or a document's that was parsed, goes in the queue's slices.
    pub const most_of_a_tree = 1024;
    pub const most_below = runtime.gc.DeferredTeardown.high_water;

    /// `freeLone` for the last ones of `dead`, while each is an element like the one it freed last, or a text, a comment or a fragment (`alike`): how many. A page
    /// that makes and drops elements has a hundred thousand of a kind at one safe point, and each was asked, found and entered
    /// in the books by itself: 230 instructions. Here a node is a stamp and ten words that read as they read in the last one,
    /// and what the books are owed is owed once.
    pub fn freeAlike(self: *Slice, dead: []const runtime.lifetime.DeadWrapper) usize {
        const storage = self.kept_in orelse return 0;
        if (!self.allowed) return 0;
        const vtable = self.kept_type.?;
        const plain: *const Plain = @ptrCast(@alignCast(vtable.plain_teardown.?));
        var keeper = storage.keeper();
        const known = keeper.engine.freesToZero();
        switch (plain.content) {
            inline .text, .fragment => |_, kind| {
                const State = if (kind == .text) Leaf else Fragment;
                const freed = if (known and vtable.state_size == @sizeOf(State))
                    self.freeNamelessAlike(State, plain, dead, &keeper, .known)
                else
                    self.freeNamelessAlike(State, plain, dead, &keeper, .asked);
                return self.wentAlike(plain, storage, keeper, freed);
            },
            else => {},
        }
        if (self.static_name == null) return 0;
        const places = Places.of(plain, vtable.state_size) orelse return 0;
        // A type that keeps several objects has a loop of its own, so that no other's asks for more than the one. So have the
        // elements that something listens to, or observes, for the same reason.
        const freed = if (self.alike == .with_a_word)
            if (places.second != 0)
                0
            else if (known and places.areMost())
                self.freeWhileAlike(plain, dead, &keeper, most_places, .known, true)
            else
                self.freeWhileAlike(plain, dead, &keeper, places, .one, true)
        else if (places.second != 0)
            self.freeWhileAlike(plain, dead, &keeper, places, .several, false)
        else if (known and places.areMost())
            self.freeWhileAlike(plain, dead, &keeper, most_places, .known, false)
        else
            self.freeWhileAlike(plain, dead, &keeper, places, .one, false);
        return self.wentAlike(plain, storage, keeper, freed);
    }

    /// The State of a text, and of a comment; and of a fragment.
    const Leaf = @import("interfaces").Text.State;
    const Fragment = @import("interfaces").DocumentFragment.State;

    /// The loop of `freeAlike` for nodes that have no name, whose State is `State` or as long: for texts, or for comments, each of which
    /// lets go of the block of its data, which others may have
    /// (dom.character_data Data.Holders), and for fragments, which own nothing. `.known`: the length of the State is, when Crane is compiled, and
    /// the heap's freed blocks read zero.
    noinline fn freeNamelessAlike(self: *Slice, comptime State: type, plain: *const Plain, dead: []const runtime.lifetime.DeadWrapper, keeper: *runtime.DeadStorage.Keeper, comptime size: enum { known, asked }) usize {
        const vtable = self.kept_type.?;
        const document = self.document;
        const flags = plain.flags | foreign_root;
        const stop = dead.len - @min(dead.len, keeper.room);
        var held: usize = 0;
        var left = dead.len;
        while (left != stop) {
            // (As in `freeWhileAlike`.)
            const at = left -% 1;
            const wrapper = dead.ptr[at];
            if (at >= ahead) {
                const next = &dead.ptr[at -% ahead];
                @prefetch(next.instance, .{ .rw = .write });
                const state = @as([*]const u8, @ptrCast(next.target)) - node_base.offset_in_state;
                @prefetch(state, .{ .rw = .write });
                @prefetch(state + 64, .{ .rw = .write });
                @prefetch(state + vtable.state_size - 1, .{ .rw = .write });
            }
            if (!SlabAllocator.standsWith(wrapper.instance, wrapper.generation, wrapper_gone)) break;
            const node: *NodeBase = @ptrCast(@alignCast(wrapper.target));
            if (wrapper.instance.vtable != vtable or countsOf(node) != lone_counts or flagsOf(node) & (root_mask | foreign_root) != flags) break;
            if (!node.rare.isEmpty() or node.document_generation != document) break;
            // (A leaf's word is its data's.)
            if (comptime State == Fragment) if (node.firstChildAddress() != 0 or plain.keepsObject(node)) break;
            if (builtin.mode == .debug) {
                invariant.assert(node.wrapper.isEmpty() and node.parent_node == null, @src());
                setCounts(node, 0);
                invariant.assert(plainOf(node, wrapper.instance, root_mask) == plain and refusedBy(node).count() == 0, @src());
            }
            held += releaseContent(node, plain, self.scope);
            if (comptime size == .known) keeper.keepOf(@sizeOf(State), @alignCast(wrapper.instance), stateOf(State, node)) else keeper.keep(@alignCast(wrapper.instance));
            left = at;
        }
        // (As `freeLone` has it.)
        if (held != 0) self.scope.dom_memory.sub(held);
        return dead.len - left;
    }

    /// The State of `node`, a `State` or as long (node_base.ofState, the other way).
    inline fn stateOf(comptime State: type, node: *NodeBase) *align(8) [@sizeOf(State)]u8 {
        comptime std.debug.assert(node_base.offset_in_state % 8 == 0);
        return @ptrCast(@as([*]align(8) [8]u8, @ptrCast(node)) - node_base.offset_in_state / 8);
    }

    /// `freed` nodes that `plain` is of have gone in a loop, and left their storage with `keeper`: what the books get of it.
    inline fn wentAlike(self: *Slice, plain: *const Plain, storage: *runtime.DeadStorage, keeper: runtime.DeadStorage.Keeper, freed: usize) usize {
        storage.kept(keeper);
        self.plain += freed;
        self.trees += freed;
        self.bytes += freed * plain.storage_bytes;
        self.lone += @intCast(freed);
        self.in_a_loop += freed;
        self.alike = .no;
        return freed;
    }

    /// Where an element's State keeps what says that it is like the one before it, in bytes from its NodeBase, and its length.
    const Places = struct {
        state_bytes: usize,
        style: usize,
        attributes: usize,
        name: usize,
        /// `Plain.object`: 0 for none. And `Plain.second` and `Plain.more`: none, or both.
        object: usize,
        second: usize,
        more: []const u32,

        fn of(plain: *const Plain, state_bytes: usize) ?Places {
            const fields = switch (plain.content) {
                .element => |fields| fields,
                .text, .fragment, .attribute, .shadow_root => return null,
            };
            return .{
                .state_bytes = state_bytes,
                .style = fields.style,
                .attributes = fields.data + @offsetOf(ElementData, "attrs"),
                .name = fields.data + @offsetOf(ElementData, "name"),
                .object = plain.object,
                .second = plain.second,
                .more = plain.more,
            };
        }

        /// Whether these, of a type with no `second`, are `most_places`. (Both have no `more`, and where an empty list lies says nothing.)
        inline fn areMost(self: *const Places) bool {
            const most = most_places;
            return self.state_bytes == most.state_bytes and self.style == most.style and self.attributes == most.attributes and
                self.name == most.name and self.object == most.object;
        }
    };

    /// Those of most elements a page makes: a div, a span, a p, an li, a section have one State. Known when Crane is compiled,
    /// they leave the loop nothing to keep on the stack: a turn was 111 instructions, and half of them read there again what
    /// no turn changes.
    const Most = @import("interfaces").HTMLDivElement;
    const most_places = Places.of(@ptrCast(@alignCast(Most.vtable.plain_teardown.?)), @sizeOf(Most.State)).?;

    /// The loop of `freeAlike`. `.known`: `places` is, when Crane is compiled, and the heap's freed blocks read zero. `.several`: the type keeps
    /// more objects than one (`Places.more`). `with_a_word`: each has something that its rare word names, and nothing else beside its
    /// storage, and that goes first (`releaseWord`): a page that makes an element, listens to it and drops it does so a thousand times
    /// between two collections, and each was asked, found and entered in the books by itself (GitHub #947).
    inline fn freeWhileAlike(self: *Slice, plain: *const Plain, dead: []const runtime.lifetime.DeadWrapper, keeper: *runtime.DeadStorage.Keeper, places: Places, comptime which: enum { known, one, several }, comptime with_a_word: bool) usize {
        const vtable = self.kept_type.?;
        const name = @intFromPtr(self.static_name.?);
        const document = self.document;
        const flags = plain.flags | foreign_root;
        const stop = dead.len - @min(dead.len, keeper.room);
        var left = dead.len;
        while (left != stop) {
            // Not below `stop`, nor 0: nothing here goes under.
            const at = left -% 1;
            const wrapper = dead.ptr[at];
            // The one whose turn is `ahead` from now: a collection found them, and they were made long before it.
            if (at >= ahead) {
                const next = &dead.ptr[at -% ahead];
                @prefetch(next.instance, .{ .rw = .write });
                // Its State, which lies elsewhere (heap.NodeParts).
                const state = @as([*]const u8, @ptrCast(next.target)) - node_base.offset_in_state;
                @prefetch(state, .{ .rw = .write });
                @prefetch(state + 64, .{ .rw = .write });
                @prefetch(state + places.state_bytes - 1, .{ .rw = .write });
            }
            // And of one nearer, whose State is here by now, what its rare word names.
            if (comptime with_a_word) if (at >= ahead / 2) {
                const next = &dead.ptr[at -% ahead / 2];
                if (SlabAllocator.generationOf(next.instance) == next.generation) {
                    if (@as(*const NodeBase, @ptrCast(@alignCast(next.target))).rare.placeOf()) |place| @prefetch(place, .{ .rw = .write });
                }
            };
            if (!SlabAllocator.standsWith(wrapper.instance, wrapper.generation, wrapper_gone)) break;
            const node: *NodeBase = @ptrCast(@alignCast(wrapper.target));
            if (wrapper.instance.vtable != vtable or countsOf(node) != lone_counts or flagsOf(node) & (root_mask | foreign_root) != flags) break;
            // Its flags say it is no leaf.
            var held = node.firstChildAddress() | wordAt(node, places.style) | wordAt(node, places.attributes);
            if (comptime !with_a_word) held |= node.rare.address();
            if (places.object != 0) held |= wordAt(node, places.object);
            if (comptime which == .several) {
                held |= wordAt(node, places.second);
                for (places.more) |other| held |= wordAt(node, other);
            }
            if (held != 0 or node.document_generation != document or wordAt(node, places.name) != name) break;
            if (comptime with_a_word) if (node.rare.isEmpty() or !rare_data.endsPlainly(node.rare)) break;
            if (builtin.mode == .debug) {
                invariant.assert(node.wrapper.isEmpty() and node.parent_node == null, @src());
                setCounts(node, 0);
                invariant.assert(plainOf(node, wrapper.instance, root_mask) == plain and refusedBy(node).count() == 0 and self.besideStorage(node, plain) == (if (with_a_word) Beside.rare_word else .nothing), @src());
                invariant.assert(releaseContent(node, plain, self.scope) == 0, @src());
            } else if (comptime with_a_word) releaseWord(node, plain);
            if (comptime which == .known) keeper.keepOf(@sizeOf(Most.State), @alignCast(wrapper.instance), stateOf(Most.State, node)) else keeper.keep(@alignCast(wrapper.instance));
            left = at;
        }
        return dead.len - left;
    }

    /// The word `at` bytes from `node`, in its State.
    inline fn wordAt(node: *const NodeBase, at: usize) usize {
        return @as(*align(1) const usize, @ptrCast(@as([*]const u8, @ptrCast(node)) + at)).*;
    }

    /// How many nodes before its turn a node's lines are asked for (`freeAlike`): eight take longer than a read of main memory.
    const ahead = 8;

    /// What a node that is freed by itself has beside its storage.
    const Beside = enum {
        /// Nothing, as most elements that a script makes to look at and drop: no style, no attribute, nothing rare, and a name whose
        /// record is every element's.
        nothing,
        /// What its rare word names, and nothing else: who listens to it or observes it, or the hold of an object that the collector took.
        rare_word,
        more,
    };

    /// What `node`, whose teardown is a plain one, has beside its storage. It is `alike` when it is an element with little, and its
    /// name the last one's (`static_name`).
    inline fn besideStorage(self: *Slice, node: *const NodeBase, plain: *const Plain) Beside {
        const fields = switch (plain.content) {
            .element => |fields| fields,
            .text, .fragment, .attribute, .shadow_root => return .more,
        };
        const style: *const ?*ElementStyle = @ptrFromInt(@intFromPtr(node) + fields.style);
        const data: *const ElementData = @ptrFromInt(@intFromPtr(node) + fields.data);
        if (style.* != null or data.attrs != null) return .more;
        const beside: Beside = if (node.rare.isEmpty()) .nothing else .rare_word;
        if (data.name == self.static_name) {
            self.alike = if (beside == .nothing) .bare else .with_a_word;
            return beside;
        }
        // Its element stands, at its agent's safe point: so does the record.
        if (!data.name.is_static) return .more;
        self.static_name = data.name;
        return beside;
    }

    /// What the free of `node` owes the books: `bytes` of the Browser's DOM memory.
    inline fn owe(self: *Slice, node: *const NodeBase, bytes: usize) void {
        if (node.document_generation != self.document) self.changeDocument(node);
        self.plain += 1;
        self.bytes += bytes;
    }

    /// The storage of a node whose content is released.
    inline fn freeNode(self: *Slice, instance: *runtime.Instance) void {
        SlabAllocator.markTornDown(instance);
        self.storage[self.waiting] = instance;
        self.waiting += 1;
        if (self.waiting == self.storage.len) self.freeStorage();
    }

    fn freeStorage(self: *Slice) void {
        SlabAllocator.freeTornDown(self.storage[0..self.waiting]);
        self.waiting = 0;
    }

    /// Of a node of another document than the last one's.
    noinline fn changeDocument(self: *Slice, node: *const NodeBase) void {
        var next = self.before;
        self.before = self.turn();
        if (next.document != node.document_generation) {
            next.tell();
            next = .ofDocument(node);
        }
        self.document = next.document;
        self.counts = next.counts;
        self.left = self.plain - next.nodes;
        self.lone = next.lone;
        self.document_node = next.document_node;
        self.kept_type = next.kept_type;
        self.kept_in = next.kept_in;
    }

    /// The one that has its turn.
    inline fn turn(self: *const Slice) Turn {
        return .{
            .document = self.document,
            .counts = self.counts,
            .nodes = self.plain - self.left,
            .lone = self.lone,
            .document_node = self.document_node,
            .kept_type = self.kept_type,
            .kept_in = self.kept_in,
        };
    }

    /// Both are told of all.
    fn leaveDocuments(self: *Slice) void {
        self.before.tell();
        var now = self.turn();
        now.tell();
        self.left = self.plain;
        self.lone = 0;
    }

    /// Bring the books up to date with every node freed so far. Before anything reads them: a
    /// node freed through its own chain, the root's teardown, the walk's end.
    pub fn settle(self: *Slice) void {
        const nodes = self.plain - self.settled;
        if (nodes == 0) return;
        self.freeStorage();
        // The figure before the document, whose own tree may be dead with these.
        if (self.whole_trees) instance_bridge.loneNodesFreed(self.scope, nodes, self.bytes) else instance_bridge.nodesFreed(self.scope, nodes, self.bytes);
        self.leaveDocuments();
        self.settled = self.plain;
        self.bytes = 0;
    }

    /// A node went through its own chain, which may have ended a document or begun a realm's
    /// teardown: what the walk knew of either is asked again.
    pub fn chainRan(self: *Slice) void {
        self.document = 0;
        self.counts = null;
        self.before = .{};
        self.allowed = allowed();
    }
};

/// Whether `root`, the root of a garbage tree whose children are still there, is a node `freeRoot` frees: what the frees of
/// its tree cost, by one of its nodes. A node that has more beside its listeners or its observers, or that a wrapper still keeps,
/// takes its whole destruction chain, and so does a shadow host from which, or from whose shadow root, more hangs than the one of
/// the other.
pub fn rootIsPlain(root: *NodeBase, instance: *const runtime.Instance) bool {
    if (!allowed() or Plain.of(instance) == null or !nothingBound(SlabAllocator.lifecycleBitsOf(instance))) return false;
    if (!root.is_shadow_host) return rare_data.endsPlainly(root.rare);
    const shadow = tree_helpers.shadowRootForHost(root) orelse return false;
    return rare_data.holdsShadowRootAlone(root.rare) and hostedPlainOf(shadow) != null;
}

/// Free `root`, a garbage tree's root with no children left, the plain way; false, and nothing
/// changed, when it has to go through its chain. Its document may have waited for this tree
/// (refcount.nodeFreed).
pub fn freeRoot(root: *NodeBase) bool {
    if (!allowed()) return false;
    const instance = root.registeredInstance() orelse return false;
    const plain = plainOf(root, instance, root_mask) orelse return false;
    if (builtin.mode == .debug) invariant.assert(root.parent_node == null and refusedBy(root).count() == 0, @src());
    const scope = runtime.BrowserScope.ofInstance(instance);
    const bytes = plain.storage_bytes + releaseContent(root, plain, scope);
    refcount.nodeFreed(root, documentCountsOf(root));
    instance_bridge.nodesFreed(scope, 1, bytes);
    SlabAllocator.markTornDown(instance);
    SlabAllocator.freeTornDown(&.{instance});
    return true;
}

/// The counts of `node`'s node document, null when it names none or one freed under it.
fn documentCountsOf(node: *const NodeBase) ?*refcount.DocumentCounts {
    const document = node.documentInstance() orelse return null;
    if (!node.documentIsLive()) return null;
    return refcount.documentCounts(document);
}

/// Release what listens to `node` or observes it, which is all that its rare data has: every registration goes, and the observer
/// that observes nothing more lets its own go with it. No node ends by that, and no script runs: an observer whose records wait
/// keeps them.
fn releaseList(node: *NodeBase) void {
    if (rare_data.hasListenersAlone(node.rare)) return @import("event_handlers.zig").releaseNodeListeners(node.instance());
    @import("observer_registrations.zig").releaseList(node.instance(), node);
}

/// Release what the rare word of a plain node names: a list, its listeners' or its observers', or the hold of an object that the
/// collector took.
inline fn releaseWord(node: *NodeBase, plain: *const Plain) void {
    if (rare_data.hasListAlone(node.rare)) releaseList(node) else plain.release_kept(&node.rare);
}

/// Release what a plain node holds beside its storage, as its levels' teardowns do. Answers what its Browser's DOM memory
/// counts of it still: a text's block. The words that name what went go with the node's storage, so they are written for the
/// audit alone.
inline fn releaseContent(node: *NodeBase, plain: *const Plain, scope: *runtime.BrowserScope) usize {
    if (!node.rare.isEmpty()) releaseWord(node, plain);
    var held: usize = 0;
    switch (plain.content) {
        .text => {
            const text = character_data.Data.ofLeaf(node);
            held = text.release(scope.allocator);
            if (audits) text.reset();
        },
        .fragment => {},
        .attribute => |fields| {
            const name = fields.nameOf(node);
            const value = fields.valueOf(node);
            attribute_names.release(scope, name.*);
            attribute_values.release(scope, value.*);
            if (audits) {
                name.* = attribute_names.uncounted;
                value.* = .empty;
            }
        },
        .shadow_root => |fields| {
            // A tree that had lost its last child before keeps its maps for the next one, with their memory.
            const maps = fields.at(node, tree_ordered_map.Maps, "maps");
            if (!maps.ended) maps.deinit();
            fields.at(node, @import("slot_helpers.zig").RootSlots, "slots").deinit();
        },
        .element => |fields| {
            const style: *?*ElementStyle = @ptrFromInt(@intFromPtr(node) + fields.style);
            if (style.*) |state| {
                state.destroy();
                style.* = null;
            }
            const data: *ElementData = @ptrFromInt(@intFromPtr(node) + fields.data);
            if (audits) data.deinit(scope) else data.release(scope);
        },
    }
    if (audits) audit(node);
    return held;
}

// ----------------------------------------------------------------------------
// The audit
// ----------------------------------------------------------------------------

/// Whether every plain free is checked against its node's destruction chain.
pub const audits = builtin.mode == .debug;

/// What a node's destruction chain did that a plain free, its content released, does not do.
pub const Difference = enum {
    /// A byte of the State outside the NodeBase, which the chain poisons.
    state,
    /// A level's teardown did not run to its end: its live bit is still set.
    level,
    /// The chain left the node's teardown unfinished.
    cleanup,
    /// The Browser's DOM memory moved by something other than the node's storage.
    dom_memory,
    /// The node document's counts moved by something other than its one node.
    document_counts,
    /// The Browser's live nodes are not one fewer.
    live_nodes,
    /// A block of the Browser's heap was freed.
    freed_block,
    /// An engine object is bound to the node in some world: the chain would sever it.
    wrapper,
    /// An observer observes the node, which the chain would tell it.
    observers,
};
pub const Differences = std.EnumSet(Difference);

fn audit(node: *NodeBase) void {
    const differences = chainDifferences(node);
    if (differences.count() == 0) return;
    var names: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&names);
    var it = differences.iterator();
    while (it.next()) |difference| writer.print(" {s}", .{@tagName(difference)}) catch break;
    std.debug.panic("dom.plain_teardown: a {s} was to be freed the plain way, and its own teardown would have changed:{s} - a level of its State chain declares a plain_teardown it no longer has, or a node is marked in none of its words", .{ node.instance().vtable.name, writer.buffered() });
}

/// Run `node`'s whole destruction chain, say what it changed that a plain free would not have, and
/// put everything back. For a node that stands, whose content is released: what the chain frees
/// stays freed. Debug builds only.
pub fn chainDifferences(node: *NodeBase) Differences {
    if (!audits) @compileError("the audit is a Debug build's");
    var differences: Differences = .empty;
    const instance = node.instance();
    const scope = runtime.BrowserScope.ofInstance(instance);
    const counts = documentCountsOf(node);

    const state = @as([*]u8, @ptrCast(instance.state))[0..instance.vtable.state_size];
    var kept_state: [max_state_bytes]u8 = undefined;
    @memcpy(kept_state[0..state.len], state);
    const kept_bits = SlabAllocator.lifecycleBitsOf(instance);
    const kept_memory = scope.dom_memory;
    const kept_counts: ?refcount.DocumentCounts = if (counts) |c| c.* else null;
    const kept_live = instance_bridge.entryCount(scope);
    const heap = scope.existingHeapEngine();

    // What the chain tells others of, and leaves no trace of here.
    if (engine.hasWrapper(instance)) differences.insert(.wrapper);
    if (@import("intersection_targets.zig").isObserved(instance)) differences.insert(.observers);

    // A detached root's leaving its document can queue the document's own teardown: `freeRoot`
    // tells it, once.
    node.rc_flags.foreign = false;
    const watched = if (heap) |h| h.watchFrees() else false;
    _ = runtime.instance_lifecycle.markCleanupStarted(instance);
    if (instance.vtable.deinit) |deinit| deinit(instance);
    const freed = if (watched) heap.?.endFreeWatch() else 0;

    const base_at = node_base.offset_in_state;
    const base_end = base_at + @sizeOf(NodeBase);
    if (!std.mem.eql(u8, state[0..base_at], kept_state[0..base_at]) or !std.mem.eql(u8, state[base_end..], kept_state[base_end..state.len])) differences.insert(.state);
    if (node.live != 0) differences.insert(.level);
    if (!runtime.instance_lifecycle.isCleanedUp(instance)) differences.insert(.cleanup);
    if (scope.dom_memory.held() + instance_bridge.storageBytes(instance) != kept_memory.held()) differences.insert(.dom_memory);
    if (counts) |c| {
        var expected = kept_counts.?;
        expected.referencing_nodes -|= 1;
        if (!std.meta.eql(c.*, expected)) differences.insert(.document_counts);
        c.* = kept_counts.?;
    }
    const live = instance_bridge.entryCount(scope);
    if (live + 1 != kept_live) differences.insert(.live_nodes);
    if (freed != 0) differences.insert(.freed_block);

    @memcpy(state, kept_state[0..state.len]);
    SlabAllocator.setLifecycleBits(instance, kept_bits);
    scope.dom_memory = kept_memory;
    if (scope.existingTable(.node_bases, instance_bridge.Bridge)) |bridge| _ = bridge.live.fetchAdd(kept_live -| live, .monotonic);
    return differences;
}

// Tests: tests/dom/parse2_plain_teardown_test.zig, tests/html/parse2_plain_words_test.zig,
// tests/runtime/parse2_plain_teardown_of_test.zig.
