//! The style engine of a Document (Blink's StyleEngine): which style sheets
//! apply to it, in CSSOM's "final CSS style sheets" order, and the computed
//! style of each of its elements, resolved when something asks.
//!
//! Sheets. The elements that own sheets (style and link) register as
//! candidates while they are connected - Blink's AddStyleSheetCandidateNode
//! / RemoveStyleSheetCandidateNode - and bump `sheets_version` whenever
//! their sheet changes. The active sheets are rebuilt from the candidates,
//! in tree order, the first time style is asked for after a change: each
//! enabled sheet whose media matches (CSSOM 6.2 and the "add a CSS style
//! sheet" disabled-flag steps), its @import sheets substituted where their
//! rules stand (Cascade 5 6.1), with the author layers ordered per 6.4.3.
//!
//! Computed style. WebKit's Element::resolveComputedStyle shape: walk the
//! element's flat-tree ancestors, resolve from the rootmost one whose
//! cached style is missing, stale or volatile, downward, caching each in
//! the element's own ElementStyle. A cached style is valid while its key
//! still holds (design section 5.1) - the document's DOM tree version
//! (which every mutation already moves), the engine's generation (sheets,
//! their contents, the media environment) and the document's focus, hover,
//! active and target elements - unless matching read per-element dynamic
//! state (5.3), which makes it volatile. All of it is pulled when a style
//! is read: no mutation path runs any of this code.
//!
//! Shadow trees (CSS Scoping 3): each connected shadow tree's sheets are a
//! scope of their own - matched against the tree's elements, their :host
//! rules against the host - ordered by tree context (Cascade 5 6.1: for
//! normal declarations the outer context wins, for important ones the
//! inner); the document's sheets do not apply in a shadow tree. Slot
//! assignment, which can change with no mutation, moves the slot version,
//! part of every cached style's key. ::slotted() rules of a slot's tree
//! apply to the elements assigned to the slot, after flattening, and
//! ::part() rules of a host's tree to the elements of its shadow tree with
//! those part names, including exportparts names forwarded through successive
//! hosts. Exported pseudo-element matching is not implemented yet.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#css-style-sheet-collections
//! Spec: https://drafts.csswg.org/css-cascade-5/#value-stages
//! Spec: https://drafts.csswg.org/css-scoping-1/#flattening

const std = @import("std");
const sorting = @import("sorting");
const dropping = @import("dropping");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
/// The JavaScript engine protocol: `holdTeardowns`, a TreeStyleReader
/// scope's rule that no script runs (`engine` names the style engine here).
const script_engine = @import("engine");
const interfaces = @import("interfaces");
const css = @import("css");
const NodeBase = @import("../node_base.zig").NodeBase;
const instance_bridge = @import("../instance_bridge.zig");
const element_data = @import("../element_data.zig");
const details_contents = @import("../details_contents.zig");
const character_data = @import("../character_data.zig");
const refcount = @import("../refcount.zig");
const script_timing = @import("../script_timing.zig");
const document_internals = @import("../document_internals.zig");
const focused_area = @import("../focused_area.zig");
const pointer_states = @import("../pointer_states.zig");
const target_element = @import("../target_element.zig");
const slot_helpers = @import("../slot_helpers.zig");
const custom_elements = @import("../custom_elements.zig");
const tree_scope = @import("../tree_scope.zig");
const navigable_container = @import("../navigable_container.zig");
const frame_reads = @import("../frame_reads.zig");
const platform = @import("platform");
const container_sizes = @import("container_sizes.zig");
const remembered_sizes = @import("remembered_sizes.zig");
const scroll_snaps = @import("scroll_snaps.zig");
const timeline_names = @import("timeline_names.zig");
const top_layer_mod = @import("../top_layer.zig");
const svg_use_shadow = @import("../svg_use_shadow.zig");
const view_transition_tree = @import("../view_transitions.zig");
const selector_matching = @import("../selector_matching.zig");
const attribute_names = @import("../attribute_names.zig");
const attribute_values = @import("../attribute_values.zig");
const html_pseudo_classes = @import("../html_pseudo_classes.zig");
const inspector_probes = @import("../inspector_probes.zig");
const hooks = @import("hooks.zig");
const sheet_mod = @import("sheet.zig");
const style_rules = @import("rules.zig");
const inspect_mod = @import("inspect.zig");
const ua_sheet = @import("ua_sheet.zig");
const element_style = @import("element_style.zig");
const held_style = @import("held_style.zig");
const read_environment = @import("read_environment.zig");
const text_facts = @import("text_facts.zig");
const TextFacts = text_facts.TextFacts;
const custom_names = @import("custom_names.zig");
const custom_carry = @import("custom_carry.zig");
pub const HeldStyle = held_style.HeldStyle;
// H-R3-ENGINE-KEY / H-R3-ENGINE-RESOLVE (lane rendering3): Web Animations.
const animations = struct {
    const effect_stack = @import("../animations/effect_stack.zig");
    const css_transitions = @import("../animations/css_transitions.zig");
    const css_animations = @import("../animations/css_animations.zig");
    const registry = @import("../animations/registry.zig");
};
const environment_variables = @import("environment_variables.zig");
pub const resource_loading = @import("resource_loading.zig");
const font_hints = @import("font_hints.zig");
const dimension_hints = @import("dimension_hints.zig");
const list_hints = @import("list_hints.zig");
const generated_text = @import("generated_text.zig");
const font_figures = @import("font_figures.zig");
const svg_hints = @import("svg_hints.zig");
const smil_animations = @import("../smil/document_animations.zig");
pub const available_images = @import("available_images.zig");
const matched_properties_cache = @import("matched_properties_cache.zig");
const match_sharing = @import("match_sharing.zig");
const restyle_memo = @import("restyle_memo.zig");
const invalidation = @import("invalidation.zig");
const designations = @import("designations.zig");
const ancestor_filter = @import("ancestor_filter.zig");
/// Why each full-document style update ran (GitHub #427).
pub const update_counts = @import("update_counts.zig");

const ComputedStyle = css.computed_style.ComputedStyle;
const CustomProperties = css.custom_properties.CustomProperties;
const MediaValues = css.media_queries.MediaValues;
const Matched = css.cascade.Matched;
const SheetRecord = sheet_mod.SheetRecord;
const Contents = sheet_mod.Contents;
const ElementStyle = element_style.ElementStyle;
const Key = element_style.Key;

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";
const mathml_namespace = "http://www.w3.org/1998/Math/MathML";

pub const Error = Allocator.Error;

/// `Unsized`: the style asks how large a query container is, which nobody knows
/// yet (container_sizes.zig). Nothing was kept of it: who reads it has the
/// document laid out and reads it again (`readUnsized`).
const ResolveError = Error || error{Unsized};

/// A document's MediaQueryLists (CSSOM View 4.2).
pub const MediaQueryLists = @import("../live_range_list.zig").LiveList(*runtime.Instance);
const media_texts = @import("media_texts.zig");
const text_sheets = @import("text_sheets.zig");
const sheet_says = @import("sheet_says.zig");
const Says = sheet_says.Says;

/// The style sheet of an element or a processing instruction that is in the
/// document, at its owner's place among the others (GitHub #1119).
const SheetOwner = struct {
    /// Held by a count while the entry is here. Its owner is `owner_node`.
    record: *SheetRecord,
    /// The root of the tree the owner is in: the document, or a shadow root.
    root: *NodeBase,
    /// Grows along the list. The record has it too (`SheetRecord.owner_rank`):
    /// by it the entry is found, wherever in the list it is by now.
    rank: u64,

    /// The rank of the first entry a list is given, and what is between two
    /// that come one after the other: room for 2^30 more before, and for 30
    /// one inside the other between any two.
    const first_rank: u64 = 1 << 62;
    const rank_step: u64 = 1 << 32;

    /// The owner, as a node of the tree. Null between its removal and its
    /// removing steps, which take the entry out.
    fn connected(self: SheetOwner) ?*NodeBase {
        const node = instance_bridge.getNodeBase(self.record.owner_node orelse return null) orelse return null;
        return if (node.is_connected) node else null;
    }

    /// Whether the owner is inside `node`, or in a shadow tree there.
    fn isInside(self: SheetOwner, node: *NodeBase) bool {
        return shadowIncludingInclusiveAncestor(node, self.connected() orelse return false);
    }

    fn compareRank(rank: u64, self: SheetOwner) std.math.Order {
        return std.math.order(rank, self.rank);
    }
};

/// A list of `reportMediaQueryChanges`, which may be gone when its turn comes.
const Owner = struct {
    element: *runtime.Instance,
    generation: u64,

    fn live(self: Owner) bool {
        return runtime.SlabAllocator.generationOf(self.element) == self.generation;
    }
};

/// One sheet in the cascade, in final order.
const ActiveSheet = struct {
    /// Held while the active sheets are: a sheet removed since they were
    /// built is still here, and freed, when they are next rebuilt.
    record: *SheetRecord,
    /// Held with them, where they are of a text that several sheets have: the
    /// record may have left it since.
    same: ?*text_sheets.TextSheet,
    contents: *Contents,
    contents_version: u64,
    /// Order of appearance base: the sheet's index, shifted past every rule
    /// position in it.
    order_base: u32,
    /// Each of the sheet's layers' place in the document's author layer
    /// order.
    layer_order: []u16,
    /// The layer an `@import ... layer(...)` put the whole sheet in.
    import_layer: ?u16,
    /// Where it stands, for one that has an @scope with no prelude, which is
    /// about the parent of the sheet's owner node (`beginScopes`): which node that
    /// is, by its generation, which is no other's. 0 for any other sheet, and for
    /// one with no owner node: that is about the root of its tree.
    place: u64,
    /// What `contents` say of themselves (`Contents.facts`): they may be freed when
    /// the next build asks it of this one, where the sheet was edited since.
    facts: Contents.Facts,
    use: Use,

    /// What `uses` says of the sheet.
    const Use = enum(u8) {
        /// It counts this one, beside another tree's.
        again,
        /// It counts this one, which was the first.
        first,
        /// It does not count this one: it counts another document's, or this one is
        /// no tree's any more (`uncount`).
        uncounted,
    };

    /// The count that this one is in.
    fn uses(self: *const ActiveSheet) *sheet_mod.ActiveUses {
        return if (self.same) |same| &same.active else &self.record.active;
    }
};

/// A shadow tree's sheets in the cascade (CSS Scoping 3: a shadow root's
/// style sheets apply to its tree, :host rules to its host, ::slotted rules
/// to what its slots are assigned).
const Scope = struct {
    /// The shadow root, weakly: a later build reads it to reach a tree whose
    /// sheets went away (`restyleChanged`), and a root freed since reads null.
    ref: slot_helpers.NodeRef,
    /// Its shadow-including depth: 1 for a shadow tree in the document, 2
    /// for one inside it (Cascade 5 6.1 "Context").
    depth: u16,
    /// Whether each sheet of it reports its changes to the document
    /// (`Active.reported`).
    reported: bool = true,
    /// None, where it has some and all are disabled or for other media.
    sheets: std.ArrayList(ActiveSheet) = .empty,
    watched: Watches = .{},
    /// The path that its elements' are below, of the memo's `run`
    /// (`treePath`); `unknown` before one was asked for.
    path: match_sharing.Path = match_sharing.unknown,
    path_run: u32 = 0,

    fn deinit(self: *Scope, allocator: Allocator) void {
        freeSheets(allocator, &self.sheets);
        self.watched.deinit(allocator);
    }

    /// Whether its tree is before that of `other` in shadow-including tree order.
    fn precedes(_: void, self: *const Scope, other: *const Scope) bool {
        return nodePrecedes(self.ref.node, other.ref.node, null);
    }

    /// Whether its sheets' rules and flags are the ones that it was built from.
    fn current(self: *const Scope) bool {
        return Active.treeCurrent(self.sheets.items, &self.watched);
    }
};

/// `precedes`, where a type has one of its own.
const nodePrecedes = precedes;

/// The names that styles of the document have had for their animation-name since every style was last made anew for its sheets, whether there were keyframes
/// of the name or not. `@keyframes` of another name that come to the document's sheets, or go, change no style; until GitHub #1318 they had every element
/// styled again, and the page laid out whole. Gecko asks the same of its device (animation_name_may_be_referenced, servo/components/style/invalidation/
/// stylesheets.rs). Blink styles again where an animation did not begin for the want of its keyframes, and tells its running animations of the others
/// (ScopedStyleResolver::KeyframesRulesAdded); WebKit tells the running ones of the name (Document::keyframesRuleDidChange).
const AnimationNames = struct {
    /// OWNED.
    // tombstones: none - they go all at once
    names: std.StringHashMapUnmanaged(void) = .empty,
    /// There are more than are kept, or there was no memory for one: any name may be among them.
    any: bool = false,

    /// Pages have a handful; one that makes a name for each element is asked nothing.
    const most = 256;

    fn note(self: *AnimationNames, allocator: Allocator, name: []const u8) void {
        if (self.any or self.names.contains(name)) return;
        self.any = true;
        if (self.names.count() == most) return;
        const own = allocator.dupe(u8, name) catch return;
        self.names.put(allocator, own, {}) catch return allocator.free(own);
        self.any = false;
    }

    fn has(self: *const AnimationNames, name: []const u8) bool {
        return self.any or self.names.contains(name);
    }

    fn clear(self: *AnimationNames, allocator: Allocator) void {
        var names = self.names.keyIterator();
        while (names.next()) |name| allocator.free(name.*);
        self.names.clearAndFree(allocator);
        self.any = false;
    }
};

/// Every top-level sheet that the build of a tree's sheets looked at - the
/// disabled ones and those whose media did not match too - with the version it
/// saw, held: a sheet enabled again or edited moves its version.
const Watches = struct {
    list: std.ArrayList(Watched) = .empty,

    const Watched = struct { record: *SheetRecord, version: u64 };

    fn add(self: *Watches, allocator: Allocator, record: *SheetRecord) Error!void {
        try self.list.append(allocator, .{ .record = record, .version = record.contents_version });
        record.ref();
    }

    fn current(self: *const Watches) bool {
        for (self.list.items) |w| if (w.record.contents_version != w.version) return false;
        return true;
    }

    fn same(self: *const Watches, other: *const Watches) bool {
        if (self.list.items.len != other.list.items.len) return false;
        for (self.list.items, other.list.items) |a, b| if (a.record != b.record or a.version != b.version) return false;
        return true;
    }

    fn deinit(self: *Watches, allocator: Allocator) void {
        for (self.list.items) |w| w.record.unref();
        self.list.deinit(allocator);
    }
};

fn freeSheets(allocator: Allocator, sheets: *std.ArrayList(ActiveSheet)) void {
    _ = uncount(sheets.items);
    for (sheets.items) |s| {
        allocator.free(s.layer_order);
        if (s.same) |same| same.release();
        s.record.unref();
    }
    sheets.deinit(allocator);
}

/// `sheets` are no tree's from here on: whether one of them is in none at all, as
/// far as is known, and may be freed.
fn uncount(sheets: []ActiveSheet) bool {
    var left = false;
    for (sheets) |*s| {
        if (s.use == .uncounted) {
            left = true;
            continue;
        }
        s.use = .uncounted;
        const uses = s.uses();
        uses.count -= 1;
        if (uses.count != 0) continue;
        uses.engine = null;
        left = true;
    }
    return left;
}

/// What is known of a build of the active sheets, once it was asked: a byte,
/// where a `?bool` is two (the engine is embedded in Document's state, whose
/// size is pinned).
const Asked = enum(u8) {
    unknown,
    no,
    yes,

    fn answer(self: Asked) ?bool {
        return if (self == .unknown) null else self == .yes;
    }

    fn of(found: bool) Asked {
        return if (found) .yes else .no;
    }

    /// Some trees' sheets are others: the ones that went `had` it, the ones that
    /// came `has`. An answer of the others is not looked for here.
    fn after(self: *Asked, had: bool, has: bool) void {
        switch (self.*) {
            .unknown => {},
            .no => if (has) {
                self.* = .yes;
            },
            .yes => if (had and !has) {
                self.* = .unknown;
            },
        }
    }
};

const Active = struct {
    sheets_version: u64,
    media: MediaValues,
    quirks: bool,
    /// The document tree's sheets.
    sheets: std.ArrayList(ActiveSheet) = .empty,
    /// Each connected shadow tree's that has any, an enabled one or not: a tree's
    /// sheets are its own, and a build makes those anew that changed
    /// (`rebuildTrees`).
    scopes: Scopes = .{},
    /// Whether an author sheet here styles ::before, ::after or ::marker
    /// (generatedPseudoRules).
    generated_pseudo_rules: Asked = .unknown,
    /// Whether another size of the viewport may choose other rules
    /// (viewportRules).
    viewport_rules: Asked = .unknown,
    /// Whether a sheet here has a style rule inside @starting-style
    /// (startingStyleRules).
    starting_style_rules: Asked = .unknown,
    /// Whether a selector here, the user agent's included, names the style
    /// attribute (`styleAttributeNamed`).
    style_attribute_named: Asked = .unknown,
    /// Whether a sheet here has an @container that asks for a container's
    /// custom property (`containersAskFor`).
    container_styles: Asked = .unknown,
    /// Whether a sheet here declares an @property rule whose condition
    /// holds (propertyRegistry). A build is made for one set of sheets, their
    /// contents and the media values, all an @property rule's registration
    /// depends on (GitHub #436).
    property_rules: Asked = .unknown,
    /// Whether every sheet of the document tree that the build looked at reports a
    /// change of its contents to this document (`sheetDocument`): such a change
    /// moves the engine's sheets version (animationsSheetChanged). `reported`.
    own_reported: bool = false,
    /// The document tree's (`Watches`).
    watched: Watches = .{},

    fn deinit(self: *Active, allocator: Allocator) void {
        freeSheets(allocator, &self.sheets);
        self.scopes.deinit(allocator);
        self.watched.deinit(allocator);
    }

    /// The sheets of the shadow tree whose root is `root`, if it has any. It
    /// was looked for among all of them, for each element of a component and
    /// each tree that its rules may be in (GitHub #1123).
    fn scopeOf(self: *Active, root: *NodeBase) ?*Scope {
        return self.scopes.getPtr(root);
    }

    /// The shadow trees with a sheet of which `fact` is so, or all, in
    /// shadow-including tree order.
    fn scopesWith(self: *const Active, allocator: Allocator, comptime fact: ?std.meta.FieldEnum(Contents.Facts)) Error!std.ArrayList(*const Scope) {
        var out: std.ArrayList(*const Scope) = .empty;
        errdefer out.deinit(allocator);
        for (self.scopes.values()) |*scope| {
            if (fact) |wanted| if (!@field(factsOf(scope.sheets.items), @tagName(wanted))) continue;
            try out.append(allocator, scope);
        }
        sorting.stable(*const Scope, out.items, {}, Scope.precedes);
        return out;
    }

    /// Whether every sheet the build looked at reports a change of its contents to
    /// this document, a shadow tree's too: then the sheets version alone says that
    /// the build is current, and no sheet is compared (`contentsFresh`; GitHub
    /// #436). False when a sheet reports to another document or to none - a
    /// constructed sheet a shadow tree kept across documents (ShadowRoot's
    /// adopting steps keep a template's) - whose changes only its contents version
    /// shows.
    inline fn reported(self: *const Active) bool {
        return self.own_reported and self.scopes.unreported() == 0;
    }

    /// Whether every sheet's rules and flags are the ones it was built from.
    fn contentsCurrent(self: *const Active) bool {
        if (!treeCurrent(self.sheets.items, &self.watched)) return false;
        for (self.scopes.values()) |*scope| if (!scope.current()) return false;
        return true;
    }

    /// The same of one tree's.
    fn treeCurrent(sheets: []const ActiveSheet, watched: *const Watches) bool {
        for (sheets) |s| if (s.record.contents_version != s.contents_version) return false;
        return watched.current();
    }

    /// What was asked of the sheets, after one tree has `new` where it had `old`.
    fn answersAfter(self: *Active, old: TreeSheets, new: TreeSheets) void {
        const had = old.facts();
        const has = new.facts();
        self.generated_pseudo_rules.after(had.generated, has.generated);
        self.viewport_rules.after(had.viewport, has.viewport);
        self.starting_style_rules.after(had.starting, has.starting);
        self.style_attribute_named.after(had.style_attribute, has.style_attribute);
        self.container_styles.after(had.container_styles, has.container_styles);
        // Whether one holds is asked with the others.
        if (had.properties or has.properties) self.property_rules = .unknown;
    }
};

/// One tree's part of a build.
const TreeSheets = struct {
    sheets: []const ActiveSheet = &.{},
    watched: []const Watches.Watched = &.{},

    /// None for a tree without any.
    fn of(scope: ?*const Scope) TreeSheets {
        const known = scope orelse return .{};
        return .{ .sheets = known.sheets.items, .watched = known.watched.list.items };
    }

    /// What its sheets say of themselves, and whether the viewport's size chooses
    /// among them.
    fn facts(self: *const TreeSheets) Contents.Facts {
        var all = factsOf(self.sheets);
        for (self.watched) |w| if (w.record.mediaList()) |media| if (media.readsViewport()) {
            all.viewport = true;
        };
        return all;
    }
};

fn factsOf(sheets: []const ActiveSheet) Contents.Facts {
    var all: Contents.Facts = .{};
    for (sheets) |*s| all = all.both(s.facts);
    return all;
}

/// The shadow trees that have sheets, by root, in no order that says anything. A
/// word in the engine, which is embedded in Document's state, whose size is pinned
/// (tests/dom/style_engine_size_test.zig): most documents have none.
const Scopes = struct {
    held: ?*Held = null,

    const Held = struct {
        map: std.AutoArrayHashMapUnmanaged(*NodeBase, Scope) = .empty,
        /// Those of which not every sheet reports to the document (`Scope.reported`).
        unreported: u32 = 0,
    };

    fn deinit(self: *Scopes, allocator: Allocator) void {
        const held = self.held orelse return;
        for (held.map.values()) |*scope| scope.deinit(allocator);
        held.map.deinit(allocator);
        allocator.destroy(held);
        self.held = null;
    }

    inline fn count(self: *const Scopes) usize {
        return if (self.held) |held| held.map.count() else 0;
    }

    inline fn unreported(self: *const Scopes) u32 {
        return if (self.held) |held| held.unreported else 0;
    }

    inline fn keys(self: *const Scopes) []*NodeBase {
        return if (self.held) |held| held.map.keys() else &.{};
    }

    inline fn values(self: *const Scopes) []Scope {
        return if (self.held) |held| held.map.values() else &.{};
    }

    inline fn getPtr(self: *const Scopes, root: *NodeBase) ?*Scope {
        return if (self.held) |held| held.map.getPtr(root) else null;
    }

    inline fn contains(self: *const Scopes, root: *NodeBase) bool {
        return self.getPtr(root) != null;
    }

    /// Room for `more` trees beside those there are.
    fn reserve(self: *Scopes, allocator: Allocator, more: usize) Error!void {
        if (more == 0) return;
        const held = self.held orelse made: {
            const made = try allocator.create(Held);
            made.* = .{};
            self.held = made;
            break :made made;
        };
        try held.map.ensureUnusedCapacity(allocator, more);
    }

    /// The tree at `root` has the sheets of `new`, or none. What it had, the
    /// caller's to free. There is room for one more (`reserve`).
    fn replace(self: *Scopes, root: *NodeBase, new: ?Scope) ?Scope {
        const held = self.held orelse {
            invariant.assert(new == null, @src());
            return null;
        };
        const place = held.map.getPtr(root);
        const old: ?Scope = if (place) |scope| scope.* else null;
        if (old) |scope| held.unreported -= @intFromBool(!scope.reported);
        if (new) |scope| {
            held.unreported += @intFromBool(!scope.reported);
            if (place) |there| there.* = scope else held.map.putAssumeCapacityNoClobber(root, scope);
        } else if (place != null) _ = held.map.swapRemove(root);
        return old;
    }
};

/// What became of one tree's sheets.
const TreeChange = struct {
    /// Its root; null for a tree that is no more in the document.
    root: ?*NodeBase,
    old: []const ActiveSheet = &.{},
    new: []const ActiveSheet = &.{},
};

/// The rules of sheets that were edited one by one, each sheet's compiled as if
/// they were one (`SheetRecord.Edits`).
const EditedRules = struct {
    list: std.ArrayList(One) = .empty,
    /// Some block of declarations went, or was written to: what holds one by its
    /// address has another there now.
    blocks_go: bool = false,

    const One = struct { record: *const SheetRecord, version: u64, contents: *Contents };

    fn deinit(self: *EditedRules, allocator: Allocator) void {
        for (self.list.items) |*one| one.contents.destroy();
        self.list.deinit(allocator);
    }

    /// Those of `record` since the contents of `version`; null where more than
    /// style rules changed, or a rule that reaches further than what it names:
    /// one that is found by a name, or gives the layers their order.
    fn of(self: *EditedRules, allocator: Allocator, record: *const SheetRecord, version: u64) ?*Contents {
        // Most often each tree that has the sheet asks.
        for (self.list.items) |*one| if (one.record == record and one.version == version) return one.contents;
        const edits = record.editsSince(version) orelse return null;
        const contents = Contents.compile(allocator, edits.rules.items, .{ .quirks = record.mode.quirks }) catch return null;
        if (contents.facts().named or contents.layers.items.len != 0 or contents.imports.items.len != 0) {
            contents.destroy();
            return null;
        }
        self.list.append(allocator, .{ .record = record, .version = version, .contents = contents }) catch {
            contents.destroy();
            return null;
        };
        if (!edits.only_came) self.blocks_go = true;
        return contents;
    }
};

/// What became of the sheets of a document's trees since its active ones were
/// built: what the next build makes again (GitHub #1123). Each tree's sheets are
/// its own. Every one was made again for each sheet that came to any: one more
/// component among 500 took 5.4 million instructions, and among 2,000 41 million.
/// Blink's StyleEngine has the changed trees in dirty_tree_scopes_, and the
/// document's as document_scope_dirty_ (MarkTreeScopeDirty, core/css/
/// style_engine.cc); WebKit has a Style::Scope at each shadow root, with its own
/// pending update (style/StyleScope.cpp), and Gecko the AuthorStyles of each,
/// which are flushed alone (servo/components/style/author_styles.rs). Read for
/// the design.
const SheetChanges = struct {
    /// Any tree's may be others.
    all: bool = false,
    document_tree: bool = false,
    /// The contents of a sheet that was made by script are: those of the trees
    /// that have it (`markChangedContents`).
    contents: bool = false,
    /// The shadow trees, by root, each held weakly: one that a sheet's owner came
    /// to or left, whose root adopted others, or that came into the document or
    /// left it with some.
    trees: TreeRefs = .empty,

    fn clear(self: *SheetChanges, allocator: Allocator) void {
        self.all = false;
        self.document_tree = false;
        self.contents = false;
        if (self.trees.count() > 64) self.trees.clearAndFree(allocator) else dropping.all(&self.trees);
    }
};

/// Shadow roots, each held weakly.
const TreeRefs = std.AutoArrayHashMapUnmanaged(*NodeBase, slot_helpers.NodeRef);

pub const StyleEngine = struct {
    allocator: Allocator,
    /// The sheets of the elements in the document, in shadow-including tree
    /// order.
    owners: std.ArrayList(SheetOwner) = .empty,
    /// The state few documents use, made on first use (WebKit's
    /// DocumentRareData pattern): the engine is embedded in Document's state,
    /// which sits just under its allocation size class.
    rare: ?*Rare = null,
    /// The matched-properties cache (matched_properties_cache.zig), made at
    /// the first style whose cascade wrote a group of its own: nearly every
    /// document that resolves a style makes one, so it is no Rare state. Its
    /// word was the slot version's, which moved to Rare: only documents with
    /// slots move it (tests/dom/style_engine_size_test.zig).
    matched_properties: ?*matched_properties_cache.MatchedPropertiesCache = null,
    /// Moves on every change to the set of sheets or one of their flags
    /// (owners connecting and disconnecting, media, disabled, title).
    sheets_version: u64 = 1,
    active: ?Active = null,
    /// Moves every time the active sheets are rebuilt, and when the page's
    /// supported color schemes change: part of each cached style's key.
    generation: u64 = 1,
    /// A style read of this document is resolving: nothing it reaches may
    /// read style again (the active sheets and the lineage's caches are in
    /// use). Checked in Debug builds (`enterResolution`).
    resolving: bool = false,
    /// HTML 4.2.5.1, "the page's supported color schemes": the color scheme
    /// support the first valid color-scheme meta element names
    /// (`Support.none` for null), as of the last style read that found
    /// `page_colors_dirty` set. The engine is embedded in Document's
    /// state, so both bytes sit in this struct's tail padding: see
    /// tests/dom/style_engine_size_test.zig before adding a field.
    page_color_schemes: css.color_scheme.Support = .none,
    /// A color-scheme meta element was inserted into or removed from the
    /// document, or changed its name or content, since `page_color_schemes`
    /// was found ("user agents must re-run the above algorithm"): the next
    /// style read runs it, once for a whole batch of changes (Blink's
    /// Document::ColorSchemeMetaChanged and WebKit's
    /// metaElementColorSchemeChanged walk on every change). Or the colors that
    /// the body names for the document's links may be others
    /// (`linkColorsChanged`), which are found at the same time. Set at first:
    /// nothing has run it for this document.
    page_colors_dirty: bool = true,
    /// Whether the animations of the document's drawings declare anything
    /// (dom.smil.document_animations `settle`), which `prepare` asks before
    /// it takes the key of a read: `unknown` until then, and since one of them
    /// came, went, or says another thing.
    drawings: enum(u8) { unknown, still, animated } = .unknown,
    /// A registered sheet owner moved by DOM "move" (`movingSteps`): it ran
    /// no removing or insertion steps, so `owners` may be out of tree order
    /// until `orderOwners` sorts it - once, at the next read of the list.
    /// A byte of the tail padding, as the two above.
    owners_unordered: bool = false,
    /// Script asked for the object of an owner's sheet (objects.zig
    /// `sheetObject`): the document's walk names those that live. Never
    /// cleared. A byte of the tail padding, as the three above.
    names_sheet_objects: bool = false,
    /// An owner's sheet has left: the next one may have its text
    /// (`sheetOfText`). Never cleared. A byte of the tail padding, as the four
    /// above.
    lost_owners: bool = false,

    /// What `rare` holds.
    pub const Rare = struct {
        /// The viewport's size moved since the active sheets were built, as
        /// far as an update knows (`viewportMoved`).
        viewport_moved: bool = false,
        /// Moves at every build of the active sheets that keeps the
        /// generation (a change scoped to some styles, `restyleChanged`), for
        /// what proves a style by what it was made with (`ProofStamp`).
        rules_epoch: u64 = 0,
        /// Moves at every build of the active sheets after which a rule may be
        /// freed, or found by another name: with the generation it keys what
        /// holds a rule by address - the matched-properties cache's entries, a
        /// CSS animation's keyframes (`rulesEpoch`) - so none outlives the rule
        /// block it names. One where a sheet came to a tree or left it that
        /// others have too does not.
        blocks_epoch: u64 = 0,
        /// Moves at every build of the active sheets that gave the document's own tree
        /// others, or any tree's sheet other rules: what was read of their selectors
        /// is of that build (`mentionsEpoch`).
        own_epoch: u64 = 0,
        /// Moves where the document's own sheets have other @font-face rules after a build that kept the generation (`faceRulesEpoch`).
        face_rules_epoch: u64 = 0,
        /// What the styles of the document name for their animations.
        animation_names: AnimationNames = .{},
        /// CSSOM View 4.2: the MediaQueryList objects whose document this
        /// is, in the order they were created - raw back links, by a link in
        /// each list, which takes itself out in its own teardown. The engine
        /// never keeps a list alive.
        media_query_lists: MediaQueryLists = .empty,
        /// The last texts matchMedia() was asked for, parsed.
        media_texts: media_texts.MediaTexts = .{},
        /// The sheets of its style elements by their texts.
        text_sheets: text_sheets.TextSheets = .{},
        changed: SheetChanges,
        /// The shadow roots in the document that have adopted sheets.
        adopting: TreeRefs = .empty,
        /// CSSOM 6.2's preferred CSS style sheet set name once something
        /// changed it - HTML's default-style pragma - owned. Null until then:
        /// it is the first titled persistent sheet's title (buildActive).
        /// CSSOM's "last CSS style sheet set name" has no field: nothing
        /// selects a set (selectedStyleSheetSet left CSSOM), so it stays null.
        preferred_set_name: ?[]u8 = null,
        /// Values 5 §9.4: one document mapping, allocated only when a
        /// non-fixed random value is computed. The seed owns no handles.
        random_seed: ?[32]u8 = null,
        /// The environment revision the cached styles were computed with
        /// (hooks.environmentRevision; 0 until a provider reports one).
        environment_revision: u64 = 0,
        /// The last observed Document-owned top-layer entry revision.
        top_layer_revision: u64 = 0,
        /// The moves of the generation of which the layout hears element by element,
        /// less the times that it is to read every style and the generation stays
        /// (`layoutGeneration`, `layoutReadsAll`).
        generations_told: @FieldType(StyleEngine, "generation") = 0,
        /// The moves of the generation after which an element may match something else,
        /// and what is made of the same rules is the same (`valuesGeneration`).
        matches_moved: @FieldType(StyleEngine, "generation") = 0,
        /// Whether this document has a fullscreen element, as of the
        /// top-layer revision `fullscreen_revision`: Fullscreen 5.2's
        /// user-agent sheet is matched only then (`observeFullscreen`).
        fullscreen_rules: bool = false,
        fullscreen_revision: u64 = 0,
        /// How large the paper is that a document is for which no window shows (`setPaper`).
        paper: ?Paper = null,
        /// What is known of the frame that the document is in (`observeFrame`).
        frame: enum(u8) {
            /// Nobody has asked: no animation is declared, or the document has no view yet.
            unasked,
            /// It is in none, and stays so.
            none,
            shown,
            hidden,
        } = .unasked,
        /// Used style resources, absent on documents with no resource
        /// values. Kept out of the embedded StyleEngine's size class.
        resources: ?*resource_loading.State = null,
        /// HTML's completed image cache is independent of CSS interest:
        /// making it never schedules a style walk or a rendering turn.
        images: ?*available_images.Cache = null,
        /// Properties and Values §2.1: document registrations, allocated only
        /// when a script or an active document stylesheet registers a name.
        property_registry: ?*css.property_registry.Registry = null,
        property_registry_generation: ?u64 = null,
        /// The registrations as the cascade reads them, each initial value
        /// computed once (css.registered_properties; lane vars1b2), for the
        /// registry version and viewport in `registered_key`. One reference
        /// held; every style computed with it holds its own.
        registered: ?*css.registered_properties.Snapshot = null,
        registered_key: RegisteredKey = .{},
        /// CSS Transitions and CSS Animations from style: whether the
        /// document declares any, and what its last step-16 style update saw
        /// (`AnimationGate`).
        animations: AnimationGate = .{},
        /// SVG 2 §6.6: the presentation-attribute hints elements with equal
        /// presentation attributes share (svg_hints.Cache; Blink's
        /// PresentationAttributeCache). Made at the first SVG hint.
        svg_hints: ?*svg_hints.Cache = null,
        /// Moves whenever a slot's assigned nodes change (DOM "assign
        /// slottables"): part of each cached style's key, since a slotted
        /// element inherits from its slot. 1 while the engine has no Rare
        /// (StyleEngine.slotVersion).
        slot_version: u64 = 1,
        /// CSS View Transitions 1 §7.1.1: the document's view transition
        /// state (dom.view_transitions) and its "dynamic view transition
        /// style sheet", a user-agent origin sheet after the global one
        /// (html.css's View Transitions section), matched for pseudo-elements
        /// only (`collectMatched`). Null while no transition wrote rules.
        view_transitions: @import("../view_transitions.zig").DocumentState = .{},
        view_transition_sheet: ?*Contents = null,
        /// `StyleEngine.linkColors`.
        link_colors: css.color.LinkColors = .{},
        /// The document is in quirks mode, and a table came into it: a table that no rule gives a color has that of the body (`settleTableColor`).
        has_quirk_table: bool = false,
        /// The body is asked for its color.
        asks_body: bool = false,
        /// Which was that, as the one declaration of a rule. Owned.
        table_color: ?css.declarations.DeclarationBlock = null,
        table_color_text: std.ArrayList(u8) = .empty,
        /// The style invalidation's state (invalidation.zig).
        invalidation: InvalidationState = .{},
        /// The document's inspector style sheet (Blink's StyleEngine::
        /// CreateInspectorStyleSheet, inspector_style_sheet_): an author
        /// sheet DevTools' CSS.createStyleSheet made, after every other
        /// sheet of the document. Held; null until DevTools makes one.
        inspector_sheet: ?*SheetRecord = null,
        /// Debug builds (GitHub #119, [ruling load119-12]): the steps the
        /// sheet owners' tree-order bookkeeping took - each comparison and
        /// each sibling link it walked - while this Rare exists. A test
        /// reads it (tests/html/load119_owner_order_test.zig).
        tree_order_steps: usize = 0,
        /// Where in `owners` the last new one was put, or near it: where the search for the next one's place begins (`insertOwner`).
        last_owner_at: usize = 0,
        /// Whether the element that the document designates as its focused area matches `:focus`, under that part of the key (`areaHasFocus`).
        area_focus: struct { area: ?*runtime.Instance = null, key: u64 = 0, has: bool = false } = .{},
        /// Debug builds (GitHub #119, [ruling load119-17]): the elements the
        /// step-16 update has walked (`UpdateWalk.update`) while this Rare
        /// exists. A test reads it (tests/html/load119_kept_serial_read_test.zig).
        update_walk_visits: usize = 0,
        /// Debug builds (GitHub #119, [ruling load119-34] (iv)): the
        /// candidate rules the update walk's ancestor filter rejected
        /// (matchContents) while this Rare exists. A test reads it
        /// (tests/html/load119_ancestor_filter_walk_test.zig).
        ancestor_filter_rejections: usize = 0,
        /// Debug builds (GitHub #1087, #327): the candidate rules that a
        /// sheet's buckets gave for an element while this Rare exists. Tests
        /// read it (tests/html/sel667_quirks_candidates_test.zig,
        /// sel667_media_candidates_test.zig).
        candidate_rules: usize = 0,
        /// Debug builds (lane sel667, GitHub #667, [rulings sel667-1, -2]
        /// B2c): the candidate rules bucket coverage took without matching
        /// their subject compound (matchContents, sheet.Cover) while this
        /// Rare exists - void in every other build. A test reads it
        /// (tests/html/sel667_rule_collection_test.zig).
        covered_rules: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (lane sel667, GitHub #667, [ruling sel667-9] R3-1):
        /// the resolutions that ran on lists their tree reader kept from an
        /// earlier read (TreeStyleReader.takeLists) while this Rare exists -
        /// void in every other build. A test reads it
        /// (tests/html/sel667_resolution_lists_test.zig).
        kept_resolution_lists: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (lane sel667, GitHub #667, [ruling sel667-9] R3-4):
        /// the complex selectors whose combinators style matching walked in
        /// the easy loop (selector_matching.StateReads.easy_chains) while
        /// this Rare exists - void in every other build. A test reads it
        /// (tests/html/sel667_easy_match_test.zig).
        easy_chains: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #119, [ruling load119-42]): the elements
        /// the update walks' ancestor filters pushed while this Rare
        /// exists. A test reads it
        /// (tests/html/load119_ancestor_filter_walk_test.zig).
        ancestor_filter_pushes: usize = 0,
        /// Debug builds (GitHub #1086): the nodes that the updates' walks to
        /// the marked elements took up (`collectMarked`) while this Rare
        /// exists. A test reads it (tests/html/bst598_marks_walk_test.zig).
        marks_walked: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// GitHub #597: the reader every style read of this document goes
        /// through while a whole-tree walk holds it open
        /// (TreeStyleReader.open), and how many scopes are open: a walk that
        /// starts inside another's extent shares the outer reader, and only
        /// the last close clears it. In Rare, not in the engine: the engine
        /// is embedded in Document's state at its size class's edge
        /// (tests/dom/style_engine_size_test.zig).
        tree_reader: ?*TreeStyleReader = null,
        tree_reads: u32 = 0,
        /// A highlight pseudo-element's style was read here (GitHub #1043): one
        /// inherits from that of its element's parent, whatever the elements'
        /// own styles do, so from then on a custom property's new value resolves
        /// what is below it (`carryCustoms`).
        highlights_read: bool = false,
        /// The highlights that are known to be as they were, with all above them.
        known_highlights: ?*KnownHighlights = null,
        /// GitHub #667 ([rulings sel667-9, -10] R3-7; bst598's (D)): the
        /// stamp of the inputs the last lone read saw (`ReadProof`), and the
        /// elements, and the roots of whole walks (GitHub #669 B1), whose
        /// cached styles hold under it. Made by the first lone read or walk
        /// that found its style cached: null in a document whose styles no
        /// script read twice. Owned.
        read_proof: ?*ReadProof = null,
        /// A length was made of the figures of a font that nobody has asked for yet (font_loading.Set.wantFigures): no style is proven until somebody does.
        figures_wanted: bool = false,
        /// The custom-property names of the computed style a `length` or an
        /// `item(i)` asked for last (`customNames`; GitHub #424, #598). Made
        /// at the first that has any. Owned.
        custom_names: ?*custom_names.Kept = null,
        /// What the inline values of this document that may name a resource were
        /// parsed with last (`inlineSource`): one for all of them while the
        /// document's base URL is the same, as a sheet's values share the sheet's.
        inline_source: ?*css.style_values.ResourceSource = null,
        /// The rules of the element that script restyles by its style
        /// attribute and reads, over and over. Null in a document where no
        /// such element was. Owned.
        kept_match: ?*KeptMatch = null,
        silent: [InheritedLookup.Silent.kept]InheritedLookup.Silent = @splat(.{}),
        /// How large the document's size containers are, from the first style on
        /// that asked. Owned.
        containers: ?*container_sizes.Containers = null,
        /// How large the document's elements were that remember it, from the first
        /// declaration on that asks for it. Owned.
        remembered: ?*remembered_sizes.RememberedSizes = null,
        /// Which of the document's elements snap when they are scrolled, and which they snap to, from the first declaration on that has one snap. Owned.
        snaps: ?*scroll_snaps.ScrollSnaps = null,
        /// Some style of the document's has had something stand where a line is cut off (`endsLines`): the look for fonts asks each element for it from then on
        /// (font_loading.UsedFonts).
        ends_lines: bool = false,
        /// The timelines that the document's elements name, from the first style on that names one. Owned.
        timeline_names: ?*timeline_names.TimelineNames = null,
        /// The texts of counters, quotation marks and list items' numbers, from the
        /// first that a layout of the document asked for on (generated_text.zig).
        generated_text: ?*generated_text.GeneratedText = null,
        /// The same of the markers that stand beside their items, which no layout asks for (generated_text.zig `markerText`). Null until a point does.
        marker_text: ?*generated_text.GeneratedText = null,
        /// A layout asked for the language of a text, whose `line-break` goes by it
        /// (layout_source.zig `elementState`).
        language_laid_out: bool = false,
        /// It was asked of the end of a source line, which no style says (layout_source.zig `isTextIdeographic`).
        line_ends_by_language: bool = false,
        /// Its layout has a control that is as large as what it shows (layout_source.zig `fitsControls`).
        fits_controls: bool = false,
        /// A box of it was laid out to skip its contents (layout_source.skipsAnything).
        skips_laid_out: bool = false,
        /// The figures of the fonts that lengths in ex, cap and ch were made of,
        /// from the first such length on (font_figures.zig).
        font_figures: ?font_figures.Known = null,
        /// Debug builds: the resolutions that took them - void in every other
        /// build. A test reads it (tests/html/bst598_kept_match_test.zig).
        kept_matches: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #669): the walks that took a proof
        /// (`TreeStyleReader.beginWalk`) and the proofs walks made
        /// (`endWalk`). A test reads them.
        proven_walks: usize = 0,
        /// See `walksGenerate`.
        walks_generate: bool = false,
        proofs_made: usize = 0,
        /// Debug builds (GitHub #598): the walks answered before anything
        /// was prepared (`provenWalk`) - void in every other build. A test
        /// reads it (tests/html/bst598_unprepared_walk_test.zig).
        unprepared_walks: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds: how often what rendered text asks of a style was made from that (`WalkedStyles.make`, `readTextFacts`), and not
        /// read where it is kept beside it. A test reads it (tests/html/sites2_kept_text_facts_test.zig).
        text_facts_made: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #1123): the trees whose sheets were made
        /// (`buildTree`), each time they were. A test reads it
        /// (tests/html/bst598_component_sheets_test.zig).
        trees_built: usize = 0,
        /// Debug builds (GitHub #557): the checks of the active sheets
        /// (`ensureActive`) while this Rare exists. A test reads it
        /// (tests/html/mdperf1_dump_style_filter_test.zig): a dump's reader
        /// checks once, not once per read.
        active_checks: usize = 0,
        /// Debug builds (GitHub #597): the style reads (`resolvedStyleWith`)
        /// while this Rare exists. A test reads it
        /// (tests/devtools/treeread1_reader_style_test.zig): a walk's reads
        /// walk one lineage entry or two each, whatever their number.
        style_reads: usize = 0,
        /// Debug builds (GitHub #557): the flat-tree lineage entries the
        /// reads walked (`resolvedStyleWith`) while this Rare exists. A test
        /// reads it: a dump's reader walks each read from the nearest
        /// ancestor it read.
        lineage_entries: usize = 0,
        /// Debug builds (GitHub #655): the reads through a TreeStyleReader
        /// answered by its pointer read (`readerCachedRead`): the element's
        /// flat parent is an entry the reader holds and its own cached style
        /// still holds. A test reads it (tests/html/style2_inner_text_test.zig).
        reader_fast_reads: usize = 0,
        resolutions: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #1043): the styles that took a custom property's
        /// new value and were not resolved for it (custom_carry.zig).
        carried_styles: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #1523): the resolutions of an element with `display: none` that has an effect
        /// on its `display`, whose cascade with it says whether it is shown (`shownByEffects`).
        displays_moved: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #847): the style recalculations that reads
        /// began for a script (script_timing.beginForcedStyleRecalculation) -
        /// void in every other build. A test reads it
        /// (tests/html/bst598_rows_test.zig): a layout pass begins one,
        /// however many styles its reads resolve.
        forced_recalculations: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (lane sel667, GitHub #667, [ruling sel667-9] R3-5):
        /// the pointer reads' checks of an element's cached style that failed
        /// (`readerCachedReadAt` answering null) - void in every other build.
        /// A test reads it (tests/html/sel667_resolution_lists_test.zig): a
        /// walk's read of a stale element fails one check, not three. (Hits
        /// are not counted: a Debug build's full re-read of a hit makes a
        /// check a release build does not.)
        reader_pointer_misses: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (lane sel667, GitHub #667, [rulings sel667-9, -10]
        /// R3-7): the lone reads (getComputedStyle: no walk, no reader)
        /// the read proof answered - void in every other build. A test reads
        /// it (tests/html/sel667_proven_read_test.zig).
        proven_reads: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #598): the reads answered before anything was
        /// prepared (`provenRead`) - void in every other build. A test reads
        /// it (tests/html/bst598_unprepared_read_test.zig).
        unprepared_reads: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (lane sel667, GitHub #667, [ruling sel667-25]): the
        /// reads that put their lineage's list on the heap, a reader's kept
        /// list not counted - void in every other build. A test reads it
        /// (tests/html/sel667_lone_read_lineage_test.zig).
        heap_lineages: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// What the active sheets' selectors name (match_sharing.Mentions;
        /// lane sel667, GitHub #667, [ruling sel667-27]): made of the
        /// document's own by the first tree walk long enough to use it after
        /// the sheets were built (`sharingOf`), and of a shadow tree's when an
        /// element of it is first given a path (`Memo.treePath`).
        mentions: ?match_sharing.Mentions = null,
        /// The paths of the document's elements, those of its shadow trees
        /// too, and what matches each, for as long as the rules are the same.
        paths: match_sharing.Memo = .{},
        /// What came of making styles again, by the paths of their elements.
        restyles: restyle_memo.Table = .{},
        /// Debug builds: the elements and the pseudo-elements whose style was
        /// found there - void in every other build. A test reads it
        /// (tests/html/flex512_restyle_memo_test.zig).
        known_restyles: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds: how often a read asked, or did, what only an element that
        /// had a style before can have use of (`Known.noteAsked`)
        /// (tests/html/flex512_first_styles_test.zig).
        outcomes_asked: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds: what is found there is taken, as every other build
        /// does, and not held against what the full way makes. A test's
        /// (the same one).
        takes_known: if (builtin.mode == .debug) bool else void = if (builtin.mode == .debug) false else {},
        /// Debug builds: each style that is made again is so for a test, which had them forgotten: nothing has changed since, so none of
        /// it is a style change event, whatever is outstanding (`styleChangeEvent`).
        nothing_changed: if (builtin.mode == .debug) bool else void = if (builtin.mode == .debug) false else {},
        /// Debug builds: the elements that took the answers an earlier
        /// element's match recorded (`replayMatched`) while this Rare
        /// exists - void in every other build. A test reads it
        /// (tests/html/sel667_match_sharing_test.zig).
        shared_matches: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds: the paths the walks made (match_sharing.Memo) while
        /// this Rare exists - void in every other build. The same test reads
        /// it.
        made_paths: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds: the rules that those elements were asked for again,
        /// because the first one's match read more than its path
        /// (tests/html/sel667_languages_test.zig).
        path_retests: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds: the ::before, ::after and ::marker whose rules were matched in full, and those that took the answers of an
        /// earlier one (`collectMatchedKeyed`), while this Rare exists. (tests/html/lists2252_shared_pseudos_test.zig)
        pseudo_matches: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        shared_pseudo_matches: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
        /// Debug builds (GitHub #436): the freshness checks of the active
        /// sheets that compared each sheet's contents version
        /// (`contentsFresh`), while this Rare exists. A test reads it
        /// (tests/html/load119_sheet_checks_test.zig).
        freshness_walks: usize = 0,
        /// Debug builds (GitHub #436): the registry lookups that read the
        /// active sheets' @property rules (`propertyRegistry`), while this
        /// Rare exists. A test reads it
        /// (tests/html/load119_sheet_checks_test.zig).
        property_rule_scans: usize = 0,
        /// Debug builds (GitHub #586): the reads' setups (`prepare`: the
        /// active sheets, the color schemes, the singletons, the key and the
        /// registered properties) while this Rare exists. A test reads it
        /// (tests/html/inv1_read_context_test.zig): an update, or a layout
        /// pass, prepares its reads once.
        prepares: usize = 0,
        /// Debug builds (GitHub #586): the TreeStyleReader scopes opened
        /// (`TreeStyleReader.open`) while this Rare exists. A test reads it:
        /// a geometry read with nothing to lay out opens none.
        reader_opens: usize = 0,
        /// GitHub #622: the :has() results of the style update or the
        /// TreeStyleReader scopes open on this document (both open and
        /// close it), which style matching reads through each read's
        /// Resolution.has_cache.
        has_cache: selector_matching.HasCache = .{},
        /// The ancestor filter of the reads of one element each (`readWalk`),
        /// once one was made.
        read_filter: ?ReadFilter = null,
        /// What such reads by a script share while nothing changes
        /// (`LoneRun`), once one of them resolved a style.
        lone_run: ?*LoneRun = null,

        /// `walk` holds what is above elements of the document as it was at
        /// the tree version `dom_version`.
        const ReadFilter = struct { walk: ancestor_filter.Walk, dom_version: u64 };

        fn deinit(self: *Rare, allocator: Allocator) void {
            if (self.table_color) |*block| block.deinit();
            self.table_color_text.deinit(allocator);
            self.has_cache.deinit();
            if (self.read_filter) |*kept| kept.walk.deinit();
            if (self.read_proof) |proof| allocator.destroy(proof);
            if (self.known_highlights) |known| allocator.destroy(known);
            if (self.lone_run) |run| {
                run.reader.deinit();
                allocator.destroy(run);
            }
            if (self.custom_names) |kept| {
                kept.clear(allocator);
                allocator.destroy(kept);
            }
            if (self.kept_match) |kept| {
                kept.matched.deinit(allocator);
                allocator.destroy(kept);
            }
            if (self.containers) |containers| containers.destroy(allocator);
            if (self.remembered) |sizes| sizes.destroy();
            if (self.snaps) |snaps| snaps.destroy();
            if (self.timeline_names) |names| names.destroy();
            if (self.generated_text) |texts| texts.destroy();
            if (self.marker_text) |texts| texts.destroy();
            if (self.font_figures) |*known| known.deinit(allocator);
            if (self.mentions) |*mentions| mentions.deinit();
            self.restyles.deinit();
            self.paths.deinit(allocator);
            self.invalidation.dropFeatures(allocator);
            // Hints its elements still hold live on, uncached.
            if (self.svg_hints) |cache| cache.destroy();
            if (self.resources) |resources| resources.destroy();
            if (self.images) |images| {
                images.deinit();
                allocator.destroy(images);
            }
            if (self.property_registry) |registry| {
                registry.deinit();
                allocator.destroy(registry);
            }
            if (self.registered) |snapshot| snapshot.release();
            self.media_texts.deinit();
            self.text_sheets.deinit(allocator);
            self.view_transitions.deinit(allocator);
            if (self.view_transition_sheet) |contents| contents.destroy();
            self.changed.trees.deinit(allocator);
            self.adopting.deinit(allocator);
            self.animation_names.clear(allocator);
            if (self.preferred_set_name) |name| allocator.free(name);
            if (self.inspector_sheet) |record| record.unref();
            // The values that were parsed with it still hold it.
            if (self.inline_source) |source| source.unref();
        }
    };

    /// The size of `document`'s viewport is another than its active sheets were
    /// built for (the resize steps found it, HTML update the rendering step 8):
    /// the next style update builds them again (`recalculate`), whose rules a
    /// media query may choose by it, and images and fonts with them. A read of a
    /// style looks at the media values itself (`ensureActive`).
    pub fn viewportMoved(self: *StyleEngine) void {
        const rare = self.rare orelse return;
        rare.viewport_moved = true;
        if (rare.resources) |resources| resources.invalidate();
    }

    /// What the style invalidation keeps per document (invalidation.zig).
    pub const InvalidationState = struct {
        /// How many of the document's DOM tree version moves were changes
        /// the invalidation handled - their stale styles invalidated one by
        /// one - which the style tree version leaves out
        /// (`styleTreeVersion`).
        handled: u64 = 0,
        /// How many of those no style reads (`handledUnread`).
        unread: u64 = 0,
        /// A handled change invalidated a style since the last step-16
        /// update: the next one walks the marked paths
        /// (`recalculateStyles`).
        pending: bool = false,
        /// ... and since the last question of `stylesMoved`.
        reached: bool = false,
        /// The inputs of every style at that question; null when the next
        /// read had something to look at first (`settled`).
        asked: ?AnimationGate.Inputs = null,
        /// How many dynamic state changes (`stateChangeHandled`) the
        /// invalidation handled: they move no tree version and no
        /// generation, so the layout input revision reads this count
        /// (`dynamicStateChanges`; dom.layout_source).
        state_changes: u64 = 0,
        /// How often a state came to designate another element of the document
        /// (`designationMoved`): the layout hears of those one by one.
        designation_moves: u64 = 0,
        /// For each state of a key (`Key.singletons`), what is around the elements that it designates (`Ways`).
        ways: [5]Ways = @splat(.{}),
        /// The element whose own style the layout heard of last, with nothing
        /// asked since (`layoutAsks`): its next write says nothing new. Compared,
        /// never read: it may be gone.
        layout_told: ?*const NodeBase = null,
        /// Not 0 while there are elements whose styles were marked by a change of another one's names, and the layout was not told of them: the next
        /// update of the styles comes to each, and tells where its box is another one. A layout that is asked before it is told of all of them
        /// (`layoutAsks`). Another number each time, for what the renderer compares (dom.layout_source.pulledInputs).
        untold: u32 = 0,
        last_untold: u32 = 0,
        /// The names the active sheets' selectors reach other elements
        /// through; built when first asked, dropped with the active sheets.
        features: ?*invalidation.Features = null,
        /// How often those were gathered (`Contents.isNewTo`).
        gathering: u32 = 0,

        fn dropFeatures(self: *InvalidationState, allocator: Allocator) void {
            const features = self.features orelse return;
            features.deinit();
            allocator.destroy(features);
            self.features = null;
        }
    };

    /// The style tree version every cached style of `document` is keyed on
    /// (element_style.Key): its DOM tree version (refcount.treeVersion),
    /// which every mutation moves, less the moves of the changes the style
    /// invalidation handled by invalidating what they reach
    /// (invalidation.zig). Every other mutation still makes every style of
    /// the document stale.
    pub fn styleTreeVersion(self: *const StyleEngine, document: *runtime.Instance) u64 {
        return self.styleTreeVersionFrom(refcount.treeVersion(document) orelse 0);
    }

    /// `styleTreeVersion` from a DOM tree version the caller read already
    /// (dom.layout_source.revision: one lookup of the document's counts a
    /// geometry read, not two).
    pub fn styleTreeVersionFrom(self: *const StyleEngine, tree_version: u64) u64 {
        const handled: u64 = if (self.rare) |rare| rare.invalidation.handled else 0;
        return tree_version -% handled;
    }

    /// The layout reads the document's revision (dom.layout_source.revision), and
    /// the reports since the last time: a change from here on is a new one.
    pub fn layoutAsks(self: *StyleEngine, document: *NodeBase) void {
        const rare = self.rare orelse return;
        rare.invalidation.layout_told = null;
        if (rare.invalidation.untold == 0) return;
        rare.invalidation.untold = 0;
        invalidation.tellMarked(document);
    }

    /// `InvalidationState.untold`.
    pub fn untold(self: *const StyleEngine) u32 {
        return if (self.rare) |rare| rare.invalidation.untold else 0;
    }

    /// Elements that a change reaches are marked for the next update, which tells the layout of them: there will be one, and it can come to each. Null
    /// where the layout hears of them now.
    pub fn tellsLater(self: *StyleEngine) ?*InvalidationState {
        const rare = self.rare orelse return null;
        // (An update that waits for how large a container is has a layout in the middle of it.)
        return if (rare.animations.declares and rare.containers == null) &rare.invalidation else null;
    }

    /// Whether an update of the document's styles, or who waits for one, compares
    /// what the pointer designates (`stylesWait`, `stylesMoved`).
    pub fn comparesDesignations(self: *const StyleEngine) bool {
        const rare = self.rare orelse return false;
        return rare.animations.updated != null or rare.invalidation.asked != null;
    }

    /// The pointer's `state` went from an element whose key was `was` to `is`, and no selector asks for it of
    /// an element that came to it or lost it: every style is what it was, and no
    /// update is due for that. (In a page that declares a transition each move of
    /// the mouse walked all of its elements.)
    pub fn pointerUnread(self: *StyleEngine, place: usize, was: u64, is: ?*runtime.Instance) void {
        const rare = self.rare orelse return;
        for ([_]?*AnimationGate.Inputs{
            if (rare.animations.updated) |*inputs| inputs else null,
            if (rare.invalidation.asked) |*inputs| inputs else null,
        }) |maybe| if (maybe) |inputs| {
            const kept = &inputs.key.singletons[place];
            if (kept.* == was) kept.* = self.keyOf(place, is);
        };
    }

    /// What is around the elements that a state of a key designates, as far as the key has to say it. The element itself
    /// does not: it may be designated, left, put into another place, and designated again, and a style that nobody read in
    /// between is of the first place (GitHub #2457).
    const Ways = struct {
        /// How often that may have become something else. In the key, with the element's generation (`keyOf`).
        count: u64 = 0,
        /// How far the tree had come (`treeMoves`) when the state last went from one element to another, or to none.
        at: u64 = 0,
    };

    /// The state at `place` of a key designates another element of `document`, or none, from now on. Where the tree has changed
    /// since it last did, it has other keys for every element: whoever it designated until then may be anywhere. (Nobody
    /// looks at what the change was: it costs a page that goes back to an element at once, with no style read since, one read
    /// of the styles that asked for the state, and nothing else.)
    pub fn designatesAnother(self: *StyleEngine, document: *runtime.Instance, place: usize) void {
        if (self.active == null) return;
        const rare = self.ensureRare() catch return self.moveGeneration(.slot_fallback);
        const ways = &rare.invalidation.ways[place];
        const moves = self.treeMoves(document);
        if (ways.at == moves) return;
        ways.* = .{ .count = ways.count +% 1, .at = moves };
    }

    /// How often the tree of `document` changed, or what its slots have. Each of these only grows.
    fn treeMoves(self: *const StyleEngine, document: *runtime.Instance) u64 {
        const handled = if (self.rare) |rare| rare.invalidation.state_changes else 0;
        return (refcount.treeVersion(document) orelse 0) +% self.slotVersion() +% handled;
    }

    /// The state at `place` designates the element that it did, and other elements are above it: a slot has it now, or has it no
    /// more (designations.zig `slotMoved`; GitHub #1142). A style that asked for the state is stale.
    pub fn designationWaysMoved(self: *StyleEngine, place: usize) void {
        if (self.rare) |rare| rare.invalidation.ways[place].count +%= 1;
    }

    /// What a key has for `element`, which the state at `place` designates. (By the factor two counts are farther apart than
    /// two generations of a Browser come to be.)
    pub fn keyOf(self: *const StyleEngine, place: usize, element: ?*runtime.Instance) u64 {
        return designationKey(element orelse return 0) +% self.waysOf(place);
    }

    fn waysOf(self: *const StyleEngine, place: usize) u64 {
        const rare = self.rare orelse return 0;
        return rare.invalidation.ways[place].count *% 0x9e3779b97f4a7c15;
    }

    /// Some state designates another element of the document, or none, now: a read
    /// that was proven before is not after (`ReadProof`). What is designated does not
    /// say so by itself, for it may be again what it was then, and a style that asked
    /// for it was made again in between.
    pub fn designationMoved(self: *StyleEngine) void {
        if (self.rare) |rare| rare.invalidation.designation_moves +%= 1;
    }

    /// The changes of states that no other input of a read has moved for. Both
    /// counts only grow, and so does this.
    fn stateMoves(self: *const StyleEngine) u64 {
        const rare = self.rare orelse return 0;
        return rare.invalidation.state_changes +% rare.invalidation.designation_moves;
    }

    /// Whether a style of this document has been read: before, none is
    /// cached.
    pub fn hasActiveSheets(self: *const StyleEngine) bool {
        return self.active != null;
    }

    /// Whether `document`, whose engine this is, has no style sheet but the browser's own, and no style of it was read: what is hidden in it its markup says
    /// (dom.paint_timing).
    pub fn isUnstyled(self: *const StyleEngine, document: *runtime.Instance) bool {
        if (self.active != null or self.owners.items.len != 0) return false;
        if (self.rare) |rare| if (rare.adopting.count() != 0 or rare.inspector_sheet != null) return false;
        return if (hooks.adoptedSheetsOf(document)) |adopted| adopted.records.items.len == 0 else true;
    }

    /// Whether the document was in quirks mode at its last read of a style.
    pub fn inQuirksMode(self: *const StyleEngine) callconv(hot) bool {
        return if (self.active) |*active| active.quirks else false;
    }

    /// A change the style invalidation handled (invalidation.zig): its tree
    /// version move leaves the style tree version, and the next step-16
    /// update walks the marked paths. Unrecorded when the record cannot be
    /// made: the move stands.
    pub fn domChangeHandled(self: *StyleEngine) void {
        self.domChangesHandled(1);
    }

    /// `domChangeHandled` for `moves` moves of the tree version, which the style invalidation answered together.
    pub inline fn domChangesHandled(self: *StyleEngine, moves: u32) void {
        const rare = self.ensureRare() catch return;
        rare.invalidation.handled +%= moves;
        rare.invalidation.pending = true;
        rare.invalidation.reached = true;
    }

    /// `domChangesHandled` for changes that no style reads: nothing was invalidated, and no update has anything to walk
    /// for them.
    pub inline fn domChangesUnread(self: *StyleEngine, moves: u32) void {
        const rare = self.ensureRare() catch return;
        rare.invalidation.handled +%= moves;
        rare.invalidation.unread +%= moves;
    }

    /// The changes behind the last `moves` moves, which were handled, are none that a style reads: nothing was invalidated
    /// for them, and what a read found out of the styles before them is still so (`ProofStamp`).
    pub inline fn handledUnread(self: *StyleEngine, moves: u32) void {
        const rare = self.rare orelse return;
        rare.invalidation.unread +%= moves;
    }

    /// `tree_version`, the document's DOM tree version, less the changes that no style reads.
    inline fn readTreeVersionFrom(self: *const StyleEngine, tree_version: u64) u64 {
        return tree_version -% if (self.rare) |rare| rare.invalidation.unread else 0;
    }

    /// Whether the next read of a style has nothing to look at before the styles: the sheets are the ones that are built, and
    /// nothing that a read pulls (`ensureActive`, `prepare`) has moved.
    fn settled(self: *const StyleEngine, document: *runtime.Instance) bool {
        const rare = self.rare orelse return false;
        const active = if (self.active) |*a| a else return false;
        return active.sheets_version == self.sheets_version and !rare.viewport_moved and
            rare.environment_revision == hooks.environmentRevision(document) and
            rare.top_layer_revision == @import("../top_layer.zig").revisionOf(document);
    }

    /// Whether the sheets are to be built before a style is read, for which rules there are.
    pub fn sheetsWait(self: *const StyleEngine) bool {
        const active = if (self.active) |*a| a else return true;
        return active.sheets_version != self.sheets_version or if (self.rare) |rare| rare.viewport_moved else false;
    }

    /// The inputs of the whole document that its styles are made from now.
    fn updateInputs(self: *const StyleEngine, document: *runtime.Instance) AnimationGate.Inputs {
        return .{
            .key = .{ .tree_version = self.styleTreeVersion(document), .generation = self.generation, .slot_version = self.slotVersion(), .singletons = singletonState(self, document).key },
            .sheets_version = self.sheets_version,
        };
    }

    /// The names the active sheets' selectors - the user agent's, the
    /// document's and its shadow trees' - reach other elements through
    /// (invalidation.Features), built at the first change after the active
    /// sheets were; null with no active sheets.
    pub fn invalidationFeatures(self: *StyleEngine) Error!?*const invalidation.Features {
        const rare = try self.ensureRare();
        if (rare.invalidation.features) |features| return features;
        const active = if (self.active) |*a| a else return null;
        // The styles there are were matched against these sheets, and what
        // comes to a tree or leaves it is seen to where they are built again
        // (`restyleChanged`). One edited since they were built is not read, its
        // old contents freed: until the next read builds them, every change is
        // the whole document's.
        if (!(if (active.sheets_version == self.sheets_version) self.contentsFresh(active) else active.contentsCurrent())) return null;
        const features = try self.allocator.create(invalidation.Features);
        errdefer self.allocator.destroy(features);
        // The user agent's sheets. The dynamic view transition sheet styles
        // the document element's ::view-transition-* pseudo-elements by
        // view-transition-name and view-transition-class, no attribute.
        features.* = if (try ua_sheet.features()) |asked| try .begin(self.allocator, asked) else .{ .allocator = self.allocator };
        errdefer features.deinit();
        // (A component's sheet is in the tree of each, and many sheets may have one index: text_sheets.zig.)
        rare.invalidation.gathering +%= 1;
        const gathering = rare.invalidation.gathering;
        for (active.sheets.items) |s| if (s.contents.isNewTo(gathering)) {
            @import("../work_counts.zig").add(.sheets_named);
            try features.addContents(s.contents);
        };
        for (active.scopes.values()) |*scope| for (scope.sheets.items) |s| if (s.contents.isNewTo(gathering)) {
            @import("../work_counts.zig").add(.sheets_named);
            try features.addContents(s.contents);
        };
        rare.invalidation.features = features;
        return features;
    }

    /// The names of the sheets that came to `trees`, to those of the others
    /// (`invalidationFeatures`). Those of a sheet that is in no tree any more stay:
    /// a change of one reaches nothing. Where they may be most of all, all go, and
    /// are made again when they are next asked for.
    ///
    /// What the names are has nothing to do with whether the change was scoped to some
    /// styles: a sheet with a rule for any element moves every style, and takes no name
    /// from the others (GitHub #2259). But only for a scoped one, `scoped`, is it known
    /// which rules were written to in a sheet that stays (`EditedRules`): the others' are
    /// read whole.
    fn extendFeatures(self: *StyleEngine, rare: *Rare, active: *const Active, trees: []const TreeChange, scoped: bool) void {
        if (rare.invalidation.features == null) return;
        rare.invalidation.gathering +%= 1;
        const gathering = rare.invalidation.gathering;
        for (trees) |*tree| for (tree.new, 0..) |*s, at| {
            if (s.use == .again and (scoped or !wasWritten(tree.old, s, at))) continue;
            if (s.contents.isNewTo(gathering)) self.extendFeaturesWith(rare, active, s.contents);
        };
    }

    /// Whether `sheet`, the one at `at` of a tree that had `old`, was there with other contents.
    fn wasWritten(old: []const ActiveSheet, sheet: *const ActiveSheet, at: usize) bool {
        const before = if (at < old.len and old[at].record == sheet.record) &old[at] else sheetIn(old, sheet.record) orelse return false;
        return before.contents != sheet.contents or before.contents_version != sheet.contents_version;
    }

    fn extendFeaturesWith(self: *StyleEngine, rare: *Rare, active: *const Active, contents: *const Contents) void {
        const features = rare.invalidation.features orelse return;
        if (features.extended > 64 + active.sheets.items.len + active.scopes.count()) return rare.invalidation.dropFeatures(self.allocator);
        @import("../work_counts.zig").add(.sheets_named);
        features.extend(contents) catch return rare.invalidation.dropFeatures(self.allocator);
    }

    pub fn init(allocator: Allocator) StyleEngine {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *StyleEngine) void {
        // The cache's holders first: they hold values only, never the sheets
        // or anything else this engine owns.
        if (self.matched_properties) |cache| cache.destroy();
        self.matched_properties = null;
        if (self.active) |*a| a.deinit(self.allocator);
        self.active = null;
        for (self.owners.items) |owner| {
            owner.record.owner_rank = 0;
            owner.record.unref();
        }
        self.owners.deinit(self.allocator);
        if (self.rare) |rare| {
            rare.deinit(self.allocator);
            self.allocator.destroy(rare);
            self.rare = null;
        }
    }

    /// Whether the registered `owner` precedes `node`. One that is not
    /// connected (between its removal and its removing steps) has no place: it
    /// counts as before.
    fn ownerPrecedes(owner: SheetOwner, node: *NodeBase, steps: ?*usize) bool {
        return precedes(owner.connected() orelse return true, node, steps);
    }

    /// Where the tree-order bookkeeping counts its steps: the Rare state's
    /// `tree_order_steps`, in Debug builds, when the engine has one.
    fn orderSteps(self: *StyleEngine) ?*usize {
        if (builtin.mode != .debug) return null;
        const rare = self.rare orelse return null;
        return &rare.tree_order_steps;
    }

    /// What keys a hold on a rule by address (the matched-properties
    /// cache's entries, a CSS animation's keyframes): the generation, and the
    /// builds of the active sheets that kept it and after which a rule may be
    /// freed (Rare.blocks_epoch). Both only grow, so the sum moves whenever
    /// either does, and a rule block freed with its sheet is never compared with
    /// a block that took its address.
    pub fn rulesEpoch(self: *const StyleEngine) u64 {
        const epoch: u64 = if (self.rare) |rare| rare.blocks_epoch else 0;
        return self.generation +% epoch;
    }

    /// What keys a hold on the places of rules among the active ones, as what a
    /// match found has them (`KeptMatch`): each build of the active sheets moves
    /// it, as a rule or a sheet may have come before the others by it, or gone.
    fn buildEpoch(self: *const StyleEngine) u64 {
        return self.rulesEpoch() +% if (self.rare) |rare| rare.rules_epoch else 0;
    }

    /// What the document's @font-face rules are kept by (font_loading.zig `Set.reconcile`): a build after which they may be others moves it.
    fn faceRulesEpoch(self: *const StyleEngine) u64 {
        return self.generation +% if (self.rare) |rare| rare.face_rules_epoch else 0;
    }

    /// What the names in the sheets are kept by (`Rare.mentions`), and the
    /// answers of their rules (`Rare.paths`).
    fn mentionsEpoch(self: *const StyleEngine) u64 {
        return self.rulesEpoch() +% if (self.rare) |rare| rare.own_epoch else 0;
    }

    /// Where the figures of fonts are kept, from now on; null without memory.
    pub fn fontFigures(self: *StyleEngine) ?*font_figures.Known {
        const rare = self.ensureRare() catch return null;
        if (rare.font_figures == null) rare.font_figures = .{ .reaches = font_figures.reach };
        return &rare.font_figures.?;
    }

    /// The same, where a length asked for one before.
    pub fn fontFiguresKept(self: *StyleEngine) ?*font_figures.Known {
        const rare = self.rare orelse return null;
        return if (rare.font_figures) |*known| known else null;
    }

    pub fn ensureRare(self: *StyleEngine) Error!*Rare {
        return self.rare orelse self.makeRare();
    }

    /// (Beside it, for each change of a page that is used asks for the one that is there.)
    noinline fn makeRare(self: *StyleEngine) Error!*Rare {
        const rare = try self.allocator.create(Rare);
        // Nobody wrote down until now what changed.
        rare.* = .{ .changed = .{ .all = if (self.active) |*active| active.sheets_version != self.sheets_version else true } };
        self.rare = rare;
        return rare;
    }

    /// The ancestor filter for a read of one element by itself, at the
    /// document's tree version `version` (GitHub #1089): the last such read's,
    /// while nothing changed, whose steps from one element to the next push
    /// and pop a few; and one that is made, or begun again, where `made` says
    /// that it pays. Null otherwise, and with no memory.
    ///
    /// Every insertion, removal and change of an attribute moves the version
    /// (refcount DocumentCounts), and an SVG animation of a class does. Blink
    /// needs none: a read there brings the whole document's styles up to date
    /// first, in one walk with its SelectorFilter (Document::
    /// UpdateStyleAndLayoutTreeForElement), as WebKit's and Gecko's do.
    fn readWalk(self: *StyleEngine, version: u64, made: bool) ?*ancestor_filter.Walk {
        const rare = self.rare orelse if (made) self.ensureRare() catch return null else return null;
        if (rare.read_filter == null) {
            if (!made) return null;
            rare.read_filter = .{ .walk = .{ .allocator = self.allocator }, .dom_version = version };
        }
        const kept = &rare.read_filter.?;
        if (kept.dom_version != version) {
            if (!made) return null;
            kept.walk.clear();
            kept.dom_version = version;
        }
        // (Its first candidates were counted by the reads themselves.)
        if (made) kept.walk.begun = true;
        return &kept.walk;
    }

    /// Reads of the document's styles begin, a walk's or a script's: the
    /// answers that its paths have stand while the rules do.
    fn beginPaths(self: *StyleEngine, quirks: bool) void {
        if (self.rare) |rare| rare.paths.begin(self.allocator, self.mentionsEpoch(), quirks);
    }

    fn ensureReadProof(self: *StyleEngine) Error!*ReadProof {
        const rare = try self.ensureRare();
        if (rare.read_proof) |proof| return proof;
        const proof = try self.allocator.create(ReadProof);
        proof.* = .{};
        rare.read_proof = proof;
        return proof;
    }

    /// The source of an inline value of this document, whose base URL is `base`:
    /// one reference, the caller's. In memory of `allocator`, the values'.
    pub fn inlineSource(self: *StyleEngine, allocator: Allocator, base: []const u8) Allocator.Error!*css.style_values.ResourceSource {
        const rare = try self.ensureRare();
        if (rare.inline_source) |kept| {
            if (std.mem.eql(u8, kept.base_url, base)) {
                kept.ref();
                return kept;
            }
            kept.unref();
            rare.inline_source = null;
        }
        const source = try css.style_values.ResourceSource.create(allocator, .{ .base_url = base });
        source.ref();
        rare.inline_source = source;
        return source;
    }

    /// The matched-properties cache, made on first use; null when there is
    /// no room for it (every resolution then runs the cascade, unshared).
    fn matchedPropertiesCache(self: *StyleEngine) ?*matched_properties_cache.MatchedPropertiesCache {
        return self.matched_properties orelse {
            const made = matched_properties_cache.MatchedPropertiesCache.create(self.allocator) catch return null;
            self.matched_properties = made;
            return made;
        };
    }

    /// The slot version every cached style's key carries.
    /// The dynamic state changes the invalidation handled so far (a
    /// :hover, :focus or :checked change that moved no other input): what
    /// a layout's input revision reads beside the tree version and the
    /// generation (dom.layout_source; GitHub #511).
    pub fn dynamicStateChanges(self: *const StyleEngine) u64 {
        const rare = self.rare orelse return 0;
        return rare.invalidation.state_changes;
    }

    pub fn slotVersion(self: *const StyleEngine) u64 {
        const rare = self.rare orelse return 1;
        return rare.slot_version;
    }

    /// A slot's assigned nodes changed and the invalidation could not
    /// reach the nodes they move (slotAssignmentChanged): every cached
    /// style's key moves.
    fn moveSlotVersion(self: *StyleEngine) void {
        const rare = self.ensureRare() catch {
            // No room for the version: the generation, in every cached
            // style's key too, moves instead, so every style - the slotted
            // ones included - is resolved again.
            self.moveGeneration(.slot_fallback);
            return;
        };
        rare.slot_version +%= 1;
    }

    fn ensurePropertyRegistry(self: *StyleEngine) Error!*css.property_registry.Registry {
        const rare = try self.ensureRare();
        if (rare.property_registry) |registry| return registry;
        const registry = try self.allocator.create(css.property_registry.Registry);
        registry.* = .init(self.allocator);
        rare.property_registry = registry;
        return registry;
    }

    /// Refresh before a cascade read. The returned registry is borrowed until
    /// the next sheet/registration change; absent registrations allocate no
    /// rare state. Current browsers ignore registrations from shadow sheets.
    pub fn propertyRegistry(self: *StyleEngine, document: *runtime.Instance) Error!?*const css.property_registry.Registry {
        return self.propertyRegistryOf(try self.ensureActive(document));
    }

    /// `propertyRegistry` for the active sheets the caller has just checked
    /// (`ensureActive`): a read's setup checks them once, not again for its
    /// registrations (`prepare`; GitHub #586).
    fn propertyRegistryOf(self: *StyleEngine, active: *Active) Error!?*const css.property_registry.Registry {
        if (self.rare) |rare| {
            if (rare.property_registry_generation == self.generation) return rare.property_registry;
        }
        // No registration, script's or these sheets': the answer stands
        // until the sheets are built again (GitHub #436). Before, every
        // resolution read every scope's sheets for it.
        if (active.property_rules == .no and (self.rare == null or self.rare.?.property_registry == null)) return null;
        if (builtin.mode == .debug) if (self.rare) |rare| {
            rare.property_rule_scans += 1;
        };
        var declared = css.property_registry.Declared.init(self.allocator);
        defer declared.deinit();
        // §2.8: "All registrations, whether they appear in the outermost
        // document or within a shadow tree, interact in a single global
        // registration map for the Document" (css-houdini-drafts#1085,
        // 2023-02; WPT css-properties-values-api/at-property-shadow.html
        // updated to it, wpt#44922). Chrome, Firefox and Safari still read
        // document-scope rules only (csswg-drafts#10541, open; interop#673
        // asks to drop the test), with no engine's stated intent to keep
        // that: golden rule 2, the newer spec. The order across trees is not
        // specified: the shadow trees' rules first, in tree order, then the
        // document's, so a document rule wins over a shadow tree's - the
        // outer context, as normal declarations cascade (Cascade 5 6.1).
        var trees = try active.scopesWith(self.allocator, .properties);
        defer trees.deinit(self.allocator);
        var in_order: std.ArrayList(LayeredRule) = .empty;
        defer in_order.deinit(self.allocator);
        for (trees.items) |scope| {
            try rulesByLayer(self.allocator, scope.sheets.items, .property_rules, &active.media, &in_order);
            for (in_order.items) |entry| try declared.add(entry.rule.data.property);
        }
        // §2.1: the last rule in document stylesheet order wins, in the last
        // of the layers. Imports are already substituted by ensureActive.
        try rulesByLayer(self.allocator, active.sheets.items, .property_rules, &active.media, &in_order);
        for (in_order.items) |entry| try declared.add(entry.rule.data.property);
        active.property_rules = .of(declared.entries.count() != 0);
        const existing = if (self.rare) |rare| rare.property_registry else null;
        if (existing == null and declared.entries.count() == 0) return null;
        const registry = existing orelse try self.ensurePropertyRegistry();
        registry.replaceDeclared(&declared);
        self.rare.?.property_registry_generation = self.generation;
        return registry;
    }

    const RegisteredKey = struct { version: u64 = 0, viewport_width: f64 = 0, viewport_height: f64 = 0 };

    /// The document's registrations for the cascade (Properties and Values
    /// API 1; design: wpt-results/lanes/vars1b2-unit1-c53b90634d/
    /// cascade-design.md section 2): a snapshot with each initial value
    /// computed once, rebuilt only when the registry's version or the
    /// viewport (the one global input of an initial value) moved - Blink's
    /// StyleInitialData, made lazily per document and dropped on
    /// PropertyRegistryChanged. Null when the document registers nothing,
    /// so the cascade's fast path reads no registry at all. Borrowed until
    /// the next style read.
    fn registeredSnapshot(self: *StyleEngine, active: *Active) Error!?*css.registered_properties.Snapshot {
        const media = &active.media;
        const registry = (try self.propertyRegistryOf(active)) orelse return null;
        const rare = self.rare.?;
        if (registry.scripted.entries.count() == 0 and registry.declared.entries.count() == 0) {
            if (rare.registered) |old| old.release();
            rare.registered = null;
            return null;
        }
        const key: RegisteredKey = .{ .version = registry.version, .viewport_width = media.width, .viewport_height = media.height };
        if (rare.registered) |snapshot| if (std.meta.eql(rare.registered_key, key)) return snapshot;
        // §2.1: a script registration wins over a declared one of its name.
        var sources: std.ArrayList(css.registered_properties.Source) = .empty;
        defer sources.deinit(self.allocator);
        for ([_]*const css.property_registry.Declared{ &registry.scripted, &registry.declared }, 0..) |set, n| {
            var it = set.entries.iterator();
            while (it.next()) |entry| {
                const registration = entry.value_ptr.*;
                if (n == 1 and registry.scripted.entries.contains(registration.name)) continue;
                try sources.append(self.allocator, .{
                    .name = registration.name,
                    .syntax_text = registration.syntax_text,
                    .inherits = registration.inherits,
                    .initial_value = if (registration.initial_value) |*value| value else null,
                });
            }
        }
        const snapshot = try css.registered_properties.Snapshot.create(self.allocator, .{ .viewport_width = media.width, .viewport_height = media.height }, sources.items);
        if (rare.registered) |old| old.release();
        rare.registered = snapshot;
        rare.registered_key = key;
        return snapshot;
    }

    /// §4.1: only a successful script registration changes computed style.
    /// All objects/URLs were converted by the caller; this retains no realm.
    pub fn registerProperty(self: *StyleEngine, document: *runtime.Instance, options: css.properties.ParseOptions, definition: css.property_registry.Definition) (Error || error{ SyntaxError, InvalidModificationError })!void {
        std.debug.assert(hooks.engineOf(document) == self);
        const registry = try self.ensurePropertyRegistry();
        try registry.register(options, definition);
        self.moveGeneration(.registered_property);
        if (if (definition.initial_value) |text| resource_loading.namesResource(text) else false) {
            (try self.ensureResourceState(document)).noteInterest();
        } else if (self.resourceState()) |resources| resources.invalidate();
        self.askForUpdate(document);
    }

    /// The document's SVG presentation-attribute hint cache, made on first
    /// use; null when there is no room for it (each hint is then its
    /// element's own).
    pub fn svgHintCache(self: *StyleEngine) ?*svg_hints.Cache {
        const rare = self.ensureRare() catch return null;
        return rare.svg_hints orelse {
            const made = svg_hints.Cache.create(self.allocator) catch return null;
            rare.svg_hints = made;
            return made;
        };
    }

    /// How many hints the document's SVG hint cache holds (0 with none).
    pub fn svgHintCount(self: *const StyleEngine) usize {
        const rare = self.rare orelse return 0;
        const cache = rare.svg_hints orelse return 0;
        return cache.count();
    }

    pub fn resourceState(self: *StyleEngine) ?*resource_loading.State {
        return if (self.rare) |rare| rare.resources else null;
    }

    pub fn availableImages(self: *StyleEngine) ?*available_images.Cache {
        return if (self.rare) |rare| rare.images else null;
    }

    pub fn ensureAvailableImages(self: *StyleEngine) Error!*available_images.Cache {
        const rare = try self.ensureRare();
        if (rare.images) |images| return images;
        const images = try self.allocator.create(available_images.Cache);
        images.* = available_images.Cache.init(self.allocator);
        rare.images = images;
        return images;
    }

    pub fn ensureResourceState(self: *StyleEngine, document: *runtime.Instance) Error!*resource_loading.State {
        const rare = try self.ensureRare();
        if (rare.resources) |resources| return resources;
        const resources = try resource_loading.State.create(self.allocator, document);
        rare.resources = resources;
        if (instance_bridge.getNodeBase(document)) |base| base.noteInDocument("style_resources_seen");
        return resources;
    }

    /// The sheets of the tree whose root is `root`, in `document`, whose engine
    /// this is, may be others than the active ones: a sheet came to it or left it.
    /// The next read of a style makes that tree's again, and no other's. (An image
    /// or a font of one of its sheets is looked for where a style is made with it,
    /// resource_loading's `State.touch`, or everywhere once every style is stale:
    /// `sheetsRebuilt`.)
    pub fn sheetsChangedIn(self: *StyleEngine, document: *runtime.Instance, root: *NodeBase) void {
        if (isShadowRoot(root)) return self.treeSheetsChanged(document, root);
        if (self.rare) |rare| rare.changed.document_tree = true;
        self.sheets_version +%= 1;
        self.askForUpdate(document);
    }

    /// `sheetsChangedIn` for a shadow tree.
    fn treeSheetsChanged(self: *StyleEngine, document: *runtime.Instance, root: *NodeBase) void {
        // Neither in the document nor in what was built: one that is made before it
        // comes, or that came since the last build and is gone. No style is of it.
        if (!root.is_connected and !(if (self.active) |*a| a.scopes.contains(root) else false)) {
            if (self.rare) |rare| _ = rare.changed.trees.swapRemove(root);
            return;
        }
        self.markTree(root);
        self.sheets_version +%= 1;
        self.askForUpdate(document);
    }

    /// The next build makes the sheets of the shadow tree under `root`. Before the
    /// version moves: a build of all is due until the first one, and where nobody
    /// wrote the changes down.
    fn markTree(self: *StyleEngine, root: *NodeBase) void {
        if (self.active == null) return;
        const rare = self.ensureRare() catch return;
        if (rare.changed.all) return;
        const ref = slot_helpers.NodeRef.to(root) orelse {
            rare.changed.all = true;
            return;
        };
        rare.changed.trees.put(self.allocator, root, ref) catch {
            rare.changed.all = true;
        };
    }

    /// A tree of `document`, whose engine this is, has `records` by adoption: one
    /// that may start a transition or an animation opens the gate, as the sheet of
    /// an element does when it joins (`addOwner`). They have no owner to say it
    /// for them, and where nobody read a style nobody else did (GitHub #1378).
    pub fn sheetsAdopted(self: *StyleEngine, document: *runtime.Instance, records: []const *SheetRecord) void {
        var open = self.notYetSaid();
        for (records) |record| {
            const said = record.says(open);
            if (said.isNone()) continue;
            self.noteSaid(document, said);
            open = self.notYetSaid();
        }
    }

    /// The sheets that the shadow root `root` of `document` adopted are others, or
    /// it came into the document with some (`adopts`), or left it. Nothing else
    /// says that a tree without a style element is in it: one that had adopted
    /// before it came kept none of its sheets, if a style was read in between.
    /// (Blink's StyleEngine::ShadowRootInsertedToDocument and
    /// ShadowRootRemovedFromDocument, core/css/style_engine.cc.)
    pub fn adoptedSheetsChanged(self: *StyleEngine, document: *runtime.Instance, root: *NodeBase, adopts: bool) void {
        if (adopts and root.is_connected) {
            const rare = self.ensureRare() catch return;
            rare.adopting.put(self.allocator, root, slot_helpers.NodeRef.to(root) orelse return) catch return;
        } else if (self.rare) |rare| _ = rare.adopting.swapRemove(root);
        self.treeSheetsChanged(document, root);
    }

    /// CSSOM 6.2 "change the preferred CSS style sheet set name" with
    /// `name` (HTML 4.2.5.3, the default style state). "1. Let current be
    /// the preferred CSS style sheet set name. 2. Set [it] to name. 3. If
    /// name is not a case-sensitive match for current and last CSS style
    /// sheet set name is null enable a CSS style sheet set with name name":
    /// each titled sheet's actual disabled flag changes synchronously.
    /// StyleSheet.disabled reads the same flag buildActive uses.
    pub fn changePreferredStyleSheetSetName(self: *StyleEngine, document: *runtime.Instance, name: []const u8) Error!void {
        const rare = try self.ensureRare();
        if (rare.preferred_set_name) |current| {
            if (std.mem.eql(u8, current, name)) return;
        }
        const owned = try self.allocator.dupe(u8, name);
        if (rare.preferred_set_name) |current| self.allocator.free(current);
        rare.preferred_set_name = owned;
        self.enableStyleSheetSet(name);
        self.sheetsChanged(document);
    }

    /// CSSOM 6.2 "enable a CSS style sheet set", steps 1–2. Untitled
    /// persistent sheets are not in a named set and keep their flags.
    fn enableStyleSheetSet(self: *StyleEngine, name: []const u8) void {
        for (self.owners.items) |owner| {
            const record = owner.record;
            if (record.title.len != 0) record.disabled = !std.mem.eql(u8, record.title, name);
        }
    }

    /// A style read begins. Re-entering one - matching or a hook reaching
    /// computedStyle for the same document while it resolves - would rebuild
    /// the active sheets and replace cached styles under the outer read
    /// (Codex row 61 Q16): a Debug build stops there.
    fn enterResolution(self: *StyleEngine) void {
        if (builtin.mode == .debug and self.resolving) @panic("dom.style.computedStyle re-entered while it resolves the same document");
        self.resolving = true;
    }

    /// What matchMedia() makes of `text`, with a count of the caller's (media_texts.Parsed.release).
    pub fn parsedMediaText(self: *StyleEngine, allocator: Allocator, text: []const u8) error{OutOfMemory}!*media_texts.Parsed {
        const rare = try self.ensureRare();
        return rare.media_texts.parsed(allocator, text);
    }

    /// A MediaQueryList whose document this is was made (matchMedia).
    pub fn addMediaQueryList(self: *StyleEngine, list: *runtime.Instance, link: *MediaQueryLists.Link) Error!void {
        const rare = try self.ensureRare();
        rare.media_query_lists.add(link, list);
    }

    /// The MediaQueryList whose `link` this is is going.
    pub fn removeMediaQueryList(self: *StyleEngine, link: *MediaQueryLists.Link) void {
        const rare = self.rare orelse return;
        rare.media_query_lists.remove(link);
    }

    /// A new sheet of `text`, a style element's or what a link fetched, by HTML
    /// "create a CSS style sheet": a text that another element of the document
    /// has is read once (text_sheets.zig). The caller holds the one reference
    /// it returns with.
    pub fn sheetOfText(self: *StyleEngine, allocator: Allocator, text: []const u8, options: SheetRecord.Options) Error!*SheetRecord {
        // The first sheet of a document has no other to look for, and most have
        // no rare state for it.
        if ((self.rare == null and self.owners.items.len == 0 and !self.lost_owners) or !text_sheets.mayShare(text)) return SheetRecord.create(allocator, text, options);
        return (try self.ensureRare()).text_sheets.sheet(allocator, text, options);
    }

    /// DevTools is about to say which sheet a rule is in, and to change one where
    /// it stands: every sheet of `document`, whose engine this is, has its rules
    /// and their index for itself from here (text_sheets.zig). One that comes later
    /// has them when it is looked at.
    fn sheetsStandAlone(self: *StyleEngine, document: *runtime.Instance) Error!void {
        for (self.owners.items) |owner| try owner.record.standAlone(document);
    }

    /// `record`, the sheet an element or a processing instruction of
    /// `document` (whose engine this is) was given, is one of the document's.
    /// Idempotent.
    pub fn addOwner(self: *StyleEngine, document: *runtime.Instance, record: *SheetRecord) Error!void {
        // Registered already: taken out and put back, in case it moved.
        if (self.forgetOwner(record) != null) self.sheetsChanged(document);
        const root = try self.insertOwner(record);
        if (root) |tree| if (isShadowRoot(tree)) resource_loading.sheetJoinedTree(document, record) else resource_loading.sheetChanged(record);
        animationsSheetChanged(record);
        self.sheetsChangedIn(document, root orelse return self.sheetsChanged(document));
        // CSSOM 6.2 "add a CSS style sheet", steps 3–6. Registration
        // order establishes the preferred name; cascade order remains tree
        // order. Removing the first sheet never selects a different name.
        if (record.disabled) return;
        const preferred = if (self.rare) |rare| rare.preferred_set_name orelse "" else "";
        if (record.title.len != 0 and !record.alternate and preferred.len == 0)
            try self.changePreferredStyleSheetSetName(document, record.title);
        const current = if (self.rare) |rare| rare.preferred_set_name orelse "" else "";
        record.disabled = record.title.len != 0 and !std.mem.eql(u8, record.title, current);
    }

    /// The collector reached the document (runtime.VTable.trace_held_nodes): the objects that script got of its elements' sheets are kept. Reads
    /// only, in the collector's atomic pause.
    pub fn traceSheetObjects(self: *const StyleEngine, tracer: *script_engine.Tracer) void {
        if (!self.names_sheet_objects) return;
        for (self.owners.items) |owner| @import("objects.zig").traceSheet(owner.record, tracer);
    }

    /// `record`'s owner lets it go: it is no sheet of `document`, whose
    /// engine this is, from here on.
    pub fn removeOwner(self: *StyleEngine, document: *runtime.Instance, record: *SheetRecord) void {
        self.sheetsChangedIn(document, self.forgetOwner(record) orelse return self.sheetsChanged(document));
    }

    /// The final sweep's exit for an owner of this document's that no deinit
    /// reached (an orphan held past every realm's end, GH #414): the entry of
    /// `record`, its sheet, goes, and nothing else. No `sheetsChanged`: its
    /// resource invalidation reads the document's realm (document_activity),
    /// which a Browser's end has freed. The sheets will never be read again;
    /// the engine ends with its document's sweep. Reads only `owners`.
    pub fn ownerSwept(self: *StyleEngine, record: *SheetRecord) void {
        _ = self.forgetOwner(record);
    }

    /// The entry of `record` goes, if it has one, and the count it held. It
    /// is found by its rank. Until GitHub #1119 each element that came went
    /// over all of them for an entry of its own, and so did each that went: a
    /// page of components that have a style element each paid for the next
    /// one by how many it had. (Blink's candidates are in a linked hash set,
    /// TreeOrderedList: one goes in a step, and one that is not the last is
    /// placed by a walk back from the end.) The root of the tree that it was in.
    fn forgetOwner(self: *StyleEngine, record: *SheetRecord) ?*NodeBase {
        const owner = self.owners.orderedRemove(self.placeOf(record) orelse return null);
        self.lost_owners = true;
        record.owner_rank = 0;
        record.unref();
        return owner.root;
    }

    /// Where `record` is in `owners`.
    fn placeOf(self: *const StyleEngine, record: *const SheetRecord) ?usize {
        if (record.owner_rank == 0) return null;
        const at = std.sort.binarySearch(SheetOwner, self.owners.items, record.owner_rank, SheetOwner.compareRank) orelse
            invariant.fail(@src(), "a sheet with a rank is in its document's list of owners");
        invariant.assert(self.owners.items[at].record == record, @src());
        return at;
    }

    /// Where in `owners` the entry of `node`, a new owner, comes when a node
    /// beside it is an owner too: beside that one's, with no walk between two
    /// nodes. Libraries that write CSS put each style element behind the last
    /// of theirs, and others of the page's follow those.
    fn besideSibling(self: *const StyleEngine, node: *NodeBase) ?usize {
        const items = self.owners.items;
        if (node.previousSibling()) |previous| if (self.placeOfNode(previous)) |place| {
            // What is inside the one before comes before `node` as well.
            var at = place + 1;
            while (at < items.len and items[at].isInside(previous)) at += 1;
            return at;
        };
        if (node.next_sibling) |next| if (self.placeOfNode(next)) |place| {
            // And what is inside `node` comes behind it.
            var at = place;
            while (at > 0 and items[at - 1].isInside(node)) at -= 1;
            return at;
        };
        return null;
    }

    fn placeOfNode(self: *const StyleEngine, node: *NodeBase) ?usize {
        if (node.node_type != NodeBase.ELEMENT_NODE and node.node_type != NodeBase.PROCESSING_INSTRUCTION_NODE) return null;
        return self.placeOf(hooks.sheetOf(instanceOf(node) orelse return null) orelse return null);
    }

    /// `record` into `owners` at its owner's place in shadow-including tree order, so
    /// collecting the active sheets sorts nothing (GitHub #119, [ruling
    /// load119-12]): sorting every owner at each rebuild was 10-12% of
    /// techcrunch.com's window agent before load. Blink keeps its style
    /// sheet candidates the same way - StyleEngine's TreeOrderedList (third_
    /// party/blink/renderer/core/dom/tree_ordered_list.h, TreeOrderedList::
    /// Add, read for the design: it walks back from the end comparing
    /// document positions, shadow trees as composed). Here it is the place
    /// beside a sibling's (`besideSibling`), or it is searched for from where
    /// the last one was put (`placeAmong`), each comparison costing the
    /// distance between two nodes (`precedes`), so a sheet a script puts at
    /// the front of n siblings costs O(n) steps, not the O(n) comparisons of
    /// a walk back from the end.
    /// The root of the tree that it is in.
    fn insertOwner(self: *StyleEngine, record: *SheetRecord) Error!?*NodeBase {
        self.orderOwners();
        const node = instance_bridge.getNodeBase(record.owner_node orelse return null) orelse return null;
        const at = self.besideSibling(node) orelse place: {
            const items = self.owners.items;
            if (items.len == 0) break :place 0;
            const last = items.len - 1;
            break :place placeAmong(items, node, if (self.rare) |rare| @min(rare.last_owner_at, last) else last, self.orderSteps());
        };
        try self.owners.ensureUnusedCapacity(self.allocator, 1);
        if (self.rare) |rare| rare.last_owner_at = at;
        const rank = self.rankAt(at);
        const root = treeRoot(node);
        self.owners.insertAssumeCapacity(at, .{ .record = record, .root = root, .rank = rank });
        record.owner_rank = rank;
        record.ref();
        return root;
    }

    /// Where among `items`, which are some, `node` comes: looked for from `items[from]` outwards, twice as far each time, and then between the two that it is
    /// known to be between. A parser's sheets each follow the last one, and components are made one after the other: each of 3,600 on a page went by twelve
    /// others when it was looked for from the middle (GitHub #1121).
    fn placeAmong(items: []const SheetOwner, node: *NodeBase, from: usize, steps: ?*usize) usize {
        // Every item before `lo` precedes `node`; `items[hi]`, where there is one, does not.
        var lo: usize = 0;
        var hi: usize = items.len;
        var far: usize = 1;
        if (ownerPrecedes(items[from], node, steps)) {
            lo = from + 1;
            while (lo < hi) : (far *= 2) {
                const at = @min(lo + far, hi) - 1;
                if (!ownerPrecedes(items[at], node, steps)) {
                    hi = at;
                    break;
                }
                lo = at + 1;
            }
        } else {
            hi = from;
            while (lo < hi) : (far *= 2) {
                const at = hi -| far;
                if (ownerPrecedes(items[at], node, steps)) {
                    lo = at + 1;
                    break;
                }
                hi = at;
            }
        }
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (ownerPrecedes(items[mid], node, steps)) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    /// A rank for an entry that comes to `at`: between those of its two
    /// neighbours. An entry at either end is given the next step from there,
    /// so a parser's sheets, and those a script puts one before the other,
    /// never leave the others without room. Where two neighbours have no
    /// number between them, after 32 that came each between the last one and
    /// the one before it, all are given ranks again.
    fn rankAt(self: *StyleEngine, at: usize) u64 {
        const items = self.owners.items;
        if (items.len == 0) return SheetOwner.first_rank;
        if (at == items.len) {
            if (items[at - 1].rank <= std.math.maxInt(u64) - SheetOwner.rank_step) return items[at - 1].rank + SheetOwner.rank_step;
        } else if (at == 0) {
            if (items[0].rank > SheetOwner.rank_step) return items[0].rank - SheetOwner.rank_step;
        } else {
            const before = items[at - 1].rank;
            if (items[at].rank - before > 1) return before + (items[at].rank - before) / 2;
        }
        self.rankOwners();
        return self.rankAt(at);
    }

    /// Every entry's rank anew, a step from one to the next.
    fn rankOwners(self: *StyleEngine) void {
        for (self.owners.items, 0..) |*owner, i| {
            owner.rank = SheetOwner.first_rank + i * SheetOwner.rank_step;
            owner.record.owner_rank = owner.rank;
        }
    }

    /// A registered owner was moved by DOM "move" (`movingSteps`): the
    /// list is put back in tree order at its next read, and the active
    /// sheets are rebuilt.
    fn ownerMoved(self: *StyleEngine, document: *runtime.Instance) void {
        self.owners_unordered = true;
        self.sheetsChanged(document);
    }

    /// `owners` back in tree order after a move (`ownerMoved`), each with the
    /// root of the tree that it is in now: one stable sort, the unconnected
    /// ones last. Blink takes a moved candidate out of its TreeOrderedList and
    /// adds it back (HTMLLinkElement::RemovedFrom and InsertedInto during an
    /// atomic move); a moved subtree's owners move together here, so they are
    /// placed once for all, after the move.
    fn orderOwners(self: *StyleEngine) void {
        if (!self.owners_unordered) return;
        self.owners_unordered = false;
        for (self.owners.items) |*owner| if (owner.connected()) |node| {
            owner.root = treeRoot(node);
        };
        sorting.stable(SheetOwner, self.owners.items, self.orderSteps(), struct {
            fn lessThan(steps: ?*usize, a: SheetOwner, b: SheetOwner) bool {
                const na = a.connected() orelse return false;
                return precedes(na, b.connected() orelse return true, steps);
            }
        }.lessThan);
        self.rankOwners();
    }

    /// HTML 4.2.5.1's re-run trigger for the page's supported color schemes
    /// (HTMLMetaElement's own steps call it): the next style read finds
    /// them again.
    pub fn pageColorSchemesChanged(self: *StyleEngine) void {
        self.page_colors_dirty = true;
    }

    /// Another body may be the document's, or name other colors for its links
    /// (HTMLBodyElement's own steps call it): the next style read finds them
    /// again (dimension_hints.linkColors).
    pub fn linkColorsChanged(self: *StyleEngine) void {
        self.page_colors_dirty = true;
    }

    /// The colors that the document's body names for its links, as of the last
    /// style read that found `page_colors_dirty` set.
    pub fn linkColors(self: *const StyleEngine) css.color.LinkColors {
        return if (self.rare) |rare| rare.link_colors else .{};
    }

    /// The default language of `document`, whose engine this is, is another one
    /// (dom.document_language): a rule may ask for the language of any element
    /// that says none (Selectors 4 7.2 :lang()), so every style is resolved again
    /// when it is read, and no answer of a match is kept (`Rare.paths`). Blink's
    /// Document::SetContentLanguage does the same.
    pub fn defaultLanguageChanged(self: *StyleEngine, document: *runtime.Instance) void {
        if (self.active == null) return;
        self.moveGeneration(.language);
        if (self.rare) |rare| if (rare.language_laid_out) if (instance_bridge.getNodeBase(document)) |base| @import("../layout_source.zig").languageMoved(base, base);
        self.askForUpdate(document);
    }

    /// CSS Environment Variables 1: the document's environment variables
    /// changed (a safe-area inset, say): every cached style is recomputed on
    /// its next read - the generation each one's key carries moves, as a
    /// media change makes it move; no sheet is rebuilt.
    pub fn environmentChanged(self: *StyleEngine) void {
        self.moveGeneration(.environment);
    }

    /// Every cached style of the document is keyed again: the generation
    /// each one's key carries moves - the one place it does - and, when the
    /// document has its rare state, `cause` is recorded for the next full
    /// update's count (GitHub #427, update_counts.zig; a test pins this as
    /// the only move).
    fn moveGeneration(self: *StyleEngine, cause: update_counts.GenerationCause) void {
        self.generation +%= 1;
        const rare = self.rare orelse return;
        // The layout has heard of each element that these reach (designations.zig).
        if (cause == .top_layer) {
            rare.generations_told +%= 1;
            rare.matches_moved +%= 1;
        }
        rare.animations.generation_causes.insert(cause);
        if (rare.animations.trace) update_counts.traceGeneration(@intFromPtr(self), cause);
    }

    /// What a style stands for that is known by the rules it was made of, as of a read whose
    /// key has `generation`. What is in the top layer says which rules an element matches, and
    /// nothing of what they make: with the generation itself, a dialog that opened and closed
    /// ran the cascade of every element of the page, twice. (What is made of one in the top
    /// layer differs, and is asked for as that: matched_properties_cache.zig `Inputs`.)
    fn valuesGeneration(self: *const StyleEngine, generation: u64) u64 {
        return generation -% if (self.rare) |rare| rare.matches_moved else 0;
    }

    /// How often the generation has moved for what the layout is not told of element
    /// by element: what it reads every style again for (dom.layout_source `pulledFrom`).
    pub fn layoutGeneration(self: *const StyleEngine) @TypeOf(self.generation) {
        return self.generation -% if (self.rare) |rare| rare.generations_told else 0;
    }

    /// A state of some element moved, and which styles ask for it is not known. They
    /// find it out by their keys; the layout reads every one of them again.
    pub fn layoutReadsAll(self: *StyleEngine) void {
        const rare = self.ensureRare() catch return self.moveGeneration(.dynamic_state);
        rare.generations_told -%= 1;
    }

    /// The layout asks what moved since it was made (dom.layout_source `revision`):
    /// where sheets changed, the active ones are made again first. A change that
    /// is scoped to some elements reports each of them to the layout, and any other
    /// moves the generation. 0 once they stand for the sheets there are; the sheets
    /// version where there are none yet, or no room for them.
    pub fn sheetsForLayout(self: *StyleEngine, document: *runtime.Instance) u64 {
        const active = if (self.active) |*a| a else return self.sheets_version;
        if (active.sheets_version != self.sheets_version) _ = self.ensureActive(document) catch return self.sheets_version;
        return 0;
    }

    /// env() values are PULLED like media values: each style read compares
    /// the document's environment revision with the one its cached styles
    /// were computed with, and a moved revision invalidates them all (0: no
    /// provider, never invalidates; the last revision lives in Rare, so the
    /// embedded engine keeps its size).
    pub fn observeEnvironment(self: *StyleEngine, revision: u64) Error!void {
        const seen: u64 = if (self.rare) |r| r.environment_revision else 0;
        if (revision == seen) return;
        (try self.ensureRare()).environment_revision = revision;
        self.moveGeneration(.environment);
    }

    /// Selectors 4 section 9: top-layer membership changes ancestor state
    /// matching even when the focused/hovered/active element is unchanged.
    /// Pull its revision like environment variables; absent state stays 0
    /// and allocates no Rare data. No mutation path enters style resolution.
    pub fn observeTopLayer(self: *StyleEngine, revision: u64) Error!void {
        const seen: u64 = if (self.rare) |r| r.top_layer_revision else 0;
        if (revision == seen) return;
        (try self.ensureRare()).top_layer_revision = revision;
        self.moveGeneration(.top_layer);
    }

    /// Fullscreen 5.2's user-agent rules (ua_sheet's fullscreen sheet) are
    /// matched only while this document has a fullscreen element, as Blink
    /// adds its fullscreen sheet only once an element goes fullscreen
    /// (CSSDefaultStyleSheets::EnsureDefaultStyleSheetForFullscreen) and
    /// WebKit adds its own on demand: in the main sheet the universal
    /// :not(:root):fullscreen rule cost every element's resolution (lane
    /// ifr1's cost window: style1's flush bench +4.8% instructions per
    /// resolution). Re-read only when the top-layer revision moved - which
    /// recomputes every style (observeTopLayer) - so a resolution pays one
    /// bool. The document's own top layer: a frame's fullscreen element turns
    /// on its document's sheet, and its container in the parent turns on the
    /// parent's.
    fn observeFullscreen(self: *StyleEngine, document: *runtime.Instance) void {
        const rare = self.rare orelse return;
        if (rare.fullscreen_revision == rare.top_layer_revision) return;
        rare.fullscreen_revision = rare.top_layer_revision;
        const state = (@import("../top_layer.zig").ofDocument(document, false) catch null) orelse {
            rare.fullscreen_rules = false;
            return;
        };
        rare.fullscreen_rules = state.fullscreenElement() != null;
    }

    /// Whether the frame that the document is in is shown: what is in one that has no box has none, whatever its own style says, so no CSS
    /// animation and no transition runs there (GitHub #1158; CSS Animations 1 section 3, "setting the display property to none will terminate
    /// any running animation applied to the element and its descendants"; CSS Transitions 2 section 3, "no longer being rendered"). The
    /// document element's parent is one that is not rendered then (`resolvedStyleWith`), and the rest is as below any element that is not
    /// displayed. So is Blink's: Document::DisplayNoneChangedForFrame has the root's style made again, without layout objects below a frame
    /// that is not displayed (LayoutView::CanHaveChildren), and Element::DetachLayoutTree cancels. In Gecko the frame's end
    /// (nsSubDocumentFrame::Destroy, nsFrameLoader::Hide) takes the document's whole style with it.
    ///
    /// Pulled, as the environment is, and only for a document that declares an animation: nothing else hears of it. A frame whose box is
    /// there but not shown (`content-visibility`, a closed details) keeps what runs; it begins nothing before it was shown once (Chrome 159;
    /// in Firefox 162 it does).
    fn observeFrame(self: *StyleEngine, document: *runtime.Instance) void {
        const rare = self.rare orelse return;
        if (!rare.animations.declares or rare.frame == .none) return;
        const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
        if (navigable_container.of(window) == null) {
            rare.frame = .none;
            return;
        }
        const was = rare.frame;
        rare.frame = if (documentHasBoxes(document) and (was == .shown or documentIsShown(document))) .shown else .hidden;
        if ((was == .hidden) != (rare.frame == .hidden)) self.moveGeneration(.frame_shown);
    }

    /// The document's inspector style sheet (Blink's StyleEngine::
    /// CreateInspectorStyleSheet): made now - empty, owned by the document -
    /// if it has none, and returned borrowed. DevTools' CSS.createStyleSheet.
    /// `force` makes a new one in its place, as Blink's does every time it
    /// is called (the old one leaves the active sheets).
    pub fn inspectorSheet(self: *StyleEngine, document: *runtime.Instance, force: bool) Error!*SheetRecord {
        const rare = try self.ensureRare();
        if (!force) if (rare.inspector_sheet) |record| return record;
        const record = try SheetRecord.create(self.allocator, "", .{ .owner_node = null });
        record.inspector_document = document;
        if (rare.inspector_sheet) |old| old.unref();
        rare.inspector_sheet = record;
        self.sheetsChangedIn(document, instance_bridge.getNodeBase(document) orelse return error.OutOfMemory);
        return record;
    }

    /// The document's inspector style sheet, if DevTools made one.
    pub fn existingInspectorSheet(self: *const StyleEngine) ?*SheetRecord {
        const rare = self.rare orelse return null;
        return rare.inspector_sheet;
    }

    /// Sheets of `document`, whose engine this is, changed their flags or their
    /// places, whichever tree they are in: the active sheets, all of them, are
    /// made again when style is next read. (`sheetsChangedIn`: where the tree is
    /// known.)
    pub fn sheetsChanged(self: *StyleEngine, document: *runtime.Instance) void {
        if (self.rare) |rare| rare.changed.all = true;
        self.sheets_version +%= 1;
        self.askForUpdate(document);
    }

    /// The rules or the media of `record`, a sheet that reports to this engine's
    /// document, are others: the next build makes its tree's sheets again. A sheet
    /// that a script made may be in any number of trees, which are looked for then.
    fn contentsChanged(self: *StyleEngine, record: *SheetRecord) void {
        if (self.rare != null) if (record.outermost().owner_node) |owner| {
            const node = instance_bridge.getNodeBase(owner);
            if (node != null and node.?.is_connected) {
                // A connected node's tree is the document's or a shadow root's. (Asked by
                // its type: `isShadowRoot` compares with the interface, which has the
                // tests of the sheets' own code link all of them.)
                const root = treeRoot(node.?);
                if (root.node_type == NodeBase.DOCUMENT_NODE) self.rare.?.changed.document_tree = true else self.markTree(root);
            } else self.rare.?.changed.contents = true;
        } else {
            self.rare.?.changed.contents = true;
        };
        self.sheets_version +%= 1;
    }

    /// `record`, a sheet of an element of `document`, whose engine this is, was
    /// turned on or off, is for other media, or was given an import's sheet.
    pub fn flagsChanged(self: *StyleEngine, document: *runtime.Instance, record: *SheetRecord) void {
        self.contentsChanged(record);
        self.askForUpdate(document);
    }

    /// The pseudo-elements beside ::before and ::after to which a rule of the
    /// document's sheets, a shadow tree's too, may give a picture.
    pub fn picturedPseudos(self: *const StyleEngine) resource_loading.PicturedPseudos {
        var out: resource_loading.PicturedPseudos = .empty;
        const active = if (self.active) |*a| a else return out;
        for (active.sheets.items) |*s| if (s.facts.pictured) out.setUnion(s.contents.pictured());
        for (active.scopes.values()) |*scope| for (scope.sheets.items) |*s| if (s.facts.pictured) out.setUnion(s.contents.pictured());
        return out;
    }

    /// Whether a rule of the document's sheets may give a ::marker another text or other letters than its item has.
    fn givesMarkersLetters(self: *const StyleEngine) bool {
        const active = if (self.active) |*a| a else return false;
        for (active.sheets.items) |*s| if (s.facts.marker_letters) return true;
        for (active.scopes.values()) |*scope| for (scope.sheets.items) |*s| if (s.facts.marker_letters) return true;
        return false;
    }

    /// Whether a rule of the document's sheets is for a ::first-letter or a ::first-line.
    pub fn stylesFirstText(self: *const StyleEngine) bool {
        const active = if (self.active) |*a| a else return false;
        for (active.sheets.items) |*s| if (s.facts.first_text) return true;
        for (active.scopes.values()) |*scope| for (scope.sheets.items) |*s| if (s.facts.first_text) return true;
        return false;
    }

    /// The images and fonts that the styles name may be others, whichever style:
    /// a sheet's @font-face rules came or went too.
    fn resourcesChanged(self: *StyleEngine) void {
        const resources = self.resourceState() orelse return;
        resources.touchAll();
        resources.faceRulesMoved();
    }

    /// Styles of `document`, whose engine this is, may be others from here on
    /// and no mutation of its tree said so: whoever waits for that - its
    /// transitions and animations, its images and fonts, an observer - is
    /// looked at when the task is over (dom.update_the_rendering.changed).
    fn askForUpdate(_: *const StyleEngine, document: *runtime.Instance) void {
        @import("../update_the_rendering.zig").changed(document);
    }

    /// The override styles of SVG's animations are others, and whose is not known
    /// (dom.smil.document_animations: a script changed an animation): no DOM
    /// mutation moved the tree version, so every cached style is keyed again on
    /// the generation.
    pub fn animatedOverrideStyleChanged(self: *StyleEngine) void {
        self.drawings = .unknown;
        self.moveGeneration(.svg_animation);
    }

    /// What SVG's animations declare for `node`'s element, of `document`, whose
    /// engine this is, is something else from here on: its style is stale, and
    /// what inherits from it, and no other (GitHub #1479). Every style where that
    /// cannot be told, as in the middle of a style's resolution, which found that
    /// the animated attribute has another base value.
    pub fn animatedDeclarationsChanged(self: *StyleEngine, document: *runtime.Instance, node: *NodeBase) void {
        if (self.active == null) return;
        const document_node = instance_bridge.getNodeBase(document) orelse return self.animatedOverrideStyleChanged();
        if (!invalidation.declarationsChanged(node, document_node, self)) return self.animatedOverrideStyleChanged();
        self.stateChangeHandled(document);
    }

    /// An element's dynamic pseudo-class state changed without a DOM tree
    /// mutation (Blink Element::PseudoStateChanged / WebKit
    /// Element::invalidateStyleForSubtree / Gecko Element::UpdateState,
    /// adapted to Crane's pull-based generation model): form controls
    /// (checked/indeterminate/selected/value/validity/user-validity/picker),
    /// custom elements (:defined, :state()), and media playback/mute state.
    ///
    /// Fast path: disconnected elements and documents that have never read
    /// style (`active == null`) pay nothing. Otherwise bumps `generation`
    /// so cached styles recompute on next read, and wakes the rendering loop
    /// if somebody hears of it there (`askForUpdate`).
    pub fn notifyDynamicStateChanged(self: *StyleEngine, document: *runtime.Instance) void {
        if (self.active == null) return;
        self.moveGeneration(.dynamic_state);
        self.askForUpdate(document);
    }

    /// A dynamic state change the style invalidation handled
    /// (invalidation.stateChanged): no DOM mutation moved the tree version
    /// and the generation stays, so the next step-16 update walks the marked
    /// paths; the rendering loop wakes as for notifyDynamicStateChanged.
    pub fn stateChangeHandled(self: *StyleEngine, document: *runtime.Instance) void {
        if (self.active == null) return;
        const rare = self.ensureRare() catch return self.notifyDynamicStateChanged(document);
        rare.invalidation.pending = true;
        rare.invalidation.reached = true;
        rare.invalidation.state_changes +%= 1;
        self.askForUpdate(document);
    }

    /// Whether `active`'s sheets are the ones it was built from, the
    /// sheets version already found unmoved. When every sheet reports its
    /// changes here (`Active.reported`) that is the answer, O(1), as
    /// Blink's CSSStyleSheet::DidMutate marks its tree scope's active style
    /// dirty (StyleEngine::SetNeedsActiveStyleUpdate) and the update reads
    /// that one flag, never the sheets (core/css/css_style_sheet.cc,
    /// style_engine.cc; read for the design). Otherwise each sheet's
    /// contents version is compared with the one the build saw: a stale
    /// view's contents are freed, so this check is what keeps them unread.
    /// Debug builds compare them on the O(1) path too (GitHub #436).
    fn contentsFresh(self: *StyleEngine, active: *const Active) bool {
        if (active.reported()) {
            if (builtin.mode == .debug) invariant.assert(active.contentsCurrent(), @src());
            return true;
        }
        if (builtin.mode == .debug) if (self.rare) |rare| {
            rare.freshness_walks += 1;
        };
        return active.contentsCurrent();
    }

    /// Whether a change to each sheet that a tree's build looked at reaches this
    /// engine (`sheetDocument` is `document`).
    fn sheetsReportHere(document: *runtime.Instance, sheets: []const ActiveSheet, watched: *const Watches) bool {
        for (sheets) |s| if (sheetDocument(s.record) != document) return false;
        for (watched.list.items) |w| if (sheetDocument(w.record) != document) return false;
        return true;
    }

    /// Whether every input `prepare` reads is where the last one that took
    /// `stamp` left it (`provenRead`). `environment` holds
    /// (ReadEnvironment.holds), so the media values do.
    fn unmoved(self: *const StyleEngine, rare: *const Rare, state: *const document_internals.InternalState, document: *runtime.Instance, stamp: *const ProofStamp, environment: *const read_environment.ReadEnvironment) bool {
        const registry = environment.registry;
        // The tree, then the styles' own versions.
        const tree = state.refcounts.version.tree;
        if (tree -% rare.invalidation.unread != stamp.dom_version or tree -% rare.invalidation.handled != stamp.key.tree_version or
            self.stateMoves() != stamp.state_changes or rare.rules_epoch != stamp.rules_epoch or
            rare.slot_version != stamp.key.slot_version) return false;
        // The generation, and the serials' epoch it carries
        // (effect_stack.beginStyleReadOn), which a read may be due to roll.
        if (self.generation +% registry.serial_epoch != stamp.key.generation or registry.style_serial >= registry.serial_epoch_end or
            registry.values_revision != stamp.values_revision or registry.animations.items.len != stamp.animations) return false;
        // The active sheets (`ensureActive`): changed ones move
        // `sheets_version` when each reports here.
        const active = if (self.active) |*a| a else return false;
        if (active.sheets_version != self.sheets_version or !active.reported() or active.quirks != (state.mode == .quirks) or self.page_colors_dirty) return false;
        // What `ensureActive` observes.
        const top_layer: u64 = if (state.interaction_state) |shared| (if (shared.top_layer) |layer| layer.revision else 0) else 0;
        if (top_layer != rare.top_layer_revision or environment.variablesRevision() != rare.environment_revision) return false;
        // The singleton states: usually none, and then nothing to look up.
        const none = state.active_element == null and (if (state.rareData()) |links|
            links.hovered_element == null and links.pointed_element == null and links.activated_element == null and links.target_element == null
        else
            true);
        const singletons: SingletonState = if (none) .{ .key = @splat(0), .focused = null } else singletonStateWith(self, document, environment.focus_visible_revision);
        if (singletons.focused != stamp.focused or !std.mem.eql(u64, &singletons.key, &stamp.key.singletons)) return false;
        const focused = singletons.focused orelse return true;
        return areaHasFocus(self, focused, &stamp.key) == stamp.focus_matches;
    }

    /// Whether a sheet of `document`'s own tree may have an @view-transition rule (SheetRecord.mayAskForTransition).
    fn mayAskForTransition(self: *const StyleEngine, document: *runtime.Instance) bool {
        for (self.owners.items) |owner| if (owner.root.node_type == NodeBase.DOCUMENT_NODE and owner.record.mayAskForTransition()) return true;
        const adopted = hooks.adoptedSheetsOf(document) orelse return false;
        for (adopted.records.items) |record| if (record.mayAskForTransition()) return true;
        return false;
    }

    /// The active sheets, rebuilt first if anything they depend on moved.
    pub fn ensureActive(self: *StyleEngine, document: *runtime.Instance) Error!*Active {
        if (builtin.mode == .debug) if (self.rare) |rare| {
            rare.active_checks += 1;
        };
        try self.observeEnvironment(hooks.environmentRevision(document));
        try self.observeTopLayer(@import("../top_layer.zig").revisionOf(document));
        self.observeFullscreen(document);
        self.observeFrame(document);
        const media = hooks.mediaValues(document);
        if (self.rare) |rare| rare.viewport_moved = false;
        const quirks = isQuirks(document);
        if (self.active) |*a| if (a.quirks == quirks and a.media.eql(media)) {
            if (a.sheets_version == self.sheets_version and self.contentsFresh(a)) return a;
            if (try self.rebuildTrees(document, a)) return a;
        };
        var built: Active = .{ .sheets_version = self.sheets_version, .media = media, .quirks = quirks };
        errdefer built.deinit(self.allocator);
        try self.buildActive(document, &built);
        // The previous build is held until the new one is compared with it: a
        // change scoped to some styles keeps the generation (`restyleChanged`).
        var previous = self.active;
        defer if (previous) |*p| p.deinit(self.allocator);
        self.active = built;
        if (self.rare) |rare| {
            rare.changed.clear(self.allocator);
            // The invalidation's names were the old sheets'.
            rare.invalidation.dropFeatures(self.allocator);
            rare.blocks_epoch +%= 1;
        }
        const active = &self.active.?;
        const scoped = if (previous) |*p| self.restyleTrees(document, p, active) else false;
        // From here a style of the document can be cached: the mutation
        // hooks' cheap test (NodeBase.DocumentBits.styles_read).
        if (instance_bridge.getNodeBase(document)) |base| if (base.node_type == NodeBase.DOCUMENT_NODE) {
            base.documentBits().styles_read = true;
        };
        if (!scoped) self.sheetsRebuilt();
        // The net for sheets that join without addOwner (adopted and
        // constructed sheets): an active sheet that declares a transition or
        // an animation opens the gate.
        self.noteSaid(document, activeSays(active, self.notYetSaid()));
        return active;
    }

    /// The sheets of the trees that changed since `active` was built, made again
    /// in it (`SheetChanges`), whose media environment stands: every other tree
    /// has the ones it had. Then their elements' styles are the only ones that may
    /// be others (`restyleChanged`). False where it is not known which trees
    /// changed: all are built.
    fn rebuildTrees(self: *StyleEngine, document: *runtime.Instance, active: *Active) Error!bool {
        const allocator = self.allocator;
        const rare = self.rare orelse return false;
        const changed = &rare.changed;
        if (changed.all or self.owners_unordered) return false;
        if (changed.contents or !active.reported()) try self.markChangedContents(rare, active);

        const Made = struct {
            /// Where the active sheets have the tree's; the shadow root, unless it is
            /// freed, and another may be there now.
            key: *NodeBase,
            scope: ?Scope = null,
        };
        var made: std.ArrayList(Made) = .empty;
        defer {
            for (made.items) |*tree| if (tree.scope) |*scope| scope.deinit(allocator);
            made.deinit(allocator);
        }
        var trees: std.ArrayList(TreeChange) = .empty;
        defer trees.deinit(allocator);
        var owners: std.ArrayList(SheetOwner) = .empty;
        defer owners.deinit(allocator);
        try self.ownersOfShadowTrees(&changed.trees, &owners);
        try made.ensureTotalCapacityPrecise(allocator, changed.trees.count());
        for (changed.trees.keys(), changed.trees.values()) |key, ref| {
            made.appendAssumeCapacity(.{ .key = key });
            const tree = &made.items[made.items.len - 1];
            const root = if (ref.get()) |node| (if (node.is_connected) node else null) else null;
            if (root) |node| tree.scope = try self.buildScope(document, &active.media, node, ownersIn(owners.items, node));
            try noteTreeChange(allocator, &trees, root, active.scopes.getPtr(key), if (tree.scope) |*scope| scope else null);
        }
        // The document tree's, beside those.
        var sheets: std.ArrayList(ActiveSheet) = .empty;
        defer freeSheets(allocator, &sheets);
        var watched: Watches = .{};
        defer watched.deinit(allocator);
        if (changed.document_tree) {
            dropping.all(&owners);
            for (self.owners.items) |owner| if (owner.root.node_type == NodeBase.DOCUMENT_NODE and owner.connected() != null) try owners.append(allocator, owner);
            try self.buildTree(document, document, &active.media, owners.items, &sheets, &watched);
        }
        try active.scopes.reserve(allocator, made.items.len);

        // Nothing fails from here on. First what is asked of the old sheets and the
        // new, while both are there.
        const own = [1]TreeChange{.{ .root = null, .old = active.sheets.items, .new = if (changed.document_tree) sheets.items else active.sheets.items }};
        const own_moved = !sameSheets(own[0].old, own[0].new);
        var edited: EditedRules = .{};
        defer edited.deinit(allocator);
        const scoped = if (own_moved or trees.items.len != 0) self.restyleChanged(document, active, own[0].new, trees.items, &edited) else stands: {
            self.stylesStand();
            break :stands true;
        };
        // (A sheet whose rules were edited has another index of them, where its
        // rules are only more: what was read of the old one is not of that.)
        if (own_moved or edited.list.items.len != 0) rare.own_epoch +%= 1;
        var rules_go = edited.blocks_go;
        for ([_][]const TreeChange{ trees.items, own[0..@intFromBool(own_moved)] }) |changes| {
            for (changes) |*tree| {
                // What found a rule by a name, or none, may find another now.
                if (factsOf(tree.old).named or factsOf(tree.new).named) rules_go = true;
                for (tree.new) |*s| self.sheetJoins(document, s.record);
            }
            self.extendFeatures(rare, active, changes, scoped);
        }
        for (edited.list.items) |*one| self.extendFeaturesWith(rare, active, one.contents);
        for (made.items) |*tree| {
            active.answersAfter(.of(active.scopes.getPtr(tree.key)), .of(if (tree.scope) |*scope| scope else null));
            // The old one is freed at the end, when all is in its place.
            tree.scope = active.scopes.replace(tree.key, tree.scope);
            if (tree.scope) |*old| if (uncount(old.sheets.items)) {
                rules_go = true;
            };
        }
        if (changed.document_tree) {
            active.answersAfter(.{ .sheets = active.sheets.items, .watched = active.watched.list.items }, .{ .sheets = sheets.items, .watched = watched.list.items });
            if (uncount(active.sheets.items)) rules_go = true;
            // The old ones are freed where the new are now.
            std.mem.swap(std.ArrayList(ActiveSheet), &sheets, &active.sheets);
            std.mem.swap(Watches, &watched, &active.watched);
            active.own_reported = sheetsReportHere(document, active.sheets.items, &active.watched);
        }
        active.sheets_version = self.sheets_version;
        changed.clear(allocator);
        if (rules_go) rare.blocks_epoch +%= 1;
        if (!scoped) self.sheetsRebuilt();
        if (builtin.mode == .debug) self.checkAgainstWhole(document, active);
        return true;
    }

    /// One tree has the sheets of `new` where it had those of `old`, whose root may
    /// be freed and another's place now: an entry of `trees` for it, unless they are
    /// the same.
    fn noteTreeChange(allocator: Allocator, trees: *std.ArrayList(TreeChange), root: ?*NodeBase, old: ?*const Scope, new: ?*const Scope) Error!void {
        if (old != null and new != null and old.?.ref.eql(new.?.ref)) {
            if (!sameSheets(old.?.sheets.items, new.?.sheets.items)) try trees.append(allocator, .{ .root = root, .old = old.?.sheets.items, .new = new.?.sheets.items });
            return;
        }
        if (old) |scope| if (scope.sheets.items.len != 0) {
            const node = scope.ref.get();
            try trees.append(allocator, .{ .root = if (node != null and node.?.is_connected) node else null, .old = scope.sheets.items });
        };
        if (new) |scope| if (scope.sheets.items.len != 0) try trees.append(allocator, .{ .root = root, .new = scope.sheets.items });
    }

    /// The trees with a sheet whose contents are others than `active` has: that
    /// some are, an edit of a sheet made by script says, and nothing says it of one
    /// that reports to another document.
    fn markChangedContents(self: *StyleEngine, rare: *Rare, active: *const Active) Error!void {
        if (!Active.treeCurrent(active.sheets.items, &active.watched)) rare.changed.document_tree = true;
        for (active.scopes.keys(), active.scopes.values()) |root, *scope| {
            if (!scope.current()) try rare.changed.trees.put(self.allocator, root, scope.ref);
        }
    }

    /// Debug builds: `active`, of which some trees' sheets were made again, is what
    /// a build of all of them makes.
    fn checkAgainstWhole(self: *StyleEngine, document: *runtime.Instance, active: *const Active) void {
        const rare = self.rare orelse return;
        const built = rare.trees_built;
        defer rare.trees_built = built;
        var whole: Active = .{ .sheets_version = active.sheets_version, .media = active.media, .quirks = active.quirks };
        defer whole.deinit(self.allocator);
        self.buildActive(document, &whole) catch return;
        if (!sameSheets(active.sheets.items, whole.sheets.items) or !active.watched.same(&whole.watched)) invariant.fail(@src(), "the document tree's sheets changed, and nobody said so");
        for (whole.scopes.keys(), whole.scopes.values()) |root, *scope| {
            const kept = active.scopes.getPtr(root) orelse invariant.fail(@src(), "a shadow tree has sheets, and nobody said that they came");
            if (!kept.ref.eql(scope.ref)) invariant.fail(@src(), "a shadow root is freed, and nobody said that it left the document");
            if (kept.depth != scope.depth) invariant.fail(@src(), "a shadow tree is in another tree than it was, and nobody said so");
            if (!sameSheets(kept.sheets.items, scope.sheets.items) or !kept.watched.same(&scope.watched)) invariant.fail(@src(), "a shadow tree's sheets changed, and nobody said so");
        }
        if (active.scopes.count() != whole.scopes.count()) invariant.fail(@src(), "a shadow tree has no sheets any more, and nobody said that they left");
        if (active.own_reported != whole.own_reported or active.scopes.unreported() != whole.scopes.unreported()) invariant.fail(@src(), "whether the sheets report their changes is not what it was");
    }

    /// The active sheets that were just built may give any element another style,
    /// and any text another font.
    fn sheetsRebuilt(self: *StyleEngine) void {
        self.moveGeneration(.sheets_rebuilt);
        // Each says anew what it names.
        if (self.rare) |rare| rare.animation_names.clear(self.allocator);
        self.resourcesChanged();
    }

    /// Whether this document declares CSS transitions or CSS animations
    /// (`AnimationGate`).
    fn declaresAnimations(self: *const StyleEngine) bool {
        const rare = self.rare orelse return false;
        return rare.animations.declares;
    }

    /// A transition or animation declaration reached this document: from now on its
    /// rendering opportunities update its style, and its mutations ask for
    /// one (dom.update_the_rendering's watch).
    fn noteAnimationDeclaration(self: *StyleEngine, document: *runtime.Instance) void {
        const rare = self.ensureRare() catch return;
        if (rare.animations.declares) return;
        rare.animations.declares = true;
        // From here its style updates run (`recalculate`): its Browser's
        // trace switch, read once (update_counts.UpdateTrace).
        rare.animations.trace = update_counts.traceEnabled(document);
        @import("../update_the_rendering.zig").watchStyle(document);
    }

    /// A declaration reached this document by which an element remembers how large it was: from now on its boxes are waited for at its rendering
    /// opportunities.
    fn noteRememberedSizes(self: *StyleEngine, document: *runtime.Instance) void {
        const rare = self.ensureRare() catch return;
        if (rare.remembered != null) return;
        rare.remembered = remembered_sizes.RememberedSizes.create(self.allocator) catch return;
        @import("../update_the_rendering.zig").watchStyle(document);
    }

    /// A declaration reached this document by which a scroll container snaps: from now on who asks where something is, or how far it is scrolled, is told after
    /// what its layout may have scrolled (html.scroll_snap).
    fn noteScrollSnaps(self: *StyleEngine, document: *runtime.Instance) void {
        const rare = self.ensureRare() catch return;
        if (rare.snaps != null) return;
        const counts = @import("../refcount.zig").documentCounts(document) orelse return;
        rare.snaps = scroll_snaps.ScrollSnaps.create(self.allocator) catch return;
        counts.may_snap = true;
    }

    /// `record` is a sheet of this document, or one of its sheets with other rules: what one of them says that only an update of the rendering finds.
    fn sheetJoins(self: *StyleEngine, document: *runtime.Instance, record: *SheetRecord) void {
        self.noteSaid(document, record.says(self.notYetSaid()));
    }

    /// What only an update of the rendering finds of a declaration, as long as none of the document's has said it.
    fn notYetSaid(self: *const StyleEngine) Says {
        const rare = self.rare orelse return .{ .animates = true, .remembers = true, .snaps = true };
        return .{ .animates = !rare.animations.declares, .remembers = rare.remembered == null, .snaps = rare.snaps == null };
    }

    /// A declaration of `document`, whose engine this is, said so.
    fn noteSaid(self: *StyleEngine, document: *runtime.Instance, said: Says) callconv(hot) void {
        if (said.animates) self.noteAnimationDeclaration(document);
        if (said.remembers) self.noteRememberedSizes(document);
        if (said.snaps) self.noteScrollSnaps(document);
    }

    fn noteAnimationNames(self: *StyleEngine, style: *const ComputedStyle) void {
        const rare = self.ensureRare() catch return;
        for (style.get(.animation_name).animation_list.items.items) |item| if (item == .name) rare.animation_names.note(self.allocator, item.name);
    }

    /// `style`, just resolved, may name a timeline, or its element named one. (Without memory for it nobody finds the name.)
    fn noteTimelineNames(self: *StyleEngine, element: *runtime.Instance, pseudo: ?[]const u8, style: *const ComputedStyle) void {
        const rare = self.ensureRare() catch return;
        timeline_names.note(&rare.timeline_names, self.allocator, element, pseudo, style) catch {};
    }

    /// `restyleChanged` for a build of all trees, `old` the previous build and
    /// `new` this one.
    fn restyleTrees(self: *StyleEngine, document: *runtime.Instance, old: *const Active, new: *const Active) bool {
        if (!old.media.eql(new.media) or old.quirks != new.quirks) return false;
        var trees: std.ArrayList(TreeChange) = .empty;
        defer trees.deinit(self.allocator);
        var edited: EditedRules = .{};
        defer edited.deinit(self.allocator);
        for (old.scopes.keys(), old.scopes.values()) |key, *scope| {
            const now = new.scopes.getPtr(key);
            noteTreeChange(self.allocator, &trees, if (now) |other| other.ref.node else null, scope, now) catch return false;
        }
        for (new.scopes.keys(), new.scopes.values()) |key, *scope| {
            if (old.scopes.contains(key)) continue;
            noteTreeChange(self.allocator, &trees, key, null, scope) catch return false;
        }
        return self.restyleChanged(document, old, new.sheets.items, trees.items, &edited);
    }

    /// Under one media environment `trees`, the shadow trees whose sheets are
    /// others than in the build `old`, and the document's elements that a rule of
    /// a sheet that came to its tree, whose are `sheets` now, or left it names are invalidated
    /// (invalidation.invalidateShadowScope, invalidateRuleSubjects) and the
    /// generation stays, as Blink's StyleEngine::
    /// UpdateActiveStyleSheetsInShadow applies a shadow tree's changed rule
    /// sets to that tree scope and StyleEngine::InvalidateForRuleSetChanges
    /// a document's by their features (core/css/style_engine.cc; read for
    /// the design). (No matched-properties entry or CSS animation outlives a freed
    /// rule block: `rulesEpoch`.)
    /// So for the rules of a sheet that came, went or were written to one by one
    /// (`SheetRecord.Edits`), which are compiled for it, as a sheet of their own,
    /// into `edited`: their places among the others move no style but those that
    /// they match.
    /// False - the generation moves, every cached style is keyed again - for
    /// a sheet that is another in more than that, a change of the document's
    /// layer order, an added or removed sheet with a global rule (@property
    /// and the rest: `localRules`) or with rules a subject cannot name, or a
    /// mark that cannot be made ([ruling load119-26]).
    fn restyleChanged(self: *StyleEngine, document: *runtime.Instance, old: *const Active, sheets: []const ActiveSheet, trees: []const TreeChange, edited: *EditedRules) bool {
        const rare = self.ensureRare() catch return false;
        var changed: std.ArrayList(*const Contents) = .empty;
        defer changed.deinit(self.allocator);
        if (!sameSheets(old.sheets.items, sheets)) {
            if (!self.sheetDiff(old.sheets.items, sheets, &changed, true, edited)) return false;
        }
        var scope_changes: std.ArrayList(*const Contents) = .empty;
        defer scope_changes.deinit(self.allocator);
        // Where each tree's part of them ends.
        var ends: std.ArrayList(usize) = .empty;
        defer ends.deinit(self.allocator);
        for (trees) |*tree| {
            if (!self.sheetDiff(tree.old, tree.new, &scope_changes, false, edited)) return false;
            ends.append(self.allocator, scope_changes.items.len) catch return false;
        }
        const document_node = instance_bridge.getNodeBase(document) orelse return false;
        if (changed.items.len != 0 and !invalidation.invalidateRuleSubjects(self.allocator, document_node, changed.items)) return false;
        // The document's @keyframes are found from every tree. Of a name that no style has had there is no element to look for (GitHub #1318).
        const is_named = named: for (changed.items) |contents| {
            for (contents.keyframes_rules.items) |entry| if (rare.animation_names.has(entry.rule.prelude)) break :named true;
        } else false;
        if (is_named and !invalidation.invalidateNaming(document_node, changed.items)) return false;
        for (trees, ends.items, 0..) |*tree, end, i| if (tree.root) |root| {
            // One that came with its sheets, or lost them all, has every style made
            // anew; one that stays, the styles that the changed rules name.
            const rules = scope_changes.items[if (i == 0) 0 else ends.items[i - 1]..end];
            const narrow = tree.old.len != 0 and tree.new.len != 0 and keptInPlace(tree.old, tree.new) and for (rules) |contents| {
                if (contents.known_facts.?.named) break false;
            } else true;
            if (!(if (narrow) invalidation.invalidateScopeSubjects(self.allocator, root, rules) else invalidation.invalidateShadowScope(root))) return false;
        };
        // A face gives no element another style: a style has the names of its families, and the lengths that a font measures are half an em whatever the font
        // is (css.math_values; GitHub #1207). What the page shows may need it, which the next frame finds (GitHub #1332). Blink styles every element again
        // (StyleEngine::FontsNeedUpdate), whose computed styles hold the font itself. (No face of a shadow tree's is the document's: `Set.reconcile`. A layout that
        // measures with the faces themselves, GitHub #514, will have to hear of each that has loaded.)
        for (changed.items) |contents| if (contents.font_rules.items.len != 0) {
            rare.face_rules_epoch +%= 1;
            if (self.resourceState()) |resources| resources.faceRulesMoved();
            break;
        };
        rare.rules_epoch +%= 1;
        rare.invalidation.pending = true;
        self.stylesStand();
        return true;
    }

    /// The last step-16 update's styles stand under the active sheets there are
    /// now, but for the marks, which the next update walks.
    fn stylesStand(self: *StyleEngine) void {
        const rare = self.rare orelse return;
        if (rare.animations.updated) |*updated| {
            if (updated.key.generation == self.generation) updated.sheets_version = self.sheets_version;
        }
    }

    /// The sheets in `was` and not `now` (removed), in `now` and not `was`
    /// (added), the rules that came, went or were written to in one that is in
    /// both (`edited`) and, in the document tree, the kept sheets whose cascade
    /// order moved (`moved`), appended to `changed`; false when the
    /// change reaches every style: a sheet in both that is another in more than
    /// such rules or, in the document tree (`document_tree`), whose layer order
    /// changed, or an added or removed sheet with a global rule. A removed sheet's
    /// contents are read only while its record still has them (a sheet edited
    /// since was rebuilt).
    ///
    /// A style element that a script takes out and puts in again has another sheet
    /// after that, of the same text: it is the old one here (`meansSame`). A page
    /// whose components bring their styles moves all its server's style elements
    /// into its head as it starts, and all of its styles were made anew for that
    /// (GitHub #2032).
    fn sheetDiff(self: *StyleEngine, was: []const ActiveSheet, now: []const ActiveSheet, changed: *std.ArrayList(*const Contents), document_tree: bool, edited: *EditedRules) bool {
        // Nearly always one sheet came, went or was edited among many that are as
        // they were: those before it and behind it are not looked for in each other.
        // (One that is among them too, listed twice, is one more in what is left.)
        var first: usize = 0;
        while (first < was.len and first < now.len and meansSame(&was[first], &now[first])) first += 1;
        var last: usize = 0;
        while (last < was.len - first and last < now.len - first and meansSame(&was[was.len - 1 - last], &now[now.len - 1 - last])) last += 1;
        const old = was[first .. was.len - last];
        const new = now[first .. now.len - last];
        // In the document tree no sheet is listed twice (adoptedStyleSheets
        // may list one more than once): otherwise the cascade order of rules
        // no added or removed sheet holds changed.
        if (document_tree and (hasDuplicateSheet(old) or hasDuplicateSheet(new))) return false;
        // Which of `old` each of `new` is.
        const none = std.math.maxInt(u32);
        const is_old = self.allocator.alloc(u32, new.len) catch return false;
        defer self.allocator.free(is_old);
        @memset(is_old, none);
        for (new, is_old) |*after, *which| if (sheetIndex(old, after.record)) |index| {
            which.* = @intCast(index);
        };
        for (old, 0..) |*before, index| {
            const after = sheetIn(new, before.record) orelse {
                if (before.record.contents_version != before.contents_version) return false;
                // Another of the same text and with the same place among the layers, which none of the old ones is.
                const another = for (new, is_old) |*one, *which| {
                    if (which.* == none and meansSame(before, one)) break which;
                } else null;
                if (another) |which| {
                    which.* = @intCast(index);
                    continue;
                }
                if (!localRules(before.contents)) return false;
                changed.append(self.allocator, before.contents) catch return false;
                continue;
            };
            if (after.contents != before.contents or after.contents_version != before.contents_version) {
                const contents = edited.of(self.allocator, after.record, before.contents_version) orelse return false;
                changed.append(self.allocator, contents) catch return false;
            }
            if (document_tree and (!std.mem.eql(u16, after.layer_order, before.layer_order) or after.import_layer != before.import_layer)) return false;
            // (It was moved, and is another element's now: `moveBefore()`.)
            if (after.place != before.place) {
                if (!localRules(after.contents)) return false;
                changed.append(self.allocator, after.contents) catch return false;
            }
        }
        for (new, is_old) |*after, which| {
            if (which != none) continue;
            if (!localRules(after.contents)) return false;
            changed.append(self.allocator, after.contents) catch return false;
        }
        // (Of one that stands there twice no place is the one that it had.)
        const all = !document_tree and !sameRow(old, new) and (hasDuplicateSheet(old) or hasDuplicateSheet(new));
        return self.moved(new, is_old, all, changed);
    }

    /// The sheets that have another place among the others than they had, to `changed`: `is_old` says of each of `new` which of the old ones it is, and `maxInt` of
    /// one that is none. `all`: each has.
    ///
    /// GitHub #659: the rules of two sheets change their order against each other
    /// where the sheets do, and an element's style changes with that only where it
    /// matches rules of both. So of each two that did it is enough to look at the
    /// subjects of one. Those that are left out are the longest row of sheets - by
    /// their rules - that stand in the order that they had: of each two that do not,
    /// one is not in it. Blink's CompareActiveStyleSheets invalidates "every old rule
    /// set between the common prefix and the common suffix" where common entries may
    /// have been reordered (CommonEntriesMayHaveBeenReordered; chromium dbf0f52bb825
    /// core/css/active_style_sheets.cc), a sheet that is made anew for a moved
    /// style element among them; so do WebKit (Style::Scope::analyzeStyleSheetChange,
    /// style/StyleScope.cpp) with every style, and Gecko (StylesheetSet, servo/
    /// components/style/stylesheet_set.rs) with the sheet that left and came. A
    /// sheet there with a global rule still reaches every style (`localRules`).
    fn moved(self: *StyleEngine, new: []const ActiveSheet, is_old: []const u32, all: bool, changed: *std.ArrayList(*const Contents)) bool {
        const none = std.math.maxInt(u32);
        var before_it: ?u32 = null;
        const reordered = all or for (is_old) |which| {
            if (which == none) continue;
            if (before_it) |previous| if (which < previous) break true;
            before_it = which;
        } else false;
        if (!reordered) return true;
        // The row that ends with each: its weight, and the one before it.
        const Row = struct { weight: usize, previous: u32, stays: bool = false };
        const rows = self.allocator.alloc(Row, is_old.len) catch return false;
        defer self.allocator.free(rows);
        var heaviest: u32 = none;
        for (is_old, new, rows, 0..) |which, *after, *row, i| {
            row.* = .{ .weight = 0, .previous = none };
            if (which == none) continue;
            for (is_old[0..i], rows[0..i], 0..) |earlier, *behind, at| {
                if (earlier == none or earlier > which or behind.weight <= row.weight) continue;
                row.weight = behind.weight;
                row.previous = @intCast(at);
            }
            row.weight += 1 + after.contents.rules.items.len;
            if (heaviest == none or row.weight > rows[heaviest].weight) heaviest = @intCast(i);
        }
        while (!all and heaviest != none) : (heaviest = rows[heaviest].previous) rows[heaviest].stays = true;
        for (is_old, new, rows) |which, *after, row| {
            if (which == none or row.stays) continue;
            // (Of one that was edited, what it has now: what it had and has no more is in `changed`, and may be freed here.)
            if (!localRules(after.contents)) return false;
            changed.append(self.allocator, after.contents) catch return false;
        }
        return true;
    }

    /// Whether the rules of `now` are those of `was`, in the same layers and about the same element where that goes by the sheet's place: the same sheet as it
    /// was, or another of the same text (`text_sheets`), which reads the same rules. (`was`'s are there still, where its sheet has not been written to since: so no others have their address.)
    fn meansSame(was: *const ActiveSheet, now: *const ActiveSheet) bool {
        if (sameSheet(was, now)) return true;
        return was.contents == now.contents and was.record.contents_version == was.contents_version and
            was.import_layer == now.import_layer and was.place == now.place and std.mem.eql(u16, was.layer_order, now.layer_order);
    }

    /// Whether an added or removed sheet's rules reach no style beyond what
    /// its selectors name: no global rule but @font-face and @keyframes.
    fn localRules(contents: *const Contents) bool {
        // A shadow tree's @keyframes reach only
        // the animation-names declared in that tree, in a tree inside it
        // and in its :host and ::slotted() rules - findKeyframes looks a
        // name up from the declaring tree outward through the hosts - which
        // is what invalidateShadowScope invalidates; a held keyframes rule
        // is keyed on the rules epoch this rebuild moves (GitHub #427,
        // [ruling walk2-4]). The document's own reach every tree's, and
        // there the elements that name one of them (`restyleChanged`).
        return contents.property_rules.items.len == 0 and !contents.other_global_rules;
    }

    fn sheetIndex(sheets: []const ActiveSheet, record: *SheetRecord) ?usize {
        for (sheets, 0..) |*s, i| if (s.record == record) return i;
        return null;
    }

    /// Whether the sheets that a shadow tree kept have the order and the layers
    /// that they had, so that only the rules that came or went moved a style.
    fn keptInPlace(old: []const ActiveSheet, new: []const ActiveSheet) bool {
        if (hasDuplicateSheet(old) or hasDuplicateSheet(new)) return false;
        var next: usize = 0;
        for (new) |*after| {
            const index = sheetIndex(old, after.record) orelse continue;
            if (index < next) return false;
            next = index + 1;
            if (after.import_layer != old[index].import_layer or after.place != old[index].place or !std.mem.eql(u16, after.layer_order, old[index].layer_order)) return false;
        }
        return true;
    }

    fn sameRow(a: []const ActiveSheet, b: []const ActiveSheet) bool {
        if (a.len != b.len) return false;
        for (a, b) |*x, *y| if (x.record != y.record) return false;
        return true;
    }

    fn hasDuplicateSheet(sheets: []const ActiveSheet) bool {
        for (sheets, 0..) |*a, i| for (sheets[i + 1 ..]) |*b| if (a.record == b.record) return true;
        return false;
    }

    fn sheetIn(sheets: []const ActiveSheet, record: *SheetRecord) ?*const ActiveSheet {
        for (sheets) |*s| if (s.record == record) return s;
        return null;
    }

    /// Whether two builds' sheet lists are the same sheets, contents and
    /// layer orders, in the same order.
    fn sameSheets(a: []const ActiveSheet, b: []const ActiveSheet) bool {
        if (a.len != b.len) return false;
        for (a, b) |*x, *y| if (!sameSheet(x, y)) return false;
        return true;
    }

    fn sameSheet(a: *const ActiveSheet, b: *const ActiveSheet) bool {
        return a.record == b.record and a.contents == b.contents and a.contents_version == b.contents_version and
            a.import_layer == b.import_layer and a.place == b.place and std.mem.eql(u16, a.layer_order, b.layer_order);
    }

    /// CSSOM 6.2's final CSS style sheets of the document and of each shadow tree
    /// in it, enabled and matching.
    fn buildActive(self: *StyleEngine, document: *runtime.Instance, active: *Active) Error!void {
        // Owners in tree order: `owners` keeps them so (`insertOwner`,
        // `orderOwners` after a move).
        self.orderOwners();
        var owners: std.ArrayList(SheetOwner) = .empty;
        defer owners.deinit(self.allocator);
        for (self.owners.items) |owner| if (owner.root.node_type == NodeBase.DOCUMENT_NODE and owner.connected() != null) try owners.append(self.allocator, owner);
        if (builtin.mode == .debug) checkTreeOrder(owners.items);
        try self.buildTree(document, document, &active.media, owners.items, &active.sheets, &active.watched);
        active.own_reported = sheetsReportHere(document, active.sheets.items, &active.watched);

        // A sheet in a shadow tree is that tree's, not the document's.
        dropping.all(&owners);
        try self.ownersOfShadowTrees(null, &owners);
        var at: usize = 0;
        while (at < owners.items.len) {
            const root = owners.items[at].root;
            const own = ownersIn(owners.items[at..], root);
            at += own.len;
            try self.addScope(document, active, root, own);
        }
        if (self.rare) |rare| for (rare.adopting.values()) |ref| {
            const root = ref.get() orelse continue;
            if (root.is_connected and !active.scopes.contains(root)) try self.addScope(document, active, root, &.{});
        };
    }

    /// The sheets' owners in shadow trees - in those of `among` alone, where that
    /// is not null - to `out`: a tree's stand together, in its tree order.
    fn ownersOfShadowTrees(self: *const StyleEngine, among: ?*const TreeRefs, out: *std.ArrayList(SheetOwner)) Error!void {
        // Most often one component came, or came where another went.
        var alone: ?*NodeBase = null;
        if (among) |trees| {
            var there: usize = 0;
            for (trees.values()) |ref| if (ref.get()) |root| if (root.is_connected) {
                there += 1;
                alone = root;
            };
            if (there == 0) return;
            if (there != 1) alone = null;
        }
        for (self.owners.items) |owner| {
            if (alone) |root| {
                if (owner.root != root) continue;
            } else if (owner.root.node_type == NodeBase.DOCUMENT_NODE or !isShadowRoot(owner.root)) {
                continue;
            } else if (among) |trees| {
                if (!trees.contains(owner.root)) continue;
            }
            if (owner.connected() != null) try out.append(self.allocator, owner);
        }
        if (alone != null) return;
        sorting.unstable(SheetOwner, out.items, {}, struct {
            fn lessThan(_: void, a: SheetOwner, b: SheetOwner) bool {
                return if (a.root == b.root) a.rank < b.rank else @intFromPtr(a.root) < @intFromPtr(b.root);
            }
        }.lessThan);
    }

    /// Those of the tree under `root`, of `ownersOfShadowTrees`' list.
    fn ownersIn(owners: []const SheetOwner, root: *NodeBase) []const SheetOwner {
        const range = std.sort.equalRange(SheetOwner, owners, root, struct {
            fn compare(wanted: *NodeBase, owner: SheetOwner) std.math.Order {
                return std.math.order(@intFromPtr(wanted), @intFromPtr(owner.root));
            }
        }.compare);
        return owners[range[0]..range[1]];
    }

    /// The sheets of the shadow tree under `root`, whose owners are `owners`, to
    /// `active`.
    fn addScope(self: *StyleEngine, document: *runtime.Instance, active: *Active, root: *NodeBase, owners: []const SheetOwner) Error!void {
        try active.scopes.reserve(self.allocator, 1);
        const scope = try self.buildScope(document, &active.media, root, owners) orelse return;
        invariant.assert(active.scopes.replace(root, scope) == null, @src());
    }

    /// The sheets of the shadow tree under `root`, whose owners are `owners`; null
    /// for a tree without any.
    fn buildScope(self: *StyleEngine, document: *runtime.Instance, media: *const MediaValues, root: *NodeBase, owners: []const SheetOwner) Error!?Scope {
        const instance = instanceOf(root) orelse return null;
        var scope: Scope = .{ .ref = slot_helpers.NodeRef.to(root) orelse return null, .depth = 0 };
        errdefer scope.deinit(self.allocator);
        try self.buildTree(document, instance, media, owners, &scope.sheets, &scope.watched);
        if (scope.watched.list.items.len == 0) return null;
        scope.depth = shadowDepth(root);
        scope.reported = sheetsReportHere(document, scope.sheets.items, &scope.watched);
        return scope;
    }

    /// One tree's final CSS style sheets (CSSOM 6.2): those of `owners`, its
    /// style and link elements in tree order, then "the contents of
    /// DocumentOrShadowRoot's adoptedStyleSheets' backing list, in array order" -
    /// each enabled one whose media matches. A shadow tree has no style sheet sets
    /// (HTML gives a sheet a title only in a document tree). `root` is the
    /// Document or the ShadowRoot. Each tree has its own layer order (Cascade 5
    /// 6.4.3: layers are per tree context).
    fn buildTree(self: *StyleEngine, document: *runtime.Instance, root: *runtime.Instance, media: *const MediaValues, owners: []const SheetOwner, sheets: *std.ArrayList(ActiveSheet), watched: *Watches) Error!void {
        if (builtin.mode == .debug) if (self.rare) |rare| {
            rare.trees_built += 1;
        };
        var layers = LayerTree.init(self.allocator);
        defer layers.deinit();
        var pending: std.ArrayList(Pending) = .empty;
        defer pending.deinit(self.allocator);
        for (owners) |owner| try self.takeSheet(document, owner.record, media, watched, &layers, &pending);
        if (hooks.adoptedSheetsOf(root)) |adopted| for (adopted.records.items) |record| {
            try self.takeSheet(document, record, media, watched, &layers, &pending);
        };
        // Blink's StyleEngine::CollectUserStyleSheets ... then the inspector
        // style sheet, an author sheet after the document's own
        // (StyleEngine::UpdateActiveStyleSheetsInImport's inspector sheet).
        if (root == document) if (self.rare) |rare| if (rare.inspector_sheet) |record| {
            try watched.add(self.allocator, record);
            try self.addSheet(document, record, null, media, &layers, &pending, 0);
        };
        try self.finishSheets(&layers, &pending, sheets);
    }

    /// `record`, one of a tree's own sheets.
    fn takeSheet(self: *StyleEngine, document: *runtime.Instance, record: *SheetRecord, media: *const MediaValues, watched: *Watches, layers: *LayerTree, pending: *std.ArrayList(Pending)) Error!void {
        try watched.add(self.allocator, record);
        if (record.disabled or !record.mediaMatches(media)) return;
        try self.addSheet(document, record, null, media, layers, pending, 0);
    }

    /// Order the layers of one tree's sheets, then make each sheet's map.
    fn finishSheets(self: *StyleEngine, layers: *LayerTree, pending: *std.ArrayList(Pending), out: *std.ArrayList(ActiveSheet)) Error!void {
        layers.order();
        for (pending.items, 0..) |p, index| {
            const map = try self.allocator.alloc(u16, p.contents.layers.items.len);
            errdefer self.allocator.free(map);
            for (p.layer_nodes, map) |node, *rank| rank.* = if (node) |its| layers.nodes.items[its].rank else 0;
            self.allocator.free(p.layer_nodes);
            try out.ensureUnusedCapacity(self.allocator, 1);
            p.record.ref();
            const same = if (p.record.same) |shared| shared.hold() else null;
            out.appendAssumeCapacity(.{
                .record = p.record,
                .same = same,
                .contents = p.contents,
                .contents_version = p.record.contents_version,
                .order_base = @as(u32, @intCast(index + 1)) << 20,
                .layer_order = map,
                .import_layer = if (p.import_layer_node) |n| layers.nodes.items[n].rank else null,
                .place = scopedPlaceOf(p.record, p.contents),
                .facts = p.contents.facts(),
                .use = .uncounted,
            });
            self.countUse(&out.items[out.items.len - 1]);
        }
        dropping.all(&pending);
    }

    /// `sheet` is among one more tree's active sheets.
    fn countUse(self: *StyleEngine, sheet: *ActiveSheet) void {
        const uses = sheet.uses();
        if (uses.engine) |engine| if (engine != @as(*const anyopaque, self)) return;
        uses.engine = self;
        uses.count += 1;
        sheet.use = if (uses.count == 1) .first else .again;
    }

    const Pending = struct {
        record: *SheetRecord,
        contents: *Contents,
        /// Null for one that is named only where a condition does not hold: no rule in it applies.
        layer_nodes: []?u32,
        import_layer_node: ?u32,
    };

    /// `record` and, before its own rules, its imports (Cascade 5 6.1:
    /// "as if their style sheets were substituted in place of the @import
    /// rule").
    fn addSheet(self: *StyleEngine, document: *runtime.Instance, record: *SheetRecord, parent_layer: ?u32, media: *const MediaValues, layers: *LayerTree, pending: *std.ArrayList(Pending), depth: usize) Error!void {
        if (depth > 16) return;
        var url_context = record.urlContext(document);
        const contents = try record.contentsOf(record.parseOptions(&url_context));
        try contents.fileFor(media, isQuirks(document));
        // The sheet's layer declarations, in order, under `parent_layer`, the ones of an @import where that stands. "Layers that are defined inside of a conditional group rule do not contribute to the
        // layer order unless the condition is true", and that of an @import counts "even if the import fails to load, but is subject to any import conditions" (Cascade 5 6.4.3 and 2).
        const layer_nodes = try self.allocator.alloc(?u32, contents.layers.items.len);
        @memset(layer_nodes, null);
        var layer_nodes_owned = true;
        defer if (layer_nodes_owned) self.allocator.free(layer_nodes);
        for (contents.layer_uses.items) |use| switch (use) {
            .layer => |layer| if (layer_nodes[layer.index] == null and contents.conditionHolds(layer.condition, media)) {
                _ = try layers.declareIn(parent_layer, contents.layers.items, layer_nodes, layer.index);
            },
            .import => |index| {
                const import_rule = &contents.imports.items[index];
                if (!import_rule.media.matches(media)) continue;
                const child_layer: ?u32 = if (import_rule.layer) |l| try layers.declareIn(parent_layer, contents.layers.items, layer_nodes, l) else parent_layer;
                // No sheet, yet or ever: its layer stands all the same.
                const child = import_rule.child orelse continue;
                try self.addSheet(document, child, child_layer, media, layers, pending, depth + 1);
            },
        };
        try pending.append(self.allocator, .{ .record = record, .contents = contents, .layer_nodes = layer_nodes, .import_layer_node = parent_layer });
        layer_nodes_owned = false;
    }
};

const LayeredRule = struct { rule: *style_rules.Rule, layer: u16 };

/// The rules of one kind that one tree's `sheets` have and whose conditions hold, into `out`: in the order of their layers, and of one layer as they come, so that of two for one name the last one wins (Cascade 5
/// 6.4: at-rules that define a name "use the layer order when resolving collisions").
fn rulesByLayer(allocator: Allocator, sheets: []const ActiveSheet, comptime kind: enum { font_rules, property_rules }, media: *const MediaValues, out: *std.ArrayList(LayeredRule)) Error!void {
    dropping.all(out);
    for (sheets) |*s| for (@field(s.contents, @tagName(kind)).items) |entry| {
        if (!s.contents.conditionHolds(entry.condition, media)) continue;
        const layer: u16 = if (entry.layer) |l| s.layer_order[l] else s.import_layer orelse css.cascade.unlayered;
        // (Most sheets have no layers, and each rule comes last.)
        var at = out.items.len;
        while (at != 0 and out.items[at - 1].layer > layer) at -= 1;
        try out.insert(allocator, at, .{ .rule = entry.rule, .layer = layer });
    };
}

/// Cascade 5 6.4.3's layer order as a tree: layers sorted by first
/// declaration, nested layers grouped within their parent, and a parent's
/// own (implicit sub-layer) rules after its nested layers.
const LayerTree = struct {
    allocator: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    /// Those that have a name, by that and what they stand in.
    named: sheet_mod.Layer.Map(u32) = .empty,

    const Node = struct {
        /// OWNED. Empty for a layer without a name: each is another one (Cascade 5 6.4.2.1).
        name: []const u8,
        parent: ?u32,
        children: std.ArrayList(u32) = .empty,
        /// How many of them have their rank (`order`).
        ranked: u32 = 0,
        rank: u16 = 0,
    };

    fn init(allocator: Allocator) LayerTree {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *LayerTree) void {
        for (self.nodes.items) |*n| {
            n.children.deinit(self.allocator);
            self.allocator.free(n.name);
        }
        self.nodes.deinit(self.allocator);
        self.named.deinit(self.allocator);
    }

    /// The node for the layer `name` in `parent`, declared now if it is new, as one without a name always is.
    fn declare(self: *LayerTree, parent: ?u32, name: []const u8) Error!u32 {
        if (name.len == 0) return self.add(parent, name);
        const known = try self.named.getOrPut(self.allocator, .{ .parent = .of(parent), .name = name });
        if (!known.found_existing) {
            errdefer _ = self.named.remove(known.key_ptr.*);
            known.value_ptr.* = try self.add(parent, name);
            known.key_ptr.name = self.nodes.items[known.value_ptr.*].name;
        }
        return known.value_ptr.*;
    }

    fn add(self: *LayerTree, parent: ?u32, name: []const u8) Error!u32 {
        if (parent) |p| try self.nodes.items[p].children.ensureUnusedCapacity(self.allocator, 1);
        const own = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(own);
        const index: u32 = @intCast(self.nodes.items.len);
        try self.nodes.append(self.allocator, .{ .name = own, .parent = parent });
        if (parent) |p| self.nodes.items[p].children.appendAssumeCapacity(index);
        return index;
    }

    /// The node of the layer `at` of a sheet whose own layers stand in `parent`, and those of the layers that it stands in: `found` has the ones of that sheet.
    fn declareIn(self: *LayerTree, parent: ?u32, layers: []const sheet_mod.Layer, found: []?u32, at: u32) Error!u32 {
        var first = at;
        var path: std.ArrayList(u32) = .empty;
        defer path.deinit(self.allocator);
        while (found[first] == null) {
            try path.append(self.allocator, first);
            first = layers[first].parent.index() orelse break;
        }
        while (path.pop()) |index| {
            const layer = &layers[index];
            found[index] = try self.declare(if (layer.parent.index()) |p| found[p].? else parent, layer.name);
        }
        return found[at].?;
    }

    /// Rank every layer: post-order, children before their parent. (A page says how deep they are.)
    fn order(self: *LayerTree) void {
        var rank: u16 = 0;
        for (self.nodes.items, 0..) |*root, i| if (root.parent == null) {
            var at: u32 = @intCast(i);
            while (true) {
                const node = &self.nodes.items[at];
                if (node.ranked < node.children.items.len) {
                    at = node.children.items[node.ranked];
                    node.ranked += 1;
                    continue;
                }
                node.ranked = 0;
                node.rank = rank;
                rank +|= 1;
                at = node.parent orelse break;
            }
        };
    }
};

pub fn isQuirks(document: *runtime.Instance) bool {
    return document_internals.getMode(document) == .quirks;
}

/// Whether `a` precedes `b` in shadow-including tree order (DOM 4.2: a
/// shadow root comes right after its host, before the host's children), the
/// order StyleEngine keeps its owners in. Nodes of two unconnected trees have
/// no order: false both ways. Two siblings are told apart by walking out from
/// `a` in both directions at once, so a comparison costs the distance
/// between them, not the length of their sibling list. `steps` (debug
/// builds) counts the comparison and each sibling link walked.
fn precedes(a: *NodeBase, b: *NodeBase, steps: ?*usize) bool {
    if (steps) |count| count.* += 1;
    if (a == b) return false;
    // Up from the deeper one to the level of the other, then up from both to
    // the children of their common node (a list of 256 ancestors each stood
    // here, and two nodes deeper than that had no order: GitHub #796).
    var depth_a = shadowIncludingDepth(a);
    var depth_b = shadowIncludingDepth(b);
    var sa = a;
    var sb = b;
    while (depth_a > depth_b) : (depth_a -= 1) sa = shadowIncludingParent(sa).?;
    while (depth_b > depth_a) : (depth_b -= 1) sb = shadowIncludingParent(sb).?;
    if (sa == sb) return sa == a; // a is an ancestor of b, or b of a
    while (true) {
        const pa = shadowIncludingParent(sa) orelse return false;
        const pb = shadowIncludingParent(sb) orelse return false;
        if (pa == pb) break;
        sa = pa;
        sb = pb;
    }
    // Below their common node, one may be its shadow root: first.
    if (sa.parent_node == null) return true;
    if (sb.parent_node == null) return false;
    var forward = sa.next_sibling;
    var backward = sa.previousSibling();
    while (forward != null or backward != null) {
        if (forward) |f| {
            if (steps) |count| count.* += 1;
            if (f == sb) return true;
            forward = f.next_sibling;
        }
        if (backward) |p| {
            if (steps) |count| count.* += 1;
            if (p == sb) return false;
            backward = p.previousSibling();
        }
    }
    return false;
}

/// Debug builds: `owners` (one tree's, connected) are in tree order - the
/// order `insertOwner` keeps and the cascade reads - and each in the tree its
/// entry says. A miss is a bookkeeping bug: a registered owner moved without
/// its removing and insertion steps.
fn checkTreeOrder(owners: []const SheetOwner) void {
    for (owners) |owner| if (treeRoot(owner.connected().?) != owner.root) @panic("dom.style: a sheet owner is in another tree than its entry says");
    if (owners.len < 2) return;
    for (owners[0 .. owners.len - 1], owners[1..]) |a, b| {
        if (!precedes(a.connected().?, b.connected().?, null)) @panic("dom.style: a document's sheet owners are out of tree order");
    }
}

/// The root of the tree `node` is in, a shadow tree's its shadow root.
fn treeRoot(node: *NodeBase) *NodeBase {
    var root = node;
    while (root.parent_node) |parent| root = parent;
    return root;
}

/// `node`'s parent, a shadow root's its host.
fn shadowIncludingParent(node: *NodeBase) ?*NodeBase {
    return node.parent_node orelse shadowHostOf(node);
}

/// How many shadow-including ancestors `node` has.
fn shadowIncludingDepth(node: *NodeBase) usize {
    var depth: usize = 0;
    var current = shadowIncludingParent(node);
    while (current) |c| : (current = shadowIncludingParent(c)) depth += 1;
    return depth;
}

/// The host of `node` when it is a shadow root, else null.
fn shadowHostOf(node: *NodeBase) ?*NodeBase {
    if (!isShadowRoot(node)) return null;
    const host = interfaces.ShadowRoot.get_host(instanceOf(node) orelse return null) catch return null;
    return instance_bridge.getNodeBase(host);
}

// ============================================================================
// Computed style
// ============================================================================

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return node.registeredInstance();
}

fn isShadowRoot(node: *NodeBase) bool {
    if (node.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return false;
    const instance = instanceOf(node) orelse return false;
    return instance.vtable == &interfaces.ShadowRoot.vtable;
}

const FlatParent = union(enum) {
    /// The root element: no parent element.
    root,
    element: *NodeBase,
    /// Not in the flat tree (a shadow host's unassigned child, or a slot's own
    /// while it shows others), or not in a document.
    none,
};

/// CSS Scoping 2.1 "the flat tree": a slotted element's parent is its
/// slot, a shadow root's child's is the host, every other element's its
/// parent element - which of its own children a slot shows only while no node
/// is assigned to it (4.2 "flattening slottables"). Blink's
/// FlatTreeTraversal::TraverseParent and Gecko's
/// nsIContent::GetFlattenedTreeParentNodeInternal ask the slot too; WebKit's
/// Node::parentElementInComposedTree answers with it, whatever it shows.
fn flatParent(node: *NodeBase, slotted: *bool) FlatParent {
    slotted.* = false;
    const parent = node.parent_node orelse return .none;
    // Only a shadow host's child is assigned a slot (DOM 4.2.2.3 "find a
    // slot": its parent's shadow root's): the slottable state, rare data
    // behind the element's registry, is read only there (GitHub #655).
    if (parent.is_shadow_host) if (slot_helpers.slottable(node)) |s| if (s.state.assignedSlot()) |slot| {
        slotted.* = true;
        return .{ .element = slot };
    };
    switch (parent.node_type) {
        NodeBase.DOCUMENT_NODE => return .root,
        NodeBase.ELEMENT_NODE => {
            // A host's light child is in the flat tree only through a slot.
            if (parent.is_shadow_host) return .none;
            if (hidesItsChildren(parent)) return .none;
            return .{ .element = parent };
        },
        NodeBase.DOCUMENT_FRAGMENT_NODE => {
            if (!isShadowRoot(parent)) return .none;
            const host = interfaces.ShadowRoot.get_host(instanceOf(parent) orelse return .none) catch return .none;
            return .{ .element = instance_bridge.getNodeBase(host) orelse return .none };
        },
        else => return .none,
    }
}

/// Whether `element` shows something else in place of its own children: a slot the nodes that are assigned to it, and a video, an
/// audio, a progress or a meter itself, as if it were the host of a shadow tree that has no slot (what is in one is for a browser
/// that does not know it: HTML 4.8.8, 4.8.9, 4.10.13, 4.10.14; GitHub #1411). Blink has such a tree in each of the four, and Gecko
/// in the first two.
inline fn hidesItsChildren(element: *NodeBase) bool {
    const vtable = (instanceOf(element) orelse return false).vtable;
    if (vtable == &interfaces.HTMLSlotElement.vtable) return (slot_helpers.slotState(element) orelse return false).hasAssignedNodes();
    return vtable == &interfaces.HTMLVideoElement.vtable or vtable == &interfaces.HTMLAudioElement.vtable or
        vtable == &interfaces.HTMLProgressElement.vtable or vtable == &interfaces.HTMLMeterElement.vtable;
}

/// Whether `element` is an object that shows its resource, and so not what is in it (HTML 4.8.7), which has a style all the same.
inline fn showsResource(element: *runtime.Instance) bool {
    return element.vtable == &interfaces.HTMLObjectElement.vtable and !@import("../embedded_rendering.zig").representsNestedContent(element);
}

/// Whether `node`, an element of a document, is in its flat tree.
fn isInFlatTree(node: *NodeBase) bool {
    var current = node;
    while (true) {
        var slotted = false;
        switch (flatParent(current, &slotted)) {
            .root => return true,
            .none => return false,
            .element => |parent| current = parent,
        }
    }
}

/// The number of shadow roots on `root`'s shadow-including ancestor chain,
/// itself included: 0 for the document.
fn shadowDepth(root: *NodeBase) u16 {
    var depth: u16 = 0;
    var current: *NodeBase = root;
    while (isShadowRoot(current)) {
        depth +|= 1;
        const host = interfaces.ShadowRoot.get_host(instanceOf(current) orelse break) catch break;
        var next = instance_bridge.getNodeBase(host) orelse break;
        while (next.parent_node) |p| next = p;
        current = next;
    }
    return depth;
}

/// The place of an element's own shadow tree among the contexts that declare
/// for the element (CSS Cascade 5 6.1), whose `:host` rules stand in it: inside
/// every other one. Its depth is no more than the trees' of the slots that the
/// element is assigned to, and those come before it in shadow-including tree
/// order: a host's shadow tree precedes the host's children (DOM 4.8;
/// GitHub #924). Blink matches the host's own rules first for normal
/// declarations (StyleResolver::MatchAuthorRules, MatchHostRules).
const innermost: u16 = std.math.maxInt(u16);

/// HTML 4.2.5.1, "to obtain a page's supported color-schemes": the first
/// meta element in tree order that is in a document tree, has a name that
/// is an ASCII case-insensitive match for "color-scheme" and a content
/// attribute that parses as a color-scheme value names them (`Support.none`
/// for `normal`); none, null (`Support.none`). The walk follows the
/// document's children only, so a shadow tree's meta elements and a
/// template's contents are not candidates (not in a document tree); and only
/// an HTML meta element (an SVG-namespace "meta" is not one: Chrome 151,
/// Firefox 144 and Safari 27.0.1 ignore it).
fn pageColorSchemes(allocator: Allocator, document: *runtime.Instance) Error!css.color_scheme.Support {
    const root = instance_bridge.getNodeBase(document) orelse return .none;
    var next: ?*NodeBase = root.firstChild();
    while (next) |node| {
        if (node.node_type == NodeBase.ELEMENT_NODE) if (instanceOf(node)) |element| if (colorSchemeMetaContent(element)) |content| {
            if (try css.properties.parseColorSchemeSupport(allocator, content)) |support| return support;
        };
        // Preorder: the first child, else the next sibling of the nearest
        // inclusive ancestor that has one.
        if (node.firstChild()) |child| {
            next = child;
            continue;
        }
        var current = node;
        next = while (true) {
            if (current.next_sibling) |sibling| break sibling;
            const parent = current.parent_node orelse break null;
            if (parent == root) break null;
            current = parent;
        };
    }
    return .none;
}

/// Step 1's candidate test for one element: its content attribute's value,
/// when it is an HTML meta element named color-scheme with one.
fn colorSchemeMetaContent(element: *runtime.Instance) ?[]const u8 {
    const data = element_data.of(element) orelse return null;
    const ns = data.namespaceSlice() orelse return null;
    if (!std.mem.eql(u8, ns, html_namespace)) return null;
    if (!std.mem.eql(u8, data.localName(), "meta")) return null;
    const name = data.findAttribute(null, "name") orelse return null;
    if (!std.ascii.eqlIgnoreCase(name.value, "color-scheme")) return null;
    const content = data.findAttribute(null, "content") orelse return null;
    return content.value;
}

const SingletonState = struct {
    key: [5]u64,
    focused: ?*runtime.Instance,
};

/// The document's singleton states, by generation (`designationKey`), together
/// with the designated focused element (if live) so `Resolution.isFocused`
/// checks focus in O(1) for non-focused elements.
fn singletonState(engine: *const StyleEngine, document: *runtime.Instance) SingletonState {
    return singletonStateWith(engine, document, null);
}

/// ... `focus_visible_revision`: where that is kept, when it is known
/// (read_environment.ReadEnvironment).
fn singletonStateWith(engine: *const StyleEngine, document: *runtime.Instance, focus_visible_revision: ?*const u64) SingletonState {
    var key: [5]u64 = @splat(0);
    var focused: ?*runtime.Instance = null;
    if (focused_area.get(document)) |d| if (d.isLive()) {
        // Selectors 4 9.4: whether the focus is to be seen is the user agent's to say - by the last
        // input, what a focus() call's focusVisible decided, and whether the element takes text
        // input (designMode included) - and whether the focus is in this document at all is its
        // frame's (HTML 4.16.3). Neither moves the tree or the element: their revision
        // (dom.focus_matching.focusVisibleRevision) has a part in its place, so that a style which
        // asked for the focus is stale by it, and no other (GitHub #1108). The browsers have a bit
        // on the element (Blink's Element::FocusVisibleStateChanged, Gecko's
        // ElementState::FOCUSRING), and restyle what its pseudo-class reaches. (By the factor two
        // revisions are farther apart than two generations of a Browser come to be.)
        const revision = if (focus_visible_revision) |kept| kept.* else @import("../focus_matching.zig").focusVisibleRevision(document);
        key[focus_place] = d.generation +% engine.waysOf(focus_place) +% revision *% 0xc2b2ae3d27d4eb4f;
        focused = d.element;
    };
    for (std.enums.values(pointer_states.State)) |state| key[singletonOf(state)] = engine.keyOf(singletonOf(state), pointer_states.get(document, state));
    key[target_place] = engine.keyOf(target_place, target_element.get(document));
    return .{ .key = key, .focused = focused };
}

/// Whether `element` matches `:focus`, `focused` what its document designates under `key` (`SingletonState`): that element
/// may, and a shadow host that has it in its shadow tree, or in one inside that. Only they are asked: the answer needs the
/// focus chain of the whole tab, 3,000 instructions, and a page of custom elements has a host for one element in six.
fn hasFocus(engine: *const StyleEngine, focused: ?*runtime.Instance, key: *const Key, element: *runtime.Instance, node: *const NodeBase) callconv(hot) bool {
    return if (focused) |area| holdsFocus(engine, area, key, element, node) else false;
}

noinline fn holdsFocus(engine: *const StyleEngine, area: *runtime.Instance, key: *const Key, element: *runtime.Instance, node: *const NodeBase) bool {
    if (element == area) return areaHasFocus(engine, area, key);
    if (!node.is_shadow_host) return false;
    if (holdsInItsTrees(node, area)) return matchesFocus(element);
    if (builtin.mode == .debug and @import("../node_steps.zig").auditingNow()) invariant.assert(!matchesFocus(element), @src());
    return false;
}

const matchesFocus = @import("../focus_matching.zig").matchesFocus;

/// Whether `area`, which the document of `engine` designates under `key`, matches `:focus`: it does while the focus is in
/// the document's frame, and the tab has it. Every read asks for its stamp. Kept with the key: when the focus comes to the
/// frame, goes from there or leaves the tab, the revision in the key moves (dom.focus_matching.focusVisibleRevision). An
/// `object` is asked each time: it is a frame while it shows a document, which nobody counts.
fn areaHasFocus(engine: *const StyleEngine, area: *runtime.Instance, key: *const Key) bool {
    const rare = engine.rare orelse return matchesFocus(area);
    const kept = &rare.area_focus;
    if (kept.area != area or kept.key != key.singletons[0] or area.vtable == &interfaces.HTMLObjectElement.vtable) {
        kept.* = .{ .area = area, .key = key.singletons[0], .has = matchesFocus(area) };
    } else if (builtin.mode == .debug and @import("../node_steps.zig").auditingNow()) invariant.assert(kept.has == matchesFocus(area), @src());
    return kept.has;
}

/// Whether `element` is in `host`'s shadow tree, or in one inside it.
fn holdsInItsTrees(host: *const NodeBase, element: *runtime.Instance) bool {
    var at = instance_bridge.getNodeBase(element) orelse return false;
    while (@import("../tree_helpers.zig").hostOfShadowRoot(treeRoot(at))) |of| : (at = of) if (of == host) return true;
    return false;
}

/// The places of the focused area and of the target among a document's singletons.
pub const focus_place = 0;
pub const target_place = 4;

/// The place of `state` among a document's singletons.
pub fn singletonOf(state: pointer_states.State) usize {
    return switch (state) {
        .hovered => 1,
        .pointed => 2,
        .activated => 3,
    };
}

/// What a key has for `element`, which something designates: 0 for none. Its
/// generation, which no other instance of the Browser has or had. (With the
/// address in it by exclusive or, two elements of a page could have the same,
/// and a state that went from one to the other passed for one that had not
/// moved.)
fn designationKey(element: ?*runtime.Instance) u64 {
    return runtime.SlabAllocator.generationOf(element orelse return 0);
}

/// What resolving one lineage shares.
/// GitHub #667 ([ruling sel667-9] R3-1): the lists one style read's
/// resolutions use - the matched declarations, the candidate copies, the
/// scoping spans and activations (Resolution), and the read's flat-tree
/// lineage (`resolvedStyleWith`). Their items borrow (rule blocks, nodes,
/// spans), so emptying them releases nothing. A tree reader keeps them from
/// one read to the next (TreeStyleReader.takeLists): Blink's
/// ElementRuleCollector and WebKit's keep the matched rules in
/// inline-capacity vectors (HeapVector<MatchedRule, 32>,
/// Vector<MatchedRule, 64>), Stylo in a SmallVec<[_; 16]> - none puts
/// per-element matching on the heap. Kept capacity grows with the largest
/// element the walk read and has no cap; a stack buffer would take
/// ReleaseSafe's fill at every read.
const ResolutionLists = struct {
    /// What the lists' capacity came from; null while they have none.
    allocator: ?Allocator = null,
    matched: std.ArrayList(Matched) = .empty,
    candidates: std.ArrayList(u32) = .empty,
    scope_spans: std.ArrayList(?ScopeSpan) = .empty,
    activations: std.ArrayList(Activation) = .empty,
    lineage: std.ArrayList(LineageEntry) = .empty,

    /// Each list emptied with its capacity kept. The lengths set directly:
    /// clearRetainingCapacity writes undefined over the dropped items,
    /// which ReleaseSafe fills with 0xAA - a pass over every matched
    /// declaration of every read ([ruling sel667-9] R3-1, measured).
    fn clear(self: *ResolutionLists) void {
        self.matched.items.len = 0;
        self.candidates.items.len = 0;
        self.scope_spans.items.len = 0;
        self.activations.items.len = 0;
        self.lineage.items.len = 0;
    }

    fn deinit(self: *ResolutionLists) void {
        const allocator = self.allocator orelse return;
        self.matched.deinit(allocator);
        self.candidates.deinit(allocator);
        self.scope_spans.deinit(allocator);
        self.activations.deinit(allocator);
        self.lineage.deinit(allocator);
        self.* = .{};
    }
};

/// An element's place among its document's paths (match_sharing.Memo).
const Sharing = struct {
    memo: *match_sharing.Memo,
    /// Allocates the memo's lists: the engine's.
    allocator: Allocator,
    /// What the paths are made by.
    mentions: *match_sharing.Mentions,
    path: match_sharing.Path,
    /// The root of the element's tree: the document, or a shadow root.
    root: *NodeBase,
    mode: match_sharing.Mode,
};

const Resolution = struct {
    /// The update walk's ancestor filter (ancestor_filter.Walk) for
    /// `ancestor_node`, the element being resolved: a candidate it rules out
    /// is not matched. Asked for only when a candidate has ancestor hashes
    /// (`Above`), so a resolution that matches none costs the walk nothing
    /// ([ruling load119-42]). Null where all candidates are matched.
    ancestor_walk: ?*ancestor_filter.Walk = null,
    ancestor_node: ?*NodeBase = null,
    /// A read of one element by itself, of the document at this tree version:
    /// it may have the engine's filter (`StyleEngine.readWalk`).
    alone_at: ?u64 = null,
    /// The document's tree version, whoever reads.
    dom_version: u64 = 0,
    /// A read of a pseudo-element: what it began with.
    prepared: ?*const Prepared = null,
    /// How many candidates with ancestor hashes such a read matched before it
    /// asked for that filter (`Above.least`).
    unfiltered: u8 = 0,
    /// Debug: the names above the element that a full match is made of, to hold a taken one against (`checkReplayed`).
    names_above: if (builtin.mode == .debug) ?*const ancestor_filter.NamesAbove else void = if (builtin.mode == .debug) null else {},
    allocator: Allocator,
    document: *runtime.Instance,
    engine: *StyleEngine,
    active: *Active,
    key: Key,
    /// The document's currently designated focused element (if any), for O(1)
    /// focus checks on ordinary elements (`isFocused`).
    focused_element: ?*runtime.Instance = null,
    root_font_size: f64 = 16,
    /// Null where it is `normal`, which the font says (`rootLine`).
    root_line_height: ?f64 = null,
    root_vertical: bool = false,
    root_upright: bool = false,
    /// The page color scheme (CSS Color Adjustment 1 2.1) and the user's
    /// preferred one, found once per style read.
    page_color_scheme: css.color_scheme.Scheme = .light,
    preferred_color_scheme: css.color_scheme.Scheme = .light,
    /// The document's registered custom properties (StyleEngine.
    /// registeredSnapshot), found once per style read; null when none.
    registered: ?*css.registered_properties.Snapshot = null,
    matched: std.ArrayList(Matched) = .empty,
    /// collectMatched matched a block of the element's own (its style
    /// attribute's, a presentational hint ElementStyle keeps).
    own_blocks: bool = false,
    /// The last cascade took a non-inherited value from its parent
    /// (css.cascade.Dependencies.parent_non_inherited, or a cache hit's
    /// entry's): the parent's Cached.child_explicit_inheritance.
    parent_non_inherited: bool = false,
    /// The ::before, ::after and ::marker rules collectMatched found able to
    /// match the element it matched for (pseudo null): Cached.generated.
    generated: element_style.Generated = .{},
    /// The index in `matched` of the element's SMIL override block (the
    /// specified values its SVG animations set), and whether it has SMIL
    /// animations whose values are computed on it (resolveSmil). Set by
    /// collectMatched for every element.
    smil_entry: ?usize = null,
    smil_computed: bool = false,
    /// The source the SMIL override blocks take (element-attached, after the
    /// style attribute: collectMatched).
    smil_source: css.cascade.Source = .{ .origin = .author },
    candidates: std.ArrayList(u32) = .empty,
    /// collectMatched matches the rules inside @starting-style too: the
    /// starting style's cascade (CSS Transitions 2 3.3), and any cascade of
    /// an element DevTools keeps in its starting style
    /// (`forcedStartingStyle`).
    starting: bool = false,
    /// A rule inside @starting-style matched since `starting` was set.
    starting_matched: bool = false,
    /// CSS Pseudo 4 §3.5: the highlight pseudo-element being resolved
    /// inherits from `highlight_parent` (css.cascade.Context.highlight), set
    /// by pseudoStyle around its resolveOne.
    highlight: bool = false,
    highlight_parent: ?*const ComputedStyle = null,
    /// Scoped style rules (Cascade 6 3.5), for the subject and sheet being
    /// matched (`beginScopes`): each @scope rule's scopes the subject is in,
    /// found when a rule of it is first a candidate - a span of
    /// `activations` - and the sheet's implicit scoping root.
    scope_spans: std.ArrayList(?ScopeSpan) = .empty,
    activations: std.ArrayList(Activation) = .empty,
    implicit_root: ?ScopeRoot = null,
    /// The document's top-layer state (dom.top_layer), read once per style
    /// read (`inTopLayer`): null in a document that never had one.
    top_layer: ?*top_layer_mod.State = null,
    top_layer_read: bool = false,
    /// The prepared animation registry of the document's realm (R3-5):
    /// `animationComponent` reads an element of that realm on it.
    registry: ?*animations.registry.Registry = null,
    /// The element collectMatched is matching rules for, as an @container
    /// condition asks (`containerQueries`); a pseudo-element's originating
    /// element with `pseudo` set.
    query_subject: ?QuerySubject = null,
    /// CDP's DOM.getQueryingDescendantsForContainer (`queriesContainer`):
    /// set only for that read - null on every resolution a page makes, one
    /// test per candidate rule.
    container_probe: ?*ContainerProbe = null,
    /// CDP's CSS.getMatchedStylesForNode (`inspectMatchedRules`): set only
    /// during that read-only inspection - null on every normal resolution.
    inspect_collector: ?*inspect_mod.Collector = null,
    /// GitHub #622: the document's :has() results while a style update or
    /// a TreeStyleReader scope is open on it (Rare.has_cache), for every
    /// StyleMatcher this read makes; null otherwise.
    has_cache: ?*selector_matching.HasCache = null,
    /// What the element's own match does with its reader's memo of the
    /// walk's matches (match_sharing; readStyle sets it for each element):
    /// null for every other resolution.
    sharing: ?Sharing = null,
    /// How the rules that its path has asked again answered (`Answers`); null
    /// where its rules did not come from there, and where nobody asks (`notes`).
    answers: ?Answers = null,
    /// What comes of the element's style is written down for the next one (`keepOutcome`): it had one before that says all of it.
    notes: bool = false,
    /// The last cascade's style is one that the cache of matched properties has
    /// for every element with these rules below this parent.
    from_cache: bool = false,
    /// The path of the element whose pseudo-element this is, in an update, and
    /// whether a rule for that asked for something else.
    pseudo_path: match_sharing.Path = match_sharing.unknown,
    beyond_path: bool = false,
    /// The path of the element whose pseudo-element is resolved, as far as its reader knows it: for the rules of that one alone
    /// (`pseudoSharingOf`), where `pseudo_path` is known for one whose whole style may be another's.
    element_path: match_sharing.Path = match_sharing.unknown,
    /// Nothing but its style attribute changed since the element's style was
    /// last resolved (readStyle sets it for each element): the rules that
    /// matched it match it still (`KeptMatch`).
    same_rules: bool = false,
    /// An @container condition was evaluated since this was last cleared
    /// (`containerHolds`): what the rule's match read is its element's own.
    container_read: bool = false,
    /// The style being resolved asked how large a container is (`sizeOf`), and
    /// one it asked for is not known yet.
    sized: bool = false,
    unsized: bool = false,
    /// It asked for the figures of a font (`fontFigure`).
    measured: bool = false,
    /// It is read for a layout, which says how large the containers are as it
    /// comes to them.
    in_layout: bool = false,
    /// Its element is gone by to count, for a layout (`TreeStyleReader.counts`).
    counts: ?*generated_text.GeneratedText = null,
    /// The read is an update's, of the element that it is at (`TreeStyleReader.at`).
    in_walk: bool = false,

    /// Whether a container that has no size has no box: the document's layout says
    /// how large the others are.
    fn knowsSizes(self: *const Resolution) bool {
        return if (self.engine.rare) |rare| rare.containers != null else false;
    }

    /// Whether `element` currently matches `:focus` (`hasFocus`).
    fn isFocused(self: *const Resolution, element: *runtime.Instance, node: *const NodeBase) bool {
        return hasFocus(self.engine, self.focused_element, &self.key, element, node);
    }

    /// Values 4 §6.1.1: copy available root metrics at the existing root
    /// pass. Descendants retain no style pointer and recascade nothing just to
    /// evaluate their root-relative lengths.
    inline fn takeRootMetrics(self: *Resolution, root: *const ComputedStyle) void {
        const own: RootMetrics = .of(root);
        self.root_font_size = own.font_size;
        self.root_line_height = own.line_height;
        self.root_vertical = own.vertical;
        self.root_upright = own.upright;
    }

    /// The element whose rules are being matched, for @container conditions
    /// (sheet.Contents.conditionHoldsFor).
    fn containerQueries(self: *Resolution) ?sheet_mod.ContainerQueries {
        if (self.query_subject == null) return null;
        return .{ .context = self, .holds = containerHolds };
    }

    /// Position 4 §3.1 "Top Layer Styling" applies to an element in its
    /// node document's top layer and to that element's ::backdrop. Whether
    /// `element` (pseudo null) or its ::backdrop is one; the cascade's
    /// adjustments also require the element's overlay to compute to auto
    /// ("rendered in the top layer", §3.3).
    fn inTopLayer(self: *Resolution, element: *runtime.Instance, pseudo: ?[]const u8) bool {
        if (pseudo) |p| if (!std.mem.eql(u8, p, "backdrop")) return false;
        if (!self.top_layer_read) {
            self.top_layer_read = true;
            self.top_layer = top_layer_mod.ofDocument(self.document, false) catch null;
        }
        const state = self.top_layer orelse return false;
        return state.inTopLayer(element);
    }

    fn deinit(self: *Resolution) void {
        self.matched.deinit(self.allocator);
        self.candidates.deinit(self.allocator);
        self.scope_spans.deinit(self.allocator);
        self.activations.deinit(self.allocator);
    }
};

const RuleData = sheet_mod.RuleData;
const ComplexRef = @FieldType(RuleData, "complex");
const Activation = selector_matching.StyleMatcher.Activation;
const ScopeRoot = selector_matching.StyleMatcher.ScopeRoot;
const ScopeSpan = struct { start: u32, len: u32 };

/// Before matching `contents`' rules against one subject: forget the scopes
/// found for the previous one, and find the sheet's implicit scoping root
/// (Cascade 6 3.5.4) - "the parent element of the owner node of the
/// stylesheet"; with none, the shadow host of a shadow tree, else the root of
/// the node tree. An imported sheet's owner node is its root sheet's (Blink
/// StyleScope's implicit root reads the owner of the sheet chain's root).
/// A sheet with no owner node (a constructed sheet) takes the tree it applies
/// to: the one `tree_node` is in.
fn beginScopes(res: *Resolution, contents: *const Contents, active_sheet: ?*const ActiveSheet, tree_node: *NodeBase) Error!void {
    // The lengths set directly (no ReleaseSafe fill; R3-1).
    res.activations.items.len = 0;
    res.scope_spans.items.len = 0;
    try res.scope_spans.appendNTimes(res.allocator, null, contents.scopes.items.len);
    res.implicit_root = null;
    const sheet = active_sheet orelse return;
    if (ownerOf(sheet.record)) |owner| {
        const owner_node = instance_bridge.getNodeBase(owner) orelse return;
        const parent = owner_node.parent_node orelse return;
        res.implicit_root = treeScopeRoot(parent);
        return;
    }
    var root = tree_node;
    while (root.parent_node) |p| root = p;
    res.implicit_root = treeScopeRoot(root);
}

/// The owner node of `record`, or of the sheet that its @imports begin at.
fn ownerOf(record: *SheetRecord) ?*runtime.Instance {
    var first = record;
    while (first.parentSheet()) |parent| first = parent;
    return first.owner_node;
}

/// `ActiveSheet.place` of `contents`, those of `record`.
fn scopedPlaceOf(record: *SheetRecord, contents: *const Contents) u64 {
    if (!contents.isScopedByPlace()) return 0;
    const owner_node = instance_bridge.getNodeBase(ownerOf(record) orelse return 0) orelse return 0;
    const parent = owner_node.parent_node orelse return 0;
    return if (instanceOf(parent)) |instance| runtime.SlabAllocator.generationOf(instance) else @intFromPtr(parent);
}

/// `node` as a scoping root: an element; for a shadow root, its host,
/// featureless; for a document, the document, featureless.
fn treeScopeRoot(node: *NodeBase) ?ScopeRoot {
    if (node.node_type == NodeBase.ELEMENT_NODE) return .{ .node = node };
    if (isShadowRoot(node)) {
        const host = interfaces.ShadowRoot.get_host(instanceOf(node) orelse return null) catch return null;
        return .{ .node = instance_bridge.getNodeBase(host) orelse return null, .featureless = true };
    }
    if (node.node_type == NodeBase.DOCUMENT_NODE) return .{ .node = node, .featureless = true };
    return null;
}

/// The scopes of `contents`' @scope rule `index` that `subject` is in,
/// nearest root first: a span of `res.activations`, found once per subject
/// and sheet (`beginScopes`). An inner @scope's roots are found relative to
/// the enclosing rule's (3.5.5).
fn scopeActivations(res: *Resolution, matcher: *selector_matching.StyleMatcher, subject: ScopeRoot, contents: *const Contents, index: u32) Error!ScopeSpan {
    if (res.scope_spans.items[index]) |span| return span;
    const scope = contents.scopes.items[index];
    var outer_buffer: [8 * @sizeOf(Activation)]u8 align(@alignOf(Activation)) = undefined;
    var outer_memory: std.heap.BufferFirstAllocator = .init(&outer_buffer, res.allocator);
    const outer_allocator = outer_memory.allocator();
    var outer: std.ArrayList(Activation) = .empty;
    defer outer.deinit(outer_allocator);
    if (scope.parent) |parent| {
        const span = try scopeActivations(res, matcher, subject, contents, parent);
        // Copied: finding this rule's scopes appends to the same list.
        try outer.appendSlice(outer_allocator, res.activations.items[span.start..][0..span.len]);
    }
    const start: u32 = @intCast(res.activations.items.len);
    try matcher.scopeActivations(subject, scope.start, scope.end, res.implicit_root, if (scope.parent != null) outer.items else null, &res.activations, res.allocator);
    const span: ScopeSpan = .{ .start = start, .len = @intCast(res.activations.items.len - start) };
    res.scope_spans.items[index] = span;
    return span;
}

/// A scoped style rule (Cascade 6 3.5.3) of `contents`, in @scope rule
/// `index`: whether `match` matches with the root of some scope the
/// subject is in as :scope, and the subject's proximity to the nearest
/// such root (3.1 "Scope Proximity"). Null: it does not match.
/// `noinline`: out of the rule loops, which every element runs, so that
/// a sheet without @scope compiles them as before (lane quick2's cost
/// window; StyleMatcher.matches).
noinline fn scopedProximity(res: *Resolution, matcher: *selector_matching.StyleMatcher, subject: ScopeRoot, contents: *const Contents, index: u32, context: anytype, comptime match: fn (@TypeOf(context), *selector_matching.StyleMatcher) bool) Error!?u16 {
    const span = try scopeActivations(res, matcher, subject, contents, index);
    for (res.activations.items[span.start..][0..span.len]) |activation| {
        const saved = matcher.enterScope(activation.root);
        defer matcher.leaveScope(saved);
        if (match(context, matcher)) return activation.proximity;
    }
    return null;
}

/// Whether `rule`, one in an @scope of `contents`, may be `subject`'s, by what it asks of the element itself: its subject compound, where the root of the scope
/// is above, or the <scope-start>, where the element has to be the root. Most rules that a sheet's buckets give for an element are none of its own, and to find
/// the scopes that it is in asks every element above it (GitHub #2266).
noinline fn mayBeInScope(res: *const Resolution, matcher: *selector_matching.StyleMatcher, subject: ScopeRoot, contents: *const Contents, rule: *const RuleData, pseudo: ?[]const u8) bool {
    const index = rule.scope.?;
    switch (rule.scope_root) {
        .unknown => return true,
        .above => return matcher.matchesSubject(subject.node, rule.complex, pseudo),
        .subject => {
            // They were looked for: nothing is saved.
            if (res.scope_spans.items[index] != null) return true;
            const scope = &contents.scopes.items[index];
            const start = scope.start orelse return if (res.implicit_root) |root| root.node == subject.node else false;
            // A <scope-start> in another scope may name that one's root.
            return scope.parent != null or matcher.isScopeStart(subject.node, start);
        },
    }
}

/// Debug: a scoped rule that the names above `element` rule out is in no scope with it.
fn checkScopedRejection(res: *Resolution, matcher: *const selector_matching.StyleMatcher, subject: ScopeRoot, contents: *const Contents, rule: *const RuleData, element: *runtime.Instance, pseudo: ?[]const u8) Error!void {
    const aside: @import("../work_counts.zig").Aside = .begin();
    defer aside.end();
    var check = matcher.*;
    check.matcher.state_reads = null;
    const Args = struct { element: *runtime.Instance, complex: ComplexRef, pseudo: ?[]const u8 };
    const found = try scopedProximity(res, &check, subject, contents, rule.scope.?, Args{ .element = element, .complex = rule.complex, .pseudo = pseudo }, struct {
        fn run(args: Args, m: *selector_matching.StyleMatcher) bool {
            return m.matches(args.element, args.complex, args.pseudo);
        }
    }.run);
    if (found != null) @panic("the ancestor filter rejected a rule of a scope that matches");
    // What was found reported nothing that it read: the next rule of the scope looks for it again.
    @memset(res.scope_spans.items, null);
}

/// The computed style of `element` - or of its pseudo-element `pseudo`
/// (lowercase, without colons) - resolved now if its cached one is not
/// valid, HELD for the caller (held_style.zig): it stays valid, unchanged,
/// until the caller releases it, whatever style reads happen meanwhile -
/// `defer held.release()` at once, and never past the native call that took
/// it. Null for an element that has no style: not connected, not in the
/// flat tree, or before a Document installed its engine.
pub fn computedStyle(element: *runtime.Instance, pseudo: ?[]const u8) Error!?HeldStyle {
    const style = (try resolvedStyle(element, pseudo)) orelse return null;
    return held_style.hold(element.ctx, style);
}

/// `computedStyle` for script's own read of one element - a computed
/// declaration's (CSSOM 7.2) or a computed style map's (CSS Typed OM 1) -
/// and null as well for an element `hasComputedStyle` answers false for.
/// The one read that asks `provenRead` first: script reads a few elements
/// again and again, where native code reads many elements once each, and
/// asking cost those walks 1 to 3 percent for nothing.
///
/// A length in it may be made of the figures of a font that is at hand and was not asked for: it is made again then, of that font. (Once where rules brought the
/// face, and once where the style that knows it asks for its font.)
pub fn scriptStyle(element: *runtime.Instance, pseudo: ?[]const u8) Error!?HeldStyle {
    var asked: ?*StyleEngine = null;
    if (pseudo == null) if (try provenStyle(element, &asked)) |style| return held_style.hold(element.ctx, style);
    if (!try hasComputedStyle(element)) return null;
    var style = (try resolvedStyle(element, pseudo)) orelse return null;
    // (Most documents have no such length, and the engine that was asked for a proof says so at once: a page that writes between its reads comes here each time.)
    if (asked) |engine| if (engine.rare) |rare| if (rare.font_figures == null) return held_style.hold(element.ctx, style);
    var rounds: u8 = 0;
    while (rounds < 3 and takeFiguresForRead(element)) : (rounds += 1) style = (try resolvedStyle(element, pseudo)) orelse return null;
    return held_style.hold(element.ctx, style);
}

/// Whether the fonts were asked for that lengths in the document of `element` were made of the figures of before (resource_loading.figuresForRead), so that a length
/// that a script is about to be told of may be another now.
pub fn takeFiguresForRead(element: *runtime.Instance) bool {
    const node = @import("../node_base.zig").ofState(element.state);
    if (!node.is_connected or !node.documentIsLive()) return false;
    const document = node.documentInstance() orelse return false;
    const engine = &(document_internals.getInternal(document) orelse return false).style_engine;
    if ((engine.rare orelse return false).font_figures == null or !resource_loading.figuresWait(engine)) return false;
    const take = struct {
        fn figures(context: ?*anyopaque) void {
            resource_loading.figuresForRead(@ptrCast(@alignCast(context orelse return)));
        }
    };
    @import("engine").runStepsOf(document.ctx, take.figures, document) catch return false;
    return true;
}

/// `computedStyle` for native code that asks for one element's again and again: a canvas whose every text goes by its direction, a frame's element that its
/// document asks at each read. As `scriptStyle`, but of any element.
pub fn repeatedStyle(element: *runtime.Instance) Error!?HeldStyle {
    if (try provenStyle(element, null)) |style| return held_style.hold(element.ctx, style);
    return computedStyle(element, null);
}

/// The color scheme that the element whose frame shows `window` is shown in; null for a window in no frame, and for an element without a style. Asked once in
/// a read (dom.frame_reads). One that a client emulates for the tab is every frame's, whatever its element says, as in Chrome 160 (GitHub #2372).
pub fn frameScheme(window: *runtime.Instance) Error!?frame_reads.Scheme {
    const container = navigable_container.of(window) orelse return null;
    if (@import("../browser_state.zig").browsingContextOf(window)) |bc| if (bc.getTop().host_overrides.media) |media| if (media.color_scheme) |emulated| return switch (emulated) {
        .light => .light,
        .dark => .dark,
    };
    const read: frame_reads.Read = .begin(window);
    defer read.end();
    if (read.scheme()) |known| {
        if (read.check(.scheme)) |checking| {
            defer checking.end();
            invariant.assert(known == try schemeOf(container), @src());
        }
        return known;
    }
    const scheme = (try schemeOf(container)) orelse return null;
    read.keepScheme(scheme);
    return scheme;
}

fn schemeOf(container: *runtime.Instance) Error!?frame_reads.Scheme {
    const held = (try repeatedStyle(container)) orelse return null;
    defer held.release();
    // `normal`, in a page that supports none by its own word: what the page prefers goes on to the frame (csswg-drafts#7493; Chrome 159 and Firefox 161 asked, and Safari 27.3 by
    // css-color-adjust/rendering/dark-color-scheme/color-scheme-iframe-preferred-nested.sub.html).
    if (held.style.get(.color_scheme) != .color_scheme) {
        const document = (interfaces.Node.get_ownerDocument(container) catch null) orelse return null;
        const engine = hooks.engineOf(document) orelse return null;
        if (engine.page_color_schemes.eql(.none)) return if ((if (engine.active) |*active| active.media else hooks.mediaValues(document)).prefers_color_scheme == .dark) .dark else .light;
    }
    return if (held.style.flags.used_color_scheme == .dark) .dark else .light;
}

/// The names of the custom properties `style`, a computed style of `element`
/// or of a pseudo-element of it, has a value for: what CSSOM 7.2 lists after
/// every longhand, in code-point order. Its document keeps the list until
/// another style's is asked for there (custom_names.Kept): valid until then.
pub fn customNames(element: *runtime.Instance, style: *const ComputedStyle) Error![]const []const u8 {
    if (style.custom == null and style.custom_own == null and style.registered == null) return &.{};
    const node = instance_bridge.getNodeBase(element) orelse return &.{};
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return &.{};
    const engine = hooks.engineOf(document) orelse return &.{};
    const rare = try engine.ensureRare();
    const kept = rare.custom_names orelse made: {
        const kept = try engine.allocator.create(custom_names.Kept);
        kept.* = .{};
        rare.custom_names = kept;
        break :made kept;
    };
    return kept.of(engine.allocator, style);
}

/// `provenRead`, checked in Debug builds.
fn provenStyle(element: *runtime.Instance, asked: ?*?*StyleEngine) Error!?*const ComputedStyle {
    const style = (try provenRead(element, false, asked)) orelse return null;
    if (builtin.mode == .debug) try checkProvenRead(element, style);
    return style;
}

/// A reader of many elements' computed styles in one tree, in tree order,
/// while nothing changes between its reads: the HTML engine's document dumps
/// (GitHub #557: the Markdown walk, fit mode's scoring walk, the link dump),
/// which run no script. Each read is `computedStyle(element, null)` -
/// resolved now if its cached style is not valid, and HELD - with the
/// ancestor filter the style update's walk keeps (ancestor_filter.Walk,
/// Blink's SelectorFilter, WebKit's SelectorFilter, Stylo's StyleBloom): a
/// candidate rule whose ancestor compounds name an id, class or type no
/// ancestor carries is rejected before it is matched. In a document with no
/// animations no update runs (`recalculate`), so a dump's read is each
/// element's first resolution, and unfiltered every descendant-combinator
/// candidate was matched by walking its ancestors: 141 M of a 113 KB page's
/// 297 M-instruction dump. Resolution is the same either way; the filter
/// only saves the matching that cannot succeed. The filter follows the
/// elements read: an element in tree order after the last is answered at
/// once, any other re-syncs it (`Walk.filterFor`), and an element of a
/// shadow tree is matched unfiltered - so a flat-tree walk (shadow roots,
/// slotted nodes) reads correctly in any order. One reader per sequence of
/// reads with no DOM change between them: its stack names the ancestors of
/// the last element read.
///
/// The reads' own setup, too (GitHub #557: 40% of a dump whose every style
/// was cached): a read checks the active sheets (`ensureActive`: the media
/// values, the environment, the top layer, focus-visible), the page color
/// scheme, the singleton states and the registered properties, and walks
/// its element's flat-tree lineage from the root, validating each cached
/// style on the way. None of that can change between two reads that run no
/// script. The reader takes those inputs ONCE (`Prepared`, again only when
/// the tree version, the generation or the slot version moved, or the
/// document changed), and keeps the lineage it last walked with the
/// resolution's state after each entry (`LineageState`), so a read starts
/// below the nearest ancestor it already read - in tree order, its parent.
/// The style each read resolves, and when it resolves one, are what
/// `computedStyle` gives: the lineage above that ancestor was validated by
/// an earlier read of the same inputs, and a reused entry must still hold
/// the style it held then, be no volatile style (resolved again on every
/// read) and no drop-down select (whose children inherit from its picker).
/// Debug builds assert at each read that the tree version, the generation
/// and the slot version are the prepared ones.
/// GitHub #669 B1: a walk's proof that its subtree's cached styles still
/// hold - Crane's form of Blink's "document clean, one test"
/// (Document::NeedsLayoutTreeUpdate reads the dirty bits every change pushed
/// up; Element::innerText then reads each style by pointer). Crane resolves
/// lazily and validates each read against its inputs; a walk whose every
/// read came from a valid cache (no style resolved: the realm's style serial
/// never moved across it, so it read no volatile style either) leaves the
/// stamp of those inputs on the document's style engine. A later walk of the
/// same root that finds the same stamp reads every style it reads by pointer
/// from its cache: each per-element check below holds while its proof field
/// does ([ruling itext669-4]; the counters are the ones dom.layout_source's
/// input revision reads, GitHub #511):
///
///   check (readerCachedRead*, walkChild, directHit)   proof field that moves with it
///   prepared DOM tree version                         dom_version
///   prepared style tree version                       key.tree_version
///   prepared generation and its serial epoch          key.generation
///   prepared slot version                             key.slot_version
///   lineage entry reusable (style, serial, select)    style_serial (no re-resolution); dom_version (select's attributes)
///   parent_volatile, cache_volatile                   style_serial (a volatile style resolves at every read)
///   has_cache                                         style_serial (a resolution replaces a cache); dom_version (removal)
///   key_and_focus (validFor: invalidated mark, key,   dom_version (a handled DOM change), state_changes (a handled
///     was_focused, singleton deps)                      state or slot change), rules_epoch (a sheet change scoped
///                                                       to its rules' subjects), key, focused + focus_matches
///   animations (the element's own component)          values_revision, animations
///   parent_serial (a drop-down select's child but     style_serial
///     its button: the picker's, and the picker's
///     own cache checks)
///
/// `ReadCheck` names each, and `coveredBy` maps it to its fields: a new
/// check needs a new tag, which the exhaustive switch makes name its field.
/// Debug builds validate every proven read in full and fail naming the
/// check its cache fails (`explainInvalid`). A proof is an entry of the
/// document's `ReadProof` - its root, at the epoch of the stamp the walk
/// ended under - so several roots are proven at once and a proof ends with
/// the document; a navigation makes another document.
pub const ReadCheck = enum {
    dom_version,
    style_tree_version,
    generation,
    slot_version,
    lineage_entry,
    parent_volatile,
    has_cache,
    cache_volatile,
    key_and_focus,
    animations,
    parent_serial,
};

/// The stamp's fields a change behind `check` moves (the table above).
pub fn coveredBy(check: ReadCheck) []const []const u8 {
    return switch (check) {
        .dom_version => &.{"dom_version"},
        .style_tree_version => &.{"key.tree_version"},
        .generation => &.{"key.generation"},
        .slot_version => &.{"key.slot_version"},
        .lineage_entry => &.{ "style_serial", "dom_version" },
        .parent_volatile, .cache_volatile => &.{"style_serial"},
        .has_cache => &.{ "style_serial", "dom_version" },
        .key_and_focus => &.{ "dom_version", "state_changes", "rules_epoch", "key", "focused", "focus_matches" },
        .animations => &.{ "values_revision", "animations" },
        .parent_serial => &.{"style_serial"},
    };
}

test "every check of the per-element read names the proof fields that cover it" {
    for (std.enums.values(ReadCheck)) |check| try std.testing.expect(coveredBy(check).len > 0);
}

/// The inputs a proof was made under (`TreeStyleReader.stamp`).
pub const ProofStamp = struct {
    /// The document's DOM tree version, less the changes that no style reads
    /// (`StyleEngine.domChangesUnread`): a class that no rule names, a data-*
    /// attribute, a text, a tree that is not in the document. A script that writes
    /// one of these before each read had the read look at every ancestor again.
    dom_version: u64,
    key: Key,
    focused: ?*runtime.Instance,
    focus_matches: bool,
    state_changes: u64,
    /// The builds of the active sheets that kept the generation: a change
    /// scoped to its rules' subjects (adoptedStyleSheets, a scoped
    /// insertRule) marks their caches invalidated and moves this
    /// (`StyleEngine.Rare.rules_epoch`).
    rules_epoch: u64,
    style_serial: u64,
    values_revision: u64,
    animations: usize,

    fn eql(a: ProofStamp, b: ProofStamp) bool {
        return a.dom_version == b.dom_version and a.key.eql(b.key) and a.focused == b.focused and
            a.focus_matches == b.focus_matches and a.state_changes == b.state_changes and a.rules_epoch == b.rules_epoch and
            a.style_serial == b.style_serial and a.values_revision == b.values_revision and a.animations == b.animations;
    }

    /// Whether the inputs are the same, whatever styles were resolved from
    /// them in between.
    fn sameInputs(a: ProofStamp, b: ProofStamp) bool {
        var same = b;
        same.style_serial = a.style_serial;
        return a.eql(same);
    }
};

test "a stamp that differs in one field, or in one field of its key, is another stamp" {
    const was: ProofStamp = .{
        .dom_version = 1,
        .key = .{ .tree_version = 2, .generation = 3, .slot_version = 4, .singletons = .{ 5, 6, 7, 8, 9 } },
        .focused = null,
        .focus_matches = false,
        .state_changes = 10,
        .rules_epoch = 11,
        .style_serial = 12,
        .values_revision = 13,
        .animations = 14,
    };
    try std.testing.expect(was.eql(was));
    var element: runtime.Instance = undefined;
    inline for (@typeInfo(ProofStamp).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "key")) continue;
        var moved = was;
        const field = &@field(moved, name);
        field.* = switch (@TypeOf(field.*)) {
            bool => !field.*,
            ?*runtime.Instance => &element,
            else => field.* + 1,
        };
        try std.testing.expect(!was.eql(moved));
    }
    inline for (@typeInfo(Key).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "singletons")) continue;
        var moved = was;
        @field(moved.key, name) += 1;
        try std.testing.expect(!was.eql(moved));
    }
    for (0..was.key.singletons.len) |i| {
        var moved = was;
        moved.key.singletons[i] += 1;
        try std.testing.expect(!was.eql(moved));
    }
}

/// What the lone style reads of a script share while it goes from element to
/// element and changes nothing: the colour of each after the page's theme
/// changed, or what is visible of a list that an agent looks at (GitHub #1089).
/// They are a walk that comes read by read, and have a walk's reader: each
/// starts at the nearest ancestor that one before it read, and an element takes
/// the matches of an earlier one of its path (match_sharing). Every rule was
/// matched for each of them again: a third of such a loop's instructions on a
/// page made as public sites are.
///
/// In the browsers the first of these reads brings every style of the document
/// up to date, in one walk (Blink Document::UpdateStyleAndLayoutTreeForElement,
/// WebKit Document::updateStyleIfNeeded, Gecko's flush). Crane resolves what is
/// read, and most scripts read a few.
///
/// The reads' inputs are compared at each (`ProofStamp`, less the serial that
/// their own resolutions move): another one ends what is shared. No node that
/// the reader holds is freed or moved before: that moves the tree version,
/// which is compared first.
const LoneRun = struct {
    reader: TreeStyleReader,
    inputs: ProofStamp,
    /// The reads that resolved a style from these inputs.
    resolved: u32 = 0,

    /// The reads that go by themselves first, unless one element's path is worth
    /// its price (`match_sharing.Memo.paysForOne`): most changes are followed by one
    /// read, or by a few of the same element.
    const least = 4;

    /// A read from the inputs `now`: the reader for it, or none yet. `looks`: more than its rules' answers may be found by its element's path
    /// (`Known`).
    fn readerAt(self: *LoneRun, engine: *StyleEngine, now: *const ProofStamp, looks: bool) ?*TreeStyleReader {
        if (!self.inputs.sameInputs(now.*)) {
            dropping.all(&self.reader.lineage);
            self.reader.pointed = null;
            self.inputs = now.*;
            self.resolved = 0;
            engine.beginPaths(engine.active.?.quirks);
        }
        return if (self.resolved < least and !(looks and engine.rare.?.restyles.serves()) and !engine.rare.?.paths.paysForOne(engine.mentionsEpoch())) null else &self.reader;
    }

    /// A read from the inputs `now` resolved a style.
    fn note(engine: *StyleEngine, now: *const ProofStamp) void {
        const rare = engine.rare orelse return;
        const run = rare.lone_run orelse {
            const made = engine.allocator.create(LoneRun) catch return;
            made.* = .{ .reader = .init(engine.allocator), .inputs = now.*, .resolved = 1 };
            rare.lone_run = made;
            return;
        };
        run.resolved +|= 1;
    }
};

/// GitHub #667 ([rulings sel667-9, sel667-10] R3-7; bst598's (D)): a lone
/// style read's proof - getComputedStyle with no walk and no reader. The
/// stamp of the inputs the last lone read saw (`ProofStamp`, the walk
/// proof's) and an epoch that moves whenever a read finds the stamp moved;
/// and the elements a full lone read validated under the current epoch with
/// nothing resolved: its whole flat-tree lineage checked from the root
/// against those inputs. A read whose stamp equals the kept one, of an
/// element its table holds at the current epoch, takes the element's cached
/// style without the lineage walk - the proof TreeStyleReader's readerInputs
/// makes for a whole walk, made per element.
///
/// The table is small - 128 elements (a lone read is usually of the few
/// elements a script keeps reading: style.computed-read cycles through 16) -
/// and an element knows its slot in it (ElementStyle.Known.proof), so a read
/// looks at one. The slots are taken in turn: what a script reads over and over
/// stays, up to that many elements, wherever they lie in memory. The slot came
/// from the element's address, in a set of four, and five of the sixteen that a
/// script read in turn drove one another out where the allocator had put them
/// into one set (GitHub #902). Blink, Gecko and WebKit keep what says that a
/// style is clean on the element itself; here that is an epoch of the
/// document's, which would be one more word of every styled element.
///
/// The table lives with the document's engine: an element in it is one of the
/// document's, at the epoch the document gave it. The stamp's counters only
/// grow, so no stamp comes back (no A->B->A); every removal and insertion moves
/// the DOM tree version, so an element that left the document - adopted
/// elsewhere, or with its document replaced - never matches its old entry; a
/// freed element left the tree first, and one that has its address, or its
/// state's, came into the tree after. The epoch saturates instead of wrapping:
/// past it no read is proven, so an old entry can never match again. Debug
/// builds read in full as well and fail on another style.
///
/// A walk of a subtree (innerText) that resolved nothing proves its root
/// too, and with it every style it read (GitHub #669 B1, `ReadCheck`): a
/// bit of the root's entry.
pub const ReadProof = struct {
    stamp: ?ProofStamp = null,
    epoch: u32 = 0,
    /// The slot `prove` takes next.
    next: Slot = 0,
    /// What a walk from each slot's element proved, at the slot's epoch.
    walks: [slots]Walked = @splat(.none),
    /// The epoch each slot's element was proven at.
    epochs: [slots]u32 = @splat(0),
    /// The elements proven, by their style states.
    states: [slots]?*const ElementStyle = @splat(null),
    /// Those of them that are in a size container, whose styles stand while the
    /// document's layout does as well (`containersMove`).
    in_containers: std.StaticBitSet(slots) = .empty,
    /// GitHub #598: what the last lone read of a navigable's document read
    /// outside its engine and its document, taken before it prepared; null
    /// before one, and for any other document. `provenRead` compares it.
    environment: ?read_environment.ReadEnvironment = null,

    pub const Slot = ElementStyle.ProofSlot;
    pub const slots = std.math.maxInt(Slot) + 1;
    const saturated = std.math.maxInt(u32);

    /// Whether a slot's element was the root of a walk that resolved nothing
    /// (`TreeStyleReader.endWalk`), and what that walk asked for.
    const Walked = enum(u8) {
        none,
        /// More than its elements' styles - a slot's rendering: such a walk
        /// needs a reader again.
        with_reader,
        styles_alone,
    };

    /// A lone read of `document` begins: `environment` is what it reads
    /// outside the document now. Another one than the kept ends every proof -
    /// the stamp goes, so the next check starts another epoch - whether or
    /// not the read then prepares: it can fail.
    fn takeEnvironment(self: *ReadProof, document: *runtime.Instance) void {
        if (self.environment) |*kept| if (document_internals.getInternal(document)) |state| if (kept.holds(state, document.ctx)) return;
        self.environment = hooks.readEnvironment(document);
        self.stamp = null;
    }

    /// The slot that proves the element `state` is of at the current epoch -
    /// under the stamp and the environment kept, whatever they are now.
    inline fn slotOf(self: *const ReadProof, state: *const ElementStyle) ?Slot {
        const slot = state.known.proof;
        return if (self.states[slot] == state and self.epochs[slot] == self.epoch and self.epoch != saturated) slot else null;
    }

    fn has(self: *const ReadProof, state: *const ElementStyle) bool {
        return self.slotOf(state) != null;
    }

    /// The read's stamp `now`: moves the epoch when the inputs moved since
    /// the last lone read. Answers whether that began no epoch: what was proven
    /// stands.
    fn check(self: *ReadProof, now: ProofStamp) bool {
        if (self.stamp) |*kept| if (kept.eql(now)) return true;
        self.stamp = now;
        if (self.epoch != saturated) self.epoch += 1;
        return false;
    }

    /// The cached style of the element `state` is of was validated, its
    /// lineage from the root with it, by a read that resolved nothing under the
    /// stamp kept now. Its slot, or null past the last epoch.
    fn prove(self: *ReadProof, state: *ElementStyle, in_container: bool) ?Slot {
        if (self.epoch == saturated or self.epoch == 0) return null;
        // Proven already: what its walk proved stands.
        if (self.slotOf(state)) |slot| return slot;
        const slot = self.next;
        self.next +%= 1;
        self.states[slot] = state;
        self.epochs[slot] = self.epoch;
        self.walks[slot] = .none;
        self.in_containers.setValue(slot, in_container);
        state.known.proof = slot;
        return slot;
    }

    /// `prove` of the root of a walk that resolved nothing under the stamp
    /// kept now; `alone`: it asked for its elements' styles only.
    fn proveWalk(self: *ReadProof, root: *ElementStyle, alone: bool) void {
        // (Which a container's size may reach: a walk asks that for all of it.)
        self.walks[self.prove(root, true) orelse return] = if (alone) .styles_alone else .with_reader;
    }
};

const test_stamp: ProofStamp = .{
    .dom_version = 1,
    .key = .{ .tree_version = 1, .generation = 1, .slot_version = 1, .singletons = @splat(0) },
    .focused = null,
    .focus_matches = false,
    .state_changes = 0,
    .rules_epoch = 0,
    .style_serial = 0,
    .values_revision = 1,
    .animations = 0,
};

test "a read proof holds an element at its epoch alone, and as many read in turn as it has slots" {
    const states = try std.testing.allocator.alloc(ElementStyle, ReadProof.slots + 1);
    defer std.testing.allocator.free(states);
    for (states) |*state| state.* = .{ .allocator = std.testing.allocator };
    const in_turn = states[0..ReadProof.slots];
    var proof: ReadProof = .{};
    for (states) |*state| try std.testing.expect(!proof.has(state));
    try std.testing.expect(!proof.check(test_stamp));
    for (in_turn) |*state| try std.testing.expect(proof.prove(state, false) != null);
    // Read again and again, none of them drives another out.
    for (0..3) |_| for (in_turn) |*state| {
        try std.testing.expect(proof.check(test_stamp) and proof.has(state));
        try std.testing.expectEqual(state.known.proof, proof.prove(state, false).?);
    };
    // One more takes the slot of the first proven.
    _ = proof.prove(&states[ReadProof.slots], false);
    try std.testing.expect(!proof.has(&states[0]));
    for (states[1..]) |*state| try std.testing.expect(proof.has(state));
    // Another stamp: another epoch, and nothing is proven at it.
    var moved = test_stamp;
    moved.dom_version += 1;
    try std.testing.expect(!proof.check(moved));
    for (states) |*state| try std.testing.expect(!proof.has(state));
    proof.epoch = ReadProof.saturated;
    try std.testing.expect(proof.prove(&states[0], false) == null);
    try std.testing.expect(!proof.has(&states[0]));
}

test "a read proof's slot in an element is another document's word for nothing" {
    var state: ElementStyle = .{ .allocator = std.testing.allocator };
    var other: ElementStyle = .{ .allocator = std.testing.allocator };
    var here: ReadProof = .{};
    var there: ReadProof = .{};
    _ = here.check(test_stamp);
    _ = there.check(test_stamp);
    // The same epoch and the same slot, and another element's.
    try std.testing.expectEqual(here.prove(&state, false).?, there.prove(&other, false).?);
    try std.testing.expect(here.has(&state) and !there.has(&state));
    // Proven there, it has a slot of that document's: the first asks for it again.
    try std.testing.expect(there.prove(&state, false).? != there.slotOf(&other).?);
    try std.testing.expect(there.has(&state) and there.has(&other) and !here.has(&state));
}

test "a read proof knows a walk's root from an element read alone, and which walks need a reader" {
    var state: ElementStyle = .{ .allocator = std.testing.allocator };
    var proof: ReadProof = .{};
    try std.testing.expect(!proof.check(test_stamp));
    const slot = proof.prove(&state, false).?;
    try std.testing.expectEqual(ReadProof.Walked.none, proof.walks[slot]);
    proof.proveWalk(&state, true);
    try std.testing.expectEqual(ReadProof.Walked.styles_alone, proof.walks[slot]);
    // A read of it alone, afterwards, leaves what its walk proved.
    try std.testing.expectEqual(slot, proof.prove(&state, false).?);
    try std.testing.expectEqual(ReadProof.Walked.styles_alone, proof.walks[slot]);
    proof.proveWalk(&state, false);
    try std.testing.expectEqual(ReadProof.Walked.with_reader, proof.walks[slot]);
    // At another epoch only a read of it alone proved it.
    var stamp = test_stamp;
    stamp.dom_version = 2;
    try std.testing.expect(!proof.check(stamp));
    try std.testing.expectEqual(ReadProof.Walked.none, proof.walks[proof.prove(&state, false).?]);
}

/// GitHub #598: the cached style of `element` when every input a read of it
/// would prepare is where the read that proved it found it; null: read in
/// full. Asked before anything is prepared: `prepare` finds each input
/// through its owner and compares it with what the engine observed last -
/// 2,500 instructions - to learn that nothing moved. Here each is read where
/// it lives and compared with the same record: the engine's own fields and
/// the document's state directly, and the Browser's, the tab's and the
/// platform's through ReadProof.environment. So this holds exactly when
/// `prepare` would move nothing and the lone read's stamp (`readStampOf`)
/// would equal the kept one, but for the realm's style serial: another
/// document's styles move it, and no style of this lineage can resolve again
/// while no input moves. A read inside a tree walk's scope and sheets that do
/// not report their changes read in full. A frame's document also asks its
/// container (`frameHolds`), before the comparison: laying the parent out can
/// tell the frame's document its size.
///
/// How the browsers ask: each reads flags its writers push. Blink's
/// CSSComputedStyleDeclaration::UpdateStyleAndLayoutTreeIfNeeded calls
/// Document::UpdateStyleAndLayoutTreeForElement, WebKit's Style::Extractor::
/// updateStyleIfNeededForProperty calls Document::updateStyleIfNeeded, and
/// both return when nothing is marked; Gecko's nsComputedDOMStyle::
/// UpdateCurrentStyleSources flushes and then compares its kept style's
/// generation with GetUndisplayedRestyleGeneration. Crane reads the inputs
/// instead: several have writers outside the DOM (the platform's
/// preferences, the host's overrides, the scripting flag, the quirks mode),
/// a push from each would be one more thing to forget, and reading them all
/// costs little more than reading a flag.
///
/// `walk`: the same question of a walk's root, for the styles of its whole
/// subtree (`provenWalk`).
///
/// `asked` is told the style engine of the element's document, whether that proves the style or not.
fn provenRead(element: *runtime.Instance, comptime walk: bool, asked: ?*?*StyleEngine) Error!?*const ComputedStyle {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return null;
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return null;
    const state = document_internals.getInternal(document) orelse return null;
    const engine = &state.style_engine;
    if (asked) |its| its.* = engine;
    const rare = engine.rare orelse return null;
    const proof = rare.read_proof orelse return null;
    if (rare.tree_reader != null or rare.figures_wanted) return null;
    const own = element_style.existingOfNode(node) orelse return null;
    const slot = proof.slotOf(own) orelse return null;
    if ((walk or proof.in_containers.isSet(slot)) and containersMove(rare, document)) return null;
    if (walk and proof.walks[slot] != .styles_alone) return null;
    if (!try epochStands(document, state, rare, proof, element)) return null;
    const cached = if (own.cached) |*c| c else return null;
    if (cached.invalidated or cached.@"volatile") return null;
    return cached.style;
}

/// Whether every input of `document`'s styles is where the reads that `proof` has found it: its epoch goes on. `element`: who asks.
fn epochStands(document: *runtime.Instance, state: *const document_internals.InternalState, rare: *const StyleEngine.Rare, proof: *const ReadProof, element: *runtime.Instance) callconv(hot) Error!bool {
    const engine = &state.style_engine;
    const stamp = if (proof.stamp) |*s| s else return false;
    const environment = if (proof.environment) |*e| e else return false;
    // The move a page makes between two reads, before the rest.
    if (state.refcounts.version.tree -% rare.invalidation.unread != stamp.dom_version) return false;
    if (!environment.holds(state, document.ctx)) return false;
    if (environment.framed) {
        // One that animates, and whose frame was not shown when that was looked at, or was not looked at yet: `observeFrame` does.
        if (rare.animations.declares and rare.frame != .shown) return false;
        if (!try frameHolds(environment.window, element, if (engine.active) |*a| a else return false)) return false;
    }
    return engine.unmoved(rare, state, document, stamp, environment);
}

/// How the page around a frame stands (dom.frame_reads; GitHub #2292): what the frame's element answers of its size, of whether it is shown and of its color scheme
/// is so for as long as this is.
pub const PageAround = struct {
    /// The frame's element, which a navigable names, and its document, and which one of those that were made in its place.
    container: *const runtime.Instance,
    document: *const runtime.Instance,
    generation: u64,
    /// Of its read proof: every input of its styles, and its tree.
    epoch: u32,
    /// Of its layout (platform.currentLayout), which has other boxes for more than that: a picture that came, a field that its user made larger.
    layout: u32,
};

/// The page around the frame that shows `window`, which was just asked; null where nothing says how it stands.
pub fn pageAround(window: *const runtime.Instance) Error!?PageAround {
    const container = navigable_container.of(@constCast(window)) orelse return null;
    const epoch = (try provenEpoch(container)) orelse return null;
    const document = instance_bridge.getNodeBase(container).?.documentInstance() orelse return null;
    const layout = layoutNumberOf(document, document_internals.getInternal(document) orelse return null, null) orelse return null;
    return .{ .container = container, .document = document, .generation = runtime.SlabAllocator.generationOf(document), .epoch = epoch, .layout = layout };
}

/// Whether that page stands as it did.
pub fn standsAround(window: *const runtime.Instance, was: *const PageAround) Error!bool {
    // The window's navigable shows it, in the element that it was in (as `navigable_container.of`).
    const navigable: *const @import("../browser_state.zig").BrowsingContext = @ptrCast(@alignCast(window.ctx.navigable orelse return false));
    if (navigable.orphaned or navigable.is_closed or navigable.active_window != @as(*const anyopaque, window)) return false;
    if ((navigable.container orelse return false) != @as(*const anyopaque, was.container)) return false;
    const container: *runtime.Instance = @constCast(was.container);
    const node = instance_bridge.getNodeBase(container) orelse return false;
    if (!node.is_connected) return false;
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return false;
    if (document != was.document or runtime.SlabAllocator.generationOf(document) != was.generation) return false;
    const state = document_internals.getInternal(document) orelse return false;
    const rare = state.style_engine.rare orelse return false;
    const proof = rare.read_proof orelse return false;
    if (proof.epoch != was.epoch or rare.tree_reader != null or rare.figures_wanted) return false;
    if (!try epochStands(document, state, rare, proof, container)) return false;
    return (layoutNumberOf(document, state, was.layout) orelse return false) == was.layout;
}

/// The version of that page's tree.
pub fn treeAround(window: *const runtime.Instance) ?u64 {
    const container = navigable_container.of(@constCast(window)) orelse return null;
    const node = instance_bridge.getNodeBase(container) orelse return null;
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return null;
    return (document_internals.getInternal(document) orelse return null).refcounts.version.tree;
}

/// The number of the layout that `document` has now, whose state is `state`, where none is due; null else. `was`: the one that it had when its styles stood as they do.
fn layoutNumberOf(document: *runtime.Instance, state: *const document_internals.InternalState, was: ?u32) ?u32 {
    if (comptime platform.capabilities.layout == .unsupported) {
        return null;
    } else {
        if (!state.refcounts.version.layout_watch) return null;
        const proof = (state.style_engine.rare orelse return null).read_proof orelse return null;
        const environment = if (proof.environment) |*e| e else return null;
        const browser = environment.browser orelse return null;
        const id = @import("../layout_source.zig").nodeId(document);
        // What nobody reports to a layout is what the styles' proof has, but for the elements that it was not told of yet.
        if (was) |number| if (state.style_engine.untold() == 0 and platform.layoutStands(browser, id, number)) return number;
        const number = platform.currentLayout(browser, id);
        return if (number == 0) null else number;
    }
}

/// GitHub #598: whether a walk of the subtree of `root` - innerText's, which
/// reads each element's style once, from the root down - may take every
/// style from its element's cache (`WalkedStyles`) with no reader opened and
/// nothing prepared: the last such walk resolved nothing, asked for nothing
/// but its elements' styles, and everything its reads read is where it left
/// it (`provenRead`). The walk is then as Blink's over its layout tree once
/// the document is clean (ElementInnerTextCollector, core/editing/
/// element_inner_text.cc). No script may run in it: it holds no style, but
/// the claim is of now. Debug builds count it; the caller walks again
/// prepared and checks that nothing resolved (`TreeStyleReader.endWalk`)
/// and that the answers agree.
pub fn provenWalk(root: *runtime.Instance) Error!bool {
    if ((try provenRead(root, true, null)) == null) return false;
    if (builtin.mode == .debug) hooks.engineOf(instance_bridge.getNodeBase(root).?.documentInstance().?).?.rare.?.unprepared_walks += 1;
    return true;
}

/// Whether a walk that prepared nothing met an element in the document of `root` that rules make a ::before or an ::after for, which the next
/// one begins with (html.inner_text). Only for a root that `provenWalk` answered for.
pub fn walksGenerate(root: *runtime.Instance) *bool {
    return &hooks.engineOf(instance_bridge.getNodeBase(root).?.documentInstance().?).?.rare.?.walks_generate;
}

/// The epoch of the read proof of `element`'s document while that proves the
/// style of `element` (`provenRead`); null else. Each input of any style of the
/// document, its tree and its attributes among them, is then where it was when
/// the epoch began: what somebody worked out from those, reading no volatile
/// style, stands for as long as this answers the same (dom.svg_geometry keeps
/// the boxes of a drawing so).
pub fn provenEpoch(element: *runtime.Instance) Error!?u32 {
    if ((try provenRead(element, false, null)) == null) return null;
    const document = instance_bridge.getNodeBase(element).?.documentInstance().?;
    return hooks.engineOf(document).?.rare.?.read_proof.?.epoch;
}

/// The style of the element `node` as a read under the epoch that stands
/// (`provenEpoch`) left it, HELD; null where that read left none, or a
/// volatile one, which stands for nothing. Debug builds read in full as well
/// and fail on another style.
pub fn standingStyle(node: *const NodeBase) Error!?HeldStyle {
    const state = element_style.existingOfNode(node) orelse return null;
    const cached = if (state.cached) |*c| c else return null;
    if (cached.invalidated or cached.@"volatile") return null;
    const element = node.registeredInstance() orelse return null;
    if (builtin.mode == .debug) {
        // (A check's own look is none of the reader's: `Rare.prepares` counts those.)
        const rare = hooks.engineOf(node.documentInstance().?).?.rare.?;
        const looked = rare.prepares;
        defer rare.prepares = looked;
        if ((try resolvedStyle(element, null)) != cached.style) invariant.fail(@src(), "a standing style is another than a full read's: the read proof misses an input");
    }
    return held_style.hold(element.ctx, cached.style);
}

/// The styles of a walk `provenWalk` answered for, each read from its
/// element's cache, found from its node: an element's style slot is at one
/// distance from its NodeBase whatever the element (dom.element_data.
/// NodeReader), so a read is an addition and three loads, with no call. Only
/// for a node reached through the tree, as `NodeReader`.
pub const WalkedStyles = struct {
    delta: usize,

    /// Null before Element installed its hooks.
    pub fn find() ?WalkedStyles {
        return .{ .delta = hooks.elementStyleOffset() orelse return null };
    }

    /// What rendered text asks of the style of `node`, an element; kept
    /// beside the style, made now for the first walk that asks. Null when it
    /// has no style that stands: the walk begins again, prepared.
    pub inline fn textFacts(self: WalkedStyles, node: *const NodeBase) ?TextFacts {
        const slot: *const ?*ElementStyle = @ptrFromInt(@intFromPtr(node) +% self.delta);
        if (builtin.mode == .debug) invariant.assert(slot.* == element_style.existingOf(instanceOf(@constCast(node)).?), @src());
        const state = slot.* orelse return null;
        const cached = if (state.cached) |*c| c else return null;
        if (cached.invalidated or cached.@"volatile") return null;
        const facts = cached.text.facts();
        if (!facts.known) return make(node, cached);
        if (builtin.mode == .debug) invariant.assert(facts == TextFacts.of(cached.style), @src());
        return facts;
    }

    noinline fn make(node: *const NodeBase, cached: *element_style.Cached) TextFacts {
        countTextFacts(node);
        const facts = TextFacts.of(cached.style).generating(cached.generated.before, cached.generated.after);
        if (cached.text == text_facts.Code.unknown) cached.text = .of(facts);
        return facts;
    }

    /// The style of the pseudo-element `name` of `node`, whose own stands (`textFacts`), BORROWED until the next read. Null when it has none that stands: then the walk begins
    /// again, prepared.
    pub fn pseudo(self: WalkedStyles, node: *const NodeBase, name: []const u8) ?*const ComputedStyle {
        const slot: *const ?*ElementStyle = @ptrFromInt(@intFromPtr(node) +% self.delta);
        const state = slot.* orelse return null;
        const own = if (state.cached) |*c| c else return null;
        const cached = &(state.pseudoCached(name) orelse return null).cached;
        // (One that has an effect may be another by now, with no input of the document's moved.)
        if (cached.invalidated or cached.@"volatile" or cached.animations != 0 or cached.parent_serial != own.serial or !cached.key.eql(own.key)) return null;
        return cached.style;
    }
};

/// `WalkedStyles.textFacts` of the element `node`, for which a read of its walk has just answered `style`: kept beside that as well, volatile or not.
pub fn readTextFacts(node: *const NodeBase, style: *const ComputedStyle) callconv(hot) TextFacts {
    if (element_style.existingOfNode(node)) |state| if (state.cached) |*cached| if (cached.style == style) {
        const facts = cached.text.facts();
        if (!facts.known) return WalkedStyles.make(node, cached);
        if (builtin.mode == .debug) invariant.assert(facts == TextFacts.of(style), @src());
        return facts;
    };
    return otherTextFacts(node, style);
}

/// `readTextFacts` of a style that its element does not keep.
noinline fn otherTextFacts(node: *const NodeBase, style: *const ComputedStyle) TextFacts {
    countTextFacts(node);
    const facts: TextFacts = .of(style);
    const state = element_style.existingOfNode(node) orelse return facts;
    const cached = if (state.cached) |*c| c else return facts;
    return facts.generating(cached.generated.before, cached.generated.after);
}

fn countTextFacts(node: *const NodeBase) void {
    if (builtin.mode != .debug) return;
    const engine = hooks.engineOf(node.documentInstance() orelse return) orelse return;
    if (engine.rare) |rare| rare.text_facts_made += 1;
}

/// Whether the frame showing `window` still has a container that is being
/// rendered (`hasComputedStyle`), and the viewport and the color scheme `active` - its document's
/// active sheets - were chosen with: what a style read of its document reads
/// of its parent. All are asked, not kept; the container's own style read
/// is usually proven in its turn. (Where a client has the tab emulate forced colors their
/// theme says the scheme: one that is not the container's makes no proof.)
fn frameHolds(window: *runtime.Instance, element: *runtime.Instance, active: *const Active) Error!bool {
    const read: frame_reads.Read = .begin(window);
    defer read.end();
    const wanted: frame_reads.Seen = .{ .width = active.media.width, .height = active.media.height, .is_dark = active.media.prefers_color_scheme == .dark };
    // (They came to this at one look, and the page around stands as it did then.)
    const agreed = read.sees(wanted);
    if (agreed and builtin.mode != .debug) return true;
    const agrees = try frameAgrees(window, element, &wanted);
    if (agreed) invariant.assert(agrees, @src());
    if (agrees) read.keepSeen(wanted);
    return agrees;
}

fn frameAgrees(window: *runtime.Instance, element: *runtime.Instance, wanted: *const frame_reads.Seen) Error!bool {
    const container = navigable_container.of(window) orelse return false;
    if (container == element) return false;
    if (!try frameRendered(window, .boxed)) return false;
    const width: f64 = @floatFromInt(interfaces.Window.get_innerWidth(window) catch return false);
    const height: f64 = @floatFromInt(interfaces.Window.get_innerHeight(window) catch return false);
    if (wanted.width != width or wanted.height != height) return false;
    return switch (try frameScheme(window) orelse return false) {
        .light => !wanted.is_dark,
        .dark => wanted.is_dark,
    };
}

/// Debug builds: `style`, `provenRead`'s answer for `element`, is what a
/// full read answers, and that read found every input where the proof said.
fn checkProvenRead(element: *runtime.Instance, style: *const ComputedStyle) Error!void {
    const document = instance_bridge.getNodeBase(element).?.documentInstance().?;
    const rare = document_internals.getInternal(document).?.style_engine.rare.?;
    rare.unprepared_reads += 1;
    const proof = rare.read_proof.?;
    const was = proof.stamp.?;
    proof.environment.?.check(hooks.readEnvironment(document));
    if (!try hasComputedStyle(element)) invariant.fail(@src(), "a style read answered before preparing gave a style to an element that has none");
    const full = try resolvedStyle(element, null);
    const now = proof.stamp.?;
    inline for (@typeInfo(ProofStamp).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "style_serial")) continue;
        const same = if (comptime std.mem.eql(u8, name, "key")) was.key.eql(now.key) else @field(was, name) == @field(now, name);
        if (!same) invariant.fail(@src(), "a style read answered before preparing missed a move of the stamp's " ++ name);
    }
    if (full == null) invariant.fail(@src(), "a style read answered before preparing gave the style of an element that is in no flat tree");
    if (full != style) invariant.fail(@src(), "a style read answered before preparing gave another style than the full read");
}

/// The stamp of the inputs a lone read prepared (`ReadProof`): the walk
/// proof's (TreeStyleReader.stamp), from inputs prepared just now. Null
/// without the realm's animation registry.
fn readStampOf(p: *const Prepared) ?ProofStamp {
    const registry = p.registry orelse return null;
    return .{
        .dom_version = p.engine.readTreeVersionFrom(p.dom_version),
        .key = p.key,
        .focused = p.focused_element,
        .focus_matches = if (p.focused_element) |focused| areaHasFocus(p.engine, focused, &p.key) else false,
        .state_changes = p.engine.stateMoves(),
        .rules_epoch = if (p.engine.rare) |rare| rare.rules_epoch else 0,
        .style_serial = registry.style_serial,
        .values_revision = registry.values_revision,
        .animations = registry.animations.items.len,
    };
}

/// A walk of a subtree through a reader (`TreeStyleReader.beginWalk`).
pub const Walk = struct {
    root: *NodeBase,
    /// The document's proof for this root holds: reads may take
    /// `provenStyle`.
    proven: bool = false,
    /// The realm's style serial when the walk began; null: no proof can be
    /// made (no prepared reader, no registry).
    serial: ?u64 = null,
};

pub const TreeStyleReader = struct {
    allocator: Allocator,
    filter: ancestor_filter.Walk,
    prepared: ?Prepared = null,
    /// GitHub #667 ([ruling sel667-9] R3-1): the lists of the resolutions
    /// this reader serves, kept with their capacity from one read to the
    /// next (`takeLists`, `giveLists`), so a walk's resolution allocates
    /// nothing but its style. Out while a resolution has them.
    lists: ResolutionLists = .{},
    lists_out: bool = false,
    /// The last read's flat-tree lineage below the reuse point, root first,
    /// each entry with the resolution's state after it.
    lineage: std.ArrayList(LineageState) = .empty,
    /// The document's paths (`Rare.paths`) that `LineageState.path` is one of
    /// are these (match_sharing.Memo.run).
    run: u32 = 0,
    /// The document element's metrics (Values 4 6.1.1), from the read that
    /// walked the root.
    root: RootMetrics = .{},
    /// The reads are of a style update, one style recalculation its caller
    /// began (Long Animation Frames 3.2.3, "begin style recalculation"): what
    /// they resolve begins none of its own. Blink's probe is one for a style
    /// update too (Document::UpdateStyleAndLayoutTree), and the forced style
    /// duration is the same: it adds up the time between a begin and the
    /// next, whatever the number. A probe an element was 300 instructions
    /// (GitHub #598).
    in_update: bool = false,
    /// The path of the last element that no outcome was found for (`Known.ask`), for the read that makes it the full way next, and that lets go of it.
    found: struct { node: ?*NodeBase = null, place: Place = .nowhere } = .{},
    /// The path of the element whose pseudo-elements an update makes the styles of.
    of_pseudos: Place = .nowhere,
    /// What the document keeps of styles that were made again (`Rare.restyles`) was entered with these inputs and `root`.
    restyles_entered: bool = false,
    /// Whether a pointing device is at an element of the document, or one is being activated, once asked (`Known.mayBeIn`).
    pointed: ?bool = null,
    /// The element that an update is at, where it goes on to what is shown below
    /// that one (`UpdateWalk.update`): the layout is told of each by itself
    /// (layout_source.restyled).
    at: ?*const NodeBase = null,
    /// Where the reads are a layout pass's (dom.layout_source): the style
    /// recalculation that the first one to resolve a style begins, one for all
    /// of them, which the pass ends (GitHub #847).
    recalculation: ?*?script_timing.StyleWork = null,
    /// The style recalculation of the styles that a walk makes one after another (`walkStyle`, `walkChild`): begun at the first, and ended where
    /// the walk comes to a style that stands, or with the scope. Each was one by itself, whose two reads of the clock and what goes with them
    /// were 15 % of an `innerText` that makes every style of a page (GitHub #2528). What the walk does between two of them is counted with them.
    series: ?script_timing.StyleWork = null,
    /// The read is of an element of such a walk whose style is not there.
    in_series: bool = false,
    /// What it reads is gone by to count: the texts, which note what a layout's pass had made so (`GeneratedText.gone_by`).
    counts: ?*generated_text.GeneratedText = null,
    /// The reads that found the prepared inputs moved and prepared again
    /// (`readerInputs`; GitHub #597): never expected, since no script runs
    /// while a reader is open. A test reads it.
    reprepares: u32 = 0,
    /// The opens that found no room for the engine's Rare state and left
    /// the reads plain (`open`). A test reads it.
    unscoped_opens: u32 = 0,
    /// Debug builds assert at each read that the prepared inputs never
    /// moved. False: the release build's fallback runs instead - only for a
    /// test of that fallback (tests/html/treeread1_read_scope_test.zig).
    assert_stable: bool = true,

    pub fn init(allocator: Allocator) TreeStyleReader {
        return .{ .allocator = allocator, .filter = .{ .allocator = allocator } };
    }

    pub fn deinit(self: *TreeStyleReader) void {
        self.endSeries();
        self.filter.deinit();
        self.lineage.deinit(self.allocator);
        invariant.assert(!self.lists_out, @src());
        self.lists.deinit();
    }

    /// Lend the reader's lists to a resolution of a read through it (R3-1):
    /// empty, with the capacity earlier reads grew, their allocator
    /// `allocator` - or false while another resolution has them (a read
    /// inside a read takes lists of its own and frees them; a same-document
    /// one is never made: `StyleEngine.enterResolution`). A reader serves
    /// one walk on one thread: the lists are never another Browser's or
    /// another thread's. The resolution moves each list in by field and
    /// back (`takeBackLists`): a list is a few words and a safety lock in
    /// ReleaseSafe, and copies of the whole struct were measurable.
    fn lendLists(self: *TreeStyleReader, allocator: Allocator) bool {
        if (self.lists_out) return false;
        // Lists another allocator grew (a reader that served another
        // document's reads) go back to it.
        if (self.lists.allocator) |kept| if (kept.ptr != allocator.ptr or kept.vtable != allocator.vtable) self.lists.deinit();
        self.lists.allocator = allocator;
        self.lists_out = true;
        return true;
    }

    /// The lent lists back from `res` and `lineage`, emptied with their
    /// capacity kept, for the next resolution.
    fn takeBackLists(self: *TreeStyleReader, res: *const Resolution, lineage: *const std.ArrayList(LineageEntry)) void {
        invariant.assert(self.lists_out, @src());
        self.lists.matched = res.matched;
        self.lists.candidates = res.candidates;
        self.lists.scope_spans = res.scope_spans;
        self.lists.activations = res.activations;
        self.lists.lineage = lineage.*;
        self.lists.clear();
        self.lists_out = false;
    }

    /// Forget what the reader knows - its prepared inputs, its lineage and
    /// its ancestor filter - and keep its lineage's buffer, for a reader
    /// that serves extent after extent (dom.layout_source's layout passes;
    /// GitHub #586): the next read prepares again, and its lineage grows
    /// into the capacity the last extent left. Not while a scope is open on
    /// it.
    pub fn reset(self: *TreeStyleReader) void {
        self.prepared = null;
        dropping.all(&self.lineage);
        self.filter.deinit();
        self.filter = .{ .allocator = self.allocator };
        self.root = .{};
        self.restyles_entered = false;
        self.pointed = null;
    }

    /// Every style read of `document`'s elements through this reader until
    /// the scope closes (GitHub #597): a walk's own reads, a
    /// pseudo-element's, `generatedPseudos`, the rendering checks, and the
    /// reads of whatever the walk calls - the host's focus and inert
    /// answers, AccName's hidden checks - with no reader of their own. A
    /// walk reads a whole tree with no change between its reads, as a
    /// browser reads its layout tree after one style update: Blink
    /// serializes the accessibility tree with the document lifecycle frozen
    /// (AXObjectCacheImpl, ScopedFreezeAXCache) and reads innerText from the
    /// layout tree after UpdateStyleAndLayout; Gecko and WebKit flush style
    /// and layout once and read frames or renderers. Crane resolves style
    /// lazily, so its walk keeps the read's inputs prepared once instead.
    ///
    /// The rules of a scope:
    /// - no script runs while it is open: it holds `document`'s realm's
    ///   teardowns (engine.holdTeardowns), whose Debug check panics at every
    ///   script entry point (Blink's ScriptForbiddenScope). In a release
    ///   build, a read that finds the tree version, the generation or the
    ///   slot version moved prepares again, with its filter and lineage
    ///   emptied (`readerInputs`);
    /// - a scope opened while another is open on the same document shares
    ///   the outer reader, and its close leaves the outer one open: the
    ///   OUTERMOST walk's reader serves the whole extent, so an inner walk
    ///   never assumes its own reader's state (its filter, its prepared
    ///   inputs, its counters) is the one in use;
    /// - `defer scope.close()` at the open, so no return path leaves one
    ///   open. No room for the engine's Rare state: an inert scope, the
    ///   reads plain (correct, unscoped), counted in `unscoped_opens`.
    pub fn open(self: *TreeStyleReader, document: *runtime.Instance) ReadScope {
        // What the walk reads is the page as it is (container_sizes.zig).
        if (hooks.engineOf(document)) |engine| if (engine.rare) |rare| if (rare.containers) |containers| {
            if (rare.tree_reads == 0) settleContainers(document, containers);
        };
        return self.openInLayout(document);
    }

    /// `open` for the reads of a layout, which are how its document comes to be
    /// laid out.
    pub fn openInLayout(self: *TreeStyleReader, document: *runtime.Instance) ReadScope {
        const engine = hooks.engineOf(document) orelse return .{ .rare = null, .hold = .{ .realm = null } };
        const rare = engine.ensureRare() catch {
            self.unscoped_opens += 1;
            return .{ .rare = null, .hold = .{ .realm = null } };
        };
        if (builtin.mode == .debug) rare.reader_opens += 1;
        if (rare.tree_reads == 0) rare.tree_reader = self;
        rare.tree_reads += 1;
        rare.has_cache.open(engine.allocator);
        // GitHub #667 (R3-2): the walk keeps each selector class name's
        // look-up in the Browser's values table, as a style update does
        // (`beginClassLookups`; attribute_values.Table.findForStyle) - one
        // look-up per name for the scope, not a hash of the name at every
        // check. Sound for the same reason: no script runs while the scope
        // is open, so no sheet or selector changes under the kept look-ups.
        // An inert scope keeps none (it holds nothing against script).
        return .{ .rare = rare, .hold = script_engine.holdTeardowns(document.ctx), .class_table = beginClassLookups(document) };
    }

    /// `computedStyle(element, null)`, resolved with the reader's filter and
    /// inputs: HELD - `defer held.release()` at once.
    pub fn computedStyle(self: *TreeStyleReader, element: *runtime.Instance) Error!?HeldStyle {
        const style = (try sizedStyle(element, null, &self.filter, self, resolvedStyleWith(element, null, &self.filter, self))) orelse return null;
        return held_style.hold(element.ctx, style);
    }

    /// GitHub #655: a walk's read of `element` through this reader, the one
    /// its open scope reads through (`ReadScope.reader`): `computedStyle`'s
    /// answer, BORROWED - copy what is needed before the next read. A read
    /// the reader answers by pointer (`readerCachedRead`) takes it here
    /// without the full read's setup - the document's engine found through
    /// its registry, the scope's reader looked up, the resolution entered
    /// and its timing armed - its inputs checked from the prepared engine and
    /// DOM counts, as `readerInputs` checks them. Anything else is the full
    /// read. Debug builds take the full read as well and fail if it answers
    /// another style or leaves another lineage (`checkReaderHit`).
    pub fn walkStyle(self: *TreeStyleReader, element: *runtime.Instance) Error!?*const ComputedStyle {
        if (self.directHit(element)) |hit| {
            self.endSeries();
            if (builtin.mode != .debug) {
                try hit.commit(self);
                return hit.entry.style;
            }
            const style = resolvedStyleWith(element, null, &self.filter, self) catch |err| return anError(err);
            const state = element_style.existingOf(element) orelse invariant.fail(@src(), "a read the reader answered has a style state");
            checkReaderHit(hit, self, if (state.cached) |*c| c else invariant.fail(@src(), "a read the reader answered has a cached style"));
            return style;
        }
        // GitHub #667 ([ruling sel667-9] R3-5): the full read, without its
        // own pointer read - the one directHit just made and failed. Where
        // directHit made none, the read prepares the reader again (its
        // lineage emptied: none could hit), or the document keeps no DOM
        // counts (rare: the full read's answer is the pointer read's, only
        // slower - the pointer read is its shortcut, checked equal in Debug
        // builds by checkReaderHit).
        return self.readInSeries(element);
    }

    /// The full read of an element of a walk, whose pointer read failed: what it makes is of the walk's series.
    fn readInSeries(self: *TreeStyleReader, element: *runtime.Instance) Error!?*const ComputedStyle {
        self.in_series = true;
        defer self.in_series = false;
        return sizedStyle(element, null, &self.filter, self, readStyle(element, null, &self.filter, self, true));
    }

    fn endSeries(self: *TreeStyleReader) callconv(hot) void {
        if (self.series == null) return;
        script_timing.endStyleOrLayoutWork(self.series);
        self.series = null;
    }

    /// The style of the pseudo-element `name` (none of a select's picker, nor a highlight) of `element`, whose own the reader was asked for
    /// last (`walkStyle`): the one that is there, where it is current, with none of a read's setup. BORROWED as `walkStyle`'s. Null where it
    /// has to be read. Debug builds read it as well, and fail if that is another one.
    pub fn walkPseudo(self: *TreeStyleReader, element: *runtime.Instance, name: []const u8) Error!?*const ComputedStyle {
        const p: *const Prepared = if (self.prepared) |*prepared| prepared else return null;
        const top = self.lineage.getLastOrNull() orelse return null;
        const state = element_style.existingOf(element) orelse return null;
        if (top.parent_state != state) return null;
        const own = if (state.cached) |*cached| cached else return null;
        const kept = state.pseudoCached(name) orelse return null;
        // (Nobody asks for one here. It is right only where those above it are: `staleHighlights`.)
        if (kept.above != 0) return null;
        const cached = &kept.cached;
        if (own.style != top.style or cached.parent_serial != own.serial) return null;
        if (cached.@"volatile" or own.@"volatile" or !cached.validFor(p.key, false)) return null;
        const effects = if (element.ctx == p.document.ctx) animations.effect_stack.readerOn(p.registry) else animations.effect_stack.reader(element);
        if (cached.animations != effects.component(element, name)) return null;
        // The style of its `::before`, made since its own was asked for, may have begun a transition: its own is an old one then, if it has a transition too.
        if (own.animations != 0 and own.animations != effects.component(element, null)) return null;
        const style = cached.style;
        if (builtin.mode == .debug) {
            if (p.engine.rare) |rare| rare.reader_fast_reads += 1;
            const full = resolvedStyleWith(element, name, &self.filter, self) catch |err| return anError(err);
            if (full != style) invariant.fail(@src(), "the reader's pointer read of a pseudo-element answered a style the full resolution did not");
        }
        return style;
    }

    /// The style of the pseudo-element `name` of `element`, whose own the reader was asked for last: `walkPseudo`'s, or else read. BORROWED as
    /// theirs. Null for one that has none, or none yet (`readUnsized`).
    pub fn pseudoStyle(self: *TreeStyleReader, element: *runtime.Instance, name: []const u8) Error!?*const ComputedStyle {
        if (try self.walkPseudo(element, name)) |there| return there;
        return sizedStyle(element, name, &self.filter, self, resolvedStyleWith(element, name, &self.filter, self));
    }

    /// GitHub #669: `walkStyle` of `element` - its node `node` - for a walk
    /// that knows its flat-tree parent: `parent`, the element it read last
    /// before descending, at lineage entry `k` (`lastEntry` after that
    /// read). `parent` is the DOM parent of a child of no shadow host, the
    /// walk's own descent; the read then needs no flat-parent step, no
    /// lineage search and no node lookup, and the node is a connected one
    /// of the scope's document (Debug builds check all three). Anything else
    /// - `k` no longer `parent`'s entry (a read of another lineage in
    /// between), a miss - is `walkStyle`.
    pub fn walkChild(self: *TreeStyleReader, element: *runtime.Instance, node: *NodeBase, parent: *NodeBase, k: usize) Error!?*const ComputedStyle {
        switch (self.directChildRead(element, node, parent, k)) {
            .hit => |hit| {
                self.endSeries();
                if (builtin.mode != .debug) {
                    try hit.commit(self);
                    return hit.entry.style;
                }
                const style = resolvedStyleWith(element, null, &self.filter, self) catch |err| return anError(err);
                const state = element_style.existingOf(element) orelse invariant.fail(@src(), "a read the reader answered has a style state");
                checkReaderHit(hit, self, if (state.cached) |*c| c else invariant.fail(@src(), "a read the reader answered has a cached style"));
                return style;
            },
            // GitHub #667 ([ruling sel667-9] R3-5): the element's cache
            // failed the check at `k`, its flat parent's entry - the one entry
            // `parent` has, so walkStyle's directHit and the full read's own
            // pointer read would make the same check and fail it again (three
            // checks an element of a restyle walk). The full read, without
            // them.
            .missed => return self.readInSeries(element),
            .unchecked => return self.walkStyle(element),
        }
    }

    /// GitHub #669 B1: a walk of the subtree of `element`, whose node is
    /// `root`, begins: the root's style is read first, which prepares the
    /// reader. Proven when the document's proof holds `root` as a walk's
    /// under the inputs' stamp now.
    ///
    /// What the reads read outside the document is taken before that read,
    /// as a lone read takes it (`readStyle`), for a later walk that prepares
    /// nothing to compare (`provenWalk`; GitHub #598). A reader prepared
    /// earlier - a walk inside another's scope - may have read another
    /// environment: such a walk takes a proof and leaves none.
    pub fn beginWalk(self: *TreeStyleReader, element: *runtime.Instance, root: *NodeBase) Error!Walk {
        const fresh = self.prepared == null;
        if (fresh) self.takeEnvironment(element, root);
        _ = try self.walkStyle(element);
        const now = self.stamp() orelse return .{ .root = root };
        var walk: Walk = .{ .root = root, .serial = if (fresh) now.style_serial else null };
        const rare = self.prepared.?.engine.rare orelse return walk;
        const proof = rare.read_proof orelse return walk;
        const holds = if (fresh) proof.check(now) else if (proof.stamp) |*kept| kept.eql(now) else false;
        if (holds) if (element_style.existingOfNode(root)) |state| if (proof.slotOf(state)) |slot| {
            walk.proven = proof.walks[slot] != .none;
        };
        if (builtin.mode == .debug and walk.proven) rare.proven_walks += 1;
        return walk;
    }

    /// `ReadProof.takeEnvironment` for a walk from `element`, the proof made
    /// first for one whose style is cached: its document's styles are read
    /// again.
    fn takeEnvironment(self: *TreeStyleReader, element: *runtime.Instance, root: *NodeBase) void {
        _ = self;
        const document = (if (root.documentIsLive()) root.documentInstance() else null) orelse return;
        const engine = hooks.engineOf(document) orelse return;
        const made = if (engine.rare) |rare| rare.read_proof else null;
        const proof = made orelse new: {
            const state = element_style.existingOf(element) orelse return;
            if (state.cached == null) return;
            break :new engine.ensureReadProof() catch return;
        };
        proof.takeEnvironment(document);
    }

    /// The walk ends: when no style was resolved across it - every read
    /// came from a cache that held - the document's proof holds `walk.root`
    /// as a walk's, and this answers true. `alone`: the walk asked for its
    /// elements' styles and nothing else, so a later one needs no reader.
    pub fn endWalk(self: *TreeStyleReader, walk: Walk, alone: bool) bool {
        const started = walk.serial orelse return false;
        const now = self.stamp() orelse return false;
        if (now.style_serial != started) return false;
        const rare = self.prepared.?.engine.rare orelse return false;
        const proof = rare.read_proof orelse return false;
        const kept = if (proof.stamp) |*s| s else return false;
        if (!kept.eql(now)) return false;
        if (builtin.mode == .debug and !walk.proven) rare.proofs_made += 1;
        proof.proveWalk(element_style.existingOfNode(walk.root) orelse return false, alone);
        return true;
    }

    /// A proven walk's read of `element` (`node`): its cached style, by
    /// pointer. Debug builds validate it in full and fail naming the check
    /// its cache fails, then take the full read and check the two agree.
    pub inline fn provenStyle(self: *TreeStyleReader, element: *runtime.Instance, node: *NodeBase) Error!?*const ComputedStyle {
        const state = element_style.existingOfNode(node) orelse return self.walkStyle(element);
        const style = if (state.cached) |*c| c.style else return self.walkStyle(element);
        if (builtin.mode == .debug) {
            if (explainInvalid(&self.prepared.?, element, node)) |check| switch (check) {
                inline else => |c| invariant.fail(@src(), "a proven read's cache fails its check " ++ @tagName(c) ++ ": the walk proof misses an input (engine.coveredBy)"),
            };
            const full = (try self.walkStyle(element)) orelse invariant.fail(@src(), "a proven read has a style the full read does not");
            if (full != style) invariant.fail(@src(), "a proven read answered another style than the full read");
        }
        return style;
    }

    /// What rendered text asks of `provenStyle`, whose record is at hand (`readTextFacts`).
    pub fn provenTextFacts(self: *TreeStyleReader, element: *runtime.Instance, node: *NodeBase) callconv(hot) Error!?TextFacts {
        return readTextFacts(node, (try self.provenStyle(element, node)) orelse return null);
    }

    /// The inputs' stamp now, when the reader is prepared and its prepared
    /// inputs still hold (`directHit`'s checks); null else.
    fn stamp(self: *const TreeStyleReader) ?ProofStamp {
        const p: *const Prepared = if (self.prepared) |*prepared| prepared else return null;
        const registry = p.registry orelse return null;
        const counts = p.counts orelse return null;
        const dom_version = counts.version.tree;
        if (dom_version != p.dom_version or p.engine.styleTreeVersionFrom(dom_version) != p.key.tree_version or
            preparedGeneration(p) != p.key.generation or p.engine.slotVersion() != p.key.slot_version) return null;
        return .{
            .dom_version = p.engine.readTreeVersionFrom(dom_version),
            .key = p.key,
            .focused = p.focused_element,
            .focus_matches = if (p.focused_element) |focused| areaHasFocus(p.engine, focused, &p.key) else false,
            .state_changes = p.engine.stateMoves(),
            .rules_epoch = if (p.engine.rare) |rare| rare.rules_epoch else 0,
            .style_serial = registry.style_serial,
            .values_revision = registry.values_revision,
            .animations = registry.animations.items.len,
        };
    }

    /// The lineage entry of the element read last (`walkChild`'s `k` for its
    /// children), or null when nothing was read.
    pub fn lastEntry(self: *const TreeStyleReader) ?usize {
        return if (self.lineage.items.len == 0) null else self.lineage.items.len - 1;
    }

    /// `directHit` for `walkChild`: the same inputs checked, below entry `k`.
    /// `directChildRead`'s answer: the pointer read's hit, its check that
    /// failed, or no check made (a reader not prepared, `k` not `parent`'s
    /// entry, the prepared inputs moved).
    const ChildRead = union(enum) { hit: ReaderHit, missed, unchecked };

    fn directChildRead(self: *const TreeStyleReader, element: *runtime.Instance, node: *NodeBase, parent: *NodeBase, k: usize) ChildRead {
        const p: *const Prepared = if (self.prepared) |*prepared| prepared else return .unchecked;
        if (k >= self.lineage.items.len or self.lineage.items[k].node != parent) return .unchecked;
        if (builtin.mode == .debug) {
            // What the walk vouches for, which directHit asks.
            invariant.assert(instance_bridge.getNodeBase(element) == node, @src());
            invariant.assert(node.node_type == NodeBase.ELEMENT_NODE and node.is_connected and node.documentInstance() == p.document and node.documentIsLive(), @src());
            var slotted = false;
            const flat = flatParent(node, &slotted);
            invariant.assert(flat == .element and flat.element == parent, @src());
        }
        const counts = p.counts orelse return .unchecked;
        const dom_version = counts.version.tree;
        if (dom_version != p.dom_version or p.engine.styleTreeVersionFrom(dom_version) != p.key.tree_version or
            preparedGeneration(p) != p.key.generation or p.engine.slotVersion() != p.key.slot_version) return .unchecked;
        return if (readerCachedReadAt(self, p, element, node, k)) |hit| .{ .hit = hit } else .missed;
    }

    /// `walkStyle`'s pointer read, when it applies: a prepared reader whose
    /// inputs still hold - the DOM tree version, the style tree version, the
    /// generation and the slot version `readerInputs` compares, read from
    /// the prepared engine and counts - and an element of its document.
    fn directHit(self: *const TreeStyleReader, element: *runtime.Instance) ?ReaderHit {
        const p: *const Prepared = if (self.prepared) |*prepared| prepared else return null;
        const node = instance_bridge.getNodeBase(element) orelse return null;
        if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return null;
        if (node.documentInstance() != p.document or !node.documentIsLive()) return null;
        const counts = p.counts orelse return null;
        const dom_version = counts.version.tree;
        if (dom_version != p.dom_version or p.engine.styleTreeVersionFrom(dom_version) != p.key.tree_version or
            preparedGeneration(p) != p.key.generation or p.engine.slotVersion() != p.key.slot_version) return null;
        var is_below = false;
        return readerCachedRead(self, p, element, node, &is_below);
    }

    /// `isBeingRenderedOrDelegating(element)`, its style read through the
    /// reader - and true of what only a closed details keeps from view: the
    /// reader's walks write a page down for someone who cannot open one, and
    /// the text of its contents is in what they write.
    pub fn isBeingRenderedOrDelegating(self: *TreeStyleReader, element: *runtime.Instance) Error!bool {
        return renderedInFlatTreeWith(null, self, element, .{ .delegates = true, .skipped = .open });
    }

    /// `isBeingRendered(element)` in the same way.
    pub fn isBeingRendered(self: *TreeStyleReader, element: *runtime.Instance) Error!bool {
        return renderedInFlatTreeWith(null, self, element, .{ .skipped = .open });
    }

    /// The index in `lineage` of `node`, searched from the deepest entry.
    fn indexOf(self: *const TreeStyleReader, node: *NodeBase) ?usize {
        var k = self.lineage.items.len;
        while (k > 0) {
            k -= 1;
            if (self.lineage.items[k].node == node) return k;
        }
        return null;
    }

    /// Whether the resolution may start below lineage entry `k`: it still
    /// holds the style it held when the reader walked it, and neither it nor
    /// anything above it is volatile or a select's picker parent.
    fn reusable(self: *const TreeStyleReader, k: usize) bool {
        const entry = self.lineage.items[k];
        if (!entry.reusable) return false;
        // The entry's own style state: the state after an element is its
        // own (`parent_state`; a drop-down select's entry, whose children
        // read its picker, is never reusable), and no element is freed
        // under a reader whose inputs hold (GitHub #655: the element's
        // registry was asked for it on every read).
        const state = entry.parent_state orelse return false;
        const cached = state.cached orelse return false;
        return cached.style == entry.style and cached.serial == entry.serial;
    }
};

/// An open TreeStyleReader scope (`TreeStyleReader.open`): `close` it once.
pub const ReadScope = struct {
    /// The document's engine's Rare state, or null for an inert scope.
    rare: ?*StyleEngine.Rare,
    hold: script_engine.TeardownHold,
    /// The values table whose class look-ups the scope keeps (R3-2;
    /// `beginClassLookups`), ended at the close; null for an inert scope or
    /// a Browser with no values table yet.
    class_table: ?*attribute_values.Table = null,

    /// The reader every read of the scope's document goes through while it
    /// is open - the outermost walk's, which a nested scope shares - for a
    /// walk that reads through it directly (`TreeStyleReader.walkStyle`).
    /// Null for an inert scope.
    pub fn reader(self: ReadScope) ?*TreeStyleReader {
        const rare = self.rare orelse return null;
        return rare.tree_reader;
    }

    pub fn close(self: ReadScope) void {
        if (self.rare) |rare| {
            if (rare.tree_reader) |r| r.endSeries();
            rare.tree_reads -= 1;
            if (rare.tree_reads == 0) rare.tree_reader = null;
            rare.has_cache.close();
        }
        endClassLookups(self.class_table);
        self.hold.release();
    }
};

/// The inputs a read resolves with that no read changes (TreeStyleReader;
/// `prepare`, the prologue of every read).
const Prepared = struct {
    document: *runtime.Instance,
    active: *Active,
    key: Key,
    /// The document's DOM tree version when prepared (refcount.treeVersion):
    /// it moves on every change to the tree, an attribute or a text - the
    /// key's style tree version does not move for a change the style
    /// invalidation handled (an ancestor's class), under which a reader's
    /// lineage and filter would be stale (GitHub #597).
    dom_version: u64,
    focused_element: ?*runtime.Instance,
    preferred_color_scheme: css.color_scheme.Scheme,
    page_color_scheme: css.color_scheme.Scheme,
    registered: ?*css.registered_properties.Snapshot,
    /// The document's engine and DOM counts (GitHub #655), for a walk's
    /// direct read (TreeStyleReader.walkStyle): read only while the scope the
    /// reader serves is open, where the document lives and nothing moves.
    engine: *StyleEngine,
    counts: ?*refcount.DocumentCounts,
    /// The animation registry of the document's realm (GitHub #669), for a
    /// walk's direct read: its generation's serial epoch
    /// (effect_stack.beginStyleReadOn) and its elements' animation
    /// components (effect_stack.readerOn), read from the live registry at
    /// every read - only the lookup, through the realm's tab, is done once.
    /// The registry is the realm's for the document's life.
    registry: ?*animations.registry.Registry,
    /// The document's top-layer state (dom.top_layer), found once per
    /// prepare (GitHub #667, [ruling sel667-9] R3-5): a top-layer change
    /// moves the generation (`StyleEngine.observeTopLayer`), so it never
    /// changes under prepared inputs that still hold.
    top_layer: ?*top_layer_mod.State = null,

    /// Whether the document is laid out, and its layout told of its changes (refcount.layoutWatched).
    fn isLaidOut(self: *const Prepared) callconv(hot) bool {
        return if (self.counts) |counts| counts.version.layout_watch else false;
    }
};

/// A lineage entry a reader walked, and the resolution's state after it -
/// what the next entry down inherits from.
const LineageState = struct {
    node: *NodeBase,
    /// The entry's cached style and serial when it was walked.
    style: *const ComputedStyle,
    serial: u32,
    /// No volatile style at or above it, and no drop-down select.
    reusable: bool,
    parent_style: ?*const ComputedStyle,
    parent_after_change: ?*const ComputedStyle,
    parent_volatile: bool,
    parent_serial: u32,
    parent_base_serial: u32,
    parent_rendered: element_style.Rendered,
    parent_state: ?*ElementStyle,
    /// It is a size container, or in one, where a style of the document asks how
    /// large those are: for a script's reads (`LoneRun`), a walk's have them laid
    /// out before it.
    in_container: bool = false,
    /// An update came to it, and it is shown and was not before: the layout makes
    /// what is in it with it (`told_alone`).
    came: bool = false,
    /// The entry's path in the reader's memo, once an element below it asked
    /// (`memoPath`), and the root of its tree.
    path: match_sharing.Path = match_sharing.unknown,
    root: ?*NodeBase = null,
};

/// The root element's metrics root-relative lengths read (Values 4 6.1.1).
const RootMetrics = struct {
    font_size: f64 = 16,
    line_height: ?f64 = null,
    vertical: bool = false,
    upright: bool = false,

    fn of(root: *const ComputedStyle) RootMetrics {
        const size = root.get(.font_size).length.value;
        const mode = root.keyword(.writing_mode);
        return .{
            .font_size = size,
            .line_height = switch (root.get(.line_height)) {
                .length => |length| length.value,
                .number => |number| number * size,
                else => null,
            },
            .vertical = mode == .vertical_rl or mode == .vertical_lr,
            .upright = root.keyword(.text_orientation) == .upright,
        };
    }
};

/// The style `computedStyle` holds, resolved now (and the style change
/// events it is starting), kept by no one: for a read that needs the style
/// resolved and nothing of it - getAnimations()'s and commitStyles()'s
/// "pending style changes" (Web Animations 1).
pub fn resolveStyle(element: *runtime.Instance, pseudo: ?[]const u8) Error!void {
    _ = try resolvedStyle(element, pseudo);
}

/// The base style of `element` (or of its pseudo-element `pseudo`) - its
/// style without the animation and transition origins - resolved now, held
/// as `computedStyle` holds: getKeyframes()'s implicit values (CSS
/// Animations 2's CSSAnimation keyframes). The computed style itself when
/// no effect applies.
pub fn baseStyle(element: *runtime.Instance, pseudo: ?[]const u8) Error!?HeldStyle {
    const style = (try resolvedStyle(element, pseudo)) orelse return null;
    const state = element_style.existingOf(element) orelse return held_style.hold(element.ctx, style);
    const cached: *const element_style.Cached = if (pseudo) |p| &(state.pseudoCached(p) orelse return held_style.hold(element.ctx, style)).cached else &(state.cached orelse return held_style.hold(element.ctx, style));
    return held_style.hold(element.ctx, cached.base orelse cached.style);
}

/// The computed style of `element` (or of its pseudo-element), resolved now
/// if its cached one is not valid. BORROWED, and only until the next style
/// read of the element or of anything in its flat tree - a volatile style
/// (and everything below one) is resolved again, and the cached one
/// released, on every read. Private to this file: everything else reads
/// through `computedStyle`, which holds it (lane cs1).
fn resolvedStyle(element: *runtime.Instance, pseudo: ?[]const u8) Error!?*const ComputedStyle {
    return sizedStyle(element, pseudo, null, null, resolvedStyleWith(element, pseudo, null, null));
}

/// `read`, a read of the style of `element` through `reader` (null: a lone one,
/// or one that an open scope serves): made again where it asked for the size of
/// a container that nobody knew.
inline fn sizedStyle(element: *runtime.Instance, pseudo: ?[]const u8, walk: ?*ancestor_filter.Walk, reader: ?*TreeStyleReader, read: ResolveError!?*const ComputedStyle) Error!?*const ComputedStyle {
    return read catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unsized => readUnsized(element, pseudo, walk, reader),
    };
}

/// The document is laid out, and the style read again, whose containers have a
/// size now or no box. A layout's own read has no style for it: it is told of it
/// again (`layoutSaid`, `layoutEnds`).
noinline fn readUnsized(element: *runtime.Instance, pseudo: ?[]const u8, walk: ?*ancestor_filter.Walk, reader: ?*TreeStyleReader) Error!?*const ComputedStyle {
    @branchHint(.cold);
    const document = (instance_bridge.getNodeBase(element) orelse return null).documentInstance() orelse return null;
    const engine = hooks.engineOf(document) orelse return null;
    const rare = engine.rare orelse return null;
    const containers = rare.containers orelse return null;
    if (if (reader orelse rare.tree_reader) |r| r.recalculation != null else false) {
        if (containers.outdated) return null;
        const layout = @import("../layout_source.zig");
        // (One that no layout has a number for is told of with its element.)
        const box: layout.Pseudo = if (pseudo) |p| layout.pseudoNamed(p) else .none;
        try containers.waiting.append(engine.allocator, layout.idOf(element, box));
        return null;
    }
    settleContainers(document, containers);
    // As far as there is a layout of it.
    const settling = containers.settling;
    containers.settling = true;
    defer containers.settling = settling;
    return resolvedStyleWith(element, pseudo, walk, reader) catch |err| return anError(err);
}

/// An error of a read whose containers have their sizes.
fn anError(err: ResolveError) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // Not one that a style can meet twice.
        error.Unsized => {
            if (builtin.mode == .debug) invariant.fail(@src(), "a style asked for a container's size that a layout did not say");
            return error.OutOfMemory;
        },
    };
}

/// Whether the layout of `document` is not current, and styles of it depend on how
/// large its size containers are. One of an element that is in no such container is
/// read all the same (`readStyleIn`), as in Blink, whose ElementLayoutUpgrade asks
/// for a layout where the element or an ancestor of it is a container
/// (core/css/layout_upgrade.h).
fn containersMove(rare: *StyleEngine.Rare, document: *runtime.Instance) bool {
    const containers = rare.containers orelse return false;
    return !containers.settling and !hooks.layoutOf(document, .is_current);
}

/// Make the layout of `document` current, which says how large its size containers
/// are (`layoutSaid`).
fn settleContainers(document: *runtime.Instance, containers: *container_sizes.Containers) void {
    if (containers.settling) return;
    containers.settling = true;
    defer containers.settling = false;
    _ = hooks.layoutOf(document, .make_current);
}

/// Whether the styles of `document` ask how large its size containers are: its
/// layout is told then which boxes are some (LayoutStyle.size_container).
pub fn asksForContainers(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const rare = engine.rare orelse return false;
    return rare.containers != null;
}

/// The open layout of `document` says that the content box of `element`, whose number
/// it is, is `size` now, or that it has none (null): the styles in it that asked for
/// it are stale where they may be others, and the layout reads those that waited.
/// `zoom`: how many px of the page one of `size` is.
pub fn layoutSaid(document: *runtime.Instance, element: *runtime.Instance, id: u64, size: ?container_sizes.Size, zoom: f64) Error!void {
    const engine = hooks.engineOf(document) orelse return;
    const rare = engine.rare orelse return;
    const containers = rare.containers orelse return;
    const is_first = size != null and !containers.records.contains(id);
    const moved = try containers.told(engine.allocator, id, size, zoom);
    if (containers.unkept and (moved or is_first)) {
        containers.unkept = false;
        containers.outdated = true;
    }
    const node = instance_bridge.getNodeBase(element) orelse return;
    if (moved and node.is_connected) if (try invalidation.containerSized(engine.allocator, node, instance_bridge.getNodeBase(document) orelse return)) {
        // Styles that the reader found valid on its way are not.
        if (rare.tree_reader) |reader| dropping.all(&reader.lineage);
        engine.stateChangeHandled(document);
    };
    reportWaiting(document, containers);
}

/// The document of an element that is gone from it: its box is, and nothing asks.
pub fn containerWent(document: *runtime.Instance, id: u64) void {
    const engine = hooks.engineOf(document) orelse return;
    const rare = engine.rare orelse return;
    const containers = rare.containers orelse return;
    _ = containers.told(engine.allocator, id, null, 1) catch false;
}

/// A `zoom` moved in `document` (`container_sizes.Containers.zoom_moved`).
pub fn containersZoomed(document: *runtime.Instance) void {
    const engine = hooks.engineOf(document) orelse return;
    const rare = engine.rare orelse return;
    if (rare.containers) |containers| containers.zoom_moved = true;
}

/// The size containers of `document`, once after its `zoom` moved; null else.
pub fn takeZoomedContainers(document: *runtime.Instance) ?*std.AutoArrayHashMapUnmanaged(u64, container_sizes.Record) {
    const engine = hooks.engineOf(document) orelse return null;
    const rare = engine.rare orelse return null;
    const containers = rare.containers orelse return null;
    if (!containers.zoom_moved) return null;
    containers.zoom_moved = false;
    return &containers.records;
}

/// What the open layout of `document`, which has nothing else to read, has left
/// (protocol 6.9 LayoutSource.passEnds).
pub fn layoutEnds(document: *runtime.Instance) @import("platform").LayoutRest {
    const engine = hooks.engineOf(document) orelse return .nothing;
    const rare = engine.rare orelse return .nothing;
    const containers = rare.containers orelse return .nothing;
    if (containers.outdated) {
        containers.outdated = false;
        return .whole;
    }
    if (containers.waiting.items.len == 0) return .nothing;
    containers.last = true;
    reportWaiting(document, containers);
    return .reported;
}

/// The layout of `document` is over.
pub fn layoutEnded(document: *runtime.Instance) void {
    const engine = hooks.engineOf(document) orelse return;
    const rare = engine.rare orelse return;
    const containers = rare.containers orelse return;
    dropping.all(&containers.waiting);
    containers.last = false;
    containers.outdated = false;
}

/// Tell the layout of the styles that it asked for too early: it asks again.
fn reportWaiting(document: *runtime.Instance, containers: *container_sizes.Containers) void {
    const layout = @import("../layout_source.zig");
    const document_node = instance_bridge.getNodeBase(document) orelse return;
    while (containers.waiting.pop()) |id| {
        const resolved = layout.resolve(document, id) orelse continue;
        // A pseudo-element's is its element's; or, where the element is the
        // container that decides it, one of what is in that.
        var in_it = false;
        if (resolved.pseudo != .none) if (element_style.existingOf(resolved.node)) |state| {
            state.layout.markPseudo(layout.pseudoName(resolved.pseudo));
            if (state.cached) |cached| in_it = css.container_values.sizeType(cached.style.get(.container_type)) != null;
        };
        layout.changedIn(document_node, resolved.node, if (in_it) .inherited else .style);
    }
}

/// The inputs of a read of `document`'s styles, found before its lineage is
/// walked: the active sheets (rebuilt if anything they depend on moved),
/// the page color scheme, the singleton states, the cache key and the
/// registered properties (resolvedStyleWith; TreeStyleReader keeps them).
/// Written to `into`, whole or not at all, and read there: the record is
/// 200 bytes, and the two copies of it a read made cost each element a
/// restyle resolved 110 instructions (GitHub #598).
fn prepare(engine: *StyleEngine, document: *runtime.Instance, into: *?Prepared) Error!*const Prepared {
    if (builtin.mode == .debug) if (engine.rare) |rare| {
        rare.prepares += 1;
    };
    var active = try engine.ensureActive(document);
    if (active.quirks) if (instance_bridge.getNodeBase(document)) |node| if (node.documentBits().table_seen) {
        const rare = try engine.ensureRare();
        rare.has_quirk_table = true;
        if (!rare.asks_body) {
            try settleTableColor(engine, rare, document);
            active = try engine.ensureActive(document);
        }
    };
    // HTML 4.2.5.1's re-run, when a meta element's own steps asked for it, and
    // the link colors of 15.3.2, when a body's did.
    // A changed answer moves the generation every cached style is keyed
    // on: the meta's post-connection steps run after the whole batch was
    // inserted, so a style read in between (a script earlier in the same
    // fragment) has cached styles under the tree version that is still
    // current.
    if (engine.page_colors_dirty) {
        const found = try pageColorSchemes(engine.allocator, document);
        const links = dimension_hints.linkColors(document);
        // (Only a document whose body names one has them.)
        if (links.any()) _ = try engine.ensureRare();
        engine.page_colors_dirty = false;
        if (!found.eql(engine.page_color_schemes) or !links.eql(engine.linkColors())) {
            engine.page_color_schemes = found;
            if (engine.rare) |rare| rare.link_colors = links;
            engine.moveGeneration(.color_schemes);
        }
    }
    // What the animations of its drawings declare moves the generation too: the
    // first svg element that a walk came to found it out, in the middle of it.
    if (engine.drawings != .still) engine.drawings = if (smil_animations.settle(document)) .animated else .still;
    const singletons = singletonState(engine, document);
    // The realm's animation registry, found once (GitHub #669): the key's
    // serial epoch reads it, and so does every direct read the reader makes
    // (`preparedGeneration`, `preparedComponent`). Every read prepares
    // again outside a walk; a second lookup here was 3% of a loop of focus().
    const registry = animations.registry.of(document.ctx);
    const generation = engine.generation +% animations.effect_stack.beginStyleReadOn(registry);
    const key: Key = .{ .tree_version = engine.styleTreeVersion(document), .generation = generation, .slot_version = engine.slotVersion(), .singletons = singletons.key };
    // CSS Color Adjustment 1 2.1: "the page color scheme is determined by
    // finding the used color scheme, given the preferred color scheme and
    // the page's supported color schemes". The preference is the host's, as
    // prefers-color-scheme reads it; a change to it moves the media values,
    // and with them the generation every cached style is keyed on.
    const preferred: css.color_scheme.Scheme = if (active.media.prefers_color_scheme == .dark) .dark else .light;
    // The registrations of the sheets just checked: one check a read.
    const registered = try engine.registeredSnapshot(active);
    into.* = .{
        .document = document,
        .active = active,
        .key = key,
        .dom_version = refcount.treeVersion(document) orelse 0,
        .focused_element = singletons.focused,
        .preferred_color_scheme = preferred,
        .page_color_scheme = css.color_scheme.used(engine.page_color_schemes, preferred),
        .registered = registered,
        .engine = engine,
        .counts = refcount.documentCounts(document),
        .registry = registry,
        .top_layer = top_layer_mod.ofDocument(document, false) catch null,
    };
    return &into.*.?;
}

/// Quirks Mode 3.12, "The tables inherit color from body quirk": the color of a table that no rule says one of is the used one of "the document's body element", wherever the table is, and the initial
/// one where there is no body. (Chrome 160 has it as a declaration of the browser's own sheet, `-internal-quirk-inherit`, Firefox 162 as `-moz-inherit-from-body-quirk`; here it stands with the hints of
/// HTML's attributes, which come after that sheet and before every rule of the page's.)
///
/// Asked before a read begins, for the body need not be above a table. Another color moves the generation, as other colors for links do.
noinline fn settleTableColor(engine: *StyleEngine, rare: *StyleEngine.Rare, document: *runtime.Instance) Error!void {
    rare.asks_body = true;
    defer rare.asks_body = false;
    // The read that this one is made for has asked for nothing yet, and goes through no reader of a walk.
    const resolving, const reader = .{ engine.resolving, rare.tree_reader };
    engine.resolving = false;
    rare.tree_reader = null;
    defer engine.resolving, rare.tree_reader = .{ resolving, reader };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(engine.allocator);
    if (dimension_hints.bodyOf(document)) |body| if (try resolvedStyle(body, null)) |style| try style.serializeResolved(.color, &text, engine.allocator);
    if (text.items.len == 0) try text.appendSlice(engine.allocator, "initial");
    if (rare.table_color != null and std.mem.eql(u8, text.items, rare.table_color_text.items)) return;
    var block: css.declarations.DeclarationBlock = .init(engine.allocator);
    errdefer block.deinit();
    _ = try block.setProperty(.{ .allocator = engine.allocator }, "color", text.items, "");
    if (rare.table_color) |*old| old.deinit();
    rare.table_color = block;
    std.mem.swap(std.ArrayList(u8), &rare.table_color_text, &text);
    engine.moveGeneration(.color_schemes);
}

/// A reader's prepared inputs for a read of `document`, when they still
/// hold: the same document, and the DOM tree version, style tree version,
/// generation and slot version they were taken at (Debug asserts that those
/// never moved under a reader). Null: prepare again.
fn readerInputs(engine: *StyleEngine, document: *runtime.Instance, reader: *TreeStyleReader) ?*const Prepared {
    const p: *const Prepared = if (reader.prepared) |*prepared| prepared else return null;
    if (p.document != document) return null;
    // One lookup of the document's counts for both tree versions (GitHub
    // #655: every read made two).
    const dom_version = refcount.treeVersion(document) orelse 0;
    const same = dom_version == p.dom_version and engine.styleTreeVersionFrom(dom_version) == p.key.tree_version and
        readGeneration(engine, document) == p.key.generation and engine.slotVersion() == p.key.slot_version;
    if (builtin.mode == .debug and reader.assert_stable) invariant.assert(same, @src());
    if (same) return p;
    // Never expected: said, so a dump that prepared again shows on stderr,
    // and counted.
    reader_log.warn("a style reader's inputs moved between two reads: prepared again", .{});
    reader.reprepares += 1;
    return null;
}

const reader_log = std.log.scoped(.style_reader);

/// How the one call on each element's way is made of a function that has another caller too: LLVM has it in line or not by how large the caller is, and
/// 100 lines more in that had this one, and what is in it, called out of line (15% more instructions for a page's first theme; GitHub #1983).
const in_line: std.builtin.CallModifier = if (builtin.mode == .debug) .auto else .always_inline;

/// resolvedStyleIn, through a TreeStyleReader's prepared inputs and the
/// lineage it last walked when `reader` is given.
fn resolvedStyleWith(element: *runtime.Instance, pseudo: ?[]const u8, given_walk: ?*ancestor_filter.Walk, given_reader: ?*TreeStyleReader) ResolveError!?*const ComputedStyle {
    return readStyle(element, pseudo, given_walk, given_reader, false);
}

/// `resolvedStyleWith`, its reader's pointer read skipped when
/// `pointer_tried`: the walk made it already for this element and it
/// failed, or cannot hit (TreeStyleReader.walkStyle, walkChild; GitHub #667,
/// [ruling sel667-9] R3-5).
fn readStyle(element: *runtime.Instance, pseudo: ?[]const u8, given_walk: ?*ancestor_filter.Walk, given_reader: ?*TreeStyleReader, pointer_tried: bool) ResolveError!?*const ComputedStyle {
    // The lineage's buffer, and nothing else: ReleaseSafe writes 0xAA over
    // an `undefined` buffer where it is declared - 512 bytes at every element
    // a walk resolved, whose reader lends it a list and leaves the buffer
    // unread (GitHub #598). Runtime safety is off for this declaration only -
    // the user's approval, 2026-11-06 18:04 UTC ("ok to turn off
    // ReleaseSafe's safety around the buffer"): readStyleIn, which uses it,
    // keeps every check (@setRuntimeSafety is lexically scoped).
    @setRuntimeSafety(false);
    var lineage_buffer: [inline_lineage]LineageEntry = undefined;
    return readStyleIn(&lineage_buffer, element, pseudo, given_walk, given_reader, pointer_tried);
}

/// `readStyle`, a read with no lender's lists keeping its first lineage
/// entries in `lineage_buffer`.
fn readStyleIn(lineage_buffer: *[inline_lineage]LineageEntry, element: *runtime.Instance, pseudo: ?[]const u8, given_walk: ?*ancestor_filter.Walk, given_reader: ?*TreeStyleReader, pointer_tried: bool) ResolveError!?*const ComputedStyle {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return null;
    // The element's node document, from its own node word (Node's
    // ownerDocument answers the same for an element, through its impl's
    // registry lookup: GitHub #655, about 200 instructions a read). A
    // document freed under the node names none.
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return null;
    const engine = hooks.engineOf(document) orelse return null;
    // GitHub #597: a read with no walk and no reader of its own, inside a
    // whole-tree walk's scope (TreeStyleReader.open), reads through the
    // walk's reader and its filter. The style update's own walk passes its
    // filter and its reader (UpdateWalk; GitHub #586): the filter, made for
    // the element it visits, filters that element alone (`ancestor_walk`
    // below), and the lineage above it is matched unfiltered.
    const scoped: ?*TreeStyleReader = if (given_walk == null and given_reader == null) (if (engine.rare) |rare| rare.tree_reader else null) else null;
    if (builtin.mode == .debug) if (engine.rare) |rare| {
        rare.style_reads += 1;
    };
    var reader = given_reader orelse scoped;
    const walk = if (scoped) |r| &r.filter else given_walk;
    const by_itself = reader == null and walk == null;
    const lone = pseudo == null and by_itself;
    // Whether a size container may be larger or smaller than anybody knows
    // (container_sizes.zig): what is in one waits for the layout then, below. A
    // walk's reads were preceded by one.
    const unsettled = by_itself and if (engine.rare) |rare| containersMove(rare, document) else false;
    // Whether the read finds out if its element is in a size container, where any
    // style asks how large those are (`ReadProof.in_containers`).
    const contained_asks = by_itself and engine.rare != null and engine.rare.?.containers != null;
    // GitHub #598: what this read reads outside its document, taken before
    // it prepares - so a proof says no less than what was prepared - unless
    // the kept one still holds. Not before the document has a proof: a page
    // that writes between its reads never has one.
    const read_proof: ?*ReadProof = if (lone) (if (engine.rare) |rare| rare.read_proof else null) else null;
    if (read_proof) |proof| proof.takeEnvironment(document);
    // Long Animation Frames §3.2.3: a read that recalculates a style is a
    // style recalculation of its document - "begin style recalculation" and
    // "end style recalculation" - counted, while a script is pending, as
    // that script's forced style duration. Begun at the first element the
    // read resolves (below), not for a read every cache answers: Blink
    // probes only a style update that runs (Document::UpdateStyleAndLayoutTree
    // with style dirty). Ended when the read returns.
    var forced: ?script_timing.StyleWork = null;
    defer script_timing.endStyleOrLayoutWork(forced);
    engine.enterResolution();
    defer engine.resolving = false;
    // The reader's inputs where it keeps them, or this read's own.
    var own_inputs: ?Prepared = null;
    const prepared: *const Prepared = (if (reader) |r| readerInputs(engine, document, r) else null) orelse fresh: {
        const r = reader orelse break :fresh try prepare(engine, document, &own_inputs);
        const again = r.prepared != null;
        const p = try prepare(engine, document, &r.prepared);
        // Prepared again (`readerInputs`: never expected): the filter's
        // stack holds the ids and classes its ancestors had then.
        if (again) {
            r.filter.deinit();
            r.filter = .{ .allocator = r.allocator };
        }
        dropping.all(&r.lineage);
        r.restyles_entered = false;
        r.pointed = null;
        engine.beginPaths(p.active.quirks);
        break :fresh p;
    };
    // GitHub #655: the reader's pointer read (`readerCachedRead`). Debug
    // builds run the full path below as well and panic if it answers
    // anything else (`checkReaderHit`).
    // GitHub #667 ([rulings sel667-9, -10] R3-7): a lone read of an
    // element the read proof holds takes its cached style (ReadProof).
    // Debug builds read in full as well and compare at the end.
    const read_stamp: ?ProofStamp = if (lone) readStampOf(prepared) else null;
    var proven_style: ?*const ComputedStyle = null;
    if (read_stamp) |now| if (read_proof) |proof| if (proof.check(now)) {
        if (element_style.existingOfNode(node)) |state| if (proof.slotOf(state)) |slot| if (!unsettled or !proof.in_containers.isSet(slot)) if (state.cached) |cached| {
            if (builtin.mode != .debug) return cached.style;
            if (builtin.mode == .debug) engine.rare.?.proven_reads += 1;
            proven_style = cached.style;
        };
    };
    // A script that reads element after element has a walk's reader.
    if (read_stamp) |*now| if (engine.rare) |rare| if (rare.lone_run) |run| {
        reader = run.readerAt(engine, now, if (element_style.existingOfNode(node)) |state| state.cached != null and state.cached.?.invalidated and Known.isCandidate(state) else false);
    };
    var reader_hit: ?ReaderHit = null;
    var is_below = false;
    if (pseudo == null and !pointer_tried and !contained_asks) if (reader) |r| if (readerCachedRead(r, prepared, element, node, &is_below)) |hit| {
        if (builtin.mode != .debug) {
            try hit.commit(r);
            if (read_stamp) |now| proveLone(engine, now, hit.entry.parent_state.?, false);
            return hit.entry.style;
        }
        if (engine.rare) |rare| rare.reader_fast_reads += 1;
        reader_hit = hit;
    };
    // Below that the styles above the element that are as they were, and its own if that is: nothing is made for them either. (Where the reader has the one above it, that is all there is.)
    if (pseudo == null and !contained_asks and reader_hit == null and !is_below) {
        if (reader) |r| {
            if (try downTo(r, prepared, node)) |hit| {
                if (builtin.mode != .debug) {
                    try hit.commit(r);
                    if (read_stamp) |now| proveLone(engine, now, hit.entry.parent_state.?, false);
                    return hit.entry.style;
                }
                reader_hit = hit;
            }
        } else if (isAsItWas(prepared, node)) |state| {
            if (builtin.mode != .debug) {
                if (read_stamp) |now| proveLone(engine, now, state, false);
                return state.cached.?.style;
            }
            proven_style = state.cached.?.style;
        }
    }
    // Of a pseudo-element its element's, which is all that the loop below has to do for one: a layout asks for a text of each `::before` in every pass.
    var is_current = false;
    if (pseudo != null and !contained_asks) if (reader) |r| {
        is_current = if (r.indexOf(node)) |k| r.reusable(k) and isStillAnimated(prepared, element, r.lineage.items[k].parent_state.?.cached.?.animations) else if (readerCachedRead(r, prepared, element, node, &is_below) orelse if (is_below) null else try downTo(r, prepared, node)) |hit| below: {
            try hit.commit(r);
            break :below hit.entry.reusable;
        } else false;
        // (Debug builds read it with the others, and find it as it was: the loop's own entry takes its place.)
        if (builtin.mode == .debug and is_current) {
            proven_style = r.lineage.items[r.indexOf(node).?].style;
            is_current = false;
        }
    };
    // (A path that was found for nothing is this read's to use, and no other's.)
    defer if (reader) |r| {
        r.found.node = null;
    };
    // What came of the last one that was as it is, below an element that the reader has: with no Resolution either. (The loop below asks for each
    // one that a read comes by.)
    var known_asked = false;
    if (pseudo == null) if (reader) |r| if (if (element_style.existingOfNode(node)) |state| Known.isCandidate(state) else false) {
        if (try Known.read(r, prepared, node, element, &forced, &known_asked)) |style| {
            @branchHint(.unlikely);
            if (read_stamp) |*now| LoneRun.note(engine, now);
            return style;
        }
    };
    // GitHub #667 ([ruling sel667-9] R3-1): the read's lists - its
    // reader's kept ones when it has a reader and no other resolution has
    // them, else lists of its own - given back (or freed) when it returns.
    const lender: ?*TreeStyleReader = if (reader) |r| (if (r.lendLists(engine.allocator)) r else null) else null;
    if (builtin.mode == .debug) if (lender) |r| if (r.lists.matched.capacity != 0 or r.lists.lineage.capacity != 0) if (engine.rare) |rare| {
        rare.kept_resolution_lists += 1;
    };
    var res: Resolution = .{
        .allocator = engine.allocator,
        .document = document,
        .engine = engine,
        .active = prepared.active,
        .key = prepared.key,
        .focused_element = prepared.focused_element,
        .preferred_color_scheme = prepared.preferred_color_scheme,
        .page_color_scheme = prepared.page_color_scheme,
        .registered = prepared.registered,
        .has_cache = if (engine.rare) |rare| rare.has_cache.forRead(prepared.dom_version, prepared.key.generation) else null,
        .alone_at = if (by_itself) prepared.dom_version else null,
        .dom_version = prepared.dom_version,
        // R3-5: the prepared top-layer state, not a lookup per read.
        .top_layer = prepared.top_layer,
        .top_layer_read = true,
        .registry = prepared.registry,
        .in_layout = if (reader) |r| r.recalculation != null else false,
        .counts = if (reader) |r| (if (r.recalculation != null) r.counts else null) else null,
        .in_walk = if (reader) |r| r.at == node else false,
        .prepared = if (pseudo != null) prepared else null,
    };
    if (pseudo != null and res.in_walk) res.pseudo_path = reader.?.of_pseudos.path;
    // The flat-tree lineage, the element first - with a reader, up to the
    // nearest ancestor it walked and may start below (`reuse`, its index in
    // the reader's lineage).
    // A read with no lender - the first lone read after a change, say -
    // keeps its first entries on the stack: a list allocated, grown twice
    // and freed was about 900 instructions and 500 cycles of each (lane
    // bst598's measurement).
    var lineage: std.ArrayList(LineageEntry) = if (lender == null) .initBuffer(lineage_buffer) else .empty;
    if (lender) |r| {
        res.matched = r.lists.matched;
        res.candidates = r.lists.candidates;
        res.scope_spans = r.lists.scope_spans;
        res.activations = r.lists.activations;
        lineage = r.lists.lineage;
    }
    defer if (lender) |r| r.takeBackLists(&res, &lineage) else {
        res.deinit();
        if (lineage.items.ptr != lineage_buffer) lineage.deinit(engine.allocator);
    };
    var reuse: ?usize = null;
    var current: *NodeBase = node;
    while (true) {
        if (reader) |r| if (current != node or is_current) if (r.indexOf(current)) |k| if (r.reusable(k)) {
            reuse = k;
            break;
        };
        var slotted = false;
        const parent = flatParent(current, &slotted);
        try appendLineage(engine, &lineage, lineage_buffer, .{ .node = current, .slotted = slotted });
        switch (parent) {
            .root => break,
            .none => return null,
            .element => |p| current = p,
        }
    }
    // The lineage's last entry is the root's unless it stops below a reused
    // ancestor.
    const has_root = reuse == null;

    // From the root down: reuse each valid cache, resolve the rest.
    var parent_style: ?*const ComputedStyle = null;
    // The parent's after-change (base) style, which a starting style
    // inherits from (CSS Transitions 2 3.3).
    var parent_after_change: ?*const ComputedStyle = null;
    var parent_volatile = false;
    var parent_serial: u32 = 0;
    var parent_base_serial: u32 = 0;
    // (Of the root: whether its document is in a frame that is shown.)
    var parent_rendered: element_style.Rendered = if (engine.rare) |rare| (if (rare.frame != .hidden) .yes else .no) else .yes;
    // The style state of the lineage element above (the flat-tree parent),
    // whose child_explicit_inheritance a child's `inherit` sets.
    var parent_state: ?*ElementStyle = null;
    // CSS Transitions 2 3.2: this read is one style change event; its
    // transitions share one generation, taken at the first.
    var generation: ?u64 = null;
    // H-R3-ENGINE-KEY: the effect stack's view for this read, found once
    // (again after a transition started or was canceled).
    // R3-5: on the prepared registry when the element is of the document's
    // realm (an adopted node can be of another, whose registry it finds
    // itself) - the realm's registry looked up once per prepare.
    var animation_reader = if (element.ctx == document.ctx) animations.effect_stack.readerOn(prepared.registry) else animations.effect_stack.reader(element);
    // A style of the lineage was resolved by this read (R3-7: only a read
    // that resolved nothing proves its element).
    var resolved_any = false;
    var in_container = false;
    if (reader) |r| {
        // The length set directly: shrinkRetainingCapacity fills the dropped
        // entries with undefined, which ReleaseSafe writes as 0xaa bytes
        // (GitHub #655: a walk drops entries at every step up the tree).
        const kept = if (reuse) |k| k + 1 else 0;
        invariant.assert(kept <= r.lineage.items.len, @src());
        r.lineage.items.len = kept;
        if (reuse) |k| {
            const above = r.lineage.items[k];
            parent_style = above.parent_style;
            parent_after_change = above.parent_after_change;
            parent_volatile = above.parent_volatile;
            parent_serial = above.parent_serial;
            parent_base_serial = above.parent_base_serial;
            parent_rendered = above.parent_rendered;
            parent_state = above.parent_state;
            in_container = above.in_container;
            if (unsettled and in_container) return error.Unsized;
            res.root_font_size = r.root.font_size;
            res.root_line_height = r.root.line_height;
            res.root_vertical = r.root.vertical;
            res.root_upright = r.root.upright;
        }
    }
    // (Its pseudo-elements are filtered as it is.)
    if (is_current) {
        res.ancestor_walk = if (res.alone_at) |version| engine.readWalk(version, false) else walk;
        res.ancestor_node = node;
    }
    var i = lineage.items.len;
    while (i > 0) {
        i -= 1;
        const entry = lineage.items[i];
        if (builtin.mode == .debug) if (engine.rare) |rare| {
            rare.lineage_entries += 1;
        };
        const e = instanceOf(entry.node) orelse return null;
        const state = element_style.existingOfNode(entry.node) orelse element_style.of(e) orelse return null;
        // The walk's filter holds the ancestors of the element it visits,
        // the lineage's first entry (index 0; the root is the last): only
        // that element's candidates, and its pseudo-elements' after the
        // loop, are filtered. A read by itself goes down the lineage, and its
        // filter with it.
        res.ancestor_walk = if (res.alone_at) |version| engine.readWalk(version, false) else if (i == 0) walk else null;
        res.ancestor_node = entry.node;
        // H-R3-ENGINE-KEY: the element's own animation component, and its
        // parent's style serial (an animated parent resolves alone).
        const animated = animation_reader.component(e, null);
        const is_focused_now = res.isFocused(e, entry.node);
        var path: match_sharing.Path = match_sharing.unknown;
        var tree_root: ?*NodeBase = null;
        var came = false;
        const must_resolve = parent_volatile or blk: {
            const cached = if (state.cached) |*c| c else break :blk true;
            break :blk cached.@"volatile" or !cached.validFor(res.key, is_focused_now) or cached.animations != animated or cached.parent_serial != parent_serial;
        };
        // Resolved again only because subject-only changes invalidated it
        // (Cached.keep_serial): it keeps its serial, below, when the style it
        // computes is the one it had.
        const keep_eligible = !parent_volatile and if (state.cached) |*cached|
            cached.invalidated and cached.keep_serial and !cached.@"volatile" and
                cached.inputsHold(res.key, is_focused_now) and cached.animations == animated and cached.parent_serial == parent_serial
        else
            false;
        // What came of the last one that was as it is, which an update asks for itself (`UpdateWalk.update`).
        var known: if (builtin.mode == .debug) ?Known else void = if (builtin.mode == .debug) null else {};
        defer if (builtin.mode == .debug) if (known) |*it| Known.compared(&it.outcome);
        var is_taken = false;
        const is_candidate = must_resolve and Known.isCandidate(state);
        if (is_candidate) if (reader) |r| if (i != 0 or !(res.in_walk or known_asked)) {
            var place: Place = .nowhere;
            is_taken = try Known.takeOnTheWay(r, prepared, entry.node, e, &forced, &place, if (builtin.mode == .debug) &known else {});
            if (is_taken) {
                @branchHint(.unlikely);
                resolved_any = true;
                path = place.path;
                tree_root = place.root;
            }
        };
        if (must_resolve and !is_taken) {
            if (builtin.mode == .debug) if (engine.rare) |rare| {
                rare.resolutions += 1;
            };
            resolved_any = true;
            // Resolved while the update still owes its subtree a walk: the
            // walk may not take its serial as its descendants' (Walk.resolved)
            // unless the resolution kept it - a kept serial is the one their
            // caches hold (the keep below reuses it), so only a moved one
            // orphans them. Set after the resolution, where the kept serial
            // is known.
            const serial_before: u32 = if (state.cached) |c| c.serial else 0;
            const subtree_marked = state.walk.subtree;
            const new_to_update = state.cached == null and !(if (reader) |r| r.in_update else false);
            @call(in_line, beginForced, .{ document, reader, &forced });
            var reads: selector_matching.StateReads = .{};
            res.same_rules = !parent_volatile and !state.known.rules_moved and if (state.cached) |*cached|
                cached.invalidated and !cached.@"volatile" and cached.inputsHold(res.key, is_focused_now) and cached.parent_serial == parent_serial and
                    !styleAttributeNamed(res.active)
            else
                false;
            // The walk's repeated elements take an earlier one's match
            // (match_sharing): not an element whose own state a rule bucket
            // reads, the focused one. Nor one that has its own of
            // before (`takeKept`), and needs no path.
            if (reader) |r| if (engine.rare) |rare| if (!res.same_rules or !keepsMatchOf(rare, entry.node, engine.buildEpoch())) {
                const looks = rare.paths.looks(is_candidate and rare.restyles.serves()) and !is_focused_now;
                res.sharing = if (looks) try sharingOf(r, .{ .engine = engine, .active = prepared.active }, entry.node, &path, &tree_root) else null;
                // What is kept is what a match finds that has the filter of what
                // is above: a rule that it rejects is not among it, and leaves no
                // mark. (Above the element that a walk is at there is none.)
                if (res.sharing) |s| if (s.mode == .record and res.ancestor_walk == null) {
                    res.ancestor_walk = engine.readWalk(prepared.dom_version, true);
                };
            };
            const event = styleChangeEvent(engine, if (state.cached) |*c| c else null, res.key, is_focused_now, parent_base_serial, parent_volatile);
            res.notes = is_candidate;
            const again = if (event == null and !parent_volatile) if (state.cached) |*c| try movedAlone(e, c, res.key, is_focused_now, parent_serial, parent_base_serial) else null else null;
            const resolved = if (again) |made| made: {
                if (builtin.mode == .debug) {
                    const aside: @import("../work_counts.zig").Aside = .begin();
                    defer aside.end();
                    var asked: selector_matching.StateReads = .{};
                    const full = try resolveOne(&res, e, entry.node, state, null, parent_style, has_root and i == lineage.items.len - 1, &asked, .{ .event = null, .was_rendered = true, .parent_rendered = parent_rendered, .parent_after_change = parent_after_change, .generation = &generation });
                    checkMoved(made.style, full.style);
                    full.style.release();
                    if (full.base) |base| base.release();
                    animations.effect_stack.endKeep(e, animated, made.base.?);
                }
                // What its rules asked for they ask for still.
                const last = &state.cached.?;
                res.generated = last.generated;
                res.parent_non_inherited = false;
                res.answers = null;
                res.sized = last.deps.container_size;
                res.measured = last.deps.font_figures;
                reads = .{ .any_focus = last.deps.any_focus, .any_hover = last.deps.any_hover, .any_active = last.deps.any_active, .any_target = last.deps.any_target };
                break :made made;
            } else try @call(in_line, resolveOne, .{ &res, e, entry.node, state, null, parent_style, has_root and i == lineage.items.len - 1, &reads, StyleChange{
                .event = event,
                .was_rendered = if (state.cached) |*c| c.rendered != .no else false,
                .parent_rendered = parent_rendered,
                .parent_after_change = parent_after_change,
                .generation = &generation,
            } });
            if (again == null) if (resolved.base) |base| animations.effect_stack.endKeep(e, if (resolved.transitions_changed) animations.effect_stack.component(e, null) else animated, base);
            res.sharing = null;
            res.same_rules = false;
            res.notes = false;
            // It took a non-inherited value from its parent: the parent's
            // non-inherited changes reach it from now on.
            if (res.parent_non_inherited) if (parent_state) |ps| if (ps.cached) |*pc| {
                pc.child_explicit_inheritance = true;
            };
            if (resolved.transitions_changed) animation_reader = animations.effect_stack.reader(element);
            const component = if (resolved.transitions_changed) animation_reader.component(e, null) else animated;
            var serial: u32 = nextStyleSerial(prepared.registry, document);
            var base_serial: u32 = if (event != null) serial else if (state.cached) |c| c.base_serial else serial;
            // The style it had, computed again (inheritedEqual and
            // nonInheritedEqual, the custom properties and the other
            // fields a child reads): no descendant's inputs moved, so they
            // keep their caches - Blink's StyleRecalcChange, which recalcs
            // children only on a change (core/css/style_recalc_change.h) -
            // and the step-16 update walks none of them (updateInvalidated).
            // Kept when the new style differs from the old only in values no
            // child reads (`sameForChildren`), not only when it is the same:
            // Blink's kNonInherited difference leaves the children alone. Other
            // custom properties are taken down to the styles that do not read
            // them, and the ones that do are marked (`carryCustoms`). And where a
            // child does read another value, the children alone are marked
            // (`childrenHear`), each of which is asked the same then.
            var child_explicit_inheritance = false;
            var children_heard = false;
            const told_alone = res.in_walk and i == 0 and pseudo == null;
            if (keep_eligible) if (state.cached) |*old| {
                if (old.base == null and resolved.base == null and old.rendered == resolved.rendered and !resolved.transitions_changed and component == old.animations) {
                    const is_root = has_root and i == lineage.items.len - 1;
                    if (sameForChildren(old.style, resolved.style, old.child_explicit_inheritance)) {
                        if (sameCustoms(old.style, resolved.style) or carryCustoms(&res, e, entry.node, old, resolved.style, is_root)) {
                            serial = old.serial;
                            child_explicit_inheritance = old.child_explicit_inheritance;
                            // Both numbers are for its children, and they keep their styles: a
                            // change that is none for them is not outstanding either. They would
                            // take the next frame of an animation above for it, and begin
                            // transitions there.
                            base_serial = old.base_serial;
                        }
                    } else if (childrenHear(engine, document, e, entry.node, old.style, resolved.style, is_root, !told_alone)) {
                        serial = old.serial;
                        base_serial = old.base_serial;
                        child_explicit_inheritance = old.child_explicit_inheritance;
                        children_heard = true;
                    }
                }
            };
            // With an effect of an animation or of a transition on either of them.
            if (serial != serial_before) if (state.cached) |*old| if (old.base != null or resolved.base != null) {
                const own_alone = !parent_volatile and old.parent_serial == parent_serial and !old.@"volatile" and
                    (if (old.invalidated) old.keep_serial and old.inputsHold(res.key, is_focused_now) else old.validFor(res.key, is_focused_now));
                if (own_alone and keepsChildren(engine, old, &resolved, event != null)) {
                    serial = old.serial;
                    base_serial = old.base_serial;
                    child_explicit_inheritance = old.child_explicit_inheritance;
                }
            };
            // GitHub #547: a laid-out document's layout reads the children's
            // styles again when the values they read moved (the serial: no
            // style is compared here; one bit test where nothing is laid
            // out). No narrower test would do: a child may have another style by
            // the rules alone, and nobody else comes to it - but in an update,
            // which tells of each (`told_alone`, GitHub #1086).
            const laid_out = @import("../refcount.zig").layoutWatched(res.document);
            const reaches_layout = laid_out and (serial != serial_before or children_heard);
            // GitHub #637: whether a value the layout reads moved, decided
            // here, where the old and the new style are both at hand - Blink's
            // LayoutObject::SetStyle (ComputedStyle::VisualInvalidationDiff),
            // Gecko's ComputedStyle::CalcStyleDifference and WebKit's
            // RenderElement::setStyle (Style::difference) decide it at their
            // style recalc. The layout asks it before reading the element
            // again (dom.layout_source `styleChanged`); setCached marks it
            // moved, and only this comparison, in a laid-out document, puts
            // the mark back.
            const layout_same = laid_out and if (state.cached) |*old|
                old.rendered == resolved.rendered and old.generated == res.generated and !@import("../layout_source.zig").layoutValuesDiffer(old.style, resolved.style)
            else
                false;
            // The same box to the layout, and seen somewhere else (GitHub #513).
            const is_moved = layout_same and @import("../layout_source.zig").transformsDiffer(state.cached.?.style, resolved.style);
            const is_zoomed = laid_out and if (state.cached) |*old| zoomDiffers(old.style, resolved.style) else false;
            // (One that is not displayed, and was not, has no box. One that never
            // had a style never had a box, and below an element that is shown now,
            // and was not, it gets its own with that one's.)
            const was_shown = if (state.cached) |*old| old.rendered != .no else false;
            const alone = told_alone and laid_out and (was_shown or resolved.rendered != .no and !(state.cached == null and cameAbove(reader.?)));
            came = told_alone and !was_shown and resolved.rendered != .no;
            const layout_was = state.layout;
            if (laid_out and !layout_same) noteCounted(engine, entry.node, if (state.cached) |*old| old.style else null, resolved.style, if (state.cached) |*old| was_shown != (resolved.rendered != .no) or old.generated != res.generated else false);
            // The images and fonts that it uses are looked for at the next
            // rendering turn, where they may be others than its last ones.
            // Contents that it skipped and shows now are shown whatever their
            // own styles are.
            if (engine.resourceState()) |resources| if (resources.interested()) {
                const old = if (state.cached) |*old| old else null;
                const below = resources.font_interested and if (old) |was| contentsSkipped(e, was.style) and !contentsSkipped(e, resolved.style) else false;
                resources.styleMade(e, false, if (old) |was| was.style else null, resolved.style, if (old) |was| was.rendered != resolved.rendered or was.generated != res.generated else true, res.generated.has("before") or res.generated.has("after"), below);
            };
            const deps: element_style.SingletonDeps = .{
                .any_focus = reads.any_focus,
                .was_focused = is_focused_now,
                .any_hover = reads.any_hover,
                .any_active = reads.any_active,
                .any_target = reads.any_target,
                .container_size = res.sized,
                .font_figures = res.measured,
            };
            if (res.answers != null) if (state.cached) |*old| if (reader) |r| if (r.lineage.items.len != 0 and !reads.@"volatile" and !is_focused_now and !parent_volatile)
                keepOutcome(&res, prepared, r, &r.lineage.items[r.lineage.items.len - 1], entry.node, e, state, path, old, &resolved, event != null, layout_same, is_moved, is_zoomed);
            state.setCached(.{
                .style = resolved.style,
                .base = resolved.base,
                .key = res.key,
                .@"volatile" = reads.@"volatile" or parent_volatile,
                .deps = deps,
                .animations = component,
                .serial = serial,
                .base_serial = base_serial,
                .parent_serial = parent_serial,
                .parent_base_serial = parent_base_serial,
                .rendered = resolved.rendered,
                .generated = res.generated,
                .child_explicit_inheritance = child_explicit_inheritance,
            });
            // A moved serial is the one the descendants' caches do not hold:
            // the update's walk of this subtree may not take it as theirs
            // (Walk.resolved). A kept one is, so they stand.
            if (subtree_marked and state.cached.?.serial != serial_before) state.walk.resolved = true;
            // The update finds what is new in the document by its having no
            // style, and makes the styles of all that is in it (`collectMarked`).
            // This one has its own from here on, by a read of a script's or of
            // the layout's, so a mark leads the update on (GitHub #1474). (Such a
            // read brings the whole document up to date in the browsers: Blink's
            // Document::UpdateStyleAndLayoutTreeForElement, WebKit's
            // Document::updateStyleIfNeeded, Gecko's FlushPendingNotifications.)
            if (new_to_update) switch (leftToStyle(entry.node, res.generated, engine)) {
                .nothing => {},
                .below => state.walk.descendants = true,
                .whole => {
                    state.walk.subtree = true;
                    state.walk.resolved = true;
                },
            };
            // (A read by itself: no update comes to it again.)
            tellLayout(e, entry.node, state, layout_was.own, .{ .same = layout_same, .is_moved = is_moved, .is_zoomed = is_zoomed, .reaches = reaches_layout, .generated = res.generated }, if (alone) .update else if (!laid_out or told_alone) .nobody else if (res.in_layout) .layout else .script);
            // (One that had no style before has no box either: the layout asks for its style when it makes one.)
            if (laid_out and !told_alone) if (res.counts) |counts| if (serial_before != 0 and (!layout_same or reaches_layout)) try counts.wentBy(e, reaches_layout);
            if (builtin.mode == .debug) if (known) |*it| {
                checkKnown(engine, &it.outcome, &state.cached.?, "an element that was read");
                Known.noteKnown(engine);
            };
        }
        // (Its pseudo-elements are read behind it: what is below it asks for its path.)
        if (res.pseudo_path != match_sharing.unknown and i == 0 and path == match_sharing.unknown) {
            path = reader.?.of_pseudos.path;
            tree_root = reader.?.of_pseudos.root;
        }
        const cached = &state.cached.?;
        const is_container = contained_asks and css.container_values.sizeType(cached.style.get(.container_type)) != null;
        if (is_container and (i > 0 or pseudo != null)) {
            if (unsettled) return error.Unsized;
            in_container = true;
        }
        if (has_root and i == lineage.items.len - 1) res.takeRootMetrics(cached.style);
        parent_state = state;
        parent_style = cached.style;
        parent_after_change = cached.base orelse cached.style;
        parent_volatile = cached.@"volatile";
        parent_serial = cached.serial;
        parent_base_serial = cached.base_serial;
        parent_rendered = cached.rendered;
        // HTML 15.5.16: a drop-down select's shadow tree puts its children
        // - all but a first-child <button>, which the select button slot
        // takes - in the select popover slot inside the select popover,
        // ::picker(select). So they inherit from the picker's style, as in
        // Blink and WebKit, whose select popover is a real UA shadow element
        // (Safari's select-picker-exit-animation result, the picker's
        // colour on the option, shows the same).
        // So do those of a details in ::details-content (HTML 15.5.5), where a rule is for that.
        if (i > 0) if (holderOf(e, lineage.items[i - 1].node)) |name| {
            const holder = try pseudoStyle(&res, e, entry.node, state, name, &animation_reader, &generation);
            parent_style = holder.style;
            parent_after_change = holder.base orelse holder.style;
            parent_volatile = holder.@"volatile";
            parent_serial = holder.serial;
            parent_base_serial = holder.base_serial;
            parent_rendered = holder.rendered;
        };
        // The reader keeps the state after the entry, for the reads below it.
        if (reader) |r| {
            if (has_root and i == lineage.items.len - 1) r.restyles_entered = false;
            if (has_root and i == lineage.items.len - 1) r.root = .{ .font_size = res.root_font_size, .line_height = res.root_line_height, .vertical = res.root_vertical, .upright = res.root_upright };
            if (r.lineage.items.len == r.lineage.capacity) try r.lineage.ensureUnusedCapacity(r.allocator, 1);
            r.lineage.appendAssumeCapacity(.{
                .node = entry.node,
                .style = cached.style,
                .serial = cached.serial,
                // A drop-down select's children inherit from its picker or,
                // for its button, from it: the state after it depends on the
                // child the read came down to.
                .reusable = !parent_volatile and holderName(e) == null,
                .parent_style = parent_style,
                .parent_after_change = parent_after_change,
                .parent_volatile = parent_volatile,
                .parent_serial = parent_serial,
                .parent_base_serial = parent_base_serial,
                .parent_rendered = parent_rendered,
                .parent_state = parent_state,
                .in_container = in_container or is_container,
                .came = came,
                .path = path,
                .root = tree_root,
            });
        }
    }
    const state = element_style.existingOfNode(node) orelse return null;
    const own = if (state.cached) |*c| c else return null;
    if (reader_hit) |hit| checkReaderHit(hit, reader.?, own);
    if (proven_style) |proven| if (proven != own.style or resolved_any)
        invariant.fail(@src(), "a proven lone read answered a style the full read did not: the read proof misses an input");
    if (read_stamp) |*now| {
        if (builtin.mode == .debug) if (reader != null) checkLoneRead(prepared, node, now);
        if (resolved_any) LoneRun.note(engine, now) else proveLone(engine, now.*, state, in_container);
    }
    const p = pseudo orelse return own.style;
    if (!hasPseudoElement(element, p)) return null;
    var known: ?restyle_memo.Outcome = null;
    defer if (known) |*outcome| Known.compared(outcome);
    if (reader) |r| if (!res.in_walk) if (restyle_memo.Key.Part.of(p)) |part| if (state.pseudoCached(p) != null and currentPseudoStyle(&res, element, state, p, &.of(&state.cached.?), &animation_reader) == null) {
        if (try Known.readPseudo(&res, r, prepared, node, element, state, part, &forced, &known)) |style| return style;
    };
    if (reader) |r| if (isGeneratedPseudo(p) and currentPseudoStyle(&res, element, state, p, &.of(&state.cached.?), &animation_reader) == null) {
        res.element_path = try Known.pathForRules(r, prepared, node);
    };
    const cached = try pseudoStyle(&res, element, node, state, p, &animation_reader, &generation);
    if (builtin.mode == .debug) if (known) |*outcome| {
        checkKnown(engine, outcome, cached, p);
        Known.noteKnown(engine);
    };
    return cached.style;
}

/// A read of `document` makes a style: a style recalculation of its begins, unless one did (Long Animation Frames 3.2.3). `own`: the read's.
fn beginForced(document: *runtime.Instance, reader: ?*TreeStyleReader, own: *?script_timing.StyleWork) void {
    if (if (reader) |r| r.in_update else false) return;
    const begun = if (reader) |r| (r.recalculation orelse if (r.in_series) &r.series else own) else own;
    if (begun.* != null) return;
    begun.* = script_timing.beginForcedStyleRecalculation(document);
    if (builtin.mode == .debug) if (begun.* != null) if (hooks.engineOf(document)) |engine| if (engine.rare) |rare| {
        rare.forced_recalculations += 1;
    };
}

/// R3-7: a lone read that checked its whole lineage from the root under the
/// stamp it took, and resolved nothing, proves its element, whose style state is
/// `state`. One that began at an ancestor a read before it left (`LoneRun`) did:
/// that read checked what is above, from the same inputs. `in_container`: it is
/// in a size container (`ReadProof.in_containers`).
fn proveLone(engine: *StyleEngine, now: ProofStamp, state: *ElementStyle, in_container: bool) void {
    const proof = engine.ensureReadProof() catch return;
    if (proof.stamp == null) _ = proof.check(now);
    if (proof.stamp.?.eql(now)) _ = proof.prove(state, in_container);
}

/// Debug builds: every style from the root to `node`, whose own a lone read just
/// answered from where another one left off, is the one of now. `inputs`: those that
/// the read began with. It may have begun an animation itself, which gives every
/// element that has one other values: the next read finds its inputs changed.
fn checkLoneRead(prepared: *const Prepared, node: *NodeBase, inputs: *const ProofStamp) void {
    if (prepared.counts == null) return;
    const began = prepared.registry != null and prepared.registry.?.values_revision != inputs.values_revision;
    var at = node;
    var slotted = false;
    while (true) {
        const element = instanceOf(at) orelse return;
        if (explainInvalid(prepared, element, at)) |check| switch (check) {
            // Such a style, and what is below it, is resolved at every read.
            .cache_volatile, .parent_volatile => {},
            inline else => |c| if (c != .animations or !began) invariant.fail(@src(), "a style read that began where the last one was left takes a style that fails its check " ++ @tagName(c)),
        };
        switch (flatParent(at, &slotted)) {
            .element => |parent| at = parent,
            .root, .none => return,
        }
    }
}

/// Whether the element above the one that `reader` reads now is `LineageState.came`.
fn cameAbove(reader: *const TreeStyleReader) bool {
    return if (reader.lineage.getLastOrNull()) |above| above.came else false;
}

fn hasInlineDeclarations(state: *const ElementStyle) bool {
    const block = if (state.inline_block) |*b| b else return false;
    return block.entries.items.len != 0;
}

/// What a path is made of beside the element: the engine whose memo it is in and the active sheets.
const Rules = struct { engine: *StyleEngine, active: *Active };

/// The memo's part in the match of `node`, the element below the reader's
/// last lineage entry; its path to `path_out`, and the root of its tree to
/// `root_out`, for the entry it becomes.
/// Null while the walk is too short for what the sheets name (`Rare.mentions`)
/// to be worth reading: an element for each thirty-two rules that were not read
/// yet, of which one costs less than a hundredth of an element's match.
fn sharingOf(reader: *TreeStyleReader, of: Rules, node: *NodeBase, path_out: *match_sharing.Path, root_out: *?*NodeBase) Error!?Sharing {
    const rare = of.engine.rare orelse return null;
    if (rare.mentions == null or rare.mentions.?.epoch != of.engine.mentionsEpoch()) {
        const least = match_sharing.start_after + unreadRules(of) / 32;
        if (rare.paths.resolved < least) {
            rare.paths.lookAfter(least);
            return null;
        }
        try buildMentions(of, rare);
    }
    const memo = &rare.paths;
    const rules = rare.mentions.?.epoch.?;
    if (memo.rules != rules) memo.begin(of.engine.allocator, rules, of.active.quirks);
    if (reader.run != memo.run) {
        for (reader.lineage.items) |*entry| entry.path = match_sharing.unknown;
        reader.run = memo.run;
    }
    const known = memo.entries.items.len;
    const place = if (reader.found.node == node) reader.found.place else try memoPath(reader.lineage.items, of, memo, &rare.mentions.?, node);
    if (builtin.mode == .debug and reader.found.node == node) invariant.assert(std.meta.eql(place, try memoPath(reader.lineage.items, of, memo, &rare.mentions.?, node)), @src());
    if (builtin.mode == .debug) rare.made_paths += memo.entries.items.len - known;
    path_out.* = place.path;
    root_out.* = place.root;
    const mode = memo.modeOf(place.path) orelse return null;
    return .{ .memo = memo, .allocator = of.engine.allocator, .mentions = &rare.mentions.?, .path = place.path, .root = place.root.?, .mode = mode };
}

/// Where an element is as far as its rules can tell.
const Place = struct {
    path: match_sharing.Path,
    /// The root of its tree: null where it has no path.
    root: ?*NodeBase,

    const nowhere: Place = .{ .path = match_sharing.untracked, .root = null };
};

/// The path of `node`, above whom the lineage is that of its flat tree, and
/// the paths of those that have none yet, which are the last of them.
fn memoPath(lineage: []LineageState, of: Rules, memo: *match_sharing.Memo, mentions: *match_sharing.Mentions, node: *NodeBase) Error!Place {
    var from = lineage.len;
    while (from > 0 and lineage[from - 1].path == match_sharing.unknown) from -= 1;
    for (lineage[from..], from..) |*entry, i| {
        const place = try pathOfOne(lineage[0..i], of, memo, mentions, entry.node);
        entry.path = place.path;
        entry.root = place.root;
    }
    return pathBelow(lineage, of, memo, mentions, node);
}

/// The path of `node`: below its parent's, which is that of one of `above`, or
/// the document's, or its shadow tree's (`treePath`). Its parent is the last of
/// `above` but for an element in a slot, which the flat tree has below the slot:
/// that one's is the host, further up. A selector goes from an element to its
/// parent, not to its slot.
///
/// `inline`: for each element that is resolved, where a second caller had it called, and the element's keys gathered, out of line: 1,500 instructions more a style
/// (GitHub #1983). `pathOfOne` is for what is asked now and then.
fn pathBelow(above: []const LineageState, of: Rules, memo: *match_sharing.Memo, mentions: *match_sharing.Mentions, node: *NodeBase) callconv(hot) Error!Place {
    const parent = node.parent_node orelse return .nowhere;
    const below: Place = switch (parent.node_type) {
        NodeBase.DOCUMENT_NODE => .{ .path = match_sharing.document_path, .root = parent },
        NodeBase.ELEMENT_NODE => found: {
            var i = above.len;
            while (i > 0) {
                i -= 1;
                if (above[i].node == parent) break :found .{ .path = above[i].path, .root = above[i].root };
            }
            return .nowhere;
        },
        else => .{ .path = try treePath(of, memo, mentions, parent), .root = parent },
    };
    if (below.path == match_sharing.untracked) return .nowhere;
    const data = element_data.ofNode(node) orelse return .nowhere;
    const path = try memo.pathOf(of.engine.allocator, below.path, data, mentions, of.active.quirks);
    return if (path == match_sharing.untracked) .nowhere else .{ .path = path, .root = below.root };
}

noinline fn pathOfOne(above: []const LineageState, of: Rules, memo: *match_sharing.Memo, mentions: *match_sharing.Mentions, node: *NodeBase) Error!Place {
    return pathBelow(above, of, memo, mentions, node);
}

/// The path that the elements at the top of the shadow tree of `root` are
/// below: that of its sheets, whichever tree has them. `untracked` for what is
/// no shadow root, and for the instance of a use element, whose rules are another
/// tree's (`collectMatchedWith`).
fn treePath(of: Rules, memo: *match_sharing.Memo, mentions: *match_sharing.Mentions, root: *NodeBase) Error!match_sharing.Path {
    const allocator = of.engine.allocator;
    const scope = of.active.scopeOf(root) orelse {
        if (!isShadowRoot(root) or svg_use_shadow.ruleSourceOf(root) != null) return match_sharing.untracked;
        return memo.treePath(allocator, mentions, &.{});
    };
    if (scope.path == match_sharing.unknown or scope.path_run != memo.run) {
        var sheets: std.ArrayList(match_sharing.Memo.TreeSheet) = .empty;
        defer sheets.deinit(allocator);
        try sheets.ensureTotalCapacityPrecise(allocator, scope.sheets.items.len);
        for (scope.sheets.items) |*sheet| {
            var layers = std.hash.Wyhash.init(if (sheet.import_layer) |layer| @as(u64, layer) + 1 else 0);
            layers.update(std.mem.sliceAsBytes(sheet.layer_order));
            sheets.appendAssumeCapacity(.{ .contents = sheet.contents, .version = sheet.contents_version, .order = sheet.order_base, .layers = layers.final() });
        }
        scope.path = try memo.treePath(allocator, mentions, sheets.items);
        scope.path_run = memo.run;
    }
    return scope.path;
}

/// The sheets an element of the document's own tree can be matched against:
/// the user agent's, then the active ones. (A shadow tree's own are among the
/// names once an element of such a tree has a path: `treePath`.)
const ElementSheets = struct {
    of: Rules,
    next_index: usize = 0,

    fn next(self: *ElementSheets) ?*Contents {
        defer self.next_index += 1;
        const agent: usize = if (ua_sheet.get()) |ua| own: {
            const lists = ua.all();
            if (self.next_index < lists.len) return lists[self.next_index];
            break :own lists.len;
        } else 0;
        const active = self.of.active.sheets.items;
        const index = self.next_index - agent;
        return if (index < active.len) active[index].contents else null;
    }
};

/// How many of their rules were not asked what they name.
fn unreadRules(of: Rules) usize {
    var sheets: ElementSheets = .{ .of = of };
    var count: usize = 0;
    while (sheets.next()) |contents| {
        if (!contents.names_read) count += contents.rules.items.len;
    }
    return count;
}

/// What their selectors name.
noinline fn buildMentions(of: Rules, rare: *StyleEngine.Rare) Error!void {
    if (rare.mentions == null) rare.mentions = .{ .allocator = of.engine.allocator };
    const mentions = &rare.mentions.?;
    mentions.begin();
    var sheets: ElementSheets = .{ .of = of };
    while (sheets.next()) |contents| {
        try contents.readNames();
        try mentions.addContents(contents);
    }
    mentions.epoch = of.engine.mentionsEpoch();
}

/// What an update finds of an element before it makes its style again: what came of that for the last one that was as this one is
/// (restyle_memo.zig). Nothing is matched for it but the rules that its path has asked again.
const Known = struct {
    outcome: restyle_memo.Outcome,
    state: *ElementStyle,
    /// The element's flat parent in the reader's lineage.
    k: usize,
    place: Place,
    reads: selector_matching.StateReads,

    /// Debug builds make it the full way as well (`checkKnown`), but where a test has them take it.
    fn isTaken(engine: *const StyleEngine) callconv(hot) bool {
        return if (builtin.mode == .debug) engine.rare.?.takes_known else true;
    }

    /// Debug builds: `outcome` is compared (`checkKnown`) once the element was made the full way, and that writes its outcome down anew, in the
    /// place of this one, whose style may have no other holder than the table: it is held until then (`compared`).
    fn toCompare(outcome: *const restyle_memo.Outcome) callconv(hot) void {
        if (builtin.mode == .debug) outcome.style.retain();
    }

    /// `toCompare`'s end, on every path.
    fn compared(outcome: *const restyle_memo.Outcome) callconv(hot) void {
        if (builtin.mode == .debug) outcome.style.release();
    }

    /// Debug: something is asked, or written down, that only an element can have use of which had a style before.
    fn noteAsked(engine: *StyleEngine) callconv(hot) void {
        if (builtin.mode == .debug) if (engine.rare) |rare| {
            rare.outcomes_asked += 1;
        };
    }

    fn noteKnown(engine: *StyleEngine) callconv(hot) void {
        if (builtin.mode == .debug) engine.rare.?.known_restyles += 1;
    }

    /// For the element `node` that an update is at. Whether `known` is it now: else it is to be made the full way. (In its place, and not handed
    /// back: of 250 elements that a class restyles each has one.)
    fn of(reader: *TreeStyleReader, node: *NodeBase, element: *runtime.Instance, state: *ElementStyle, known: *Known) Error!bool {
        if (!isCandidate(state)) return false;
        const parent = node.parent_node orelse return false;
        // The first that the update comes to: the styles above it are read as for one that is made the full way.
        if (reader.lineage.items.len == 0) {
            const engine = hooks.engineOf(node.documentInstance() orelse return false) orelse return false;
            const rare = engine.rare orelse return false;
            if (rare.restyles.used == 0) {
                _ = rare.restyles.tries();
                return false;
            }
            if (!rare.restyles.serves() or parent.node_type != NodeBase.ELEMENT_NODE) return false;
            _ = resolvedStyleWith(instanceOf(parent) orelse return false, null, null, reader) catch return false;
        }
        const prepared: *const Prepared = if (reader.prepared) |*p| p else return false;
        const rare = mayServe(reader, prepared) orelse return false;
        const k = try reach(reader, prepared, &rare.paths, &rare.mentions.?, parent) orelse return false;
        try learnPaths(reader, prepared, rare);
        return ask(reader, prepared, rare, node, element, state, k, known);
    }

    /// A read of a script's or a layout's, of an element whose flat parent the reader has: the style, where it is known. `asked`: it was looked for.
    noinline fn read(reader: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance, forced: *?script_timing.StyleWork, asked: *bool) Error!?*const ComputedStyle {
        noteAsked(prepared.engine);
        if (prepared.engine.rare == null or !isTaken(prepared.engine) or reader.at == node) return null;
        const k = reader.indexOf(node.parent_node orelse return null) orelse return null;
        if (!reader.reusable(k)) return null;
        // (The length set directly, as in `readStyleIn`.)
        reader.lineage.items.len = k + 1;
        asked.* = true;
        var known: Known = undefined;
        if (!try below(reader, prepared, node, element, &known)) return null;
        beginForced(prepared.document, reader, forced);
        try known.takeByRead(reader, prepared, node, element);
        try known.goOn(reader, node);
        return known.state.cached.?.style;
    }

    /// An element that such a read comes by, or whose pseudo-element it is of. Whether it took a known style; `place` is where it is then. Debug builds
    /// hand out what is known, to be compared.
    noinline fn takeOnTheWay(reader: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance, forced: *?script_timing.StyleWork, place: *Place, out: if (builtin.mode == .debug) *?Known else void) Error!bool {
        var known: Known = undefined;
        if (!try below(reader, prepared, node, element, &known)) return false;
        if (builtin.mode == .debug) {
            toCompare(&known.outcome);
            out.* = known;
        }
        if (!isTaken(prepared.engine)) return false;
        beginForced(prepared.document, reader, forced);
        try known.takeByRead(reader, prepared, node, element);
        place.* = known.place;
        return true;
    }

    /// A read of an element's `part`, whose own style is current and the last of the reader's lineage. `out`: what is known, where it was not taken.
    noinline fn readPseudo(res: *Resolution, reader: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance, state: *ElementStyle, part: restyle_memo.Key.Part, forced: *?script_timing.StyleWork, out: *?restyle_memo.Outcome) Error!?*const ComputedStyle {
        const rare = mayServe(reader, prepared) orelse return null;
        if (!rare.restyles.serves()) return null;
        try learnPaths(reader, prepared, rare);
        const at = &reader.lineage.items[reader.lineage.items.len - 1];
        if (at.node != node or !isPlainAbove(at) or at.path == match_sharing.untracked or !state.cached.?.generated.has(@tagName(part))) return null;
        enter(reader, prepared, rare);
        res.pseudo_path = at.path;
        out.* = ofPseudo(prepared, element, state, part, at.path);
        const outcome = if (out.*) |*known| known else return null;
        toCompare(outcome);
        if (!isTaken(prepared.engine)) return null;
        beginForced(prepared.document, reader, forced);
        takePseudo(outcome, prepared, node, element, state, part, if (res.in_layout) .layout else .script);
        if (res.counts) |counts| if (prepared.isLaidOut() and !outcome.layout_same) try counts.wentBy(element, false);
        return state.pseudoCached(@tagName(part)).?.cached.style;
    }

    /// For any other read, whose reader goes down to the element: its flat parent is the last of the lineage.
    fn below(reader: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance, known: *Known) Error!bool {
        noteAsked(prepared.engine);
        const rare = mayServe(reader, prepared) orelse {
            // (Nothing was ever written down: it says as much of the page as one that was not found.)
            if (prepared.engine.rare) |rare| if (rare.restyles.used == 0) {
                _ = rare.restyles.tries();
            };
            return false;
        };
        const above = if (reader.lineage.getLastOrNull()) |*last| last.node else return false;
        if (node.parent_node != above) return false;
        try learnPaths(reader, prepared, rare);
        const state = element_style.existingOfNode(node) orelse return false;
        return ask(reader, prepared, rare, node, element, state, reader.lineage.items.len - 1, known);
    }

    /// Whether the element that `state` is of had a style that says all of it: nothing that is its own alone is in it.
    fn isCandidate(state: *const ElementStyle) bool {
        const cached: *const element_style.Cached = if (state.cached) |*c| c else return false;
        // (First what an element says that is new in the document: a page that comes asks this of each of its elements for nothing.)
        return cached.rendered == .yes and isStill(state, cached) and state.inline_state != .unparsed and !hasInlineDeclarations(state);
    }

    /// Whether anything is known, of the rules that hold. (Of the pseudo-elements of an element too, which are looked for with it.)
    fn mayServe(reader: *TreeStyleReader, prepared: *const Prepared) ?*StyleEngine.Rare {
        const rare = prepared.engine.rare orelse return null;
        if (rare.restyles.used == 0) return null;
        const mentions = if (rare.mentions) |*m| m else return null;
        const rules = prepared.engine.mentionsEpoch();
        if (mentions.epoch != rules or rare.paths.rules != rules) return null;
        if (reader.run != rare.paths.run) {
            for (reader.lineage.items) |*entry| entry.path = match_sharing.unknown;
            reader.run = rare.paths.run;
        }
        return rare;
    }

    /// Whether the table is of what holds for `reader`: it was asked by it, or something was written down.
    fn isEntered(reader: *const TreeStyleReader, rare: *const StyleEngine.Rare) bool {
        // (Where the reads have their inputs prepared once, these are the same until the root has another style.)
        return reader.restyles_entered and reader.prepared != null and rare.restyles.run == rare.paths.run;
    }

    /// The outcomes are asked for, and written down, from here on for what these inputs are.
    fn enter(reader: *TreeStyleReader, prepared: *const Prepared, rare: *StyleEngine.Rare) void {
        const table = &rare.restyles;
        if (isEntered(reader, rare)) return;
        table.enter(outcomeRules(prepared.engine, &prepared.key), rare.paths.run, outcomeInputs(prepared, reader.root), prepared.isLaidOut());
        reader.restyles_entered = true;
    }

    fn ask(reader: *TreeStyleReader, prepared: *const Prepared, rare: *StyleEngine.Rare, node: *NodeBase, element: *runtime.Instance, state: *ElementStyle, k: usize, known: *Known) Error!bool {
        const engine = prepared.engine;
        const cached = &state.cached.?;
        if (hasOwnPlace(prepared, node, element) or hasFocus(engine, prepared.focused_element, &prepared.key, element, node)) return false;
        // (One that a script has begun since says so itself.)
        if (preparedComponent(prepared, element) != 0) return false;
        const above = &reader.lineage.items[k];
        if (!isPlainAbove(above)) return false;
        if (cached.validFor(prepared.key, false) and cached.parent_serial == above.parent_serial) return false;
        if (!rare.restyles.tries()) return false;
        // What its rules say.
        const data = element_data.ofNode(node) orelse return false;
        const path = try rare.paths.knownPath(engine.allocator, above.path, data, &rare.mentions.?, prepared.active.quirks);
        const answers = rare.paths.answersOf(path) orelse return false;
        reader.found = .{ .node = node, .place = .{ .path = path, .root = above.root } };
        if (answers.hints.any() and !isWithoutHints(answers.hints, data)) return false;
        enter(reader, prepared, rare);
        known.reads = .{};
        const said = askAgain(reader, prepared.document, &answers, above.root.?, node, &known.reads, if (builtin.mode == .debug) null else rare.has_cache.forRead(prepared.dom_version, prepared.key.generation));
        if (said.unfit or known.reads.@"volatile") return false;
        const found = rare.restyles.look(&.{ .path = path, .generated = cached.generated, .answers = said.bits, .parent = above.parent_style.?, .last = cached.style }) orelse return false;
        // One that may keep its serial tells what is below it more than the outcome has.
        if (keepsSerial(cached, &prepared.key, above.parent_serial) and (cached.child_explicit_inheritance or found.customs_moved)) return false;
        known.outcome = found.*;
        known.state = state;
        known.k = k;
        known.place = .{ .path = path, .root = above.root };
        return true;
    }

    /// The paths of those of the reader's lineage that have none yet, which are the last of it.
    fn learnPaths(reader: *TreeStyleReader, prepared: *const Prepared, rare: *StyleEngine.Rare) Error!void {
        const lineage = reader.lineage.items;
        var from = lineage.len;
        while (from > 0 and lineage[from - 1].path == match_sharing.unknown) from -= 1;
        for (lineage[from..], from..) |*entry, i| {
            const place = try pathOfOne(lineage[0..i], .{ .engine = prepared.engine, .active = prepared.active }, &rare.paths, &rare.mentions.?, entry.node);
            entry.path = place.path;
            entry.root = place.root;
        }
    }

    /// The path of `node`, the last of the reader's lineage, for the rules of one of its pseudo-elements, which are to be matched
    /// (`pseudoSharingOf`): a layout asks for that of an element whose own style an update made, and has no path of it yet. Unknown where the
    /// paths are not of the rules that hold.
    fn pathForRules(reader: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase) Error!match_sharing.Path {
        const rare = prepared.engine.rare orelse return match_sharing.unknown;
        const mentions = if (rare.mentions) |*m| m else return match_sharing.unknown;
        const rules = prepared.engine.mentionsEpoch();
        if (reader.lineage.items.len == 0 or mentions.epoch != rules or rare.paths.rules != rules) return match_sharing.unknown;
        const last = &reader.lineage.items[reader.lineage.items.len - 1];
        if (last.node != node) return match_sharing.unknown;
        if (reader.run != rare.paths.run) {
            for (reader.lineage.items) |*entry| entry.path = match_sharing.unknown;
            reader.run = rare.paths.run;
        }
        try learnPaths(reader, prepared, rare);
        return last.path;
    }

    /// The place of `parent` in the reader's lineage, which goes down to it from the nearest element that it has: the style of each on the way
    /// is current. Null where one is not, or is none that `isPlainAbove`.
    fn reach(reader: *TreeStyleReader, prepared: *const Prepared, paths: *match_sharing.Memo, mentions: *match_sharing.Mentions, parent: *NodeBase) Error!?usize {
        if (reader.indexOf(parent)) |k| return if (reader.reusable(k)) k else null;
        var way: [inline_lineage]*NodeBase = undefined;
        var count_of_way: usize = 0;
        var at = parent;
        var k = while (true) {
            if (reader.indexOf(at)) |k| break k;
            if (count_of_way == way.len) return null;
            way[count_of_way] = at;
            count_of_way += 1;
            at = at.parent_node orelse return null;
            if (at.node_type != NodeBase.ELEMENT_NODE or at.is_shadow_host or hidesItsChildren(at)) return null;
        };
        while (count_of_way != 0) : (k += 1) {
            count_of_way -= 1;
            const node = way[count_of_way];
            if (!isPlainAbove(&reader.lineage.items[k])) return null;
            var hit = readerCachedReadAt(reader, prepared, instanceOf(node) orelse return null, node, k) orelse return null;
            hit.entry.path = try paths.knownPath(prepared.engine.allocator, reader.lineage.items[k].path, element_data.ofNode(node) orelse return null, mentions, prepared.active.quirks);
            hit.entry.root = reader.lineage.items[k].root;
            try hit.commit(reader);
        }
        return k;
    }

    /// Who comes to the element: an update, a layout that reads it, or a script.
    const By = enum { update, layout, script };

    /// The element has that style from here on, as if it had been made (`readStyleIn`).
    fn take(self: *const Known, reader: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance, by: By) void {
        const engine = prepared.engine;
        const state = self.state;
        const outcome = &self.outcome;
        const above = reader.lineage.items[self.k];
        const old = &state.cached.?;
        const before = old.*;
        const rare = engine.rare.?;
        rare.paths.noteTaken();
        noteKnown(engine);
        // The match that was kept of it is of the rules before (`takeKept`).
        if (rare.kept_match) |kept| if (kept.node == node) {
            kept.node = null;
        };
        const event = styleChangeEvent(engine, old, prepared.key, false, above.parent_base_serial, false);
        var serial: u32 = nextStyleSerial(prepared.registry, prepared.document);
        var base_serial = if (event != null) serial else before.base_serial;
        // (`readStyleIn` has the same three: its children read the same, they alone hear of it, or all that is below has another number above it. None of the elements
        // that are known is the root.)
        var children_heard = false;
        if (keepsSerial(old, &prepared.key, above.parent_serial)) {
            if (outcome.same_below) {
                serial = before.serial;
                base_serial = before.base_serial;
            } else if (childrenHear(engine, prepared.document, element, node, before.style, outcome.style, false, by != .update)) {
                serial = before.serial;
                base_serial = before.base_serial;
                children_heard = true;
            }
        }
        const reaches_layout = serial != before.serial or children_heard;
        if (outcome.parent_non_inherited) above.parent_state.?.cached.?.child_explicit_inheritance = true;
        const laid_out = prepared.isLaidOut();
        if (laid_out and !outcome.layout_same) noteCounted(engine, node, before.style, outcome.style, before.generated != outcome.generated);
        if (engine.resourceState()) |resources| if (resources.interested()) {
            const shown = resources.font_interested and contentsSkipped(element, before.style) and !contentsSkipped(element, outcome.style);
            resources.styleMade(element, false, before.style, outcome.style, before.generated != outcome.generated, false, shown);
        };
        const layout_was = state.layout;
        outcome.style.retain();
        state.setCached(.{
            .style = outcome.style,
            .key = prepared.key,
            .@"volatile" = false,
            .deps = .{ .any_focus = self.reads.any_focus, .any_hover = self.reads.any_hover, .any_active = self.reads.any_active, .any_target = self.reads.any_target },
            .serial = serial,
            .base_serial = base_serial,
            .parent_serial = above.parent_serial,
            .parent_base_serial = above.parent_base_serial,
            .generated = outcome.generated,
        });
        tellLayout(element, node, state, layout_was.own, .{ .same = outcome.layout_same, .is_moved = outcome.is_moved, .is_zoomed = outcome.is_zoomed, .reaches = reaches_layout, .generated = outcome.generated }, if (!laid_out) .nobody else switch (by) {
            .update => .update,
            .layout => .layout,
            .script => .script,
        });
    }

    /// The same by a read that is no update's.
    fn takeByRead(self: *const Known, reader: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance) Error!void {
        const serial_before = self.state.cached.?.serial;
        self.take(reader, prepared, node, element, if (reader.recalculation != null) .layout else .script);
        // (The update that owes what is in it a walk may not take its serial as theirs: `readStyleIn`.)
        if (self.state.walk.subtree and self.state.cached.?.serial != serial_before) self.state.walk.resolved = true;
        if (reader.counts) |counts| if (reader.recalculation != null and prepared.isLaidOut() and !(self.outcome.layout_same and self.outcome.same_below)) try counts.wentBy(element, !self.outcome.same_below);
    }

    /// What is below the element, which has the style now, begins with it in the lineage of the update's reader.
    fn goOn(self: *const Known, reader: *TreeStyleReader, node: *NodeBase) Error!void {
        const state = self.state;
        const cached = &state.cached.?;
        const style = cached.style;
        const serial = cached.serial;
        const base_serial = cached.base_serial;
        reader.lineage.items.len = self.k + 1;
        try reader.lineage.append(reader.allocator, .{
            .node = node,
            .style = style,
            .serial = serial,
            .reusable = true,
            .parent_style = style,
            .parent_after_change = style,
            .parent_volatile = false,
            .parent_serial = serial,
            .parent_base_serial = base_serial,
            .parent_rendered = .yes,
            .parent_state = state,
            .path = self.place.path,
            .root = self.place.root,
        });
    }

    /// The same for the pseudo-element `part` of an element that `path` is of, whose own style is current.
    fn ofPseudo(prepared: *const Prepared, element: *runtime.Instance, state: *ElementStyle, part: restyle_memo.Key.Part, path: match_sharing.Path) callconv(hot) ?restyle_memo.Outcome {
        const rare = prepared.engine.rare.?;
        const own = &state.cached.?;
        const cached = &(state.partCached(part) orelse return null).cached;
        if (!isStill(state, cached) or preparedComponentOf(prepared, element, @tagName(part)) != 0) return null;
        const found = rare.restyles.find(&.{ .path = path, .part = part, .parent = own.style, .last = cached.style, .was_rendered = cached.rendered }) orelse return null;
        return found.*;
    }

    fn takePseudo(outcome: *const restyle_memo.Outcome, prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance, state: *ElementStyle, part: restyle_memo.Key.Part, by: By) callconv(hot) void {
        const engine = prepared.engine;
        noteKnown(engine);
        const own = &state.cached.?;
        const before = state.partCached(part).?.cached;
        const event = styleChangeEvent(prepared.engine, &before, prepared.key, false, own.base_serial, false);
        const serial: u32 = nextStyleSerial(prepared.registry, prepared.document);
        if (outcome.parent_non_inherited) own.child_explicit_inheritance = true;
        const laid_out = prepared.isLaidOut();
        if (laid_out and !outcome.layout_same) noteCounted(engine, node, before.style, outcome.style, false);
        const layout_was = state.layout;
        outcome.style.retain();
        state.replacePart(part, .{
            .style = outcome.style,
            .key = prepared.key,
            .@"volatile" = false,
            .serial = serial,
            .base_serial = if (event != null) serial else before.base_serial,
            .parent_serial = own.serial,
            .parent_base_serial = own.base_serial,
            .rendered = outcome.rendered,
        });
        if (outcome.layout_same) state.layout.setPart(part, layout_was.partChanged(part)) else if (laid_out and by != .layout) @import("../layout_source.zig").changed(element, .style);
        if (laid_out and before.rendered != .no and outcome.rendered == .no) state.layout.own = true;
        if (outcome.is_moved) @import("../layout_source.zig").changed(element, .transform);
        if (engine.resourceState()) |resources| resources.styleMade(element, true, before.style, outcome.style, before.rendered != outcome.rendered, false, false);
    }

    /// The rules that `answers` has asked again, for `node`.
    fn askAgain(reader: *TreeStyleReader, document: *runtime.Instance, answers: *const match_sharing.Memo.Recorded, root: *NodeBase, node: *NodeBase, reads: *selector_matching.StateReads, has_cache: ?*selector_matching.HasCache) Answers {
        var said: Answers = .{};
        var made: ?selector_matching.StyleMatcher = null;
        for (answers.retests) |*again| {
            if (again.rule.condition != null) return .{ .unfit = true };
            if (!mayBeIn(reader, document, again.rule.own_states, reads)) {
                said.note(false);
                continue;
            }
            const matcher = if (made) |*m| m else make: {
                made = selector_matching.StyleMatcher.in(root, reads, has_cache) orelse return .{ .unfit = true };
                break :make &made.?;
            };
            said.note(matcher.isIn(node, again.rule.own_states) and matchesUnscoped(matcher, node, again.rule, null, again.covered));
        }
        var generated: element_style.Generated = .{};
        for (answers.generated) |step| {
            const name = step.rule.pseudo.?;
            if (generated.has(name)) continue;
            if (step.retest) {
                if (!mayBeIn(reader, document, step.rule.own_states, reads)) {
                    said.note(false);
                    continue;
                }
                const matcher = if (made) |*m| m else make: {
                    made = selector_matching.StyleMatcher.in(root, reads, has_cache) orelse return .{ .unfit = true };
                    break :make &made.?;
                };
                const holds = mayMake(matcher, node, step.rule, name);
                said.note(holds);
                if (!holds) continue;
            }
            generated = generated.with(.of(name));
        }
        return said;
    }

    /// Whether an element may be in `states`, which a rule asks of it before anything else: none is in a document that no pointing device
    /// is at. What was read is written down then, as where they are asked (`StyleMatcher.isIn`).
    fn mayBeIn(reader: *TreeStyleReader, document: *runtime.Instance, states: selector_matching.OwnStates, reads: *selector_matching.StateReads) bool {
        if (!states.hover and !states.active) return true;
        const pointed = reader.pointed orelse asked: {
            const found = for (@import("../pointer_states.zig").everyOf(document)) |designated| {
                if (designated != null) break true;
            } else false;
            reader.pointed = found;
            break :asked found;
        };
        if (pointed or states.visited) return true;
        if (states.hover) reads.any_hover = true else reads.any_active = true;
        return false;
    }
};

/// Whether nothing of an effect is in the style that `cached` is, and none of the element's runs, or did.
fn isStill(state: *const ElementStyle, cached: *const element_style.Cached) bool {
    return !cached.@"volatile" and cached.base == null and cached.animations == 0 and state.animations == null and !cached.deps.was_focused and !cached.deps.container_size and !cached.deps.font_figures;
}

/// Whether `style` begins nothing where the element had the style before that it had. A transition that a style change event (`had_event`) did
/// not begin between two styles begins at no other one between the same two, while none runs or did.
fn beginsNothing(style: *const ComputedStyle, had_event: bool) bool {
    return style.get(.animation_name) != .animation_list and (had_event or !animations.css_transitions.mayBegin(style));
}

/// Whether an element that comes from the one style to the other names a timeline, or did: which element does is written down as its style is made (`noteTimelineNames`).
fn namesTimelines(before: *const ComputedStyle, now: *const ComputedStyle) bool {
    return timeline_names.saysAny(before) or timeline_names.saysAny(now);
}

/// Whether an element is where its path and its parent's style do not say all that its own is made of: the root, one that is in a slot, in a
/// shadow tree or has one, in the top layer, or in a document whose styles ask how large a container is.
fn hasOwnPlace(prepared: *const Prepared, node: *NodeBase, element: *runtime.Instance) bool {
    const parent = node.parent_node orelse return true;
    if (parent.node_type != NodeBase.ELEMENT_NODE or parent.is_shadow_host or node.is_shadow_host) return true;
    if (prepared.engine.rare.?.containers != null or inspector_probes.active()) return true;
    if (hidesItsChildren(parent) or userAgentSlot(node) != .none) return true;
    if (selectKind(element) != .none) return true;
    return if (prepared.top_layer) |layer| layer.inTopLayer(element) else false;
}

/// Whether what is above an element is no more than its entry says.
fn isPlainAbove(above: *const LineageState) bool {
    return !above.parent_volatile and above.parent_rendered == .yes and !above.came and !above.in_container and above.parent_style != null and
        above.path != match_sharing.unknown and above.root != null and above.root.?.node_type == NodeBase.DOCUMENT_NODE;
}

/// Whether the `zoom` of an element is another one. The lengths of all that is in it are too then, whose styles are as they were.
fn zoomDiffers(old: *const ComputedStyle, new: *const ComputedStyle) bool {
    return (old.flags.zoomed or new.flags.zoomed) and !old.get(.zoom).eql(new.get(.zoom));
}

/// How the style of an element differs from its last one, to the layout.
const ForLayout = struct {
    /// Every value that its box is made from is the one that it was.
    same: bool,
    /// The same box is seen somewhere else.
    is_moved: bool,
    is_zoomed: bool,
    /// What inherits from it may have another style.
    reaches: bool,
    generated: element_style.Generated,
};

/// The layout is told of the new style of `element`: all that it hears of one, whether the style was made from its rules or what came of them was known. `own`: the mark
/// that the element's box had to be read again, before it. `by`: whoever made the style, where that says who else comes to what is in the element; `.nobody`: a style that
/// no layout is told of, as nothing is laid out, or the element has no box and had none.
fn tellLayout(element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, own: bool, now: ForLayout, by: enum { update, layout, script, nobody }) void {
    const layout_source = @import("../layout_source.zig");
    if (now.same) state.layout.own = own;
    if (now.is_moved) layout_source.changed(element, .transform);
    if (now.is_zoomed) if (node.documentBase()) |document_base| layout_source.zoomMoved(document_base, node);
    switch (by) {
        .nobody => {},
        .update => layout_source.restyled(element, node, !now.same, now.reaches, now.generated),
        // (A layout's own is of the element that it asks about.)
        .layout, .script => {
            if (!now.same and by == .script) layout_source.changed(element, .style);
            if (now.reaches) layout_source.inheritedChanged(element, node, now.generated);
        },
    }
}

/// Whether the style that is made for `cached` keeps its serial where what is below reads the same in it (`readStyleIn`'s `keep_eligible`).
fn keepsSerial(cached: *const element_style.Cached, key: *const Key, parent_serial: u32) bool {
    return cached.invalidated and cached.keep_serial and !cached.@"volatile" and cached.inputsHold(key.*, false) and cached.parent_serial == parent_serial;
}

/// Whether an element of a kind that may have presentational hints has none of the attributes that they are.
fn isWithoutHints(kinds: match_sharing.HintKinds, data: element_data.View) bool {
    // (Every attribute of a drawing may be one, and a table in quirks mode has one without any.)
    if (kinds.svg or kinds.table_color) return false;
    var it = data.attributeIterator();
    while (it.nextName()) |entry| {
        if (entry.namespace_uri != null) return false;
        for ([_][]const u8{ "class", "id", "title", "role", "tabindex" }) |name| {
            if (std.mem.eql(u8, entry.local_name, name)) break;
        } else if (!std.mem.startsWith(u8, entry.local_name, "data-") and !std.mem.startsWith(u8, entry.local_name, "aria-")) return false;
    }
    return true;
}

/// How many outcomes there may be: some for each style that the document's cache of them makes room for, once it found that they are asked for again.
/// (Three, so that a table for a cache that is nearly full has four places for each, a power of two: with two of them one in sixteen found the four of
/// its row taken.)
fn outcomeRoom(engine: *const StyleEngine) usize {
    const cache = engine.matched_properties orelse return 0;
    return if (cache.room > matched_properties_cache.MatchedPropertiesCache.limit) 3 * @as(usize, cache.room) else 0;
}

/// What the rules are kept by, with the values of their conditions (`cascadeOrHit`'s generation).
fn outcomeRules(engine: *const StyleEngine, key: *const Key) u64 {
    return key.generation +% (engine.buildEpoch() -% engine.generation);
}

fn outcomeInputs(prepared: *const Prepared, root: RootMetrics) matched_properties_cache.Inputs {
    return .{
        .root_font_size = root.font_size,
        .root_line_height = root.line_height,
        .root_vertical = root.vertical,
        .root_upright = root.upright,
        .viewport_width = prepared.active.media.width,
        .viewport_height = prepared.active.media.height,
        .page_color_scheme = prepared.page_color_scheme,
        .preferred_color_scheme = prepared.preferred_color_scheme,
        .forced_colors = prepared.active.media.forced_colors,
        .registered = prepared.registered,
    };
}

/// An update made the style of the element that it is at, the full way: what came of it is written down for the next one that is as this one was.
/// `above`: its flat parent's entry; `cached`: its style before, which it has yet.
noinline fn keepOutcome(res: *const Resolution, prepared: *const Prepared, reader: *TreeStyleReader, above: *const LineageState, node: *NodeBase, element: *runtime.Instance, state: *const ElementStyle, path: match_sharing.Path, cached: *const element_style.Cached, resolved: *const Resolved, had_event: bool, layout_same: bool, is_moved: bool, is_zoomed: bool) void {
    Known.noteAsked(res.engine);
    const said = res.answers orelse return;
    if (said.unfit or !res.from_cache or res.own_blocks or res.starting or res.smil_entry != null or res.smil_computed) return;
    if (!isStill(state, cached) or cached.rendered != .yes or resolved.rendered != .yes or resolved.base != null or resolved.transitions_changed) return;
    if (!isPlainAbove(above) or hasOwnPlace(prepared, node, element) or !beginsNothing(resolved.style, had_event) or namesTimelines(cached.style, resolved.style)) return;
    const rare = res.engine.rare orelse return;
    const table = &rare.restyles;
    Known.enter(reader, prepared, rare);
    const same_customs = sameCustoms(cached.style, resolved.style);
    const same_below = sameForChildren(cached.style, resolved.style, false);
    table.keep(res.engine.allocator, runtime.BrowserScope.ofInstance(res.document), outcomeRoom(res.engine), &.{ .path = path, .generated = cached.generated, .answers = said.bits, .parent = above.parent_style.?, .last = cached.style }, &.{
        .style = resolved.style,
        .generated = res.generated,
        .parent_non_inherited = res.parent_non_inherited,
        .layout_same = layout_same,
        .is_moved = is_moved,
        .is_zoomed = is_zoomed,
        .same_below = same_below and same_customs,
        .customs_moved = same_below and !same_customs,
    });
}

/// The same of a pseudo-element. `own`: its element's style, which is current.
noinline fn keepPseudoOutcome(res: *const Resolution, name: []const u8, state: *const ElementStyle, own: *const element_style.Cached, cached: *const element_style.Cached, resolved: *const Resolved, reads: *const selector_matching.StateReads, had_event: bool, layout_same: bool, is_moved: bool) void {
    const part = restyle_memo.Key.Part.of(name) orelse return;
    if (reads.beyond_path or reads.@"volatile" or res.beyond_path or !res.from_cache or res.own_blocks or res.starting) return;
    if (!isStill(state, cached) or own.@"volatile" or own.base != null or own.rendered != .yes or resolved.base != null or resolved.transitions_changed or !beginsNothing(resolved.style, had_event) or namesTimelines(cached.style, resolved.style)) return;
    const rare = res.engine.rare orelse return;
    // (Its element's style was looked for there, or written down: they are of these rules. Of other inputs the table may be yet: then its element's style, which is
    // made of the inputs that hold, is another one than any that an element has once the ones before are back.)
    if (rare.restyles.rules != outcomeRules(res.engine, &res.key)) return;
    rare.restyles.keep(res.engine.allocator, runtime.BrowserScope.ofInstance(res.document), outcomeRoom(res.engine), &.{ .path = res.pseudo_path, .part = part, .parent = own.style, .last = cached.style, .was_rendered = cached.rendered }, &.{
        .style = resolved.style,
        .rendered = resolved.rendered,
        .parent_non_inherited = res.parent_non_inherited,
        .layout_same = layout_same,
        .is_moved = is_moved,
    });
}

/// Debug builds: an element that would have taken `known` was resolved the full way, and has `cached`: the same came of it.
fn checkKnown(engine: *const StyleEngine, known: *const restyle_memo.Outcome, cached: *const element_style.Cached, whose: []const u8) void {
    const difference = if (known.style == cached.style) null else matched_properties_cache.differenceBetween(engine.allocator, known.style, cached.style) catch null;
    if (difference == null and known.generated == cached.generated and known.rendered == cached.rendered) return;
    if (difference) |d| switch (d) {
        .longhand => |l| std.debug.print("{s}: {t} differs\n", .{ whose, l }),
        .custom => |name| std.debug.print("{s}: {s} differs: '{s}' and '{s}'\n", .{ whose, name, if (known.style.customValue(name)) |v| v.bytes else "", if (cached.style.customValue(name)) |v| v.bytes else "" }),
        else => std.debug.print("{s}: {t}\n", .{ whose, d }),
    };
    std.debug.print("generated {} and {}, rendered {t} and {t}\n", .{ known.generated, cached.generated, known.rendered, cached.rendered });
    @panic("an element was given the outcome of another one, and its own is another");
}

/// A read a TreeStyleReader answers by pointer (`readerCachedRead`): the
/// lineage entry the read leaves the reader with, below its `k`th.
const ReaderHit = struct {
    /// The index of the element's flat parent in the reader's lineage.
    k: usize,
    /// The element's entry, `style` its cached style - the answer.
    entry: LineageState,

    /// The reader's lineage after the read: through the parent, then the
    /// element - what the full path leaves (`resolvedStyleWith`).
    fn commit(self: *const ReaderHit, r: *TreeStyleReader) Error!void {
        // Set directly: shrinkRetainingCapacity's 0xaa fill of the dropped
        // entries in ReleaseSafe was most of a read's cost here.
        // shrinkRetainingCapacity's own check, kept.
        invariant.assert(self.k < r.lineage.items.len, @src());
        r.lineage.items.len = self.k + 1;
        try r.lineage.append(r.allocator, self.entry);
    }
};

/// `readGeneration` on the prepared registry (GitHub #669): the same
/// epoch, rolled the same way, without finding the registry again. Debug
/// builds find it again and check the two agree ([ruling itext669-2]).
fn preparedGeneration(p: *const Prepared) u64 {
    const generation = p.engine.generation +% animations.effect_stack.beginStyleReadOn(p.registry);
    if (builtin.mode == .debug) invariant.assert(generation == readGeneration(p.engine, p.document), @src());
    return generation;
}

/// The serial of a style that was just made in `document` (effect_stack.nextStyleSerial), as a cached style keeps it: on `found`, the
/// registry that was found for the read. An update makes a style for each element that it comes to, and each of them looked the registry
/// up through the realm's tab (GitHub #2333). Debug builds find it again and check that the two agree.
fn nextStyleSerial(found: ?*animations.registry.Registry, document: *runtime.Instance) u32 {
    const registry = found orelse animations.registry.of(document.ctx);
    if (builtin.mode == .debug) invariant.assert(registry == animations.registry.of(document.ctx), @src());
    return @truncate(animations.effect_stack.nextStyleSerialOn(registry));
}

/// effect_stack.component of (`element`, `pseudo`) on the resolution's
/// prepared registry when the element is of the document's realm (R3-5:
/// no registry lookup per resolution), else on its own realm's. Made after
/// the style change events, which can start or cancel a transition.
fn animationComponent(res: *const Resolution, element: *runtime.Instance, pseudo: ?[]const u8) u64 {
    if (element.ctx != res.document.ctx or res.registry == null) return animations.effect_stack.component(element, pseudo);
    const component = animations.effect_stack.readerOn(res.registry).component(element, pseudo);
    if (builtin.mode == .debug) invariant.assert(component == animations.effect_stack.component(element, pseudo), @src());
    return component;
}

/// `element`'s own animation component (effect_stack.component), read on
/// the prepared registry when the element is of the document's realm - an
/// adopted node can be of another, whose registry it finds itself. The
/// reader is made again for each read: a read that resolves a style can
/// start or cancel a transition. Debug builds find the registry again and
/// check the two agree ([ruling itext669-2]).
fn preparedComponent(p: *const Prepared, element: *runtime.Instance) u64 {
    return preparedComponentOf(p, element, null);
}

/// The same of one of its pseudo-elements.
fn preparedComponentOf(p: *const Prepared, element: *runtime.Instance, pseudo: ?[]const u8) callconv(hot) u64 {
    if (element.ctx != p.document.ctx) return animations.effect_stack.reader(element).component(element, pseudo);
    const animated = animations.effect_stack.readerOn(p.registry).component(element, pseudo);
    if (builtin.mode == .debug) invariant.assert(animated == animations.effect_stack.reader(element).component(element, pseudo), @src());
    return animated;
}

/// GitHub #655: the read of `element` through reader `r` when its flat
/// parent is an entry the reader holds and may start below (in a tree-order
/// walk, every read but the first), and its own cached style holds under the
/// prepared key: the cached style, read by pointer - what a browser reads
/// from the box its one style flush left (Blink's element_inner_text.cc
/// reads LayoutText::Style() after UpdateStyleAndLayoutForNode; Gecko's
/// Range::GetInnerTextNoFlush reads frames after FlushPendingNotifications;
/// WebKit's TextIterator reads renderers after
/// updateLayoutIgnorePendingStylesheets). Exactly the checks
/// `resolvedStyleWith`'s loop makes of a one-entry lineage below a reused
/// ancestor before it takes an entry's cache - its parent's state from the
/// reader's entry (`parent_volatile`, `parent_serial`), its own cache's
/// key (`Cached.validFor`), focus, animation component and parent serial -
/// so the answer is the one that loop gives, with no Resolution set up, no
/// lineage list allocated and nothing matched. Null: take the full path.
/// Debug builds take the full path anyway and check the two agree
/// (`checkReaderHit`).
/// Debug builds (GitHub #669 B1): the first check the per-element read
/// would fail for `element`'s cache under `p`'s inputs, or null - what a
/// proven read is checked against (`TreeStyleReader.provenStyle`).
fn explainInvalid(p: *const Prepared, element: *runtime.Instance, node: *NodeBase) ?ReadCheck {
    const counts = p.counts orelse return .dom_version;
    if (counts.version.tree != p.dom_version) return .dom_version;
    if (p.engine.styleTreeVersionFrom(counts.version.tree) != p.key.tree_version) return .style_tree_version;
    if (readGeneration(p.engine, p.document) != p.key.generation) return .generation;
    if (p.engine.slotVersion() != p.key.slot_version) return .slot_version;
    const state = element_style.existingOf(element) orelse return .has_cache;
    const cached = state.cached orelse return .has_cache;
    if (cached.@"volatile") return .cache_volatile;
    if (!cached.validFor(p.key, hasFocus(p.engine, p.focused_element, &p.key, element, node))) return .key_and_focus;
    if (cached.animations != animations.effect_stack.reader(element).component(element, null)) return .animations;
    var slotted = false;
    switch (flatParent(node, &slotted)) {
        .element => |parent| {
            const parent_element = instanceOf(parent) orelse return .lineage_entry;
            const parent_state = element_style.existingOf(parent_element) orelse return .lineage_entry;
            const parent_cached = parent_state.cached orelse return .lineage_entry;
            if (parent_cached.@"volatile") return .parent_volatile;
            // The loop's picker step (HTML 15.5.16): a drop-down select's
            // children but its select button inherit from its
            // ::picker(select), so their caches hold the picker's serial -
            // and the read takes the picker's cache only while pseudoStyle's
            // checks of it hold.
            if (holderOf(parent_element, node)) |name| {
                const holder = parent_state.pseudoCached(name) orelse return .lineage_entry;
                if (holder.cached.@"volatile") return .parent_volatile;
                if (!holder.cached.validFor(p.key, false)) return .key_and_focus;
                if (holder.cached.animations != animations.effect_stack.reader(parent_element).component(parent_element, name)) return .animations;
                if (holder.cached.parent_serial != parent_cached.serial) return .parent_serial;
                if (cached.parent_serial != holder.cached.serial) return .parent_serial;
                return null;
            }
            if (cached.parent_serial != parent_cached.serial) return .parent_serial;
        },
        .root, .none => {},
    }
    return null;
}

/// `is_below`: the reader has the element's parent.
fn readerCachedRead(r: *const TreeStyleReader, prepared: *const Prepared, element: *runtime.Instance, node: *NodeBase, is_below: *bool) ?ReaderHit {
    var slotted = false;
    const parent = switch (flatParent(node, &slotted)) {
        .element => |p| p,
        .root, .none => return null,
    };
    const k = r.indexOf(parent) orelse return null;
    is_below.* = true;
    return readerCachedReadAt(r, prepared, element, node, k);
}

/// Whether `node`'s style is as it was, and each one above it, asked from the element up: the one below has the number of the one that it inherits from
/// (`Cached.parent_serial`). Its state then. For a read without a reader: a change of a card costs the read of another one nothing but the way up (GitHub #1983).
noinline fn isAsItWas(prepared: *const Prepared, node: *NodeBase) ?*ElementStyle {
    const own = element_style.existingOfNode(node) orelse return null;
    var at = node;
    var state = own;
    while (true) {
        const element = instanceOf(at) orelse return null;
        const cached: *const element_style.Cached = if (state.cached) |*c| c else return null;
        if (!isCurrentIn(prepared, element, at, cached)) return null;
        // (What is in one has the style of its picker over it.)
        if (at != node and selectKind(element) == .drop_down) return null;
        var slotted = false;
        switch (flatParent(at, &slotted)) {
            .element => |parent| {
                const above = element_style.existingOfNode(parent) orelse return null;
                if (above.cached == null or above.cached.?.serial != cached.parent_serial) return null;
                at = parent;
                state = above;
            },
            .root => return if (cached.parent_serial == 0) own else null,
            .none => return null,
        }
    }
}

/// `readStyleIn`'s `must_resolve` of one style, but for the number of the one above.
fn isCurrentIn(prepared: *const Prepared, element: *runtime.Instance, node: *NodeBase, cached: *const element_style.Cached) callconv(hot) bool {
    return !cached.@"volatile" and cached.validFor(prepared.key, hasFocus(prepared.engine, prepared.focused_element, &prepared.key, element, node)) and cached.animations == preparedComponent(prepared, element);
}

/// Whether what animates `element` is as it was when its style was made, `component` then. (The style of its `::before`, made since its own was asked for, may have begun a transition: its own
/// is an old one then, if it has one too.)
fn isStillAnimated(prepared: *const Prepared, element: *runtime.Instance, component: @FieldType(element_style.Cached, "animations")) bool {
    return component == 0 or component == preparedComponent(prepared, element);
}

/// Goes down to `node` as far as each style is as it was, from the nearest element above it that the reader has, or from the root, and has those in the reader's lineage. The read of `node` itself where
/// that is as it was too (`readerCachedRead`, which asks where its parent is the last one).
noinline fn downTo(r: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase) Error!?ReaderHit {
    Known.noteAsked(prepared.engine);
    var way: [inline_lineage]*NodeBase = undefined;
    var count: usize = 0;
    var at = node;
    var k: usize = while (true) {
        if (count == way.len) return null;
        way[count] = at;
        count += 1;
        var slotted = false;
        switch (flatParent(at, &slotted)) {
            .element => |parent| {
                if (r.indexOf(parent)) |k| {
                    // (That was asked already.)
                    if (count == 1 or !r.reusable(k)) return null;
                    break k;
                }
                at = parent;
            },
            .root => {
                if (count == 1 or !try beginAtRoot(r, prepared, at)) return null;
                count -= 1;
                break 0;
            },
            .none => return null,
        }
    };
    while (true) : (k += 1) {
        count -= 1;
        const next = way[count];
        const hit = readerCachedReadCheck(r, prepared, instanceOf(next) orelse return null, next, k) orelse return null;
        if (count == 0) return hit;
        if (builtin.mode == .debug) if (prepared.engine.rare) |rare| {
            rare.lineage_entries += 1;
        };
        try hit.commit(r);
    }
}

/// The reader's lineage begins with `node`, the root element, whose style is as it was; false, and nothing is another, where it is not.
fn beginAtRoot(r: *TreeStyleReader, prepared: *const Prepared, node: *NodeBase) Error!bool {
    const element = instanceOf(node) orelse return false;
    const state = element_style.existingOfNode(node) orelse return false;
    const cached: *const element_style.Cached = if (state.cached) |*c| c else return false;
    if (cached.parent_serial != 0 or !isCurrentIn(prepared, element, node, cached) or selectKind(element) == .drop_down) return false;
    r.lineage.items.len = 0;
    try r.lineage.append(r.allocator, .{
        .node = node,
        .style = cached.style,
        .serial = cached.serial,
        .reusable = true,
        .parent_style = cached.style,
        .parent_after_change = cached.base orelse cached.style,
        .parent_volatile = false,
        .parent_serial = cached.serial,
        .parent_base_serial = cached.base_serial,
        .parent_rendered = cached.rendered,
        .parent_state = state,
    });
    r.root = .of(cached.style);
    r.restyles_entered = false;
    return true;
}

/// `readerCachedRead` below lineage entry `k`, the element's flat parent's.
fn readerCachedReadAt(r: *const TreeStyleReader, prepared: *const Prepared, element: *runtime.Instance, node: *NodeBase, k: usize) ?ReaderHit {
    const hit = readerCachedReadCheck(r, prepared, element, node, k);
    if (builtin.mode == .debug and hit == null) if (prepared.engine.rare) |rare| {
        rare.reader_pointer_misses += 1;
    };
    return hit;
}

/// `readerCachedReadAt`'s check itself.
inline fn readerCachedReadCheck(r: *const TreeStyleReader, prepared: *const Prepared, element: *runtime.Instance, node: *NodeBase, k: usize) ?ReaderHit {
    if (!r.reusable(k)) return null;
    const above = &r.lineage.items[k];
    // The loop's `must_resolve`, for its one entry: a volatile parent, no
    // cache, a volatile cache, a cache whose key or focus moved, an
    // animation component that moved, or a parent resolved again since.
    if (above.parent_volatile) return null;
    const state = element_style.existingOfNode(node) orelse return null;
    const cached: *const element_style.Cached = if (state.cached) |*c| c else return null;
    if (cached.@"volatile") return null;
    if (!cached.validFor(prepared.key, hasFocus(prepared.engine, prepared.focused_element, &prepared.key, element, node))) return null;
    if (cached.animations != preparedComponent(prepared, element)) return null;
    if (cached.parent_serial != above.parent_serial) return null;
    // The entry the loop appends after taking the cache: the state below
    // it, for the reads under it.
    return .{ .k = k, .entry = .{
        .node = node,
        .style = cached.style,
        .serial = cached.serial,
        .reusable = !cached.@"volatile" and holderName(element) == null,
        .parent_style = cached.style,
        .parent_after_change = cached.base orelse cached.style,
        .parent_volatile = cached.@"volatile",
        .parent_serial = cached.serial,
        .parent_base_serial = cached.base_serial,
        .parent_rendered = cached.rendered,
        .parent_state = state,
    } };
}

/// Debug builds: the full path's answer for a read `readerCachedRead`
/// answered (`hit`) - its element's cached style `own`, and the entry it
/// left the reader with - is the pointer read's.
fn checkReaderHit(hit: ReaderHit, r: *const TreeStyleReader, own: *const element_style.Cached) void {
    if (own.style != hit.entry.style or own.serial != hit.entry.serial) invariant.fail(@src(), "the reader's pointer read answered a style the full resolution did not");
    if (r.lineage.items.len != hit.k + 2) invariant.fail(@src(), "the reader's pointer read left another lineage than the full resolution");
    const left = r.lineage.items[hit.k + 1];
    if (!std.meta.eql(left, hit.entry)) invariant.fail(@src(), "the reader's pointer read left another lineage entry than the full resolution");
}

/// Whether `b`, an element's style resolved again, reads the same to its
/// children (and pseudo-elements) as `a`, the one they inherited from:
/// Blink's ComputedStyle::ComputeDifferenceIgnoringInheritedFirstLineStyle
/// below kInherited, after which ApplyComputedStyleDiff (element.cc) leaves
/// the children alone. Every inherited value and the style's other fields
/// (color scheme, box context, flags, registrations, and what the font size
/// comes from, which a monospace text asks where that is as large as before:
/// GitHub #1490) must match; the inherited custom properties are the caller's to
/// compare (`sameCustoms`).
/// The non-inherited values, those of registered custom properties that say
/// so among them, may differ, except where a child reads one:
/// - `inherit` of a non-inherited value (`explicit`: the style's
///   child_explicit_inheritance; Blink ChildHasExplicitInheritance);
/// - its display, which blockifies a flex or grid container's children
///   (`Flags.holds`; Blink kDescendantAffecting on a
///   BlockifiesChildren change) and takes a display: none subtree out of
///   rendering;
/// - a query container's (container-type, container-name): its
///   descendants' @container queries read them and the container's values.
/// The cascade reads nothing else of the parent's (css/cascade.zig: its
/// inherited values, display, color and fonts).
fn sameForChildren(a: *const ComputedStyle, b: *const ComputedStyle, explicit: bool) bool {
    if (a == b) return true;
    if (!(a.inheritedEqual(b) and a.flags == b.flags and a.registered == b.registered and a.font_size_origin == b.font_size_origin)) return false;
    if (explicit and !CustomProperties.eql(a.custom_own, b.custom_own)) return false;
    if (a.nonInheritedEqual(b)) return true;
    if (explicit) return false;
    if (!a.display().eql(b.display())) return false;
    // A child's lone `legacy` computes to its parent's legacy justify-items
    // (Align 3 7.1; Blink: a JustifyItems change is kInherited).
    if (!a.get(.justify_items).eql(b.get(.justify_items))) return false;
    if (isQueryContainer(a) or isQueryContainer(b)) return false;
    return true;
}

/// Whether no child reads another value of an element that is animated, or was, than of its last style (`sameForChildren`): the frames of an `opacity` had
/// every element below it styled again, each time to the style that it had (GitHub #2272). `changed`: more moved than the time of its effects. A
/// transition of a child begins at what the base style of its parent says, so that has to be the same for them too then.
fn keepsChildren(engine: *StyleEngine, old: *const element_style.Cached, new: *const Resolved, changed: bool) bool {
    if (old.rendered != new.rendered) return false;
    // An @container query for a style asks for any value of the elements around it.
    const features = (engine.invalidationFeatures() catch null) orelse return false;
    if (features.asks_styles) return false;
    if (!sameForChildren(old.style, new.style, old.child_explicit_inheritance)) return false;
    if (changed) {
        const before = old.base orelse old.style;
        const after = new.base orelse new.style;
        if (!sameForChildren(before, after, old.child_explicit_inheritance) or !CustomProperties.eql(before.custom, after.custom)) return false;
    }
    return sameCustoms(old.style, new.style);
}

/// `element`'s style comes out as `style`, of which a child may read another value than
/// of `old`, and all that is below it matches as it did (GitHub #1929): its children in
/// the flat tree are resolved again, and what is below one of them only where that one
/// comes out as another for its own children. The padding of a body, of which one child
/// says `inherit`, had the whole page resolved again. (So Blink's StyleRecalcChange goes
/// from an element to its children, and on from there by what each of them comes to.)
/// False where something further below reads its values itself. `tell`: the layout is
/// told of each. An update comes to them next, and tells it of those that have another
/// value for their boxes (layout_source.restyled): of the link in each title of a page
/// whose titles get another colour it was told for nothing, and read its style again.
fn childrenHear(engine: *StyleEngine, document: *runtime.Instance, element: *runtime.Instance, node: *NodeBase, old: *const ComputedStyle, style: *ComputedStyle, is_root: bool, tell: bool) bool {
    // Nobody reads a value of it.
    if (!is_root and custom_carry.isLeaf(node)) return true;
    // Lengths in `rem` and the page's color scheme are made of the root element's.
    if (is_root and !(old.inheritedEqual(style) and old.flags == style.flags)) return false;
    // An @container query asks the nearest container that has a name, or a kind; and
    // one for a style asks any element, whose values its own lengths are made of.
    if (isQueryContainer(old) or isQueryContainer(style)) return false;
    const features = (engine.invalidationFeatures() catch null) orelse return false;
    if (features.asks_styles) return false;
    // A highlight's style inherits from those of all the elements above.
    if (engine.rare) |rare| if (rare.highlights_read) return false;
    // Its options inherit from its picker.
    if (selectKind(element) == .drop_down) return false;
    if (!sameCustoms(old, style)) return false;
    return invalidation.markChildren(node, instance_bridge.getNodeBase(document) orelse return false, tell);
}

/// Whether `new`, an element's style resolved again, has the inherited custom
/// properties that `old`, its last one, has. It then has them in the record that
/// the styles below hold, if it can: what is compared by address stays the same.
fn sameCustoms(old: *const ComputedStyle, new: *ComputedStyle) bool {
    if (old.custom == new.custom) return true;
    if (!CustomProperties.eql(old.custom, new.custom)) return false;
    new.takeSameCustom(old.custom);
    return true;
}

/// `element`'s style comes out as `style`, which differs from `old`'s in its custom
/// properties alone, as far as a child reads it (GitHub #1043): the styles below it
/// that read none of the ones with another value have them from here on, and the
/// others are resolved again (custom_carry.zig). False when all of them have to be.
noinline fn carryCustoms(res: *Resolution, element: *runtime.Instance, node: *NodeBase, old: *const element_style.Cached, style: *ComputedStyle, is_root: bool) bool {
    // Nobody has a value from it.
    if (custom_carry.isLeaf(node)) return true;
    if (holderName(element) != null) return false;
    if (res.engine.rare) |rare| if (rare.highlights_read) return false;
    const sets = if (res.engine.matched_properties) |cache| &cache.custom_reads else return false;
    var room: [64 * @sizeOf(u32)]u8 align(@alignOf(u32)) = undefined;
    var first: std.heap.BufferFirstAllocator = .init(&room, res.allocator);
    const lists = first.allocator();
    var names: std.ArrayList(u32) = .empty;
    defer names.deinit(lists);
    css.custom_reads.differing(lists, old.style.custom, style.custom, &names) catch return false;
    // Another record of the same values. The styles below have them in the old one, which is
    // the element's again if it stands over the parent's values of now as it did over the
    // ones before: a value that the element declares may have been its parent's then, and
    // no value of the element's own in that record.
    if (names.items.len == 0) {
        if (old.style.custom) |record| if (style.custom) |now| if (record.declaresAll(now)) style.takeSameCustom(record);
        return true;
    }
    if (containersAskFor(res.active, names.items)) return false;
    var checking: CarryCheck = if (builtin.mode == .debug) .{ .res = res.*, .root = if (is_root) style else null } else {};
    var job: custom_carry.Job = .{
        .allocator = res.allocator,
        .document = instance_bridge.getNodeBase(res.document) orelse return false,
        .key = res.key,
        .names = names.items,
        .reading = sets.reading(names.items),
        .check = if (builtin.mode == .debug) .{ .context = &checking, .style = CarryCheck.run } else {},
    };
    const done = custom_carry.carry(&job, node, old.serial, old.style.custom, style) catch false;
    if (builtin.mode == .debug) if (res.engine.rare) |rare| {
        rare.carried_styles += job.carried;
    };
    return done;
}

/// Debug builds: a style that took a custom property's new value is what its rules,
/// matched again, and its cascade make of it - every longhand, every custom property
/// by name and the header's flags. A difference is a wrong computed value: a read of
/// its parent's that `custom_reads` does not hold.
const CarryCheck = if (builtin.mode == .debug) struct {
    /// The resolution that the value came from, for what it knows of the document.
    res: Resolution,
    /// The document element's style, when that is whose value it is.
    root: ?*const ComputedStyle,

    fn run(context: *anyopaque, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, style: *const ComputedStyle, parent: *const ComputedStyle) void {
        const self: *CarryCheck = @ptrCast(@alignCast(context));
        const element = instanceOf(node) orelse return;
        var res: Resolution = .{
            .allocator = self.res.allocator,
            .document = self.res.document,
            .engine = self.res.engine,
            .active = self.res.active,
            .key = self.res.key,
            .focused_element = self.res.focused_element,
            .root_font_size = self.res.root_font_size,
            .root_line_height = self.res.root_line_height,
            .root_vertical = self.res.root_vertical,
            .root_upright = self.res.root_upright,
            .page_color_scheme = self.res.page_color_scheme,
            .preferred_color_scheme = self.res.preferred_color_scheme,
            .registered = self.res.registered,
            .top_layer = self.res.top_layer,
            .top_layer_read = self.res.top_layer_read,
            .registry = self.res.registry,
        };
        defer res.deinit();
        if (self.root) |root| res.takeRootMetrics(root);
        // One that its own focus or DevTools gives other rules is resolved again.
        if (forcedStartingStyle(element) or state.cached.?.deps.was_focused != res.isFocused(element, node)) return;
        // Every rule is matched here, those that the update's ancestor filter
        // rejected too: what they read, the style does not hang on.
        var reads: selector_matching.StateReads = .{ .checks = true };
        var scratch: KeyScratch = undefined;
        collectMatchedWith(false, &scratch, &res, element, node, state, pseudo, &reads) catch return;
        // SVG's animated values are above the cascade that is run here.
        if (res.smil_entry != null or res.smil_computed) return;
        var providers: Providers = .of(&res, element, node, pseudo);
        const fresh = css.cascade.cascade(contextOf(&res, &providers, element, pseudo, parent, false), res.matched.items) catch return;
        defer fresh.destroy();
        const difference = matched_properties_cache.differenceBetween(res.allocator, style, fresh) catch return;
        if (difference) |d| switch (d) {
            .longhand => |l| std.debug.panic("a style that took a custom property's new value differs from the cascade in {s}", .{@tagName(l)}),
            .custom => |name| std.debug.panic("a style that took a custom property's new value differs from the cascade in custom property {s}", .{name}),
            .flags => std.debug.panic("a style that took a custom property's new value differs from the cascade in its header flags", .{}),
            .uncacheable => {},
        };
    }
} else void;

/// A container a descendant's @container query can find (CSS Conditional 5
/// §7: a container-type, or a container-name, makes one).
fn isQueryContainer(style: *const ComputedStyle) bool {
    if (style.keyword(.container_type) != .normal) return true;
    const name = style.get(.container_name);
    return !(name == .keyword and name.keyword == .none);
}

/// The cached style of `element`'s pseudo-element `p`, resolved again when
/// stale. A pseudo-element's style inherits from its originating element's
/// (`state.cached`, already current). H-R3-ENGINE-KEY.
fn pseudoStyle(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, p: []const u8, animation_reader: *animations.effect_stack.Reader, generation: *?u64) ResolveError!*const element_style.Cached {
    if (view_transition_tree.around(element, p)) |outer| {
        // CSS View Transitions 1 3.2: one that is in another "inherits from" that, as an element from the one around it.
        const name = try outer.allocName(res.allocator);
        defer res.allocator.free(name);
        const around: Around = .of(try pseudoStyle(res, element, node, state, name, animation_reader, generation));
        if (currentPseudoStyle(res, element, state, p, &around, animation_reader)) |cached| return cached;
        return resolvePseudoStyle(res, element, node, state, p, &around, null, animation_reader, generation);
    }
    const own: Around = .of(&state.cached.?);
    const kept = currentPseudo(res, element, state, p, &own, animation_reader);
    if (kept) |it| if (it.above == 0) return &it.cached;
    if (kept == null and !isHighlightPseudo(p)) return resolvePseudoStyle(res, element, node, state, p, &own, null, animation_reader, generation);
    return highlightStyle(res, .{ .element = element, .node = node, .state = state }, kept, p, animation_reader, generation);
}

/// `pseudoStyle` of the highlight pseudo-element `p` of `of`. `kept`: the one that is there, where `of` itself has nothing against it.
///
/// CSS Pseudo 4 §3.5: a highlight pseudo-element inherits from the same highlight of its originating element's parent element. So one is as it was where each
/// of those above it is, which each says of the next (`PseudoCached.above`). The elements' own styles do not tell: they stay the same where a rule for the
/// highlight alone comes or goes (GitHub #2629). One loop up to the root, for the outermost one that is another now, and one down from there, with no frame a
/// level (GitHub #796). The way up ends at one that a read before this found right, if nothing has changed since: a picture asks for that of each text.
noinline fn highlightStyle(res: *Resolution, of: Originating, kept: ?*const element_style.PseudoCached, p: []const u8, animation_reader: *animations.effect_stack.Reader, generation: *?u64) ResolveError!*const element_style.Cached {
    const rare = try res.engine.ensureRare();
    rare.highlights_read = true;
    const stale = staleHighlights(&res.key, of, kept, p, animation_reader, if (res.prepared) |prepared| knownHighlights(prepared, rare) else null);
    if (stale == 0) return &kept.?.cached;
    var there: std.ArrayListUnmanaged(Originating) = .empty;
    defer there.deinit(res.allocator);
    try there.ensureTotalCapacity(res.allocator, stale);
    var at = of;
    there.appendAssumeCapacity(at);
    while (there.items.len < stale) {
        at = highlightParent(at.node).?;
        there.appendAssumeCapacity(at);
    }
    var inherited: ?*const element_style.Cached = if (highlightParent(at.node)) |up| &up.state.pseudoCached(p).?.cached else null;
    while (true) {
        const one = there.pop().?;
        const serial = if (inherited) |above| above.serial else element_style.PseudoCached.nobody;
        const cached = try resolvePseudoStyle(res, one.element, one.node, one.state, p, &.of(&one.state.cached.?), if (inherited) |above| above.style else null, animation_reader, generation);
        one.state.pseudoCached(p).?.above = serial;
        if (there.items.len == 0) return cached;
        inherited = cached;
    }
}

/// How many of the highlights `p`, from `of`'s on up, are to be resolved: up to the outermost one that is another now. None, where `kept`, `of`'s own as `of` has
/// it, is as it was with all above it. The styles of the elements are current.
fn staleHighlights(key: *const Key, of: Originating, kept: ?*const element_style.PseudoCached, p: []const u8, animation_reader: *const animations.effect_stack.Reader, known: ?*KnownHighlights) usize {
    if (kept) |it| if (known) |there| if (there.has(it)) {
        if (builtin.mode != .debug) return 0;
    };
    var stale: usize = 0;
    var passed: [KnownHighlights.most]*const element_style.PseudoCached = undefined;
    var at = of;
    var its = kept;
    var count: usize = 1;
    while (true) : (count += 1) {
        const parent = highlightParent(at.node);
        const above = if (parent) |up| keptHighlight(key, up, p, animation_reader) else null;
        const serial = if (parent == null) element_style.PseudoCached.nobody else if (above) |one| one.cached.serial else 0;
        if (its == null or its.?.above != serial) {
            stale = count;
            if (builtin.mode == .debug) if (its) |it| if (known) |there| if (there.has(it)) invariant.fail(@src(), "a highlight that was known to be right is another one");
        } else if (count <= passed.len) passed[count - 1] = its.?;
        at = parent orelse break;
        if (above) |one| if (known) |there| if (there.has(one)) {
            if (builtin.mode != .debug) break;
        };
        its = above;
    }
    if (stale == 0) if (known) |there| for (passed[0..@min(count, passed.len)]) |one| there.note(one);
    return stale;
}

/// The highlights that reads have found right, with all above them, since the styles of the document were last others: some of them, by where each is kept.
/// A style that is made moves the serial of the stamp, and what is kept moves only then.
const KnownHighlights = struct {
    stamp: ProofStamp,
    found: [most]?*const element_style.PseudoCached = @splat(null),

    const most = 64;

    fn slotOf(one: *const element_style.PseudoCached) callconv(hot) usize {
        return (@intFromPtr(one) >> 4) *% 0x9e3779b97f4a7c15 >> 58;
    }

    fn has(self: *const KnownHighlights, one: *const element_style.PseudoCached) bool {
        return self.found[slotOf(one)] == one;
    }

    fn note(self: *KnownHighlights, one: *const element_style.PseudoCached) void {
        self.found[slotOf(one)] = one;
    }
};

/// What is known for the document as it is now. Null: nothing can be, as with no memory for it, or where nobody counts the styles that are made.
fn knownHighlights(prepared: *const Prepared, rare: *StyleEngine.Rare) ?*KnownHighlights {
    const now = readStampOf(prepared) orelse return null;
    if (rare.known_highlights) |known| {
        if (!known.stamp.eql(now)) known.* = .{ .stamp = now };
        return known;
    }
    const known = prepared.engine.allocator.create(KnownHighlights) catch return null;
    known.* = .{ .stamp = now };
    rare.known_highlights = known;
    return known;
}

/// What `of` keeps of the highlight `p`, when it is current as far as `of` says. (`currentPseudo` for each element above one whose highlight is read.)
fn keptHighlight(key: *const Key, of: Originating, p: []const u8, animation_reader: *const animations.effect_stack.Reader) ?*const element_style.PseudoCached {
    const own = &of.state.cached.?;
    const kept = for (of.state.pseudo.items) |*one| {
        if (one.above != 0 and std.mem.eql(u8, one.name, p)) break one;
    } else return null;
    const cached = &kept.cached;
    if (cached.parent_serial != own.serial or cached.@"volatile" or own.@"volatile" or !cached.validFor(key.*, false)) return null;
    return if (cached.animations == animation_reader.component(of.element, p)) kept else null;
}

/// An element whose pseudo-element's style is asked for.
const Originating = struct { element: *runtime.Instance, node: *NodeBase, state: *ElementStyle };

/// What a pseudo-element inherits from: its originating element, or for one in the tree of a view transition the pseudo-element around it. A copy, since the list that the second one is in may grow.
const Around = struct {
    style: *const ComputedStyle,
    base: ?*const ComputedStyle,
    serial: u32,
    base_serial: u32,
    rendered: element_style.Rendered,
    @"volatile": bool,

    fn of(cached: *const element_style.Cached) Around {
        return .{ .style = cached.style, .base = cached.base, .serial = cached.serial, .base_serial = cached.base_serial, .rendered = cached.rendered, .@"volatile" = cached.@"volatile" };
    }
};

/// The cached style of `element`'s pseudo-element `p`, no highlight, when it is current.
fn currentPseudoStyle(res: *Resolution, element: *runtime.Instance, state: *ElementStyle, p: []const u8, own: *const Around, animation_reader: *animations.effect_stack.Reader) ?*const element_style.Cached {
    return if (currentPseudo(res, element, state, p, own, animation_reader)) |kept| &kept.cached else null;
}

/// What `element` keeps of its pseudo-element `p`, when it is current as far as `own` says. (A highlight's is of those above it as well: `highlightStyle`.)
fn currentPseudo(res: *Resolution, element: *runtime.Instance, state: *ElementStyle, p: []const u8, own: *const Around, animation_reader: *animations.effect_stack.Reader) ?*const element_style.PseudoCached {
    const kept = state.pseudoCached(p) orelse return null;
    const cached = &kept.cached;
    if (cached.@"volatile" or own.@"volatile" or !cached.validFor(res.key, false)) return null;
    return if (cached.animations == animation_reader.component(element, p) and cached.parent_serial == own.serial) kept else null;
}

/// `pseudoStyle`, resolved again. `own`: what it inherits from, but for a highlight. `highlight_parent`: what a highlight
/// pseudo-element inherits from (null: the root's, or no highlight).
fn resolvePseudoStyle(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, p: []const u8, own: *const Around, highlight_parent: ?*const ComputedStyle, animation_reader: *animations.effect_stack.Reader, generation: *?u64) ResolveError!*const element_style.Cached {
    const pseudo_animated = animation_reader.component(element, p);
    var reads: selector_matching.StateReads = .{};
    res.highlight = isHighlightPseudo(p);
    res.highlight_parent = highlight_parent;
    defer {
        res.highlight = false;
        res.highlight_parent = null;
    }
    // CSS View Transitions 1 §3.2: a view transition pseudo-element exists
    // only while its document shows the transition's pseudo-element tree;
    // out of it (before setup, after "clear view transition") its style is
    // still read, but it generates no box, so its CSS animations and
    // transitions end (CSS Animations 2 2.1) as the pseudo-element goes.
    const exists = !view_transition_tree.isViewTransitionPseudoElement(p) or view_transition_tree.originatesPseudoElement(element, p);
    const previous: ?*const element_style.Cached = if (state.pseudoCached(p)) |cached| &cached.cached else null;
    const event = styleChangeEvent(res.engine, previous, res.key, false, own.base_serial, own.@"volatile");
    // What is asked of it after the resolution, during which the list it is
    // in can grow.
    const had: ?struct { style: *const ComputedStyle, base_serial: u32, rendered: element_style.Rendered } = if (previous) |c| .{ .style = c.style, .base_serial = c.base_serial, .rendered = c.rendered } else null;
    const resolved = try resolveOne(res, element, node, state, p, own.style, false, &reads, .{
        .event = event,
        .was_rendered = if (had) |prev| prev.rendered != .no else false,
        .parent_rendered = if (exists) own.rendered else .no,
        .parent_after_change = own.base orelse own.style,
        .generation = generation,
    });
    // It took a non-inherited value from its originating element: that
    // element's non-inherited changes reach it from now on.
    if (res.parent_non_inherited) if (state.cached) |*c| {
        c.child_explicit_inheritance = true;
    };
    if (resolved.transitions_changed) animation_reader.* = animations.effect_stack.reader(element);
    const component = if (resolved.transitions_changed) animations.effect_stack.component(element, p) else pseudo_animated;
    const serial: u32 = nextStyleSerial(res.registry, res.document);
    const base_serial: u32 = if (event != null) serial else if (had) |prev| prev.base_serial else serial;
    const deps: element_style.SingletonDeps = .{
        .any_focus = reads.any_focus,
        .was_focused = false,
        .any_hover = reads.any_hover,
        .any_active = reads.any_active,
        .any_target = reads.any_target,
        .container_size = res.sized,
        .font_figures = res.measured,
    };
    // GitHub #637: as an element's resolution (resolvedStyleWith), whether a
    // value the layout reads of the pseudo-element's box moved.
    // (A highlight has no box: a picture reads its style, and the page is as it was.)
    const laid_out = !res.highlight and @import("../refcount.zig").layoutWatched(res.document);
    const layout_same = laid_out and if (had) |prev|
        prev.rendered == resolved.rendered and !@import("../layout_source.zig").layoutValuesDiffer(prev.style, resolved.style)
    else
        false;
    const is_moved = layout_same and @import("../layout_source.zig").transformsDiffer(had.?.style, resolved.style);
    const layout_was = state.layout;
    if (laid_out and !layout_same) noteCounted(res.engine, node, if (had) |prev| prev.style else null, resolved.style, false);
    if (res.engine.resourceState()) |resources| resources.styleMade(element, true, if (had) |prev| prev.style else null, resolved.style, if (had) |prev| prev.rendered != resolved.rendered else true, false, false);
    if (res.pseudo_path != match_sharing.unknown) if (state.pseudoCached(p)) |old| keepPseudoOutcome(res, p, state, &state.cached.?, &old.cached, &resolved, &reads, event != null, layout_same, is_moved);
    try state.setPseudoCached(p, .{
        .style = resolved.style,
        .base = resolved.base,
        .key = res.key,
        .@"volatile" = reads.@"volatile" or own.@"volatile",
        .deps = deps,
        .animations = component,
        .serial = serial,
        .base_serial = base_serial,
        .parent_serial = own.serial,
        .parent_base_serial = own.base_serial,
        .rendered = resolved.rendered,
    });
    if (layout_same) state.layout.restorePseudo(p, layout_was) else if (laid_out and !res.in_layout) @import("../layout_source.zig").pseudoChanged(element, p, .style);
    // (One that went is no child of the element's when the layout reads those, which it may do for another reason: that is the element's to say, `LayoutRead.listed`.)
    if (laid_out and had != null and had.?.rendered != .no and resolved.rendered == .no) state.layout.own = true;
    if (laid_out and !layout_same and had != null) if (res.counts) |counts| try counts.wentBy(element, false);
    if (is_moved) @import("../layout_source.zig").pseudoChanged(element, p, .transform);
    return &state.pseudoCached(p).?.cached;
}

/// The style of the element `node`, or of a pseudo-element of it, was made again, `new`, whose document is laid out, and its box is another
/// one: what the texts of the document are counted from may be something else (generated_text.zig). `old`: null for the first one. `boxes`: the
/// element is shown now and was not, or the other way round, or has another pseudo-element.
inline fn noteCounted(engine: *StyleEngine, node: *NodeBase, old: ?*const ComputedStyle, new: *const ComputedStyle, boxes: bool) void {
    const rare = engine.rare orelse return;
    if (rare.generated_text == null and rare.marker_text == null) return;
    if (boxes or if (old) |was| generated_text.readsDiffer(was, new) else generated_text.takesPart(new)) generated_text.unsettleIn(rare, node);
}

/// Whether the author origin - the document's and its shadow trees' style
/// sheets, and the element's style attribute; never the UA sheet or HTML's
/// presentational hints - declares any of the properties `names` (lowercase
/// CSS property names, longhand or shorthand, matched as written) for
/// `element` itself. Read-only: it matches the element's rules as its
/// cascade does and keeps nothing. False for an element without a style.
///
/// The editing join's one question (src/html/execcommand/delete.zig): a
/// <pre> whose white-space is the UA sheet's alone adds no white-space span
/// when a line moves out of it, an author-specified one does (Chrome and
/// Safari; editing/other/join-pre-and-other-block.html).
pub fn authorDeclares(element: *runtime.Instance, names: []const []const u8) Error!bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    const engine = hooks.engineOf(document) orelse return false;
    const state = element_style.of(element) orelse return false;
    engine.enterResolution();
    defer engine.resolving = false;
    const active = try engine.ensureActive(document);
    const singletons = singletonState(engine, document);
    var res: Resolution = .{
        .allocator = engine.allocator,
        .document = document,
        .engine = engine,
        .active = active,
        .key = .{ .tree_version = engine.styleTreeVersion(document), .generation = readGeneration(engine, document), .slot_version = engine.slotVersion(), .singletons = singletons.key },
        .focused_element = singletons.focused,
    };
    defer res.deinit();
    var reads: selector_matching.StateReads = .{};
    try collectMatched(&res, element, node, state, null, &reads);
    for (res.matched.items) |matched| {
        if (matched.source.origin != .author) continue;
        for (matched.block.entries.items) |*entry| {
            const declared = entry.name();
            for (names) |name| {
                if (std.mem.eql(u8, declared, name)) return true;
            }
        }
    }
    return false;
}

/// The style of `element`, or of its pseudo-element `pseudo`, with `parent` for what it inherits from: of what is in a ::first-line, which "inherits from the first-line", and of a ::first-letter,
/// "in the innermost" element around the letter (CSS Pseudo 4 2.1.2, 2.2.2). Resolved at every call, and nothing keeps it. Null: no style, or a pseudo-element that no rule is for.
pub fn styleUnder(element: *runtime.Instance, pseudo: ?[]const u8, parent: *const ComputedStyle, in_layout: bool) Error!?HeldStyle {
    return styleWith(element, pseudo, parent, in_layout, null, null);
}

/// For a picture (visited_links.zig): the link that it shows as visited, and the style that a highlight inherits from.
pub const Visited = struct { link: *const NodeBase, highlight_parent: ?*const ComputedStyle = null };

/// `styleUnder`, where `visited.link` is visited. Nothing keeps it, and no script hears of it.
pub fn visitedStyle(element: *runtime.Instance, pseudo: ?[]const u8, parent: *const ComputedStyle, visited: Visited) Error!?HeldStyle {
    return styleWith(element, pseudo, parent, false, null, visited);
}

/// An `@position-try` rule as `position-try-fallbacks` names it: `name` as it is written, in the tree of nodes whose scope is `scope`.
pub const Fallback = struct { name: []const u8, scope: u64 };

/// The style of `element`, or of its pseudo-element `pseudo`, with what the rule of `fallback` declares in the position fallback origin (CSS Anchor Positioning 1
/// 6.4), for the layout, which alone knows whether the box has room so. Null where there is no such rule: "the option is skipped". Resolved at every call.
pub fn fallbackStyle(element: *runtime.Instance, pseudo: ?[]const u8, fallback: Fallback, in_layout: bool) Error!?HeldStyle {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    const engine = hooks.engineOf((if (node.documentIsLive()) node.documentInstance() else null) orelse return null) orelse return null;
    const active = if (engine.active) |*active| active else return null;
    if (positionTryOf(active, fallback) == null) return null;
    const parent = if (pseudo != null) element_style.existingOf(element) else if (highlightParent(node)) |around| around.state else null;
    const cached = if ((parent orelse return null).cached) |*cached| cached else return null;
    const held = held_style.hold(element.ctx, cached.style);
    defer held.release();
    return styleWith(element, pseudo, held.style, in_layout, fallback, null);
}

/// The declarations of the rule: of that tree, or of the nearest one around it (CSS Scoping's tree-scoped references, as `counterStyleOf`).
fn positionTryOf(active: *Active, fallback: Fallback) ?*const css.declarations.DeclarationBlock {
    var tree: ?*NodeBase = null;
    if (fallback.scope != 0) for (active.scopes.keys()) |root| if (scopeSerial(root) == fallback.scope) {
        tree = root;
        break;
    };
    while (tree) |root| {
        if (active.scopeOf(root)) |sheets| if (positionTryIn(active, sheets.sheets.items, fallback.name)) |found| return found;
        const host = interfaces.ShadowRoot.get_host(instanceOf(root) orelse break) catch break;
        const outer = treeRoot(instance_bridge.getNodeBase(host) orelse break);
        tree = if (isShadowRoot(outer)) outer else null;
    }
    return positionTryIn(active, active.sheets.items, fallback.name);
}

/// "If multiple @position-try rules are declared with the same name, they cascade ... the same as @keyframes rules do" (6.4).
fn positionTryIn(active: *const Active, sheets: []const ActiveSheet, name: []const u8) ?*const css.declarations.DeclarationBlock {
    var best: ?*const css.declarations.DeclarationBlock = null;
    var best_layer: u16 = 0;
    for (sheets) |*s| for (s.contents.position_try_rules.items) |entry| {
        if (!std.mem.eql(u8, entry.rule.prelude, name) or !s.contents.conditionHolds(entry.condition, &active.media)) continue;
        const layer: u16 = if (entry.layer) |l| s.layer_order[l] else s.import_layer orelse css.cascade.unlayered;
        if (best == null or layer >= best_layer) {
            best = &entry.rule.data.position_try;
            best_layer = layer;
        }
    };
    return best;
}

fn styleWith(element: *runtime.Instance, pseudo: ?[]const u8, parent: *const ComputedStyle, in_layout: bool, fallback: ?Fallback, visited: ?Visited) Error!?HeldStyle {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return null;
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return null;
    const engine = hooks.engineOf(document) orelse return null;
    const state = element_style.existingOf(element) orelse return null;
    engine.enterResolution();
    defer engine.resolving = false;
    var inputs: ?Prepared = null;
    const prepared = try prepare(engine, document, &inputs);
    var res: Resolution = .{
        .allocator = engine.allocator,
        .document = document,
        .engine = engine,
        .active = prepared.active,
        .key = prepared.key,
        .focused_element = prepared.focused_element,
        .preferred_color_scheme = prepared.preferred_color_scheme,
        .page_color_scheme = prepared.page_color_scheme,
        .registered = prepared.registered,
        .dom_version = prepared.dom_version,
        .top_layer = prepared.top_layer,
        .top_layer_read = true,
        .in_layout = in_layout,
        .registry = prepared.registry,
    };
    defer res.deinit();
    if (interfaces.Document.get_documentElement(document) catch null) |root| if (element_style.existingOf(root)) |of_root| if (of_root.cached) |*cached| res.takeRootMetrics(cached.style);
    var reads: selector_matching.StateReads = .{};
    if (visited) |its| {
        reads.visited = its.link;
        res.highlight = if (pseudo) |name| isHighlightPseudo(name) else false;
        res.highlight_parent = its.highlight_parent;
    }
    defer if (res.sized) if (engine.rare) |rare| if (rare.containers) |containers| {
        containers.unkept = true;
    };
    try collectMatched(&res, element, node, state, pseudo, &reads);
    if (pseudo != null and res.matched.items.len == 0 and !res.highlight) return null;
    if (fallback) |its| if (positionTryOf(res.active, its)) |block| try res.matched.append(res.allocator, .{ .block = block, .source = .{ .origin = .position_try, .tree_scope = .{ .serial = its.scope } } });
    var providers: Providers = .of(&res, element, node, pseudo);
    var ctx = contextOf(&res, &providers, element, pseudo, parent, false);
    if (pseudo == null and fallback == null) if (highlightParent(node)) |around| {
        ctx.beyond_first_line = around.state.cached.?.style;
    };
    const made = try css.cascade.cascade(ctx, res.matched.items);
    defer made.release();
    // What runs on the element runs there too.
    if (animationComponent(&res, element, pseudo) != 0) if (try resolveAnimated(&res, element, animations.effect_stack.effectsOf(element, pseudo) orelse &.{}, pseudo, ctx, made)) |moved| {
        defer moved.release();
        return held_style.hold(element.ctx, moved);
    };
    return held_style.hold(element.ctx, made);
}

/// Whether `element` has the pseudo-element `name` at all. CSS Forms'
/// ::picker(select) is a drop-down box's picker: a select that is a list
/// box (`multiple`, or a display size above 1) has none, and its computed
/// declarations are empty (CSSOM 7.2 step 5's null obj). Chrome, the one
/// engine shipping ::picker, answers so
/// (customizable-select/select-picker-pseudo-box-type.html).
/// CSS Pseudo 4 §3.1's highlight pseudo-elements, as the style engine
/// names them (`p`: the name, and ::highlight()'s argument).
pub fn isHighlightPseudo(p: []const u8) bool {
    for ([_][]const u8{ "selection", "target-text", "search-text", "spelling-error", "grammar-error" }) |name| {
        if (std.mem.eql(u8, p, name)) return true;
    }
    return std.mem.startsWith(u8, p, "highlight(");
}

/// The flat-tree parent element of `node` (whose own style its lineage
/// resolution cached), or null at the root: whose highlight a highlight of
/// `node` inherits from (CSS Pseudo 4 §3.5).
fn highlightParent(node: *NodeBase) ?Originating {
    var slotted = false;
    const parent_node = switch (flatParent(node, &slotted)) {
        .element => |parent| parent,
        else => return null,
    };
    const parent_state = element_style.existingOfNode(parent_node) orelse return null;
    if (parent_state.cached == null) return null;
    return .{ .element = instanceOf(parent_node) orelse return null, .node = parent_node, .state = parent_state };
}

fn hasPseudoElement(element: *runtime.Instance, name: []const u8) bool {
    if (!std.mem.eql(u8, name, "picker")) return true;
    return selectKind(element) == .drop_down;
}

/// HTML 4.10.7 / 15.5.16: whether `element` is an HTML select rendered as a
/// drop-down box or a list box (the rule :-internal-list-box matches by).
fn selectKind(element: *runtime.Instance) callconv(hot) selector_matching.SelectKind {
    // Only an HTML select is either kind: what its platform object is, one
    // compare, before the element's data (GitHub #655: every read asks).
    return if (element.vtable == &interfaces.HTMLSelectElement.vtable) kindOfSelect(element) else .none;
}

noinline fn kindOfSelect(element: *runtime.Instance) selector_matching.SelectKind {
    const data = element_data.of(element) orelse return .none;
    return selector_matching.selectKindOf(data);
}

/// Whether the children of `node`, an element, inherit from another style than its
/// own (`holderName`).
pub fn childrenInheritFromPseudo(node: *NodeBase) bool {
    return holderName(instanceOf(node) orelse return false) != null;
}

/// The pseudo-element of `element` that is between it and children of it in the flat tree of a browser, and whose style those inherit: a drop-down select's ::picker(select), and a details
/// element's ::details-content where a rule of the page is for that. (It has the style of the element otherwise, as far as they inherit any of it.)
// inline: each read and each update of an element asks it, and two comparisons answer for nearly all of them.
inline fn holderName(element: *runtime.Instance) ?[]const u8 {
    if (element.vtable != &interfaces.HTMLSelectElement.vtable and element.vtable != &interfaces.HTMLDetailsElement.vtable) return null;
    return nameOfHolder(element);
}

noinline fn nameOfHolder(element: *runtime.Instance) ?[]const u8 {
    if (element.vtable == &interfaces.HTMLSelectElement.vtable) return if (selectKind(element) == .drop_down) "picker" else null;
    const state = element_style.existingOf(element) orelse return null;
    return if ((state.cached orelse return null).generated.details_content) "details-content" else null;
}

/// `holderName` for `child` of `parent`; null for what is in none, a select's own button and a details element's summary.
fn holderOf(parent: *runtime.Instance, child: *NodeBase) ?[]const u8 {
    const name = holderName(parent) orelse return null;
    if (std.mem.eql(u8, name, "picker")) return if (isSelectButton(parent, child)) null else name;
    return if (isFirstSummary(instance_bridge.getNodeBase(parent) orelse return null, child)) null else name;
}

/// HTML 15.5.16's select button slot: it takes the select's first child
/// element when that is an HTML button.
fn isSelectButton(select: *runtime.Instance, child: *NodeBase) bool {
    const select_node = instance_bridge.getNodeBase(select) orelse return false;
    var current = select_node.firstChild();
    while (current) |c| : (current = c.next_sibling) {
        if (c.node_type != NodeBase.ELEMENT_NODE) continue;
        if (c != child) return false;
        const e = instanceOf(c) orelse return false;
        const data = element_data.of(e) orelse return false;
        return std.mem.eql(u8, data.localName(), "button") and std.mem.eql(u8, data.namespaceSlice() orelse "", html_namespace);
    }
    return false;
}

/// Whether the picker of `select`, which is closed, is there all the same, since a
/// transition of its `display` runs (`shownByEffects`). One that has no style yet was
/// never shown, so that nothing in it can be leaving: none is made to know that, for
/// each of a page's selects.
pub fn pickerLeaves(select: *runtime.Instance) bool {
    const state = element_style.existingOf(select) orelse return false;
    if (state.pseudoCached("picker") == null and animations.effect_stack.component(select, "picker") == 0) return false;
    if (selectKind(select) != .drop_down) return false;
    _ = (resolvedStyle(select, "picker") catch null) orelse return false;
    const picker = element_style.existingOf(select).?.pseudoCached("picker") orelse return false;
    return picker.cached.rendered == .by_effects;
}

/// Whether `child`, whose flat-tree parent is `parent`, is in the picker of a select
/// that is not displayed: the select popover (HTML 15.5.16), `display: none` until
/// it is shown. (`child` inherits from the picker's style, which is as current as
/// its own.)
fn inHiddenPicker(parent: *runtime.Instance, child: *NodeBase) bool {
    if (selectKind(parent) != .drop_down or isSelectButton(parent, child)) return false;
    const state = element_style.existingOf(parent) orelse return false;
    const picker = state.pseudoCached("picker") orelse return false;
    return picker.cached.style.display().box == .none;
}

/// The slot that the user agent has between `node`, an element, and its parent: a details has one for its first summary and one for the rest,
/// which is ::details-content (HTML 15.5.5), and a select, an optgroup and an option have one or two for all that is in them (15.5.16). Chrome
/// 160, Firefox 162 and Safari 27.3 have them in a details and in a select; Chrome in an option too, and Chrome and Safari in an optgroup.
fn userAgentSlot(node: *NodeBase) callconv(hot) css.cascade.Slot {
    const parent = node.parent_node orelse return .none;
    const vtable = (instanceOf(parent) orelse return .none).vtable;
    // (Where a rule is for ::details-content its style is the one around the node: `holderOf`.)
    if (vtable == &interfaces.HTMLDetailsElement.vtable) return if (isFirstSummary(parent, node)) .contents else if (holderName(instanceOf(parent) orelse return .block) != null) .none else .block;
    if (vtable == &interfaces.HTMLSelectElement.vtable or vtable == &interfaces.HTMLOptGroupElement.vtable or vtable == &interfaces.HTMLOptionElement.vtable) return .contents;
    return .none;
}

noinline fn isFirstSummary(details: *NodeBase, node: *NodeBase) bool {
    const data = element_data.ofNode(node) orelse return false;
    return data.name.is(.html, "summary") and details_contents.firstSummary(details) == node;
}

/// What base appearance the element or pseudo-element can have
/// (css.cascade.AppearanceSupport): a select, and a drop-down select's
/// ::picker(select).
fn appearanceSupport(element: *runtime.Instance, pseudo: ?[]const u8) css.cascade.AppearanceSupport {
    const kind = selectKind(element);
    if (kind == .none) return .none;
    const p = pseudo orelse return if (kind == .drop_down) .drop_down else .list_box;
    if (kind != .drop_down or !std.mem.eql(u8, p, "picker")) return .none;
    return if (selector_matching.isPopupOfMany(element_data.of(element) orelse return .picker)) .always else .picker;
}

/// Which element of MathML `context` is (css.cascade.Context.math_part).
fn mathPart(context: *const anyopaque) css.cascade.MathPart {
    const element: *runtime.Instance = @ptrCast(@alignCast(@constCast(context)));
    const name = (element_data.of(element) orelse return .none).name;
    if (name.namespace != .mathml) return .none;
    const parts = std.StaticStringMap(css.cascade.MathPart).initComptime(.{ .{ "mtable", .table }, .{ "mtr", .row }, .{ "mtd", .cell } });
    return parts.get(name.local_name) orelse .other;
}

/// The entries of a read's lineage kept on the stack (`appendLineage`):
/// deeper than most pages' elements are.
pub const inline_lineage = 32;

const LineageEntry = struct {
    node: *NodeBase,
    slotted: bool,
};

/// Appends to a read's lineage. A list that began in `buffer` and filled it
/// moves to the heap first: the buffer is no allocation, so the list cannot
/// grow it.
fn appendLineage(engine: *StyleEngine, lineage: *std.ArrayList(LineageEntry), buffer: *[inline_lineage]LineageEntry, entry: LineageEntry) Error!void {
    if (lineage.items.len == inline_lineage and lineage.items.ptr == buffer) {
        if (builtin.mode == .debug) if (engine.rare) |rare| {
            rare.heap_lineages += 1;
        };
        var moved: std.ArrayList(LineageEntry) = try .initCapacity(engine.allocator, 4 * inline_lineage);
        moved.appendSliceAssumeCapacity(buffer);
        lineage.* = moved;
    }
    try lineage.append(engine.allocator, entry);
}

/// What a resolution knows about the style change event it may be.
const StyleChange = struct {
    /// Null: an animation-only resolution (only the element's animation
    /// component or its parent's serial moved), which is no style change
    /// event: Blink skips the transition update when the recalc is an
    /// animation style change (CSSAnimations::CalculateTransitionUpdate,
    /// `animation_style_recalc`).
    event: ?Event,
    /// It was being rendered when it was resolved last.
    was_rendered: bool,
    /// The flat-tree parent is being rendered (no `display: none` up the
    /// lineage, or one that an effect shows).
    parent_rendered: element_style.Rendered,
    /// The flat-tree parent's after-change style - its base style - which
    /// the starting style inherits from (CSS Transitions 2 3.3); null at
    /// the root.
    parent_after_change: ?*const ComputedStyle,
    generation: *?u64,

    const Event = struct {
        /// The before-change style: the previous resolution's base style;
        /// null when there was none or it was not rendered.
        before: ?*const ComputedStyle,
    };
};

/// Whether resolving again a style cached as `cached` is a style change
/// event (CSS Transitions 1 section 3): its inputs moved - the key, this
/// element's own focus, a parent's non-animation style change, or a volatile
/// style's per-element state - rather than only its animations.
fn styleChangeEvent(engine: *const StyleEngine, cached: ?*const element_style.Cached, key: Key, is_focused_now: bool, parent_base_serial: u32, parent_volatile: bool) ?StyleChange.Event {
    const c = cached orelse return .{ .before = null };
    if (builtin.mode == .debug) if (engine.rare) |rare| if (rare.nothing_changed) return null;
    if (!c.validFor(key, is_focused_now) or c.parent_base_serial != parent_base_serial or c.@"volatile" or parent_volatile) return .{ .before = c.beforeChange() };
    return null;
}

/// One resolution's results: the computed style and, when effects applied,
/// its base style (both OWNED), and whether it is being rendered.
const Resolved = struct {
    style: *ComputedStyle,
    base: ?*ComputedStyle,
    rendered: element_style.Rendered,
    /// A transition started or was canceled: the effects moved.
    transitions_changed: bool,
};

/// What a cascade asks of its element by address: it stands as long as the
/// resolution that the context is for.
const Providers = struct {
    random: RandomContext,
    container: ContainerContext,
    note: css.math_values.UnavailableNote = .{},
    functions: FunctionLookup,

    inline fn of(res: *Resolution, element: *runtime.Instance, node: *NodeBase, pseudo: ?[]const u8) Providers {
        return .{
            .random = .{
                .engine = res.engine,
                .identity = .{
                    .address = @intFromPtr(element),
                    .generation = runtime.SlabAllocator.generationOf(element),
                    .pseudo = pseudo,
                },
            },
            .container = .{ .res = res, .node = node, .inclusive = pseudo != null },
            .functions = .{ .res = res, .node = node },
        };
    }
};

/// CSS Values 4 6.1.1: the figure `metric`, in ems, of the first available font of `font`, for a length that is made of it (font_figures.zig).
fn fontFigure(raw: ?*anyopaque, font: css.font_request.View, metric: css.font_size_adjust.Metric) ?f64 {
    const res: *Resolution = @ptrCast(@alignCast(raw.?));
    res.measured = true;
    return font_figures.of(res.engine, res.document, font, metric);
}

/// The same of the root element's font.
fn rootFontFigure(raw: ?*anyopaque, metric: css.font_size_adjust.Metric) ?f64 {
    const res: *Resolution = @ptrCast(@alignCast(raw.?));
    res.measured = true;
    const style = rootStyle(res) orelse return null;
    return fontFigure(raw, css.font_request.fromComputed(style) orelse return null, metric);
}

/// The root element's style, which is there: it was resolved before any below it.
fn rootStyle(res: *const Resolution) ?*const ComputedStyle {
    const root = (interfaces.Document.get_documentElement(res.document) catch null) orelse return null;
    const cached = (element_style.existingOf(root) orelse return null).cached orelse return null;
    return cached.style;
}

/// How high a line of `font` is, `size` px large, where `line-height` is `normal` (font_figures.zig).
fn fontLine(raw: ?*anyopaque, font: css.font_request.View, size: f64) ?f64 {
    const res: *Resolution = @ptrCast(@alignCast(raw.?));
    res.measured = true;
    return font_figures.lineOf(res.engine, res.document, font, size);
}

/// The same of the root element's font.
fn rootLine(raw: ?*anyopaque) ?f64 {
    const res: *Resolution = @ptrCast(@alignCast(raw.?));
    res.measured = true;
    const style = rootStyle(res) orelse return null;
    return fontLine(raw, css.font_request.fromComputed(style) orelse return null, style.get(.font_size).length.value);
}

/// The figure `metric`, in ems, of the first available font of `element`, or with `of_root` of its document's root element; null for one without a
/// style.
pub fn fontFigureOf(element: *runtime.Instance, of_root: bool, metric: css.font_size_adjust.Metric) ?f64 {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const whose = if (of_root) (interfaces.Document.get_documentElement(document) catch null) orelse return null else element;
    const engine = hooks.engineOf(document) orelse return null;
    const held = (computedStyle(whose, null) catch return null) orelse return null;
    defer held.release();
    return font_figures.of(engine, document, css.font_request.fromComputed(held.style) orelse return null, metric);
}

/// How high a line of `element` is by its computed `line-height`, in px, or with `of_root` one of its document's root element: `lh` and `rlh` (CSS Values
/// 4 6.1.1). Null for one without a style.
pub fn lineHeightOf(element: *runtime.Instance, of_root: bool) ?f64 {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const whose = if (of_root) (interfaces.Document.get_documentElement(document) catch null) orelse return null else element;
    const engine = hooks.engineOf(document) orelse return null;
    const held = (computedStyle(whose, null) catch return null) orelse return null;
    defer held.release();
    const size = held.style.get(.font_size).length.value;
    return switch (held.style.get(.line_height)) {
        .number => |count| count * size,
        .length => |length| length.value,
        else => font_figures.lineOf(engine, document, css.font_request.fromComputed(held.style) orelse return null, size),
    };
}

/// The context of the cascade of `element`, or of a pseudo-element of it, below `parent`.
inline fn contextOf(res: *Resolution, providers: *Providers, element: *runtime.Instance, pseudo: ?[]const u8, parent: ?*const ComputedStyle, is_root: bool) css.cascade.Context {
    return .{
        .allocator = element.ctx.allocator,
        .parent = parent,
        .environment = .{ .context = res.document, .lookup = environment_variables.lookup },
        .content_attributes = .{ .context = element, .get = contentAttribute, .scoped = scopedContentAttribute },
        .tree_counts = .{ .context = providers.container.node, .get = treeCounts },
        .random_base = .{ .context = &providers.random, .get = randomBase },
        .container = .{ .context = &providers.container, .get = containerEligibility, .note = &providers.note },
        .font_metric_ratios = .{ .context = res, .resolve = fontFigure, .line = fontLine, .rootLine = rootLine },
        .root_font_metric = rootFontFigure,
        .pseudo = pseudo,
        .root_font_size = if (is_root) 16 else res.root_font_size,
        .root_line_height = if (is_root) null else res.root_line_height,
        .root_vertical = !is_root and res.root_vertical,
        .root_upright = !is_root and res.root_upright,
        .viewport_width = res.active.media.width,
        .viewport_height = res.active.media.height,
        .is_root = is_root and pseudo == null,
        .page_color_scheme = res.page_color_scheme,
        .preferred_color_scheme = res.preferred_color_scheme,
        .link_colors = if (res.engine.rare) |rare| &rare.link_colors else null,
        // CSS Variables 1 §2.1: a url() substitution brings in resolves
        // against the consuming declaration's base, in this element's realm.
        .url_resolver = .{ .context = element, .resolve = substitutedUrl },
        // if()'s media() test reads the document's media values (row 123).
        .media_values = &res.active.media,
        // if()'s supports() test answers selector() as @supports does.
        .selector_check = &style_rules.selectorSupported,
        // Properties and Values API 1: the registrations; null when none.
        .registered = res.registered,
        // CSS Mixins 1 §3: the custom functions, tree-scoped.
        .custom_functions = .{ .context = &providers.functions, .find = FunctionLookup.find },
        .families_keep_trees = false,
        // HTML 15.5.16: a select and its picker support base appearance.
        .appearance_support = appearanceSupport(element, pseudo),
        .math_part = mathPart,
        .slot = if (pseudo == null) userAgentSlot(providers.container.node) else .none,
        // Position 4 §3.1: an element in the top layer, or its ::backdrop.
        .top_layer = res.inTopLayer(element, pseudo),
        // CSS Pseudo 4 §3.5 highlight inheritance (pseudoStyle).
        .highlight = res.highlight,
        .highlight_parent = res.highlight_parent,
    };
}

/// Debug builds: a rule that makes a box for the element's pseudo-element `name`, a ::before, an ::after or a ::marker, is one that the element's own
/// style said there may be (`Cached.generated`). A layout and an update ask for the style of no other, so its box would be missing.
fn checkForeseen(res: *const Resolution, state: *const ElementStyle, name: []const u8) void {
    const one: element_style.Generated = .of(name);
    const own = if (state.cached) |*cached| cached else return;
    if (one == element_style.Generated{} or own.generated.has(name)) return;
    // (The user agent's rule for a ::marker is every element's, and makes none: marker.css.)
    for (res.matched.items) |*declared| if (if (one.needsNoContent()) declared.source.origin != .user_agent else sheet_mod.declaresContent(declared.block)) invariant.fail(@src(), "a rule makes a pseudo-element that its element's style did not say there may be");
}

/// The cascade for one element (or pseudo-element), its parent's style
/// computed. At a style change event the base style - the cascade without
/// the animation and transition origins - is the after-change style CSS
/// Transitions 1 section 3 starts transitions from (Blink
/// CalculateAfterChangeStyle: `state.base_style`); the transitions run
/// before the animated cascade, so a new transition's value applies at once.
fn resolveOne(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, parent: ?*const ComputedStyle, is_root: bool, reads: *selector_matching.StateReads, change: StyleChange) ResolveError!Resolved {
    // The length set directly (no ReleaseSafe fill of the last element's
    // declarations; [ruling sel667-9] R3-1).
    res.matched.items.len = 0;
    res.own_blocks = false;
    res.parent_non_inherited = false;
    res.sized = false;
    res.measured = false;
    res.answers = null;
    res.from_cache = false;
    res.beyond_path = false;
    // Debug builds count the easy loop's chains for a test ([ruling
    // sel667-9] R3-4; tests/html/sel667_easy_match_test.zig).
    const easy_before = reads.easy_chains;
    try @call(in_line, collectMatched, .{ res, element, node, state, pseudo, reads });
    if (builtin.mode == .debug) {
        if (res.engine.rare) |rare| rare.easy_chains += reads.easy_chains - easy_before;
        if (pseudo) |name| checkForeseen(res, state, name);
    }
    var providers: Providers = .of(res, element, node, pseudo);
    const ctx = contextOf(res, &providers, element, pseudo, parent, is_root);
    // The SMIL override block of computed values (resolveSmil): `matched`
    // points at it until this resolution ends.
    var smil_block: ?*css.declarations.DeclarationBlock = null;
    defer if (smil_block) |block| {
        block.deinit();
        res.allocator.destroy(block);
    };
    // One that an entry of the matched-properties cache has, and other elements, is
    // written into by `ComputedStyle.writable` alone.
    var base = blk: {
        const had = if (pseudo) |p| (if (state.pseudoCached(p)) |kept| &kept.cached else null) else if (state.cached) |*c| c else null;
        const cascaded = try cascadeOrHit(res, ctx, pseudo, if (had) |cached| cached.base orelse cached.style else null);
        if (pseudo != null or !res.smil_computed) break :blk cascaded;
        errdefer cascaded.release();
        const animated = (try resolveSmil(res, element, ctx, &smil_block)) orelse break :blk cascaded;
        cascaded.release();
        noteMovedCustoms(animated);
        break :blk animated;
    };
    errdefer base.release();
    // It is no style of the element's, and begins nothing.
    if (res.unsized) return error.Unsized;
    if (base.get(.animation_name) == .animation_list) res.engine.noteAnimationNames(base);
    if (endsLines(base)) if (res.engine.ensureRare() catch null) |rare| {
        rare.ends_lines = true;
    };
    if (timeline_names.mayName(base) or (if (res.engine.rare) |rare| rare.timeline_names != null else false)) res.engine.noteTimelineNames(element, pseudo, base);
    var transitions_changed = false;
    var inherits: InheritedLookup = .{ .res = res, .element = element, .pseudo = pseudo };
    const rendered: element_style.Rendered = blk: {
        if (change.parent_rendered == .no) break :blk .no;
        // Nothing runs in a ::before, an ::after or a ::marker that has no box (`generatedPseudosOf`).
        if (pseudo) |name| if (isGeneratedPseudo(name) and !hasGeneratedBox(name, base, parent)) break :blk .no;
        if (base.display().box != .none) break :blk change.parent_rendered;
        break :blk if (try shownByEffects(res, element, node, pseudo, ctx, base, change, &transitions_changed)) .by_effects else .no;
    };
    // An effect on a `display`, its own or that of one above it, shows and hides it at a
    // frame's time, which no style change says: what runs ends then, and what is shown is
    // shown for the first time.
    if (change.event orelse if ((rendered == .no) == change.was_rendered) StyleChange.Event{ .before = null } else null) |event| {
        // CSS Transitions 2 3.3: "If an element does not have a
        // before-change style for a given style change event, the starting
        // style is used instead of the before-change style to compare with
        // the after-change style to start transitions." It may ask for the size
        // of a container as well, and so is made before anything begins.
        var starting: ?*ComputedStyle = null;
        defer if (starting) |style| style.destroy();
        if (event.before == null and rendered != .no) {
            // (Nothing else reads it: most elements begin no transition, and their rules are matched once.)
            if (animations.css_transitions.mayBegin(base) and startingStyleRules(res.active)) starting = try startingStyle(res, element, node, state, pseudo, ctx, change.parent_after_change);
            if (res.unsized) return error.Unsized;
        }
        // CSS Animations first, then CSS Transitions, as Blink's
        // CalculateAnimationUpdate precedes CalculateTransitionUpdate: a
        // property an animation starts driving starts no transition.
        var lookup: KeyframesLookup = .{ .res = res, .node = node };
        transitions_changed = animations.css_animations.styleChangeEvent(element, pseudo, .{
            .after = base,
            .rendered = rendered != .no,
            .keyframes = lookup.keyframes(),
            .generation = res.engine.rulesEpoch(),
        }) or transitions_changed;
        // (With no style before this one, and no transition of it from then, there is nothing to move and none to end.)
        // (Nor does one begin where the page goes on paper, or comes back from it, and what runs on the screen stays as it is: `resolveAnimated`.)
        const before = event.before orelse starting;
        const is_of_paper = isOnPaper(res);
        if (is_of_paper) (try ComputedStyle.writable(&base)).about.is_of_paper = true;
        const moves = !is_of_paper and !(if (event.before) |was| was.about.is_of_paper else false);
        if (moves and (before != null or state.animations != null)) transitions_changed = animations.css_transitions.styleChangeEvent(element, pseudo, .{
            .before = before,
            .after = base,
            .rendered = rendered != .no,
            .generation = change.generation,
            .cascade = inherits.cascade(),
        }) or transitions_changed;
    }
    // What an animation above moved is known to what runs here.
    if (change.event == null and rendered != .no and state.animations != null) if (if (pseudo) |p| (if (state.pseudoCached(p)) |kept| &kept.cached else null) else if (state.cached) |*c| c else null) |had|
        animations.css_transitions.noteMoved(element, pseudo, had.base orelse had.style, base);
    // (Most pages have no animation, and ask nothing.)
    if (rendered != .no and (state.animations != null or res.registry == null or res.registry.?.animations.items.len != 0)) animations.css_transitions.noteAbove(element, pseudo, base, change.event != null, inherits.cascade());
    // Which custom properties an effect's keyframes read, its cascade does not say
    // (GitHub #1043).
    const effects = animationComponent(res, element, pseudo) != 0;
    if (effects and base.custom_reads != .all and !animations.effect_stack.readNothing(element, pseudo)) (try ComputedStyle.writable(&base)).custom_reads = .all;
    // H-R3-ENGINE-RESOLVE.
    if (effects) {
        const all = animations.effect_stack.effectsOf(element, pseudo) orelse &.{};
        const stack = if (isOnPaper(res) and isOnSheets(res.document)) try animations.effect_stack.onPaper(res.allocator, all) else all;
        defer if (stack.ptr != all.ptr) res.allocator.free(stack);
        const animated = animations.effect_stack.animated(stack, pseudo);
        if (try resolveAnimated(res, element, stack, pseudo, ctx, base)) |style| {
            // A keyframe's length: the effects stand as they are.
            if (res.unsized) {
                style.destroy();
                return error.Unsized;
            }
            style.about.animated = animated;
            return .{ .style = style, .base = base, .rendered = rendered, .transitions_changed = transitions_changed };
        }
        // (One that waits, and gives it nothing yet.)
        if (animated.any()) (try ComputedStyle.writable(&base)).about.animated = animated;
    }
    return .{ .style = base, .base = null, .rendered = rendered, .transitions_changed = transitions_changed };
}

/// Whether `element`, or its pseudo-element, whose `display` is `none` in `base`, its style without
/// effects, is rendered all the same: an effect on its `display` shows it, a transition from
/// what it was, which begins here if this is the event that hides it, or an animation. CSS Display 4
/// 2.9: "during interpolation between none and any other display value, p values between 0 and 1 map
/// to the non-none value"; and CSS Animations 2 2.1 ends what runs on an element when its `display` is
/// `none` with its effects and without them.
///
/// The browsers begin all of the event's transitions, look what `display` came to and end them again
/// (Blink's Element::RecalcOwnStyle, Gecko's AnimationUtils::ShouldTerminateAnimationsForDisplayNone,
/// WebKit's TreeResolver::createAnimatedElementUpdate); here `display` goes first, so that nothing begins that
/// would have to end at once. An element that is hidden with nothing on its `display`, as nearly all are,
/// costs no cascade.
fn shownByEffects(res: *Resolution, element: *runtime.Instance, node: *NodeBase, pseudo: ?[]const u8, ctx: css.cascade.Context, base: *const ComputedStyle, change: StyleChange, changed: *bool) ResolveError!bool {
    if (change.event) |event| if (event.before) |before| {
        var lookup: KeyframesLookup = .{ .res = res, .node = node };
        const keyframes = lookup.keyframes();
        if (animations.css_animations.movesDisplay(base, keyframes)) changed.* = animations.css_animations.styleChangeEvent(element, pseudo, .{
            .after = base,
            .rendered = true,
            .keyframes = keyframes,
            .generation = res.engine.rulesEpoch(),
        });
        var inherits: InheritedLookup = .{ .res = res, .element = element, .pseudo = pseudo };
        changed.* = animations.css_transitions.displayChangeEvent(element, pseudo, .{ .before = before, .after = base, .rendered = true, .generation = change.generation, .cascade = inherits.cascade() }) or changed.*;
    };
    if (animationComponent(res, element, pseudo) == 0 or !animations.effect_stack.movesDisplay(element, pseudo, base)) return false;
    if (builtin.mode == .debug) if (res.engine.rare) |rare| {
        rare.displays_moved += 1;
    };
    const style = (try resolveAnimated(res, element, animations.effect_stack.effectsOf(element, pseudo) orelse &.{}, pseudo, ctx, base)) orelse return false;
    defer style.destroy();
    if (res.unsized) return error.Unsized;
    return style.display().box != .none;
}

/// Which custom properties a transition moves in `style`, just made, its cascade does
/// not say (GitHub #1043).
fn noteMovedCustoms(style: *ComputedStyle) void {
    if (style.custom_reads != .all and animations.css_transitions.coversCustom(style)) style.custom_reads = .all;
}

/// CSS Transitions 2 3.3, the starting style of `element` (or its
/// pseudo-element): "the after-change style with @starting-style rules
/// applied in addition", inheriting "from the parent's after-change style
/// just like after-change style does" - the cascade of every rule that
/// matches, those inside @starting-style too, over the parent's base style.
/// OWNED. Null - no starting style to transition from - when:
/// - no @starting-style rule matches: the starting style is the after-change
///   style, and comparing the two starts nothing;
/// - the starting style is display: none: an element whose starting style
///   generates no box has nothing to transition from (Blink
///   Element::StyleForLayoutObject: "old_style = style->Display() ==
///   EDisplay::kNone ? nullptr : style"; css/css-transitions/
///   starting-style-rule-none.html passes in Chrome, Firefox and Safari).
/// Blink resolves the style twice when a starting rule matched, the first
/// one with the starting rules; this resolves the starting style only for an
/// element with no before-change style, after the after-change style.
/// (`startingStyleRules`: whether anybody has any.)
noinline fn startingStyle(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, after_change: css.cascade.Context, parent_after_change: ?*const ComputedStyle) Error!?*ComputedStyle {
    @import("../work_counts.zig").add(.starting_styles);
    // The after-change cascade's own list stays for the animated cascade
    // (resolveAnimated reads it): this one is the starting style's alone.
    const after_matched = res.matched;
    const after_own_blocks = res.own_blocks;
    const after_generated = res.generated;
    res.matched = .empty;
    res.starting = true;
    res.starting_matched = false;
    defer {
        res.matched.deinit(res.allocator);
        res.matched = after_matched;
        res.own_blocks = after_own_blocks;
        res.generated = after_generated;
        res.starting = false;
    }
    // Its state reads mark nothing: the starting style is never cached.
    var reads: selector_matching.StateReads = .{};
    try collectMatched(res, element, node, state, pseudo, &reads);
    if (!res.starting_matched) return null;
    var ctx = after_change;
    ctx.parent = parent_after_change;
    const style = try css.cascade.cascade(ctx, res.matched.items);
    if (style.display().box == .none) {
        style.destroy();
        return null;
    }
    return style;
}

/// Whether a sheet of the active sheets - the document's or a shadow
/// tree's - has a style rule inside @starting-style (found once per build
/// of the active sheets). Without one no element has a starting style.
fn startingStyleRules(active: *Active) bool {
    if (active.starting_style_rules.answer()) |known| return known;
    const found = for (active.sheets.items) |*s| {
        if (s.contents.starting_rules) break true;
    } else for (active.scopes.values()) |*scope| {
        if (factsOf(scope.sheets.items).starting) break true;
    } else false;
    active.starting_style_rules = .of(found);
    return found;
}

/// Whether a selector of the active sheets - the user agent's, the document's or
/// a shadow tree's - names the style attribute (found once per build of the
/// active sheets): what a rule matches can then change with an element's own.
fn styleAttributeNamed(active: *Active) bool {
    if (active.style_attribute_named.answer()) |known| return known;
    const found = named: {
        if (ua_sheet.get()) |ua| for (ua.all()) |contents| {
            if (contents.names_style) break :named true;
        };
        for (active.sheets.items) |*s| if (s.contents.names_style) break :named true;
        for (active.scopes.values()) |*scope| if (factsOf(scope.sheets.items).style_attribute) break :named true;
        break :named false;
    };
    active.style_attribute_named = .of(found);
    return found;
}

/// Whether an @container of the active sheets asks for the value of one of `names`, by
/// their hashes (css.container_queries.Compiled.asksFor): what it guards may then match
/// another element, at any depth below the container, whatever is between the two.
fn containersAskFor(active: *Active, names: []const u32) bool {
    if (active.container_styles.answer() == false) return false;
    var any = false;
    for (active.sheets.items) |*s| if (s.contents.asksContainersFor(names, &any)) return true;
    for (active.scopes.values()) |*scope| for (scope.sheets.items) |*s| if (s.contents.asksContainersFor(names, &any)) return true;
    active.container_styles = .of(any);
    return false;
}

/// The style the cascade computes for `ctx` over res.matched (CSS Cascade 5
/// section 4.4) - from the matched-properties cache when an element the same
/// declarations matched under an equal parent has it already, without
/// running the cascade (Blink StyleResolver::ApplyMatchedCache, WebKit
/// Resolver::applyMatchedProperties; matched_properties_cache.zig). On a miss
/// the cascade runs, records what it read, and the cache shares and keeps
/// the result. The caller is one more holder of the style: it lets go of it
/// (`release`), and writes into it by `ComputedStyle.writable`.
///
/// `last` is the style that the element had, for the new one to share with.
fn cascadeOrHit(res: *Resolution, ctx: css.cascade.Context, pseudo: ?[]const u8, last: ?*const ComputedStyle) Error!*ComputedStyle {
    const cache = res.engine.matchedPropertiesCache() orelse {
        var deps: css.cascade.Dependencies = .{};
        var with_deps = ctx;
        with_deps.dependencies = &deps;
        const style = try css.cascade.cascade(with_deps, res.matched.items);
        if (deps.parent_non_inherited) res.parent_non_inherited = true;
        noteMovedCustoms(style);
        return style;
    };
    // The entries' styles have numbers of these: a generation that moves lets go of
    // both.
    const generation = res.engine.valuesGeneration(res.key.generation);
    cache.custom_reads.enter(generation);
    var lookup: matched_properties_cache.Lookup = .{
        .key = 0,
        // Its blocks compared by address: the rules epoch, which every build
        // of the active sheets moves (rulesEpoch), with the read's.
        .generation = generation +% (res.engine.rulesEpoch() -% res.engine.generation),
        .version = res.dom_version,
        .matched = res.matched.items,
        .parent = ctx.parent,
        .inputs = .of(ctx),
        .last = last,
    };
    // What no entry can stand for (design 3.2): a select or its
    // picker (WebKit isCacheable: base appearance) and
    // a pseudo-element outside ::before/::after/::marker. A resolution that
    // matched a block of the element's own is looked up by that block's
    // content (design 3.6; Blink MatchResult::AddMatchedProperties).
    const pseudo_slot = matched_properties_cache.Pseudo.of(pseudo);
    const cacheable = (ctx.parent == null) == ctx.is_root and ctx.appearance_support == .none and pseudo_slot != null;
    // The key of the rules alone, where a style attribute may be computed over
    // their style. (Not in the top layer, where what the rules make is adjusted for a
    // display that the attribute may have another word on.)
    var rules_key: ?u64 = null;
    if (cacheable and res.own_blocks and pseudo == null and !ctx.is_root and !ctx.top_layer) if (try styleOver(res, cache, ctx, lookup, &rules_key)) |style| return style;
    lookup.rules = matched_properties_cache.rulesOf(res.matched.items, pseudo);
    lookup.key = matched_properties_cache.keyUnder(lookup.rules, ctx.parent);
    if (cacheable) {
        lookup.pseudo = pseudo_slot.?;
        var hit_inherits = false;
        if (cache.findReporting(&lookup, &hit_inherits)) |held| {
            if (hit_inherits) res.parent_non_inherited = true;
            res.from_cache = true;
            held.retain();
            if (comptime builtin.mode == .debug) selfCheck(ctx, res.matched.items, held);
            return held;
        }
    }
    // Recorded for every resolution, cacheable or not: the parent's
    // child_explicit_inheritance reads it.
    var dependencies: css.cascade.Dependencies = .{};
    const style = try css.cascade.cascade(recordingOf(ctx, cache, lookup.generation, &dependencies), res.matched.items);
    if (dependencies.parent_non_inherited) res.parent_non_inherited = true;
    noteMovedCustoms(style);
    // A miss with an own block: `add` adopts and admits by its shape key
    // too (a hit never reads it, so it is made here).
    if (res.own_blocks) lookup.shape = rules_key orelse matched_properties_cache.shapeOf(res.matched.items, pseudo, ctx.parent);
    cache.add(lookup, if (cacheable) dependencies else null, style);
    // Debug builds: the style adoption left (its groups and records maybe an
    // entry's now) reads what the cascade computed. With the check on every
    // hit, every style - so every parent a key and a correspondence read -
    // is checked.
    if (comptime builtin.mode == .debug) missCheck(ctx, res.matched.items, style);
    return style;
}

/// `cascadeOrHit` of an element with a style attribute: the style that its rules
/// make of any such element, with what the attribute declares computed over it
/// (css.cascade.declareOver). Null where that does not stand for a cascade of
/// both, or where these are the first rules of their kind (`rulesNext`).
/// `rules_key` is then the key that the style is shared under.
noinline fn styleOver(res: *Resolution, cache: *matched_properties_cache.MatchedPropertiesCache, ctx: css.cascade.Context, lookup: matched_properties_cache.Lookup, rules_key: *?u64) Error!?*ComputedStyle {
    const matched = res.matched.items;
    const own = &matched[matched.len - 1];
    if (!own.source.element_attached or !css.cascade.standsOver(own.block)) return null;
    var rules = lookup;
    rules.matched = matched[0 .. matched.len - 1];
    rules.rules = matched_properties_cache.rulesOf(rules.matched, null);
    rules.key = matched_properties_cache.keyUnder(rules.rules, ctx.parent);
    rules_key.* = rules.key;
    const found = cache.rulesStyle(&rules) orelse made: {
        if (!cache.rulesNext(rules)) return null;
        var dependencies: css.cascade.Dependencies = .{};
        const style = try css.cascade.cascade(recordingOf(ctx, cache, lookup.generation, &dependencies), rules.matched);
        defer style.release();
        noteMovedCustoms(style);
        cache.add(rules, dependencies, style);
        break :made cache.rulesStyle(&rules) orelse {
            cache.refuseRules(rules);
            return null;
        };
    };
    var dependencies: css.cascade.Dependencies = .{};
    const computing = recordingOf(ctx, cache, lookup.generation, &dependencies);
    const style = try css.cascade.declareOver(computing, found.style, found.facts, rules.matched, own) orelse return null;
    if (found.parent_non_inherited or dependencies.parent_non_inherited) res.parent_non_inherited = true;
    noteMovedCustoms(style);
    cache.addOver(rules, style);
    if (comptime builtin.mode == .debug) checkOver(ctx, matched, style);
    return style;
}

/// `ctx` for a cascade whose style `cache` may keep: what it reads is written down.
fn recordingOf(ctx: css.cascade.Context, cache: *matched_properties_cache.MatchedPropertiesCache, generation: u64, dependencies: *css.cascade.Dependencies) css.cascade.Context {
    var recording = ctx;
    recording.dependencies = dependencies;
    recording.custom_store = .{ .cache = &cache.custom_store, .generation = generation };
    recording.custom_reads = &cache.custom_reads;
    return recording;
}

/// Debug builds: a style attribute computed over the rules' style is what the
/// cascade of both gives, every longhand and every custom property.
fn checkOver(ctx: css.cascade.Context, matched: []const Matched, style: *const ComputedStyle) void {
    const fresh = css.cascade.cascade(ctx, matched) catch return;
    defer fresh.destroy();
    const difference = matched_properties_cache.differenceBetween(ctx.allocator, style, fresh) catch return;
    if (difference) |d| switch (d) {
        .longhand => |l| std.debug.panic("a style attribute computed over the rules' style differs from the cascade in {s}", .{@tagName(l)}),
        .custom => |name| std.debug.panic("a style attribute computed over the rules' style differs from the cascade in custom property {s}", .{name}),
        .flags => std.debug.panic("a style attribute computed over the rules' style differs from the cascade in its header flags", .{}),
        .uncacheable => {},
    };
}

/// Debug builds (the bug-finding WPT runner, the unit tests): a cache hit
/// is checked against the cascade it skipped - the same values, records and
/// flags, and a cascade that reads nothing of the element's own. A
/// difference is a wrong computed value: stop there.
fn selfCheck(ctx: css.cascade.Context, matched: []const Matched, style: *const ComputedStyle) void {
    const difference = matched_properties_cache.differenceFromCascade(ctx, matched, style) catch return;
    if (difference) |d| switch (d) {
        .longhand => |l| std.debug.panic("matched-properties cache hit differs from the cascade in {s}", .{@tagName(l)}),
        .custom => |name| std.debug.panic("matched-properties cache hit differs from the cascade in custom property {s}", .{name}),
        .flags => std.debug.panic("matched-properties cache hit differs from the cascade in its header flags", .{}),
        .uncacheable => |deps| std.debug.panic("matched-properties cache hit for a cascade that reads its element's own inputs: {any}", .{deps}),
    };
}

/// Debug builds: a missed style after adoption (`add` may have replaced its
/// groups and custom property records with an entry's equal ones) against
/// the cascade run again - every longhand (Value.eql), every custom property
/// by name through the readers, the header flags. Unlike a hit, a miss may
/// read inputs of its own.
fn missCheck(ctx: css.cascade.Context, matched: []const Matched, style: *const ComputedStyle) void {
    const difference = matched_properties_cache.differenceFromCascade(ctx, matched, style) catch return;
    if (difference) |d| switch (d) {
        .longhand => |l| std.debug.panic("matched-properties cache adoption changed {s}", .{@tagName(l)}),
        .custom => |name| std.debug.panic("matched-properties cache adoption changed custom property {s}", .{name}),
        .flags => std.debug.panic("matched-properties cache adoption changed the header flags", .{}),
        .uncacheable => {},
    };
}

/// The @keyframes lookup a resolution gives its CSS animations
/// (css_animations.Keyframes).
/// What the rules of an element make of a value that it inherits (`animations.css_transitions.Cascade`): of the one that is resolved now, whose rules `res` has, and of those above it. It is
/// asked where an effect above an element with a transition of its own makes such a value another one, and costs one match of each element between the two and, of each that says something of
/// the property, one cascade (GitHub #2733). What is between is the same for all that are in one element: that none of it says anything is known for the next (`Silent`).
const InheritedLookup = struct {
    res: *Resolution,
    element: *runtime.Instance,
    pseudo: ?[]const u8,

    const transitions = animations.css_transitions;

    fn cascade(self: *InheritedLookup) transitions.Cascade {
        return .{ .context = self, .with = with };
    }

    /// For one property, no rule of `element` or of what is between it and `above` says anything of it: known of the last ones that were asked for. By address and number, and holds nothing.
    const Silent = struct {
        element: ?*const runtime.Instance = null,
        serial: u32 = 0,
        above: ?*const runtime.Instance = null,
        property: u64 = 0,
        /// Of the page then: an element that takes a rule which gives it what it had keeps its number.
        dom_version: u64 = 0,
        key: Key = undefined,

        /// (A page moves few properties at a time.)
        const kept = 4;

        fn is(self: *const Silent, lookup: *const InheritedLookup, element: *const runtime.Instance, serial: u32, above: *const runtime.Instance, property: u64) bool {
            return self.element == element and self.dom_version == lookup.res.dom_version and self.serial == serial and self.above == above and self.property == property and self.key.eql(lookup.res.key);
        }

        fn numberOf(property: transitions.PropertyRef) u64 {
            return switch (property) {
                .longhand => |l| @backingInt(l),
                .custom => |name| std.hash.Wyhash.hash(1, name) | 1 << 63,
            };
        }
    };

    fn with(context: *anyopaque, element: *runtime.Instance, pseudo: ?[]const u8, above: *runtime.Instance, property: transitions.PropertyRef, value: transitions.TransitionValue) Allocator.Error!transitions.TransitionValue {
        const self: *InheritedLookup = @ptrCast(@alignCast(context));
        const number = Silent.numberOf(property);
        const rare = self.res.engine.ensureRare() catch return error.OutOfMemory;
        const known = &rare.silent[@intCast(number % Silent.kept)];
        var between: std.ArrayList(*runtime.Instance) = .empty;
        defer between.deinit(self.res.allocator);
        const first = if (pseudo != null) element else flatTreeParentElement(element);
        var at = first;
        while (at) |one| : (at = flatTreeParentElement(one)) {
            if (one == above or known.is(self, one, serialOf(one), above, number)) break;
            try between.append(self.res.allocator, one);
        }
        var has = value.retained();
        defer has.release();
        var are_silent = true;
        while (between.pop()) |one| {
            const next = try self.through(one, null, property, has) orelse continue;
            are_silent = false;
            has.release();
            has = next;
        }
        if (are_silent and first != null and first != above and self.res.dom_version != 0) known.* = .{ .element = first, .serial = serialOf(first.?), .above = above, .property = number, .dom_version = self.res.dom_version, .key = self.res.key };
        return try self.through(element, pseudo, property, has) orelse has.retained();
    }

    fn serialOf(element: *runtime.Instance) u32 {
        return if (element_style.existingOf(element)) |state| (if (state.cached) |*cached| cached.serial else 0) else 0;
    }

    /// `property` in the style of (element, pseudo) if the one that it inherits from had `above` for it. One reference; null where its rules say nothing of it, and it has that too.
    fn through(self: *InheritedLookup, element: *runtime.Instance, pseudo: ?[]const u8, property: transitions.PropertyRef, above: transitions.TransitionValue) Allocator.Error!?transitions.TransitionValue {
        const node = instance_bridge.getNodeBase(element) orelse return null;
        const state = element_style.existingOf(element) orelse return null;
        // Nothing that is asked here is what the element's style hangs on: a resolution of its own.
        var res: Resolution = .{
            .allocator = self.res.allocator,
            .document = self.res.document,
            .engine = self.res.engine,
            .active = self.res.active,
            .key = self.res.key,
            .dom_version = self.res.dom_version,
            .focused_element = self.res.focused_element,
            .root_font_size = self.res.root_font_size,
            .root_line_height = self.res.root_line_height,
            .root_vertical = self.res.root_vertical,
            .root_upright = self.res.root_upright,
            .page_color_scheme = self.res.page_color_scheme,
            .preferred_color_scheme = self.res.preferred_color_scheme,
            .registered = self.res.registered,
            .top_layer = self.res.top_layer,
            .top_layer_read = self.res.top_layer_read,
            .registry = self.res.registry,
            .in_layout = self.res.in_layout,
        };
        defer res.deinit();
        const is_this = element == self.element and if (pseudo) |name| (if (self.pseudo) |its| std.mem.eql(u8, name, its) else false) else self.pseudo == null;
        const matched = if (is_this) self.res.matched.items else matched: {
            var reads: selector_matching.StateReads = .{};
            var scratch: KeyScratch = undefined;
            // (Without memory for it, or the size of a container, it has its own.)
            collectMatchedWith(false, &scratch, &res, element, node, state, pseudo, &reads) catch return error.OutOfMemory;
            break :matched res.matched.items;
        };
        if (!says(matched, property)) return null;
        const parent = (if (pseudo != null) element else flatTreeParentElement(element)) orelse return null;
        const cached = if (element_style.existingOf(parent)) |its| (if (its.cached) |*c| c else return null) else return null;
        const other = try cached.style.clone(res.allocator);
        defer other.destroy();
        switch (above) {
            .value => |value| {
                value.retain();
                try other.set(property.longhand, value);
            },
            .custom => |text| {
                const name: *css.custom_properties.Text = try .create(res.allocator, property.custom);
                defer name.release();
                const record = try css.custom_properties.CustomProperties.create(res.allocator, other.custom, &.{.{ .name = name, .value = text }});
                if (other.custom) |was| was.release();
                other.custom = record;
            },
        }
        var providers: Providers = .of(&res, element, node, pseudo);
        const made = css.cascade.cascade(contextOf(&res, &providers, element, pseudo, other, false), matched) catch return error.OutOfMemory;
        defer made.destroy();
        return transitions.valueIn(made, property).retained();
    }

    /// Whether one of the rules says something of `property`.
    fn says(matched: []const Matched, property: transitions.PropertyRef) bool {
        for (matched) |*m| for (m.block.entries.items) |*entry| switch (entry.*) {
            .typed => |*d| if (property == .longhand and (d.longhand == property.longhand or d.longhand.logical() != null)) return true,
            .custom => |*c| if (property == .custom and std.mem.eql(u8, c.name.bytes, property.custom)) return true,
            .unparsed => {},
        };
        return false;
    }
};

const KeyframesLookup = struct {
    res: *Resolution,
    node: *NodeBase,

    fn keyframes(self: *KeyframesLookup) animations.css_animations.Keyframes {
        return .{ .context = self, .find = find };
    }

    fn find(context: *anyopaque, declaring_scope: u64, name: []const u8) ?animations.css_animations.Keyframes.Found {
        const self: *KeyframesLookup = @ptrCast(@alignCast(context));
        return findKeyframes(self.res, self.node, declaring_scope, name);
    }
};

/// CSS Animations 1 section 3 and CSS Scoping's tree-scoped references: the
/// @keyframes rule named `name` that an animation-name declared in the tree
/// scope `declaring_scope` (css.animation_values.List.tree_scope, the
/// winning declaration's) refers to for the element `node`. The declaring
/// tree first, then outward through each host's tree to the document - Blink
/// StyleResolver::FindKeyframesRule from the ScopedCSSName's TreeScope,
/// WebKit's nameStyleScopeOrdinal. A :host or ::slotted() rule declares in a
/// tree inside the element's, so the scope is found by its serial among the
/// trees that have sheets; a declaration of a tree with none (a style
/// attribute's) starts at the element's own tree. With the rule, the tree
/// scope it was found in: tree-scoped names in its keyframes resolve there
/// (GH #609; CSS Mixins 1 §3's <dashed-function>s).
fn findKeyframes(res: *Resolution, node: *NodeBase, declaring_scope: u64, name: []const u8) ?animations.css_animations.Keyframes.Found {
    // The document's own sheets declare in scope 0: nothing is outside them.
    if (declaring_scope == 0) return .{ .rule = keyframesIn(res, res.active.sheets.items, name) orelse userAgentKeyframes(res, name) orelse return null };
    var root = declaringTree(res, node, declaring_scope);
    while (true) {
        if (root.node_type == NodeBase.DOCUMENT_NODE) return .{ .rule = keyframesIn(res, res.active.sheets.items, name) orelse userAgentKeyframes(res, name) orelse return null };
        if (res.active.scopeOf(root)) |scope| if (keyframesIn(res, scope.sheets.items, name)) |rule| return .{ .rule = rule, .tree_scope = scopeSerial(root) };
        if (!isShadowRoot(root)) return null;
        const host = interfaces.ShadowRoot.get_host(instanceOf(root) orelse return null) catch return null;
        var next = instance_bridge.getNodeBase(host) orelse return null;
        while (next.parent_node) |p| next = p;
        root = next;
    }
}

/// A @keyframes rule of the user agent's: those of view transitions (CSS View Transitions 2 7, and the one that a transition writes for each of its groups), which any page may name too. Each
/// name begins with `-ua-`.
fn userAgentKeyframes(res: *Resolution, name: []const u8) ?*style_rules.Rule {
    if (!std.mem.startsWith(u8, name, "-ua-")) return null;
    if (res.engine.rare) |rare| if (rare.view_transition_sheet) |dynamic| for (dynamic.keyframes_rules.items) |entry| if (std.mem.eql(u8, entry.rule.prelude, name)) return entry.rule;
    for ((ua_sheet.get() orelse return null).rules.keyframes_rules.items) |entry| if (std.mem.eql(u8, entry.rule.prelude, name)) return entry.rule;
    return null;
}

/// The root of the tree whose scope serial is `declaring_scope`, which declares
/// for `node`: the one that `node` is in, or the one it is the host of, or of a
/// slot that it is assigned to. A tree with no sheets declares by a style
/// attribute in it alone, so it is `node`'s.
fn declaringTree(res: *Resolution, node: *NodeBase, declaring_scope: u64) *NodeBase {
    const own = treeRoot(node);
    if (own.node_type != NodeBase.DOCUMENT_NODE and scopeSerial(own) == declaring_scope) return own;
    for (res.active.scopes.keys()) |root| if (scopeSerial(root) == declaring_scope) return root;
    return own;
}

/// The @keyframes rule named `name` among one tree's active `sheets`: "If
/// multiple @keyframes rules are defined with the same name, the last one in
/// document order wins" (CSS Animations 1 section 3), the highest-priority
/// cascade layer first (Cascade 5 6.4: at-rules "use the layer order when
/// resolving collisions"). Names are case-sensitive.
fn keyframesIn(res: *Resolution, sheets: []const ActiveSheet, name: []const u8) ?*style_rules.Rule {
    var best: ?*style_rules.Rule = null;
    var best_layer: u16 = 0;
    for (sheets) |*s| for (s.contents.keyframes_rules.items) |entry| {
        if (!std.mem.eql(u8, entry.rule.prelude, name)) continue;
        if (!s.contents.conditionHolds(entry.condition, &res.active.media)) continue;
        const layer: u16 = if (entry.layer) |l| s.layer_order[l] else s.import_layer orelse css.cascade.unlayered;
        if (best == null or layer >= best_layer) {
            best = entry.rule;
            best_layer = layer;
        }
    };
    return best;
}

/// The @counter-style rule that `name`, declared in the tree whose scope serial is `scope`, refers to in the document of `context`, its style
/// engine: of that tree, or of the nearest one around it (CSS Scoping's tree-scoped references, as `findKeyframes` has them); null for none
/// (css.counter_representation.Styles).
pub fn counterStyleOf(context: *anyopaque, name: []const u8, scope: u64) ?*const css.counter_style_descriptors.Data {
    const engine: *StyleEngine = @ptrCast(@alignCast(context));
    const active = if (engine.active) |*active| active else return null;
    var tree: ?*NodeBase = null;
    if (scope != 0) for (active.scopes.keys()) |root| if (scopeSerial(root) == scope) {
        tree = root;
        break;
    };
    while (tree) |root| {
        if (active.scopeOf(root)) |sheets| if (counterStyleIn(active, sheets.sheets.items, name)) |found| return found;
        const host = interfaces.ShadowRoot.get_host(instanceOf(root) orelse break) catch break;
        const outer = treeRoot(instance_bridge.getNodeBase(host) orelse break);
        tree = if (isShadowRoot(outer)) outer else null;
    }
    return counterStyleIn(active, active.sheets.items, name);
}

/// The rule for `name` among one tree's active `sheets`: the last one (CSS Counter Styles 3 2), of the strongest cascade layer.
fn counterStyleIn(active: *const Active, sheets: []const ActiveSheet, name: []const u8) ?*const css.counter_style_descriptors.Data {
    var best: ?*const css.counter_style_descriptors.Data = null;
    var best_layer: u16 = 0;
    for (sheets) |*s| for (s.contents.counter_style_rules.items) |entry| {
        const data = entry.rule.data.counter_style;
        if (!std.mem.eql(u8, data.name, name) or !data.definesStyle() or !s.contents.conditionHolds(entry.condition, &active.media)) continue;
        const layer: u16 = if (entry.layer) |l| s.layer_order[l] else s.import_layer orelse css.cascade.unlayered;
        if (best == null or layer >= best_layer) {
            best = data;
            best_layer = layer;
        }
    };
    return best;
}

/// The serial of the tree around the one whose serial is `scope` in the document of `element`: 0 for the document's own, and where there is none such any more.
pub fn scopeAround(element: *runtime.Instance, scope: u64) u64 {
    const node = instance_bridge.getNodeBase(element) orelse return 0;
    // (Most are said by the tree that the element is in, or by that which it is the host of.)
    const own = treeRoot(node);
    const root = if (isShadowRoot(own) and scopeSerial(own) == scope) own else among: {
        const engine = hooks.engineOf(node.documentInstance() orelse return 0) orelse return 0;
        const active = if (engine.active) |*active| active else return 0;
        break :among for (active.scopes.keys()) |root| {
            if (scopeSerial(root) == scope) break root;
        } else return 0;
    };
    const host = interfaces.ShadowRoot.get_host(instanceOf(root) orelse return 0) catch return 0;
    return treeScopeOf(host);
}

/// The serial of the tree that `element` is in: 0 in its document's own.
pub fn treeScopeOf(element: *runtime.Instance) u64 {
    const root = treeRoot(instance_bridge.getNodeBase(element) orelse return 0);
    return if (isShadowRoot(root)) scopeSerial(root) else 0;
}

/// The custom function lookup a resolution gives the cascade
/// (css.cascade.Context.custom_functions; CSS Mixins 1 §3).
const FunctionLookup = struct {
    res: *Resolution,
    node: *NodeBase,

    fn find(context: *anyopaque, allocator: std.mem.Allocator, declaring_scope: u64, name: []const u8) std.mem.Allocator.Error!?css.custom_functions.Function {
        const self: *FunctionLookup = @ptrCast(@alignCast(context));
        return findFunction(self.res, self.node, allocator, declaring_scope, name);
    }
};

/// CSS Mixins 1 §3 "replace a dashed function" step 1: "dereferencing the
/// dashed function's name as a tree-scoped reference" (§2.1.1: "The name of
/// a @function rule is a tree-scoped name"; CSS Scoping 3 tree-scoped
/// references) - the declaring tree first, then outward through each host's
/// tree to the document, as findKeyframes walks (Blink
/// StyleEngine::FindFunctionAcrossScopes; WebKit d0f53b880e1 and
/// 50e6a9b7f52 for :host rules).
fn findFunction(res: *Resolution, node: *NodeBase, allocator: std.mem.Allocator, declaring_scope: u64, name: []const u8) std.mem.Allocator.Error!?css.custom_functions.Function {
    if (declaring_scope == 0) return functionIn(res, res.active.sheets.items, allocator, name, 0);
    var root = declaringTree(res, node, declaring_scope);
    while (true) {
        if (root.node_type == NodeBase.DOCUMENT_NODE) return functionIn(res, res.active.sheets.items, allocator, name, 0);
        if (res.active.scopeOf(root)) |scope| if (try functionIn(res, scope.sheets.items, allocator, name, scopeSerial(root))) |found| return found;
        if (!isShadowRoot(root)) return null;
        const host = interfaces.ShadowRoot.get_host(instanceOf(root) orelse return null) catch return null;
        var next = instance_bridge.getNodeBase(host) orelse return null;
        while (next.parent_node) |p| next = p;
        root = next;
    }
}

/// The @function rule named `name` among one tree's active `sheets`: "If
/// more than one @function exists for a given name, then the rule in the
/// stronger cascade layer wins, and rules defined later win within the same
/// layer" (§2.1.1; Blink AddNameDefiningRules). Its body's declaration runs
/// whose conditional rules hold now - @media against the document's media
/// values, @container for this element's query container (§3.1 "resolve
/// function styles" step 3: values that refer to the element refer to the
/// calling context's root element) - in order, in `allocator`.
fn functionIn(res: *Resolution, sheets: []const ActiveSheet, allocator: std.mem.Allocator, name: []const u8, scope: u64) std.mem.Allocator.Error!?css.custom_functions.Function {
    var best_sheet: ?*const ActiveSheet = null;
    var best: sheet_mod.FunctionRuleData = undefined;
    var best_layer: u16 = 0;
    for (sheets) |*s| for (s.contents.function_rules.items) |entry| {
        if (!std.mem.eql(u8, entry.rule.data.function.definition.name, name)) continue;
        if (!s.contents.conditionHolds(entry.condition, &res.active.media)) continue;
        const layer: u16 = if (entry.layer) |l| s.layer_order[l] else s.import_layer orelse css.cascade.unlayered;
        if (best_sheet == null or layer >= best_layer) {
            best_sheet = s;
            best = entry;
            best_layer = layer;
        }
    };
    const sheet = best_sheet orelse return null;
    const contents = sheet.contents;
    const queries = res.containerQueries();
    var body: std.ArrayList(*const css.declarations.DeclarationBlock) = .empty;
    var container = false;
    for (contents.function_bodies.items[best.body_start..best.body_end]) |item| {
        if (contents.conditionReadsContainer(item.condition)) container = true;
        if (!contents.conditionHoldsFor(item.condition, &res.active.media, queries)) continue;
        try body.append(allocator, item.block);
    }
    return .{
        .definition = best.rule.data.function.definition,
        .tree_scope = scope,
        .body = try body.toOwnedSlice(allocator),
        .container = container,
    };
}

/// Conditional 5 §7: borrowed for one resolution. Ordinary units never
/// call the provider, and no value keeps this node or stack context.
const ContainerContext = struct { res: *Resolution, node: *NodeBase, inclusive: bool };

/// Conditional 5 §§5.1, 7 and Contain 2 §§3.1–3.2: each physical axis
/// selects an eligible flat ancestor; generated pseudos include their
/// originating element. Styles on this lineage have already been computed.
/// Q96/Q100's Chrome/Firefox/Safari probes agree with WebKit's
/// StyleLengthResolution::resolveContainerUnit: skip boxless containers.
fn containerEligibility(raw: *anyopaque, axis: css.math_values.Context.ContainerAxis) css.math_values.Context.ContainerEligibility {
    const context: *const ContainerContext = @ptrCast(@alignCast(raw));
    var slotted = false;
    var next: FlatParent = if (context.inclusive) .{ .element = context.node } else flatParent(context.node, &slotted);
    var found: css.math_values.Context.ContainerEligibility = .no_eligible_container;
    while (next == .element) {
        const node = next.element;
        const element = instanceOf(node) orelse return .no_eligible_container;
        const state = element_style.existingOf(element) orelse return .no_eligible_container;
        const computed = (state.cached orelse return .no_eligible_container).style;
        if (computed.display().box == .none) {
            // An inner candidate has no box under display:none. A boxed
            // container farther outward may still serve a hidden consumer.
            found = .no_eligible_container;
        } else if (found == .no_eligible_container) {
            // Conditional 5 §5.1: a size or inline-size container, with
            // or without scroll-state and anchored (Anchor Position 2 §2.1).
            const kind = css.container_values.sizeType(computed.get(.container_type));
            if (kind != null and hasSizeOn(computed, kind.?, axis == .width) and @import("content_visibility.zig").applies(element, computed.display())) {
                if (sizeOf(context.res, element)) |record| {
                    found = .{ .size = record.length(axis == .width) };
                } else if (context.res.unsized or !context.res.knowsSizes()) found = .eligible_geometry_unavailable;
            }
        }
        next = flatParent(node, &slotted);
    }
    return found;
}

/// Whether a container of `kind`, whose style is `computed`, has a size on the
/// horizontal axis, or on the vertical one (5.1).
fn hasSizeOn(computed: *const ComputedStyle, kind: css.container_values.SizeType, horizontal: bool) bool {
    return kind == .size or horizontal == (computed.keyword(.writing_mode) == .horizontal_tb);
}

/// How large the content box of `container` is, a size container, for the style
/// that `res` resolves. Null where it has none - no box, or no layout of the
/// document at all - and where nobody knows yet (`Resolution.unsized`).
fn sizeOf(res: *Resolution, container: *runtime.Instance) ?*container_sizes.Record {
    res.sized = true;
    const rare = res.engine.ensureRare() catch return null;
    const containers = rare.containers orelse {
        // The first that asks: no layout said it of any yet.
        if (!hooks.layoutOf(res.document, .is_made)) return null;
        const made = container_sizes.Containers.create(res.engine.allocator) catch return null;
        made.outdated = res.in_layout;
        rare.containers = made;
        // Any box may be a container's from here on, which no element's style says:
        // the layout is told as of another generation.
        rare.generations_told -%= 1;
        res.unsized = true;
        return null;
    };
    if (containers.records.getPtr(@import("../layout_source.zig").idOf(container, .none).id)) |record| return record;
    if (res.in_layout and !containers.last) res.unsized = true else containers.refused = true;
    return null;
}

/// H-R3-ENGINE-RESOLVE. Web Animations 1 5.4.5 "applying the composited
/// result": the base style
/// (the cascade without animations), the effect stack over it, and the
/// cascade again with the composited values at the animation origin (Cascade
/// 5 6.2) - Blink's StyleCascade::ApplyAnimations after the declared
/// cascade, WebKit's base style then setAnimatedPropertiesInStyle. Null when
/// no effect applies after all (the caller cascades as usual).
///
/// `base` is the caller's (borrowed). The CSS transitions with an owning
/// element composite into a block of their own at the transitions level,
/// above every important declaration but the user agent's (CSS Transitions 2 4.2;
/// Blink's active_interpolations_for_transitions beside those for animations).
fn resolveAnimated(res: *Resolution, element: *runtime.Instance, effects: []const animations.effect_stack.Link, pseudo: ?[]const u8, ctx: css.cascade.Context, base: *const ComputedStyle) Error!?*ComputedStyle {
    if (pseudo == null and !isOnPaper(res)) {
        animations.effect_stack.keep(element, base, hasImportant(res, base));
        if (try animations.effect_stack.ownStyle(res.allocator, element, base)) |style| {
            if (builtin.mode == .debug) {
                const aside: @import("../work_counts.zig").Aside = .begin();
                defer aside.end();
                const full = (try cascadeAnimated(res, element, effects, pseudo, ctx, base)) orelse invariant.fail(@src(), "a transition gives a value, and the cascade has none of it");
                defer full.destroy();
                checkMoved(style, full);
            }
            return style;
        }
    }
    return cascadeAnimated(res, element, effects, pseudo, ctx, base);
}

/// `resolveAnimated` by a cascade with the effects' values in it.
fn cascadeAnimated(res: *Resolution, element: *runtime.Instance, effects: []const animations.effect_stack.Link, pseudo: ?[]const u8, ctx: css.cascade.Context, base: *const ComputedStyle) Error!?*ComputedStyle {
    var above: AboveCascade = .{ .ctx = ctx, .matched = res.matched.items, .inherits = &res.parent_non_inherited };
    const cascader: animations.effect_stack.Cascader = .{ .context = &above, .cascadeAbove = AboveCascade.run };
    var animation_block = try animations.effect_stack.animatedBlock(res.allocator, element, effects, pseudo, base, cascader, .animations);
    defer if (animation_block) |*b| b.deinit();
    // (A page is printed as it is when its transitions are over, as in Chrome 160.)
    var transition_block = if (isOnPaper(res)) null else try animations.effect_stack.animatedBlock(res.allocator, element, effects, pseudo, base, cascader, .transitions);
    defer if (transition_block) |*b| b.deinit();
    if (animation_block == null and transition_block == null) return null;
    @import("../work_counts.zig").add(.animated_styles);
    const restore = res.matched.items.len;
    defer dropping.from(&res.matched, restore);
    if (animation_block) |*b| try res.matched.append(res.allocator, .{ .block = b, .source = .{ .origin = .animation } });
    if (transition_block) |*b| try res.matched.append(res.allocator, .{ .block = b, .source = .{ .origin = .transition } });
    return try cascadeRecorded(res, ctx, res.matched.items);
}

fn isOnPaper(res: *const Resolution) bool {
    return res.active.media.isOnPaper();
}

/// Whether a rule of the element says something important of a longhand whose effects could be kept: it goes before them.
fn hasImportant(res: *const Resolution, base: *const ComputedStyle) bool {
    for (res.matched.items) |*m| {
        var it = m.block.typed();
        while (it.next()) |d| if (d.important and animations.effect_stack.standsAlone(base.physical(d.longhand))) return true;
    }
    return false;
}

/// The style of `element` where nothing but the time of its effects has moved since the one that it has, `cached`: made of what the last
/// cascade of it kept (effect_stack `keep`). Null where the cascade has to run.
fn movedAlone(element: *runtime.Instance, cached: *const element_style.Cached, key: Key, is_focused_now: bool, parent_serial: u32, parent_base_serial: u32) Error!?Resolved {
    const base = cached.base orelse return null;
    if (cached.@"volatile" or !cached.validFor(key, is_focused_now) or cached.parent_serial != parent_serial or cached.parent_base_serial != parent_base_serial or cached.rendered != .yes) return null;
    const style = (try animations.effect_stack.moved(base.allocator, element, base, cached.animations)) orelse return null;
    style.about.animated = cached.style.about.animated;
    base.retain();
    return .{ .style = style, .base = base, .rendered = cached.rendered, .transitions_changed = false };
}

/// A value's text for somebody who reads why the program ended.
fn textFor(l: css.properties.Longhand, style: *const ComputedStyle) []const u8 {
    var text: std.ArrayList(u8) = .empty;
    css.properties.serializeValue(l, style.get(l), &text, style.allocator) catch return "?";
    return text.items;
}

/// Debug builds: the style that `movedAlone` makes is the one that the cascade makes.
fn checkMoved(made: *const ComputedStyle, full: *const ComputedStyle) void {
    for (std.enums.values(css.properties.Longhand)) |l| if (css.computed_style.groups.location[@backingInt(l)].stored and !made.get(l).eql(full.get(l)))
        std.debug.panic("a style that is made of kept values differs from the cascade in {s}: it has \"{s}\", and the cascade \"{s}\" (where they read the same, in what a text does not say: -0, or a last digit)", .{ @tagName(l), textFor(l, made), textFor(l, full) });
    inline for (@typeInfo(@TypeOf(made.flags)).@"struct".field_names) |name| if (@field(made.flags, name) != @field(full.flags, name))
        std.debug.panic("a style that is made of kept values differs from the cascade in its flag {s}: it has {any}, and the cascade {any}", .{ name, @field(made.flags, name), @field(full.flags, name) });
    if (made.about.animated != full.about.animated) std.debug.panic("a style that is made of kept values differs from the cascade in what moves in it: it has {any}, and the cascade {any}", .{ made.about.animated, full.about.animated });
}

/// The cascade over `matched`, recording whether it took a non-inherited
/// value from the parent (Resolution.parent_non_inherited): every cascade
/// a resolution runs - the animated one, SMIL's, @starting-style's - as
/// cascadeOrHit records its own.
fn cascadeRecorded(res: *Resolution, ctx: css.cascade.Context, matched: []const Matched) Error!*ComputedStyle {
    var deps: css.cascade.Dependencies = .{};
    var recording = ctx;
    recording.dependencies = &deps;
    const style = try css.cascade.cascade(recording, matched);
    if (deps.parent_non_inherited) res.parent_non_inherited = true;
    return style;
}

/// SVG Animations 2 2.6: the override style of `element`'s CSS property
/// animations whose values are COMPUTED on it (dom.smil.css_values: an
/// interpolated, additive or cumulative color, number or length), as
/// Gecko does it - the underlying value is the element's style without SMIL
/// (SMILCSSProperty::GetBaseValue), each from/to/by/values string a value
/// computed in the element's context (SMILCSSValueType::ValueFromString),
/// here through AboveCascade as a keyframe's is; the arithmetic is Chrome's
/// and Safari's (Blink SVGColorProperty's straight sRGB channels; ruling
/// smil2-2). The block goes into `matched` right after the specified SMIL
/// block, with the same source, so the animated cascade (resolveAnimated)
/// keeps it; `out` owns it until the resolution ends. Null when no
/// animation applies after all.
fn resolveSmil(res: *Resolution, element: *runtime.Instance, ctx: css.cascade.Context, out: *?*css.declarations.DeclarationBlock) Error!?*ComputedStyle {
    // The cascade without the SMIL override block: the underlying values.
    const without = try res.allocator.alloc(Matched, res.matched.items.len);
    defer res.allocator.free(without);
    var count: usize = 0;
    for (res.matched.items, 0..) |entry, i| {
        if (res.smil_entry == i) continue;
        without[count] = entry;
        count += 1;
    }
    const underlying = try cascadeRecorded(res, ctx, without[0..count]);
    defer underlying.destroy();
    var above: AboveCascade = .{ .ctx = ctx, .matched = without[0..count], .inherits = &res.parent_non_inherited };
    const cascader: animations.effect_stack.Cascader = .{ .context = &above, .cascadeAbove = AboveCascade.run };
    var computed = (try smil_animations.computedOverrideBlock(ctx.allocator, res.document, element, underlying, cascader)) orelse return null;
    const block = res.allocator.create(css.declarations.DeclarationBlock) catch |err| {
        computed.deinit();
        return err;
    };
    block.* = computed;
    out.* = block;
    try res.matched.append(res.allocator, .{ .block = block, .source = res.smil_source });
    res.own_blocks = true;
    return try cascadeRecorded(res, ctx, res.matched.items);
}

/// The element's cascade with one more block above every origin (5.3.2
/// "compute a property value" for a keyframe's declarations).
const AboveCascade = struct {
    ctx: css.cascade.Context,
    matched: []const Matched,
    /// Set when a keyframe's or transition's value took a non-inherited
    /// value from the parent (`inherit` in a keyframe): the resolution's
    /// Resolution.parent_non_inherited.
    inherits: *bool,

    fn run(context: *anyopaque, under: ?*const css.declarations.DeclarationBlock, block: *const css.declarations.DeclarationBlock, block_scope: u64) Error!*ComputedStyle {
        const self: *AboveCascade = @ptrCast(@alignCast(context));
        const allocator = self.ctx.allocator;
        const extended = try allocator.alloc(Matched, self.matched.len + 2);
        defer allocator.free(extended);
        @memcpy(extended[0..self.matched.len], self.matched);
        var len = self.matched.len;
        if (under) |u| {
            extended[len] = .{ .block = u, .source = .{ .origin = .animation } };
            len += 1;
        }
        // GH #609: the keyframe block's declarations resolve tree-scoped
        // names in its @keyframes rule's tree (CSS Scoping 3).
        extended[len] = .{ .block = block, .source = .{ .origin = .keyframe, .tree_scope = .{ .serial = block_scope } } };
        var deps: css.cascade.Dependencies = .{};
        var recording = self.ctx;
        recording.dependencies = &deps;
        const style = try css.cascade.cascade(recording, extended[0 .. len + 1]);
        if (deps.parent_non_inherited) self.inherits.* = true;
        return style;
    }
};

/// A url() substituted into a value, parsed against `base` (the consuming
/// declaration's base URL); null when it does not parse (it stays as
/// written).
fn substitutedUrl(context: *const anyopaque, allocator: Allocator, base: []const u8, url: []const u8) ?[]u8 {
    const element: *runtime.Instance = @ptrCast(@alignCast(@constCast(context)));
    const webidl = @import("webidl");
    const base_arg = if (base.len > 0) webidl.Opt(runtime.USVString).passed(base) else webidl.Opt(runtime.USVString).notPassed();
    const parsed = (interfaces.URL.call_static_parse(element, url, base_arg) catch null) orelse return null;
    defer runtime.Instance.deinit(parsed);
    const href = interfaces.URL.get_href(parsed) catch return null;
    defer element.ctx.allocator.free(href);
    return allocator.dupe(u8, href) catch null;
}

/// Values 5 §10: DOM elements only, one-based, using the originating node
/// for pseudo-elements. Blink CSSMathSiblingFunctionValue uses the same
/// DOM sibling relation; Q44 follows the newer outer-scope zero rule.
/// The two-pass fill follows selector_matching's NthIndexCache design,
/// but scalar records live on ElementStyle across separate style reads.
pub fn treeCounts(context: *anyopaque) css.math_values.TreeCounts {
    const node: *NodeBase = @ptrCast(@alignCast(context));
    const parent = node.parent_node orelse return .{ .index = 1, .count = 1 };
    // The element's style reads its position from both ends: its parent's
    // children are affected by positional rules (Blink schedules its
    // TreeCountingInvalidationSet with the :nth-* flags,
    // StyleEngine::ScheduleNthPseudoInvalidations). An element parent only:
    // the invalidation never handles a change under a Document or a shadow
    // root.
    if (parent.node_type == NodeBase.ELEMENT_NODE) if (instanceOf(parent)) |parent_element| if (element_style.of(parent_element)) |state| {
        state.structure.forward = true;
        state.structure.backward = true;
    };
    const element = instanceOf(node);
    const document = if (element) |e| interfaces.Node.get_ownerDocument(e) catch null else null;
    const version = if (document) |d| refcount.treeVersion(d) else null;
    const address = if (document) |d| @intFromPtr(d) else 0;
    const generation = if (document) |d| runtime.SlabAllocator.generationOf(d) else 0;
    if (version) |v| if (element) |e| if (element_style.existingOf(e)) |state| if (state.sibling_counts) |cached| {
        if (cached.matches(address, generation, v)) return cached.value;
    };
    var counts: css.math_values.TreeCounts = .{ .index = 1, .count = 0 };
    var next = parent.firstChild();
    while (next) |sibling| : (next = sibling.next_sibling) {
        if (sibling.node_type != NodeBase.ELEMENT_NODE) continue;
        counts.count += 1;
        if (sibling == node) counts.index = counts.count;
    }
    // Count first, then fill every sibling with the same total. A failed
    // cache allocation leaves the stack answer intact and no node is kept.
    if (version) |v| {
        var index: usize = 0;
        next = parent.firstChild();
        while (next) |sibling| : (next = sibling.next_sibling) {
            if (sibling.node_type != NodeBase.ELEMENT_NODE) continue;
            index += 1;
            const sibling_element = instanceOf(sibling) orelse continue;
            const state = element_style.of(sibling_element) orelse continue;
            _ = state.cacheSiblingCounts(.{
                .value = .{ .index = index, .count = counts.count },
                .document_address = address,
                .document_generation = generation,
                .tree_version = v,
            });
        }
    }
    return counts;
}

/// `treeCounts` of a container for what is in it.
fn countsForContents(context: *anyopaque) css.math_values.TreeCounts {
    const node: *NodeBase = @ptrCast(@alignCast(context));
    if (instanceOf(node)) |element| if (element_style.of(element)) |state| {
        state.structure.contents_count = true;
    };
    return treeCounts(context);
}

/// Values 5 §9.4: borrowed only while the cascade computes this element.
/// The key owns its names; neither the hash nor the computed value retains
/// this stack context, an element pointer, or the pseudo name.
const RandomContext = struct {
    engine: *StyleEngine,
    identity: css.random_values.Identity,
};

fn randomBase(context: *anyopaque, key: css.random_values.CacheKey) Allocator.Error!f64 {
    const input: *RandomContext = @ptrCast(@alignCast(context));
    const rare = try input.engine.ensureRare();
    if (rare.random_seed == null) {
        var seed: [32]u8 = undefined;
        @import("platform").fillRandom(&seed);
        rare.random_seed = seed;
    }
    return css.random_values.baseValue(rare.random_seed.?, key, input.identity);
}

/// attr() asks `element` for an attribute, for its own style or one that hangs on it: from here on a change of any of its
/// attributes may change that style (invalidation.attributeChanged).
fn noteAttributeRead(element: *runtime.Instance) void {
    // An element whose style is made has a state; one with none has nothing cached that a change could leave stale.
    if (element_style.existingOf(element)) |state| state.structure.reads_attributes = true;
}

/// Whether `name` is the name that an HTML element has `said` for in an HTML document: in lower case, as in a selector (HTML 4.16.2), so that nothing
/// reaches an attribute that a script has given a name with capitals (`setAttributeNS`), as in Chrome 160, Firefox 162 and Safari 27.3.
fn isLowered(name: []const u8, said: []const u8) bool {
    if (name.len != said.len) return false;
    for (name, said) |letter, other| if (letter != std.ascii.toLower(other)) return false;
    return true;
}

/// attr() on a pseudo-element reads its originating element. The cascade
/// calls this synchronously; no computed value keeps the context pointer.
fn contentAttribute(context: *const anyopaque, name: []const u8) ?[]const u8 {
    const element: *const runtime.Instance = @ptrCast(@alignCast(context));
    noteAttributeRead(@constCast(element));
    const value = element_data.of(@constCast(element)) orelse return null;
    const document = interfaces.Node.get_ownerDocument(@constCast(element)) catch null;
    const is_html = std.mem.eql(u8, value.namespaceSlice() orelse "", html_namespace) and
        (if (document) |owner| document_internals.getDocumentType(owner) == .html else false);
    var it = value.attributeIterator();
    while (it.nextName()) |entry| {
        if (entry.namespace_uri != null) continue;
        const matches = if (is_html) isLowered(entry.local_name, name) else std.mem.eql(u8, entry.local_name, name);
        if (matches) return it.value();
    }
    return null;
}

/// Values 5 §8.7, CSS Scoping (csswg-drafts#12721): a ::part reference
/// reads the host in its declaration's scope, including exportparts. A
/// slotted or :host declaration names an inner scope, not an ancestor of
/// the real element, and therefore keeps that element. No pointer escapes.
fn attributeOrigin(element: *runtime.Instance, declaration_scope: u64) *runtime.Instance {
    var candidate = element;
    while (true) {
        var root = instance_bridge.getNodeBase(candidate) orelse return element;
        while (root.parent_node) |parent| root = parent;
        if (scopeSerial(root) == declaration_scope) return candidate;
        if (!isShadowRoot(root)) return element;
        candidate = interfaces.ShadowRoot.get_host(instanceOf(root) orelse return element) catch return element;
    }
}

/// Namespace-aware, declaration-scoped lookup for the shared attr Host.
/// The legacy get(name) remains available to existing content callers.
fn scopedContentAttribute(context: *const anyopaque, declaration_scope: u64, map: ?*const css.substitution.NamespaceMap, prefix: ?[]const u8, name: []const u8) ?css.substitution.Attribute {
    const styled: *const runtime.Instance = @ptrCast(@alignCast(context));
    const element = attributeOrigin(@constCast(styled), declaration_scope);
    noteAttributeRead(element);
    const namespace = if (prefix) |p| (map orelse return null).lookup(p) orelse return null else "";
    const data = element_data.of(element) orelse return null;
    const document = interfaces.Node.get_ownerDocument(element) catch null;
    const is_html = std.mem.eql(u8, data.namespaceSlice() orelse "", html_namespace) and
        (if (document) |owner| document_internals.getDocumentType(owner) == .html else false);
    var iterator = data.attributeIterator();
    while (iterator.nextName()) |entry| {
        if (!std.mem.eql(u8, namespace, entry.namespace_uri orelse "")) continue;
        const matches = if (is_html) isLowered(entry.local_name, name) else std.mem.eql(u8, entry.local_name, name);
        if (!matches) continue;
        return .{
            .origin = @intFromPtr(element),
            .value = iterator.value(),
            .namespace = if (namespace.len == 0) null else entry.namespace_uri,
            .local_name = entry.local_name,
        };
    }
    return null;
}

// ============================================================================
// Container queries (CSS Conditional 5 5.4, 6.2)
// ============================================================================

/// The element whose rules collectMatched matches (Resolution.query_subject).
const QuerySubject = struct {
    node: *NodeBase,
    /// A pseudo-element of `node`: its originating element is the first
    /// candidate query container ("generated pseudos include their
    /// originating element", as containerEligibility reads 5.1).
    pseudo: bool,
};

/// A selected query container: the element and its computed style (cached:
/// the lineage resolves root-down, so an ancestor's style is current before
/// its descendants' rules are matched).
const QueryContainer = struct {
    element: *runtime.Instance,
    style: *const ComputedStyle,
};

/// sheet.ContainerQueries' `holds` for the resolution's subject: an
/// @container rule's <container-condition>#, "true if any of its component
/// <container-condition>s are true" (5.4), each selecting its own query
/// container. Out of memory, a condition is not true.
fn containerHolds(context: *anyopaque, compiled: *const css.container_queries.Compiled) bool {
    const res: *Resolution = @ptrCast(@alignCast(context));
    res.container_read = true;
    const subject = res.query_subject orelse return false;
    for (compiled.conditions) |condition| {
        if (containerConditionHolds(res, subject, condition) catch false) return true;
    }
    return false;
}

/// One <container-condition> (5.4): "the query container to be queried is
/// selected from among the element's ancestor query containers that are
/// established as a valid query container for all the container features
/// in the <container-query>. If the <container-query> contains unknown or
/// unsupported container features, no query container will be selected
/// ... The <container-name> filters the set of query containers considered
/// to just those with a matching query container name." With no eligible
/// ancestor the query is unknown; with no <container-query> the container
/// is eligible "as long as the <container-name> matches".
fn containerConditionHolds(res: *Resolution, subject: QuerySubject, condition: css.container_queries.CompiledCondition) anyerror!bool {
    if (condition.needs.unknown) return false;
    const container = queryContainer(subject, condition.name, condition.needs) orelse return false;
    const holds = if (condition.query) |query| blk: {
        var evaluation: ContainerEvaluation = .{ .res = res, .container = container };
        break :blk (try css.container_queries.Compiled.evaluate(query, &evaluation)) == .true;
    } else true;
    // The probe: this rule's @container selected the probed container.
    if (res.container_probe) |probe| if (holds and container.element == probe.container) {
        probe.pending = true;
    };
    return holds;
}

/// What `queriesContainer` asks of one resolution: whether a rule that
/// matched the element had an @container whose query container is
/// `container` (Blink's InspectorDOMAgent::ContainerQueriedByElement walks
/// the matched rules' parent @container rules for the same answer).
pub const ContainerProbe = struct {
    container: *runtime.Instance,
    /// The rule being matched now selected the container.
    pending: bool = false,
    /// A matched rule did.
    hit: bool = false,
};

/// Whether `element`'s style queries `container`: one of the style rules
/// that match it sits in an @container rule whose query container, for
/// this element, is `container` (CDP's
/// DOM.getQueryingDescendantsForContainer; Blink's
/// ContainerQueriedByElement). Read only: the element's rules are matched
/// once more with the probe set, and nothing is cached from it.
pub fn queriesContainer(element: *runtime.Instance, container: *runtime.Instance) bool {
    // The element's (and its ancestors') styles first: the query containers
    // are read from their cached styles.
    _ = (resolvedStyle(element, null) catch return false) orelse return false;
    const node = instance_bridge.getNodeBase(element) orelse return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    const engine = hooks.engineOf(document) orelse return false;
    const state = element_style.of(element) orelse return false;
    engine.enterResolution();
    defer engine.resolving = false;
    const active = engine.ensureActive(document) catch return false;
    var probe: ContainerProbe = .{ .container = container };
    const singletons = singletonState(engine, document);
    var res: Resolution = .{
        .allocator = engine.allocator,
        .document = document,
        .engine = engine,
        .active = active,
        .key = .{ .tree_version = engine.styleTreeVersion(document), .generation = readGeneration(engine, document), .slot_version = engine.slotVersion(), .singletons = singletons.key },
        .focused_element = singletons.focused,
        .container_probe = &probe,
    };
    defer res.deinit();
    var reads: selector_matching.StateReads = .{};
    collectMatched(&res, element, node, state, null, &reads) catch return false;
    return probe.hit;
}

/// Active stylesheets of `document` (document tree, shadow trees, and
/// watched top-level sheets including disabled / non-matching-media sheets),
/// deduplicated in document order. Read-only, for CDP `CSS.enable` /
/// `CSS.styleSheetAdded`.
pub fn activeStyleSheets(allocator: Allocator, document: *runtime.Instance) Error![]inspect_mod.ActiveSheetEntry {
    const engine = hooks.engineOf(document) orelse return &.{};
    try engine.sheetsStandAlone(document);
    engine.enterResolution();
    defer engine.resolving = false;
    const active = try engine.ensureActive(document);
    var out: std.ArrayList(inspect_mod.ActiveSheetEntry) = .empty;
    errdefer out.deinit(allocator);
    const appendUnique = struct {
        fn add(a: Allocator, list: *std.ArrayList(inspect_mod.ActiveSheetEntry), rec: *SheetRecord, is_shadow: bool) Error!void {
            for (list.items) |existing| if (existing.record == rec) return;
            try list.append(a, .{ .record = rec, .is_shadow = is_shadow });
        }
    }.add;
    for (active.sheets.items) |s| try appendUnique(allocator, &out, s.record, false);
    for (active.watched.list.items) |w| try appendUnique(allocator, &out, w.record, false);
    var trees = try active.scopesWith(allocator, null);
    defer trees.deinit(allocator);
    for (trees.items) |scope| {
        for (scope.sheets.items) |s| try appendUnique(allocator, &out, s.record, true);
        for (scope.watched.list.items) |w| try appendUnique(allocator, &out, w.record, true);
    }
    return out.toOwnedSlice(allocator);
}

const inspected_pseudos = [_][]const u8{
    "before",
    "after",
    "marker",
    "first-line",
    "first-letter",
    "selection",
    "placeholder",
    "backdrop",
};

/// Read-only inspection of all matched CSS rules, presentational hints,
/// pseudo-element rules, referenced `@keyframes` rules, active `@property`
/// rules, and `CSS.registerProperty` registrations for `element`.
/// Used by CDP `CSS.getMatchedStylesForNode` and `CSS.getInlineStylesForNode`.
pub fn inspectMatchedRules(allocator: Allocator, element: *runtime.Instance) Error!inspect_mod.Inspection {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return .{};
    const engine = hooks.engineOf(document) orelse return .{};
    try engine.sheetsStandAlone(document);
    // Ensure lineage styles are resolved so @container style queries and
    // computed animation-name are current.
    _ = (try resolvedStyle(element, null)) orelse return .{};
    const node = instance_bridge.getNodeBase(element) orelse return .{};
    const state = element_style.of(element) orelse return .{};
    const registry = try engine.propertyRegistry(document);
    engine.enterResolution();
    defer engine.resolving = false;
    const active = try engine.ensureActive(document);

    var collector: inspect_mod.Collector = .{ .allocator = allocator };
    defer collector.deinit();

    const singletons = singletonState(engine, document);
    var res: Resolution = .{
        .allocator = engine.allocator,
        .document = document,
        .engine = engine,
        .active = active,
        .key = .{ .tree_version = engine.styleTreeVersion(document), .generation = readGeneration(engine, document), .slot_version = engine.slotVersion(), .singletons = singletons.key },
        .focused_element = singletons.focused,
        .inspect_collector = &collector,
    };
    defer res.deinit();

    var result: inspect_mod.Inspection = .{};
    errdefer result.deinit(allocator);

    var reads: selector_matching.StateReads = .{};
    try collectMatched(&res, element, node, state, null, &reads);
    result.matched_rules = try collector.buildMatchedRules(allocator);
    if (collector.presentation_hints.items.len > 0) {
        result.presentation_hints = try allocator.dupe(*const css.declarations.DeclarationBlock, collector.presentation_hints.items);
    }

    // Pseudo-element matched rules.
    var pseudos: std.ArrayList(inspect_mod.PseudoMatches) = .empty;
    errdefer {
        for (pseudos.items) |pm| {
            for (pm.matches) |m| allocator.free(m.matching_selectors);
            if (pm.matches.len > 0) allocator.free(pm.matches);
        }
        pseudos.deinit(allocator);
    }
    for (inspected_pseudos) |pseudo_name| {
        dropping.all(&res.matched);
        collector.reset();
        try collectMatched(&res, element, node, state, pseudo_name, &reads);
        if (collector.raw.items.len > 0) {
            const pm_rules = try collector.buildMatchedRules(allocator);
            try pseudos.append(allocator, .{ .pseudo_type = pseudo_name, .matches = pm_rules });
        }
    }
    if (pseudos.items.len > 0) {
        result.pseudo_matches = try pseudos.toOwnedSlice(allocator);
    }

    // Referenced @keyframes rules (from computed animation-name).
    if (state.cached) |cached| {
        const anim_names = cached.style.get(.animation_name);
        if (anim_names == .animation_list) {
            var kf_list: std.ArrayList(inspect_mod.KeyframesEntry) = .empty;
            errdefer kf_list.deinit(allocator);
            for (anim_names.animation_list.items.items) |item| {
                if (item != .name) continue;
                if (findKeyframesEntry(&res, node, anim_names.animation_list.tree_scope.serial, item.name)) |entry| {
                    var dup = false;
                    for (kf_list.items) |k| if (k.rule == entry.rule) {
                        dup = true;
                        break;
                    };
                    if (!dup) try kf_list.append(allocator, entry);
                }
            }
            if (kf_list.items.len > 0) {
                result.keyframes_rules = try kf_list.toOwnedSlice(allocator);
            }
        }
    }

    // Active @property rules.
    {
        var prop_rules: std.ArrayList(inspect_mod.PropertyRuleEntry) = .empty;
        errdefer prop_rules.deinit(allocator);
        for (active.sheets.items) |*s| {
            for (s.contents.property_rules.items) |entry| {
                if (!s.contents.conditionHoldsFor(entry.condition, &active.media, null)) continue;
                try prop_rules.append(allocator, .{ .rule = entry.rule, .sheet = s.record });
            }
        }
        if (prop_rules.items.len > 0) {
            result.property_rules = try prop_rules.toOwnedSlice(allocator);
        }
    }

    // Script-registered custom properties (`CSS.registerProperty`).
    if (registry) |reg| {
        if (reg.scripted.entries.count() > 0) {
            var regs: std.ArrayList(inspect_mod.RegisteredPropertyEntry) = .empty;
            errdefer regs.deinit(allocator);
            var it = reg.scripted.entries.valueIterator();
            while (it.next()) |rec_ptr| {
                const rec = rec_ptr.*;
                try regs.append(allocator, .{
                    .name = rec.name,
                    .syntax = rec.syntax_text,
                    .inherits = rec.inherits,
                    .initial_value = rec.initial_text,
                });
            }
            result.registered_properties = try regs.toOwnedSlice(allocator);
        }
    }

    return result;
}

fn findKeyframesEntry(res: *Resolution, node: *NodeBase, declaring_scope: u64, name: []const u8) ?inspect_mod.KeyframesEntry {
    if (declaring_scope == 0) return keyframesEntryIn(res, res.active.sheets.items, name);
    var current: ?*NodeBase = node;
    while (current) |n| {
        var root = n;
        while (root.parent_node) |p| root = p;
        if (scopeSerial(root) == declaring_scope) {
            if (root.node_type == NodeBase.DOCUMENT_NODE) return keyframesEntryIn(res, res.active.sheets.items, name);
            if (res.active.scopeOf(root)) |scope| {
                if (keyframesEntryIn(res, scope.sheets.items, name)) |entry| return entry;
            }
            // SVG 2 5.5.3: a use-element shadow tree cloned from another
            // document has that document's sheets (collectMatched). They
            // were made active when its instance matched them; a failure to
            // make them so now finds no @keyframes there.
            if (svg_use_shadow.ruleSourceOf(root)) |source| if (source == .document) {
                const sheets = otherDocumentSheets(res, source.document) catch &.{};
                if (keyframesEntryIn(res, sheets, name)) |entry| return entry;
            };
            break;
        }
        if (isShadowRoot(root)) {
            const host = interfaces.ShadowRoot.get_host(instanceOf(root) orelse break) catch break;
            current = instance_bridge.getNodeBase(host);
        } else break;
    }
    return keyframesEntryIn(res, res.active.sheets.items, name);
}

fn keyframesEntryIn(res: *Resolution, sheets: []const ActiveSheet, name: []const u8) ?inspect_mod.KeyframesEntry {
    var best: ?inspect_mod.KeyframesEntry = null;
    var best_layer: u16 = 0;
    for (sheets) |*s| for (s.contents.keyframes_rules.items) |entry| {
        if (!std.mem.eql(u8, entry.rule.prelude, name)) continue;
        if (!s.contents.conditionHoldsFor(entry.condition, &res.active.media, null)) continue;
        const layer = if (entry.layer) |l| s.layer_order[l] else s.import_layer orelse css.cascade.unlayered;
        if (best == null or layer >= best_layer) {
            best = .{ .rule = entry.rule, .sheet = s.record };
            best_layer = layer;
        }
    };
    return best;
}

/// The nearest flat-tree ancestor - the originating element first for a
/// pseudo-element - that is a valid query container for `needs` and, with a
/// name, lists it in its container-name (5.1-5.2): every element is a style
/// container (container-type: normal "remains a query container for
/// container style queries"); a size feature needs a size or inline-size
/// container, scroll-state() a scroll-state one.
fn queryContainer(subject: QuerySubject, name: []const u8, needs: css.container_queries.Needs) ?QueryContainer {
    var slotted = false;
    var next: FlatParent = if (subject.pseudo) .{ .element = subject.node } else flatParent(subject.node, &slotted);
    while (next == .element) {
        const node = next.element;
        const element = instanceOf(node) orelse return null;
        const state = element_style.existingOf(element) orelse return null;
        const style = (state.cached orelse return null).style;
        if (eligibleQueryContainer(style, name, needs)) return .{ .element = element, .style = style };
        next = flatParent(node, &slotted);
    }
    return null;
}

/// The pseudo-elements an element generates boxes for, of those CDP's DOM
/// domain reports (Blink keeps a PseudoElement node for each:
/// ForEachSupportedPseudo's before, after, marker, backdrop).
pub const GeneratedPseudos = packed struct(u8) {
    before: bool = false,
    after: bool = false,
    marker: bool = false,
    backdrop: bool = false,
    /// Of a select that the page draws, and of its options (HTML 15.5.16, CSS Forms 1 4.1 and 4.3).
    checkmark: bool = false,
    picker_icon: bool = false,
    /// The select has no button of the page's: it shows a text of its own.
    label: bool = false,
    /// What a details element shows in the place of its summary, where it has none (HTML 4.11.1).
    legend: bool = false,
};

/// Which pseudo-elements `element` has now, as Blink decides at its style
/// recalc whether to make a PseudoElement (Element::UpdatePseudoElement:
/// CanGeneratePseudoElement - the element has a computed style that is not
/// display: none - and PseudoElementLayoutObjectIsNeeded - the
/// pseudo-element's own display is not none and, for ::before and ::after,
/// its content is not none or normal; ::marker only on a list item, its
/// content not none; ::backdrop only in the top layer). Read only: styles
/// are resolved as getComputedStyle would. CDP's DOM agents ask (lane
/// cdpd1).
pub fn generatedPseudos(element: *runtime.Instance) GeneratedPseudos {
    return generatedPseudosWith(element, true, null);
}

/// generatedPseudos as a layout needs them: an outside ::marker takes no
/// space in its list item's flow (CSS Lists 3 3.1; Blink places it beside
/// the first line, outside the content box), so an inside marker is
/// looked at, and an outside one that may be a picture, which may be higher
/// than the item's own letters (GitHub #1708). The style of any other is
/// never resolved for a geometry read (the platform layout's
/// LayoutSource.children).
pub fn generatedPseudosForLayout(element: *runtime.Instance) GeneratedPseudos {
    return generatedPseudosWith(element, false, null);
}

/// generatedPseudosForLayout for a layout pass, which must tell "no
/// pseudo-element box" from a style it could not resolve: out of memory
/// resolving the element's style or a pseudo-element's, it fails instead of
/// answering none, and dom.layout_source marks the pass as having run out
/// (protocol 6.9 passRanOutOfMemory; GitHub #635, [ruling lazy635-21]). The
/// answer is generatedPseudosForLayout's whenever every resolution succeeds.
/// `style` is the element's, which the pass has read, through `reader` where it
/// has one (GitHub #1139), and holds (GitHub #847).
pub fn generatedPseudosForLayoutChecked(element: *runtime.Instance, style: *const ComputedStyle, reader: ?*TreeStyleReader) Error!GeneratedPseudos {
    var failed = false;
    const pseudos = generatedPseudosOf(element, style, false, reader, &failed);
    if (failed) return error.OutOfMemory;
    return pseudos;
}

/// `failed`, when given, is set when a resolution ran out of memory (and the
/// answer counted that pseudo-element as having no box); null, the answer
/// alone, as before.
fn generatedPseudosWith(element: *runtime.Instance, outside_markers: bool, failed: ?*bool) GeneratedPseudos {
    const style = (resolvedStyle(element, null) catch {
        if (failed) |flag| flag.* = true;
        return .{};
    }) orelse return .{};
    return generatedPseudosOf(element, style, outside_markers, null, failed);
}

/// `generatedPseudosWith` of an element whose computed style is `style`.
fn generatedPseudosOf(element: *runtime.Instance, style: *const ComputedStyle, outside_markers: bool, reader: ?*TreeStyleReader, failed: ?*bool) GeneratedPseudos {
    const state = element_style.existingOf(element) orelse return .{};
    const cached = state.cached orelse return .{};
    if (cached.rendered == .no) return .{};
    const display = style.display();
    if (display.box == .none) return .{};
    var out: GeneratedPseudos = .{};
    // ::before and ::after only where a rule with content can match the
    // element (Cached.generated, a superset): elsewhere neither has a box,
    // and resolving their styles to find that out costs two resolutions per
    // element on every full read (Blink's Element::CanGeneratePseudoElement
    // asks the same bits first). A list item's ::marker always may: the
    // user agent's list-style makes it. (A fieldset is never one: it acts as
    // a flow-root, HTML 15.3.12.)
    if (cached.generated.before) out.before = pseudoGenerates(element, "before", true, reader, failed);
    if (cached.generated.after) out.after = pseudoGenerates(element, "after", true, reader, failed);
    if (display.list_item and (outside_markers or generated_text.isInside(style) or mayMoveLine(element, style, &cached)) and !@import("rendered_legend.zig").isFieldset(element)) out.marker = pseudoGenerates(element, "marker", false, reader, failed);
    // (A document element has none while it is fullscreen, as it stays where it is: what it has to be behind is all that there is. So in Chrome 159; Firefox 162 and Safari 27.3 were not asked.)
    if (inTopLayerOf(element) and style.keyword(.overlay) == .auto and !@import("../layout_source.zig").isDocumentElement(element)) out.backdrop = pseudoGenerates(element, "backdrop", false, reader, failed);
    if (style.flags.in_base_appearance) partsOfSelect(element, reader, failed, &out);
    if (element.vtable == &interfaces.HTMLDetailsElement.vtable) if (instance_bridge.getNodeBase(element)) |node| {
        if (details_contents.firstSummary(node) == null) out.legend = pseudoGenerates(element, "-internal-legend", true, reader, failed);
    };
    return out;
}

/// Whether the marker beside the list item `element`, whose style is `style`, may be higher than the item's own letters are: a picture - its `list-style-image`,
/// or one in the `content` that a rule gives it - or letters of its own.
fn mayMoveLine(element: *runtime.Instance, style: *const ComputedStyle, cached: *const element_style.Cached) bool {
    if (generated_text.hasMarkerImage(style)) return true;
    if (!cached.generated.marker) return false;
    // (Most of those rules are for its color.)
    const node = instance_bridge.getNodeBase(element) orelse return true;
    const engine = invalidation.engineOfNode(node.getNodeDocument() orelse return true) orelse return true;
    return engine.picturedPseudos().contains(.marker) or engine.givesMarkersLetters();
}

/// The pseudo-element `name` of `element` has a box: its display is not
/// none, and its content generates something - a list for ::before and
/// ::after (none and normal compute to nothing there), anything but none
/// otherwise.
noinline fn partsOfSelect(element: *runtime.Instance, reader: ?*TreeStyleReader, failed: ?*bool, out: *GeneratedPseudos) void {
    if (element.vtable == &interfaces.HTMLOptionElement.vtable) out.checkmark = pseudoGenerates(element, "checkmark", true, reader, failed);
    if (selectKind(element) != .drop_down) return;
    out.picker_icon = pseudoGenerates(element, "picker-icon", true, reader, failed);
    out.label = !hasButton(element);
}

/// Whether the page has a button of its own in `select` (`isSelectButton`).
fn hasButton(select: *runtime.Instance) bool {
    const node = instance_bridge.getNodeBase(select) orelse return false;
    var at = node.firstChild();
    while (at) |child| : (at = child.next_sibling) if (child.node_type == NodeBase.ELEMENT_NODE) return isSelectButton(select, child);
    return false;
}

fn pseudoGenerates(element: *runtime.Instance, comptime name: []const u8, comptime needs_list: bool, reader: ?*TreeStyleReader, failed: ?*bool) bool {
    const there = if (reader) |r| r.walkPseudo(element, name) catch null else null;
    const style = there orelse (resolvedStyle(element, name) catch {
        if (failed) |flag| flag.* = true;
        return false;
    }) orelse return false;
    return style.display().box != .none and contentGenerates(style, needs_list, comptime std.mem.eql(u8, name, "marker"));
}

/// Whether the ::before, ::after or ::marker `name`, whose style is `style`, has a box in its element, which has `own` and one itself: a marker has it in a
/// list item alone, and each by its content.
fn hasGeneratedBox(name: []const u8, style: *const ComputedStyle, own: ?*const ComputedStyle) bool {
    const is_marker = std.mem.eql(u8, name, "marker");
    if (is_marker) if (own) |of_element| if (!of_element.display().list_item) return false;
    return contentGenerates(style, !is_marker, is_marker);
}

/// Whether the content of a pseudo-element with the style `style` makes something. `needs_list`: with `none` and `normal` it does not.
fn contentGenerates(style: *const ComputedStyle, needs_list: bool, is_marker: bool) bool {
    const content = style.get(.content);
    if (content == .content) return true;
    if (needs_list) return false;
    if (content == .keyword and content.keyword == .none) return false;
    // CSS Lists 3 3.2: a marker with nothing in it has no box.
    return !is_marker or generated_text.Marker.of(style) != .nothing or generated_text.hasMarkerImage(style);
}

pub fn inTopLayerOf(element: *runtime.Instance) bool {
    const layer = (top_layer_mod.ofElement(element, false) catch null) orelse return false;
    return layer.inTopLayer(element);
}

/// What CDP's DOM.getContainerForNode asks for (Blink's ContainerSelector
/// from its params): a container name, the axes a size query would read,
/// and the scroll-state and anchored container types.
pub const ContainerRequest = struct {
    name: []const u8 = "",
    physical_horizontal: bool = false,
    physical_vertical: bool = false,
    logical_inline: bool = false,
    logical_block: bool = false,
    scroll_state: bool = false,
    anchored: bool = false,
};

/// The element's query container for `request` (CDP DOM.getContainerForNode:
/// Blink's StyleResolver::FindContainerForElement ->
/// ContainerQueryEvaluator::FindContainer): the nearest flat-tree ancestor
/// whose computed container-name lists the name (any, with none) and whose
/// container-type has every type the request selects
/// (ContainerSelector::Type: a physical axis is the candidate's inline or
/// block axis by its writing mode; inline needs inline-size or size, block
/// needs size). Read only: styles are resolved as getComputedStyle would.
/// No anchored container type exists here, so a request for one finds none.
pub fn findQueryContainer(element: *runtime.Instance, request: ContainerRequest) ?*runtime.Instance {
    if (request.anchored) return null;
    const node = instance_bridge.getNodeBase(element) orelse return null;
    var slotted = false;
    var next = flatParent(node, &slotted);
    while (next == .element) {
        const candidate = instanceOf(next.element) orelse return null;
        const style = (resolvedStyle(candidate, null) catch null) orelse return null;
        if (requestMatches(style, request)) return candidate;
        next = flatParent(next.element, &slotted);
    }
    return null;
}

fn requestMatches(style: *const ComputedStyle, request: ContainerRequest) bool {
    if (request.name.len != 0 and !css.container_values.namesContain(style.get(.container_name), request.name)) return false;
    const horizontal = switch (style.keyword(.writing_mode)) {
        .vertical_rl, .vertical_lr, .sideways_rl, .sideways_lr => false,
        else => true,
    };
    const inline_axis = request.logical_inline or (if (horizontal) request.physical_horizontal else request.physical_vertical);
    const block_axis = request.logical_block or (if (horizontal) request.physical_vertical else request.physical_horizontal);
    const container_type = style.get(.container_type);
    const size = css.container_values.sizeType(container_type);
    if (inline_axis and size == null) return false;
    if (block_axis and size != .size) return false;
    if (request.scroll_state and !css.container_values.hasScrollState(container_type)) return false;
    return true;
}

fn eligibleQueryContainer(style: *const ComputedStyle, name: []const u8, needs: css.container_queries.Needs) bool {
    if (name.len != 0 and !css.container_values.namesContain(style.get(.container_name), name)) return false;
    const container_type = style.get(.container_type);
    if (needs.size.any()) {
        const kind = css.container_values.sizeType(container_type) orelse return false;
        const axes = needs.size.physical(style.keyword(.writing_mode) != .horizontal_tb);
        if (axes.width and !hasSizeOn(style, kind, true) or axes.height and !hasSizeOn(style, kind, false)) return false;
    }
    if (needs.scroll_state and !css.container_values.hasScrollState(container_type)) return false;
    return true;
}

/// A container style query (6.2) against a selected query container: its
/// computed values, and query values "computed with respect to the query
/// container". Custom properties only, as all three engines ship them
/// (container_queries.featureName; a standard property's feature is
/// unknown, if_function.isQueryableStyleFeature).
const ContainerEvaluation = struct {
    res: *Resolution,
    container: QueryContainer,

    /// A style() query of the compiled condition (container_queries.Node).
    pub fn styleQuery(self: *ContainerEvaluation, query: *const css.if_function.StyleQuery) anyerror!css.container_queries.Truth {
        return query.evaluate(self) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => .false,
        };
    }

    /// A size feature (6.1) of the container's content box. "If the query
    /// container does not have a principal box, or the principal box is not a
    /// layout containment box, or the query container does not support container
    /// size queries on the relevant axes, then the result of evaluating the size
    /// feature is unknown."
    pub fn sizeQuery(self: *ContainerEvaluation, question: *const css.container_sizes.Question) anyerror!css.container_queries.Truth {
        const container = self.container;
        if (!@import("content_visibility.zig").applies(container.element, container.style.display())) return .unknown;
        var arena = std.heap.ArenaAllocator.init(self.res.allocator);
        defer arena.deinit();
        var sized: Sized = .{ .evaluation = self, .record = sizeOf(self.res, container.element) orelse return .unknown, .arena = arena.allocator() };
        return question.evaluate(&sized);
    }

    /// What a size feature asks of the container (css.container_sizes.Question).
    const Sized = struct {
        evaluation: *ContainerEvaluation,
        record: *container_sizes.Record,
        arena: Allocator,

        pub fn size(self: *const Sized) css.container_sizes.Size {
            return self.record.size;
        }
        pub fn vertical(self: *const Sized) bool {
            return self.evaluation.container.style.keyword(.writing_mode) != .horizontal_tb;
        }
        pub fn range(self: *const Sized, horizontal: bool) ?*css.container_sizes.Range {
            return self.record.range(horizontal);
        }
        /// "Relative length units (including container query length units) and
        /// custom properties in container query conditions are evaluated based on
        /// the computed values of the query container" (6.1).
        pub fn resolve(self: *Sized, value: css.math_values.Numeric) ?f64 {
            var around = self.evaluation.unitsAround();
            const out = self.evaluation.mathContextWith(&around).resolve(value);
            return if (out.unit == .px) out.value else null;
        }
        pub fn length(self: *Sized, text: []const u8) Error!?f64 {
            const value = (try self.numeric(text)) orelse return null;
            return if (value.dimension == .length or value.dimension == .number and value.value == 0) value.value else null;
        }
        pub fn number(self: *Sized, text: []const u8) Error!?f64 {
            const value = (try self.numeric(text)) orelse return null;
            return if (value.dimension == .number) value.value else null;
        }
        pub fn substitute(self: *Sized, text: []const u8) Error!?[]const u8 {
            return self.evaluation.substitute(self.arena, text);
        }
        fn numeric(self: *Sized, text: []const u8) Error!?css.substitution.Numeric {
            const plain = (try self.substitute(text)) orelse return null;
            var around = self.evaluation.unitsAround();
            return css.cascade.numericOperand(self.arena, plain, self.evaluation.mathContextWith(&around));
        }
    };

    /// The containers that the container's own units are of: those around it.
    const Units = struct { context: ContainerContext, note: css.math_values.UnavailableNote = .{} };

    fn unitsAround(self: *const ContainerEvaluation) Units {
        return .{ .context = .{ .res = self.res, .node = instance_bridge.getNodeBase(self.container.element).?, .inclusive = false } };
    }

    /// `mathContext` with the containers around it, and its place among its
    /// siblings: "Tree counting functions are evaluated against the container
    /// element" (6.1).
    fn mathContextWith(self: *const ContainerEvaluation, of: *Units) css.math_values.Context {
        var context = self.mathContext();
        context.container = .{ .context = &of.context, .get = containerEligibility, .note = &of.note };
        context.tree_count_provider = .{ .context = of.context.node, .get = countsForContents };
        return context;
    }

    /// One <style-feature>, for if_function's expression tree.
    pub fn evaluate(self: *ContainerEvaluation, feature: css.if_function.StyleFeature) Error!css.if_function.Truth {
        var arena = std.heap.ArenaAllocator.init(self.res.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        switch (feature) {
            // "A style feature without a value evaluates to true if the
            // computed value is different from the initial value for the
            // given property."
            .boolean => |name| {
                const value = self.container.style.customValue(name) orelse return .false;
                if (self.registration(name)) |entry| {
                    if (entry.initial) |initial| if (css.cascade.tokensEqual(value.computed().text, initial.computed().text)) return .false;
                }
                return .true;
            },
            // "evaluates to true if the computed value of the given property
            // on the query container matches the given value (which is also
            // computed with respect to the query container)".
            .plain => |plain| {
                const current = self.container.style.customValue(plain.name);
                if (css.custom_properties.cssWideKeyword(plain.value)) |keyword| {
                    // "The remaining non-cascade-dependent CSS-wide keywords
                    // are computed with respect to the query container";
                    // revert and revert-layer make the query false.
                    const expected: ?*css.custom_properties.Text = switch (keyword) {
                        .initial => if (self.registration(plain.name)) |entry| entry.initial else null,
                        .inherit, .unset => self.parentValue(plain.name),
                        .revert, .revert_layer, .revert_rule => return .false,
                    };
                    if (current == null or expected == null) return if (current == null and expected == null) .true else .false;
                    return if (css.cascade.tokensEqual(current.?.computed().text, expected.?.computed().text)) .true else .false;
                }
                const value = current orelse return .false;
                var query = (try self.substitute(a, plain.value)) orelse return .false;
                if (self.registration(plain.name)) |entry| if (!entry.syntax.universal) {
                    query = (try self.computeTyped(a, &entry.syntax, query)) orelse return .false;
                };
                return if (css.cascade.tokensEqual(value.computed().text, query)) .true else .false;
            },
            // 6.2 "To evaluate a <style-range>": a custom property name is
            // substituted as var() would, other operands substituted, each
            // parsed as one numeric value (else false), and compared.
            .range => |range| {
                var values: [3]css.substitution.Numeric = undefined;
                var around = self.unitsAround();
                const math = self.mathContextWith(&around);
                for (range.operands, 0..) |operand, i| {
                    const text = if (std.mem.startsWith(u8, operand, "--") and css.custom_properties.isName(operand))
                        (self.container.style.customValue(operand) orelse return .false).computed().text
                    else
                        (try self.substitute(a, operand)) orelse return .false;
                    values[i] = (try css.cascade.numericOperand(a, text, math)) orelse return .false;
                }
                return css.if_function.compareRange(values[0..range.operands.len], range.comparisons);
            },
        }
    }

    fn registration(self: *const ContainerEvaluation, name: []const u8) ?*const css.registered_properties.Snapshot.Entry {
        const snapshot = self.container.style.registered orelse return null;
        return snapshot.find(name);
    }

    /// What `text`, the value of a query, computes to for a registered property whose syntax is `syntax`; null where it is none of that. (As css.cascade's `queryValueMatchesCallback` has it for if().)
    fn computeTyped(self: *const ContainerEvaluation, a: Allocator, syntax: anytype, text: []const u8) Error!?[]const u8 {
        const value = (try syntax.parseValue(.{ .allocator = a }, text)) orelse return null;
        var around = self.unitsAround();
        const style_ = self.container.style;
        const computed = try value.compute(a, .{
            .math = self.mathContextWith(&around),
            .color = .{ .scheme = style_.flags.used_color_scheme, .forced_colors = style_.flags.forced_colors_active },
            .writing_mode = style_.keyword(.writing_mode),
            .direction = style_.keyword(.direction),
        });
        var out: std.ArrayList(u8) = .empty;
        try computed.serialize(&out, a);
        return out.items;
    }

    /// The container's parent's computed value of `name` (inherit and unset:
    /// custom properties inherit), or the initial value at the root.
    fn parentValue(self: *const ContainerEvaluation, name: []const u8) ?*css.custom_properties.Text {
        const node = instance_bridge.getNodeBase(self.container.element) orelse return null;
        var slotted = false;
        const parent = switch (flatParent(node, &slotted)) {
            .element => |p| p,
            else => return if (self.registration(name)) |entry| entry.initial else null,
        };
        const element = instanceOf(parent) orelse return null;
        const state = element_style.existingOf(element) orelse return null;
        const cached = state.cached orelse return null;
        return cached.style.customValue(name);
    }

    /// `text` with its arbitrary substitution functions substituted for the
    /// query container: var() reads its computed custom properties, attr()
    /// its attributes. Null for the guaranteed-invalid value.
    fn substitute(self: *ContainerEvaluation, a: Allocator, text: []const u8) Error!?[]const u8 {
        const source = css.substitution.originalText(text);
        if (!css.substitution.mentionsFunction(source)) return source;
        const nodes = css.substitution.parse(a, source) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        const host: css.substitution.Host = .{
            .context = self,
            .custom_value = customValueOfContainer,
            .attribute = attributeOfContainer,
            .math = self.mathContext(),
        };
        const rendered = css.substitution.substituteAndRender(a, nodes, host, .{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        return rendered.text;
    }

    fn customValueOfContainer(context: *anyopaque, name: []const u8) css.substitution.Error!?css.substitution.Computed {
        const self: *ContainerEvaluation = @ptrCast(@alignCast(context));
        const value = self.container.style.customValue(name) orelse return null;
        return value.computed();
    }

    fn attributeOfContainer(context: *anyopaque, declaration_scope: u64, map: ?*const css.substitution.NamespaceMap, prefix: ?[]const u8, local_name: []const u8) ?css.substitution.Attribute {
        const self: *ContainerEvaluation = @ptrCast(@alignCast(context));
        _ = declaration_scope;
        // The container's own attribute: the query value is computed with
        // respect to the query container, which is no declaration's
        // shadow-scoped element.
        return scopedContentAttribute(self.container.element, scopeSerial(rootOf(self.container.element) orelse return null), map, prefix, local_name);
    }

    /// The container's font metrics for em and lh, the root's for rem and
    /// rlh, the viewport for the viewport units (Values 4 6.1).
    fn mathContext(self: *const ContainerEvaluation) css.math_values.Context {
        const style_ = self.container.style;
        const em = style_.get(.font_size).length.value;
        const mode = style_.keyword(.writing_mode);
        return .{
            .font_size = em,
            .root_font_size = self.res.root_font_size,
            .line_height = switch (style_.get(.line_height)) {
                .length => |length| length.value,
                .number => |number| number * em,
                else => null,
            },
            .root_line_height = self.res.root_line_height,
            .vertical = mode == .vertical_rl or mode == .vertical_lr,
            .upright = style_.keyword(.text_orientation) == .upright,
            .root_vertical = self.res.root_vertical,
            .root_upright = self.res.root_upright,
            .viewport_vertical = mode != .horizontal_tb,
            .viewport_width = self.res.active.media.width,
            .viewport_height = self.res.active.media.height,
            .font = .{ .context = self, .get = figureOfContainer, .line = lineOfContainer },
        };
    }

    fn figureOfContainer(raw: *const anyopaque, whose: css.math_values.FontInput.Whose, metric: css.math_values.FontInput.Metric) ?f64 {
        const self: *const ContainerEvaluation = @ptrCast(@alignCast(raw));
        if (whose == .root) return rootFontFigure(self.res, metric);
        return fontFigure(self.res, css.font_request.fromComputed(self.container.style) orelse return null, metric);
    }

    fn lineOfContainer(raw: *const anyopaque, whose: css.math_values.FontInput.Whose) ?f64 {
        const self: *const ContainerEvaluation = @ptrCast(@alignCast(raw));
        if (whose == .root) return rootLine(self.res);
        const container = self.container.style;
        return fontLine(self.res, css.font_request.fromComputed(container) orelse return null, container.get(.font_size).length.value);
    }
};

/// `data`'s class tokens - its class value's distinct tokens, from the
/// values table's token list (attribute_values.Table.classNames, made on the
/// value's first class read; a one-token value is its own token) - in
/// `buffer`, for the rule buckets (sheet.ElementKeys.classes); in ASCII
/// lower case for a document in quirks mode. Null when there is no token list
/// to read (no values table, no memory to make one) or more tokens than
/// `buffer` holds: the buckets split the value then, or, in quirks mode, every
/// class rule is a candidate.
fn classTokensOf(data: element_data.View, buffer: [][]const u8, quirks: bool) ?[]const []const u8 {
    const given = data.classId();
    if (given == .empty) return buffer[0..0];
    const table = attribute_values.classTable(data.scope) orelse return null;
    const id = if (quirks) table.foldedOf(given) catch return null else given;
    if (id.isOneToken()) {
        buffer[0] = table.get(id).bytes();
        return buffer[0..1];
    }
    const names = table.classNames(id) catch return null;
    const tokens = names.tokens();
    if (tokens.len > buffer.len) return null;
    for (tokens, 0..) |token, i| buffer[i] = table.get(token).bytes();
    return buffer[0..tokens.len];
}

/// `data`'s ID for the rule buckets (sheet.ElementKeys.id): in ASCII lower
/// case for a document in quirks mode, and null where there is no memory for it.
fn idKeyOf(data: element_data.View, quirks: bool) ?[]const u8 {
    const id = data.idValueId();
    if (!quirks or id == .empty or id.isLowercase()) return data.idValue();
    const table = attribute_values.classTable(data.scope) orelse return null;
    return table.bytesOf(table.foldedOf(id) catch return null);
}

/// Whether a rule can make `element`'s pseudo-element `name` - ::before,
/// ::after or ::marker - a box: its cached style's Cached.generated (Blink's
/// ComputedStyle::HasPseudoElementStyle, which Element::
/// CanGeneratePseudoElement reads). True for any other name, and when the
/// element has no cached style yet. One no rule makes has no box, no
/// generated content and no animation: a rendering step's resource passes
/// and the step-16 update pass it over, and its style is resolved when
/// script reads it (getComputedStyle(element, '::before')). GitHub #119
/// ([rulings nyt1-1, load119-15], F3a): those passes resolved and cached
/// both of every element's, and each update resolved them again - three
/// styles per element on nytimes.com and espn.com.
pub fn pseudoMayGenerate(element: *runtime.Instance, name: []const u8) bool {
    if (!isGeneratedPseudo(name)) return true;
    const state = element_style.existingOf(element) orelse return true;
    const cached = state.cached orelse return true;
    return cached.generated.has(name);
}

fn isGeneratedPseudo(name: []const u8) bool {
    return std.mem.eql(u8, name, "before") or std.mem.eql(u8, name, "after") or std.mem.eql(u8, name, "marker");
}

/// The root of `element`'s tree (a document or a shadow root).
fn rootOf(element: *runtime.Instance) ?*NodeBase {
    var root = instance_bridge.getNodeBase(element) orelse return null;
    while (root.parent_node) |parent| root = parent;
    return root;
}

/// Cascade 5 section 5: every declaration block that applies to the
/// element, with where it enters the cascade.
fn collectMatched(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, reads: *selector_matching.StateReads) Error!void {
    if (!forcedStartingStyle(element)) {
        const own = pseudo == null and !res.starting and res.inspect_collector == null;
        if (own) if (res.engine.rare) |rare| if (rare.kept_match) |kept| if (kept.node == node) {
            if (try takeKept(kept, res, element, node, state, reads)) return;
        };
        try collectMatchedKeyed(res, element, node, state, pseudo, reads);
        // (A walk leaves the one that a script's own reads keep.)
        if (own and res.same_rules and (res.sharing == null or res.alone_at != null)) keepMatch(res, node, reads);
        return;
    }
    const starting = res.starting;
    res.starting = true;
    defer res.starting = starting;
    return collectMatchedKeyed(res, element, node, state, pseudo, reads);
}

/// What the rules declare for the element matched last whose style attribute
/// alone had changed (`Resolution.same_rules`), for its next resolution: a drag,
/// or a script's animation, writes `el.style.left` and reads the element's style
/// or position again and again, and each read matched it against every rule its
/// keys select.
///
/// The cascade starts from the declarations that matched, so the list stands
/// for the match whatever the style attribute declares, and the element adds
/// what that says now. Crane keeps no matches with its styles: one list serves
/// the one element that was matched last.
///
/// The conditions are those under which the element's cached style would still
/// be valid had its style attribute not changed, so this list is no staler than
/// a cached style is. Debug builds match the element in full as well, and fail
/// on any difference (`checkReplayed`).
const KeptMatch = struct {
    /// Whose rules they are; null for none. By address alone: an element that
    /// takes a freed one's address is resolved with none cached first, which
    /// lets these go.
    node: ?*const NodeBase = null,
    /// The build of the active sheets their declarations are in, each with its
    /// place among all others there (`StyleEngine.buildEpoch`).
    build: u64 = 0,
    /// In the order a match finds them, all but its style attribute's own, the
    /// last, whose place in the cascade is `own`.
    matched: std.ArrayList(Matched) = .empty,
    own: css.cascade.Source = .{ .origin = .author },
    generated: element_style.Generated = .{},
    reads: selector_matching.StateReads = .{},
    /// One of its rules' conditions asked how large a container is.
    sized: bool = false,
    measured: bool = false,
};

/// Whether the match of `node` is the one that is kept, under the active sheets
/// of `build` (`takeKept`).
fn keepsMatchOf(rare: *const StyleEngine.Rare, node: *const NodeBase, build: u64) bool {
    const kept = rare.kept_match orelse return false;
    return kept.node == node and kept.build == build;
}

/// `collectMatched` of the element `kept` is of: false when they are not its
/// rules any more, and go.
noinline fn takeKept(kept: *KeptMatch, res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, reads: *selector_matching.StateReads) Error!bool {
    if (!res.same_rules or kept.build != res.engine.buildEpoch()) {
        kept.node = null;
        return false;
    }
    res.query_subject = .{ .node = node, .pseudo = false };
    res.smil_entry = null;
    res.smil_computed = false;
    try res.matched.appendSlice(res.allocator, kept.matched.items);
    if (try inlineBlock(element, state, res.active.quirks)) |block| {
        try res.matched.append(res.allocator, .{ .block = block, .source = kept.own });
        res.own_blocks = true;
    }
    res.generated = kept.generated;
    res.sized = kept.sized;
    res.measured = kept.measured;
    reads.* = kept.reads;
    if (builtin.mode == .debug) {
        res.engine.rare.?.kept_matches += 1;
        try checkReplayed(res, element, node, state, null, reads);
    }
    return true;
}

/// Keep what a full match of `node` just found, unless its rules are not all
/// that stands before its style attribute (a presentational hint, SVG's animated
/// block), or a state it read is read again at each resolution. No room for it
/// keeps nothing.
noinline fn keepMatch(res: *Resolution, node: *const NodeBase, reads: *const selector_matching.StateReads) void {
    if (reads.@"volatile" or res.smil_entry != null or res.smil_computed or res.unsized) return;
    const own = res.matched.getLastOrNull() orelse return;
    if (!own.source.per_element or !own.source.element_attached) return;
    const rules = res.matched.items[0 .. res.matched.items.len - 1];
    for (rules) |*declared| if (declared.source.per_element) return;
    const rare = res.engine.ensureRare() catch return;
    const kept = rare.kept_match orelse made: {
        const made = res.engine.allocator.create(KeptMatch) catch return;
        made.* = .{};
        rare.kept_match = made;
        break :made made;
    };
    kept.node = null;
    dropping.all(&kept.matched);
    kept.matched.appendSlice(res.engine.allocator, rules) catch return;
    kept.own = own.source;
    kept.generated = res.generated;
    kept.sized = res.sized;
    kept.measured = res.measured;
    kept.reads = reads.*;
    // What a test counts of a match is counted where it is made.
    if (builtin.mode == .debug) {
        kept.reads.easy_chains = 0;
        kept.reads.new_marks = 0;
    }
    kept.build = res.engine.buildEpoch();
    kept.node = node;
}

/// `collectMatched`, with the storage its keys are collected in.
fn collectMatchedKeyed(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, reads: *selector_matching.StateReads) Error!void {
    // The keys' buffers, and nothing else: ReleaseSafe writes 0xAA over an
    // `undefined` buffer where it is declared - 3 KB on every resolution,
    // 2.3 M instructions of a documentation page's restyle (lane sel667,
    // GitHub #667, [ruling sel667-1] B1c). Runtime safety is off for this
    // declaration only - the user's approval, 2026-11-06 18:04 UTC ("ok to
    // turn off ReleaseSafe's safety around the buffer"): collectMatchedWith,
    // which uses the buffers, keeps every check (@setRuntimeSafety is
    // lexically scoped, so a callee keeps its own, inlined or not).
    @setRuntimeSafety(false);
    // The answers an earlier element of the same path recorded
    // (match_sharing): the element's own match only, never a
    // pseudo-element's or a starting style's.
    const sharing: ?Sharing = if (pseudo == null and !res.starting) res.sharing else null;
    if (sharing) |s| if (s.mode == .replay) return replayMatched(res, s, element, node, state, reads);
    var scratch: KeyScratch = undefined;
    if (sharing) |s| return recordMatched(&scratch, s, res, element, node, state, reads);
    if (pseudo) |name| {
        if (pseudoSharingOf(res, node, name)) |s| return switch (s.mode) {
            .record => recordPseudo(&scratch, s, res, element, node, state, name, reads),
            .replay => replayPseudo(s, res, element, node, state, name, reads),
        };
        if (builtin.mode == .debug) if (res.engine.rare) |rare| if (isGeneratedPseudo(name)) {
            rare.pseudo_matches += 1;
        };
    }
    return collectMatchedWith(false, &scratch, res, element, node, state, pseudo, reads);
}

/// The place of the element's ::before, ::after or ::marker among the document's paths (match_sharing.Memo.pseudoPath), where its
/// element's is known and is of the rules that hold now (GitHub #2252). Null for any other, which is matched in full.
fn pseudoSharingOf(res: *Resolution, node: *NodeBase, name: []const u8) ?Sharing {
    if (res.element_path == match_sharing.unknown or res.element_path == match_sharing.untracked or res.starting or res.inspect_collector != null or res.container_probe != null) return null;
    const part = std.meta.stringToEnum(match_sharing.PseudoPart, name) orelse return null;
    const rare = res.engine.rare orelse return null;
    // The sheet of a view transition is another one with each: no path is of its rules.
    if (rare.view_transition_sheet != null) return null;
    const mentions = if (rare.mentions) |*made| made else return null;
    if (rare.paths.rules == null or rare.paths.rules != mentions.epoch or mentions.epoch != res.engine.mentionsEpoch()) return null;
    const path = rare.paths.pseudoPath(res.engine.allocator, res.element_path, part) catch return null;
    const mode = rare.paths.modeOf(path) orelse return null;
    var root = node;
    while (root.parent_node) |parent| root = parent;
    return .{ .memo = &rare.paths, .allocator = res.engine.allocator, .mentions = mentions, .path = path, .root = root, .mode = mode };
}

/// `recordMatched` of a pseudo-element.
noinline fn recordPseudo(scratch: *KeyScratch, sharing: Sharing, res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, name: []const u8, reads: *selector_matching.StateReads) Error!void {
    if (builtin.mode == .debug) sharing_counts: {
        (res.engine.rare orelse break :sharing_counts).pseudo_matches += 1;
    }
    sharing.memo.beginRecording(sharing.path);
    const of_element = res.sharing;
    res.sharing = sharing;
    defer res.sharing = of_element;
    var whole = false;
    defer sharing.memo.endRecording(sharing.allocator, sharing.path, whole);
    try collectMatchedWith(true, scratch, res, element, node, state, name, reads);
    if (res.beyond_path) sharing.memo.noteBeyond(sharing.path);
    whole = true;
    // (What each rule read was asked of it by itself: `recordRule`.)
    if (sharing.memo.isAskedAgain(sharing.path)) reads.beyond_path = true;
}

/// `replayMatched` of a pseudo-element, which has no hints and no style attribute.
noinline fn replayPseudo(sharing: Sharing, res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, name: []const u8, reads: *selector_matching.StateReads) Error!void {
    const answers = sharing.memo.recorded(sharing.path);
    res.query_subject = .{ .node = node, .pseudo = true };
    res.smil_entry = null;
    res.smil_computed = false;
    const data = element_data.ofNode(node) orelse return;
    const root = sharing.root;
    const own_scope = scopeSerial(root);
    const depth: u16 = if (root.node_type == NodeBase.DOCUMENT_NODE) 0 else if (res.active.scopeOf(root)) |scope| scope.depth else shadowDepth(root);
    var replay: Replay = .{ .res = res, .answers = &answers, .root = root, .node = node, .pseudo = name, .reads = reads };
    const begin = res.matched.items.len;
    try replay.takeUpTo(answers.matched.len);
    if (depth != 0) for (res.matched.items[begin..]) |*declared| {
        declared.source.tree_scope = .{ .serial = own_scope };
        if (declared.source.origin == .author) declared.source.tree_depth = depth;
    };
    const others = hasOtherTrees(node, root, data);
    if (others) _ = try matchFromOtherTrees(res, element, node, root, data, name, reads);
    if (builtin.mode == .debug) {
        if (res.engine.rare) |rare| rare.shared_pseudo_matches += 1;
        try checkReplayed(res, element, node, state, name, reads);
    }
    res.beyond_path = answers.beyond or others;
    if (answers.retests.len != 0) reads.beyond_path = true;
}

/// Whether DevTools keeps `element` in its starting style (CSS.
/// forceStartingStyle; GitHub #769): the rules inside @starting-style join
/// its cascade and its pseudo-elements', as Blink's ElementRuleCollector asks
/// probe::ForceStartingStyle for the pseudo-element and for its originating
/// element. One load and a branch while no DOM agent is enabled anywhere.
inline fn forcedStartingStyle(element: *runtime.Instance) bool {
    return inspector_probes.active() and inspector_probes.forceStartingStyle(element);
}

/// collectMatched of an element whose answers its path keeps
/// (match_sharing.Memo).
noinline fn recordMatched(scratch: *KeyScratch, sharing: Sharing, res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, reads: *selector_matching.StateReads) Error!void {
    sharing.memo.beginRecording(sharing.path);
    var whole = false;
    defer sharing.memo.endRecording(sharing.allocator, sharing.path, whole);
    try collectMatchedWith(true, scratch, res, element, node, state, null, reads);
    whole = true;
}

/// collectMatched of an element whose path's answers are recorded: the
/// declarations of the rules that matched on the path alone, and the others
/// matched again, in the order a full match finds them, with its own hints
/// between the user agent's rules and the author's; then what other trees' rules
/// say of it, and its own style attribute. The answers may be those of an element
/// of another tree with the same sheets: they come from this one's here.
noinline fn replayMatched(res: *Resolution, sharing: Sharing, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, reads: *selector_matching.StateReads) Error!void {
    const answers = sharing.memo.recorded(sharing.path);
    res.query_subject = .{ .node = node, .pseudo = false };
    res.smil_entry = null;
    res.smil_computed = false;
    const data = element_data.ofNode(node) orelse return;
    const root = sharing.root;
    const own_scope = scopeSerial(root);
    const depth: u16 = if (root.node_type == NodeBase.DOCUMENT_NODE) 0 else if (res.active.scopeOf(root)) |scope| scope.depth else shadowDepth(root);
    var replay: Replay = .{ .res = res, .answers = &answers, .root = root, .node = node, .reads = reads };
    const begin = res.matched.items.len;
    if (answers.hints.any()) {
        try replay.takeUpTo(answers.hints_at);
        try appendHints(res, element, node, state, data, answers.hints, &.of(data, answers.hints), own_scope);
    }
    try replay.takeUpTo(answers.matched.len);
    if (depth != 0) for (res.matched.items[begin..]) |*declared| {
        declared.source.tree_scope = .{ .serial = own_scope };
        if (declared.source.origin == .author) declared.source.tree_depth = depth;
    };
    var generated: element_style.Generated = if (hasOtherTrees(node, root, data)) try matchFromOtherTrees(res, element, node, root, data, null, reads) else .{};
    for (answers.generated) |step| {
        const name = step.rule.pseudo.?;
        if (generated.has(name)) continue;
        if (step.retest) {
            replay.noteRetest();
            const matcher = replay.matcherOf() orelse return;
            const holds = mayMake(matcher, node, step.rule, name);
            if (res.notes) replay.said.note(holds);
            if (!holds) continue;
        }
        generated = generated.with(.of(name));
    }
    res.generated = generated;
    if (res.notes) res.answers = replay.said;
    try appendStyleAttribute(res, element, data, state, res.active.quirks, depth, own_scope);
    if (answers.hints.svg) try appendAnimated(res, element, depth, own_scope);
    if (builtin.mode == .debug) {
        if (res.engine.rare) |rare| rare.shared_matches += 1;
        try checkReplayed(res, element, node, state, null, reads);
    }
}

/// How the rules answered that are asked again for each element of a path, in their order.
const Answers = struct {
    /// The first one's is the lowest bit.
    bits: u64 = 0,
    count: u8 = 0,
    /// One of them asked something that its answer does not say, or there are too many.
    unfit: bool = false,

    fn note(self: *Answers, holds: bool) callconv(hot) void {
        if (self.count == 64) {
            self.unfit = true;
            return;
        }
        self.bits |= @as(u64, @intFromBool(holds)) << @intCast(self.count);
        self.count += 1;
    }
};

/// An element's part of the answers that its path keeps, taken in their order.
const Replay = struct {
    res: *Resolution,
    answers: *const match_sharing.Memo.Recorded,
    /// The root of its tree.
    root: *NodeBase,
    node: *NodeBase,
    /// Of the element's pseudo-element with this name.
    pseudo: ?[]const u8 = null,
    reads: *selector_matching.StateReads,
    /// Made for the first rule to match again.
    matcher: ?selector_matching.StyleMatcher = null,
    /// How many of the answers' declarations and of their rules to match again
    /// were gone over.
    from: usize = 0,
    asked: usize = 0,
    said: Answers = .{},

    /// Debug: a rule is asked again.
    inline fn noteRetest(self: *const Replay) void {
        if (builtin.mode == .debug) if (self.res.engine.rare) |rare| {
            rare.path_retests += 1;
        };
    }

    fn matcherOf(self: *Replay) ?*selector_matching.StyleMatcher {
        if (self.matcher == null) self.matcher = selector_matching.StyleMatcher.in(self.root, self.reads, self.res.has_cache) orelse return null;
        return &self.matcher.?;
    }

    /// The declarations before the `end`th, of the rules that match this element.
    fn takeUpTo(self: *Replay, end: usize) Error!void {
        const res = self.res;
        const matched = self.answers.matched;
        const retests = self.answers.retests;
        while (self.asked < retests.len and retests[self.asked].at < end) {
            const again = &retests[self.asked];
            self.asked += 1;
            self.noteRetest();
            try res.matched.appendSlice(res.allocator, matched[self.from..again.at]);
            self.from = again.at + 1;
            const rule = again.rule;
            // In a full match's order: the size of a container that a rule for the pointer asks for is no matter of an element that the pointer is not over.
            const matcher = self.matcherOf() orelse {
                self.said.unfit = true;
                continue;
            };
            if (rule.condition != null) self.said.unfit = true;
            const holds = matcher.isIn(self.node, rule.own_states) and
                (if (rule.condition) |condition| again.contents.candidateHolds(condition, &res.active.media, res.containerQueries()) else true) and
                matchesUnscoped(matcher, self.node, rule, self.pseudo, again.covered);
            if (res.notes) self.said.note(holds);
            if (holds) try res.matched.append(res.allocator, matched[again.at]);
        }
        try res.matched.appendSlice(res.allocator, matched[self.from..end]);
        self.from = end;
    }
};

/// Debug builds: what the element took and what its full match found, on
/// stderr before checkReplayed's panic.
fn describeReplayed(res: *const Resolution, node: *NodeBase, taken: []const Matched) void {
    var at: ?*NodeBase = node;
    while (at) |n| : (at = n.parent_node) if (element_data.ofNode(n)) |data| {
        std.debug.print("  {s}", .{data.localName()});
        var it = data.attributeIterator();
        while (it.next()) |entry| std.debug.print(" {s}=\"{s}\"", .{ entry.local_name, entry.value });
        std.debug.print("\n", .{});
    };
    for ([_][]const Matched{ taken, res.matched.items }, [_][]const u8{ "taken", "full" }) |list, name| for (list) |m| {
        std.debug.print("  {s}: {t} order {d} specificity {d},{d},{d} proximity {d}:", .{ name, m.source.origin, m.source.order, m.source.specificity.a, m.source.specificity.b, m.source.specificity.c, m.source.scope_proximity });
        for (m.block.entries.items) |*entry| std.debug.print(" {s}", .{entry.name()});
        std.debug.print("\n", .{});
    };
}

/// Debug builds: the full match of an element that took recorded answers
/// finds the same declarations in the same order and the same generated
/// pseudo-elements, reads no state that they do not depend on - and leaves no
/// structure or :has() mark the taken answers did not.
///
/// They may depend on more. A walk has its filter of the names above an element
/// from the rule on at which it pays, for one element of a path and not for
/// one before it, so the one that recorded them may have been asked for its
/// focus by a rule for what is below a class that nothing above it has. The
/// full match has each of the names themselves, whatever the filter says.
fn checkReplayed(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, reads: *const selector_matching.StateReads) Error!void {
    const aside: @import("../work_counts.zig").Aside = .begin();
    defer aside.end();
    const taken = res.matched;
    const generated = res.generated;
    const animated = .{ res.smil_entry, res.smil_computed };
    res.matched = .empty;
    defer {
        res.matched.deinit(res.allocator);
        res.matched = taken;
    }
    // The page's :has() cache keeps the counts and answers the taken ones
    // left (tests/html/has2_query_cache_test.zig).
    const has_cache = res.has_cache;
    res.has_cache = null;
    defer res.has_cache = has_cache;
    var names_above: ?ancestor_filter.NamesAbove = try .of(res.allocator, node);
    defer if (names_above) |*names| names.deinit(res.allocator);
    if (names_above) |*names| res.names_above = names;
    defer res.names_above = null;
    var full: selector_matching.StateReads = .{};
    var scratch: KeyScratch = undefined;
    try collectMatchedWith(false, &scratch, res, element, node, state, pseudo, &full);
    const same = res.matched.items.len == taken.items.len and for (res.matched.items, taken.items) |a, b| {
        if (!std.meta.eql(a, b)) break false;
    } else true;
    if (!same) {
        describeReplayed(res, node, taken.items);
        @panic("a shared match took other declarations than the full match");
    }
    if (res.generated != generated) @panic("a shared match found other generated pseudo-elements than the full match");
    if (!std.meta.eql(animated, .{ res.smil_entry, res.smil_computed })) @panic("a shared match took another animation's declarations than the full match");
    if (full.any_focus and !reads.any_focus or full.any_hover and !reads.any_hover or full.any_active and !reads.any_active or
        full.any_target and !reads.any_target or full.@"volatile" and !reads.@"volatile") @panic("a shared match does not depend on a state that the full match read");
    if (full.new_marks != 0) @panic("a shared match left out an invalidation mark the full match leaves");
}

/// collectMatched's key buffers: the local name and the attribute names
/// lowercased, and the class tokens.
const KeyScratch = struct {
    lower: [64]u8,
    names: [32][]const u8,
    name_buffers: [32][48]u8,
    class_tokens: [64][]const u8,
    /// The keys' hashes, beside `names` and `class_tokens` (lane sel667
    /// B2a: hashed once for every sheet's buckets).
    name_hashes: [32]u64,
    class_hashes: [64]u64,
    /// One sheet's candidate lists at a time (matchContents; [ruling
    /// sel667-9] R3-1: declared here, it takes no fill per sheet).
    candidate_lists: sheet_mod.CandidateLists,
};

fn collectMatchedWith(comptime recording: bool, scratch: *KeyScratch, res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, pseudo: ?[]const u8, reads: *selector_matching.StateReads) Error!void {
    // CSS Conditional 5 5.4: an @container rule's style rules match this
    // element where its query is true for this element's query container.
    res.query_subject = .{ .node = node, .pseudo = pseudo != null };
    // The element under resolution: its data by field (lane sel667, GitHub
    // #672: element_data.ofNode; its node came through the checked
    // getNodeBase or the walk).
    const data = element_data.ofNode(node) orelse return;
    const is_html = data.name.isHtml();

    // The keys the rule buckets file rules under.
    const lower_buffer = &scratch.lower;
    const local = data.localName();
    const local_lower = if (local.len <= lower_buffer.len) std.ascii.lowerString(lower_buffer[0..local.len], local) else local;
    // Its attribute names, lowercased, for the attribute buckets: a name
    // already lowercase as it is, another copied lowercased. An element
    // with more names than the storage, or an uppercase name longer than
    // its buffer, makes every attribute rule a candidate
    // (ElementKeys.all_attribute_names) - never one rule fewer (GitHub
    // #425: the 33rd name and every name over 48 bytes were skipped, and
    // a rule keyed on them never matched).
    const names_storage = &scratch.names;
    const name_buffers = &scratch.name_buffers;
    var name_count: usize = 0;
    var all_attribute_names = true;
    const hint_kinds: match_sharing.HintKinds = if (pseudo == null) hintKindsOf(data, if (res.engine.rare) |rare| rare.has_quirk_table else false) else .{};
    var hint_attributes: HintAttributes = .{};
    var it = data.attributeIterator();
    while (it.nextName()) |entry| {
        if (hint_kinds.any()) hint_attributes.take(hint_kinds, entry, &it);
        if (entry.namespace_uri != null or !all_attribute_names) continue;
        if (name_count == names_storage.len) {
            all_attribute_names = false;
            continue;
        }
        const n = entry.local_name;
        const lower = for (n) |c| {
            if (std.ascii.isUpper(c)) break false;
        } else true;
        if (lower) {
            names_storage[name_count] = n;
        } else if (n.len <= name_buffers[name_count].len) {
            names_storage[name_count] = std.ascii.lowerString(name_buffers[name_count][0..n.len], n);
        } else {
            all_attribute_names = false;
            continue;
        }
        name_count += 1;
    }
    const is_root = pseudo == null and node.parent_node != null and node.parent_node.?.node_type == NodeBase.DOCUMENT_NODE;
    // The element's class tokens, split once for every sheet and every
    // generated-content request of this resolution: its class value's token
    // list (Blink's ElementRuleCollector reads element.ClassNames(); GitHub
    // #119). A value of more tokens than the buffer is split by each sheet.
    // In quirks mode both kinds of names are in lower case here, as the
    // buckets of such a document's sheets have them (sheet.Contents.folds).
    const quirks = res.active.quirks;
    const class_tokens = classTokensOf(data, &scratch.class_tokens, quirks);
    // Each key hashed once for every sheet's buckets (lane sel667, GitHub
    // #667, [ruling sel667-1] B2a): the bucket maps of the user agent's
    // sheets and the author's were each probed with a hash of the key's
    // bytes, 10.2 M instructions of a documentation page's restyle.
    const id_key = idKeyOf(data, quirks);
    const id = id_key orelse "";
    const class_hashes: ?[]const u64 = if (class_tokens) |tokens| hashes: {
        for (tokens, 0..) |token, i| scratch.class_hashes[i] = sheet_mod.keyHash(token);
        break :hashes scratch.class_hashes[0..tokens.len];
    } else null;
    for (names_storage[0..name_count], 0..) |name, i| scratch.name_hashes[i] = sheet_mod.keyHash(name);
    // What bucket coverage may take for this element (sheet.Cover, B2c).
    const local_lowercase = for (local) |c| {
        if (std.ascii.isUpper(c)) break false;
    } else true;
    const keys: sheet_mod.ElementKeys = .{
        .id = id,
        .class_name = data.classValue(),
        .classes = class_tokens,
        .names_unread = quirks and (id_key == null or class_tokens == null),
        .local_name_lower = local_lower,
        .attribute_names = names_storage[0..name_count],
        .all_attribute_names = all_attribute_names,
        .id_hash = if (id.len != 0) sheet_mod.keyHash(id) else null,
        .local_hash = sheet_mod.keyHash(local_lower),
        .class_hashes = class_hashes,
        .attribute_hashes = scratch.name_hashes[0..name_count],
        // The heading bucket's rules (B2b): an HTML h1-h6, the elements
        // :heading can match (html.pseudo_classes `heading`).
        .is_heading = pseudo == null and is_html and local.len == 2 and local[0] == 'h' and local[1] >= '1' and local[1] <= '6',
        .foreign = if (pseudo == null) .in(data.name.namespace) else .none,
        .cover_allows = if (pseudo == null) sheet_mod.Cover.allows(local_lowercase, is_html) else 0,
        .is_focused = pseudo == null and res.isFocused(element, node),
        .is_root = is_root,
        // The link bucket's rules, by what matches :link and :any-link.
        .is_link = pseudo == null and element_data.isHyperlink(data),
        // The :autofill bucket's rules (lane smalls3 item 1c): read through
        // the predicate selector matching answers :autofill with, which
        // matches HTML elements only.
        // HTML 4.16.3: :autofill matches input elements, so no other
        // element asks the predicate (a hook call each; lane sel667).
        // Nothing fills a form today: once something does, an input's path
        // must say so (match_sharing) - Debug's full match of an element
        // that took recorded answers panics on the first that differs.
        .is_autofilled = pseudo == null and is_html and std.mem.eql(u8, local, "input") and html_pseudo_classes.matches(element, .autofill),
        // Debug builds count the candidate collection's passes over the
        // class value with the values table's own (sheet.ElementKeys).
        .class_scans = if (comptime builtin.mode == .debug) (if (attribute_values.classTable(data.scope)) |table| &table.class_scans else null) else null,
    };

    var root = node;
    while (root.parent_node) |p| root = p;
    var matcher = selector_matching.StyleMatcher.in(root, reads, res.has_cache) orelse return;
    if (recording) matcher.matcher.mentions = res.sharing.?.mentions;
    if (res.pseudo_path != match_sharing.unknown) {
        matcher.matcher.mentions = &res.engine.rare.?.mentions.?;
        res.beyond_path = hasOtherTrees(node, root, data);
    }
    const own_scope = scopeSerial(root);

    // The UA origin, and HTML's presentational hints.
    if (ua_sheet.get()) |ua| {
        try matchContents(recording, res, &matcher, element, node, &keys, ua.rules, pseudo, is_html, quirks, .{ .origin = .user_agent, .tree_scope = .{ .serial = own_scope } }, null, null, &scratch.candidate_lists);
        // Fullscreen 5.2's rules, only while the document has a fullscreen
        // element (StyleEngine.observeFullscreen). Their order is between
        // html.css's last rule and html-quirks.css's first (1 << 20), where
        // html.css's last block had them: every tie resolves as before.
        if (res.engine.rare) |rare| if (rare.fullscreen_rules) {
            try matchContents(recording, res, &matcher, element, node, &keys, ua.fullscreen, pseudo, is_html, quirks, .{ .origin = .user_agent, .order = 1 << 19, .tree_scope = .{ .serial = own_scope } }, null, null, &scratch.candidate_lists);
        };
        // The rule for a ::marker, among no other's candidates (marker.css): that of a ::before too.
        if (pseudo) |p| if (std.mem.endsWith(u8, p, "marker")) {
            try matchContents(recording, res, &matcher, element, node, &keys, ua.marker, "marker", is_html, quirks, .{ .origin = .user_agent, .order = 1 << 18, .tree_scope = .{ .serial = own_scope } }, null, null, &scratch.candidate_lists);
        };
        // View Transitions 1 §7.1.1: the dynamic view transition style sheet,
        // "in the user-agent origin, ordered after the global view
        // transition user agent style sheet" (html.css): its rules style the
        // ::view-transition-* pseudo-elements only.
        if (pseudo != null) if (res.engine.rare) |rare| if (rare.view_transition_sheet) |dynamic| {
            try matchContents(recording, res, &matcher, element, node, &keys, dynamic, pseudo, is_html, quirks, .{ .origin = .user_agent, .order = (1 << 19) + (1 << 18), .tree_scope = .{ .serial = own_scope } }, null, null, &scratch.candidate_lists);
        };
        if (quirks) try matchContents(recording, res, &matcher, element, node, &keys, ua.quirks, pseudo, is_html, quirks, .{ .origin = .user_agent, .order = 1 << 20, .tree_scope = .{ .serial = own_scope } }, null, null, &scratch.candidate_lists);
        try matchContents(recording, res, &matcher, element, node, &keys, ua.hints, pseudo, is_html, quirks, .{ .origin = .presentational_hint, .tree_scope = .{ .serial = own_scope } }, null, .zero, &scratch.candidate_lists);
    }
    if (hint_kinds.any()) {
        // Another element of its path has the same rules around its own.
        if (recording) res.sharing.?.memo.noteHints(res.sharing.?.path, hint_kinds);
        try appendHints(res, element, node, state, data, hint_kinds, &hint_attributes, own_scope);
    }

    // The author origin (CSS Scoping 3): the sheets of the element's own
    // tree - the document's, or its shadow tree's - in that tree's context.
    var own_depth: u16 = 0;
    if (root.node_type == NodeBase.DOCUMENT_NODE) {
        for (res.active.sheets.items) |*s| {
            try matchContents(recording, res, &matcher, element, node, &keys, s.contents, pseudo, is_html, quirks, .{ .origin = .author, .order = s.order_base }, s, null, &scratch.candidate_lists);
        }
    } else if (res.active.scopeOf(root)) |scope| {
        own_depth = scope.depth;
        for (scope.sheets.items) |*s| {
            try matchContents(recording, res, &matcher, element, node, &keys, s.contents, pseudo, is_html, quirks, .{ .origin = .author, .order = s.order_base, .tree_depth = scope.depth, .tree_scope = .{ .serial = scopeSerial(scope.ref.node) } }, s, null, &scratch.candidate_lists);
        }
    } else if (isShadowRoot(root)) {
        own_depth = shadowDepth(root);
        // SVG 2 5.5.3: an element instance of a use-element shadow tree,
        // which has no sheets of its own (an instanced style makes none),
        // matches the sheets of the tree its use element's reference
        // resolved in, or of the other document it was cloned from
        // (dom.svg_use_shadow.ruleSourceOf, which cites the browsers) -
        // matched in its own shadow tree (`matcher`: the use element is the
        // featureless host, so a selector whose ancestors were not cloned
        // does not match), in its own tree context as its style attribute is
        // (Blink MatchElementScopeRules: BeginAddingAuthorRulesForTreeScope(
        // element.GetTreeScope())), the values keeping the sheets' tree scope
        // for the names they reference (Blink ScopedRuleTreeScope(
        // element_scope_resolver->GetTreeScope())); another document's sheets
        // name the shadow tree's scope, where `findKeyframesEntry` finds
        // their @keyframes. Their conditions are evaluated with this
        // document's media ("CSS media queries within a shadow tree's scope
        // are evaluated using the same device features and dimensions as the
        // corresponding light document").
        if (svg_use_shadow.ruleSourceOf(root)) |source| switch (source) {
            .tree => |tree| if (tree.node_type == NodeBase.DOCUMENT_NODE) {
                for (res.active.sheets.items) |*s| {
                    try matchContents(recording, res, &matcher, element, node, &keys, s.contents, pseudo, is_html, quirks, .{ .origin = .author, .order = s.order_base, .tree_depth = own_depth }, s, null, &scratch.candidate_lists);
                }
            } else if (res.active.scopeOf(tree)) |scope| {
                for (scope.sheets.items) |*s| {
                    try matchContents(recording, res, &matcher, element, node, &keys, s.contents, pseudo, is_html, quirks, .{ .origin = .author, .order = s.order_base, .tree_depth = own_depth, .tree_scope = .{ .serial = scopeSerial(scope.ref.node) } }, s, null, &scratch.candidate_lists);
                }
            },
            .document => |other| for (try otherDocumentSheets(res, other)) |*s| {
                try matchContents(recording, res, &matcher, element, node, &keys, s.contents, pseudo, is_html, quirks, .{ .origin = .author, .order = s.order_base, .tree_depth = own_depth, .tree_scope = .{ .serial = own_scope } }, s, null, &scratch.candidate_lists);
            },
            .none => {},
        };
    }
    const of_others: element_style.Generated = if (hasOtherTrees(node, root, data)) try matchFromOtherTrees(res, element, node, root, data, pseudo, reads) else .{};

    if (pseudo == null) try appendStyleAttribute(res, element, data, state, quirks, own_depth, own_scope);
    res.smil_entry = null;
    res.smil_computed = false;
    if (hint_kinds.svg) try appendAnimated(res, element, own_depth, own_scope);
    // The pseudo-elements with a box of their own a rule can match: the
    // ones the step-16 update resolves without a read (Cached.generated).
    if (pseudo == null) res.generated = (try pseudoRulesFor(recording, res, &matcher, element, node, root, &keys, quirks)).with(of_others);
}

/// Whether the rules of a tree beside `node`'s own may say something of it:
/// those of its shadow tree, of a slot's that it is assigned to, or of one that
/// it is a part in.
inline fn hasOtherTrees(node: *const NodeBase, root: *NodeBase, data: element_data.View) bool {
    if (node.is_shadow_host) return true;
    if (node.parent_node) |parent| if (parent.is_shadow_host) return true;
    return isShadowRoot(root) and data.findAttribute(null, "part") != null;
}

/// What those rules declare for it, after the rules of its own tree and before its
/// style attribute. Nothing of it is its path's (match_sharing): each element
/// is matched, whether its own tree's rules were or were taken. The answer: which
/// of its ::before, ::after and ::marker they may make (`Contents.Facts.of_host` and
/// the two beside it).
noinline fn matchFromOtherTrees(res: *Resolution, element: *runtime.Instance, node: *NodeBase, root: *NodeBase, data: element_data.View, pseudo: ?[]const u8, reads: *selector_matching.StateReads) Error!element_style.Generated {
    var generated: element_style.Generated = .{};
    // A shadow host: its shadow tree's :host rules, the host featureless
    // there (3.1.1), in the shadow tree's - innermost - context.
    if (node.is_shadow_host) if (custom_elements.shadowRootOf(element)) |shadow| if (instance_bridge.getNodeBase(shadow)) |shadow_node| {
        if (res.active.scopeOf(shadow_node)) |scope| if (selector_matching.StyleMatcher.initForHost(element, shadow, reads, res.has_cache)) |host_matcher| {
            var m = host_matcher;
            for (scope.sheets.items) |*s| {
                generated = generated.with(s.facts.of_host);
                try matchHostRules(res, &m, element, s.contents, pseudo, .{ .origin = .author, .order = s.order_base, .tree_depth = innermost, .tree_scope = .{ .serial = scopeSerial(scope.ref.node) } }, s);
            }
        };
    };

    // ::slotted() (CSS Scoping 3.2.2): the rules of the tree of each slot
    // the element is assigned to, after flattening - a slot assigned to a
    // slot of an outer shadow tree passes its slottables on - each in that
    // slot's tree's (inner) context. A slot of a shadow tree is itself none of
    // them: DOM 4.2.2.3 "find flattened slottables", step 5.1, takes what it
    // passes on in its place (Chrome 160, Firefox 162 and Safari 27.3 too; one
    // of the document's own is a node like another in Chrome and in Safari).
    const passes_on = isShadowRoot(root) and slot_helpers.isSlot(node);
    var assigned = node;
    var hops: usize = 0;
    while (!passes_on) : (hops += 1) {
        if (hops == 64) break;
        // DOM 4.2.2.3 "find a slot": only a shadow host's child has one -
        // the slottable state, behind the element's registry, is read only
        // there (R3-5; flatParent does the same).
        const parent = assigned.parent_node orelse break;
        if (!parent.is_shadow_host) break;
        const slottable = slot_helpers.slottable(assigned) orelse break;
        const slot = slottable.state.assignedSlot() orelse break;
        const slot_instance = instanceOf(slot) orelse break;
        var slot_root = slot;
        while (slot_root.parent_node) |p| slot_root = p;
        if (res.active.scopeOf(slot_root)) |scope| if (selector_matching.StyleMatcher.init(slot_instance, reads, res.has_cache)) |slot_matcher| {
            var m = slot_matcher;
            for (scope.sheets.items) |*s| {
                generated = generated.with(s.facts.of_slotted);
                try matchAroundRules(res, &m, .slotted, element, slot_instance, &.{}, s.contents, pseudo, .{ .origin = .author, .order = s.order_base, .tree_depth = scope.depth, .tree_scope = .{ .serial = scopeSerial(scope.ref.node) } }, s);
            }
        };
        assigned = slot;
    }
    // CSS Shadow Parts §5.1: start with this element's part names, match
    // each host from inside and in its own scope, then forward ONLY its
    // exportparts names.
    if (isShadowRoot(root)) if (data.findAttribute(null, "part")) |part| part: {
        const parts = css.shadow_parts;
        var buffers = [_]parts.NameBuffer{ parts.nameBuffer(res.allocator), parts.nameBuffer(res.allocator) };
        const allocators = [_]Allocator{ buffers[0].get(), buffers[1].get() };
        var current: usize = 0;
        var names = try parts.fromAttribute(allocators[current], part.value);
        defer names.deinit(allocators[current]);
        var part_root = root;
        while (names.items.len != 0 and isShadowRoot(part_root)) {
            const host = interfaces.ShadowRoot.get_host(instanceOf(part_root) orelse break :part) catch break :part;
            const host_node = instance_bridge.getNodeBase(host) orelse break :part;
            // The rules of its own tree name it through their host, `:host::part(x)`: those of the tree that it is in, and none of a tree that it is handed on to by
            // exportparts, though CSS Shadow 1 5's "part element map" of that one has it too. Chrome 160, Firefox 162 and Safari 27.3 leave these out, and a component
            // that has a part and a component with one of that name was made with that (docs/deviations.md).
            if (part_root == root) if (res.active.scopeOf(root)) |scope| {
                var own_matcher: ?selector_matching.StyleMatcher = null;
                for (scope.sheets.items) |*s| {
                    if (s.contents.buckets.part.items.len == 0) continue;
                    if (own_matcher == null) own_matcher = selector_matching.StyleMatcher.initForHost(host, instanceOf(root) orelse break :part, reads, res.has_cache) orelse break :part;
                    generated = generated.with(s.facts.of_part);
                    try matchAroundRules(res, &own_matcher.?, .host_part, element, host, names.items, s.contents, pseudo, .{ .origin = .author, .order = s.order_base, .tree_depth = scope.depth, .tree_scope = .{ .serial = scopeSerial(root) } }, s);
                }
            };
            var host_root = host_node;
            while (host_root.parent_node) |p| host_root = p;
            var part_matcher = selector_matching.StyleMatcher.init(host, reads, res.has_cache) orelse break :part;
            if (host_root.node_type == NodeBase.DOCUMENT_NODE) {
                for (res.active.sheets.items) |*s| {
                    generated = generated.with(s.facts.of_part);
                    try matchAroundRules(res, &part_matcher, .part, element, host, names.items, s.contents, pseudo, .{ .origin = .author, .order = s.order_base }, s);
                }
            } else if (res.active.scopeOf(host_root)) |scope| {
                for (scope.sheets.items) |*s| {
                    generated = generated.with(s.facts.of_part);
                    try matchAroundRules(res, &part_matcher, .part, element, host, names.items, s.contents, pseudo, .{ .origin = .author, .order = s.order_base, .tree_depth = scope.depth, .tree_scope = .{ .serial = scopeSerial(host_root) } }, s);
                }
            }
            if (!isShadowRoot(host_root)) break;
            const host_data = element_data.of(host) orelse break;
            const exported = host_data.findAttribute(null, "exportparts") orelse break;
            const next = 1 - current;
            const forwarded = try parts.forward(allocators[next], names.items, exported.value);
            names.deinit(allocators[current]);
            buffers[current].first.fixed_buffer_allocator.reset();
            names = forwarded;
            current = next;
            part_root = host_root;
        }
    };
    return generated;
}

/// The kinds of presentational hints that are no rules which `data`'s
/// element may have, by its name: HTML's background attribute, the font
/// element's color, face and size (15.3.4), the attributes of HTML 15 that map
/// to a dimension, a pixel length or an aspect ratio (dimension_hints.zig;
/// GitHub #522), those of a list and its items that number them (15.3.7;
/// list_hints.zig), and an SVG element's presentation attributes (SVG 2 6.6).
fn hintKindsOf(data: element_data.View, has_quirk_table: bool) match_sharing.HintKinds {
    if (!data.name.isHtml()) return .{ .svg = data.name.namespace == .svg, .mathml = data.name.namespace == .mathml };
    const local = data.localName();
    return .{
        .background = resource_loading.hasBackgroundHint(local),
        .font = std.mem.eql(u8, local, "font"),
        .dimension = dimension_hints.eligible(local),
        .list = std.mem.eql(u8, local, "li") or std.mem.eql(u8, local, "ol"),
        .table_color = has_quirk_table and std.mem.eql(u8, local, "table"),
    };
}

/// The values of an HTML element's attributes that its hints read, as one pass
/// over them finds them (borrowed for the resolution).
const HintAttributes = struct {
    background: ?[]const u8 = null,
    font: font_hints.Attributes = .{},
    dimension: dimension_hints.Attributes = .{},
    list: list_hints.Attributes = .{},

    fn of(data: element_data.View, kinds: match_sharing.HintKinds) HintAttributes {
        var self: HintAttributes = .{};
        if (kinds.svg or kinds.mathml) return self;
        var it = data.attributeIterator();
        while (it.nextName()) |entry| self.take(kinds, entry, &it);
        return self;
    }

    /// `entry`, the attribute that `it` is at. A style attribute gives no hint,
    /// and its value is left as it is.
    inline fn take(self: *HintAttributes, kinds: match_sharing.HintKinds, entry: *const attribute_names.QualifiedName, it: anytype) void {
        if (kinds.svg or kinds.mathml or entry.namespace_uri != null or std.mem.eql(u8, entry.local_name, "style")) return;
        const value = it.value();
        if (kinds.font) self.font.take(entry.local_name, value);
        if (kinds.dimension) self.dimension.take(entry.local_name, value);
        if (kinds.list) self.list.take(entry.local_name, value);
        if (kinds.background and std.mem.eql(u8, entry.local_name, "background")) self.background = value;
    }
};

/// The hints of `kinds` that `element` has, which stand after the user agent's
/// rules, those for its presentational hints among them, and before every
/// author rule: at the author presentational hint origin, specificity 0 (CSS
/// Cascade 5 6.5; for SVG's too, SVG 2 6.6).
noinline fn appendHints(res: *Resolution, element: *runtime.Instance, node: *NodeBase, state: *ElementStyle, data: element_data.View, kinds: match_sharing.HintKinds, given: *const HintAttributes, own_scope: u64) Error!void {
    const local = data.localName();
    if (kinds.background) try appendHint(res, try resource_loading.backgroundHint(element, state, given.background), .{ .serial = own_scope });
    if (kinds.font) try appendHint(res, try font_hints.fontHint(state, given.font), .{});
    if (kinds.dimension) {
        var attributes = given.dimension;
        // 15.3.8: a td's or th's table's cellpadding and border (the table the
        // cell's row is in: tr, then a row group or the table itself).
        if (std.mem.eql(u8, local, "td") or std.mem.eql(u8, local, "th")) attributes.takeTableOf(node);
        // 15.4.3: an img's are its dimension attribute source's.
        if (std.mem.eql(u8, local, "img")) attributes.takeSourceOf(element, node);
        // 15.3.2: a body's margins may be its frame's to say.
        if (std.mem.eql(u8, local, "body")) attributes.takeFrameOf(res.document);
        try appendHint(res, try dimension_hints.dimensionHint(state, local, attributes), .{ .serial = own_scope });
    }
    if (kinds.table_color) try appendHint(res, if (res.engine.rare.?.table_color) |*block| block else null, .{});
    // (Few items of a list have any, and few had.)
    if (kinds.list and (given.list.any() or state.hint != null)) try appendHint(res, try list_hints.listHint(state, local, given.list), .{ .serial = own_scope });
    if (kinds.svg or kinds.mathml) try appendHint(res, try svg_hints.svgHint(if (kinds.svg) .svg else .mathml, element, state, data, local, res.engine.svgHintCache(), res.document), .{ .serial = own_scope });
}

fn appendHint(res: *Resolution, hint: ?*const css.declarations.DeclarationBlock, scope: @FieldType(css.cascade.Source, "tree_scope")) Error!void {
    const block = hint orelse return;
    try res.matched.append(res.allocator, .{ .block = block, .source = .{ .origin = .presentational_hint, .per_element = true, .tree_scope = scope } });
    res.own_blocks = true;
    if (res.inspect_collector) |ic| try ic.recordHint(block);
}

/// SVG Animations 2 2.6: an animation of a CSS property sets the property's
/// override style - element-attached, after the style attribute, normal (Blink
/// StyleResolver::MatchAllRules adds an SVG element's
/// AnimatedSMILStyleProperties after its inline style; Gecko's cascade level
/// SMILOverride follows StyleAttrNormal). Its computed values (an interpolated
/// color, number or length) come in resolveSmil, after the cascade without
/// them.
fn appendAnimated(res: *Resolution, element: *runtime.Instance, depth: u16, scope: u64) Error!void {
    res.smil_computed = smil_animations.hasComputedEffects(res.document, element);
    res.smil_source = .{ .origin = .author, .element_attached = true, .per_element = true, .tree_depth = depth, .tree_scope = .{ .serial = scope } };
    const block = smil_animations.animatedStyleBlock(res.document, element) orelse return;
    res.smil_entry = res.matched.items.len;
    try res.matched.append(res.allocator, .{ .block = block, .source = res.smil_source });
    res.own_blocks = true;
}

/// Element-attached declarations: those of `element`'s style attribute, after
/// every rule of its tree, whose depth and scope they have (CSS Style
/// Attributes; Cascade 5 6.1 "Element-Attached Styles").
fn appendStyleAttribute(res: *Resolution, element: *runtime.Instance, data: element_data.View, state: *ElementStyle, quirks: bool, depth: u16, scope: u64) Error!void {
    switch (data.name.namespace) {
        .html, .svg, .mathml => {},
        else => return,
    }
    const block = (try inlineBlock(element, state, quirks)) orelse return;
    try res.matched.append(res.allocator, .{ .block = block, .source = .{ .origin = .author, .element_attached = true, .per_element = true, .tree_depth = depth, .tree_scope = .{ .serial = scope } } });
    res.own_blocks = true;
}

/// ::before, ::after and ::marker of `element` that a rule of its sheets -
/// the user agent's and its own tree's - can match, found as Blink finds them
/// during the element's own matching (ElementRuleCollector::DidMatchRule ->
/// SetHasPseudoElementStyle; Element::CanGeneratePseudoElement then makes
/// only those): the rules its keys select (sheet.Buckets.generated), matched
/// with the pseudo-element (ignoring @container conditions, and the @media
/// ones of a sheet that is not filed by them, and
/// taking a scoped rule as matching - a superset, which only costs a
/// resolution). A shadow host's, a slotted element's and a part's are reached by
/// other trees' rules as well (:host::before, ::slotted(x)::before,
/// ::part(x)::before): `matchFromOtherTrees`. A use element's instance has another
/// tree's sheets, which may be another document's: all three taken as possible.
fn pseudoRulesFor(comptime recording: bool, res: *Resolution, matcher: *selector_matching.StyleMatcher, element: *runtime.Instance, node: *NodeBase, root: *NodeBase, keys: *const sheet_mod.ElementKeys, quirks: bool) Error!element_style.Generated {
    if (isShadowRoot(root) and svg_use_shadow.ruleSourceOf(root) != null) return .all;
    var found: element_style.Generated = .{};
    if (ua_sheet.get()) |ua| {
        try generatedIn(recording, res, matcher, element, node, keys, ua.rules, quirks, &found);
        if (res.engine.rare) |rare| if (rare.fullscreen_rules) try generatedIn(recording, res, matcher, element, node, keys, ua.fullscreen, quirks, &found);
        if (quirks) try generatedIn(recording, res, matcher, element, node, keys, ua.quirks, quirks, &found);
    }
    if (root.node_type == NodeBase.DOCUMENT_NODE) {
        for (res.active.sheets.items) |*s| try generatedIn(recording, res, matcher, element, node, keys, s.contents, quirks, &found);
    } else if (res.active.scopeOf(root)) |scope| {
        for (scope.sheets.items) |*s| try generatedIn(recording, res, matcher, element, node, keys, s.contents, quirks, &found);
    }
    return found;
}

fn generatedIn(comptime recording: bool, res: *Resolution, matcher: *selector_matching.StyleMatcher, element: *runtime.Instance, node: *NodeBase, keys: *const sheet_mod.ElementKeys, contents: *const Contents, quirks: bool, found: *element_style.Generated) Error!void {
    // (Another element of the path may not have all three: what one of them has
    // for a reason of its own.)
    if (!recording and found.* == element_style.Generated.all) return;
    // A sheet with no rule for any of them (most author
    // sheets): nothing to collect (lane sel667, GitHub #667).
    if (contents.buckets.generated.filed == 0) return;
    res.candidates.items.len = 0; // no ReleaseSafe fill (R3-1)
    try contents.buckets.generated.collect(keys, contents.findsByName(keys, quirks), &res.candidates, res.allocator);
    noteCandidates(res, res.candidates.items);
    var above: Above = .{};
    for (res.candidates.items) |index| {
        const rule = &contents.rules.items[index];
        const name = rule.pseudo orelse continue;
        // (Nor is it a rule for another element of the path, which has the same above it. One of a scope is taken as matching for each of them, whatever it names: the
        // names above are only looked at from some rule on, and what the first element of a path finds here is what the others take.)
        if (rule.scope == null and above.lacks(res, matcher, element, rule, name)) continue;
        if (rule.starting and !res.starting) continue;
        // (What the browser's own sheet says of ::details-content every details element has, and the layout and who inherits have it of the element: `holderName`.)
        if (element_style.Generated.of(name).details_content) if (ua_sheet.get()) |ua| if (contents == ua.rules) continue;
        if (found.has(name)) {
            // Not matched here: another element of the path may need it.
            if (recording and (element_style.Generated.of(name).needsNoContent() or sheet_mod.declaresContent(try rule.declarations(contents)))) try noteGeneratedStep(res, rule, rule.scope == null or @as(u8, @bitCast(rule.own_states)) != 0);
            continue;
        }
        // ::before and ::after only from a rule that declares `content`.
        if (!element_style.Generated.of(name).needsNoContent() and !sheet_mod.declaresContent(try rule.declarations(contents))) continue;
        if (recording) matcher.matcher.state_reads.?.beyond_path = false;
        const holds = mayMake(matcher, node, rule, name);
        if (recording) {
            const retest = matcher.matcher.state_reads.?.beyond_path;
            if (holds or retest) try noteGeneratedStep(res, rule, retest);
        }
        if (holds) found.* = found.with(.of(name));
    }
}

/// Whether `rule`, one for the pseudo-element `name`, may be one of `node`'s: asked alike of the element whose rules are written down for its path and of each that takes them.
/// A rule of a scope is taken for one, in the states that it says: outside of the scope its selector says something else.
fn mayMake(matcher: *selector_matching.StyleMatcher, node: *NodeBase, rule: *const RuleData, name: []const u8) callconv(hot) bool {
    return matcher.isIn(node, rule.own_states) and (rule.scope != null or matcher.matchesCandidate(node, rule.complex, name));
}

fn noteGeneratedStep(res: *Resolution, rule: *const RuleData, retest: bool) Error!void {
    const sharing = res.sharing.?;
    try sharing.memo.generated.append(sharing.allocator, .{ .rule = rule, .retest = retest });
}

/// Reuse the existing document-local shadow identity, never a new counter.
fn scopeSerial(root: *NodeBase) u64 {
    return tree_scope.serialOf(instanceOf(root) orelse return 0);
}

/// The active sheets of `other`, a document a use-element shadow tree was
/// cloned from (SVG 2 5.5.3: "the stylesheet objects generated when
/// processing that document apply to the shadow tree"); none for this
/// resolution's own document. They live as long as that document, which the
/// SVG resource cache keeps for this one's life (style/svg_resources.zig).
fn otherDocumentSheets(res: *Resolution, other: *runtime.Instance) Error![]const ActiveSheet {
    const engine = hooks.engineOf(other) orelse return &.{};
    if (engine == res.engine) return &.{};
    if (res.inspect_collector != null) try engine.sheetsStandAlone(other);
    const active = try engine.ensureActive(other);
    // They are filed for that document's media values, and asked here for this one's.
    if (!active.media.eql(res.active.media)) for (active.sheets.items) |*sheet| try sheet.contents.fileAll();
    return active.sheets.items;
}

const SpecificityOverride = enum { zero };

/// A shadow tree's rules that can match its host: those filed with no key
/// (a featureless host has no id, class or type to file them under).
fn matchHostRules(res: *Resolution, matcher: *selector_matching.StyleMatcher, host: *runtime.Instance, contents: *const Contents, pseudo: ?[]const u8, base: css.cascade.Source, active_sheet: *const ActiveSheet) Error!void {
    const candidates = if (pseudo) |name| contents.pseudoRules(name) else contents.buckets.universal.items;
    // The sheet applies to the host's shadow tree: its implicit scope is
    // found there (the host, featureless), not in the host's own tree.
    var subject: ScopeRoot = undefined;
    if (contents.scopes.items.len != 0) {
        subject = selector_matching.StyleMatcher.hostSubject(host) orelse return;
        const shadow = custom_elements.shadowRootOf(host) orelse return;
        try beginScopes(res, contents, active_sheet, instance_bridge.getNodeBase(shadow) orelse return);
    }
    noteCandidates(res, candidates);
    for (candidates) |index| {
        const rule = &contents.rules.items[index];
        // CSS Transitions 2 3.3: "Style rules in @starting-style do not
        // apply to after-change style."
        if (rule.starting and !res.starting) continue;
        if (res.container_probe) |probe| probe.pending = false;
        if (rule.condition) |condition| if (!contents.candidateHolds(condition, &res.active.media, res.containerQueries())) continue;
        var proximity = css.cascade.no_scope;
        if (rule.scope) |scope_index| {
            const Args = struct { host: *runtime.Instance, complex: ComplexRef, pseudo: ?[]const u8 };
            proximity = (try scopedProximity(res, matcher, subject, contents, scope_index, Args{ .host = host, .complex = rule.complex, .pseudo = pseudo }, struct {
                fn run(args: Args, m: *selector_matching.StyleMatcher) bool {
                    return m.matchesHost(args.host, args.complex, args.pseudo);
                }
            }.run)) orelse continue;
        } else if (!matcher.matchesHost(host, rule.complex, pseudo)) continue;
        var source = base;
        source.order = base.order + rule.position;
        source.specificity = rule.specificity;
        source.scope_proximity = proximity;
        if (rule.layer.index()) |l| source.layer = active_sheet.layer_order[l] else if (active_sheet.import_layer) |l| source.layer = l;
        if (rule.starting) res.starting_matched = true;
        try res.matched.append(res.allocator, .{ .block = try rule.declarations(contents), .source = source });
        if (res.inspect_collector) |ic| try ic.recordRule(contents, rule, source, active_sheet.record);
        if (res.container_probe) |probe| if (probe.pending) {
            probe.hit = true;
        };
    }
}

const AroundKind = enum { slotted, part, host_part };

/// A sheet's ::slotted() or ::part() rules that match `element` through
/// `outer` - the slot it is assigned to, the host whose part it is; `host_part`:
/// those of the host's own shadow tree, which see it from inside.
fn matchAroundRules(res: *Resolution, matcher: *selector_matching.StyleMatcher, kind: AroundKind, element: *runtime.Instance, outer: *runtime.Instance, exposed: []const []const u8, contents: *const Contents, pseudo: ?[]const u8, base: css.cascade.Source, active_sheet: *const ActiveSheet) Error!void {
    const candidates = switch (kind) {
        .slotted => contents.buckets.slotted.items,
        .part, .host_part => contents.buckets.part.items,
    };
    // A scoped ::slotted() or ::part() rule: the slot or host - the element
    // its selector's combinators start from, in the sheet's tree - is what
    // must be in scope, and its proximity is the rule's.
    var subject: ScopeRoot = undefined;
    if (contents.scopes.items.len != 0) {
        if (kind == .host_part) {
            // (As in `matchHostRules`.)
            subject = selector_matching.StyleMatcher.hostSubject(outer) orelse return;
            const shadow = custom_elements.shadowRootOf(outer) orelse return;
            try beginScopes(res, contents, active_sheet, instance_bridge.getNodeBase(shadow) orelse return);
        } else {
            subject = selector_matching.StyleMatcher.elementSubject(outer) orelse return;
            try beginScopes(res, contents, active_sheet, subject.node);
        }
    }
    const Args = struct { kind: AroundKind, element: *runtime.Instance, outer: *runtime.Instance, complex: ComplexRef, pseudo: ?[]const u8, exposed: []const []const u8 };
    const Scoped = struct {
        fn run(args: Args, m: *selector_matching.StyleMatcher) bool {
            return switch (args.kind) {
                .slotted => m.matchesSlotted(args.element, args.outer, args.complex, args.pseudo),
                .part => m.matchesPart(args.element, args.outer, args.complex, args.pseudo, args.exposed),
                .host_part => m.matchesHostPart(args.element, args.outer, args.complex, args.pseudo, args.exposed),
            };
        }
    };
    noteCandidates(res, candidates);
    for (candidates) |index| {
        const rule = &contents.rules.items[index];
        // CSS Transitions 2 3.3: "Style rules in @starting-style do not
        // apply to after-change style."
        if (rule.starting and !res.starting) continue;
        if (res.container_probe) |probe| probe.pending = false;
        if (rule.condition) |condition| if (!contents.candidateHolds(condition, &res.active.media, res.containerQueries())) continue;
        var proximity = css.cascade.no_scope;
        if (rule.scope) |scope_index| {
            const args: Args = .{ .kind = kind, .element = element, .outer = outer, .complex = rule.complex, .pseudo = pseudo, .exposed = exposed };
            proximity = (try scopedProximity(res, matcher, subject, contents, scope_index, args, Scoped.run)) orelse continue;
        } else {
            const matched = switch (kind) {
                .slotted => matcher.matchesSlotted(element, outer, rule.complex, pseudo),
                .part => matcher.matchesPart(element, outer, rule.complex, pseudo, exposed),
                .host_part => matcher.matchesHostPart(element, outer, rule.complex, pseudo, exposed),
            };
            if (!matched) continue;
        }
        var source = base;
        if (kind == .part) source.tree_count_allowed = false;
        source.order = base.order + rule.position;
        source.specificity = rule.specificity;
        source.scope_proximity = proximity;
        if (rule.layer.index()) |l| source.layer = active_sheet.layer_order[l] else if (active_sheet.import_layer) |l| source.layer = l;
        if (rule.starting) res.starting_matched = true;
        try res.matched.append(res.allocator, .{ .block = try rule.declarations(contents), .source = source });
        if (res.inspect_collector) |ic| try ic.recordRule(contents, rule, source, active_sheet.record);
        if (res.container_probe) |probe| if (probe.pending) {
            probe.hit = true;
        };
    }
}

/// Debug builds ([rulings load119-38, load119-39] (iv-c)): a rule filed
/// under a key its subject compound's :is() or :where() arguments share
/// (sheet.sharedArgumentKey), or under the type of each of them
/// (sheet.argumentTypes), matches no element without that key, or without any
/// of those - the elements whose candidates leave it out. A scoped rule's
/// match needs its scoping roots, and is not checked here.
fn checkArgumentKeyed(matcher: *selector_matching.StyleMatcher, element: *runtime.Instance, keys: *const sheet_mod.ElementKeys, contents: *const Contents, pseudo: ?[]const u8, quirks: bool) void {
    const generated = if (pseudo) |name| sheet_mod.isGenerated(name) else false;
    if (pseudo != null and !generated) return;
    const by_name = contents.findsByName(keys, quirks);
    const filed = contents.buckets.argument_keyed.items;
    var next: usize = 0;
    while (next < filed.len) {
        const entry = filed[next];
        var carried = false;
        while (next < filed.len and filed[next].index == entry.index) : (next += 1) carried = carried or keys.carries(filed[next].key, by_name);
        if (entry.generated != generated or carried) continue;
        const rule = &contents.rules.items[entry.index];
        if (rule.scope != null) continue;
        var check = matcher.*;
        check.matcher.state_reads = null;
        if (check.matches(element, rule.complex, pseudo)) @panic("a rule filed under its :is() arguments' shared key matched an element without that key");
    }
}

/// What is above the element whose candidates are looked at, as the resolution's ancestor filter has it: asked for at the first of them that
/// names something there (ancestor_filter.Hashes).
const Above = struct {
    asked: bool = false,
    filter: ?*const ancestor_filter.Filter = null,

    /// How many such candidates a read of one element by itself matches before it makes a filter, whose memory such reads keep: to fill it
    /// costs as much as some ten of them that walk up. (An update's own walk counts for itself, ancestor_filter.Walk.pays.) One whose match
    /// would leave a mark waits for none, there as here: rejected, it leaves none, and a later insertion asks no sibling again.
    const least = 8;

    /// Whether `rule` names an ID, a class or a type of an ancestor that no
    /// ancestor carries, and so cannot match ([ruling load119-34]; Blink's
    /// SelectorFilter::FastRejectSelector). Debug builds match it all the
    /// same: a rejection of a matching rule is a wrong style, and panics
    /// there.
    inline fn lacks(self: *Above, res: *Resolution, matcher: *const selector_matching.StyleMatcher, element: *runtime.Instance, rule: *const RuleData, pseudo: ?[]const u8) bool {
        if (rule.ancestor_hashes.len == 0) return false;
        if (!self.asked) self.ask(res, rule.ancestor_hashes.leaves_marks);
        const rejected = if (self.filter) |filter| rule.ancestor_hashes.rejectedBy(filter) else false;
        if (builtin.mode == .debug) {
            if (rejected) {
                if (res.engine.rare) |rare| rare.ancestor_filter_rejections += 1;
                // (One of a scope is asked with its scopes: checkScopedRejection.)
                var check = matcher.*;
                check.matcher.state_reads = null;
                if (rule.scope == null and check.matches(element, rule.complex, pseudo)) @panic("the ancestor filter rejected a rule that matches");
            }
            if (res.names_above) |names| return names.lack(&rule.ancestor_hashes);
        }
        return rejected;
    }

    noinline fn ask(self: *Above, res: *Resolution, leaves_marks: bool) void {
        if (res.ancestor_walk) |walk| {
            if (!walk.pays(leaves_marks)) return;
        } else if (res.alone_at) |version| {
            if (res.unfiltered < least and !leaves_marks) {
                res.unfiltered += 1;
                return;
            }
            res.ancestor_walk = res.engine.readWalk(version, true);
        }
        self.asked = true;
        if (res.ancestor_walk) |walk| self.filter = walk.filterFor(res.ancestor_node.?);
    }
};

/// Debug: `candidates`, rules that a sheet's buckets gave for an element, are looked at.
inline fn noteCandidates(res: *Resolution, candidates: []const u32) void {
    if (builtin.mode == .debug) if (res.engine.rare) |rare| {
        rare.candidate_rules += candidates.len;
    };
}

fn matchContents(comptime recording: bool, res: *Resolution, matcher: *selector_matching.StyleMatcher, element: *runtime.Instance, node: *NodeBase, keys: *const sheet_mod.ElementKeys, contents: *const Contents, pseudo: ?[]const u8, is_html: bool, quirks: bool, base: css.cascade.Source, active_sheet: ?*const ActiveSheet, specificity: ?SpecificityOverride, in_place: *sheet_mod.CandidateLists) Error!void {
    if (contents.html_only and !is_html) return;
    // The candidates: an element's (no pseudo-element) read in place from
    // the bucket lists (lane sel667, GitHub #667, [ruling sel667-3] B3c);
    // otherwise copied into res.candidates. The lists'
    // array is collectMatched's (KeyScratch: no ReleaseSafe fill per sheet,
    // [ruling sel667-9] R3-1).
    in_place.len = 0;
    if (pseudo != null or !contents.candidateLists(keys, quirks, in_place)) {
        res.candidates.items.len = 0; // no ReleaseSafe fill (R3-1)
        try contents.collectCandidates(keys, pseudo, quirks, &res.candidates, res.allocator);
        in_place.len = 0;
        _ = in_place.add(res.candidates.items);
    }
    if (builtin.mode == .debug) checkArgumentKeyed(matcher, element, keys, contents, pseudo, quirks);
    for (in_place.lists()) |candidates| noteCandidates(res, candidates);
    // Cascade 6 3.5: only a sheet with @scope rules pays for scoping - a
    // length test here, and one null test per candidate below.
    var subject: ScopeRoot = undefined;
    if (contents.scopes.items.len != 0) {
        subject = selector_matching.StyleMatcher.elementSubject(element) orelse return;
        try beginScopes(res, contents, active_sheet, subject.node);
    }
    const Args = struct { element: *runtime.Instance, complex: ComplexRef, pseudo: ?[]const u8 };
    const Run = struct {
        fn run(args: Args, m: *selector_matching.StyleMatcher) bool {
            return m.matches(args.element, args.complex, args.pseudo);
        }
    };
    var above: Above = .{};
    const cover_allows = coverAllowed(keys, contents, quirks);
    for (in_place.lists()) |candidates| for (candidates) |index| {
        const rule = &contents.rules.items[index];
        if (above.lacks(res, matcher, element, rule, pseudo)) {
            if (builtin.mode == .debug) if (rule.scope != null) try checkScopedRejection(res, matcher, subject, contents, rule, element, pseudo);
            continue;
        }
        // CSS Transitions 2 3.3: "Style rules in @starting-style do not
        // apply to after-change style."
        if (rule.starting and !res.starting) continue;
        if (pseudo != null and (rule.scope != null or rule.condition != null or @as(u8, @bitCast(rule.own_states)) != 0)) res.beyond_path = true;
        if (recording) {
            if (rule.scope == null) {
                try recordRule(res, matcher, node, pseudo, cover_allows, contents, rule, base, active_sheet, specificity);
                continue;
            }
            // A scoped rule's answer is its scoping roots'.
            res.sharing.?.memo.refuse = true;
        }
        if (!matcher.isIn(node, rule.own_states)) continue;
        if (res.container_probe) |probe| probe.pending = false;
        // A rule with no @media or @container around it - most - holds with
        // no call (lane sel667, GitHub #667, [ruling sel667-1] B1b).
        if (rule.condition) |condition| if (!contents.candidateHolds(condition, &res.active.media, res.containerQueries())) continue;
        var proximity = css.cascade.no_scope;
        if (rule.scope) |scope_index| {
            if (!mayBeInScope(res, matcher, subject, contents, rule, pseudo)) continue;
            proximity = (try scopedProximity(res, matcher, subject, contents, scope_index, Args{ .element = element, .complex = rule.complex, .pseudo = pseudo }, Run.run)) orelse continue;
        } else if (sheet_mod.Cover.covers(rule.cover, cover_allows)) {
            // Bucket coverage (lane sel667, GitHub #667, [ruling sel667-1]
            // B2c; sheet.Cover): the bucket proved the subject compound, so
            // only its combinators are matched - none for `.a`, `#b`, `span`
            // or `*` alone. Debug builds count it and match the rule in full
            // too: a covered answer that differs is a wrong style, and panics.
            const covered = rule.complex.combinators.len == 0 or matcher.matchesAfterSubject(node, rule.complex);
            if (builtin.mode == .debug) {
                if (res.engine.rare) |rare| rare.covered_rules += 1;
                var check = matcher.*;
                check.matcher.state_reads = null;
                if (check.matches(element, rule.complex, pseudo) != covered) @panic("bucket coverage answered another match than the matcher");
            }
            if (!covered) continue;
        } else if (!matcher.matchesCandidate(node, rule.complex, pseudo)) continue;
        const source = ruleSource(rule, base, active_sheet, specificity, proximity);
        if (rule.starting) res.starting_matched = true;
        try res.matched.append(res.allocator, .{ .block = try rule.declarations(contents), .source = source });
        if (res.inspect_collector) |ic| try ic.recordRule(contents, rule, source, if (active_sheet) |s| s.record else null);
        if (res.container_probe) |probe| if (probe.pending) {
            probe.hit = true;
        };
    };
}

/// What bucket coverage may take of `contents` for the element of `keys`: a
/// class or an ID where the element was found by its names.
inline fn coverAllowed(keys: *const sheet_mod.ElementKeys, contents: *const Contents, quirks: bool) u8 {
    return if (contents.findsByName(keys, quirks)) keys.cover_allows else keys.cover_allows & ~sheet_mod.Cover.class_or_id;
}

/// Where a rule's declarations enter the cascade.
inline fn ruleSource(rule: *const RuleData, base: css.cascade.Source, active_sheet: ?*const ActiveSheet, specificity: ?SpecificityOverride, proximity: u16) css.cascade.Source {
    var source = base;
    source.order = base.order + rule.position;
    source.specificity = if (specificity != null) .{} else rule.specificity;
    source.scope_proximity = proximity;
    if (active_sheet) |s| {
        if (rule.layer.index()) |l| source.layer = s.layer_order[l] else if (s.import_layer) |l| source.layer = l;
    }
    return source;
}

/// Whether a candidate rule in no @scope matches the element `node`: in full,
/// or its combinators alone when bucket coverage proved its subject compound.
fn matchesUnscoped(matcher: *selector_matching.StyleMatcher, node: *NodeBase, rule: *const RuleData, pseudo: ?[]const u8, covered: bool) bool {
    if (covered) return rule.complex.combinators.len == 0 or matcher.matchesAfterSubject(node, rule.complex);
    return matcher.matchesCandidate(node, rule.complex, pseudo);
}

/// matchContents' work for one candidate of an element whose answers its
/// path keeps (match_sharing): matched as any element's, then noted with
/// whether the match read more than the path.
fn recordRule(res: *Resolution, matcher: *selector_matching.StyleMatcher, node: *NodeBase, pseudo: ?[]const u8, cover_allows: u8, contents: *const Contents, rule: *const RuleData, base: css.cascade.Source, active_sheet: ?*const ActiveSheet, specificity: ?SpecificityOverride) Error!void {
    const sharing = res.sharing.?;
    sharing.memo.matched_rules +|= 1;
    const reads = matcher.matcher.state_reads.?;
    reads.beyond_path = false;
    res.container_read = false;
    const covered = sheet_mod.Cover.covers(rule.cover, cover_allows);
    const holds = matcher.isIn(node, rule.own_states) and
        (if (rule.condition) |condition| contents.candidateHolds(condition, &res.active.media, res.containerQueries()) else true) and
        matchesUnscoped(matcher, node, rule, pseudo, covered);
    const retest = reads.beyond_path or res.container_read;
    if (!holds and !retest) return;
    const declared: Matched = .{ .block = try rule.declarations(contents), .source = ruleSource(rule, base, active_sheet, specificity, css.cascade.no_scope) };
    try sharing.memo.note(sharing.allocator, sharing.path, declared, if (retest) .{ .at = 0, .covered = covered, .contents = contents, .rule = rule } else null);
    if (holds) try res.matched.append(res.allocator, declared);
}

/// The element's style attribute's declarations (parsed on first use
/// after a change), or null when it declares nothing: it has no style
/// attribute, or an empty one, or CSP blocked it.
fn inlineBlock(element: *runtime.Instance, state: *ElementStyle, quirks: bool) Error!?*const css.declarations.DeclarationBlock {
    if (state.inline_state == .blocked) return null;
    if (state.inline_state == .unparsed) {
        const data = element_data.of(element) orelse return null;
        if (data.indexOfLocal("style")) |index| {
            const value = data.valueAt(index).?;
            if (!try reparsePlain(element, state, value)) try reparseInline(element, state, value, quirks);
        } else {
            state.inline_state = .parsed;
            if (state.inline_block) |*b| b.clear();
        }
    }
    // The block of an attribute that went keeps its memory with no
    // declaration in it.
    return if (hasInlineDeclarations(state)) &state.inline_block.? else null;
}

/// `reparseInline` of a value whose declarations are read at one look each
/// (css.declarations `setPlainCssText`), of which the element's document has
/// nothing to say. False, and nothing is done, for any other.
pub fn reparsePlain(element: *runtime.Instance, state: *ElementStyle, value: []const u8) Error!bool {
    if (state.inline_block == null) state.inline_block = .init(state.allocator);
    const block = &state.inline_block.?;
    if (!try block.setPlainCssText(value)) return false;
    state.inline_state = .parsed;
    if (block.kind.animated) noteParsedAnimations(element, block);
    return true;
}

/// Parse `value` into the element's inline declaration block.
pub fn reparseInline(element: *runtime.Instance, state: *ElementStyle, value: []const u8, quirks: bool) Error!void {
    var context = try resource_loading.inlineParseContext(element, state.allocator, quirks, value);
    defer context.deinit();
    const options = context.options();
    if (state.inline_block) |*b| {
        // Those of the value that went leave their memory to these.
        b.clear();
        try b.setCssText(options, value);
    } else {
        state.inline_block = try css.declarations.DeclarationBlock.parse(options, value);
    }
    state.inline_state = .parsed;
    if (state.inline_block) |*block| noteParsedAnimations(element, block);
}

/// The net for a style attribute set while its element had no document
/// engine to tell: a parsed inline block that declares a transition or
/// an animation opens the gate, and one that has a size remembered says so.
fn noteParsedAnimations(element: *runtime.Instance, block: *const css.declarations.DeclarationBlock) void {
    noteElementSaid(element, sheet_says.ofBlock(block, .{ .animates = true, .remembers = true, .snaps = true }));
}

/// `StyleEngine.noteSaid` for the style attribute of `element`.
fn noteElementSaid(element: *runtime.Instance, said: Says) void {
    if (said.isNone()) return;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    const engine = hooks.engineOf(document) orelse return;
    engine.noteSaid(document, said);
}

// ============================================================================
// CSS Transitions and CSS Animations: the gate, the step-16 style update and
// the flush
// ============================================================================
//
// CSS Transitions 1 section 3 does not say when computed values update; it
// asks that a style change event "update the computed value for all
// properties and elements to reflect all of these changes at the same time
// (or at least it must be undetectable that it was done at a different
// time)". Crane resolves style when something asks (computedStyle), and each
// resolution whose inputs moved is the element's style change event. A
// document-wide update - every element of the document resolved - runs at
// HTML step 16 and at the getAnimations() flush, but ONLY for a document that
// declares transitions: a transition can start only from an after-change
// style whose transition-duration or transition-delay is not the initial 0s,
// and those properties are neither inherited nor animatable, so only a
// declaration of them in a sheet or a style attribute can give one. The same
// holds for CSS animations (lane anim1 C2, tmp/plans/anim1b3-design.md
// section 7): an animation exists only where animation-name names a
// @keyframes rule, and animation-name is neither inherited nor animatable.
// So the gate is one sticky bit for both. A document with neither would gain
// nothing observable from the update, and the update costs about 2 us per
// element per rendering opportunity (tmp/plans/anim1b2-design.md section 5,
// measured on the release console).
//
// Stated deviations this gate brings, against a browser that updates the
// style of every document at every rendering opportunity (the integrator's
// condition 2, design 1.5):
// 1. In a document that declared no transition before, the elements' cached
//    styles can be older than a browser's previous frame: a transition
//    declared in the SAME task as its change, on an element never read since
//    an unread change, starts from that older value or, for an element never
//    resolved, not at all.
// 2. A pseudo-element never read has no before-change style: the update
//    resolves the pseudo-element styles already cached, ::before, ::after
//    and ::marker when an author sheet styles one of them (lane anim1 C2:
//    their CSS animations start at the update), and a drop-down select's
//    ::picker(select) (lane sel1). The others (::backdrop, ::placeholder,
//    ::first-line, ...) still start their transitions only when read.
// 3. An inherited property under an animating ancestor: the child's base
//    style inherits the ancestor's animated value (Blink re-resolves the
//    base chain through animating ancestors), so a child's own transition on
//    it can start when the child is resolved for an unrelated change while
//    the ancestor animates. A starting style inherits from its parent's base
//    style (CSS Transitions 2 3.3), which itself inherits a grandparent's
//    animated value the same way.
// (@starting-style, once the fourth, is CSS Transitions 2 3.3's starting
// style since lane sel1: `startingStyle`.)

/// A document's CSS transitions and CSS animations gate (StyleEngine.Rare).
pub const AnimationGate = struct {
    /// Sticky: a sheet or a style attribute of the document declared a
    /// transition (transition-duration, transition-delay or `transition`) or
    /// an animation (animation-name or `animation`).
    declares: bool = false,
    /// The style inputs the last step-16 update resolved under, and whether
    /// it met a volatile style (resolved again on every read).
    updated: ?Inputs = null,
    updated_volatile: bool = false,
    /// GitHub #427: the document's non-clean updates, by caller, and its
    /// full ones by what moved (update_counts.zig).
    counts: update_counts.Counts = .{},
    /// What moved the generation since the last full update
    /// (StyleEngine.moveGeneration).
    generation_causes: update_counts.GenerationCauses = .empty,
    /// Its Browser traces its style updates (update_counts.UpdateTrace),
    /// as read when the gate opened.
    trace: bool = false,

    const Inputs = struct {
        key: Key,
        sheets_version: u64,

        fn eql(a: Inputs, b: Inputs) bool {
            return a.key.eql(b.key) and a.sheets_version == b.sheets_version;
        }
    };
};

/// DOM moving steps (Element's installHooks registers them): a style sheet
/// owner moved by DOM "move" - a style, link or SVG style element, an
/// xml-stylesheet processing instruction - keeps its sheet and stays a
/// candidate (no removing or insertion steps run), but its place among the
/// document's sheets is its tree order (CSSOM 6.2, "document or shadow root
/// CSS style sheets"), so the active sheets are rebuilt in the new order
/// when style is next read. Blink re-registers it for the same reason:
/// HTMLLinkElement::RemovedFrom calls RemoveStyleSheetCandidateNode during an
/// atomic move, and InsertedInto adds it again
/// (dom/nodes/moveBefore/stylesheet-cascade-order.html).
///
/// And a shadow tree may be in another tree than it was, which its place among
/// the contexts that declare for an element is (`Scope.depth`).
pub fn movingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    _ = old_parent;
    if (isShadowRoot(node)) return shadowTreeMoved(node);
    if (node.node_type != NodeBase.ELEMENT_NODE and node.node_type != NodeBase.PROCESSING_INSTRUCTION_NODE) return false;
    const owner = instanceOf(node) orelse return false;
    if (hooks.sheetOf(owner) == null) return false;
    const document = (interfaces.Node.get_ownerDocument(owner) catch null) orelse return false;
    const engine = hooks.engineOf(document) orelse return false;
    engine.ownerMoved(document);
    return true;
}

fn shadowTreeMoved(root: *NodeBase) bool {
    const document = (interfaces.Node.get_ownerDocument(instanceOf(root) orelse return false) catch null) orelse return false;
    const engine = hooks.engineOf(document) orelse return false;
    const active = if (engine.active) |*a| a else return false;
    if (!active.scopes.contains(root)) return false;
    engine.treeSheetsChanged(document, root);
    return true;
}

/// CSSOM View's layout-dependent reads of `element` - getBoundingClientRect,
/// getClientRects and the offset*, client* and scroll* getters - update style
/// before they answer, as the browsers' do: Blink's
/// Element::GetBoundingClientRect, Element::OffsetWidth and
/// HTMLElement::offsetWidthForBinding (core/dom/element.cc,
/// core/html/html_element.cc) each start with
/// Document::UpdateStyleAndLayoutForNode; Gecko's flush FlushType::Layout.
/// Crane has no layout, so this is the style half: HTML update the rendering
/// 16.2.1's "recalculate styles" for the element's node document, the same
/// gated pass the rendering opportunity runs (a no-op when no style input
/// moved since the last one), in that document's realm. Each resolution
/// whose inputs moved is the element's style change event, so the
/// before-change style of a later change is the one this read saw (CSS
/// Transitions 1 section 3; dom/nodes/moveBefore/continue-css-transition-*,
/// css/css-transitions/properties-value-*). A document that declares no
/// transition or animation skips it: there a resolution is unobservable
/// until something reads a style, and that read resolves it. An element that is
/// in no document has no box, and its read brings nothing up to date (Blink's
/// Document::UpdateStyleAndLayoutForNode asks InActiveDocument first; Gecko
/// flushes the composed document, of which it has none).
pub fn updateStyleForRead(element: *runtime.Instance) void {
    const document = connectedDocument(@import("../node_base.zig").ofState(element.state)) orelse return;
    if (!readWaits(document)) return;
    @import("engine").runStepsOf(document.ctx, recalculateForRead, document) catch {};
}

/// Whether there is something to bring up to date before a box in `document` is read.
fn readWaits(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    return engine.declaresAnimations() and stylesWait(document) or resource_loading.fontsWait(engine, document);
}

/// Whether `updateStyleForRead` has something to do for `node`: what a direct
/// member that reads a box asks first (html.layout_reads.measured). An update
/// starts transitions and animations, which are objects of the document's
/// realm: a read that needs one is the generic callback's.
pub fn waitsForStyle(node: *const NodeBase) bool {
    return readWaits(connectedDocument(node) orelse return false);
}

/// The document that `node` is in; null when it is in none.
fn connectedDocument(node: *const NodeBase) ?*runtime.Instance {
    return if (node.is_connected) node.documentInstance() else null;
}

fn recalculateForRead(context: ?*anyopaque) void {
    const document: *runtime.Instance = @ptrCast(@alignCast(context orelse return));
    recalculate(document, .forced_read);
    if (resource_loading.fontsWait(hooks.engineOf(document) orelse return, document)) resource_loading.fontsForRead(document);
}

/// Whether `document` declares CSS transitions or CSS animations: its
/// rendering opportunities update its style (step 16) and its mutations ask
/// for one.
pub fn declaresAnimations(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    return engine.declaresAnimations();
}

/// Whether `document` has something that an update of the rendering alone tells of another size of its viewport: a
/// MediaQueryList (step 10), or a transition, an animation, an image or a font that a rule for that size may bring (16.2.1).
/// (Its Window's resize listeners are asked for apart: dom.update_the_rendering.)
pub fn viewportIsRead(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const rare = engine.rare orelse return false;
    if (!rare.media_query_lists.isEmpty()) return true;
    if (!rare.animations.declares and !(if (rare.resources) |resources| resources.interested() else false)) return false;
    return viewportRules(if (engine.active) |*active| active else return true);
}

/// Whether another size of the viewport may choose other rules of `active`'s sheets, or other sheets.
fn viewportRules(active: *Active) bool {
    if (active.viewport_rules.answer()) |known| return known;
    const found = reads: {
        const own: TreeSheets = .{ .sheets = active.sheets.items, .watched = active.watched.list.items };
        if (own.facts().viewport) break :reads true;
        for (active.scopes.values()) |*scope| if (TreeSheets.of(scope).facts().viewport) break :reads true;
        break :reads false;
    };
    active.viewport_rules = .of(found);
    return found;
}

/// What the elements of `document` remember of how large they were (remembered_sizes.zig); null where nothing in it asks for it.
pub fn rememberedSizes(document: *runtime.Instance) ?*remembered_sizes.RememberedSizes {
    const engine = hooks.engineOf(document) orelse return null;
    return if (engine.rare) |rare| rare.remembered else null;
}

/// `rememberedSizes` for a style of `document` that its layout reads, in which an element remembers its size. Null where the document has no engine, or there is no
/// memory for it.
pub fn rememberSizes(document: *runtime.Instance) ?*remembered_sizes.RememberedSizes {
    const engine = hooks.engineOf(document) orelse return null;
    engine.noteRememberedSizes(document);
    return rememberedSizes(document);
}

/// What in `document` snaps when it is scrolled (scroll_snaps.zig); null where nothing in it says so.
pub fn scrollSnaps(document: *runtime.Instance) ?*scroll_snaps.ScrollSnaps {
    const engine = hooks.engineOf(document) orelse return null;
    return if (engine.rare) |rare| rare.snaps else null;
}

/// `scrollSnaps` for a style of `document` that its layout reads, by which an element snaps. Null where the document has no engine, or there is no memory for it.
pub fn keepScrollSnaps(document: *runtime.Instance) ?*scroll_snaps.ScrollSnaps {
    const engine = hooks.engineOf(document) orelse return null;
    engine.noteScrollSnaps(document);
    return scrollSnaps(document);
}

/// What the elements of `document` name timelines (timeline_names.zig); null where none does.
pub fn timelineNames(document: *runtime.Instance) ?*timeline_names.TimelineNames {
    const engine = hooks.engineOf(document) orelse return null;
    return if (engine.rare) |rare| rare.timeline_names else null;
}

/// The styles of all of `document` are made what they are now, for who asks what a timeline's name is: any element may have it. In the document's realm.
pub fn updateForNames(document: *runtime.Instance) void {
    @import("engine").runInRealm(document.ctx, recalculateForAnimations, document) catch {};
}

/// What of `open` a rule of one of the sheets of `active` says.
fn activeSays(active: *const Active, open: Says) Says {
    var found: Says = .{};
    var left = open;
    for (active.sheets.items) |sheet| {
        if (left.isNone()) return found;
        found = found.with(sheet.record.says(left));
        left = open.without(found);
    }
    for (active.scopes.values()) |*scope| for (scope.sheets.items) |sheet| {
        if (left.isNone()) return found;
        found = found.with(sheet.record.says(left));
        left = open.without(found);
    };
    return found;
}

/// Whether `target` may have a scroll-margin or a scroll-padding: it is an element, and
/// a rule of its document's sets one, its own style attribute does, or something is
/// animated.
/// Where none does they are the initial values (the user agent's sheets set none, a
/// test in ua_sheet.zig holds), and nobody needs its style to know:
/// what brings an element into view asks for both, and focus() has just given it
/// another state, so that its style would be made anew for the question (GitHub
/// #1020).
pub fn maySetScrollSides(target: *runtime.Instance) bool {
    const node = instance_bridge.getNodeBase(target) orelse return true;
    // A text is brought into view too (CDP's DOM.scrollIntoViewIfNeeded).
    if (node.node_type != NodeBase.ELEMENT_NODE) return false;
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return true;
    const engine = hooks.engineOf(document) orelse return true;
    const active = engine.ensureActive(document) catch return true;
    if (activeSays(active, .{ .scroll_sides = true }).scroll_sides) return true;
    const registry = @import("../animations/registry.zig").of(document.ctx) orelse return true;
    if (registry.animations.items.len != 0) return true;
    const state = element_style.existingOfNode(node) orelse return element_style.hasStyleAttribute(target);
    if (state.inline_state != .parsed) return element_style.hasStyleAttribute(target);
    return if (state.inline_block) |*block| sheet_says.ofBlock(block, .{ .scroll_sides = true }).scroll_sides else false;
}

/// The document a change to `record` is reported to (animationsSheetChanged
/// moves that document's sheets version): its outermost sheet's owner
/// node's document, else that sheet's constructor document; null for a
/// sheet with neither - one its owner let go, or an @import whose rule left
/// its sheet.
fn sheetDocument(record: *SheetRecord) ?*runtime.Instance {
    const root = record.outermost();
    if (root.owner_node) |owner| return interfaces.Node.get_ownerDocument(owner) catch null;
    return root.constructorDocument();
}

/// A sheet joined a document or changed (StyleEngine.addOwner,
/// SheetRecord.changed): one that declares a transition or an animation
/// opens its document's gate, and in a document already declaring them the
/// change asks for the rendering opportunity whose style update starts them
/// (a sheet change moves no DOM tree version, so the watch does not see it;
/// a @keyframes rule inserted later starts its animations there, CSS
/// Animations 1 section 2).
pub fn animationsSheetChanged(record: *SheetRecord) void {
    const document = sheetDocument(record) orelse return;
    const engine = hooks.engineOf(document) orelse return;
    // The active sheets are brought up to date before the next style update
    // reads its inputs (recalculateStyles' check of the sheets version), as
    // for a sheet joining or leaving: Blink's CSSStyleSheet::DidMutate marks
    // its tree scope dirty (StyleEngine::SetNeedsActiveStyleUpdate) and
    // Document::UpdateStyleAndLayoutTree runs StyleEngine::UpdateActiveStyle
    // before it recalculates (core/css/style_engine.cc; LGPL, read for the
    // idea). Before, the update read inputs the change had not moved, took
    // the marked branch, and its first resolution rebuilt the sheets and
    // moved the generation under the walk (GitHub #427, [ruling walk2-5]).
    // A build all of whose sheets report here reads only this version
    // (StyleEngine.contentsFresh, GitHub #436).
    engine.contentsChanged(record);
    engine.askForUpdate(document);
    engine.sheetJoins(document, record);
}

/// A rule of `record` is about to come, go or be written to, the first since the
/// sheet was compiled: what the selectors of the active sheets name is read now,
/// if nobody had it read, while what was compiled of them is whole. Libraries that
/// write CSS from script insert a rule and then the element that it is for, and
/// that element asks before the sheets are built again (`invalidationFeatures`).
/// The names stay for the next such rule, which adds its own (`extendFeatures`).
pub fn sheetAboutToChange(record: *SheetRecord) void {
    const document = sheetDocument(record) orelse return;
    const engine = hooks.engineOf(document) orelse return;
    if (engine.active != null) _ = engine.invalidationFeatures() catch return;
}

/// DOM "handle attribute changes" (the Element interface's owner calls it
/// for every attribute change, after the node document's tree version
/// moved for it): the style invalidation's (invalidation.zig), in a document
/// whose styles were read, and the transitions gate's
/// (`styleAttributeChanged`). `node` is the element's, `name` the attribute's
/// and `old` and `new` the values' numbers (`.none` for null), whose bytes
/// `change` has. Whether some style may be another than before.
pub inline fn attributeChanged(node: *NodeBase, document: ?*NodeBase, name: @import("../attribute_names.zig").NameId, record: *const @import("../attribute_names.zig").QualifiedName, old: @import("../attribute_values.zig").ValueId, new: @import("../attribute_values.zig").ValueId, change: anytype) bool {
    const reaches = if (document) |known| (if (known.documentBits().styles_read) invalidation.attributeChanged(node, known, name, record, old, new) else true) else true;
    if (name == comptime @import("../attribute_names.zig").comptimeLocalId("style")) styleAttributeChanged(node.instance(), change.newValue());
    return reaches;
}

/// `attributeChanged` for the style attribute of the element of `write` when
/// CSSOM changed its declarations and nobody has read the text
/// (dom.element_attributes.styleSet): no selector or invalidation set asks the
/// value of a changed style attribute, and whether it may name a resource, or
/// declares an animation, the block says. `plain`: what was written names no
/// resource (css.plain_values). `old` is the number of the value it had.
pub fn inlineStyleChanged(write: *const @import("../element_attributes.zig").StyleWrite, plain: bool, old: @import("../attribute_values.zig").ValueId) void {
    const engine = invalidation.engineOfNode(write.document) orelse return;
    if (write.node.is_connected) resource_loading.inlineStyleWritten(engine, write, plain);
    const state = write.style.* orelse return;
    if (write.document.documentBits().styles_read) invalidation.inlineStyleChanged(write.node, write.document, engine, state, old);
    const open = engine.notYetSaid();
    if (open.isNone()) return;
    const block = if (state.inline_block) |*b| b else return;
    if (!block.kind.animated) {
        if (builtin.mode == .debug and !sheet_says.ofBlock(block, .{ .animates = true, .remembers = true, .snaps = true }).isNone()) invariant.fail(@src(), "a block with a declaration that animates, snaps or has a size remembered does not say so");
        return;
    }
    const document = write.document.registeredInstance() orelse return;
    engine.noteSaid(document, sheet_says.ofBlock(block, open));
}

/// Debug: what `inlineStyleChanged` and resource_loading's read off `block`,
/// `element`'s, is what the steps of a changed style attribute read in its
/// `text`, asked where the text is made.
pub fn checkInlineText(element: *runtime.Instance, block: *const css.declarations.DeclarationBlock, text: []const u8) void {
    const asked: Says = .{ .animates = true, .remembers = true, .snaps = true };
    if (!sheet_says.ofBlock(block, asked).without(css.block_text.says(text, asked)).isNone()) invariant.fail(@src(), "a style attribute's declarations animate, snap or have a size remembered, and its text does not say so");
    if (resource_loading.namesResource(text) and !resource_loading.inlineMayHaveResources(element)) invariant.fail(@src(), "a style attribute's text names a resource that its declarations do not");
}

/// The class that selectors match on `node`'s element was `old` and is `new`,
/// and no attribute changed: an SVG animation gives it, or gives it no more
/// (dom.smil calls it after refcount.animatedClassChanged; GitHub #140). What
/// a change of the class attribute reaches, this reaches.
pub fn animatedClassChanged(node: *NodeBase, old: @import("../attribute_values.zig").ValueId, new: @import("../attribute_values.zig").ValueId) void {
    const names = @import("../attribute_names.zig");
    const class = comptime names.comptimeLocalId("class");
    const document = node.getNodeDocument() orelse return;
    if (document.documentBits().styles_read) _ = invalidation.attributeChanged(node, document, class, names.staticRecord(class), old, new);
}

/// DOM insert and remove steps, at each link and unlink of `node` under
/// `parent` (dom.mutation calls it beside every refcount.linkChild and
/// refcount.unlinkChildHeld, one call per tree version move): the style
/// invalidation's (invalidation.childListChanged). `previous` and `next`
/// are its siblings at the change.
pub fn childListChanged(parent: *NodeBase, node: *NodeBase, previous: ?*NodeBase, next: ?*NodeBase, inserted: bool) void {
    invalidation.childListChanged(parent, node, previous, next, inserted);
}

/// `childListChanged` for several children of one parent, whose own part is asked once.
pub const ChildList = invalidation.ChildList;

/// DOM "adopt" set `node`'s node document from `old` to `new` (the Node
/// interface's owner calls it beside refcount.nodeDocumentChanged, which
/// moved `old`'s tree version, and `new`'s when there was an `old`; each is
/// null when that document has no live counts and nothing moved): the style
/// invalidation's (invalidation.adoptionHandled; GitHub #427).
pub fn nodeDocumentChanged(node: *NodeBase, old: ?*runtime.Instance, new: ?*runtime.Instance) void {
    const previous = old orelse return;
    if (node.node_type == NodeBase.DOCUMENT_NODE) return;
    invalidation.adoptionHandled(node, previous);
    if (new) |document| invalidation.adoptionHandled(node, document);
}

/// DOM "replace data" for `node`, after its tree version move
/// (CharacterData's owner calls it beside refcount.characterDataChanged):
/// the style invalidation's (invalidation.characterDataChanged). `was_empty`:
/// the node had no data before.
pub fn characterDataChanged(node: *NodeBase, was_empty: bool) void {
    invalidation.characterDataChanged(node, was_empty);
}

/// `characterDataChanged` for a caller that has `document`, the node document's own node, whose styles were read.
pub fn characterDataChangedIn(node: *NodeBase, was_empty: bool, document: *NodeBase) void {
    invalidation.textChanged(node, was_empty, document, 1);
}

/// The Text `node` took the place of `old`, the Text that was the one child of its parent ("replace all"), for a caller that
/// has `document`, the node document's own node, whose styles were read: what `childListChanged` says of the one that went
/// and of the one that came, whose tree version moves both were made, said once (invalidation.textChanged).
pub fn textReplaced(node: *NodeBase, old: *const NodeBase, document: *NodeBase) void {
    invalidation.textChanged(node, character_data.Data.ofLeaf(old).byteLength() == 0, document, 2);
}

/// A style attribute whose value mentions a transition or an animation
/// opens its node document's gate, and one that may have a size remembered says
/// so. One scan, of style attribute values only.
fn styleAttributeChanged(element: *runtime.Instance, value: ?[]const u8) void {
    noteElementSaid(element, css.block_text.says(value orelse return, .{ .animates = true, .remembers = true, .snaps = true }));
}

/// The generation a style read keys its cached styles on: the engine's,
/// moved by its realm's style serial epoch (effect_stack.beginStyleRead).
/// Taken once per read, at its start - before any style of it resolves and
/// takes a serial - so no cached style of an earlier epoch is valid in this
/// one, and no u32 serial is compared across the counter's wrap (lane
/// smalls3 item 1b, ruling smalls3-2). Both only ever grow, so the sum
/// moves whenever either does.
fn readGeneration(engine: *StyleEngine, document: *runtime.Instance) u64 {
    return engine.generation +% animations.effect_stack.beginStyleRead(document.ctx);
}

/// Tests only: the serial of `element`'s cached style, or null when it has
/// none (tests/html/smalls3_style_serial_epoch_test.zig).
pub fn cachedStyleSerialForTest(element: *runtime.Instance) ?u32 {
    if (!builtin.is_test) @compileError("cachedStyleSerialForTest is for tests");
    const state = element_style.of(element) orelse return null;
    const cached = state.cached orelse return null;
    return cached.serial;
}

/// Tests only: how many of `document`'s elements that are displayed have no style, or one that is not of now. Right after an update there is none: what one leaves
/// behind nobody comes to until a script reads it, so no transition of it runs and nothing that it uses is asked for.
pub fn leftBehindForTest(document: *runtime.Instance) Error!usize {
    if (!builtin.is_test) @compileError("leftBehindForTest is for tests");
    if (builtin.mode != .debug) return 0;
    const engine = hooks.engineOf(document) orelse return 0;
    var room: ?Prepared = null;
    const prepared = try prepare(engine, document, &room);
    var count: usize = 0;
    var nodes = @import("../tree_helpers.zig").ShadowIncludingWalk.init(instance_bridge.getNodeBase(document) orelse return 0);
    while (nodes.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        if (!isShownForTest(node)) {
            nodes.passOver(node);
            continue;
        }
        const check = explainInvalid(prepared, instanceOf(node) orelse continue, node) orelse continue;
        if (check == .cache_volatile or check == .parent_volatile) continue;
        var slotted = false;
        _ = flatParent(node, &slotted);
        if (count < 8) std.debug.print("left behind by the update: a {s}{s}, by its {t}\n", .{ if (element_data.ofNode(node)) |data| data.localName() else "?", if (slotted) " in a slot" else "", check });
        count += 1;
    }
    return count;
}

/// Whether `node` is in the flat tree, and nothing hides what it is in there.
fn isShownForTest(node: *NodeBase) bool {
    var at = node;
    while (true) {
        if (isSkippedContent(at)) return false;
        var slotted = false;
        const below = at;
        at = switch (flatParent(at, &slotted)) {
            .root => return true,
            .none => return false,
            .element => |parent| parent,
        };
        if (inHiddenPicker(instanceOf(at) orelse return false, below)) return false;
        if (element_style.existingOfNode(at)) |state| if (state.cached) |cached| if (cached.rendered == .no) return false;
    }
}

/// Notify the style engine that `element`'s dynamic pseudo-class state
/// changed without a DOM tree mutation (see StyleEngine.notifyDynamicStateChanged).
pub fn dynamicStateChanged(element: *runtime.Instance) void {
    const node = instance_bridge.getNodeBase(element) orelse return;
    if (!node.is_connected) return;
    // Its document, found once: `checkbox.checked = on` is a page's own loop (lane ins653, GitHub #856).
    const document_base = node.getNodeDocument() orelse return;
    const document = document_base.registeredInstance() orelse return;
    // What the layout reads of the element's state besides its style (an
    // editing host's line, a customizable select's picker: layout_source's
    // elementState), read again by a laid-out document's layout (GitHub #547).
    if (refcount.countsOfDocumentNode(document_base)) |counts| if (counts.version.layout_watch) @import("../layout_source.zig").changed(element, .style);
    const engine = invalidation.engineOfNode(document_base) orelse return;
    // The styles that read the element's states, invalidated ([ruling
    // stylerecalc1-23]); what that does not model makes every style stale.
    if (invalidation.stateChanged(node, element, document_base, engine)) return engine.stateChangeHandled(document);
    engine.notifyDynamicStateChanged(document);
}

/// The presentational hints of `element` are others, and no attribute of its
/// own says so: an image has its width and its height from the source of its
/// picture (image_sources.dimensionSource), and a body its margins from the frame
/// that it is in (dimension_hints.frameMarginsChanged).
pub fn hintsChanged(element: *runtime.Instance) void {
    const node = instance_bridge.getNodeBase(element) orelse return;
    if (!node.is_connected) return;
    const document_base = node.getNodeDocument() orelse return;
    const document = document_base.registeredInstance() orelse return;
    const engine = invalidation.engineOfNode(document_base) orelse return;
    if (invalidation.declarationsChanged(node, document_base, engine)) return engine.stateChangeHandled(document);
    engine.notifyDynamicStateChanged(document);
}

/// HTML update the rendering step 16.2.1, "recalculate styles", for a
/// document that declares transitions or animations: every element's style resolved (each
/// resolution whose inputs moved is its style change event), and the cached
/// pseudo-element styles with them - when a style input of the whole
/// document moved since the last update. When none did, only the subtrees
/// of the styles that handled changes invalidated since (invalidation.zig),
/// by the marks on their ancestors: nothing at all when there are none, as
/// WebKit's Document::updateStyleIfNeeded returns when !needsStyleRecalc()
/// and Blink's Document::UpdateStyleAndLayoutTreeForElement when
/// NeedsLayoutTreeUpdateForNodeIncludingDisplayLocked is false, and their
/// style recalc descends only where childNeedsStyleRecalc (WebKit
/// Style::TreeResolver) / ChildNeedsStyleRecalc (Blink Element::RecalcStyle).
/// Run in the document's realm (dom.update_the_rendering).
pub fn recalculateStyles(document: *runtime.Instance) void {
    recalculate(document, .rendering);
}

/// The same for a document that uses style images or web fonts, before they are
/// selected (resource_loading.renderingSteps): only the styles that a change
/// reached are made again, and what the selection looks at is touched as they
/// are kept. Where the document declares a transition or an animation, step 16
/// did it. No read that a script makes comes here: without one of those it
/// resolves what it reads and no more.
pub fn updateForSelection(document: *runtime.Instance) void {
    const engine = hooks.engineOf(document) orelse return;
    if (engine.declaresAnimations()) return;
    recalculateWith(document, engine, .rendering);
}

/// `recalculateStyles` for `caller`, which the counts and the trace name
/// (GitHub #427, update_counts.zig): the rendering update's step 16, or a
/// read a script forced (`updateStyleForRead`).
fn recalculate(document: *runtime.Instance, caller: update_counts.Caller) void {
    const engine = hooks.engineOf(document) orelse return;
    if (!engine.declaresAnimations()) return;
    recalculateWith(document, engine, caller);
}

fn recalculateWith(document: *runtime.Instance, engine: *StyleEngine, caller: update_counts.Caller) void {
    const rare = engine.rare orelse return;
    // The styles depend on a layout of the page as it is (container_sizes.zig).
    if (rare.containers) |containers| settleContainers(document, containers);
    updateStyles(document, engine, rare, caller) catch {
        // Not until now: this one asked first.
        if (rare.containers) |containers| settleContainers(document, containers);
        updateStyles(document, engine, rare, caller) catch {};
    };
}

fn updateStyles(document: *runtime.Instance, engine: *StyleEngine, rare: *StyleEngine.Rare, caller: update_counts.Caller) error{Unsized}!void {
    // Pull pulled revisions before comparing AnimationGate.Inputs so top-layer
    // (:modal, :popover-open, :fullscreen) and environment changes always
    // trigger step-16 transitions even with no volatile styles.
    engine.observeEnvironment(hooks.environmentRevision(document)) catch {};
    engine.observeTopLayer(@import("../top_layer.zig").revisionOf(document)) catch {};
    engine.observeFrame(document);
    // The active sheets first when they are missing or behind the sheets,
    // as Blink's Document::UpdateStyleAndLayoutTree updates the active
    // style before it recalculates (StyleEngine::UpdateActiveStyle): a build
    // moves the generation, and inputs read before it would make the next
    // update a full walk again for nothing. Only then: every forced read
    // comes here, and the clean ones must stay a few loads
    // (tests/perf's style.geometry-read).
    if (engine.sheetsWait()) _ = engine.ensureActive(document) catch {};
    const inputs = engine.updateInputs(document);
    const root = instance_bridge.getNodeBase(document) orelse return;
    if (rare.animations.updated) |updated| if (updated.eql(inputs) and !rare.animations.updated_volatile) {
        if (!rare.invalidation.pending) return;
        rare.invalidation.pending = false;
        const untold = rare.invalidation.untold != 0;
        rare.invalidation.untold = 0;
        if (!anyMarked(root)) return;
        const lookups = beginClassLookups(document);
        defer endClassLookups(lookups);
        // One update: each :has() argument evaluated once per anchor
        // (selector_matching.HasCache; GitHub #622).
        rare.has_cache.open(engine.allocator);
        defer rare.has_cache.close();
        const style_work = script_timing.beginStyleOrLayoutWork(document, .style);
        defer script_timing.endStyleOrLayoutWork(style_work);
        rare.animations.counts.recordMarked(caller);
        const traced: ?i64 = if (rare.animations.trace) monotonicNs() else null;
        defer if (traced) |start| update_counts.traceUpdate(document, caller, false, .empty, @intCast(monotonicNs() - start));
        // Marks it could not finish walking may be gone: the next update
        // resolves everything.
        const any_volatile = updateInvalidated(engine.allocator, root, untold) catch |err| {
            rare.animations.updated = null;
            if (untold) invalidation.tellAll(root);
            if (err == error.Unsized) return error.Unsized;
            return;
        };
        if (any_volatile) rare.animations.updated_volatile = true;
        return;
    };
    // GitHub #427: what moved since the last full update - every input, the
    // generation by the sites that moved it.
    const causes = fullUpdateCauses(&rare.animations, inputs);
    rare.animations.generation_causes = .empty;
    const started = monotonicNs();
    // Long Animation Frames §3.2.3: begin and end style recalculation of
    // document around the recalculation itself - the rendering update's
    // (step 16.2.1, a style period "record rendering time" counts) or a read
    // a script forced (updateStyleForRead: the pending script's forced style
    // duration). Nothing else of step 16 is inside it: its pending
    // animations can settle a promise, an entry point of its own.
    const lookups = beginClassLookups(document);
    defer endClassLookups(lookups);
    rare.has_cache.open(engine.allocator);
    defer rare.has_cache.close();
    const style_work = script_timing.beginStyleOrLayoutWork(document, .style);
    defer script_timing.endStyleOrLayoutWork(style_work);
    // Every mark is passed (updateSubtree clears them).
    rare.invalidation.pending = false;
    defer {
        const ns: u64 = @intCast(@max(0, monotonicNs() - started));
        rare.animations.counts.recordFull(caller, causes, ns);
        if (rare.animations.trace) update_counts.traceUpdate(document, caller, true, causes, ns);
    }
    const untold = rare.invalidation.untold != 0;
    rare.invalidation.untold = 0;
    rare.animations.updated_volatile = updateSubtree(engine.allocator, root, untold) catch |err| {
        if (untold) invalidation.tellAll(root);
        if (err != error.Unsized) return;
        rare.animations.updated = null;
        return error.Unsized;
    };
    // The update itself may move nothing it is keyed on; record what it saw.
    rare.animations.updated = inputs;
}

/// Whether an update of `document`'s styles now would resolve any (`recalculate`, whose tests these are, in its order): asked at
/// the end of a task that changed the document (dom.update_the_rendering, `look`), with no update made, no style resolved and no
/// sheet built.
pub fn updateWaits(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    return engine.declaresAnimations() and stylesWait(document);
}

/// `updateWaits`, whatever the document declares: for `updateForSelection` too.
pub fn stylesWait(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const rare = engine.rare orelse return false;
    if (!engine.settled(document)) return true;
    if (containersMove(rare, document)) return true;
    const updated = rare.animations.updated orelse return true;
    if (rare.animations.updated_volatile or !updated.eql(engine.updateInputs(document))) return true;
    return rare.invalidation.pending and anyMarked(instance_bridge.getNodeBase(document) orelse return true);
}

/// Whether some style of `document` may be another than when this was asked last, whoever has read any since. The next question
/// is about what comes after this one.
pub fn stylesMoved(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return true;
    const rare = engine.rare orelse return true;
    const now: ?AnimationGate.Inputs = if (engine.settled(document)) engine.updateInputs(document) else null;
    const before = rare.invalidation.asked;
    const reached = rare.invalidation.reached;
    rare.invalidation.asked = now;
    rare.invalidation.reached = false;
    return reached or !(before orelse return true).eql(now orelse return true);
}

/// An update of the rendering is due for what `stylesMoved` found, and until it has been, the next question has the same answer.
pub fn stylesStillMoved(document: *runtime.Instance) void {
    const engine = hooks.engineOf(document) orelse return;
    if (engine.rare) |rare| rare.invalidation.asked = null;
}

/// Whether it is known, with no style resolved, that `element` is being rendered as a focusable area is (`isRenderedForFocus`),
/// for all that its document says; of the frames around that `isKnownShown` does. False may mean no more than that a read would
/// have to resolve a style.
pub fn isKnownRenderedForFocus(element: *runtime.Instance) bool {
    return isKnownRendered(element, .focus);
}

/// Whether it is known so that `document` is shown, for all that the frames around it are (`documentIsShown`; GitHub #787).
pub fn isKnownShown(document: *runtime.Instance) bool {
    var window = (interfaces.Document.get_defaultView(document) catch null) orelse return false;
    while (navigable_container.of(window)) |container| {
        if (!isKnownRendered(container, .frame)) return false;
        const around = (interfaces.Node.get_ownerDocument(container) catch null) orelse return false;
        window = (interfaces.Document.get_defaultView(around) catch null) orelse return false;
    }
    return true;
}

/// Whether each style of the flat-tree lineage of `element` is there, nothing has made it stale (`readStyleIn`'s test of a
/// cached one), and none of them hides it: an element that has the focus, or the container of a frame, which a box shows.
fn isKnownRendered(element: *runtime.Instance, comptime as: enum { focus, frame }) bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return false;
    const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return false;
    const engine = hooks.engineOf(document) orelse return false;
    if (!engine.settled(document) or engine.page_colors_dirty) return false;
    if (engine.rare) |rare| if (containersMove(rare, document)) return false;
    const registry = animations.registry.of(document.ctx) orelse return false;
    // A read would begin another epoch (effect_stack.beginStyleReadOn).
    if (registry.style_serial >= registry.serial_epoch_end) return false;
    const singletons = singletonState(engine, document);
    const key: Key = .{ .tree_version = engine.styleTreeVersion(document), .generation = engine.generation +% registry.serial_epoch, .slot_version = engine.slotVersion(), .singletons = singletons.key };
    const effects = if (element.ctx == document.ctx) animations.effect_stack.readerOn(registry) else animations.effect_stack.reader(element);
    var current = node;
    var child: ?*const element_style.Cached = null;
    while (true) {
        const e = instanceOf(current) orelse return false;
        const state = element_style.existingOf(e) orelse return false;
        const cached = if (state.cached) |*c| c else return false;
        if (cached.@"volatile" or !cached.validFor(key, hasFocus(engine, singletons.focused, &key, e, current)) or cached.animations != effects.component(e, null)) return false;
        if (child) |below| {
            if (below.parent_serial != cached.serial) return false;
            if (@import("content_visibility.zig").contentsSkipped(e, cached.style)) return false;
        } else switch (as) {
            .focus => if (!takesFocus(e, cached.style)) return false,
            .frame => if (cached.style.display().box == .contents) return false,
        }
        if (cached.style.display().box == .none) return false;
        child = cached;
        var slotted = false;
        switch (flatParent(current, &slotted)) {
            .root => return true,
            .none => return false,
            .element => |parent| {
                if (details_contents.skips(parent, current)) return false;
                const above = instanceOf(parent) orelse return false;
                if (inHiddenPicker(above, current) or showsResource(above)) return false;
                current = parent;
            },
        }
    }
}

/// The monotonic clock (ns): the full updates' time (update_counts.Counts).
fn monotonicNs() i64 {
    return @intCast(@import("platform").monotonicNow().ns);
}

/// Why a full update runs (GitHub #427): each input of `gate.updated` that
/// `now` moved - the generation by what moved it (`moveGeneration`), and
/// `generation_other` when nothing recorded a cause - or `first` when no
/// update had run, and `volatile_style` when the last met a volatile style.
fn fullUpdateCauses(gate: *const AnimationGate, now: AnimationGate.Inputs) update_counts.Causes {
    var causes: update_counts.Causes = .empty;
    const updated = gate.updated orelse {
        causes.insert(.first);
        return causes;
    };
    if (gate.updated_volatile) causes.insert(.volatile_style);
    if (updated.key.tree_version != now.key.tree_version) causes.insert(.tree);
    if (updated.key.slot_version != now.key.slot_version) causes.insert(.slot);
    for (updated.key.singletons, now.key.singletons, 0..) |was, is, index| {
        if (was != is) causes.insert(update_counts.Cause.ofSingleton(index));
    }
    if (updated.sheets_version != now.sheets_version) causes.insert(.sheets);
    if (updated.key.generation != now.key.generation) {
        var it = gate.generation_causes.iterator();
        var any = false;
        while (it.next()) |cause| {
            causes.insert(update_counts.Cause.ofGeneration(cause));
            any = true;
        }
        if (!any) causes.insert(.generation_other);
    }
    return causes;
}

/// GitHub #427: `document`'s style update counts (update_counts.Counts),
/// or null while it has no rare style state.
pub fn styleUpdateCounts(document: *runtime.Instance) ?update_counts.Counts {
    const engine = hooks.engineOf(document) orelse return null;
    const rare = engine.rare orelse return null;
    return rare.animations.counts;
}

/// A style update of `document` keeps its class-name look-ups (GitHub
/// #315, attribute_values.Table.findForStyle): each selector class name is
/// looked up in its Browser's values table once per update, not once per
/// check - Blink's selectors hold their class names as atoms, compared by
/// identity (SelectorChecker::CheckOne). Returns the table to end with
/// `endClassLookups` (in a defer: an error exit or an update inside an
/// update never leaves the look-ups kept, nor empties them under an outer
/// one - they nest by a count). Null when the Browser has no values table
/// yet (no class value made one).
fn beginClassLookups(document: *runtime.Instance) ?*attribute_values.Table {
    const scope = document.ctx.browser_scope orelse return null;
    const table = attribute_values.classTable(scope) orelse return null;
    table.beginStyleLookups();
    return table;
}

fn endClassLookups(table: ?*attribute_values.Table) void {
    if (table) |t| t.endStyleLookups();
}

/// Whether `updateInvalidated` finds anything under `root`, a document's node. Most
/// changes the invalidation handles reach no style - the data of a text, an attribute
/// that no rule names - and a page that measures after each has nothing to update.
fn anyMarked(root: *NodeBase) bool {
    var child = root.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        const element = instanceOf(node) orelse continue;
        // As collectMarked asks: one never styled has its subtree to resolve.
        const state = element_style.existingOf(element) orelse return true;
        if (state.cached == null or state.walk.subtree or state.walk.descendants) return true;
    }
    return false;
}

/// The step-16 update when no style input of the whole document moved: the
/// whole subtree of each element a handled change invalidated
/// (`ElementStyle.walk.subtree`), found from `root` through the marks on
/// their shadow-including ancestors (`walk.descendants`), which it clears as
/// it passes - and, through each slot in those subtrees, the elements
/// assigned to it (`appendSlotted`). Returns whether any resolved style is
/// volatile.
///
/// Each element is gone to before all that inherits from it, wherever that is
/// in the document (GitHub #1454): what is marked below it, or slotted there,
/// is next. The marked ones are found in tree order, a host's shadow tree
/// before its children, and so a slot is before what is slotted into it. After
/// something in it that changed too, that would have its new style already,
/// from that one's read, and all else in it would be left out as below an
/// element that keeps its style. The browsers go down the flat tree (Blink's
/// HTMLSlotElement::RecalcStyleForSlotChildren, WebKit's
/// Style::TreeResolver::resolveComposedTree, Gecko's
/// GeckoElement::traversal_children).
///
/// `untold`: the layout was not told of the marked elements (`InvalidationState.untold`), and hears of those that this does not come to.
fn updateInvalidated(allocator: Allocator, root: *NodeBase, untold: bool) !bool {
    // Most updates are for a few elements: their list stays on the stack.
    var room: [32 * @sizeOf(*NodeBase)]u8 align(@alignOf(*NodeBase)) = undefined;
    var first: std.heap.BufferFirstAllocator = .init(&room, allocator);
    const lists = first.allocator();
    // What is still to be gone to, the next one last.
    var ahead: std.ArrayList(*NodeBase) = .empty;
    defer ahead.deinit(lists);
    try collectMarked(lists, root, true, untold, &ahead);
    std.mem.reverse(*NodeBase, ahead.items);
    // One walk context for the whole update (GitHub #586): its reads
    // prepared once and each started at its flat-tree parent's entry
    // (UpdateWalk.reader). Made at the first subtree, as the filter below:
    // an update that walks none - a change that reached no style, a class
    // set to the value it had - pays nothing for it.
    var reader: ?TreeStyleReader = null;
    defer if (reader) |*r| r.deinit();
    var walk: UpdateWalk = .{ .allocator = allocator, .untold = untold };
    defer walk.deinit();
    // One ancestor filter for all that this update walks, the marked elements
    // and what is below them: one next to the last pushes only the ancestors
    // they do not share, not its whole chain and a fresh 4 KB filter
    // ([ruling load119-42]). An update of few candidates makes none
    // (ancestor_filter.Walk.pays).
    var filter: ancestor_filter.Walk = .{ .allocator = allocator };
    defer {
        if (builtin.mode == .debug) countFilterPushes(root, filter.pushes);
        filter.deinit();
    }
    walk.filter = &filter;
    var any_volatile = false;
    while (ahead.pop()) |node| {
        if (!node.is_connected) continue;
        // The invalidated element first. When it keeps its serial (it
        // computed the style it had, and only subject-only changes reached
        // it: resolvedStyle), its descendants keep their caches: only the
        // marked ones below it are walked. Not when a read resolved it
        // since it was marked and moved its serial: its descendants may hold
        // the one it had before (Walk.resolved). A read that kept it left
        // the cache valid (`invalidated` clear) with the serial they hold -
        // it could keep it only because every mark was subject-only
        // (keep_eligible) - so that element is a keep too (GitHub #119,
        // [ruling load119-18]; Blink recalcs children only on a change of
        // their parent's style, StyleRecalcChange).
        const keep_candidate = if (node.node_type == NodeBase.ELEMENT_NODE) blk: {
            const state = element_style.existingOfNode(node) orelse break :blk false;
            const cached = if (state.cached) |*cached| cached else break :blk false;
            break :blk !state.walk.resolved and (!cached.invalidated or cached.keep_serial);
        } else false;
        const serial = serialsOf(node);
        if (reader == null) {
            reader = .init(allocator);
            reader.?.in_update = true;
            walk.reader = &reader.?;
        }
        walk.may_have_slots = false;
        const done = try walk.update(node);
        if (done.@"volatile") any_volatile = true;
        if (done.below == .still_hidden) continue;
        const below = ahead.items.len;
        defer std.mem.reverse(*NodeBase, ahead.items[below..]);
        if (keep_candidate and std.meta.eql(serialsOf(node), serial)) {
            try collectMarked(lists, node, false, untold, &ahead);
            continue;
        }
        // Its subtree below it: it was resolved just above (GitHub #586: the
        // walk resolved each such element twice, once here and once as its
        // subtree's root).
        if (done.below == .shown) if (try updateSubtreeWith(&walk, node, .below_root)) {
            any_volatile = true;
        };
        if (done.below != .shown or walk.may_have_slots) try appendSlotted(lists, &ahead, node);
    }
    return any_volatile;
}

/// The serials that the children of element `node` may hold: its style's, and that of what is between it and them (`holderName`).
// inline: an update asks it of each element that it comes to, before it and behind it.
inline fn serialsOf(node: *NodeBase) [2]u32 {
    const own = cachedSerialOf(node);
    const element = instanceOf(node) orelse return .{ own, 0 };
    const name = holderName(element) orelse return .{ own, 0 };
    // (A select that nobody has styled yet has no state.)
    const holder = (element_style.existingOf(element) orelse return .{ own, 0 }).pseudoCached(name) orelse return .{ own, 0 };
    return .{ own, holder.cached.serial };
}

/// The elements under `from` (and `from` itself with `inclusive`) whose
/// whole subtree the update resolves (`ElementStyle.walk.subtree`, or no
/// style state at all), found through the marks on their shadow-including
/// ancestors (`walk.descendants`), which it clears as it passes; appended
/// to `out` in tree order. Not those below an element that is not displayed,
/// nor in a closed details: their marks stay where they are, until the walk of
/// all that is below when that is shown (`UpdateWalk.update`).
fn collectMarked(allocator: Allocator, from: *NodeBase, inclusive: bool, untold: bool, out: *std.ArrayList(*NodeBase)) Allocator.Error!void {
    var room: [32 * @sizeOf(*NodeBase)]u8 align(@alignOf(*NodeBase)) = undefined;
    var first: std.heap.BufferFirstAllocator = .init(&room, allocator);
    const general = first.allocator();
    var stack: std.ArrayList(*NodeBase) = .empty;
    defer stack.deinit(general);
    var walked: usize = 0;
    defer if (builtin.mode == .debug) countMarksWalked(from, walked);
    if (!inclusive) {
        try pushMarked(general, &stack, from, untold);
    } else if (!isSkippedContent(from)) try stack.append(general, from);
    while (stack.pop()) |node| {
        if (builtin.mode == .debug) walked += 1;
        if (node.node_type == NodeBase.ELEMENT_NODE) {
            // An element never styled under a marked ancestor - no style
            // state, or one with no style in it (made since for something
            // else: its inline declaration block, element_style.of): inserted
            // since the last update (a full update leaves every displayed
            // element a style, and an insertion makes no state -
            // invalidation's markInserted, [ruling stylerecalc1-18]). Its
            // whole subtree is resolved, as Blink's recalc resolves a node
            // whose NeedsStyleRecalc the insertion set.
            const state = element_style.existingOfNode(node) orelse {
                if (instanceOf(node) != null) try out.append(allocator, node);
                continue;
            };
            if (state.cached == null) {
                state.walk = state.walk.updated();
                try out.append(allocator, node);
                continue;
            }
            const walk = state.walk;
            // `resolved` and `below_hidden` stay for updateInvalidated, whose
            // walk.update reads and clears them.
            state.walk = .{ .resolved = walk.subtree and walk.resolved, .below_hidden = walk.below_hidden, .uncounted = walk.uncounted };
            if (walk.subtree) {
                try out.append(allocator, node);
                continue;
            }
            if (!walk.descendants or (walk.below_hidden and state.cached.?.rendered == .no)) continue;
        } else if (node.node_type != NodeBase.DOCUMENT_NODE and !isShadowRoot(node)) continue;
        try pushMarked(general, &stack, node, untold);
    }
}

/// `node`'s children that the walk goes on with onto `stack`, in reverse so
/// it hands them out in tree order: a host's shadow tree, then its light
/// children - the elements that have a mark or no style, which in a list
/// with one row changed is that row. Of a closed details that is its first
/// summary alone, all that it shows (dom.details_contents), asked once of
/// the parent and not of each child.
fn pushMarked(allocator: Allocator, stack: *std.ArrayList(*NodeBase), node: *NodeBase, untold: bool) Allocator.Error!void {
    if (details_contents.isDetails(node) and !details_contents.isShown(node)) {
        // (Its contents have boxes once somebody asked for one.)
        if (untold) invalidation.tellMarked(node);
        if (details_contents.firstSummary(node)) |summary| try stack.append(allocator, summary);
    } else {
        var child = node.lastChild();
        while (child) |c| : (child = c.previousSibling()) {
            if (c.node_type != NodeBase.ELEMENT_NODE) continue;
            if (element_style.existingOfNode(c)) |state| {
                if (state.cached != null and !state.walk.subtree and !state.walk.descendants and !state.walk.resolved) continue;
            }
            try stack.append(allocator, c);
        }
    }
    if (node.is_shadow_host) if (@import("../tree_helpers.zig").shadowRootForHost(node)) |shadow| try stack.append(allocator, shadow);
}

/// The elements assigned to the slots of `root`'s shadow-including subtree
/// that are not in it themselves: a slot's assigned nodes are its children
/// in the flat tree (CSS Scoping 3 3.1, "flattening"), which inherit from
/// it, but a host's light children - not the slot's descendants - so a
/// change above a slot reaches them only through it. The browsers' style
/// recalc walks the flat tree (Blink's Element::RecalcStyle through
/// FlatTreeTraversal, WebKit's Style::TreeResolver over the composed tree).
///
/// All that is in each is gone through (`Walk.resolved`): it has another style
/// from its slot, and a script may have read that already.
fn appendSlotted(allocator: Allocator, out: *std.ArrayList(*NodeBase), root: *NodeBase) Allocator.Error!void {
    var walk = @import("../tree_helpers.zig").ShadowIncludingWalk.init(root);
    while (walk.next()) |node| {
        const slot = slot_helpers.slotState(node) orelse continue;
        for (slot.assigned_nodes.items) |ref| {
            const assigned = ref.get() orelse continue;
            if (assigned.node_type != NodeBase.ELEMENT_NODE) continue;
            if (shadowIncludingInclusiveAncestor(root, assigned)) continue;
            try out.append(allocator, assigned);
            if (element_style.existingOfNode(assigned)) |state| state.walk.resolved = true;
        }
    }
}

/// Whether `ancestor` is `node` or one of its shadow-including ancestors.
fn shadowIncludingInclusiveAncestor(ancestor: *NodeBase, node: *NodeBase) bool {
    var at: ?*NodeBase = node;
    while (at) |current| {
        if (current == ancestor) return true;
        at = current.parent_node orelse blk: {
            if (!isShadowRoot(current)) break :blk null;
            const host = interfaces.ShadowRoot.get_host(instanceOf(current) orelse break :blk null) catch break :blk null;
            break :blk instance_bridge.getNodeBase(host);
        };
    }
    return false;
}

/// Whether `node` is of the contents that its parent, a closed details, does
/// not show (dom.details_contents).
inline fn isSkippedContent(node: *const NodeBase) bool {
    return details_contents.skips(node.parent_node orelse return false, node);
}

/// Resolve every connected element of the shadow-including subtree of
/// `root` that is displayed, and each that is not where its parent is (and
/// the pseudo-element styles each has cached), as the style recalculation that
/// the caller began (`TreeStyleReader.in_update`). Returns whether any resolved
/// style is volatile.
fn updateSubtree(allocator: Allocator, root: *NodeBase, untold: bool) !bool {
    var filter: ancestor_filter.Walk = .{ .allocator = allocator };
    defer filter.deinit();
    defer if (builtin.mode == .debug) countFilterPushes(root, filter.pushes);
    var reader: TreeStyleReader = .init(allocator);
    defer reader.deinit();
    reader.in_update = true;
    var walk: UpdateWalk = .{ .allocator = allocator, .filter = &filter, .reader = &reader, .untold = untold };
    defer walk.deinit();
    return updateSubtreeWith(&walk, root, .inclusive);
}

/// Where a subtree walk starts (`updateSubtreeWith`): at its root, or below
/// it when the caller resolved the root already.
const SubtreeStart = enum { inclusive, below_root };

/// updateSubtree with `walk`, that of the update it is part of: one
/// update's subtrees share one filter, which re-syncs to each subtree's
/// root (ancestor_filter.Walk.enter; [ruling load119-42]), and one reader
/// (`UpdateWalk.reader`).
fn updateSubtreeWith(walk: *UpdateWalk, root: *NodeBase, start: SubtreeStart) !bool {
    // In tree order: the ancestor filter follows the walk down and up, from
    // where it pays on (ancestor_filter.Walk.pays). A style that is resolved
    // changes no tree (the reader's inputs hold for the whole update).
    var nodes = @import("../tree_helpers.zig").ShadowIncludingWalk.init(root);
    if (start == .below_root) _ = nodes.next();
    var any_volatile = false;
    while (nodes.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) continue;
        const shown = if (isSkippedContent(node)) false else shown: {
            const done = try walk.update(node);
            if (done.@"volatile") any_volatile = true;
            break :shown done.below == .shown;
        };
        if (shown) continue;
        nodes.passOver(node);
        walk.may_have_slots = true;
        if (walk.untold and isSkippedContent(node)) invalidation.tellMarked(node);
    }
    return any_volatile;
}

/// Debug builds: `pushes` elements an update's ancestor filter pushed,
/// counted on the document's engine (Rare.ancestor_filter_pushes) when that
/// has its Rare state.
fn countFilterPushes(node: *NodeBase, pushes: usize) void {
    const rare = rareOfNode(node) orelse return;
    rare.ancestor_filter_pushes += pushes;
}

/// Debug builds: `walked` nodes that a walk to the marked elements took up, counted in the same way (Rare.marks_walked).
fn countMarksWalked(node: *NodeBase, walked: usize) void {
    const rare = rareOfNode(node) orelse return;
    rare.marks_walked += walked;
}

fn rareOfNode(node: *NodeBase) ?*StyleEngine.Rare {
    const instance = node.registeredInstance() orelse return null;
    const document = if (node.node_type == NodeBase.DOCUMENT_NODE) instance else (interfaces.Node.get_ownerDocument(instance) catch null) orelse return null;
    const engine = hooks.engineOf(document) orelse return null;
    return engine.rare;
}

/// One update's per-element step (updateSubtree, updateInvalidated).
const UpdateWalk = struct {
    allocator: Allocator,
    /// The update's ancestor filter, which follows the elements that are
    /// updated in tree order.
    filter: ?*ancestor_filter.Walk = null,
    /// The update's walk context (GitHub #586): every read of the update
    /// goes through one TreeStyleReader, so its inputs are prepared once and
    /// each read starts at the nearest lineage entry it already read - in
    /// tree order, its flat-tree parent - instead of preparing again and
    /// validating the lineage from the root. Blink's style recalc carries
    /// one StyleRecalcContext down the tree (core/css/style_recalc_context.h)
    /// and WebKit's Style::TreeResolver a parent stack (style/
    /// StyleTreeResolver.cpp, pushParent): neither validates an ancestor per
    /// element. No script runs during an update, and nothing it resolves
    /// moves the tree version, the generation or the slot version the
    /// reader's inputs are taken at (Debug asserts it at each read:
    /// readerInputs). The reader's own ancestor filter stays unused: the
    /// walk's `filter` is the one its matching reads.
    reader: ?*TreeStyleReader = null,
    names: std.ArrayList([]u8) = .empty,
    /// Asked after the first resolution: the active sheets exist then.
    generated: ?bool = null,
    /// It came to a slot, or passed over what may have one, since this was cleared (`updateInvalidated`).
    may_have_slots: bool = false,
    /// The layout was not told of the marked elements (`updateInvalidated`).
    untold: bool = false,

    fn deinit(self: *UpdateWalk) void {
        for (self.names.items) |n| self.allocator.free(n);
        self.names.deinit(self.allocator);
    }

    /// What `update` leaves to its caller.
    const Done = struct {
        /// The element's style is volatile.
        @"volatile": bool = false,
        below: enum {
            /// What is below the element is to be updated too.
            shown,
            /// The element is not displayed, so nothing below it is: that was
            /// noted there (`hideBelow`).
            hidden,
            /// And was noted by an update before this one.
            still_hidden,
        } = .shown,
    };

    /// Resolve `node`'s style, the pseudo-element styles it has cached, and
    /// the pseudo-elements a browser makes a box for without a read; clear
    /// its walk marks.
    ///
    /// Of an element that is not displayed - it, or what it is slotted into,
    /// has `display: none` - nothing below has a box, and no style there is
    /// resolved before script reads it (`getComputedStyle`), or the element is
    /// displayed: its display is another then, so its serial is, and all that
    /// is below it is walked. So the browsers do: Blink's
    /// Element::RecalcStyle leaves the children of an element without a box
    /// alone, WebKit's Style::TreeResolver and Gecko's traversal do not go
    /// below `display: none` either. On a page of a web reference four
    /// elements of five are in the closed parts of its side bar or below one
    /// that is hidden (GitHub #1101).
    fn update(self: *UpdateWalk, node: *NodeBase) !Done {
        const element = instanceOf(node) orelse return .{};
        if (element.vtable == &interfaces.HTMLSlotElement.vtable) self.may_have_slots = true;
        if (builtin.mode == .debug) countWalkVisit(element);
        // Walked: no mark of the invalidation's is left on it. A read may have
        // found it hidden since the last update, so what it has cached does not
        // say that what is below it was noted.
        var noted = false;
        const existing = element_style.existingOfNode(node);
        if (existing) |state| {
            noted = state.walk.below_hidden and if (state.cached) |*cached| cached.rendered == .no else false;
            state.walk = state.walk.updated();
        }
        if (self.reader) |reader| reader.at = node;
        defer if (self.reader) |reader| {
            reader.at = null;
        };
        var known: Known = undefined;
        const is_known = if (self.reader) |reader| (if (existing) |state| try Known.of(reader, node, element, state, &known) else false) else false;
        if (is_known) Known.toCompare(&known.outcome);
        defer if (is_known) Known.compared(&known.outcome);
        if (is_known and Known.isTaken(self.reader.?.prepared.?.engine)) {
            const reader = self.reader.?;
            known.take(reader, &reader.prepared.?, node, element, .update);
            try known.goOn(reader, node);
            if (self.generated == null) self.generated = generatedPseudoRules(node);
            try self.updateKnownPseudos(node, element, &known);
            return .{};
        }
        const style = resolvedStyleWith(element, null, self.filter, self.reader) catch |err| return if (err == error.Unsized) err else .{};
        if (style == null) {
            leaveFlatTree(node);
            return .{ .below = .hidden };
        }
        if (self.generated == null) self.generated = generatedPseudoRules(node);
        const state = element_style.existingOfNode(node) orelse return .{};
        const cached = if (state.cached) |*cached| cached.* else return .{};
        if (builtin.mode == .debug and is_known) {
            checkKnown(self.reader.?.prepared.?.engine, &known.outcome, &cached, "an element");
            Known.noteKnown(self.reader.?.prepared.?.engine);
        }
        // What its pseudo-elements' styles hang on is known as far as its own does.
        if (self.reader) |reader| reader.of_pseudos = if (reader.lineage.getLastOrNull()) |last| (if (last.node == node and isPlainAbove(&last)) .{ .path = last.path, .root = last.root } else .nowhere) else .nowhere;
        if (self.reader) |reader| if (reader.of_pseudos.path == match_sharing.untracked) {
            reader.of_pseudos.path = match_sharing.unknown;
        };
        if (cached.rendered != .no or !noted) try self.updatePseudos(node, element, state);
        if (cached.rendered != .no) return .{ .@"volatile" = cached.@"volatile" };
        if (!noted) try self.hideBelow(node);
        state.walk.below_hidden = true;
        return .{ .@"volatile" = cached.@"volatile", .below = if (noted) .still_hidden else .hidden };
    }

    /// Resolve the styles of `element`'s pseudo-elements, whose own is `state`'s.
    fn updatePseudos(self: *UpdateWalk, node: *NodeBase, element: *runtime.Instance, state: *ElementStyle) !void {
        const allocator = self.allocator;
        // The pseudo-element styles already cached, by name: resolving one
        // may replace the list's entries.
        for (self.names.items) |n| allocator.free(n);
        dropping.all(&self.names);
        for (state.pseudo.items) |p| {
            // A ::before, ::after or ::marker no rule makes has no box and
            // no animation: its style is resolved when read (pseudoMayGenerate).
            if (isGeneratedPseudo(p.name)) if (state.cached) |c| if (!c.generated.has(p.name)) continue;
            try self.names.append(allocator, try allocator.dupe(u8, p.name));
        }
        // ::before, ::after and ::marker too, when an author sheet styles
        // one of them and a rule can match the element's
        // (Cached.generated): their CSS animations and transitions start at
        // this update as a browser's frame starts them, with no read.
        if (self.generated.?) try addGeneratedPseudos(allocator, &self.names, state);
        try addRunningPseudos(allocator, &self.names, state);
        // A drop-down select's ::picker(select) too: its box exists whether
        // or not script reads it, so its style change events - and the
        // transitions they start, @starting-style's among them - come at
        // this update (HTML 15.5.16; customizable-select/select-picker-
        // starting-style.html, Chrome 157 1/1).
        // And ::details-content, whose style its children have theirs from.
        if (holderName(element)) |name| try addPseudo(allocator, &self.names, name);
        try addViewTransitionPseudos(allocator, &self.names, node);
        for (self.names.items) |n| {
            const known: ?restyle_memo.Outcome = if (builtin.mode == .debug) known: {
                const reader = self.reader orelse break :known null;
                if (reader.of_pseudos.path == match_sharing.unknown or !state.cached.?.generated.has(n)) break :known null;
                // (Nobody may have asked the table in this update yet, and it is of the rules before then. A release does not ask it here.)
                if (!Known.isEntered(reader, reader.prepared.?.engine.rare.?)) break :known null;
                break :known Known.ofPseudo(&reader.prepared.?, element, state, restyle_memo.Key.Part.of(n) orelse break :known null, reader.of_pseudos.path);
            } else null;
            if (known) |*outcome| Known.toCompare(outcome);
            defer if (known) |*outcome| Known.compared(outcome);
            _ = resolvedStyleWith(element, n, self.filter, self.reader) catch |err| {
                if (err == error.Unsized) return err;
                continue;
            };
            if (builtin.mode == .debug) if (known) |*outcome| if (state.pseudoCached(n)) |now| {
                checkKnown(self.reader.?.prepared.?.engine, outcome, &now.cached, n);
                Known.noteKnown(self.reader.?.prepared.?.engine);
            };
        }
    }

    /// `updatePseudos` of an element that took a known outcome: each of the three that have boxes by the same table, or made the full way.
    fn updateKnownPseudos(self: *UpdateWalk, node: *NodeBase, element: *runtime.Instance, known: *const Known) !void {
        const state = known.state;
        const reader = self.reader.?;
        reader.of_pseudos = known.place;
        for (state.pseudo.items) |*p| if (p.part == null) return self.updatePseudos(node, element, state);
        const own = &state.cached.?;
        if (own.generated == element_style.Generated{}) return;
        const list_item = own.style.display().list_item;
        for ([_]restyle_memo.Key.Part{ .marker, .before, .after }, [_]bool{ own.generated.marker, own.generated.before, own.generated.after }) |part, is_there| {
            if (!is_there) continue;
            if (state.partCached(part) == null and (!self.generated.? or part == .marker and !list_item)) continue;
            if (Known.ofPseudo(&reader.prepared.?, element, state, part, known.place.path)) |outcome| {
                Known.takePseudo(&outcome, &reader.prepared.?, node, element, state, part, .update);
                continue;
            }
            _ = resolvedStyleWith(element, @tagName(part), self.filter, reader) catch |err| {
                if (err == error.Unsized) return err;
            };
        }
    }

    /// Note below `node`, which is not displayed, that nothing there is: no
    /// style there is one that a transition starts from when the element is
    /// displayed again (CSS Transitions 2 section 3), as none of an element that
    /// left the document is. The animations and the transitions that run there
    /// end (CSS Animations 2 2.1, "If the display property of an element is set
    /// to none", and for an element below one; css_animations.styleChangeEvent),
    /// at a resolution of each element that has any.
    fn hideBelow(self: *UpdateWalk, node: *NodeBase) !void {
        var nodes = @import("../tree_helpers.zig").ShadowIncludingWalk.init(node);
        _ = nodes.next();
        while (nodes.next()) |below| {
            if (below.node_type != NodeBase.ELEMENT_NODE or !below.child_facts.styled) continue;
            const state = element_style.existingOfNode(below) orelse continue;
            state.walk = state.walk.updated();
            if (state.animations != null) if (instanceOf(below)) |element| {
                const style = resolvedStyleWith(element, null, self.filter, self.reader) catch |err| {
                    if (err == error.Unsized) return err;
                    continue;
                };
                if (style == null) {
                    leaveFlatTree(below);
                    continue;
                }
                try self.updatePseudos(below, element, state);
            };
            state.markRemoved();
        }
    }
};

/// `element`, whose `display` an effect may move, has the style of now: where it is not displayed, what runs below it ends, as an
/// update of the styles has it end (`UpdateWalk.hideBelow`). None comes to an element for the time of an animation, which no change of
/// the document says (animated_resources.zig `look`).
pub fn endBelowHidden(element: *runtime.Instance) Allocator.Error!void {
    const node = instance_bridge.getNodeBase(element) orelse return;
    const state = element_style.existingOf(element) orelse return;
    const cached = if (state.cached) |*cached| cached else return;
    if (cached.rendered != .no) {
        state.walk.below_hidden = false;
        return;
    }
    if (state.walk.below_hidden) return;
    var walk: UpdateWalk = .{ .allocator = element.ctx.getAllocator(), .generated = generatedPseudoRules(node) };
    defer walk.deinit();
    walk.hideBelow(node) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // The next update does it.
        error.Unsized => return,
    };
    state.walk.below_hidden = true;
}

/// `node`, an element of a document, is in no flat tree, so it has no style, nor has what is below it: the styles that they had go,
/// and are made anew when they are in one again, and the animations and the transitions that those made end, as for an element that
/// leaves the document. (Blink's HTMLSlotElement::ApplyRecalcSideEffects calls Node::RemovedFromFlatTree for a slot's fallback, which
/// detaches it, and Element::DetachLayoutTree cancels them; Gecko's ShadowRoot::InvalidateStyleAndLayoutOnSubtree has the slot restyled
/// from nothing; WebKit's NamedSlotAssignment::didInsertSlottable takes down the fallback's renderers.)
fn leaveFlatTree(node: *NodeBase) void {
    var nodes = @import("../tree_helpers.zig").ShadowIncludingWalk.init(node);
    while (nodes.next()) |below| {
        if (below.node_type != NodeBase.ELEMENT_NODE or !below.child_facts.styled) continue;
        const state = element_style.existingOfNode(below) orelse continue;
        state.walk = .{};
        if (instanceOf(below)) |element| animations.css_transitions.styleEnded(element, state);
        state.dropCache();
    }
}

/// Debug builds: one element walked by the step-16 update, counted on its
/// document's engine (Rare.update_walk_visits) when that has its Rare state.
fn countWalkVisit(element: *runtime.Instance) void {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    const engine = hooks.engineOf(document) orelse return;
    const rare = engine.rare orelse return;
    rare.update_walk_visits += 1;
}

/// What an update has left to do at `node`, an element of `engine`'s document that has just had its first style from a read.
fn leftToStyle(node: *NodeBase, generated: element_style.Generated, engine: *StyleEngine) enum {
    /// Nothing: a page that adds elements with a text each, and reads the style of each.
    nothing,
    /// The styles of what is in it and has none yet.
    below,
    /// Those of what is slotted into it, or the animations of its pseudo-elements that have boxes (`generated`).
    whole,
} {
    if (slot_helpers.ownSlotState(node) != null or generated != element_style.Generated{} and engine.declaresAnimations()) return .whole;
    if (node.is_shadow_host) return .below;
    var child = node.firstChild();
    while (child) |c| : (child = c.next_sibling) if (c.node_type == NodeBase.ELEMENT_NODE) return .below;
    return .nothing;
}

/// The serial of `node`'s cached style; 0 when it has none.
fn cachedSerialOf(node: *NodeBase) u32 {
    if (node.node_type != NodeBase.ELEMENT_NODE) return 0;
    const state = element_style.existingOfNode(node) orelse return 0;
    return if (state.cached) |*cached| cached.serial else 0;
}

/// The document element's view transition pseudo-elements while its
/// document shows their tree (CSS View Transitions 1 §3.2): they are boxes
/// whose CSS animations - the transition's own and the author's - run with
/// no read, at the frames that drive the transition (§7.8 waits for them).
fn addViewTransitionPseudos(allocator: Allocator, names: *std.ArrayList([]u8), node: *NodeBase) Allocator.Error!void {
    const parent = node.parent_node orelse return;
    if (parent.node_type != NodeBase.DOCUMENT_NODE) return;
    const document = instanceOf(parent) orelse return;
    try view_transition_tree.appendPseudoElementNames(document, allocator, names);
}

/// The pseudo-elements a browser generates boxes for, whose CSS animations
/// and transitions run without a read: ::before, ::after, and ::marker on a
/// list item (CSS Pseudo 4).
fn addGeneratedPseudos(allocator: Allocator, names: *std.ArrayList([]u8), state: *ElementStyle) Allocator.Error!void {
    const cached = state.cached orelse return;
    const list_item = cached.style.display().list_item;
    for ([_][]const u8{ "marker", "before", "after" }) |name| {
        if (std.mem.eql(u8, name, "marker") and !list_item) continue;
        // Only where a rule can match it (Cached.generated): a browser makes
        // no ::before or ::after without one (Blink's
        // Element::CanGeneratePseudoElement), so no animation runs there.
        if (!cached.generated.has(name)) continue;
        try addPseudo(allocator, names, name);
    }
}

/// Add those of ::marker, ::before and ::after to `names` in which a CSS animation or a transition runs. The rule that made one may
/// have gone, with its class or its sheet: it has a style once more, which ends what runs there (CSS Animations 2 2.1, CSS
/// Transitions 1 3; GitHub #1330).
fn addRunningPseudos(allocator: Allocator, names: *std.ArrayList([]u8), state: *const ElementStyle) Allocator.Error!void {
    const both = state.animations orelse return;
    for ([_][]const u8{ "marker", "before", "after" }) |name| if (both.runIn(name)) try addPseudo(allocator, names, name);
}

/// Add the pseudo-element `name` to `names` unless it is there.
fn addPseudo(allocator: Allocator, names: *std.ArrayList([]u8), name: []const u8) Allocator.Error!void {
    for (names.items) |n| if (std.mem.eql(u8, n, name)) return;
    try names.append(allocator, try allocator.dupe(u8, name));
}

/// Whether an author sheet of `node`'s document or of one of its shadow
/// trees has a rule for ::before, ::after or ::marker (found once per build
/// of the active sheets). Without one those pseudo-elements generate no box
/// with an animation, and the step-16 update resolves none of them.
fn generatedPseudoRules(node: *NodeBase) bool {
    var root = node;
    while (root.parent_node) |p| root = p;
    while (isShadowRoot(root)) {
        const host = interfaces.ShadowRoot.get_host(instanceOf(root) orelse return false) catch return false;
        root = instance_bridge.getNodeBase(host) orelse return false;
        while (root.parent_node) |p| root = p;
    }
    const document = instanceOf(root) orelse return false;
    const engine = hooks.engineOf(document) orelse return false;
    const active = if (engine.active) |*a| a else return false;
    if (active.generated_pseudo_rules.answer()) |known| return known;
    const found = factsOf(active.sheets.items).generated or for (active.scopes.values()) |*scope| {
        if (factsOf(scope.sheets.items).generated) break true;
    } else false;
    active.generated_pseudo_rules = .of(found);
    return found;
}

/// CSS Transitions 2 6.2 "requirements on pending style changes": before
/// getAnimations() answers, the pending style changes of `root` - an
/// element (its subtree too with `subtree`), a document or a shadow root -
/// are processed. The element itself is always resolved; a subtree, with the
/// rest of its document, only in one that declares transitions or animations
/// (none can start elsewhere).
pub fn flushForAnimations(root: *runtime.Instance, subtree: bool) void {
    const node = instance_bridge.getNodeBase(root) orelse return;
    if (node.node_type == NodeBase.ELEMENT_NODE) {
        const style = resolvedStyle(root, null) catch null;
        if (style == null and node.is_connected and !isInFlatTree(node)) leaveFlatTree(node);
        if (element_style.existingOf(root)) |state| {
            // Its cached pseudo-element styles, and ::before, ::after and
            // ::marker, whose animations a browser runs without a read.
            const allocator = root.ctx.allocator;
            var names: std.ArrayList([]u8) = .empty;
            defer {
                for (names.items) |n| allocator.free(n);
                names.deinit(allocator);
            }
            for (state.pseudo.items) |p| {
                // One no rule makes runs no animation (pseudoMayGenerate).
                if (isGeneratedPseudo(p.name)) if (state.cached) |c| if (!c.generated.has(p.name)) continue;
                const copy = allocator.dupe(u8, p.name) catch break;
                names.append(allocator, copy) catch {
                    allocator.free(copy);
                    break;
                };
            }
            addGeneratedPseudos(allocator, &names, state) catch {};
            addRunningPseudos(allocator, &names, state) catch {};
            // The document element's view transition pseudo-elements while
            // their tree is shown (CSS View Transitions 1 §3.2).
            addViewTransitionPseudos(allocator, &names, node) catch {};
            for (names.items) |name| _ = resolvedStyle(root, name) catch {};
        }
        // (What a name is that an animation of it has for its timeline, any element may say.)
        if (!subtree and !animations.css_animations.waitsForName(root)) return;
    }
    const document = if (node.node_type == NodeBase.DOCUMENT_NODE) root else (interfaces.Node.get_ownerDocument(root) catch null) orelse return;
    if (!declaresAnimations(document)) return;
    // The document's, as in the browsers (Blink's Document::UpdateStyleAndLayoutTreeForSubtree, WebKit's Document::updateStyleIfNeeded, Gecko's
    // FlushPendingNotifications). One of this tree alone took the marks off a slot in it, and no later one came to what is slotted there
    // (GitHub #1454).
    @import("engine").runStepsOf(document.ctx, recalculateForAnimations, document) catch {};
}

/// The update of `flushForAnimations`. Which rules hold is asked first, as a read of a style asks: where the document's frame has another size than the active
/// sheets were built for, nothing in the document says so, and the resize steps that would (`StyleEngine.viewportMoved`) run at the next rendering. The browsers
/// lay the document around the frame out before they update the one in it, whose rules may ask for its size (Blink's ParentLayoutUpgrade in
/// core/css/layout_upgrade.h, WebKit's Document::matchingAnimations, Gecko's Document::FlushPendingNotifications).
fn recalculateForAnimations(context: ?*anyopaque) void {
    const document: *runtime.Instance = @ptrCast(@alignCast(context orelse return));
    const engine = hooks.engineOf(document) orelse return;
    _ = engine.ensureActive(document) catch {};
    recalculate(document, .forced_read);
    animations.css_animations.settleNames(document);
}

/// CSS View Transitions 1 §7.1.1: `document`'s view transition state, made
/// with the engine's rare data; null for a document without a style engine.
pub fn viewTransitionState(document: *runtime.Instance) ?*@import("../view_transitions.zig").DocumentState {
    // A read: "update the rendering" asks for every document on every
    // rendering opportunity, so only startViewTransition() makes the rare
    // record (ensureViewTransitionState).
    const engine = hooks.engineOf(document) orelse return null;
    const rare = engine.rare orelse return null;
    return &rare.view_transitions;
}

/// `document`'s view transition state, made with the rare record if need
/// be; null when the document has no style engine.
pub fn ensureViewTransitionState(document: *runtime.Instance) Error!?*@import("../view_transitions.zig").DocumentState {
    const engine = hooks.engineOf(document) orelse return null;
    const rare = try engine.ensureRare();
    return &rare.view_transitions;
}

/// Replace `document`'s dynamic view transition style sheet's rules with
/// `text` (null: no rules). Its rules are for the pseudo-elements of the document element alone, so the styles of those are made again, and no other.
pub fn setViewTransitionSheet(document: *runtime.Instance, text: ?[]const u8) Error!void {
    const engine = hooks.engineOf(document) orelse return;
    // No rules to clear without a rare record: none is made for it.
    const rare = if (text == null) (engine.rare orelse return) else try engine.ensureRare();
    if (rare.view_transition_sheet == null and text == null) return;
    const made: ?*Contents = if (text) |t| try Contents.parse(engine.allocator, t, .{ .user_agent = true }) else null;
    if (rare.view_transition_sheet) |old| old.destroy();
    rare.view_transition_sheet = made;
    // Its rules have animations, which begin with no read.
    if (made != null) engine.noteAnimationDeclaration(document);
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return;
    hintsChanged(root);
    @import("../layout_source.zig").changed(root, .style);
}

/// The @view-transition rule of `document` that counts (View Transitions 2 12.3): the last one whose conditions hold, of the strongest cascade layer. Not a shadow tree's. BORROWED, until script runs.
pub fn viewTransitionRule(document: *runtime.Instance) Error!?*const css.view_transition_rule.Data {
    const engine = hooks.engineOf(document) orelse return null;
    // (To build the sheets asks for the size of the window, a frame's of the boxes around it: not for a page that has no such rule.)
    if (!engine.mayAskForTransition(document)) return null;
    const active = try engine.ensureActive(document);
    var best: ?*const css.view_transition_rule.Data = null;
    var best_layer: u16 = 0;
    for (active.sheets.items) |*s| for (s.contents.view_transition_rules.items) |entry| {
        if (!s.contents.conditionHolds(entry.condition, &active.media)) continue;
        const layer: u16 = if (entry.layer) |l| s.layer_order[l] else s.import_layer orelse css.cascade.unlayered;
        if (best != null and layer < best_layer) continue;
        best = entry.rule.data.view_transition;
        best_layer = layer;
    };
    return best;
}

/// Whether `document`'s style engine matches Fullscreen 5.2's user-agent
/// sheet now (StyleEngine.observeFullscreen): as of its last style read.
pub fn matchesFullscreenSheet(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const rare = engine.rare orelse return false;
    return rare.fullscreen_rules;
}

/// HTML "being rendered", as a layout-less Crane answers it (ruling Q4):
/// the element is connected, in a document with a browsing context, in the
/// flat tree, and neither it nor any flat-tree ancestor has `display:
/// none`; an element with `display: contents` has no box of its own (it is
/// "delegating its rendering to its children"). And nothing is in the document
/// of a frame that is not (`frameRendered`).
pub fn isBeingRendered(element: *runtime.Instance) Error!bool {
    return renderedInFlatTree(null, element, .{});
}

/// HTML 6.6.2 also accepts an element delegating rendering to its children.
/// Accepting its own display:contents does not bypass a hidden ancestor.
pub fn isBeingRenderedOrDelegating(element: *runtime.Instance) Error!bool {
    return renderedInFlatTree(null, element, .{ .delegates = true });
}

/// Whether `element` is in what something skips - `content-visibility: hidden` (CSS
/// Contain 2 4), or `auto` while nobody sees that (html.relevant_contents), or a closed
/// details (dom.details_contents) -, and nothing else in its document keeps it from being
/// rendered.
pub fn isSkipped(element: *runtime.Instance) Error!bool {
    if (!try renderedInFlatTree(null, element, .{ .delegates = true, .skipped = .boxed, .in_document = true })) return false;
    return @import("content_visibility.zig").isInIrrelevant(element) or !try renderedInFlatTree(null, element, .{ .delegates = true, .in_document = true });
}

/// HTML focusability and CSS UI 4 §6.3. Reuse the target's style read for
/// CSS inertness, without changing the general rendering predicates.
///
/// And its visibility, of which HTML 6.6.2 says nothing: Chrome (Blink's
/// Element::IsFocusableStyle), Firefox (nsIFrame::IsFocusable) and Safari
/// (WebKit's Element::isVisibleWithoutResolvingFullStyle) refuse the focus to
/// what is not `visible`, and so does Crane: a menu that a page closes with
/// `visibility: hidden` is no place for the keyboard (docs/deviations.md).
pub fn isRenderedForFocus(element: *runtime.Instance) Error!bool {
    return renderedInFlatTree(null, element, .{ .delegates = true, .focus = true });
}

/// Whether `element` is not shown: it or one of its flat-tree ancestors has a
/// computed `display: none`, or one of them skips what the element is in - a
/// closed details, or `content-visibility: hidden` (AccName's hidden check:
/// dom/accessibility.zig displayHidden; GitHub #597, #1462). One read resolves
/// the element's lineage, and every ancestor's cached style is current after it,
/// so the ancestors are read from their caches: a read per ancestor per check
/// was most of the accessibility tree's reads (61 per element on a 7,251-element
/// page). Null for an element with no computed style: not connected, not in the
/// flat tree, no engine.
pub fn hiddenInFlatTree(element: *runtime.Instance) Error!?bool {
    const style = (try resolvedStyle(element, null)) orelse return null;
    if (style.display().box == .none) return true;
    var current: *NodeBase = instance_bridge.getNodeBase(element) orelse return null;
    while (true) {
        var slotted = false;
        switch (flatParent(current, &slotted)) {
            .root, .none => return false,
            .element => |p| {
                if (details_contents.skips(p, current)) return true;
                current = p;
                const e = instanceOf(current) orelse return false;
                const state = element_style.existingOf(e) orelse return false;
                const cached = state.cached orelse return false;
                if (cached.style.display().box == .none or contentsSkipped(e, cached.style)) return true;
            },
        }
    }
}

/// Whether `child`, which stands in `parent` in the flat tree, is of contents
/// that `parent` skips (HTML 15.5.5; CSS Containment 2, 4): what a text, which
/// has no style of its own, asks of the element that it is in.
pub fn skipsChild(parent: *runtime.Instance, child: *runtime.Instance) Error!bool {
    if (details_contents.skips(instance_bridge.getNodeBase(parent) orelse return false, instance_bridge.getNodeBase(child) orelse return false)) return true;
    const style = (try resolvedStyle(parent, null)) orelse return false;
    return contentsSkipped(parent, style);
}

/// Whether `element` generates a principal box, as far as computed style
/// says: connected, in the flat tree of a document with a browsing
/// context, not display: none (nor any flat-tree ancestor), not display:
/// contents itself, and not in skipped contents - Blink's "has a
/// LayoutObject" (dom.containing_block reads it; lane io2). An element
/// whose style cannot be resolved has none.
pub fn generatesPrincipalBox(element: *runtime.Instance) bool {
    return renderedInFlatTree(null, element, .{}) catch false;
}

/// What `node` is in: its assigned slot, its parent, or the host of the shadow
/// root that it is.
pub fn whatItIsIn(node: *NodeBase) ?*NodeBase {
    const parent = node.parent_node orelse {
        if (!isShadowRoot(node)) return null;
        return instance_bridge.getNodeBase(interfaces.ShadowRoot.get_host(instanceOf(node) orelse return null) catch return null);
    };
    if (parent.is_shadow_host) if (slot_helpers.slottable(node)) |s| if (s.state.assignedSlot()) |slot| return slot;
    return parent;
}

/// `element`'s parent in the flat tree, when it is an element: its assigned
/// slot, its parent element, or the host of the shadow root it is a child
/// of. Null at the document, for an unassigned light child of a shadow
/// host, and outside a tree (dom.containing_block; lane io2).
pub fn flatTreeParentElement(element: *runtime.Instance) ?*runtime.Instance {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    var slotted = false;
    return switch (flatParent(node, &slotted)) {
        .element => |parent| instanceOf(parent),
        .root, .none => null,
    };
}

/// What `renderedInFlatTree` is asked.
const Asks = struct {
    /// An element with `display: contents` counts too.
    delegates: bool = false,
    /// One that is rendered takes the focus as well (`takesFocus`).
    focus: bool = false,
    skipped: Skipped = .hidden,
    /// Nothing of the frame around the document: what this one loads for its
    /// boxes, it loads whether that is seen or not.
    in_document: bool = false,
};

/// What the contents that something skips are to who asks for an element in them:
/// those of a closed details (dom.details_contents), and what `content-visibility`
/// hides (CSS Contain 2 4).
const Skipped = frame_reads.Skipped;

/// `selection`: the resource selection asking, if one is (its count).
fn renderedInFlatTree(selection: ?*ResourceSelection, element: *runtime.Instance, comptime asks: Asks) Error!bool {
    return renderedInFlatTreeWith(selection, null, element, asks);
}

/// Whether `style`, which `element`, a rendered one, has, lets it have the focus. (All of
/// this is inherited, so its ancestors have no say of their own.)
fn takesFocus(element: *runtime.Instance, style: *const ComputedStyle) bool {
    return !isInertByStyle(element, style) and style.keyword(.visibility) == .visible;
}

/// Whether `style`, which `element` has now, makes it inert: by its `interactivity`
/// (CSS UI 4 6.3), or since an effect on its `display`, or on that of one above it, is all
/// that shows it: "the element is inert as long as its display value would compute to
/// none when ignoring the Transitions and Animations cascade origins" (CSS Display 4
/// 2.9; Blink's StyleResolver does the same, Chrome 160). So nobody presses or reads what
/// fades out.
pub fn isInertByStyle(element: *runtime.Instance, style: *const ComputedStyle) bool {
    if (style.keyword(.interactivity) == .inert) return true;
    const state = element_style.existingOf(element) orelse return false;
    return if (state.cached) |*cached| cached.rendered == .by_effects else false;
}

/// renderedInFlatTree, the element's style read through `reader` when one
/// is given (TreeStyleReader.isBeingRendered*).
fn renderedInFlatTreeWith(selection: ?*ResourceSelection, reader: ?*TreeStyleReader, element: *runtime.Instance, comptime asks: Asks) Error!bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    const view = (interfaces.Document.get_defaultView(document) catch null) orelse return false;
    // Resolve the flat-tree lineage ONCE; every ancestor's cached style is
    // guaranteed current immediately after this call, avoiding an O(depth^2)
    // loop of redundant resolvedStyle calls.
    ResourceSelection.noteRead(selection);
    const filter = if (reader) |r| &r.filter else null;
    const style = (try sizedStyle(element, null, filter, reader, resolvedStyleWith(element, null, filter, reader))) orelse return false;
    if (style.display().box == .none) return false;
    if (!asks.delegates and style.display().box == .contents) return false;
    // Inherited computed interactivity is checked on the target only. An
    // explicit auto can restore CSS interaction, but not HTML inertness.
    // Chrome's extra propagation anticipates unmerged WHATWG/html#10956
    // (crbug.com/413291835); the current text and WPT require this rule.
    if (asks.focus and !takesFocus(element, style)) return false;
    const rendered = if (ResourceSelection.sharing(selection)) |shared| try sharedLineage(shared, node) else try ancestorsRendered(selection, node, asks.skipped);
    return rendered and (asks.in_document or try frameRendered(view, asks.skipped));
}

/// Whether the document that `window` shows is on screen itself, if it is a
/// frame's: the container is being rendered, and so is the document around it, up
/// to the top (HTML: an element is "if it has any associated CSS layout boxes", and
/// a document in a frame without one has none; GitHub #787).
///
/// Each frame is asked once in a read (dom.frame_reads): what is asked of one has the
/// document around it ask of its own (GitHub #1373).
fn frameRendered(window: *runtime.Instance, comptime skipped: Skipped) Error!bool {
    const container = navigable_container.of(window) orelse return true;
    const read: frame_reads.Read = .begin(window);
    defer read.end();
    if (read.rendered(skipped)) |known| {
        if (read.check(.rendered)) |checking| {
            defer checking.end();
            invariant.assert(known == try containerRendered(container, skipped), @src());
        }
        return known;
    }
    const found = try containerRendered(container, skipped);
    read.keepRendered(skipped, found);
    return found;
}

/// `frameRendered` of the frame of `container`. Its style is proven first, as its
/// document's own reads are, and that proof has asked for the boxes of the frames
/// around it (`frameHolds`).
fn containerRendered(container: *runtime.Instance, comptime skipped: Skipped) Error!bool {
    if (try provenStyle(container, null)) |style| {
        // The proof validated the lineage, so its cached styles are current; and
        // it holds only for a document with a view.
        const box = style.display().box;
        if (box == .none or box == .contents) return false;
        if (!try ancestorsRendered(null, instance_bridge.getNodeBase(container) orelse return false, skipped)) return false;
        if (skipped == .boxed) return true;
    } else if (!try renderedInFlatTree(null, container, .{ .skipped = skipped, .in_document = true })) return false;
    const document = (interfaces.Node.get_ownerDocument(container) catch null) orelse return false;
    return frameRendered((interfaces.Document.get_defaultView(document) catch null) orelse return false, skipped);
}

/// Whether `document` has boxes at all: not that of a frame that has none, or is in
/// one. (What something skips has boxes, for who asks for them.)
pub fn documentHasBoxes(document: *runtime.Instance) bool {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return paperOf(document) != null;
    return frameRendered(window, .boxed) catch true;
}

/// Whether anything in `document` may be seen, for all that the frames around it are:
/// not in a frame without a box, nor in one that something skips.
pub fn documentIsShown(document: *runtime.Instance) bool {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return paperOf(document) != null;
    return frameRendered(window, .hidden) catch true;
}

/// Whether no flat-tree ancestor of `node`, whose lineage's cached styles
/// are current, keeps it from being rendered.
fn ancestorsRendered(selection: ?*ResourceSelection, node: *NodeBase, comptime skipped: Skipped) Error!bool {
    var current: *NodeBase = node;
    while (true) {
        var slotted = false;
        switch (flatParent(current, &slotted)) {
            .root => return true,
            .none => return false,
            .element => |p| {
                if (skipped == .hidden and details_contents.skips(p, current)) return false;
                const e = instanceOf(p) orelse return false;
                if (showsResource(e) or inHiddenPicker(e, current)) return false;
                current = p;
                ResourceSelection.noteRead(selection);
                const st = element_style.existingOf(e) orelse return false;
                const c = st.cached orelse return false;
                const s = c.style;
                if (s.display().box == .none) return false;
                // CSS Contain 2 section 4: skipped contents produce no boxes,
                // but the containing element keeps its own box.
                if (skipped != .boxed and @import("content_visibility.zig").contentsSkipped(e, s)) return false;
            },
        }
    }
}

/// CSSOM 7.2 step 5's condition on `element`, but the flat tree's (which
/// computedStyle's null answers): connected, and its shadow-including root
/// has a browsing context whose container, if any, is being rendered: up to the top,
/// as Firefox has it, and one in what something skips too, as an element there has a
/// style (Chrome and Firefox).
pub fn hasComputedStyle(element: *runtime.Instance) Error!bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    if (!node.is_connected) return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return false;
    if (navigable_container.of(window)) |container| {
        if (container != element and !try frameRendered(window, .boxed)) return false;
    }
    // In the flat tree: computedStyle answers null otherwise, without this
    // resolving the style twice.
    return true;
}

/// One rendering step's resource selection (resource_loading.renderingSteps,
/// font_loading.selectUsedFonts): what it asked the style engine, passed to
/// the eligibility helpers below. GitHub #119: on news pages the selection
/// took 45-74% of the Browser thread, each element's and text's eligibility
/// reading every flat-tree ancestor's style again.
///
/// A selection made with an allocator (`init`) shares answers between the
/// nodes it asks about: what each node's flat-tree lineage answered is kept
/// for the step, so N elements and texts read each style a bounded number of
/// times instead of once per descendant. No script runs during the step and
/// no node moves, so an answer holds for all of it. Blink and WebKit select a
/// style's images when that element's style is resolved, each element once
/// (Blink ElementStyleResources::LoadPendingResources, WebKit
/// Style::loadPendingResources). A selection with no allocator (`.{}`)
/// shares nothing.
pub const ResourceSelection = struct {
    allocator: ?Allocator = null,
    /// isCssImageResourceOrigin's answer for a node: its resource flat-tree
    /// lineage has no display:none and reaches the document.
    origin: std.AutoHashMapUnmanaged(*NodeBase, bool) = .empty,
    /// renderedInFlatTree's walk for a node: whether its flat-tree ancestors'
    /// cached styles let it render (none is display:none or skips its
    /// contents, and the walk reaches the document).
    lineage: std.AutoHashMapUnmanaged(*NodeBase, bool) = .empty,
    /// fontStyleForText's check: whether a node or a DOM ancestor of it is a
    /// textarea.
    in_textarea: std.AutoHashMapUnmanaged(*NodeBase, bool) = .empty,
    /// The last element that `showsTexts` said yes of: its texts are next.
    shows_texts: ?*NodeBase = null,
    /// One walk's nodes, before its answer is known.
    chain: std.ArrayListUnmanaged(*NodeBase) = .empty,
    /// The styles the selection read: each resolution and each cached style
    /// an eligibility walk looked at (tests).
    style_reads: usize = 0,

    pub fn init(allocator: Allocator) ResourceSelection {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ResourceSelection) void {
        const allocator = self.allocator orelse return;
        self.origin.deinit(allocator);
        self.lineage.deinit(allocator);
        self.in_textarea.deinit(allocator);
        self.chain.deinit(allocator);
    }

    pub fn noteRead(selection: ?*ResourceSelection) void {
        if (selection) |s| s.style_reads += 1;
    }

    /// `selection`, when it shares answers.
    fn sharing(selection: ?*ResourceSelection) ?*ResourceSelection {
        const s = selection orelse return null;
        return if (s.allocator != null) s else null;
    }

    /// Record `answer` for every node of the walk just made.
    fn settle(self: *ResourceSelection, map: *std.AutoHashMapUnmanaged(*NodeBase, bool), answer: bool) Allocator.Error!bool {
        for (self.chain.items) |visited| try map.put(self.allocator.?, visited, answer);
        return answer;
    }
};

/// isCssImageResourceOrigin's lineage walk from `node`, sharing answers: a
/// node's answer is its own display's and then its flat parent's,
/// so every node a walk passes gets the answer the walk ends with.
fn sharedOrigin(selection: *ResourceSelection, node: *NodeBase) Error!bool {
    dropping.all(&selection.chain);
    var current = node;
    const answer = while (true) {
        if (selection.origin.get(current)) |known| break known;
        try selection.chain.append(selection.allocator.?, current);
        const instance = instanceOf(current) orelse break false;
        ResourceSelection.noteRead(selection);
        const style = (try resolvedStyle(instance, null)) orelse break false;
        if (style.display().box == .none) break false;
        var slotted = false;
        switch (flatParent(current, &slotted)) {
            .root => break true,
            .none => break false,
            .element => |parent| {
                if (inHiddenPicker(instanceOf(parent) orelse break false, current)) break false;
                current = parent;
            },
        }
    };
    return selection.settle(&selection.origin, answer);
}

/// renderedInFlatTree's ancestor walk from `node`, sharing answers: a node's
/// answer is its flat parent's cached style's and then the parent's own
/// answer, so every node a walk passes gets the answer the walk ends with.
fn sharedLineage(selection: *ResourceSelection, node: *NodeBase) Error!bool {
    dropping.all(&selection.chain);
    var current = node;
    const answer = while (true) {
        if (selection.lineage.get(current)) |known| break known;
        try selection.chain.append(selection.allocator.?, current);
        var slotted = false;
        switch (flatParent(current, &slotted)) {
            .root => break true,
            .none => break false,
            .element => |parent| {
                if (details_contents.skips(parent, current)) break false;
                const e = instanceOf(parent) orelse break false;
                if (showsResource(e) or inHiddenPicker(e, current)) break false;
                ResourceSelection.noteRead(selection);
                const st = element_style.existingOf(e) orelse break false;
                const c = st.cached orelse break false;
                if (c.style.display().box == .none) break false;
                if (@import("content_visibility.zig").contentsSkipped(e, c.style)) break false;
                current = parent;
            },
        }
    };
    return selection.settle(&selection.lineage, answer);
}

/// fontStyleForText's textarea check from `start` up the DOM parents,
/// sharing answers: a node is in a textarea when it or any ancestor is one.
fn sharedInTextarea(selection: *ResourceSelection, start: ?*NodeBase) Error!bool {
    dropping.all(&selection.chain);
    var ancestor = start;
    const answer = while (ancestor) |current| : (ancestor = current.parent_node) {
        if (selection.in_textarea.get(current)) |known| break known;
        try selection.chain.append(selection.allocator.?, current);
        const instance = instanceOf(current) orelse continue;
        if (instance.stateAs(interfaces.HTMLTextAreaElement.State) != null) break true;
    } else false;
    return selection.settle(&selection.in_textarea, answer);
}

/// Firefox/Safari fetch descendant CSS images in skipped contents (liaison
/// Q5 browser probe); all three exclude display:none and absent flat-tree
/// nodes. This deliberately has its own walk so the generic rendered
/// predicate's content-visibility rule does not change image requests.
pub fn isCssImageResourceOrigin(element: *runtime.Instance) Error!bool {
    return isCssImageResourceOriginIn(null, element);
}

/// `isCssImageResourceOrigin`, for a resource selection.
pub fn isCssImageResourceOriginIn(selection: ?*ResourceSelection, element: *runtime.Instance) Error!bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return false;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    if ((interfaces.Document.get_defaultView(document) catch null) == null) return false;
    if (ResourceSelection.sharing(selection)) |shared| return sharedOrigin(shared, node);
    var current = node;
    while (true) {
        const instance = instanceOf(current) orelse return false;
        ResourceSelection.noteRead(selection);
        const style = (try resolvedStyle(instance, null)) orelse return false;
        if (style.display().box == .none) return false;
        var slotted = false;
        switch (flatParent(current, &slotted)) {
            .root => return true,
            .none => return false,
            .element => |parent| {
                if (inHiddenPicker(instanceOf(parent) orelse return false, current)) return false;
                current = parent;
            },
        }
    }
}

/// Font selection uses the style that text inherits in the flat tree:
/// assigned text inherits from its slot; a shadow-root child from its host.
/// Fonts inside skipped contents do not start loading (Chrome/Firefox,
/// liaison Q5). An element's own box can render while its text is skipped.
/// HELD, as `computedStyle` holds.
pub fn fontStyleForText(selection: ?*ResourceSelection, node: *NodeBase) Error!?HeldStyle {
    if (!node.isText() or !node.is_connected) return null;
    // HTML 15.5.17: a textarea renders its current value, not its source
    // children. The control consumer reads that value through the interface.
    if (ResourceSelection.sharing(selection)) |shared| {
        if (try sharedInTextarea(shared, node.parent_node)) return null;
    } else {
        var ancestor = node.parent_node;
        while (ancestor) |current| : (ancestor = current.parent_node) {
            const instance = instanceOf(current) orelse continue;
            if (instance.stateAs(interfaces.HTMLTextAreaElement.State) != null) return null;
        }
    }
    var slotted = false;
    const parent = switch (flatParent(node, &slotted)) {
        .element => |element| instanceOf(element) orelse return null,
        .root, .none => return null,
    };
    // (What is rendered has nothing above it that is not: `isCssImageResourceOriginIn` holds for it too.)
    const known = if (selection) |s| s.shows_texts != null and s.shows_texts == instance_bridge.getNodeBase(parent) else false;
    if (!known and !try renderedInFlatTree(selection, parent, .{ .delegates = true, .in_document = true })) return null;
    ResourceSelection.noteRead(selection);
    const style = (try resolvedStyle(parent, null)) orelse return null;
    return if (contentsSkipped(parent, style)) null else held_style.hold(parent.ctx, style);
}

/// An element around a text that a rule may give a ::first-letter or a ::first-line, which the text may be on.
pub const FirstText = struct { element: *runtime.Instance, node: *NodeBase, has: element_style.Generated };

/// The nearest one around `node`, a text or the last one that was found; null where there is no other.
pub fn firstTextAbove(node: *NodeBase) ?FirstText {
    if (node.isText()) {
        const document = (if (node.documentIsLive()) node.documentInstance() else null) orelse return null;
        const engine = hooks.engineOf(document) orelse return null;
        if (!engine.stylesFirstText()) return null;
    }
    var slotted = false;
    var at = flatParent(node, &slotted);
    while (true) {
        const above = switch (at) {
            .element => |element| element,
            .root, .none => return null,
        };
        const element = instanceOf(above) orelse return null;
        if (element_style.existingOf(element)) |state| if (state.cached) |*cached| if (cached.generated.ofText()) return .{ .element = element, .node = above, .has = cached.generated };
        at = flatParent(above, &slotted);
    }
}

/// Whether the element `node` is where `fontStyleForText` finds a style for a text: rendered in the flat tree, for all that the frames
/// around its document are.
pub fn showsTexts(selection: ?*ResourceSelection, node: *NodeBase) Error!bool {
    const shows = try renderedInFlatTree(selection, instanceOf(node) orelse return false, .{ .delegates = true, .in_document = true });
    if (selection) |s| s.shows_texts = if (shows) node else null;
    return shows;
}

/// Q62's control probe: only a rendered control's displayed text and
/// first-available-font metrics request fonts, including empty controls.
/// HELD, as `computedStyle` holds.
pub fn fontStyleForControl(selection: ?*ResourceSelection, element: *runtime.Instance) Error!?HeldStyle {
    if (!try renderedInFlatTree(selection, element, .{ .in_document = true })) return null;
    ResourceSelection.noteRead(selection);
    const style = (try resolvedStyle(element, null)) orelse return null;
    return if (contentsSkipped(element, style)) null else held_style.hold(element.ctx, style);
}

/// Whether something stands where a line of an element with this style is cut off, or behind the last one that it shows (CSS Overflow 4 4.1, 5.1): a "…" or a string.
fn endsLines(style: *const ComputedStyle) bool {
    const cut = style.get(.text_overflow);
    if (cut != .keyword or cut.keyword != .clip) return true;
    return style.get(.max_lines) != .keyword and (style.get(.block_ellipsis) != .keyword or style.get(.block_ellipsis).keyword != .no_ellipsis);
}

/// The same of the style that `element` has now, for as long as one of the document's has been so.
pub fn mayEndLines(document: *runtime.Instance, element: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    if (!(engine.rare orelse return false).ends_lines) return false;
    const cached = (element_style.existingOf(element) orelse return false).cached orelse return false;
    return endsLines(cached.style);
}

/// Whether the generated text of `element`'s pseudo-elements selects fonts:
/// generated text uses its originating element for flat-tree/contents
/// eligibility, while font matching reads the pseudo-element's style (the
/// caller's, held).
pub fn generatedTextSelectsFonts(selection: ?*ResourceSelection, element: *runtime.Instance) Error!bool {
    if (!try renderedInFlatTree(selection, element, .{ .delegates = true, .in_document = true })) return false;
    ResourceSelection.noteRead(selection);
    const origin = (try resolvedStyle(element, null)) orelse return false;
    return !contentsSkipped(element, origin);
}

/// Tests: every eligibility answer one resource selection gives over
/// `document`'s shadow-including tree equals a fresh walk's - the answers a
/// selection shares between nodes (ResourceSelection) must be the ones each
/// node's own walk gives. Whether a style is answered, not which: a volatile
/// style is a new one on every read. Returns the nodes checked.
pub fn resourceEligibilityAgreesForTest(document: *runtime.Instance) !usize {
    if (!builtin.is_test) @compileError("resourceEligibilityAgreesForTest is for tests");
    const allocator = std.testing.allocator;
    const root = instance_bridge.getNodeBase(document) orelse return error.NoDocument;
    var nodes = try @import("../tree_helpers.zig").getShadowIncludingInclusiveDescendants(allocator, root);
    defer nodes.deinit();
    var selection = ResourceSelection.init(allocator);
    defer selection.deinit();
    var checked: usize = 0;
    for (nodes.items()) |node| {
        const instance = instanceOf(node) orelse continue;
        if (node.isText()) {
            const shared = try fontStyleForText(&selection, node);
            defer if (shared) |held| held.release();
            const fresh = try fontStyleForText(null, node);
            defer if (fresh) |held| held.release();
            if ((shared == null) != (fresh == null)) {
                std.debug.print("fontStyleForText differs: shared {} fresh {}\n", .{ shared != null, fresh != null });
                return error.EligibilityDiffers;
            }
            checked += 1;
            continue;
        }
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        const local = if (element_data.of(instance)) |data| data.localName() else "?";
        inline for (.{ "origin", "rendered", "delegating", "generated" }) |which| {
            const shared = try eligibilityForTest(which, &selection, instance);
            const fresh = try eligibilityForTest(which, null, instance);
            if (shared != fresh) {
                std.debug.print("{s} differs on <{s}>: shared {} fresh {}\n", .{ which, local, shared, fresh });
                return error.EligibilityDiffers;
            }
        }
        // What the fonts' eligibility leaves out, since a rendered element has nothing above it that keeps an image from being asked for.
        if (try eligibilityForTest("delegating", null, instance) and !try eligibilityForTest("origin", null, instance)) {
            std.debug.print("<{s}> is rendered, and no image is asked for there\n", .{local});
            return error.EligibilityDiffers;
        }
        const shared = try fontStyleForControl(&selection, instance);
        defer if (shared) |held| held.release();
        const fresh = try fontStyleForControl(null, instance);
        defer if (fresh) |held| held.release();
        if ((shared == null) != (fresh == null)) {
            std.debug.print("fontStyleForControl differs on <{s}>: shared {} fresh {}\n", .{ local, shared != null, fresh != null });
            return error.EligibilityDiffers;
        }
        checked += 1;
    }
    return checked;
}

fn eligibilityForTest(comptime which: []const u8, selection: ?*ResourceSelection, element: *runtime.Instance) Error!bool {
    if (comptime std.mem.eql(u8, which, "origin")) return isCssImageResourceOriginIn(selection, element);
    if (comptime std.mem.eql(u8, which, "rendered")) return renderedInFlatTree(selection, element, .{ .in_document = true });
    if (comptime std.mem.eql(u8, which, "delegating")) return renderedInFlatTree(selection, element, .{ .delegates = true, .in_document = true });
    return generatedTextSelectsFonts(selection, element);
}

fn contentsSkipped(element: *runtime.Instance, style: *const ComputedStyle) bool {
    // Q47 merge wiring: row118 e72b8c09 supplies CSS Contain 2 §4's
    // applicability check, including the originating element's own text.
    return @import("content_visibility.zig").contentsSkipped(element, style);
}

/// DOM "assign slottables" changed `slot`'s assigned nodes: every cached
/// style of its document is resolved again (a slotted element inherits
/// from its slot).
pub fn slotAssignmentChanged(slot: *NodeBase, old: []const slot_helpers.NodeRef, new: []const slot_helpers.NodeRef) void {
    const instance = instanceOf(slot) orelse return;
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return;
    const engine = hooks.engineOf(document) orelse return;
    if (slot.getNodeDocument()) |base| for ([_][]const slot_helpers.NodeRef{ old, new }) |list| {
        for (list) |ref| designations.slotMoved(base, slot, ref.get() orelse continue);
    };
    if (engine.resourceState()) |resources| {
        resources.slotChanged(slot);
        for ([_][]const slot_helpers.NodeRef{ old, new }) |list| for (list) |ref| resources.placed(ref.get() orelse continue);
    }
    // The nodes whose slot changed, and the slot (invalidation.
    // slotAssignmentChanged): Blink's SlotAssignment::RecalcAssignment marks
    // each slottable whose assigned slot changed through
    // Node::FlatTreeParentChanged, not the document (GitHub #119, [ruling
    // load119-26]). A dir=auto slot's direction reads its assigned nodes'
    // text, which reaches its flat-tree descendants' :dir(): every cached
    // style is keyed again, as is any change the invalidation cannot make.
    if (!isAutoDirection(instance) and invalidation.slotAssignmentChanged(slot, old, new)) return engine.stateChangeHandled(document);
    engine.moveSlotVersion();
    engine.askForUpdate(document);
}

/// `host`, which has children, was given a shadow root: they are in no flat tree any more until a slot has them, and have no style. Each keeps the one it had,
/// which the way up from it does not come to (`readStyleIn`); but a read that was proven goes no such way (`provenRead`), so that every proof ends here
/// (GitHub #1425). Blink takes their boxes away and marks the host (Element::AttachShadowRootInternal, Element::DetachLayoutTree), Gecko destroys their frames
/// (Element::AttachShadowWithoutNameChecks, DestroyFramesForAndRestyle).
pub fn shadowRootAttached(host: *NodeBase) void {
    const document = host.getNodeDocument() orelse return;
    const engine = invalidation.engineOfNode(document) orelse return;
    engine.stateChangeHandled(document.instance());
}

/// `slotAssignmentChanged` for a caller that knows the slot's document, and of each node that it came to the slot or went from
/// it: the document is asked once, and each node is told by itself (`moved`), with no list made of them. What both forms
/// invalidate is the same (tests/html/ins653_slot_styles_test.zig).
pub const SlotChange = struct {
    engine: *StyleEngine,
    document: *NodeBase,
    slot: *NodeBase,
    /// The invalidation cannot make the change: every cached style is keyed again.
    whole: bool,

    /// `document`: the node document of `slot`. Null where it has no style engine.
    pub fn begin(slot: *NodeBase, document: *NodeBase) ?SlotChange {
        const engine = invalidation.engineOfNode(document) orelse return null;
        if (engine.resourceState()) |resources| resources.slotChanged(slot);
        const auto = element_data.mayHaveNamed(slot, &dir_attribute) and isAutoDirection(instanceOf(slot) orelse return null);
        return .{ .engine = engine, .document = document, .slot = slot, .whole = auto or !invalidation.slotChanged(slot, document) };
    }

    pub fn moved(self: *SlotChange, node: *NodeBase) void {
        designations.slotMoved(self.document, self.slot, node);
        if (self.engine.resourceState()) |resources| resources.placed(node);
        if (!self.whole and !invalidation.slottedMoved(node, self.document)) self.whole = true;
    }

    /// Every node is told.
    pub fn end(self: *const SlotChange) void {
        const document = self.document.instance();
        if (!self.whole) return self.engine.stateChangeHandled(document);
        self.engine.moveSlotVersion();
        self.engine.askForUpdate(document);
    }
};

const dir_attribute: @import("../attribute_names.zig").NameSet = .of(&.{"dir"});

/// Whether `element`'s dir attribute is in the auto state (HTML 3.2.6.4).
fn isAutoDirection(element: *runtime.Instance) bool {
    const data = element_data.of(element) orelse return true;
    const dir = data.findValue(null, "dir") orelse return false;
    return std.ascii.eqlIgnoreCase(dir, "auto");
}

/// The engine of `document`, for the owners' registration.
pub fn engineOf(document: *runtime.Instance) ?*StyleEngine {
    return hooks.engineOf(document);
}

/// CSSOM 6.2 "document or shadow root CSS style sheets" of `scope` - a
/// Document or a ShadowRoot - appended to `out`: the CSS style sheets
/// associated with it, in tree order (style and link elements whose root is
/// `scope` and that have a sheet - disabled ones and ones whose media does
/// not match included). Borrowed: valid until the sheets next change.
/// (Crane has no style sheets from HTTP Link headers.)
pub fn scopeSheets(scope: *runtime.Instance, out: *std.ArrayList(*SheetRecord), allocator: Allocator) Error!void {
    const scope_node = instance_bridge.getNodeBase(scope) orelse return;
    const document = if (scope_node.node_type == NodeBase.DOCUMENT_NODE) scope else ((interfaces.Node.get_ownerDocument(scope) catch null) orelse return);
    const engine = hooks.engineOf(document) orelse return;
    engine.orderOwners();
    for (engine.owners.items) |o| if (o.root == scope_node and o.connected() != null) try out.append(allocator, o.record);
}

/// CSS Font Loading 3 §4.2: discover CSS-connected faces from the same
/// active sheets that drive style. Imports precede their importing sheet;
/// adopted sheets and each shadow scope retain the engine's existing order.
/// `callback.visit(rule, root)` receives BORROWED pointers and must not
/// mutate styles, sheets or rules. A rule kept beyond this call takes ref().
/// The root labels declarations; this function makes no font lookup choice.
pub fn visitFontRules(document: *runtime.Instance, callback: anytype) !void {
    const engine = hooks.engineOf(document) orelse return;
    const active = try engine.ensureActive(document);
    try visitFontSheets(engine, document, active, active.sheets.items, document, callback);
    var trees = try active.scopesWith(engine.allocator, .fonts);
    defer trees.deinit(engine.allocator);
    for (trees.items) |scope| {
        const root = instanceOf(scope.ref.node) orelse continue;
        try visitFontSheets(engine, document, active, scope.sheets.items, root, callback);
    }
}

/// `visit(context, rule, layer)` for each @font-feature-values and @font-palette-values rule of the document's sheets that holds, in their order, and how strong its cascade layer is. (Of a shadow tree's: APPROXIMATION, none.)
pub fn visitFeatureValues(document: *runtime.Instance, context: *anyopaque, visit: *const fn (context: *anyopaque, rule: *style_rules.Rule, layer: u16) void) anyerror!void {
    const engine = hooks.engineOf(document) orelse return;
    const active = try engine.ensureActive(document);
    for (active.sheets.items) |*sheet| for (sheet.contents.feature_rules.items) |entry| {
        if (sheet.contents.conditionHolds(entry.condition, &active.media)) visit(context, entry.rule, if (entry.layer) |own| sheet.layer_order[own] else sheet.import_layer orelse css.cascade.unlayered);
    };
}

/// `visit(context, rule)` for each @page rule of the document's sheets that holds, in their order. (APPROXIMATION: none of a shadow tree.)
pub fn visitPageRules(document: *runtime.Instance, context: anytype, comptime visit: fn (context: @TypeOf(context), rule: *style_rules.Rule, layer: u16) Error!void) Error!void {
    const engine = hooks.engineOf(document) orelse return;
    const active = try engine.ensureActive(document);
    for (active.sheets.items) |sheet| for (sheet.contents.page_rules.items) |entry| {
        if (sheet.contents.conditionHolds(entry.condition, &active.media)) try visit(context, entry.rule, if (entry.layer) |own| sheet.layer_order[own] else sheet.import_layer orelse css.cascade.unlayered);
    };
}

/// Whether some sheet of the document has a rule for a font.
pub fn hasFontRules(document: *runtime.Instance) bool {
    const Found = struct {
        any: bool = false,

        pub fn visit(self: *@This(), _: *style_rules.Rule, _: *runtime.Instance) !void {
            self.any = true;
        }
    };
    var found: Found = .{};
    visitFontRules(document, &found) catch return false;
    return found.any;
}

/// What `visitFontRules` visits is the same for as long as this is: every build of the active sheets, which are built here if
/// they are not, moves it after which they may be others (`StyleEngine.faceRulesEpoch`).
pub fn fontRulesVersion(document: *runtime.Instance) Error!u64 {
    const engine = hooks.engineOf(document) orelse return 0;
    _ = try engine.ensureActive(document);
    return engine.faceRulesEpoch();
}

fn visitFontSheets(engine: *StyleEngine, document: *runtime.Instance, active: *Active, sheets: []const ActiveSheet, root: *runtime.Instance, callback: anytype) !void {
    const generation = engine.generation;
    const sheets_version = engine.sheets_version;
    const tree_version = if (builtin.mode == .debug) refcount.treeVersion(document) else null;
    var in_order: std.ArrayList(LayeredRule) = .empty;
    defer in_order.deinit(engine.allocator);
    try rulesByLayer(engine.allocator, sheets, .font_rules, &active.media, &in_order);
    for (in_order.items) |entry| {
        try callback.visit(entry.rule, root);
        if (builtin.mode == .debug) {
            // Check before reading the next borrowed index entry: a callback
            // that edits/rebuilds a sheet could otherwise invalidate it.
            std.debug.assert(engine.generation == generation and engine.sheets_version == sheets_version);
            std.debug.assert(refcount.treeVersion(document) == tree_version);
            std.debug.assert(active.contentsCurrent());
        }
    }
}

/// `document`, which no window shows and nobody has read a style of, is for paper of `size` (what is printed in the margins of a sheet: html.print_margins): its media queries and its lengths of
/// the viewport are of that.
/// It has the fonts of `page`, which stays as it is for as long as `document` is asked for a style.
pub fn setPaper(document: *runtime.Instance, size: @import("platform").Size, page: *runtime.Instance) Error!void {
    const engine = hooks.engineOf(document) orelse return;
    (try engine.ensureRare()).paper = .{ .size = size, .page = page };
}

/// `document`, which no window shows, is a drawing in a picture of `page`'s that has HTML in it, and is laid out as a page of `size` for that (dom.box_paint `DrawingFile`). Its fonts are its own.
pub fn setPicture(document: *runtime.Instance, size: @import("platform").Size, page: *runtime.Instance) Error!void {
    const engine = hooks.engineOf(document) orelse return;
    (try engine.ensureRare()).paper = .{ .size = size, .page = page, .is_printed = false };
}

/// `document`, which no window shows, is a drawing in a picture that is as large as `size` now, on a page or a part of one that is dark or is not: its lengths of the viewport and its media queries are of that
/// (Media Queries 5 11.5: `prefers-color-scheme` of an SVG image is the used color scheme of the element that shows it).
pub fn setDrawing(document: *runtime.Instance, size: @import("platform").Size, is_dark: bool, page: *runtime.Instance) Error!void {
    const engine = hooks.engineOf(document) orelse return;
    const paper = &(try engine.ensureRare()).paper;
    if (paper.*) |*own| {
        if (!own.is_laid_out) own.size = size;
        own.is_dark = is_dark;
    } else paper.* = .{ .size = size, .page = page, .is_printed = false, .is_laid_out = false, .is_dark = is_dark };
}

pub const Paper = struct {
    size: @import("platform").Size,
    page: *runtime.Instance,
    is_printed: bool = true,
    /// It has boxes, as a page has.
    is_laid_out: bool = true,
    is_dark: bool = false,
};

/// Whether `document` is for paper (`setPaper`).
pub fn isPrinted(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    return ((engine.rare orelse return false).paper orelse return false).is_printed;
}

/// Whether all of `document` is to be seen that it shows, wherever that is: it is printed now (html.page_print), or for paper or a picture that no window shows (`paperOf`).
pub fn isSeenWhole(document: *runtime.Instance) bool {
    if (paperOf(document) != null) return true;
    return (navigableOf(document) orelse return false).getTop().printing != null;
}

/// Whether `document` is the page itself that is printed now, and not in a frame of it, which is as far scrolled on paper as on the screen.
fn isOnSheets(document: *runtime.Instance) bool {
    return (navigableOf(document) orelse return false).printing != null;
}

fn navigableOf(document: *runtime.Instance) ?*@import("../browser_state.zig").BrowsingContext {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return null;
    return @import("../browser_state.zig").browsingContextOf(window);
}

/// How large the page is that `document` is laid out as, which no window shows; null for any other.
pub fn paperOf(document: *runtime.Instance) ?@import("platform").Size {
    const paper = placeOf(document) orelse return null;
    return if (paper.is_laid_out) paper.size else null;
}

/// Where `document` is shown that no window shows, on paper or in a picture; null for any other.
pub fn placeOf(document: *runtime.Instance) ?Paper {
    const engine = hooks.engineOf(document) orelse return null;
    return (engine.rare orelse return null).paper;
}

/// CSSOM View 4.2 "evaluate media queries and report changes" for
/// `document` (HTML update the rendering, step "for each doc of docs,
/// evaluate media queries and report changes for doc"): "For each
/// MediaQueryList object target that has doc as its document, in the order
/// they were created, oldest first", the list reports its own change
/// (`hooks.reportMediaQueryList`: it fires `change` if its matches state
/// changed since the last time). A listener can make or drop lists, so the
/// lists are taken first, and each is checked to be live before it runs.
pub fn reportMediaQueryChanges(document: *runtime.Instance) void {
    const engine = hooks.engineOf(document) orelse return;
    const rare = engine.rare orelse return;
    if (rare.media_query_lists.isEmpty()) return;
    // Nobody updates the rendering of a frame that has no box, and its lists hear
    // of nothing until it has one (Chrome and Firefox).
    if (!documentHasBoxes(document)) return;
    const lists = engine.allocator.alloc(Owner, rare.media_query_lists.count()) catch return;
    defer engine.allocator.free(lists);
    var taken = rare.media_query_lists.unlistedWalk();
    for (lists) |*entry| {
        const list = taken.nextEntry().?;
        entry.* = .{ .element = list, .generation = runtime.SlabAllocator.generationOf(list) };
    }
    for (lists) |entry| {
        if (!entry.live()) continue;
        hooks.reportMediaQueryList(entry.element);
    }
}

test "layer order: first declaration, nested within the parent, children before the parent's own" {
    var tree = LayerTree.init(std.testing.allocator);
    defer tree.deinit();
    // (`reset.type`, `reset`, and then `framework.theme`, whose own name comes first.)
    const layers = [_]sheet_mod.Layer{ .{ .parent = .none, .name = "reset" }, .{ .parent = .of(0), .name = "type" }, .{ .parent = .none, .name = "framework" }, .{ .parent = .of(2), .name = "theme" } };
    var found: [layers.len]?u32 = @splat(null);
    const type_layer = try tree.declareIn(null, &layers, &found, 1);
    const reset = try tree.declareIn(null, &layers, &found, 0);
    const theme = try tree.declareIn(null, &layers, &found, 3);
    const framework = found[2].?;
    try std.testing.expectEqual(reset, try tree.declare(null, "reset"));
    tree.order();
    try std.testing.expectEqual(@as(u16, 0), tree.nodes.items[type_layer].rank);
    try std.testing.expectEqual(@as(u16, 1), tree.nodes.items[reset].rank);
    try std.testing.expectEqual(@as(u16, 2), tree.nodes.items[theme].rank);
    try std.testing.expectEqual(@as(u16, 3), tree.nodes.items[framework].rank);
}

test "layer order: a name is one layer in every sheet, and a layer without one is its sheet's" {
    var tree = LayerTree.init(std.testing.allocator);
    defer tree.deinit();
    const first = try tree.declare(null, "");
    const inside = try tree.declare(first, "theme");
    const named = try tree.declare(null, "x");
    const second = try tree.declare(null, "");
    try std.testing.expectEqual(named, try tree.declare(null, "x"));
    try std.testing.expectEqual(inside, try tree.declare(first, "theme"));
    try std.testing.expect(second != first and inside != try tree.declare(second, "theme"));
    tree.order();
    const rank = tree.nodes.items;
    try std.testing.expect(rank[inside].rank < rank[first].rank and rank[first].rank < rank[named].rank and rank[named].rank < rank[second].rank);
}
