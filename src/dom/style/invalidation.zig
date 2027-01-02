//! Style invalidation for an attribute, child-list or text change: which
//! cached styles one change can make stale, instead of all of them.
//!
//! Every cached style is keyed on its document's DOM tree version
//! (element_style.Key), which every mutation moves, so one class change made
//! every style of the document stale - and the next geometry read, HTML
//! update the rendering 16.2.1's "recalculate styles" (engine.updateStyleForRead),
//! resolved every element and its ::before and ::after again (GitHub #131).
//! The browsers invalidate by the change: Blink's StyleEngine::
//! ClassChangedForElement, IdChangedForElement and AttributeChangedForElement
//! (core/css/style_engine.cc) collect the invalidation sets RuleInvalidationData
//! keeps for the changed class, id or attribute name and schedule them on the
//! element; WebKit's Style::ClassChangeInvalidation (style/
//! ClassChangeInvalidation.cpp) and its id and attribute siblings invalidate
//! by each name's MatchElement relation, which RuleFeatureSet computes per
//! compound selector (style/RuleFeature.cpp, computeNextRelation and
//! computeSubSelectorMatchElement): Subject, Parent and Ancestor; a
//! direct or indirect sibling; AnySibling for :nth-child(of S); a :has()
//! relation. Both mark the dirty elements and their ancestors (WebKit
//! Node::invalidateStyle -> markAncestorsForInvalidatedStyle), and the
//! next update walks only the marked paths (WebKit Document::updateStyleIfNeeded
//! returns when !needsStyleRecalc(); Blink's Document::
//! UpdateStyleAndLayoutTreeForElement when NeedsLayoutTreeUpdateForNode is
//! false, core/dom/document.cc).
//!
//! Crane's relations, from those (`Relation`):
//! - the element itself: always. A resolution of an element moves its
//!   serial, so each flat-tree descendant - whose cached style names its
//!   parent's serial - resolves again when next read, and so do its
//!   pseudo-elements: WebKit's Subject, Parent and Ancestor in one, and
//!   attr() (Blink's HasAttributeDependentStyle) with them.
//! - its next element sibling, when a selector reaches the name through a
//!   lone `+` (WebKit DirectSibling, and AncestorSibling through `+`);
//! - its following element siblings, through `~` or a chain of sibling
//!   combinators (IndirectSibling, AncestorSibling);
//! - all its element siblings, through :nth-child(An+B of S) (AnySibling);
//! - the :has() anchors on its path, when a :has() argument names it
//!   (`in_has`, `walkHasAnchors`, below);
//! - the whole document - the tree version's move stands, as before - when
//!   a selector reaches the name inside an @scope boundary, or in a :has()
//!   argument with a complex :is()/:where()/:not()/:nth-child(of S), which
//!   can match above its anchor (`unbounded`), and for any attribute but
//!   class, id, style, data-* and
//!   aria-*, whose effects on matching are not all in selectors (a
//!   pseudo-class an attribute sets - :disabled, :checked, :link, :dir(),
//!   :lang() - or a presentational hint: Blink's per-element
//!   PseudoStateChanged and IsPresentationAttribute paths). A safe default:
//!   an allowlist.
//!
//! What the change did not invalidate keeps its cached style: the change
//! is HANDLED, and the document's style tree version - its DOM tree version
//! less the changes handled (StyleEngine.styleTreeVersion) - does not move.
//!
//! THE DEFAULT IS DOCUMENT-WIDE. Every check here that is not sure - an
//! attribute off the allowlist, a namespaced one, a name a selector reaches
//! in a way not modelled, a selector it cannot read, an ancestor with no
//! style state to mark, a change made while a style resolves, an element of
//! a use element's shadow tree, a realm whose style serials are not
//! counted (no animation registry) - and every change with nothing to gain (an
//! element out of the document, a document whose style was never read)
//! returns without handling the change, and
//! the tree version's move makes every style of the document stale, as it
//! did before this file.
//!
//! Child-list and text changes (queue 211, `childListChanged`,
//! `characterDataChanged`): one call per tree version move, beside each
//! link and unlink (dom.mutation) and each replace data (CharacterData),
//! as Blink's Element::ChildrenChanged runs CheckForEmptyStyleChange and
//! ContainerNode::CheckForSiblingStyleChanges, and WebKit's
//! Style::ChildChangeInvalidation its checkForSiblingStyleChanges. Their
//! flags - which children's matches read their position, their earlier
//! siblings, an element's emptiness - style matching records on the
//! elements (ElementStyle.Structure, selector_matching.recordStructure:
//! Blink's dynamic restyle flags). The same default: what reaches a style
//! outside the selectors' tree reads leaves the change to the whole
//! document: a base element, a meta element that names the language or the
//! color schemes, the document element, its head and body (`reachesDocument`),
//! a text that a slot of the host's shadow tree takes its direction from
//! (`textReaders`). Moves (DOM "move") and adoption never reach here: their
//! tree version moves stand.
//!
//! What HTML asks of other elements for the state of one - a form's
//! validity, its default button, a radio button's group, a disabled
//! fieldset's legend, a select's options - is in form_invalidation.zig
//! (GitHub #1408).
//!
//! :has() (queue 219): style matching records each element whose :has() it
//! evaluated (its anchor) and, for a `+` or `~` argument, the anchor's
//! parent (ElementStyle.Structure.has_anchor and sibling_has_anchors: Blink's
//! AffectedBySubjectHas/AffectedByNonSubjectHas and SiblingsAffectedByHas
//! flags, set in SelectorChecker::CheckPseudoHas, core/css/
//! selector_checker.cc). A change an argument can see - a class, id or
//! attribute it names changed, an element it names or any element (an
//! argument reading positions or matching any element) inserted or removed
//! - walks up from the change for anchors: every ancestor, and the earlier
//! siblings at each level whose parent has `+`/`~` anchors (WebKit's
//! Invalidator::invalidateStyleWithMatchElement :has() walks, Source/
//! WebCore/style/StyleInvalidator.cpp; Blink's StyleEngine::
//! InvalidateAncestorsOrSiblingsAffectedByHas, core/css/style_engine.cc),
//! invalidating each anchor by how the compounds holding :has() relate to
//! their subjects. Read at chromium main 909e76b78e91 and
//! 91009201191a, WebKit main 4109168d6af9 and c26fd40a5545.
//!
//! All of that is known for each argument of :has() apart (`Argument`,
//! GitHub #1929): which elements it is asked of, what the rules are for that
//! ask, and how far from an anchor it looks. While it was one thing for the
//! page, a name in the argument of one rule had the anchors of all others
//! styled again, and what those rules are for: on a news page, whose sheets
//! have 318 such selectors with 56 arguments, any insertion the whole page.
//! WebKit has the rules of each name by themselves, and asks an anchor
//! whether one of them is for it (RuleFeatureSet's invalidation rule sets,
//! Invalidator::invalidateStyleWithMatchElement); Gecko has each argument
//! that a name is in, with the selector around it (servo/components/style/
//! invalidation/element/relative_selector.rs, its invalidation map). Blink
//! has one invalidation set for all of a document's :has()
//! (StyleEngine::InvalidateElementAffectedByHas).
//!
//! Read at chromium main 91009201191a and WebKit main c26fd40a5545
//! (2026-12-04), and for the child-list and text changes chromium main
//! 909e76b78e91 and WebKit main 4109168d6af9 (2026-12-05); the algorithm
//! only, no code.

const std = @import("std");
const builtin = @import("builtin");
const work_counts = @import("../work_counts.zig");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const selector = @import("selector");
const NodeBase = @import("../node_base.zig").NodeBase;
const instance_bridge = @import("../instance_bridge.zig");
const element_data = @import("../element_data.zig");
const details_contents = @import("../details_contents.zig");
const attribute_names = @import("../attribute_names.zig");
const attribute_values = @import("../attribute_values.zig");
const invariant = @import("invariant");
const dropping = @import("dropping");
const NameId = attribute_names.NameId;
const NameSet = attribute_names.NameSet;
const ValueId = attribute_values.ValueId;
const slot_helpers = @import("../slot_helpers.zig");
const refcount = @import("../refcount.zig");
const isContent = @import("../selector_matching.zig").isContent;
const element_style = @import("element_style.zig");
const hooks = @import("hooks.zig");
const sheet_mod = @import("sheet.zig");
const painted = @import("painted.zig");
const engine_mod = @import("engine.zig");
const generated_text = @import("generated_text.zig");
const form_invalidation = @import("form_invalidation.zig");
const margin_quirks = @import("margin_quirks.zig");
const layout_source = @import("../layout_source.zig");

/// How often a change asked the invalidation about a name or a value as text: an element's or an attribute's name compared,
/// a class or an ID looked up by its bytes. A Browser's count, which a Debug build keeps (runtime.BrowserScope) and no other.
pub const TextQuestions = struct {
    asked: if (counts_texts) u64 else void = if (counts_texts) 0 else {},

    const counts_texts = builtin.mode == .debug;

    pub fn init(_: Allocator) TextQuestions {
        return .{};
    }

    pub fn deinit(_: *TextQuestions) void {}

    inline fn count(scope: *runtime.BrowserScope) void {
        if (comptime counts_texts) (scope.of(TextQuestions) catch return).asked += 1;
    }

    /// `scope`'s count so far; 0 outside Debug.
    pub fn read(scope: *runtime.BrowserScope) u64 {
        if (comptime !counts_texts) return 0;
        return if (scope.existing(TextQuestions)) |self| self.asked else 0;
    }
};

/// Whether this build asks by text as well, what a change asks by the numbers of names and values, and fails where the two
/// differ: Debug, the unit tests and the bug-finding runner. `TextQuestions` leaves those questions out.
const audits = builtin.mode == .debug;

/// Which elements besides the changed one a name's selectors can reach.
pub const Relation = packed struct(u8) {
    next_sibling: bool = false,
    following_siblings: bool = false,
    any_siblings: bool = false,
    /// Not modelled: every style of the document is stale.
    document: bool = false,
    /// A compound left of a descendant or child combinator, or a :host()
    /// argument, names it: the element's descendants match on it (WebKit's
    /// Parent and Ancestor relations), so their caches cannot outlive its
    /// change even when its own style is unchanged.
    ancestor: bool = false,
    /// A :has() argument names it (`Features.argument_names` says which): the
    /// :has() anchors on the change's path
    /// (`walkHasAnchors`) may match differently (Blink's
    /// RuleInvalidationData::NeedsHasInvalidationForClass and its id,
    /// attribute and tag siblings; WebKit's hasPseudoClassInvalidationRuleSets).
    in_has: bool = false,
    /// The sibling compound it reaches is in an ancestor position: the
    /// siblings' descendants match on it too (`:nth-child(2 of .x) .y`,
    /// `.x + .b .c`), so the siblings never keep their subtrees' caches.
    /// Without it, a sibling's change is its own (Blink's sibling
    /// invalidation set with no descendant part).
    sibling_subtree: bool = false,
    _: u1 = 0,

    /// Whether the name reaches nothing but the element itself as a subject
    /// (and, through inheritance, its descendants): the condition for an
    /// invalidated element to keep its serial ([ruling stylerecalc1-2]).
    fn subjectOnly(self: Relation) bool {
        return !(self.ancestor or self.next_sibling or self.following_siblings or self.any_siblings or self.document);
    }

    fn merge(a: Relation, b: Relation) Relation {
        return @bitCast(@as(u8, @bitCast(a)) | @as(u8, @bitCast(b)));
    }
};

/// One rule's subject compound: keys (`Kind` and name) one of which every
/// element it matches carries - an id, a class, an attribute name or a
/// local name; or, when it names none, one of each argument's of an :is()
/// or :where() in it whose every argument's subject compound has one
/// (Blink's ExtractInvalidationSetFeaturesFromSelectorList: NarrowToFeatures
/// when all_sub_selectors_have_features); or, for a :link, the names of the
/// elements that can be one - or `whole` when there are none.
const Subject = union(enum) { whole, keys: SubjectKeys };

const SubjectKeys = struct {
    items: [capacity][]const u8 = undefined,
    len: u8 = 0,

    const capacity = 8;

    fn add(self: *SubjectKeys, key: []const u8) bool {
        for (self.items[0..self.len]) |known| if (known.ptr == key.ptr) return true;
        if (self.len == capacity) return false;
        self.items[self.len] = key;
        self.len += 1;
        return true;
    }
};

/// A descendant invalidation set (Blink's DescendantInvalidationSet): the
/// subject features (`Subject`) of the rules that name something in
/// an ancestor position, one of which each element those rules can style
/// carries - or `whole`, when some rule's subject names none.
pub const Subjects = struct {
    whole: bool = false,
    /// Interned in `Features.subject_keys`.
    keys: std.StringHashMapUnmanaged(void) = .empty,
    /// The kinds of the keys (`Probe`).
    kinds: Kinds = .{},
    /// The roots whose descendants this set walked since any style was
    /// last resolved, and no walked root left the tree since (`WalkMemo`),
    /// as addresses that are compared, never followed: a change of the same
    /// name on the same root then walks once while nothing consumes what the
    /// walk marked, as Blink schedules its invalidation sets and walks them
    /// once at the next update (core/css/invalidation/
    /// pending_invalidations.cc, PendingInvalidations::
    /// ScheduleInvalidationSetsForNode, applied by StyleInvalidator::
    /// Invalidate). Bounded: past it, every change walks.
    walked_memo: WalkMemo = .{},
    walked_len: u8 = 0,
    walked: [walked_capacity]usize = undefined,

    const walked_capacity = 8;

    /// The same keys, with no walk made.
    fn copy(self: *const Subjects, allocator: Allocator) Allocator.Error!Subjects {
        return .{ .whole = self.whole, .keys = try self.keys.clone(allocator), .kinds = self.kinds };
    }

    fn hasWalked(self: *const Subjects, memo: WalkMemo, root: usize) bool {
        if (!memo.usable() or !self.walked_memo.eql(memo)) return false;
        for (self.walked[0..self.walked_len]) |known| if (known == root) return true;
        return false;
    }

    fn noteWalked(self: *Subjects, memo: WalkMemo, root: usize) void {
        if (!memo.usable()) return;
        if (!self.walked_memo.eql(memo)) {
            self.walked_memo = memo;
            self.walked_len = 0;
        }
        if (self.walked_len == walked_capacity) return;
        self.walked[self.walked_len] = root;
        self.walked_len += 1;
    }
};

/// When a walk memo stands (`Subjects.walked`): the last serial a style of
/// the document's event loop took (effect_stack.nextStyleSerial, a u64
/// counter every resolution moves and none reuses), so a memo dies with the
/// first style resolved after its walk - an update, or a read of anything
/// under its root, resolves its root first and may consume what the walk
/// marked; and the removal epoch (`Features.walk_epoch`), so it dies before
/// a walked root can be freed and its address reused. A serial of 0 (no
/// event loop) makes no memo.
pub const WalkMemo = struct {
    epoch: u64 = 0,
    serial: u64 = 0,

    pub fn eql(a: WalkMemo, b: WalkMemo) bool {
        return a.epoch == b.epoch and a.serial == b.serial;
    }

    pub fn usable(self: WalkMemo) bool {
        return self.serial != 0;
    }
};

/// The kind of a name a selector matches on.
const Kind = enum(u8) {
    class = 'c',
    id = 'i',
    attribute = 'a',
    /// A type selector's local name (a descendant set's subject feature).
    tag = 't',
};

/// Which kinds of key a descendant set holds: a walk reads only those of an
/// element (`Probe`).
const Kinds = packed struct(u8) {
    class: bool = false,
    id: bool = false,
    attribute: bool = false,
    tag: bool = false,
    _: u4 = 0,

    /// `key`'s kind, its first byte (`keyOf`); a byte no kind has reads as
    /// every kind.
    fn include(self: *Kinds, key: []const u8) void {
        const kind = std.enums.fromInt(Kind, key[0]) orelse {
            self.* = .{ .class = true, .id = true, .attribute = true, .tag = true };
            return;
        };
        switch (kind) {
            .class => self.class = true,
            .id => self.id = true,
            .attribute => self.attribute = true,
            .tag => self.tag = true,
        }
    }

    fn merge(self: Kinds, other: Kinds) Kinds {
        return @bitCast(@as(u8, @bitCast(self)) | @as(u8, @bitCast(other)));
    }
};

/// The names that some rule's subject compound names, as a filter: whether a
/// name may be one of them, which it is sometimes said of one that is none -
/// the element's own style is then made again, as it was for every name
/// before. A sheet names thousands of classes so, and a change asks of one:
/// Blink keeps a filter for the same names (RuleInvalidationData,
/// names_with_self_invalidation, core/css/invalidation/
/// rule_invalidation_data.h; read for the design).
const OwnNames = struct {
    words: [256]u64 = @splat(0),
    /// What the filter said of the names and the values that changed last, by
    /// their numbers: a page changes the same few classes, IDs and attributes
    /// again and again, and asks at each change.
    answers: [64]Answer = @splat(.{}),
    /// A name brought a bit that was not there (`Features.extend`).
    grew: bool = false,

    const Bits = [2]u14;

    const Answer = struct {
        /// The kind and the number (`Numbers.keyFor`); 0 for none.
        key: u64 = 0,
        /// The count of the table that gave the number, which moves when the
        /// number may become another's.
        stamp: u64 = 0,
        may_have: bool = false,
    };

    /// The two bits of `name`, whose letters may be of any case.
    fn bitsOf(kind: Kind, name: []const u8) Bits {
        var hash: u64 = @as(u64, name.len) << 8 | @backingInt(kind);
        var at: usize = 0;
        while (at + 8 <= name.len) : (at += 8) hash = mixed(hash, std.mem.readInt(u64, name[at..][0..8], .little));
        if (at != name.len) hash = mixed(hash, if (name.len >= 8)
            std.mem.readInt(u64, name[name.len - 8 ..][0..8], .little)
        else if (name.len >= 4)
            @as(u64, std.mem.readInt(u32, name[0..4], .little)) << 32 | std.mem.readInt(u32, name[name.len - 4 ..][0..4], .little)
        else
            @as(u64, name[0]) << 16 | @as(u64, name[name.len / 2]) << 8 | name[name.len - 1]);
        hash = mixed(hash, 0);
        return .{ @truncate(hash >> 50), @truncate(hash >> 36) };
    }

    /// `hash` with eight more bytes, their ASCII letters in lower case.
    inline fn mixed(hash: u64, bytes: u64) u64 {
        const each: u64 = 0x0101_0101_0101_0101;
        const low = bytes & 0x7F * each;
        const upper = ~bytes & ((low +% (0x80 - 'A') * each) ^ (low +% (0x7F - 'Z') * each)) & 0x80 * each;
        const product = (hash ^ (bytes | upper >> 2)) *% 0x9E37_79B9_7F4A_7C15;
        return product ^ product >> 32;
    }

    fn add(self: *OwnNames, kind: Kind, name: []const u8) void {
        for (bitsOf(kind, name)) |bit| {
            const word = &self.words[bit >> 6];
            const mask = @as(u64, 1) << @as(u6, @truncate(bit));
            if (word.* & mask != 0) continue;
            word.* |= mask;
            self.grew = true;
        }
    }

    inline fn has(self: *const OwnNames, bits: Bits) bool {
        for (bits) |bit| if (self.words[bit >> 6] >> @as(u6, @truncate(bit)) & 1 == 0) return false;
        return true;
    }

    fn mayHave(self: *const OwnNames, kind: Kind, name: []const u8) bool {
        return self.has(bitsOf(kind, name));
    }

    /// What was said of `key` when its table's count was `stamp`; null for one that is to be asked by its text, and kept.
    inline fn said(self: *const OwnNames, key: u64, stamp: u64) ?bool {
        const kept = &self.answers[key % self.answers.len];
        return if (kept.key == key and kept.stamp == stamp) kept.may_have else null;
    }

    fn keep(self: *OwnNames, key: u64, stamp: u64, may_have: bool) void {
        self.answers[key % self.answers.len] = .{ .key = key, .stamp = stamp, .may_have = may_have };
    }
};

/// Two features, or parts of them, say the same: what is in no map's order and at no address of its own. (`fresh` and its kin say how they were made.)
fn expectSame(a: anytype, b: @TypeOf(a)) !void {
    @setEvalBranchQuota(100_000);
    const T = @TypeOf(a.*);
    // hasdecl: the parts of Features, of which std's hash maps declare it pub; the parts of ours that are no map have no such name
    if (comptime @typeInfo(T) == .@"struct" and @hasDecl(T, "keyIterator")) {
        try std.testing.expectEqual(a.count(), b.count());
        var it = a.iterator();
        while (it.next()) |entry| {
            const other = b.getPtr(entry.key_ptr.*) orelse {
                std.debug.print("only one has {s}\n", .{entry.key_ptr.*});
                return error.TestUnexpectedResult;
            };
            if (@sizeOf(@TypeOf(other.*)) != 0) try expectSame(entry.value_ptr, other);
        }
        return;
    }
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (@hasField(T, "items") and @hasField(T, "capacity")) {
                try std.testing.expectEqual(a.items.len, b.items.len);
                for (a.items, b.items) |*one, *other| try expectSame(one, other);
                return;
            }
            if (info.layout == .@"packed") return std.testing.expectEqual(a.*, b.*);
            inline for (info.field_names) |name| {
                // What says where the keys are, and what is written by a change alone.
                if (comptime std.mem.indexOf(u8, " allocator borrowed fresh grew answers extended walk_epoch walked walked_memo memo_roots memo_roots_memo numbers changed subject rule around forms ", " " ++ name ++ " ") != null) continue;
                try expectSame(&@field(a, name), &@field(b, name));
            }
        },
        .array => for (a, b) |*one, *other| try expectSame(one, other),
        .pointer => |info| if (info.size == .one) try expectSame(a.*, b.*) else try std.testing.expectEqual(a.*, b.*),
        else => try std.testing.expectEqual(a.*, b.*),
    }
}

const author_css =
    \\.menu:has(> .open) a + b { color: red } a:hover .tip, #x ~ .y:nth-child(2 of .z) { width: 1px } :host(:has(.a)) .b { top: 0 }
    \\p:first-child .q, input:invalid + em { display: block } @media print { .paper .ink { color: blue } } nav [data-open] ::before { content: "x" }
;

test "a document's features that begin as the user agent's are those that are made from all the sheets" {
    const allocator = std.testing.allocator;
    const ua_sheet = @import("ua_sheet.zig");
    const sheets = try ua_sheet.buildWith(allocator);
    defer ua_sheet.destroySheets(sheets);
    var asked: UserAgent = try .make(allocator, &sheets.all());
    defer asked.destroy();
    const author = try sheet_mod.Contents.parse(allocator, author_css, .{});
    defer author.destroy();
    for ([_]bool{ false, true }) |has_sheet| {
        var anew: Features = .{ .allocator = allocator };
        defer anew.deinit();
        for (sheets.all()) |contents| try anew.addRules(contents, .all);
        var begun: Features = try .begin(allocator, &asked);
        defer begun.deinit();
        try std.testing.expect(begun.names.count() >= 2 and begun.subject_keys.count() > 100 and begun.descendant_sets.count() >= 2);
        if (has_sheet) for ([_]*Features{ &anew, &begun }) |features| try features.addContents(author);
        try expectSame(&anew, &begun);
        // No key of the maps is the document's that the user agent's sheets have.
        if (!has_sheet) {
            var keys = begun.subject_keys.keyIterator();
            while (keys.next()) |key| try std.testing.expect(asked.features.subject_keys.getKey(key.*).?.ptr == key.ptr);
        }
    }
    // One document's sheet is in no other's, nor in what they begin as.
    var next: Features = try .begin(allocator, &asked);
    defer next.deinit();
    try std.testing.expect(next.names.get("c:menu") == null and asked.features.names.get("c:menu") == null);
}

test "a document's features begin with no memory for one of their maps: nothing is lost, and the user agent's are as they were" {
    const ua_sheet = @import("ua_sheet.zig");
    const sheets = try ua_sheet.buildWith(std.testing.allocator);
    defer ua_sheet.destroySheets(sheets);
    var asked: UserAgent = try .make(std.testing.allocator, &sheets.all());
    defer asked.destroy();
    const Once = struct {
        fn begin(allocator: Allocator, from: *const UserAgent) !void {
            var features: Features = try .begin(allocator, from);
            features.deinit();
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Once.begin, .{&asked});
    var after: Features = try .begin(std.testing.allocator, &asked);
    defer after.deinit();
    try expectSame(&asked.features, &after);
}

test "a filter of names says yes of each name it was given, in any case, and no of nearly every other" {
    var names: OwnNames = .{};
    var buffer: [40]u8 = undefined;
    // Of two letters or a few, of about eight, of more, and with some past ASCII.
    const given = .{ "C{d}", "Card-{d}", "Card-of-the-Kind-Number-{d}", "\u{c9}T\u{c9}-{d}" };
    const lower = .{ "c{d}", "card-{d}", "card-of-the-kind-number-{d}", "\u{c9}t\u{c9}-{d}" };
    const others = .{ "r{d}", "row-{d}", "card-of-the-kind-letter-{d}", "\u{e8}t\u{c9}-{d}" };
    inline for (given) |form| for (0..250) |i| names.add(.class, try std.fmt.bufPrint(&buffer, form, .{i}));
    var wrong: usize = 0;
    inline for (given, lower, others) |form, low, other| for (0..250) |i| {
        try std.testing.expect(names.mayHave(.class, try std.fmt.bufPrint(&buffer, form, .{i})));
        try std.testing.expect(names.mayHave(.class, try std.fmt.bufPrint(&buffer, low, .{i})));
        if (names.mayHave(.class, try std.fmt.bufPrint(&buffer, other, .{i}))) wrong += 1;
        // The same text as an ID is another name.
        if (names.mayHave(.id, try std.fmt.bufPrint(&buffer, low, .{i}))) wrong += 1;
    };
    // Two of 2,000 bits in 16,384 for each: 28 are to be expected.
    try std.testing.expect(wrong < 80);
    const long: [300]u8 = @splat('x');
    try std.testing.expect(!names.mayHave(.attribute, &long));
    names.add(.attribute, &long);
    try std.testing.expect(names.mayHave(.attribute, &long) and !names.mayHave(.attribute, long[0..299]));
    // What is beside the letters, and what is past ASCII, has no other case.
    const pairs = .{ .{ "@", "`" }, .{ "[", "{" }, .{ "a@bc[", "a`bc{" }, .{ "of-more-@", "of-more-`" }, .{ "\u{c0}", "\u{e0}" }, .{ "of-more-\u{c0}", "of-more-\u{e0}" } };
    inline for (pairs) |pair| {
        var alone: OwnNames = .{};
        alone.add(.class, pair[0]);
        try std.testing.expect(alone.mayHave(.class, pair[0]) and !alone.mayHave(.class, pair[1]));
    }
}

test "what a filter of names said of a value is said of it alone, and not of one that has its number later" {
    var table: attribute_values.Table = .init(std.testing.allocator);
    defer table.deinit();
    var names: OwnNames = .{};
    // Too long to wait for another use: a value of this length goes with its last reference, and the next one has its place.
    var text: [600]u8 = @splat('y');
    const first = try table.intern(&text);
    const key = Numbers.keyFor(.class, @backingInt(first));
    try std.testing.expectEqual(@as(?bool, null), names.said(key, table.records_freed));
    names.keep(key, table.records_freed, false);
    try std.testing.expectEqual(@as(?bool, false), names.said(key, table.records_freed));
    // Another value that comes is another number; the same number of another kind is another name.
    const second = try table.intern("second");
    defer table.release(second);
    try std.testing.expectEqual(@as(?bool, false), names.said(key, table.records_freed));
    try std.testing.expectEqual(@as(?bool, null), names.said(Numbers.keyFor(.class, @backingInt(second)), table.records_freed));
    try std.testing.expectEqual(@as(?bool, null), names.said(Numbers.keyFor(.id, @backingInt(first)), table.records_freed));
    table.release(first);
    // A Debug build has in a number how often its place was given, in 8 bits: the 256th value after the first has its number.
    for (0..255) |i| {
        text[1] = @truncate(i);
        table.release(try table.intern(&text));
    }
    text = @splat('x');
    const last = try table.intern(&text);
    defer table.release(last);
    try std.testing.expectEqual(first, last);
    try std.testing.expectEqual(@as(?bool, null), names.said(key, table.records_freed));
}

/// Some of the arguments of the :has() in a document's sheets, a bit for each
/// (`Features.arguments`).
const Arguments = u64;

/// One relative selector that is an argument of a :has(), in as many rules and
/// at as many places of them as it stands: `> .open` in `.menu:has(> .open)`,
/// and in `nav:not(:has(> .open)) + p`. A document with more than 64 has some
/// of them taken as one, by which more is styled again, and nothing less.
const Argument = struct {
    /// Its number in a sheet (selector.ComplexSelector.argument).
    text: u16,
    /// A key of each compound that asks for it, one of which every element
    /// carries that it is asked of (an anchor). (The matcher marks an element
    /// that was asked for any: ElementStyle.Structure.has_anchor.)
    anchors: Subjects = .{},
    /// A compound without one asks it of a shadow host: `:host(:has(.a))`.
    hosts: bool = false,
    /// A rule is for the anchor itself, or for one that is found by the
    /// anchor's place.
    of_anchor: bool = false,
    /// How the compounds that ask for it relate to their selector's subject,
    /// merged.
    outer: Relation = .{},
    /// The subjects of the rules that ask for it in an ancestor position, as
    /// in `Features.descendant_sets`.
    subjects: Subjects = .{},

    const most = @bitSizeOf(Arguments);

    fn deinit(self: *Argument, allocator: Allocator) void {
        self.anchors.keys.deinit(allocator);
        self.subjects.keys.deinit(allocator);
    }

    /// Whether some rule asks for it of `element`, as the names of `element`
    /// are now. (Of the ones it had before, the change of them told.)
    fn isAskedOf(self: *const Argument, element: *NodeBase) bool {
        if (self.anchors.whole or (self.hosts and element.is_shadow_host)) return true;
        var probe: Probe = .of(&.{&self.anchors}, element);
        return probe.carriedBy(element);
    }
};

/// Where from a change the elements are whose :has() may match otherwise by it,
/// for the arguments that have a bit in each.
const Bounds = struct {
    /// What the change is in: the argument begins with a descendant or a child
    /// combinator.
    above: Arguments = 0,
    /// The one before it alone, or before what it is in: `+ .a`, `+ .a > .b`.
    previous: Arguments = 0,
    /// Each one before it: `~ .a`, `+ .a + .b`.
    before: Arguments = 0,
    /// It asks for a place among all siblings, `~ :nth-child(3)`: of these two,
    /// each one beside the change, for an element that comes at the beginning
    /// is one more for all.
    placed: Arguments = 0,
    /// A change further in than among the children of the anchor, or of its
    /// parent for one beside it, reaches it too: not of `> .a` and `+ .a`.
    deep: Arguments = 0,
    /// It can match by what is around its anchor (`:has(:is(.a .b))`): which
    /// anchors there are is not known from where the change is.
    unbounded: Arguments = 0,

    fn beside(self: *const Bounds) Arguments {
        return self.previous | self.before;
    }

    fn all(self: *const Bounds) Arguments {
        return self.above | self.beside();
    }
};

/// The states that an element has because something designates it, and that no
/// attribute and no child of it says: a pointing device, the focus, an address, the
/// top layer (dom/style/designations.zig, which tells of each that moves).
pub const Designation = enum { hover, active, focus, focus_within, focus_visible, target, popover_open, modal, fullscreen };

/// What the sheets reach for one of them.
const Designated = struct {
    /// Some selector reads it.
    read: bool = false,
    /// A rule that reads it sets more than what is painted (`painted.set`), so that a
    /// box may be another one with it: only then has a layout anything to hear of it.
    /// Most rules for :hover, :active and :focus set colours, a shadow or an outline.
    /// Null until the state first moves (`movesBoxes`): a rule's declarations are read
    /// when somebody asks for them (sheet.zig RuleData.declarations), and most of a
    /// page's states never move. False stands for the declarations there were at
    /// `asked_at`: script writes others into a rule, of which nothing here hears.
    moves_boxes: ?bool = null,
    /// The sheets' version then (StyleEngine.sheets_version).
    asked_at: u64 = 0,
    /// The rules that read it, of the sheets there are and of some that there were.
    rules: std.ArrayList(RuleOf) = .empty,
    /// How the compounds that read it relate to their selector's subject, merged.
    relation: Relation = .{},
    /// The arguments of :has() that read it.
    arguments: Arguments = 0,
    /// A key of each compound that reads it, one of which an element carries whose
    /// state some selector reads: the mouse goes over all of a page's boxes, and most
    /// of them have no rule for it. (Blink records the same on the element as it
    /// matches: ComputedStyle::AffectedByHover and Element::
    /// ChildrenOrSiblingsAffectedByHover.)
    readers: Subjects = .{},
    /// A compound without one reads it of a shadow host: `:host(:hover)`, which many
    /// components have.
    hosts: bool = false,
    /// The subjects of the rules that read it in an ancestor position, as in
    /// `Features.descendant_sets`.
    subjects: Subjects = .{},

    /// `version`: the sheets' now.
    fn movesBoxes(self: *Designated, version: u64) bool {
        if (self.moves_boxes) |known| if (known or self.asked_at == version) return known;
        const moves = for (self.rules.items) |of| {
            const block = (of.rule.block() catch return true) orelse continue;
            if (!painted.isAllOf(block)) break true;
        } else false;
        self.moves_boxes = moves;
        self.asked_at = version;
        return moves;
    }
};

/// A rule that a selector is of. What is said of the sheets stays when one of them
/// leaves or is edited (`Features.extend`), and what was compiled of that one is freed:
/// so the rule itself is named, and held. Not one of the user agent's, which last as
/// long as the process, and whose counts every thread would write to.
const RuleOf = struct {
    rule: *sheet_mod.Rule,
    held: bool,

    fn of(contents: *const sheet_mod.Contents, data: *const sheet_mod.RuleData) RuleOf {
        return .{ .rule = contents.style_rules.items[data.position], .held = contents.owned_tree == null };
    }

    fn hold(self: RuleOf) void {
        if (self.held) self.rule.ref();
    }

    fn release(self: RuleOf) void {
        if (self.held) self.rule.unref();
    }
};

/// What the user agent's sheets ask of every document (`Features`), made with them, once for the process, and never written after (ua_sheet.zig): each
/// document's begins as a copy (`Features.begin`). It was read from the sheets' rules for each document, 0.17 ms of every page.
pub const UserAgent = struct {
    features: Features,
    /// The keys of its maps, one after the other. Every document's point in here.
    keys: []u8,

    pub fn make(allocator: Allocator, sheets: []const *sheet_mod.Contents) Allocator.Error!UserAgent {
        var features: Features = .{ .allocator = allocator };
        errdefer features.deinit();
        // A name too many costs a walk, and one too few would be a wrong style: also what an @media keeps from some documents.
        for (sheets) |contents| try features.addRules(contents, .all);
        features.own.grew = false;
        var size: usize = 0;
        var count: usize = 0;
        inline for (Features.key_maps) |name| {
            var it = @field(features, name).keyIterator();
            while (it.next()) |key| size += key.len;
            count += @field(features, name).count();
        }
        const own = try allocator.alloc([]const u8, count);
        defer allocator.free(own);
        const keys = try allocator.alloc(u8, size);
        // Each key goes to its place, and those that point to it are found by its letters, which stand in both until then.
        var at: usize = 0;
        var i: usize = 0;
        inline for (Features.key_maps) |name| {
            var it = @field(features, name).keyIterator();
            while (it.next()) |key| : (i += 1) {
                own[i] = key.*;
                const place = keys[at..][0..key.len];
                @memcpy(place, key.*);
                key.* = place;
                at += place.len;
            }
        }
        repoint(&features.argument_names, &features.names);
        repoint(&features.descendant_sets, &features.names);
        var sets = features.descendant_sets.valueIterator();
        while (sets.next()) |set| repoint(&set.*.keys, &features.subject_keys);
        inline for (Features.subject_sets) |name| repoint(&@field(features, name).keys, &features.subject_keys);
        for (features.arguments.items) |*argument| {
            repoint(&argument.anchors.keys, &features.subject_keys);
            repoint(&argument.subjects.keys, &features.subject_keys);
        }
        for (&features.designated) |*place| {
            repoint(&place.readers.keys, &features.subject_keys);
            repoint(&place.subjects.keys, &features.subject_keys);
        }
        for (own) |key| allocator.free(key);
        features.borrowed = keys;
        return .{ .features = features, .keys = keys };
    }

    fn repoint(map: anytype, keys_of: anytype) void {
        var it = map.keyIterator();
        while (it.next()) |key| key.* = keys_of.getKey(key.*).?;
    }

    pub fn destroy(self: *UserAgent) void {
        const allocator = self.features.allocator;
        self.features.deinit();
        allocator.free(self.keys);
    }
};

/// The names some selector of a document's sheets reaches through a sibling
/// combinator, :nth-child(of S), :has() or an @scope boundary, with the
/// relation (Blink's RuleInvalidationData, WebKit's RuleFeatureSet, reduced
/// to what Crane's invalidation tells apart). A name not here relates to
/// the changed element and its descendants only. Keys: the kind's letter, a
/// colon, the ASCII-lowercased name (a superset in a case-sensitive
/// document). Built from the active sheets when first asked after they were
/// built; freed with them (StyleEngine.Rare.invalidation).
pub const Features = struct {
    allocator: Allocator,
    /// The keys of `names`, `argument_tags` and `subject_keys` that lie in here are the user agent's (`UserAgent.keys`), and not freed.
    borrowed: []const u8 = &.{},
    // tombstones: built once from the active sheets and freed with them; its one removal undoes a failed insert.
    names: std.StringHashMapUnmanaged(Relation) = .empty,
    /// The names that a rule's own subject compound names, whose change
    /// reaches the element's own style and by that alone is in no `names`.
    own: OwnNames = .{},
    /// A selector this does not read (an unresolved `&`): every change is
    /// the whole document's.
    opaque_selector: bool = false,
    /// Some selector uses :has(), which reads an element's descendants and
    /// later siblings: a change may change what an element above or before
    /// it matches - its :has() anchors (`walkHasAnchors`, queue 219).
    uses_has: bool = false,
    /// The arguments of :has(), each by its number here.
    arguments: std.ArrayList(Argument) = .empty,
    bounds: Bounds = .{},
    /// What they read (Blink's RuleInvalidationDataVisitor::
    /// CollectValuesInHasArgument and AddValueOfSimpleSelectorInHasArgument,
    /// core/css/invalidation/rule_invalidation_data_visitor.cc): for each
    /// class, id and attribute that one names (in `names` with `in_has`), the
    /// arguments that do. Keys borrowed from `names`.
    argument_names: std.StringHashMapUnmanaged(Arguments) = .empty,
    /// For each local name of a type selector in one, the same.
    argument_tags: std.StringHashMapUnmanaged(Arguments) = .empty,
    /// A compound of the argument names no class, id, attribute or type (`*`, a
    /// pseudo-class alone, :not() - Blink's universal_in_has_argument and
    /// not_pseudo_in_has_argument): any element inserted or removed may
    /// change what it matches.
    argument_universal: Arguments = 0,
    /// The argument reads positions or adjacency: a structural pseudo-class
    /// (:first-child, :nth-child(), :empty and the rest), a sibling
    /// combinator inside it, or a `+` it starts with - so an element no
    /// argument names, inserted or removed beside one, may change its match
    /// (Blink's ChildrenAffectedByDirectAdjacentRules on the anchor's parent,
    /// and its :has() flags for the positional pseudo-classes).
    argument_structural: Arguments = 0,
    /// It reads :empty, which a text without an element changes too.
    argument_empty: Arguments = 0,
    /// The groups of `pseudo` that it reads.
    argument_pseudo: [@typeInfo(PseudoGroup).@"enum".field_names.len]Arguments = @splat(0),
    /// The one that is being read.
    argument: Arguments = 0,
    /// A :has() that names :scope is in an @scope boundary: every change of the document's tree
    /// is the whole document's.
    has_in_scope: bool = false,
    /// Descendant invalidation sets (queue 233; Blink's
    /// DescendantInvalidationSet, built by RuleInvalidationDataVisitor::
    /// UpdateInvalidationSetsForComplex): for each name a compound in an
    /// ancestor position names, a feature of each of those rules' subject
    /// compounds - so a change of the name invalidates, under its element,
    /// only the descendants carrying one (`invalidateDescendants`), and
    /// the whole subtree when some subject names nothing. Keys borrowed
    /// from `names`; the sets OWNED, each at one address for as long as these
    /// features are there (`Numbers.Place.set`).
    descendant_sets: std.StringHashMapUnmanaged(*Subjects) = .empty,
    /// Every rule's subject, of a document sheet's added or removed rules
    /// as one set (`addRuleSubjects`, for `invalidateRuleSubjects`; Blink's StyleEngine::
    /// InvalidateForRuleSetChanges).
    rule_subjects: Subjects = .{},
    /// For a rule whose subject names nothing, as in `#banner *`, a name of the
    /// nearest compound that the subject is in (`nearestAround`): it is for what is
    /// in those elements. Whole where no such compound names anything.
    rule_roots: Subjects = .{},
    /// Some selector has a ::part(): it styles elements of a shadow tree
    /// that carry none of its subject compound's names.
    uses_part: bool = false,
    /// The same for the forward and backward positional pseudo-classes
    /// (:nth-child(), :nth-of-type(), :first-of-type and their kin) in an
    /// ancestor position: what a child-list change under a parent whose
    /// children they read reaches below those children
    /// (`childListInvalidation`). Blink's NthSiblingInvalidationSet matches
    /// every sibling, and its sibling-descendant set holds the features
    /// right of the positional compound (RuleInvalidationDataVisitor::
    /// AddFeaturesToInvalidationSetsForSimpleSelector, core/css/
    /// invalidation/rule_invalidation_data_visitor.cc; StyleInvalidator::
    /// SiblingData::MatchCurrentInvalidationSets pushes it).
    positional_subjects: Subjects = .{},
    /// The same for :first-child and :last-child (:only-child both): Blink's
    /// pseudo invalidation sets for kPseudoFirstChild and kPseudoLastChild,
    /// scheduled by ContainerNode::CheckForSiblingStyleChanges through
    /// Element::PseudoStateChanged.
    first_child_subjects: Subjects = .{},
    last_child_subjects: Subjects = .{},
    /// The subject features the sets hold, interned.
    // tombstones: built once from the active sheets and freed with them; its one removal undoes a failed insert.
    subject_keys: std.StringHashMapUnmanaged(void) = .empty,
    /// Beside them, a rule's subject is the host of the sheet's tree, or a node that
    /// is assigned to one of its slots: no names of the tree's own (`ofScope`).
    host_subject: bool = false,
    slotted_subject: bool = false,
    /// The subject feature of the rule being added (`addContents`).
    subject: Subject = .whole,
    /// That rule; null for the boundary of an @scope, inside which any rule may be.
    rule: ?RuleOf = null,
    /// Some rule asks a container for its style: what it finds there may be anything.
    asks_styles: bool = false,
    /// The groups of `pseudo` that some selector reads, whatever the relation.
    pseudo_asked: PseudoGroups = .{},
    /// What the rules that ask an ancestor for its validity are for (`form:invalid .hint`).
    validity_subjects: Subjects = .{},
    /// What is known of the document's controls (form_invalidation.zig).
    forms: form_invalidation.Known = .{},
    /// How the compounds holding each attribute-driven pseudo-class
    /// (`PseudoGroup`) relate to their selector's subject, merged: what a
    /// change of an attribute driving it reaches beyond the element itself
    /// (Blink's pseudo invalidation sets, scheduled by
    /// Element::PseudoStateChanged).
    pseudo: [@typeInfo(PseudoGroup).@"enum".field_names.len]Relation = @splat(.{}),
    /// What the sheets reach for each state that something designates an element
    /// to (`Designation`).
    designated: [@typeInfo(Designation).@"enum".field_names.len]Designated = @splat(.{}),
    /// What is known of the element of the compound being read by the one around it,
    /// which is on the same: `.menu:not(:hover)` reads the state of a `.menu` alone,
    /// and `:host(:hover)` that of a shadow host.
    around: union(enum) { whole, host, keys: SubjectKeys } = .whole,
    /// How the `:host` relates to the rule's subject whose argument is being read;
    /// null outside of one.
    host: ?Outer = null,
    /// The lists that `&` stands for which were read for the rule that is read now, each with how it was come to: read so again it says nothing new. Of those
    /// alone that a rule may name in more places than can be gone through (`selector.SelectorList.isDeep`).
    parents_read: std.ArrayList(ParentRead) = .empty,
    /// `names` by their numbers, made at the first change that asks
    /// (`numbersIn`).
    numbers: ?Numbers = null,
    /// There was no memory for them: every change asks by text.
    without_numbers: bool = false,
    /// No selector names the style attribute: said where the numbers are made,
    /// for `inlineStyleChanged`.
    style_unnamed: bool = false,
    /// The sheets that came after these were made (`extend`).
    extended: usize = 0,
    /// The names that the one that is read now brought, or brought something for, once
    /// for each time: those whose numbers have to hear of it. Keys of `names`.
    fresh: std.ArrayList([]const u8) = .empty,
    /// How many descendant walks (`invalidateDescendants`) changes of this
    /// document have made: a count tests read.
    descendant_walks: u64 = 0,
    /// The walk memos' removal epoch (`WalkMemo`): it moves at every removal
    /// that takes a walked root out of the tree (`noteRemoved`). An element
    /// is removed from the tree (a child-list change) before it can be
    /// freed and its address reused by another, so a memo naming an address
    /// names the element it was made for.
    walk_epoch: u64 = 1,
    /// The style serial of the change being handled (`memo`): read from the
    /// event loop of `changed`, one of the change's nodes, when it is first
    /// asked for. No style resolves within a change.
    style_serial: u64 = 0,
    serial_read: bool = true,
    changed: *NodeBase = undefined,
    /// Styles of the document take serials (`countsSerials`), once seen.
    serials_counted: bool = false,
    /// The roots every set's memo holds under `memo_roots_memo`, for
    /// `noteRemoved`; past its capacity, any removal moves the epoch.
    memo_roots: [memo_roots_capacity]usize = undefined,
    memo_roots_len: u8 = 0,
    memo_roots_overflow: bool = false,
    memo_roots_memo: WalkMemo = .{},

    /// How the compounds that read each part of the tree's structure
    /// (ElementStyle.Structure) relate to their selector's subject: empty
    /// for a subject compound alone, so an element whose structural state
    /// changed may keep its serial (C1); `ancestor` when its descendants
    /// match on it; a sibling relation when its later siblings do.
    structural: Structural = .{},

    pub const Structural = struct {
        first_child: Relation = .{},
        last_child: Relation = .{},
        forward: Relation = .{},
        backward: Relation = .{},
        empty: Relation = .{},
        /// The compound right of a `+` or `~` combinator: the element whose
        /// earlier siblings changed.
        adjacent: Relation = .{},
    };

    const memo_roots_capacity = 16;

    /// The memo a walk made now stands under.
    pub fn memo(self: *Features) WalkMemo {
        if (!self.serial_read) {
            self.style_serial = styleSerialOf(self.changed);
            self.serial_read = true;
        }
        return .{ .epoch = self.walk_epoch, .serial = self.style_serial };
    }

    /// A change of `node` begins: its walks' memos stand under the serial its
    /// loop has now.
    fn noteSerial(self: *Features, node: *NodeBase) void {
        self.changed = node;
        self.serial_read = false;
    }

    pub fn noteMemoRoot(self: *Features, root: usize) void {
        const now = self.memo();
        if (!now.usable()) return;
        if (!self.memo_roots_memo.eql(now)) {
            self.memo_roots_memo = now;
            self.memo_roots_len = 0;
            self.memo_roots_overflow = false;
        }
        for (self.memo_roots[0..self.memo_roots_len]) |known| if (known == root) return;
        if (self.memo_roots_len == memo_roots_capacity) {
            self.memo_roots_overflow = true;
            return;
        }
        self.memo_roots[self.memo_roots_len] = root;
        self.memo_roots_len += 1;
    }

    /// `removed` has just left the tree, still held (refcount.
    /// unlinkChildHeld): when it or a node under it is a root a standing
    /// memo names, move the epoch, before that root can be freed and its
    /// address reused. Any other removal keeps the memos - a script
    /// removing children one by one under a walked root (WPT's
    /// css/selectors/invalidation/has-complexity.html) walks it once per
    /// update. The check walks the removed subtree, which the removal's own
    /// steps visit anyway (DOM "remove": each shadow-including descendant's
    /// removing steps).
    fn noteRemoved(self: *Features, removed: *NodeBase) void {
        if (self.memo_roots_len == 0 and !self.memo_roots_overflow) return;
        if (!self.memo_roots_memo.eql(self.memo())) return;
        if (self.memo_roots_overflow or self.holdsMemoRootIn(removed)) self.walk_epoch +%= 1;
    }

    fn holdsMemoRootIn(self: *const Features, removed: *NodeBase) bool {
        var at: ?*NodeBase = removed;
        while (at) |node| : (at = nextInSubtree(node, removed, true)) {
            if (node.node_type != NodeBase.ELEMENT_NODE) continue;
            const address = @intFromPtr(node);
            for (self.memo_roots[0..self.memo_roots_len]) |root| if (root == address) return true;
        }
        return false;
    }

    /// The names by their numbers in `scope`'s Browser, the document's.
    inline fn numbersIn(self: *Features, scope: *runtime.BrowserScope) ?*const Numbers {
        if (self.numbers == null) return self.makeNumbers(scope);
        return &self.numbers.?;
    }

    noinline fn makeNumbers(self: *Features, scope: *runtime.BrowserScope) ?*const Numbers {
        if (self.without_numbers) return null;
        self.numbers = Numbers.of(self, scope) catch {
            self.without_numbers = true;
            return null;
        };
        self.style_unnamed = self.numbers.?.find(.attribute, @backingInt(style_attribute)) == null;
        return &self.numbers.?;
    }

    /// A document's, which begin with what the user agent's sheets ask of each. The maps are copied, and their keys stay where they are.
    pub fn begin(allocator: Allocator, user_agent: *const UserAgent) Allocator.Error!Features {
        const from = &user_agent.features;
        var self = from.*;
        self.allocator = allocator;
        self.borrowed = user_agent.keys;
        // Nothing of the user agent's is this one's from here on, so that a failure frees what was copied until then.
        inline for (key_maps ++ borrowing_maps) |name| @field(self, name) = .empty;
        inline for (subject_sets) |name| @field(self, name).keys = .empty;
        self.descendant_sets = .empty;
        self.arguments = .empty;
        for (&self.designated) |*place| {
            place.rules = .empty;
            place.readers.keys = .empty;
            place.subjects.keys = .empty;
        }
        errdefer self.deinit();
        inline for (key_maps ++ borrowing_maps) |name| @field(self, name) = try @field(from, name).clone(allocator);
        inline for (subject_sets) |name| @field(self, name).keys = try @field(from, name).keys.clone(allocator);
        try self.descendant_sets.ensureTotalCapacity(allocator, from.descendant_sets.count());
        var sets = from.descendant_sets.iterator();
        while (sets.next()) |entry| {
            const set = try allocator.create(Subjects);
            errdefer allocator.destroy(set);
            set.* = try entry.value_ptr.*.copy(allocator);
            self.descendant_sets.putAssumeCapacityNoClobber(entry.key_ptr.*, set);
        }
        try self.arguments.ensureTotalCapacity(allocator, from.arguments.items.len);
        for (from.arguments.items) |*argument| {
            var anchors = try argument.anchors.copy(allocator);
            errdefer anchors.keys.deinit(allocator);
            const subjects = try argument.subjects.copy(allocator);
            const copied = self.arguments.addOneAssumeCapacity();
            copied.* = argument.*;
            copied.anchors = anchors;
            copied.subjects = subjects;
        }
        for (&self.designated, &from.designated) |*place, *of| {
            // (None of them is held: they are the user agent's.)
            place.rules = try of.rules.clone(allocator);
            place.readers.keys = try of.readers.keys.clone(allocator);
            place.subjects.keys = try of.subjects.keys.clone(allocator);
        }
        return self;
    }

    /// The maps whose keys are these features' own, but for the user agent's.
    const key_maps = [_][]const u8{ "names", "argument_tags", "subject_keys" };
    /// Those whose keys are `names`' or, in the sets, `subject_keys`'. (And `descendant_sets`, which is both.)
    const borrowing_maps = [_][]const u8{"argument_names"};
    const subject_sets = [_][]const u8{ "rule_subjects", "rule_roots", "positional_subjects", "first_child_subjects", "last_child_subjects", "validity_subjects" };

    fn freeKey(self: *const Features, key: []const u8) void {
        if (@intFromPtr(key.ptr) -% @intFromPtr(self.borrowed.ptr) >= self.borrowed.len) self.allocator.free(key);
    }

    pub fn deinit(self: *Features) void {
        if (self.numbers) |numbers| numbers.deinit(self.allocator);
        var it = self.names.keyIterator();
        while (it.next()) |key| self.freeKey(key.*);
        self.names.deinit(self.allocator);
        self.argument_names.deinit(self.allocator);
        var tags = self.argument_tags.keyIterator();
        while (tags.next()) |key| self.freeKey(key.*);
        self.argument_tags.deinit(self.allocator);
        for (self.arguments.items) |*argument| argument.deinit(self.allocator);
        self.arguments.deinit(self.allocator);
        var sets = self.descendant_sets.valueIterator();
        while (sets.next()) |set| {
            set.*.keys.deinit(self.allocator);
            self.allocator.destroy(set.*);
        }
        self.descendant_sets.deinit(self.allocator);
        self.fresh.deinit(self.allocator);
        self.parents_read.deinit(self.allocator);
        self.rule_subjects.keys.deinit(self.allocator);
        self.rule_roots.keys.deinit(self.allocator);
        self.positional_subjects.keys.deinit(self.allocator);
        self.first_child_subjects.keys.deinit(self.allocator);
        self.last_child_subjects.keys.deinit(self.allocator);
        self.validity_subjects.keys.deinit(self.allocator);
        for (&self.designated) |*place| {
            place.readers.keys.deinit(self.allocator);
            place.subjects.keys.deinit(self.allocator);
            for (place.rules.items) |of| of.release();
            place.rules.deinit(self.allocator);
        }
        var subjects = self.subject_keys.keyIterator();
        while (subjects.next()) |key| self.freeKey(key.*);
        self.subject_keys.deinit(self.allocator);
    }

    /// `addContents` for a sheet that came to a tree after these were made (StyleEngine.extendFeatures): what was worked out from
    /// the names, before there were its own, goes.
    pub fn extend(self: *Features, contents: *const sheet_mod.Contents) Allocator.Error!void {
        self.extended += 1;
        self.own.grew = false;
        // (As many as one sheet brings, and not kept: a page has few of thousands, and then nobody asks for more.)
        defer self.fresh.clearAndFree(self.allocator);
        try self.addContents(contents);
        if (self.own.grew) self.own.answers = @splat(.{});
        if (self.numbers) |*numbers| {
            if (self.fresh.items.len != 0) {
                numbers.take(self, self.fresh.items) catch {
                    numbers.deinit(self.allocator);
                    self.numbers = null;
                };
                self.style_unnamed = self.numbers != null and self.numbers.?.find(.attribute, @backingInt(style_attribute)) == null;
            }
        } else self.without_numbers = false;
        // A walk under a root looked for fewer names than the sets have now.
        self.walk_epoch +%= 1;
    }

    /// Every rule of `contents` that may apply, and its @scope boundaries. One under an @media that does not match now is no style's
    /// (`Contents.mayApply`): when it comes into use every style is resolved again, and the features are read again too.
    pub fn addContents(self: *Features, contents: *const sheet_mod.Contents) Allocator.Error!void {
        return self.addRules(contents, .that_may_apply);
    }

    /// `all`: also those under an @media that does not match, for a document that it matches for.
    fn addRules(self: *Features, contents: *const sheet_mod.Contents, comptime which: enum { that_may_apply, all }) Allocator.Error!void {
        defer self.parents_read.clearAndFree(self.allocator);
        for (contents.rules.items) |*rule| {
            if (which == .that_may_apply and !contents.mayApply(rule)) continue;
            dropping.all(&self.parents_read);
            // A part is in the shadow tree of the element that its rule's subject compound names: that one stands to it as an ancestor does
            // (`x-card.big::part(title)`), and what the rule is for are elements with the attribute.
            const of_part = hasPseudoElement(&rule.complex.compound, "part");
            // What is in a slot is in no walk of the slot's tree, and what the compound names is the slot: whoever gives such a rule another answer has all below it in the
            // flat tree resolved again.
            self.subject = if (hasPseudoElement(&rule.complex.compound, "slotted")) .whole else if (of_part) try self.keysOf(.attribute, "part") else try self.subjectOf(&rule.complex.compound);
            self.rule = .of(contents, rule);
            // So does a slot to what is in it, where the rule says something of the slot itself: `.big::slotted(b)`.
            try self.addComplex(rule.complex, if (of_part or saysOfSlot(rule.complex)) .ancestor else .self, .plain);
        }
        self.subject = .whole;
        self.rule = null;
        dropping.all(&self.parents_read);
        for (contents.conditions.items) |condition| if (condition.container) |container| {
            if (container.style_queries.len != 0) self.asks_styles = true;
        };
        // Whatever is below what a boundary matches may have a rule of the scope, and so may that itself: a rule with the boundary before `*`.
        for (contents.scopes.items) |scope| {
            if (scope.start) |list| try self.addList(list, .ancestor, .scope);
            if (scope.end) |list| try self.addList(list, .ancestor, .scope);
        }
    }

    /// What each rule of `contents` that may apply is for, into `rule_subjects` and `rule_roots`, `host_subject` and `slotted_subject`, and nothing else that
    /// it names (GitHub #2259). False at the first rule that is for more than what it names - `*`, a pseudo-class alone -, for a part of another tree, or in
    /// an @scope: a sheet that has one is for every element, whatever its other rules say.
    fn addRuleSubjects(self: *Features, contents: *const sheet_mod.Contents) Allocator.Error!bool {
        if (contents.scopes.items.len != 0) return false;
        for (contents.rules.items) |*rule| {
            if (!contents.mayApply(rule)) continue;
            if (!saysWhatItIsFor(rule.complex)) return false;
            switch (ofScope(&rule.complex.compound)) {
                .element => {
                    const subject = try self.subjectOf(&rule.complex.compound);
                    if (subject != .whole) {
                        try self.addSubjectTo(&self.rule_subjects, subject);
                        continue;
                    }
                    try self.addSubjectTo(&self.rule_roots, try self.nearestAround(rule.complex));
                    if (self.rule_roots.whole) return false;
                },
                .host => self.host_subject = true,
                .slotted => self.slotted_subject = true,
            }
        }
        return true;
    }

    /// Whether `complex` has neither an unresolved `&` nor a ::part().
    fn saysWhatItIsFor(complex: *const selector.ComplexSelector) bool {
        var last: selector.nesting.Last(bool) = .{};
        return complexSaysIt(complex, &last);
    }

    fn complexSaysIt(complex: *const selector.ComplexSelector, last: *selector.nesting.Last(bool)) bool {
        if (!compoundSaysIt(&complex.compound, last)) return false;
        for (complex.combinators) |*pair| if (!compoundSaysIt(&pair.compound, last)) return false;
        return true;
    }

    fn listSaysIt(list: *const selector.SelectorList, last: *selector.nesting.Last(bool)) bool {
        if (last.of(list)) |known| return known;
        for (list.selectors) |*complex| if (!complexSaysIt(complex, last)) return last.keep(list, false);
        return last.keep(list, true);
    }

    fn compoundSaysIt(compound: *const selector.CompoundSelector, last: *selector.nesting.Last(bool)) bool {
        for (compound.simple_selectors) |*simple| {
            const inside: ?*const selector.SelectorList = switch (simple.*) {
                .Nesting => return false,
                .PseudoElement => |pseudo| argument: {
                    if (pseudo.part_names.len != 0 or std.mem.eql(u8, pseudo.name, "part")) return false;
                    break :argument pseudo.argument;
                },
                .PseudoClass => |pseudo| switch (pseudo.kind) {
                    .Not, .Is, .Where, .Has => |list| list,
                    .Host => |maybe| maybe,
                    .NthChild, .NthLastChild => |pattern| pattern.of,
                    else => null,
                },
                else => null,
            };
            if (inside) |list| if (!listSaysIt(list, last)) return false;
        }
        return true;
    }

    /// Whether `complex` is for what is in a slot that it says more of than its type and what it is in. (`::slotted(.big)` and `slot::slotted(.big)` are not: a change
    /// of what is slotted is that element's alone.)
    fn saysOfSlot(complex: *const selector.ComplexSelector) bool {
        var says = complex.combinators.len != 0 and switch (complex.combinators[0].combinator) {
            .NextSibling, .SubsequentSibling => true,
            .Descendant, .Child => false,
        };
        for (complex.compound.simple_selectors) |*simple| switch (simple.*) {
            .PseudoElement => |pseudo| if (std.mem.eql(u8, pseudo.name, "slotted")) return says,
            .Type, .Universal, .NamespaceURI => {},
            else => says = true,
        };
        return false;
    }

    /// Whether `compound` has the pseudo-element `name`.
    fn hasPseudoElement(compound: *const selector.CompoundSelector, comptime name: []const u8) bool {
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .PseudoElement => |pseudo| if (std.mem.eql(u8, pseudo.name, name)) return true,
            else => {},
        };
        return false;
    }

    /// The elements that carry `kind`:`name` as a rule's subject.
    fn keysOf(self: *Features, kind: Kind, name: []const u8) Allocator.Error!Subject {
        var keys: SubjectKeys = .{};
        return if (keys.add(try self.internSubjectKey(kind, name) orelse return .whole)) .{ .keys = keys } else .whole;
    }

    /// What a subject compound names: an element of the sheet's tree, or the tree's
    /// host or a node assigned to a slot in it (CSS Scoping 3 3.1.1, 3.2.2), which a
    /// document's tree has neither of.
    fn ofScope(compound: *const selector.CompoundSelector) enum { element, host, slotted } {
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .PseudoClass => |pseudo| if (pseudo.kind == .Host) return .host,
            .PseudoElement => |pseudo| if (std.mem.eql(u8, pseudo.name, "slotted")) return .slotted,
            else => {},
        };
        return .element;
    }

    /// Where a selector is: a rule's own (`plain`), a :has() argument's
    /// (`has`), or an @scope boundary's (`scope`, whose every name stays
    /// the whole document's).
    const Context = enum { plain, has, scope };

    fn addList(self: *Features, list: *const selector.SelectorList, outer: Outer, ctx: Context) Allocator.Error!void {
        if (list.isDeep() and try self.wasRead(list, outer, ctx)) return;
        for (list.selectors) |*complex| try self.addComplex(complex, outer, ctx);
    }

    /// A list that `&` stands for, and all that what it says of the rule depends on beside the rule itself.
    const ParentRead = struct {
        list: *const selector.SelectorList,
        outer: Outer,
        ctx: Context,
        host: ?Outer,
        argument: Arguments,
        around: @FieldType(Features, "around"),

        fn same(a: *const ParentRead, b: *const ParentRead) bool {
            if (a.list != b.list or a.outer != b.outer or a.ctx != b.ctx or a.host != b.host or a.argument != b.argument) return false;
            if (std.meta.activeTag(a.around) != std.meta.activeTag(b.around)) return false;
            if (a.around != .keys) return true;
            if (a.around.keys.len != b.around.keys.len) return false;
            for (a.around.keys.items[0..a.around.keys.len], b.around.keys.items[0..b.around.keys.len]) |one, other| if (one.ptr != other.ptr) return false;
            return true;
        }
    };

    /// Whether `list` was read before for the rule that is read now, and as it is come to now; it has been from here on.
    fn wasRead(self: *Features, list: *const selector.SelectorList, outer: Outer, ctx: Context) Allocator.Error!bool {
        const now: ParentRead = .{ .list = list, .outer = outer, .ctx = ctx, .host = self.host, .argument = self.argument, .around = self.around };
        for (self.parents_read.items) |*read| if (read.same(&now)) return true;
        try self.parents_read.append(self.allocator, now);
        return false;
    }

    /// The relation of a compound to the subject of the whole selector it is
    /// in, for a change on the element it matches (WebKit's
    /// computeNextRelation, reduced).
    const Outer = enum {
        self,
        ancestor,
        next,
        following,
        any,
        /// The sibling relations whose sibling compound is in an ancestor
        /// position (`Relation.sibling_subtree`).
        next_subtree,
        following_subtree,
        any_subtree,

        /// Whether an element this relation names has descendants that
        /// match on it.
        fn hasSubtree(outer: Outer) bool {
            return switch (outer) {
                .ancestor, .next_subtree, .following_subtree, .any_subtree => true,
                .self, .next, .following, .any => false,
            };
        }
    };

    fn namesScope(list: *const selector.SelectorList) bool {
        for (list.selectors) |*complex| if (selector.nesting.containsScope(complex)) return true;
        return false;
    }

    /// `complex`, whose subject relates to the whole selector's subject by
    /// `outer`. `combinators[i]` joins compound i+1 (its `compound`, on the
    /// left) to compound i (the subject for i = 0).
    fn addComplex(self: *Features, complex: *const selector.ComplexSelector, outer: Outer, ctx: Context) Allocator.Error!void {
        try self.addCompound(&complex.compound, outer, ctx);
        const pairs = complex.combinators;
        // The relation of the compound right of combinator i (compound i):
        // for a sibling combinator, of the element whose earlier siblings it
        // reads. A run of `+` reaches further through it - in `.a + .b +
        // .c`, `.b`'s relation is `next` - so the elements a run of length n
        // reaches after a change are the first and the n - 1 its relation
        // names (Blink bounds the same walk by MaxDirectAdjacentSelectors).
        var right: Outer = outer;
        for (pairs, 0..) |*pair, i| {
            switch (pair.combinator) {
                .NextSibling => try self.noteStructural("adjacent", right, ctx),
                // (One more between the two is nothing to an argument.)
                .SubsequentSibling => if (ctx != .has) try self.noteStructural("adjacent", right, ctx),
                .Descendant, .Child => {},
            }
            // The compound left of combinator i; what joins it to the
            // compound on its right.
            const relation: Outer = switch (pair.combinator) {
                .Descendant, .Child => .ancestor,
                .NextSibling, .SubsequentSibling => blk: {
                    const lone_next = pair.combinator == .NextSibling;
                    // The compound right of the combinator - the one a
                    // sibling of the changed element matches - is in an
                    // ancestor position: that sibling's descendants match on
                    // it (`right` is `outer` for i = 0).
                    const subtree = right.hasSubtree();
                    if (i == 0) {
                        // Its right is this selector's subject.
                        if (outer == .any or outer == .any_subtree) break :blk if (subtree) .any_subtree else .any;
                        if (lone_next and (outer == .self or outer == .ancestor)) break :blk if (subtree) .next_subtree else .next;
                        break :blk if (subtree) .following_subtree else .following;
                    }
                    // Its right reaches the subject through a descendant
                    // or child combinator: only that sibling's subtree.
                    const after = pairs[i - 1].combinator;
                    if (lone_next and (after == .Descendant or after == .Child)) break :blk if (subtree) .next_subtree else .next;
                    break :blk if (subtree) .following_subtree else .following;
                },
            };
            try self.addCompound(&pair.compound, relation, ctx);
            right = relation;
        }
    }

    /// The relation a compound of relation `outer` gives the element it
    /// matches (`note`'s, with the subject's own left empty).
    fn relationFor(outer: Outer) Relation {
        return switch (outer) {
            .self => .{},
            .ancestor => .{ .ancestor = true },
            .next => .{ .next_sibling = true },
            .following => .{ .following_siblings = true },
            .any => .{ .any_siblings = true },
            .next_subtree => .{ .next_sibling = true, .sibling_subtree = true },
            .following_subtree => .{ .following_siblings = true, .sibling_subtree = true },
            .any_subtree => .{ .any_siblings = true, .sibling_subtree = true },
        };
    }

    /// A structural read (or, for `adjacent`, a sibling combinator) in a
    /// compound of relation `outer`. Inside a :has() argument it is the
    /// anchors' (`argument_structural`); inside an @scope boundary the
    /// document's. A positional, :first-child or :last-child read in an
    /// ancestor position adds the rule's subject to that read's descendant
    /// set (`positional_subjects`, `first_child_subjects`,
    /// `last_child_subjects`).
    fn noteStructural(self: *Features, comptime part: []const u8, outer: Outer, ctx: Context) Allocator.Error!void {
        const add: Relation = switch (ctx) {
            .plain => relationFor(outer),
            .has => {
                self.argument_structural |= self.argument;
                if (comptime std.mem.eql(u8, part, "empty")) {
                    // The one of them that a text's data changes (`emptinessChanged`),
                    // and that is about the children of what matches.
                    self.structural.empty.in_has = true;
                    self.argument_empty |= self.argument;
                    self.bounds.deep |= self.argument;
                } else if (comptime !std.mem.eql(u8, part, "adjacent")) self.bounds.placed |= self.argument;
                return;
            },
            .scope => .{ .document = true },
        };
        @field(self.structural, part) = @field(self.structural, part).merge(add);
        if (!add.ancestor) return;
        if (comptime (std.mem.eql(u8, part, "forward") or std.mem.eql(u8, part, "backward"))) {
            try self.addSubject(&self.positional_subjects);
        } else if (comptime std.mem.eql(u8, part, "first_child")) {
            try self.addSubject(&self.first_child_subjects);
        } else if (comptime std.mem.eql(u8, part, "last_child")) {
            try self.addSubject(&self.last_child_subjects);
        }
    }

    /// Whether some selector reads a state of `groups`.
    pub inline fn asksFor(self: *const Features, groups: PseudoGroups) bool {
        return @as(u32, @bitCast(self.pseudo_asked)) & @as(u32, @bitCast(groups)) != 0;
    }

    /// An attribute-driven pseudo-class in a compound of relation `outer`.
    fn notePseudo(self: *Features, group: PseudoGroup, outer: Outer, ctx: Context) void {
        self.pseudo_asked = @bitCast(@as(u32, @bitCast(self.pseudo_asked)) | @as(u32, 1) << @backingInt(group));
        if (ctx == .has) self.argument_pseudo[@backingInt(group)] |= self.argument;
        const add: Relation = switch (ctx) {
            .plain => relationFor(outer),
            .has => .{ .in_has = true },
            .scope => .{ .document = true },
        };
        self.pseudo[@backingInt(group)] = self.pseudo[@backingInt(group)].merge(add);
    }

    /// `compound`, of relation `within`, reads `state` of the element that it matches.
    fn noteDesignated(self: *Features, state: Designation, compound: *const selector.CompoundSelector, within: Outer, ctx: Context) Allocator.Error!void {
        const place = &self.designated[@backingInt(state)];
        place.read = true;
        if (self.rule) |of| {
            // (One that has it in several compounds is asked once.)
            const last = place.rules.getLastOrNull();
            if (last == null or last.?.rule != of.rule) {
                try place.rules.append(self.allocator, of);
                of.hold();
                // One more, or one whose declarations are others: those before it were known to paint alone.
                if (place.moves_boxes == false) place.moves_boxes = null;
            }
        } else place.moves_boxes = true;
        const outer = self.host orelse within;
        if (ctx == .has) place.arguments |= self.argument;
        place.relation = place.relation.merge(switch (ctx) {
            .plain => relationFor(outer),
            .has => .{ .in_has = true },
            .scope => .{ .document = true },
        });
        const own = try self.subjectOf(compound);
        if (own != .whole) try self.addSubjectTo(&place.readers, own) else switch (self.around) {
            .whole => try self.addSubjectTo(&place.readers, .whole),
            .host => place.hosts = true,
            .keys => |keys| try self.addSubjectTo(&place.readers, .{ .keys = keys }),
        }
        if (ctx == .plain and outer == .ancestor) try self.addSubject(&place.subjects);
    }

    /// The selectors of a pseudo-class in `compound` that matches the same element:
    /// `list`, whose compounds know the keys of the one around them.
    fn addListInside(self: *Features, compound: *const selector.CompoundSelector, list: *const selector.SelectorList, relation: Outer, ctx: Context) Allocator.Error!void {
        const around = self.around;
        const host = self.host;
        defer {
            self.around = around;
            self.host = host;
        }
        // One with a combinator has compounds of other elements.
        if (hasComplex(list)) {
            self.around = .whole;
            self.host = null;
        } else switch (try self.subjectOf(compound)) {
            .whole => {},
            .keys => |keys| self.around = .{ .keys = keys },
        }
        try self.addList(list, relation, ctx);
    }

    /// The merged relation of the pseudo-classes in `groups`.
    pub fn pseudoRelation(self: *const Features, groups: PseudoGroups) Relation {
        var relation: Relation = .{};
        inline for (@typeInfo(PseudoGroup).@"enum".field_names, @typeInfo(PseudoGroup).@"enum".field_values) |name, value| {
            if (@field(groups, name)) relation = relation.merge(self.pseudo[value]);
        }
        return relation;
    }

    /// The arguments of :has() that read a pseudo-class in `groups`.
    fn pseudoArguments(self: *const Features, groups: PseudoGroups) Arguments {
        var arguments: Arguments = 0;
        inline for (@typeInfo(PseudoGroup).@"enum".field_names, @typeInfo(PseudoGroup).@"enum".field_values) |name, value| {
            if (@field(groups, name)) arguments |= self.argument_pseudo[value];
        }
        return arguments;
    }

    /// `relative`, an argument of a :has() in `compound`, which has the relation
    /// `relation` to its rule's subject: its bit, with what is known of it by
    /// that rule too.
    fn noteArgument(self: *Features, relative: *const selector.ComplexSelector, compound: *const selector.CompoundSelector, relation: Outer) Allocator.Error!Arguments {
        const number = for (self.arguments.items, 0..) |*known, i| {
            if (known.text == relative.argument) break i;
        } else if (self.arguments.items.len == Argument.most) relative.argument % Argument.most else new: {
            try self.arguments.append(self.allocator, .{ .text = relative.argument });
            break :new self.arguments.items.len - 1;
        };
        const bit = @as(Arguments, 1) << @intCast(number);
        const own = try self.subjectOf(compound);
        const argument = &self.arguments.items[number];
        if (own != .whole) try self.addSubjectTo(&argument.anchors, own) else switch (self.around) {
            .whole => try self.addSubjectTo(&argument.anchors, .whole),
            .host => argument.hosts = true,
            .keys => |keys| try self.addSubjectTo(&argument.anchors, .{ .keys = keys }),
        }
        argument.outer = argument.outer.merge(relationFor(relation));
        switch (relation) {
            .self, .any, .any_subtree => argument.of_anchor = true,
            .ancestor => try self.addSubject(&argument.subjects),
            .next, .following, .next_subtree, .following_subtree => {},
        }
        // Where its anchors are from what it matches.
        var further = false;
        for (relative.combinators) |*pair| switch (pair.combinator) {
            .Descendant, .Child => self.bounds.deep |= bit,
            .NextSibling, .SubsequentSibling => further = true,
        };
        switch (relative.initial_combinator orelse .Descendant) {
            .Descendant => {
                self.bounds.above |= bit;
                self.bounds.deep |= bit;
            },
            .Child => self.bounds.above |= bit,
            .SubsequentSibling => self.bounds.before |= bit,
            .NextSibling => {
                if (further) self.bounds.before |= bit else self.bounds.previous |= bit;
                // An element inserted or removed right after an anchor moves
                // what is next to it, whatever it is (Blink's
                // ChildrenAffectedByDirectAdjacentRules).
                self.argument_structural |= bit;
            },
        }
        return bit;
    }

    fn addCompound(self: *Features, compound: *const selector.CompoundSelector, relation: Outer, ctx: Context) Allocator.Error!void {
        if (ctx == .has) {
            var last: selector.nesting.Last(bool) = .{};
            if (!carriesValue(compound, &last)) self.argument_universal |= self.argument;
        }
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Class => |class| try self.note(.class, class.class_name, relation, ctx),
            .Id => |id| try self.note(.id, id.id, relation, ctx),
            .Attribute => |attribute| try self.note(.attribute, attribute.lower_name, relation, ctx),
            .NamespacedAttribute => |namespaced| try self.note(.attribute, namespaced.attribute.lower_name, relation, ctx),
            .Nesting => self.opaque_selector = true,
            .PseudoClass => |pseudo| switch (pseudo.kind) {
                .Not, .Is, .Where => |list| {
                    if (ctx == .has and hasComplex(list)) self.bounds.unbounded |= self.argument;
                    try self.addListInside(compound, list, relation, ctx);
                },
                .Has => |list| {
                    self.uses_has = true;
                    // (A :has() inside a :has() argument is invalid.) One in an @scope boundary is asked of the elements around the one that is
                    // styled, as one before a combinator is, and marks them (selector_matching.zig `scopeActivations`; GitHub #2271). One that names
                    // the root of the scope is another one for each.
                    if (ctx == .has or ctx == .scope and namesScope(list)) {
                        self.has_in_scope = true;
                        try self.addList(list, relation, .scope);
                    } else for (list.selectors) |*relative| {
                        self.argument = try self.noteArgument(relative, compound, relation);
                        defer self.argument = 0;
                        try self.addComplex(relative, relation, .has);
                    }
                },
                .FirstChild => try self.noteStructural("first_child", relation, ctx),
                .LastChild => try self.noteStructural("last_child", relation, ctx),
                .OnlyChild => {
                    try self.noteStructural("first_child", relation, ctx);
                    try self.noteStructural("last_child", relation, ctx);
                },
                .FirstOfType, .NthOfType => try self.noteStructural("forward", relation, ctx),
                .LastOfType, .NthLastOfType => try self.noteStructural("backward", relation, ctx),
                .OnlyOfType => {
                    try self.noteStructural("forward", relation, ctx);
                    try self.noteStructural("backward", relation, ctx);
                },
                .Empty => try self.noteStructural("empty", relation, ctx),
                .Valid, .Invalid, .UserValid, .UserInvalid => {
                    self.notePseudo(.validity, relation, ctx);
                    if (ctx == .plain and relation == .ancestor) try self.addSubject(&self.validity_subjects);
                },
                .Default => self.notePseudo(.default, relation, ctx),
                .Indeterminate => self.notePseudo(.indeterminate, relation, ctx),
                .Link, .AnyLink, .Visited => self.notePseudo(.link, relation, ctx),
                .Enabled, .Disabled => self.notePseudo(.disabled, relation, ctx),
                .Checked => self.notePseudo(.checked, relation, ctx),
                .Required, .Optional => self.notePseudo(.required, relation, ctx),
                .ReadOnly, .ReadWrite => self.notePseudo(.read_write, relation, ctx),
                .PlaceholderShown, .Autofill => self.notePseudo(.placeholder, relation, ctx),
                .InRange, .OutOfRange => self.notePseudo(.range, relation, ctx),
                .Open => self.notePseudo(.open, relation, ctx),
                .Modal => {
                    self.notePseudo(.open, relation, ctx);
                    try self.noteDesignated(.modal, compound, relation, ctx);
                },
                .PopoverOpen => {
                    self.notePseudo(.popover, relation, ctx);
                    try self.noteDesignated(.popover_open, compound, relation, ctx);
                },
                .Fullscreen => try self.noteDesignated(.fullscreen, compound, relation, ctx),
                .Hover => try self.noteDesignated(.hover, compound, relation, ctx),
                .Active => try self.noteDesignated(.active, compound, relation, ctx),
                .Focus => try self.noteDesignated(.focus, compound, relation, ctx),
                .FocusWithin => try self.noteDesignated(.focus_within, compound, relation, ctx),
                .FocusVisible => try self.noteDesignated(.focus_visible, compound, relation, ctx),
                .Target => try self.noteDesignated(.target, compound, relation, ctx),
                .Lang => self.notePseudo(.lang, relation, ctx),
                .Dir => self.notePseudo(.dir, relation, ctx),
                .Heading => self.notePseudo(.heading, relation, ctx),
                .Playing, .Paused, .Seeking, .Buffering, .Stalled, .Muted, .VolumeLocked => self.notePseudo(.media, relation, ctx),
                .Defined => self.notePseudo(.defined, relation, ctx),
                .State => self.notePseudo(.custom_state, relation, ctx),
                .ActiveViewTransition, .ActiveViewTransitionType => self.notePseudo(.view_transition, relation, ctx),
                // WebKit computeSubSelectorMatchElement: AnySibling.
                .NthChild, .NthLastChild => |pattern| {
                    if (pseudo.kind == .NthChild) try self.noteStructural("forward", relation, ctx) else try self.noteStructural("backward", relation, ctx);
                    if (pattern.of) |list| {
                        if (ctx == .has and hasComplex(list)) self.bounds.unbounded |= self.argument;
                        // What S is matched against is not the element of the
                        // compounds around it alone.
                        const around = self.around;
                        const host = self.host;
                        self.around = .whole;
                        self.host = null;
                        defer {
                            self.around = around;
                            self.host = host;
                        }
                        // S is matched against the element's siblings:
                        // their descendants match on it too unless the
                        // compound is the subject.
                        try self.addList(list, if (relation == .self) .any else .any_subtree, ctx);
                        // And against the element itself, which S counts
                        // and the compound matches: a change of a name in S
                        // moves its own index among "the list composed of
                        // their inclusive siblings that match the selector
                        // list S" (Selectors 4 13.3.1), so in an ancestor
                        // position its descendants match on it as well -
                        // the rule's subject, through the name's descendant
                        // set (GitHub #623). Blink's RuleInvalidationData
                        // Visitor makes an :nth-child left of a combinator
                        // invalidate the whole subtree, with a TODO to
                        // extract the compound's features instead (core/css/
                        // invalidation/rule_invalidation_data_visitor.cc,
                        // chromium e82046791d66): this is that narrowing. And
                        // beside the subject's ancestor too: another element's
                        // index moves with it, `i:nth-child(odd of .a) + b u`, and
                        // the one beside that may be the element itself.
                        if (relation.hasSubtree()) try self.addList(list, .ancestor, ctx);
                    }
                },
                // A :host() argument, of the compound that the rule is for (`:host(.open)`) or of an ancestor's
                // (`:host(.open) > p`): the host, or what the rule names in its shadow tree.
                .Host => |maybe| if (maybe) |list| {
                    const around = self.around;
                    const host = self.host;
                    defer {
                        self.around = around;
                        self.host = host;
                    }
                    self.around = .host;
                    self.host = relation;
                    try self.addList(list, if (relation == .self) .self else .ancestor, ctx);
                },
                else => {},
            },
            .PseudoElement => |pseudo| {
                if (pseudo.part_names.len != 0 or std.mem.eql(u8, pseudo.name, "part")) self.uses_part = true;
                if (pseudo.argument) |list| try self.addList(list, relation, ctx);
            },
            .Type => |type_selector| if (ctx == .has) try self.noteArgumentTag(type_selector.lower_name),
            .Universal, .NamespaceURI => {},
        };
    }

    /// Whether a :has() argument's compound names a class, id, attribute
    /// or type - itself, or through an :is() or :where() whose every
    /// argument is a compound that does (Blink's
    /// AddValueOfSimpleSelectorInHasArgument returning true). One that does
    /// not (`*`, a pseudo-class alone, :not()) matches elements no name
    /// tells apart: `argument_universal`.
    fn carriesValue(compound: *const selector.CompoundSelector, last: *selector.nesting.Last(bool)) bool {
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Class, .Id, .Attribute, .NamespacedAttribute, .Type => return true,
            .PseudoClass => |pseudo| switch (pseudo.kind) {
                .Is, .Where => |list| if (eachCarriesValue(list, last)) return true,
                else => {},
            },
            else => {},
        };
        return false;
    }

    fn eachCarriesValue(list: *const selector.SelectorList, last: *selector.nesting.Last(bool)) bool {
        if (last.of(list)) |known| return known;
        for (list.selectors) |*complex| {
            if (complex.combinators.len != 0 or !carriesValue(&complex.compound, last)) return last.keep(list, false);
        }
        return last.keep(list, true);
    }

    /// Whether `list` holds a complex selector (one with a combinator).
    fn hasComplex(list: *const selector.SelectorList) bool {
        for (list.selectors) |*complex| if (complex.combinators.len != 0) return true;
        return false;
    }

    fn noteArgumentTag(self: *Features, lower_name: []const u8) Allocator.Error!void {
        if (self.argument_tags.getPtr(lower_name)) |arguments| {
            arguments.* |= self.argument;
            return;
        }
        const owned = try self.allocator.dupe(u8, lower_name);
        errdefer self.allocator.free(owned);
        try self.argument_tags.put(self.allocator, owned, self.argument);
    }

    fn note(self: *Features, kind: Kind, name: []const u8, relation: Outer, ctx: Context) Allocator.Error!void {
        const add: Relation = switch (ctx) {
            .plain => if (relation == .self) return self.own.add(kind, name) else relationFor(relation),
            .has => .{ .in_has = true },
            .scope => .{ .document = true },
        };
        var buffer: [key_capacity]u8 = undefined;
        const key = keyOf(&buffer, kind, name) orelse {
            // Too long to key: every change of its kind is the document's.
            self.opaque_selector = true;
            return;
        };
        const entry = try self.names.getOrPut(self.allocator, key);
        // Whether a change of the name reaches more than it did.
        var grew = !entry.found_existing;
        if (entry.found_existing) {
            const merged = entry.value_ptr.merge(add);
            grew = merged != entry.value_ptr.*;
            entry.value_ptr.* = merged;
        } else {
            entry.key_ptr.* = self.allocator.dupe(u8, key) catch |err| {
                self.names.removeByPtr(entry.key_ptr);
                return err;
            };
            entry.value_ptr.* = add;
        }
        if (ctx == .has) {
            const arguments = try self.argument_names.getOrPutValue(self.allocator, entry.key_ptr.*, 0);
            if (arguments.value_ptr.* & self.argument == 0) grew = true;
            arguments.value_ptr.* |= self.argument;
        }
        // A name in an ancestor position: its descendant set gets this
        // rule's subject.
        if (ctx == .plain and relation == .ancestor) {
            const set = self.descendant_sets.get(entry.key_ptr.*) orelse new: {
                const made = try self.allocator.create(Subjects);
                errdefer self.allocator.destroy(made);
                made.* = .{};
                try self.descendant_sets.putNoClobber(self.allocator, entry.key_ptr.*, made);
                grew = true;
                break :new made;
            };
            try self.addSubject(set);
        }
        if (grew and self.numbers != null) try self.fresh.append(self.allocator, entry.key_ptr.*);
    }

    /// Add the current rule's subject to `set`.
    fn addSubject(self: *Features, set: *Subjects) Allocator.Error!void {
        return self.addSubjectTo(set, self.subject);
    }

    fn addSubjectTo(self: *Features, set: *Subjects, subject: Subject) Allocator.Error!void {
        if (set.whole) return;
        switch (subject) {
            .whole => {
                set.whole = true;
                set.keys.clearAndFree(self.allocator);
            },
            .keys => |keys| for (keys.items[0..keys.len]) |key| {
                try set.keys.put(self.allocator, key, {});
                set.kinds.include(key);
            },
        }
    }

    /// The subject feature of the nearest compound of `complex` that names something
    /// and that an element of its subject is in: one before a descendant or a child
    /// combinator. (One before a sibling combinator is beside it, and what that one is
    /// in the subject is in as well.) Blink has the subtree of a name for these
    /// (InvalidationSet::SetWholeSubtreeInvalid).
    fn nearestAround(self: *Features, complex: *const selector.ComplexSelector) Allocator.Error!Subject {
        for (complex.combinators) |*pair| switch (pair.combinator) {
            .Descendant, .Child => {
                const names = try self.subjectOf(&pair.compound);
                if (names != .whole) return names;
            },
            .NextSibling, .SubsequentSibling => {},
        };
        return .whole;
    }

    /// The subject feature of a rule whose subject compound is `compound`
    /// (Blink's ExtractInvalidationSetFeaturesFromCompound, one feature
    /// rather than all): an id, else a class, else an attribute name, else
    /// a local name - each one every element the compound matches carries;
    /// `whole` when it names none (`*`, a pseudo-class alone).
    fn subjectOf(self: *Features, compound: *const selector.CompoundSelector) Allocator.Error!Subject {
        var keys: SubjectKeys = .{};
        if (!try self.addSubjectKeys(compound, &keys, 0, null)) return .whole;
        return .{ .keys = keys };
    }

    /// The keys of the last deep list that `&` stands for, in a walk that is in one; null where one of its selectors names none, or they are more than are held.
    const LastSubject = selector.nesting.Last(?SubjectKeys);

    /// The keys of each of `list`'s subject compounds into `keys`; false when one names none, or they are more than are held.
    fn addKeysOfEach(self: *Features, list: *const selector.SelectorList, keys: *SubjectKeys, depth: u8, last: ?*LastSubject) Allocator.Error!bool {
        if (list.selectors.len == 0) return false;
        for (list.selectors) |*complex| if (!try self.addSubjectKeys(&complex.compound, keys, depth, last)) return false;
        return true;
    }

    /// The same of a deep list: of each `&` of the rule's own compound they are looked for again, and once for all that are in it.
    noinline fn addKeysOfDeep(self: *Features, list: *const selector.SelectorList, keys: *SubjectKeys, depth: u8, last: ?*LastSubject) Allocator.Error!bool {
        var first: LastSubject = .{};
        const known = last orelse &first;
        if (known.list != list) {
            var its: SubjectKeys = .{};
            const each = try self.addKeysOfEach(list, &its, depth, known);
            known.* = .{ .list = list, .found = if (each) its else null };
        }
        const its = if (known.found) |*its| its else return false;
        for (its.items[0..its.len]) |key| if (!keys.add(key)) return false;
        return true;
    }

    /// The keys of `compound` (`Subject`) into `keys`; false when it names
    /// none, or more than `keys` holds.
    fn addSubjectKeys(self: *Features, compound: *const selector.CompoundSelector, keys: *SubjectKeys, depth: u8, last: ?*LastSubject) Allocator.Error!bool {
        var best: ?struct { kind: Kind, name: []const u8 } = null;
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Id => |id| best = .{ .kind = .id, .name = id.id },
            .Class => |class| if (best == null or best.?.kind != .id) {
                best = .{ .kind = .class, .name = class.class_name };
            },
            .Attribute => |attribute| if (best == null or best.?.kind == .tag) {
                best = .{ .kind = .attribute, .name = attribute.lower_name };
            },
            .NamespacedAttribute => |namespaced| if (best == null or best.?.kind == .tag) {
                best = .{ .kind = .attribute, .name = namespaced.attribute.lower_name };
            },
            .Type => |type_selector| if (best == null) {
                best = .{ .kind = .tag, .name = type_selector.lower_name };
            },
            else => {},
        };
        if (best) |found| {
            const key = try self.internSubjectKey(found.kind, found.name) orelse return false;
            return keys.add(key);
        }
        // An :is() or :where() whose every argument's subject compound names
        // something: one of theirs (NarrowToFeatures). Bounded in depth.
        if (depth == 4) return false;
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .PseudoClass => |pseudo| switch (pseudo.kind) {
                .Is, .Where => |list| {
                    const mark = keys.len;
                    if (if (list.isDeep()) try self.addKeysOfDeep(list, keys, depth + 1, last) else try self.addKeysOfEach(list, keys, depth + 1, last)) return true;
                    keys.len = mark;
                },
                // A hyperlink is an a or an area (element_data.isHyperlink). The browser's
                // own sheet asks whether one is pressed, and no other element is.
                .Link, .AnyLink, .Visited => {
                    const mark = keys.len;
                    for ([_][]const u8{ "a", "area" }) |tag| {
                        if (!keys.add(try self.internSubjectKey(.tag, tag) orelse break)) break;
                    } else return true;
                    keys.len = mark;
                },
                else => {},
            },
            else => {},
        };
        return false;
    }

    /// `kind`:`name` interned in `subject_keys`; null when too long to key.
    fn internSubjectKey(self: *Features, kind: Kind, name: []const u8) Allocator.Error!?[]const u8 {
        var buffer: [key_capacity]u8 = undefined;
        const key = keyOf(&buffer, kind, name) orelse return null;
        const entry = try self.subject_keys.getOrPut(self.allocator, key);
        if (!entry.found_existing) {
            entry.key_ptr.* = self.allocator.dupe(u8, key) catch |err| {
                self.subject_keys.removeByPtr(entry.key_ptr);
                return err;
            };
        }
        return entry.key_ptr.*;
    }

    /// Whether the change `of` may be of something that a rule's subject compound names (`own`): the attribute's name, or a
    /// class or an ID that the element had and has no more, or has now.
    fn mayNameOwn(self: *Features, of: *const AttributeChange, which: Modelled) bool {
        switch (which) {
            .class => {
                if (self.own.has(comptime OwnNames.bitsOf(.attribute, "class"))) return true;
                const table = attribute_values.tableOf(of.scope) orelse return true;
                var alone_before: [1]ValueId = undefined;
                var alone_after: [1]ValueId = undefined;
                const before = of.classesOf(of.old, &alone_before) orelse return true;
                const after = of.classesOf(of.new, &alone_after) orelse return true;
                // The classes that both begin with are none that came or went: all but one, where a script adds or takes one.
                var same: usize = 0;
                while (same < before.len and same < after.len and before[same] == after[same]) same += 1;
                for ([_][]const ValueId{ after[same..], before[same..] }, [_][]const ValueId{ before[same..], after[same..] }) |classes, others| {
                    for (classes) |class| if (std.mem.indexOfScalar(ValueId, others, class) == null and self.isOwn(of.scope, table, .class, class)) return true;
                }
                return false;
            },
            .id => {
                if (self.own.has(comptime OwnNames.bitsOf(.attribute, "id"))) return true;
                const table = attribute_values.tableOf(of.scope) orelse return true;
                for ([_]ValueId{ of.old, of.new }) |value| {
                    if (value == ValueId.none or value == .empty) continue;
                    if (self.isOwn(of.scope, table, .id, value)) return true;
                }
                return false;
            },
            .style => return true,
            .other => {
                const key = Numbers.keyFor(.attribute, @backingInt(of.name));
                // A static name's number is its own for good.
                const stamp = if (of.name.isStatic()) 0 else attribute_names.changesOf(of.scope);
                const said = self.own.said(key, stamp) orelse return self.askOwn(of.scope, key, stamp, .attribute, of.record.local_name);
                if (audits and said != self.own.mayHave(.attribute, of.record.local_name)) invariant.fail(@src(), "what is kept of an attribute's name is another name's");
                return said;
            },
        }
    }

    /// Whether a rule's subject compound may name `value` of `table`, a class or an ID.
    inline fn isOwn(self: *Features, scope: *runtime.BrowserScope, table: *const attribute_values.Table, kind: Kind, value: ValueId) bool {
        const key = Numbers.keyFor(kind, @backingInt(value));
        const said = self.own.said(key, table.records_freed) orelse return self.askOwn(scope, key, table.records_freed, kind, table.bytesOf(value));
        if (audits and said != self.own.mayHave(kind, table.bytesOf(value))) invariant.fail(@src(), "what is kept of a class or an ID is another value's");
        return said;
    }

    /// The same by its text, which is kept.
    noinline fn askOwn(self: *Features, scope: *runtime.BrowserScope, key: u64, stamp: u64, kind: Kind, text: []const u8) bool {
        TextQuestions.count(scope);
        const may_have = self.own.mayHave(kind, text);
        self.own.keep(key, stamp, may_have);
        return may_have;
    }

    /// Whether nothing reads what the change `of` is of: no selector (`own`, and `names`, which its caller asked), no attr(),
    /// and nothing else that a style is made from.
    fn isUnread(self: *Features, of: *const AttributeChange, which: Modelled) bool {
        return attribute_names.isReadByRulesAlone(of.name, of.record) and !readsAttributes(of.node) and !self.mayNameOwn(of, which);
    }

    /// What a name reaches. One too long to key is no selector's: `note` leaves the features of sheets that have such a name
    /// out of the model as a whole (`opaque_selector`), and a caller asks these only where they are in it.
    fn lookup(self: *const Features, kind: Kind, name: []const u8) Relation {
        var buffer: [key_capacity]u8 = undefined;
        const key = keyOf(&buffer, kind, name) orelse return .{};
        return self.names.get(key) orelse .{};
    }

    /// The arguments of :has() that name it.
    fn argumentsNaming(self: *const Features, kind: Kind, name: []const u8) Arguments {
        var buffer: [key_capacity]u8 = undefined;
        return self.argument_names.get(keyOf(&buffer, kind, name) orelse return 0) orelse 0;
    }
};

/// The names of `Features.names` by the numbers they have in the page's Browser: a class and an id as an attribute's value
/// (dom.attribute_values), an attribute's name (dom.attribute_names). Each number is held, so it stays its name's. A
/// change of a name that no selector mentions ends after one look here, with nothing built, lowered or hashed, and one
/// that is mentioned is found the same way. Blink's RuleInvalidationData and WebKit's RuleFeatureSet are maps from the
/// interned string itself, by its address.
///
/// Half of the places are empty, so a look at a number that is not there is short.
const Numbers = struct {
    scope: *runtime.BrowserScope,
    places: []Place,
    /// How many of them have a name.
    len: usize = 0,

    /// What a change of one name reaches.
    const Place = struct {
        /// The kind and the number; 0 for an empty place.
        key: u64 = 0,
        relation: Relation = .{},
        /// The name's descendant set, for one in an ancestor position.
        set: ?*Subjects = null,
        /// The arguments of :has() that name it.
        arguments: Arguments = 0,
    };

    fn of(features: *const Features, scope: *runtime.BrowserScope) Allocator.Error!Numbers {
        var self: Numbers = .{ .scope = scope, .places = try placesFor(features.allocator, features.names.count()) };
        errdefer self.deinit(features.allocator);
        var names = features.names.keyIterator();
        while (names.next()) |key| try self.put(features, key.*);
        return self;
    }

    /// Twice as many as `count`, all empty.
    fn placesFor(allocator: Allocator, count: usize) Allocator.Error![]Place {
        const places = try allocator.alloc(Place, std.math.ceilPowerOfTwo(usize, @max(16, 2 * count)) catch return error.OutOfMemory);
        @memset(places, .{});
        return places;
    }

    /// `keys`, those of `features`' names that came since these were made or that reach more by now: each has its number here, with what it reaches. The
    /// others stay as they are, so that a sheet that comes costs its own names and not those of all that are there (GitHub #2259).
    fn take(self: *Numbers, features: *const Features, keys: []const []const u8) Allocator.Error!void {
        if (2 * (self.len + keys.len) > self.places.len) {
            const before = self.places;
            // (Twice the names there are, so that not each sheet makes it anew.)
            self.places = try placesFor(features.allocator, 2 * (self.len + keys.len));
            for (before) |place| if (place.key != 0) {
                self.places[self.placeFor(place.key)] = place;
            };
            features.allocator.free(before);
        }
        for (keys) |key| try self.put(features, key);
    }

    /// The name `key` of `features`, with what it reaches now. There is room for it.
    fn put(self: *Numbers, features: *const Features, key: []const u8) Allocator.Error!void {
        @import("../work_counts.zig").add(.names_numbered);
        const kind = std.enums.fromInt(Kind, key[0]).?;
        const number: u32 = switch (kind) {
            .attribute => @backingInt(try attribute_names.intern(self.scope, null, null, key[2..])),
            .class, .id => @backingInt(try attribute_values.intern(self.scope, key[2..])),
            // A type selector's name is a subject's alone.
            .tag => return,
        };
        const place = &self.places[self.placeFor(keyFor(kind, number))];
        // (One hold of the number for its place.)
        if (place.key != 0) self.release(place.key) else self.len += 1;
        place.* = .{ .key = keyFor(kind, number), .relation = features.names.get(key).?, .set = features.descendant_sets.get(key), .arguments = features.argument_names.get(key) orelse 0 };
    }

    fn release(self: *const Numbers, key: u64) void {
        const number: u32 = @truncate(key);
        switch (std.enums.fromInt(Kind, @as(u8, @intCast(key >> 32))).?) {
            .attribute => attribute_names.release(self.scope, @fromBackingInt(number)),
            .class, .id => attribute_values.release(self.scope, @fromBackingInt(number)),
            .tag => invariant.fail(@src(), "the name of a type selector has a number"),
        }
    }

    fn deinit(self: Numbers, allocator: Allocator) void {
        for (self.places) |place| if (place.key != 0) self.release(place.key);
        allocator.free(self.places);
    }

    inline fn keyFor(kind: Kind, number: u32) u64 {
        return @as(u64, @backingInt(kind)) << 32 | number;
    }

    /// The place `key` has, or the empty one it would take.
    inline fn placeFor(self: Numbers, key: u64) usize {
        const last = self.places.len - 1;
        var at: usize = @intCast((key *% 0x9E37_79B9_7F4A_7C15) >> 32 & last);
        while (self.places[at].key != 0 and self.places[at].key != key) at = (at + 1) & last;
        return at;
    }

    /// The arguments of :has() that name the name `number` of `kind`.
    inline fn argumentsNaming(self: Numbers, kind: Kind, number: u32) Arguments {
        return if (self.find(kind, number)) |place| place.arguments else 0;
    }

    /// What a change of the name `number` of `kind` reaches; null when no selector mentions it.
    inline fn find(self: Numbers, kind: Kind, number: u32) ?*const Place {
        const place = &self.places[self.placeFor(keyFor(kind, number))];
        return if (place.key == 0) null else place;
    }
};

const key_capacity = 256;

fn keyOf(buffer: *[key_capacity]u8, kind: Kind, name: []const u8) ?[]const u8 {
    if (name.len + 2 > buffer.len) return null;
    buffer[0] = @backingInt(kind);
    buffer[1] = ':';
    _ = std.ascii.lowerString(buffer[2..][0..name.len], name);
    return buffer[0 .. name.len + 2];
}

/// The attributes whose every effect on a style is through selectors that
/// name them, attr(), or the element's own declarations or presentational
/// hint - an allowlist, whose default (null) is document-wide:
/// - class and id (whose matching, Selectors 4 6.6 and 6.7, reads them) and
///   the style attribute;
/// - the author's data-* (HTML 3.2.6.6: "intended to store custom data ...
///   no more appropriate attributes or elements") and aria-* (no
///   pseudo-class or hint reads them);
/// - [ruling stylerecalc1-2], each reviewed against the pseudo-classes
///   (selector_matching.zig, html_pseudo_classes.zig, focus_matching.zig),
///   the hints (html-hints.css, resource_loading, font_hints, svg_hints) and
///   the UA rules (in `Features`): title, role, alt, src, srcset, sizes,
///   nonce, loading, decoding, crossorigin, referrerpolicy, integrity,
///   async, defer and http-equiv read by none of them - a style or link's
///   title, a stylesheet link's crossorigin or integrity and a media src
///   move the sheets or the media state by their owners' own paths; and
///   width and height of an HTML element, whose only other effect is its own
///   presentational hint (Blink's IsPresentationAttribute maps them onto the
///   element's own style).
/// Not: `content` (a meta element's color-scheme, which the next read pulls
/// and which moves the generation mid-update), width and height of an SVG
/// or MathML element (SVG presentation attributes, which a use element's
/// instance follows), and every attribute not listed.
const Modelled = enum { class, id, style, other };

/// The attribute-driven pseudo-classes, grouped by the attributes that
/// drive them (`readersOf`).
const PseudoGroup = enum(u5) { link, disabled, checked, default, indeterminate, required, read_write, placeholder, validity, range, open, popover, lang, dir, heading, media, defined, custom_state, view_transition };

pub const PseudoGroups = packed struct(u32) {
    link: bool = false,
    disabled: bool = false,
    checked: bool = false,
    default: bool = false,
    indeterminate: bool = false,
    required: bool = false,
    read_write: bool = false,
    placeholder: bool = false,
    validity: bool = false,
    range: bool = false,
    open: bool = false,
    popover: bool = false,
    lang: bool = false,
    dir: bool = false,
    heading: bool = false,
    media: bool = false,
    defined: bool = false,
    custom_state: bool = false,
    view_transition: bool = false,
    _: u13 = 0,

    comptime {
        for (@typeInfo(PseudoGroup).@"enum".field_names, @typeInfo(PseudoGroup).@"enum".field_values) |name, value| {
            if (@bitOffsetOf(PseudoGroups, name) != value) @compileError("PseudoGroups has " ++ name ++ " at another place than PseudoGroup");
        }
    }
};

/// One attribute's change, by numbers: the attribute's name, and the values it had and has, `.none` for null. The name and
/// the values are held by others for as long as the change is handled.
const AttributeChange = struct {
    node: *NodeBase,
    scope: *runtime.BrowserScope,
    name: NameId,
    /// What `name` names.
    record: *const attribute_names.QualifiedName,
    old: ValueId,
    new: ValueId,

    const class_name = attribute_names.comptimeLocalId("class");
    const id_name = attribute_names.comptimeLocalId("id");
    const style_name = attribute_names.comptimeLocalId("style");

    /// The names in no namespace that `readersOf` has a row for. Any other is read by the selectors that mention it alone.
    const rows: NameSet = .of(&.{
        "class",   "id",       "style",       "lang",        "dir",      "href",        "headingoffset",   "headingreset",   "link",  "vlink",   "alink",     "name",
        "content", "border",   "cellpadding", "cellspacing", "rules",    "frame",       "contenteditable", "exportparts",    "open",  "popover", "disabled",  "type",
        "checked", "selected", "value",       "required",    "readonly", "placeholder", "min",             "max",            "step",  "pattern", "minlength", "maxlength",
        "low",     "high",     "bordercolor", "multiple",    "size",     "form",        "novalidate",      "formnovalidate", "label", "list",    "optimum",
    });
    /// The static names in no namespace that ASCII lowercase changes, SVG's: a sheet's names are in lower case.
    const mixed_case: NameSet = .of(mixed: {
        @setEvalBranchQuota(1_000_000);
        var list: []const []const u8 = &.{};
        for (attribute_names.names) |name| {
            for (name) |byte| if (std.ascii.isUpper(byte)) {
                list = list ++ .{name};
                break;
            };
        }
        break :mixed list;
    });

    fn textOf(self: *const AttributeChange, value: ValueId) ?[]const u8 {
        if (value == ValueId.none) return null;
        // A style attribute's value that nobody has read has no text yet (GitHub #766), and none is asked for: what reads
        // that attribute is told by its name (`readersOf`, `changeByText`).
        if (value == .unwritten) return "";
        return attribute_values.bytesIn(attribute_values.tableOf(self.scope), value);
    }

    /// Whether the name is a static one in no namespace, whose answers are in the sets above.
    inline fn isStaticLocal(self: *const AttributeChange) bool {
        return self.name.isStatic() and @backingInt(self.name) < attribute_names.names.len;
    }

    /// `readersOf`: by text for a name that has a row, or is in a namespace.
    inline fn readers(self: *const AttributeChange) Readers {
        const found: Readers = if (self.name == class_name)
            .{ .which = .class }
        else if (self.name == id_name)
            .{ .which = .id }
        else if (self.name == style_name)
            .{ .which = .style }
        else if (if (self.isStaticLocal()) rows.has(self.name) else self.name.isStatic() or !self.record.plain)
            self.readersByText()
        else
            .{};
        if (audits and !std.meta.eql(found, self.readersAsBefore())) invariant.fail(@src(), "who reads an attribute is not what its name as text says");
        return found;
    }

    noinline fn readersByText(self: *const AttributeChange) Readers {
        TextQuestions.count(self.scope);
        return self.readersAsBefore();
    }

    fn readersAsBefore(self: *const AttributeChange) Readers {
        return readersOf(self.node.instance(), self.record.local_name, self.record.namespace_uri, self.textOf(self.old), self.textOf(self.new));
    }

    /// The name's number among the sheets' names; null for a name that has none, which is asked for as text.
    inline fn nameNumber(self: *const AttributeChange) ?u32 {
        if (self.isStaticLocal()) {
            if (mixed_case.has(self.name)) return null;
        } else if (self.name.isStatic() or !self.record.plain) return null;
        return @backingInt(self.name);
    }

    /// The number that `value`, an ID or one class, has among the sheets' names, which are in lower case: a class or an ID with
    /// an upper-case letter is asked for as the one in lower case, which is made once. Null without the memory for that.
    inline fn numberOf(self: *const AttributeChange, value: ValueId) ?u32 {
        return @backingInt(if (value.isLowercase()) value else self.lowercaseOf(value) orelse return null);
    }

    noinline fn lowercaseOf(self: *const AttributeChange, value: ValueId) ?ValueId {
        const table = attribute_values.classTable(self.scope) orelse return null;
        return table.foldedOf(value) catch null;
    }

    /// The classes of `value`, as they are written: null without the memory for the list. `alone` is the room for one.
    inline fn classesOf(self: *const AttributeChange, value: ValueId, alone: *[1]ValueId) ?[]const ValueId {
        if (value == ValueId.none or value == .empty) return &.{};
        if (value.isOneToken()) {
            alone[0] = value;
            return alone;
        }
        const table = attribute_values.classTable(self.scope) orelse return null;
        return (table.classNames(value) catch return null).tokens();
    }

    /// Whether two classes that the element had, and has, have changed places. (So it is too without the memory to look.)
    fn putsInAnotherOrder(self: *const AttributeChange) bool {
        var alone_before: [1]ValueId = undefined;
        var alone_after: [1]ValueId = undefined;
        const before = self.classesOf(self.old, &alone_before) orelse return true;
        const after = self.classesOf(self.new, &alone_after) orelse return true;
        var last: usize = 0;
        for (before) |class| {
            const at = std.mem.indexOfScalar(ValueId, after, class) orelse continue;
            if (at < last) return true;
            last = at;
        }
        return false;
    }

    /// Whether some selector may mention the attribute's name, or a class or an ID that it had or has: a look at each by
    /// its number. False is the answer for nearly every change.
    inline fn isMentioned(self: *const AttributeChange, numbers: *const Numbers, which: Modelled) bool {
        if (numbers.find(.attribute, self.nameNumber() orelse return true) != null) return true;
        switch (which) {
            .class => for ([_]ValueId{ self.old, self.new }) |value| {
                var alone: [1]ValueId = undefined;
                for (self.classesOf(value, &alone) orelse return true) |class| if (numbers.find(.class, self.numberOf(class) orelse return true) != null) return true;
            },
            .id => for ([_]ValueId{ self.old, self.new }) |value| {
                if (value == ValueId.none or value == .empty) continue;
                if (numbers.find(.id, self.numberOf(value) orelse return true) != null) return true;
            },
            .style, .other => {},
        }
        return false;
    }
};

/// What reads an attribute of an element ([ruling stylerecalc1-13], the
/// audited reader table; it replaces ruling stylerecalc1-2's allowlist,
/// whose default was the whole document). Every attribute is read by the
/// selectors naming it (keyed by its local name, as Blink's
/// StyleEngine::AttributeChangedForElement keys every attribute, namespaced
/// or not), and the element itself is always invalidated - which covers
/// every reader of the element's own style: presentational hints (Blink's
/// IsPresentationAttribute / CollectStyleForPresentationAttribute), SVG
/// presentation attributes (SVGElement::CollectStyleForPresentationAttribute),
/// the style attribute. The rows are the readers beyond the element: the
/// pseudo-classes an attribute drives (Blink's per-element
/// PseudoStateChanged calls in ParseAttribute), inherited state (its
/// subtree), and the few attributes that reach the whole document. The
/// attribute oracle in tests/html/stylerecalc1_forced_read_test.zig checks
/// the table against a full recompute; a reader it finds gets a row.
const Readers = struct {
    which: Modelled = .other,
    pseudo: PseudoGroups = .{},
    /// The element's subtree reads it (an inherited state).
    subtree: bool = false,
    /// A state of another element may hang on it, a form's or one of its
    /// radio group's (`form_invalidation.attributeChanged`).
    form: bool = false,
    /// It may change a dir=auto ancestor's direction.
    auto_dir_ancestor: bool = false,
    /// The whole document reads it.
    document: bool = false,

    /// Whether nothing reads it but the selectors that mention it.
    inline fn isNobodyElse(self: *const Readers) bool {
        return @as(u32, @bitCast(self.pseudo)) == 0 and !self.subtree and !self.form and !self.auto_dir_ancestor and !self.document;
    }
};

const html_ns = "http://www.w3.org/1999/xhtml";
const svg_ns = "http://www.w3.org/2000/svg";
const xlink_ns = "http://www.w3.org/1999/xlink";
const xml_ns = "http://www.w3.org/XML/1998/namespace";

fn readersOf(element: *runtime.Instance, local_name: []const u8, namespace: ?[]const u8, old: ?[]const u8, new: ?[]const u8) Readers {
    const data = element_data.of(element) orelse return .{ .document = true };
    const element_ns = data.namespaceSlice() orelse "";
    const html = std.mem.eql(u8, element_ns, html_ns);
    const svg = std.mem.eql(u8, element_ns, svg_ns);
    const tag = data.localName();
    const is = struct {
        fn eq(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.eq;
    // A namespaced attribute: xml:lang reads as lang (Blink
    // Element::AttributeChanged: xml:lang -> PseudoStateChanged(kPseudoLang)
    // for this and descendants), xlink:href on an SVG a as href (its :link);
    // the rest - xmlns declarations, xml:space, xlink:title - by the
    // selectors naming them.
    if (namespace) |ns| {
        if (is(ns, xml_ns) and is(local_name, "lang")) return .{ .pseudo = .{ .lang = true }, .subtree = true };
        if (is(ns, xlink_ns) and is(local_name, "href") and svg) return .{ .pseudo = .{ .link = true } };
        return .{};
    }
    if (is(local_name, "class")) return .{ .which = .class };
    if (is(local_name, "id")) return .{ .which = .id };
    if (is(local_name, "style")) return .{ .which = .style };
    // :lang() of the element and every descendant without its own (Blink
    // Element::AttributeChanged, kLangAttr: PseudoStateChangedForThisAndDescendants).
    if (is(local_name, "lang")) return .{ .pseudo = .{ .lang = true }, .subtree = true };
    // :dir() of the element and its descendants, and a dir=auto ancestor's
    // direction, which skips descendants with a dir attribute (Blink
    // HTMLElement::DirAttributeChanged and
    // AdjustDirectionalityIfNeededAfterChildAttributeChanged).
    if (is(local_name, "dir")) return .{ .pseudo = .{ .dir = true }, .subtree = true, .auto_dir_ancestor = true };
    // The slot a light child is assigned to, or a slot's name: the
    // assignment (Blink Element::SlotAttributeChanged and HTMLSlotElement's
    // name -> slot assignment recalc), whose change reaches the nodes it
    // moves (slotAssignmentChanged); beyond it, only the selectors naming
    // the attribute.
    if (is(local_name, "slot")) return .{};
    if (svg) {
        // An SVG a's link (Blink SVGAElement::SvgAttributeChanged ->
        // PseudoStateChanged(kPseudoLink)).
        if (is(local_name, "href") and is(tag, "a")) return .{ .pseudo = .{ .link = true } };
        return .{};
    }
    if (!html) return .{};
    if (is(tag, "slot") and is(local_name, "name")) return .{};
    // The computed heading levels of the element's shadow-including
    // descendant headings, which add every HTML ancestor's headingoffset up
    // to the first with headingreset (HTML "get an element's computed
    // heading offset"; :heading()): WebKit HTMLElement::attributeChanged,
    // headingoffset / headingreset ->
    // updateEffectiveHeadingOffsetForElementAndDescendants; Gecko
    // nsGenericHTMLElement::AfterSetAttr -> UpdateHeadingElementsOffsetChange
    // ("all shadow-including descendant heading elements should be
    // updated").
    if (is(local_name, "headingoffset") or is(local_name, "headingreset")) return .{ .pseudo = .{ .heading = true }, .subtree = true };
    // A hyperlink's :link / :any-link / :visited (Blink HTMLAnchorElement::
    // ParseAttribute and HTMLAreaElement: PseudoStateChanged(kPseudoLink)).
    if (is(local_name, "href") and (is(tag, "a") or is(tag, "area") or is(tag, "link"))) return .{ .pseudo = .{ .link = true } };
    // The base URL every relative URL resolves against.
    if (is(local_name, "href") and is(tag, "base")) return .{ .document = true };
    // The body's link colors (Blink HTMLBodyElement::ParseAttribute: link,
    // vlink, alink set the document's TextLinkColors and restyle all).
    if (is(tag, "body") and (is(local_name, "link") or is(local_name, "vlink") or is(local_name, "alink"))) return .{ .document = true };
    // A color-scheme meta: the root's used color scheme (Blink
    // HTMLMetaElement::NameRemoved / ProcessContent -> ColorSchemeMetaChanged).
    if (is(tag, "meta") and (is(local_name, "name") or is(local_name, "content"))) {
        const named = data.findValue(null, "name") orelse "";
        const was = if (is(local_name, "name")) old orelse "" else named;
        const now = if (is(local_name, "name")) new orelse "" else named;
        if (std.ascii.eqlIgnoreCase(was, "color-scheme") or std.ascii.eqlIgnoreCase(now, "color-scheme")) return .{ .document = true };
        return .{};
    }
    // A table's borders, padding and spacing style its cells (Blink
    // HTMLTableElement::ParseAttribute -> SetNeedsTableStyleRecalc and
    // AdditionalCellStyle). Crane has no cellpadding hint yet (GitHub #238):
    // the row stands for when it has.
    if (is(tag, "table") and (is(local_name, "border") or is(local_name, "cellpadding") or is(local_name, "cellspacing") or is(local_name, "rules") or is(local_name, "frame") or is(local_name, "bordercolor"))) return .{ .subtree = true };
    // Editing hosts' :read-write (Blink HTMLElement::ParseAttribute,
    // contenteditable -> PseudoStateChangedForThisAndDescendants).
    if (is(local_name, "contenteditable")) return .{ .pseudo = .{ .read_write = true }, .subtree = true };
    // Exported parts reach the host's shadow trees' ::part() matches.
    if (is(local_name, "exportparts")) return .{ .subtree = true };
    // A dialog's or details' openness; a popover's (Blink
    // HTMLDetailsElement / HTMLDialogElement ParseAttribute ->
    // PseudoStateChanged(kPseudoOpen); HTMLElement popover). On any other
    // element it is a name like another: `x-card[open]`.
    if (is(local_name, "open")) return if (is(tag, "details") or is(tag, "dialog")) .{ .pseudo = .{ .open = true }, .subtree = true } else .{};
    if (is(local_name, "popover")) return .{ .pseudo = .{ .popover = true } };
    // disabled: the element's and, for a fieldset, an optgroup or a select,
    // their descendants' :disabled / :enabled (Blink
    // HTMLFormControlElement::DisabledAttributeChanged,
    // HTMLFieldSetElement::DisabledAttributeChanged ->
    // InvalidateDisabledStateUnder, HTMLOptGroupElement).
    // A disabled control is barred from constraint validation, so it
    // matches neither :in-range nor :out-of-range (HTML's :in-range is for
    // candidates for constraint validation; Crane's range() reads
    // willValidate). An element that is no control has none of these
    // states: `x-button[disabled]`, unless it is form-associated.
    const form_control = is(tag, "input") or is(tag, "button") or is(tag, "select") or is(tag, "textarea") or is(tag, "option") or
        is(tag, "optgroup") or is(tag, "output") or is(tag, "fieldset") or is(tag, "form") or is(tag, "progress") or is(tag, "meter") or
        is(tag, "object") or @import("../custom_elements.zig").isFormAssociated(element);
    if (form_control and is(local_name, "disabled")) return .{
        .pseudo = .{ .disabled = true, .read_write = true, .validity = true, .default = true, .range = true },
        .subtree = is(tag, "fieldset") or is(tag, "optgroup") or is(tag, "select") or is(tag, "option"),
        .form = true,
    };
    // The form-control states (Blink HTMLInputElement::ParseAttribute and
    // its InputType, HTMLOptionElement, HTMLTextAreaElement,
    // HTMLSelectElement: PseudoStateChanged for each), and the form owner's
    // and radio group's when the sheets read them.
    if (form_control) {
        if (is(local_name, "type")) return .{ .pseudo = all_form_states, .subtree = true, .form = true };
        if (is(local_name, "checked") or is(local_name, "selected")) return .{ .pseudo = .{ .checked = true, .default = true, .indeterminate = true, .validity = true }, .subtree = is(tag, "option"), .form = true };
        if (is(local_name, "value")) return .{ .pseudo = .{ .placeholder = true, .validity = true, .range = true, .indeterminate = true, .checked = true }, .subtree = is(tag, "option"), .form = true };
        if (is(local_name, "name")) return .{ .pseudo = .{ .checked = true, .indeterminate = true, .validity = true }, .form = true };
        if (is(local_name, "required")) return .{ .pseudo = .{ .required = true, .validity = true }, .form = true };
        // "A readonly input matches neither :in-range nor :out-of-range"
        // (Blink HTMLInputElement::ParseAttribute, kReadonlyAttr ->
        // InputType::InRangeChanged).
        if (is(local_name, "readonly")) return .{ .pseudo = .{ .read_write = true, .validity = true, .range = true }, .form = true };
        if (is(local_name, "placeholder")) return .{ .pseudo = .{ .placeholder = true } };
        if (is(local_name, "min") or is(local_name, "max") or is(local_name, "step") or is(local_name, "pattern") or
            is(local_name, "minlength") or is(local_name, "maxlength") or is(local_name, "low") or is(local_name, "high") or is(local_name, "optimum"))
            return .{ .pseudo = .{ .validity = true, .range = true }, .form = true };
        if (is(local_name, "multiple") or is(local_name, "size")) return .{ .pseudo = .{ .validity = true }, .subtree = is(tag, "select"), .form = true };
        if (is(local_name, "form") or is(local_name, "novalidate") or is(local_name, "formnovalidate")) return .{ .pseudo = .{ .validity = true, .default = true }, .form = true };
        if (is(local_name, "label") or is(local_name, "list")) return .{ .subtree = is(tag, "option") or is(tag, "optgroup") };
    }
    return .{};
}

const all_form_states: PseudoGroups = .{
    .disabled = true,
    .checked = true,
    .default = true,
    .indeterminate = true,
    .required = true,
    .read_write = true,
    .placeholder = true,
    .validity = true,
    .range = true,
    .link = true,
    .open = true,
};

/// The nearest ancestor whose direction is auto and reads `node`'s
/// subtree's text - the walk stops at an ancestor with any other dir.
fn autoDirectionAncestor(node: *NodeBase) ?*NodeBase {
    var at = node.parent_node;
    while (at) |ancestor| : (at = ancestor.parent_node) {
        if (ancestor.node_type != NodeBase.ELEMENT_NODE) return null;
        const element = ancestor.registeredInstance() orelse return null;
        const data = element_data.of(element) orelse return null;
        if (data.findValue(null, "dir")) |dir| return if (std.ascii.eqlIgnoreCase(dir, "auto")) ancestor else null;
        if (std.mem.eql(u8, data.localName(), "bdi")) return ancestor;
    }
    return null;
}

/// What the change `of` reaches through the sheets' names (`Change`), each asked for by its number where it has one.
fn changeOf(features: *const Features, numbers: ?*const Numbers, which: Modelled, of: *const AttributeChange) Change {
    const found = byNumber: {
        const known = numbers orelse break :byNumber null;
        var change: Change = .{};
        change.addFound(known.find(.attribute, of.nameNumber() orelse break :byNumber null));
        switch (which) {
            .class => {
                var alone_before: [1]ValueId = undefined;
                var alone_after: [1]ValueId = undefined;
                const before = of.classesOf(of.old, &alone_before) orelse break :byNumber null;
                const after = of.classesOf(of.new, &alone_after) orelse break :byNumber null;
                for (after) |class| if (std.mem.indexOfScalar(ValueId, before, class) == null) change.addFound(known.find(.class, of.numberOf(class) orelse break :byNumber null));
                for (before) |class| if (std.mem.indexOfScalar(ValueId, after, class) == null) change.addFound(known.find(.class, of.numberOf(class) orelse break :byNumber null));
            },
            .id => for ([_]ValueId{ of.old, of.new }) |value| {
                if (value == ValueId.none or value == .empty) continue;
                change.addFound(known.find(.id, of.numberOf(value) orelse break :byNumber null));
            },
            .style, .other => {},
        }
        break :byNumber change;
    };
    if (found) |change| {
        if (audits and !change.eql(&changeAsBefore(features, which, of))) invariant.fail(@src(), "what an attribute's change reaches by the names' numbers is not what it reaches by their texts");
        return change;
    }
    TextQuestions.count(of.scope);
    return changeAsBefore(features, which, of);
}

fn changeAsBefore(features: *const Features, which: Modelled, of: *const AttributeChange) Change {
    return changeByText(features, which, of.record.local_name, of.textOf(of.old), of.textOf(of.new));
}

/// `changeOf` by the texts of the names.
fn changeByText(features: *const Features, which: Modelled, local_name: []const u8, old: ?[]const u8, new: ?[]const u8) Change {
    var change: Change = .{};
    change.add(features, .attribute, local_name);
    switch (which) {
        // Each class in one list and not the other (Blink's
        // ClassChangedForElement(old_classes, new_classes); WebKit's
        // computeClassChanges).
        .class => {
            const before = old orelse "";
            const after = new orelse "";
            var added: Tokens = .of(after);
            while (added.next()) |name| if (!hasToken(before, name)) change.add(features, .class, name);
            var removed: Tokens = .of(before);
            while (removed.next()) |name| if (!hasToken(after, name)) change.add(features, .class, name);
        },
        // The old id and the new (Blink's IdChangedForElement).
        .id => {
            const before = old orelse "";
            const after = new orelse "";
            if (!std.mem.eql(u8, before, after)) {
                if (before.len != 0) change.add(features, .id, before);
                if (after.len != 0) change.add(features, .id, after);
            }
        },
        .style, .other => {},
    }
    return change;
}

/// What one attribute change reaches through the names it changed: their
/// relations merged (`Features.names`), and the descendant sets of those in
/// an ancestor position (`Features.descendant_sets`) - each name keyed once
/// for both, its set looked up only when its relation says it has one
/// (`note` makes a set for exactly the names it gives `ancestor`).
const Change = struct {
    relation: Relation = .{},
    sets: SetList = .{},
    /// A set is the whole subtree (some subject names nothing), or the
    /// change reaches more sets than `SetList` holds.
    whole: bool = false,
    /// The arguments of :has() that name one of them.
    arguments: Arguments = 0,

    /// What a name reaches that was looked for by its number: `place`, or nothing for null.
    fn addFound(self: *Change, place: ?*const Numbers.Place) void {
        const reached = place orelse return;
        self.relation = self.relation.merge(reached.relation);
        self.arguments |= reached.arguments;
        if (!reached.relation.ancestor or self.whole) return;
        const set = reached.set orelse return;
        if (set.whole or !self.sets.add(set)) self.whole = true;
    }

    /// Debug: whether the two reach the same.
    fn eql(self: *const Change, other: *const Change) bool {
        return @as(u8, @bitCast(self.relation)) == @as(u8, @bitCast(other.relation)) and self.arguments == other.arguments and self.whole == other.whole and std.mem.eql(*Subjects, self.sets.items[0..self.sets.len], other.sets.items[0..other.sets.len]);
    }

    fn add(self: *Change, features: *const Features, kind: Kind, name: []const u8) void {
        var buffer: [key_capacity]u8 = undefined;
        const key = keyOf(&buffer, kind, name) orelse return; // no selector's (`Features.lookup`)
        const relation = features.names.get(key) orelse return;
        self.relation = self.relation.merge(relation);
        if (relation.in_has) self.arguments |= features.argument_names.get(key) orelse 0;
        if (!relation.ancestor or self.whole) return;
        const set = features.descendant_sets.get(key) orelse return;
        if (set.whole or !self.sets.add(set)) self.whole = true;
    }
};

/// The tokens of `list` split on ASCII whitespace (Infra's "split on ASCII
/// whitespace", which a class attribute's set is parsed by): what
/// std.mem.tokenizeAny over the five whitespace bytes yields, each byte
/// tested by one switch rather than a search of the delimiters - the walks
/// split every class attribute they pass.
const Tokens = struct {
    list: []const u8,
    at: usize = 0,

    fn of(list: []const u8) Tokens {
        return .{ .list = list };
    }

    fn next(self: *Tokens) ?[]const u8 {
        var i = self.at;
        while (i < self.list.len and isAsciiWhitespace(self.list[i])) i += 1;
        const start = i;
        while (i < self.list.len and !isAsciiWhitespace(self.list[i])) i += 1;
        self.at = i;
        return if (i == start) null else self.list[start..i];
    }
};

fn isAsciiWhitespace(byte: u8) bool {
    return switch (byte) {
        ' ', '\t', '\n', 0x0c, '\r' => true,
        else => false,
    };
}

fn hasToken(list: []const u8, token: []const u8) bool {
    var it: Tokens = .of(list);
    while (it.next()) |candidate| if (std.mem.eql(u8, candidate, token)) return true;
    return false;
}

/// Invalidate `node`'s cached style: its next read resolves it again (and,
/// through its serial, its descendants and pseudo-elements), and the next
/// step-16 update walks its subtree. Marks its shadow-including ancestors
/// for that walk up to the first already marked (WebKit
/// markAncestorsForInvalidatedStyle). False when an ancestor has no style
/// state to mark: the caller leaves the document's styles stale instead.
pub fn invalidate(node: *NodeBase, subject_only: bool) bool {
    return invalidateIn(node, node.getNodeDocument(), subject_only);
}

/// `invalidate` of a node whose document is `document_base`.
inline fn invalidateIn(node: *NodeBase, document_base: ?*NodeBase, subject_only: bool) bool {
    if (node.registeredInstance() == null) return false;
    // A laid-out document's layout reads the element's style again at its
    // next read; what reaches no box (a colour) changes nothing there
    // (GitHub #547). One bit test on a document never laid out.
    if (document_base) |document| layoutHears(node, document);
    const state = styleOf(node) orelse return true;
    return invalidateState(node, state, subject_only, null);
}

/// `node`, an element below `above` in the flat tree, reads a custom property that
/// has another value there (custom_carry.zig): its next read resolves it again, as
/// after a change of its own that no other element's rules name, and the next update
/// walks it. The ancestors are marked for that up to `above`, whose own mark leads
/// there, or whose update is the one under way. False when one cannot be.
pub fn markReader(node: *NodeBase, state: *element_style.ElementStyle, document: *NodeBase, above: *NodeBase) bool {
    layoutHears(node, document);
    return markReaderFor(node, state, above);
}

/// `markReader` for the style's sake: the layout is not told.
fn markReaderFor(node: *NodeBase, state: *element_style.ElementStyle, above: *NodeBase) bool {
    // The rules that match it are the ones that did: none matches by a custom
    // property but in a container's style query, and where one asks for a name that
    // changed, everything below is resolved (engine.carryCustoms).
    const rules_moved = state.known.rules_moved;
    defer state.known.rules_moved = rules_moved;
    return invalidateState(node, state, true, above);
}

/// `above`, an element of the document whose own node is `document`, has other
/// values than before for its children, and nothing below it matches otherwise:
/// its serial stands, and each child in the flat tree is resolved again at its next
/// read (`markReader`). Whatever a child has from it is in the child's own style, so
/// what is further below hears of it from that one, where it comes out as another
/// (GitHub #1929). (Its own pseudo-elements have been marked with it:
/// `invalidateState`.) False when a child cannot be marked. `tell`: the layout hears of
/// each, which no update under way comes to.
pub fn markChildren(above: *NodeBase, document: *NodeBase, tell: bool) bool {
    // (No mark below a slot leads an update to what is slotted in: it is a child of
    // the slot's host.)
    if (slot_helpers.slotState(above)) |slot| if (slot.assigned_nodes.items.len != 0) return false;
    var at = if (above.is_shadow_host) (@import("../tree_helpers.zig").shadowRootForHost(above) orelse return false).firstChild() else above.firstChild();
    while (at) |child| : (at = child.next_sibling) {
        if (child.node_type != NodeBase.ELEMENT_NODE or !child.child_facts.styled) continue;
        const state = element_style.existingOfNode(child) orelse continue;
        if (tell) layoutHears(child, document);
        if (!markReaderFor(child, state, above)) return false;
    }
    return true;
}

/// `invalidate` of the element `state` is of. `above`: an ancestor that needs no
/// mark, nor what is above it.
fn invalidateState(node: *NodeBase, state: *element_style.ElementStyle, subject_only: bool, above: ?*NodeBase) bool {
    // Nothing cached: the next read resolves it anyway, and no update since
    // the last one that resolved everything has (see engine.recalculateStyles).
    const cached = if (state.cached) |*c| c else return true;
    // Its serial may be kept only while every change that invalidated it
    // reached it as a subject alone (Cached.keep_serial).
    cached.keep_serial = if (cached.invalidated) cached.keep_serial and subject_only else subject_only;
    cached.invalidated = true;
    state.known.rules_moved = true;
    // Its pseudo-elements' styles too: a rule like `.a::before`, or an
    // attr() in one, depends on its classes and attributes even when its own
    // style does not, and they would otherwise stay valid under a kept serial.
    for (state.pseudo.items) |*p| p.cached.invalidated = true;
    return markForUpdate(node, state, above);
}

/// The next style update walks the subtree of the element `state` is of, and comes
/// to it (`invalidateState`).
fn markForUpdate(node: *NodeBase, state: *element_style.ElementStyle, above: ?*NodeBase) bool {
    state.walk.subtree = true;
    var at = node;
    while (shadowIncludingParentElement(at)) |parent| {
        if (parent == above) break;
        if (parent.registeredInstance() == null) return false;
        const parent_state = styleOf(parent) orelse return false;
        if (parent_state.walk.descendants) break;
        parent_state.walk.descendants = true;
        at = parent;
    }
    return true;
}

/// An effect moves the `display` of `element`, an element of the document that `engine` is of: the next update goes to it, and to all that
/// is in it where it has a box from there on, or has none.
pub fn boxMayGo(element: *runtime.Instance, engine: *engine_mod.StyleEngine) void {
    const rare = engine.rare orelse return;
    const node = instance_bridge.getNodeBase(element) orelse return;
    // One with no style yet hides nothing, and shows nothing that was hidden.
    const state = styleOf(node) orelse return;
    if (state.cached == null) return;
    if (!markForUpdate(node, state, null)) rare.animations.updated = null;
    rare.invalidation.pending = true;
    rare.invalidation.reached = true;
}

/// The content box of `container`, a size query container in `document`, is another
/// one (container_sizes.zig): each style in it that asked how large a container is
/// is stale, and the layout reads it again. Its own pseudo-elements are in it.
/// Whether there was any. One that asked for another container around it, or in it,
/// is made again for nothing: that is rare, and what it asked of whom is not kept.
pub fn containerSized(allocator: std.mem.Allocator, container: *NodeBase, document: *NodeBase) std.mem.Allocator.Error!bool {
    var any = false;
    if (styleOf(container)) |state| {
        var own = false;
        for (state.pseudo.items) |*p| if (p.cached.deps.container_size) {
            p.cached.invalidated = true;
            own = true;
        };
        if (own) {
            any = true;
            _ = markForUpdate(container, state, null);
            if (container.registeredInstance()) |element| layout_source.changedIn(document, element, .inherited);
        }
    }
    // What is in it is its flat subtree: an element in a slot of it is there too,
    // where its host is not.
    var roots: std.ArrayList(*NodeBase) = .empty;
    defer roots.deinit(allocator);
    try roots.append(allocator, container);
    var i: usize = 0;
    while (i < roots.items.len) : (i += 1) {
        var walk = @import("../tree_helpers.zig").ShadowIncludingWalk.init(roots.items[i]);
        while (walk.next()) |node| {
            if (node.node_type != NodeBase.ELEMENT_NODE) continue;
            if (slot_helpers.slotState(node)) |slot| for (slot.assigned_nodes.items) |ref| {
                const assigned = ref.get() orelse continue;
                if (assigned.node_type != NodeBase.ELEMENT_NODE or std.mem.indexOfScalar(*NodeBase, roots.items, assigned) != null) continue;
                try roots.append(allocator, assigned);
            };
            if (node == container) continue;
            const state = styleOf(node) orelse continue;
            const asked = asked: {
                if (state.cached) |cached| if (cached.deps.container_size) break :asked true;
                break :asked for (state.pseudo.items) |p| {
                    if (p.cached.deps.container_size) break true;
                } else false;
            };
            if (!asked) continue;
            any = true;
            layoutHears(node, document);
            _ = invalidateState(node, state, true, null);
        }
    }
    return any;
}

/// A font of `document` is there that was not, or the other way round: each style that has a length made of a font's figures is stale, and no
/// other (font_figures.zig). Whether there was any.
pub fn fontFiguresMoved(document: *NodeBase) bool {
    const laid_out = if (document.registeredInstance()) |instance| refcount.layoutWatched(instance) else false;
    var any = false;
    var walk = @import("../tree_helpers.zig").ShadowIncludingWalk.init(document);
    while (walk.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        const state = styleOf(node) orelse continue;
        const asked = (if (state.cached) |cached| cached.deps.font_figures else false) or for (state.pseudo.items) |p| {
            if (p.cached.deps.font_figures) break true;
        } else false;
        if (!asked) continue;
        any = true;
        if (laid_out) layoutHears(node, document);
        _ = invalidateState(node, state, true, null);
    }
    return any;
}

/// `node`'s style state if one was made for it, which the node says itself
/// first (NodeBase.ChildFacts.styled): most elements of a page that script
/// changes have none.
inline fn styleOf(node: *NodeBase) ?*element_style.ElementStyle {
    if (!node.child_facts.styled) {
        if (audits) if (node.registeredInstance()) |element| if (element_style.existingOf(element) != null) invariant.fail(@src(), "an element with a style state does not say so");
        return null;
    }
    return element_style.existingOfNode(node);
}

/// The change `of`, one of the classes of an element, leaves it the rules that it has. But they are found in the order of its classes, and what is kept of its last match has the order of
/// before (engine.KeptMatch; GitHub #2669). That is kept of one element: no other looks at its classes for it.
fn noteOrder(engine: *engine_mod.StyleEngine, of: *const AttributeChange) void {
    const kept = (engine.rare orelse return).kept_match orelse return;
    if (kept.node == of.node and of.putsInAnotherOrder()) kept.node = null;
}

/// Whether no style of `node` or of a pseudo-element of it is there: an attribute of its own that no other element's style asks
/// for makes none another, and the first style that it gets is made from what it has then. A page gives a new element its
/// classes and its data after it put it in the document as often as before.
inline fn hasNoStyle(node: *NodeBase) bool {
    const state = styleOf(node) orelse return true;
    return state.cached == null;
}

/// The layout of `document`, `node`'s, if it was laid out, reads its style again.
inline fn layoutHears(node: *NodeBase, document: *NodeBase) void {
    const counts = refcount.countsOfDocumentNode(document) orelse return;
    if (counts.version.layout_watch) layoutIsTold(node, document);
}

/// `layoutHears` for a change of `node`'s own style, which a script may write many
/// times before anything is laid out: once between two questions of the layout for
/// the document's revision (`StyleEngine.layoutAsks`).
inline fn layoutHearsOnce(node: *NodeBase, document: *NodeBase, engine: *engine_mod.StyleEngine) void {
    const counts = refcount.countsOfDocumentNode(document) orelse return;
    if (!counts.version.layout_watch) return;
    const rare = engine.rare orelse return layoutIsTold(node, document);
    if (rare.invalidation.layout_told == node) return;
    layoutIsTold(node, document);
    rare.invalidation.layout_told = node;
}

noinline fn layoutIsTold(node: *NodeBase, document: *NodeBase) void {
    layout_source.changedIn(document, node.registeredInstance() orelse return, .style);
}

/// Who tells the layout of `document`, if it was laid out, of the elements that a change of `root`'s names reaches: the next update of its
/// styles, which this is for, or the change itself (null).
fn tellsLater(root: *NodeBase) ?*engine_mod.StyleEngine.InvalidationState {
    const document = root.getNodeDocument() orelse return null;
    const counts = refcount.countsOfDocumentNode(document) orelse return null;
    if (!counts.version.layout_watch) return null;
    const engine = hooks.engineOf(document.registeredInstance() orelse return null) orelse return null;
    return engine.tellsLater();
}

/// `node`, whose cached style is `state`'s, was marked by a change of another element's names, and is of a document whose next update tells the
/// layout of it (`tellsLater`). False: the layout is to hear of it now, as of one without a style, without a box, or in a closed details, to
/// which no update comes; and of one that the marks above it do not lead to, as where those of an earlier change are still.
fn isToldLater(later: *engine_mod.StyleEngine.InvalidationState, node: *NodeBase, state: *const element_style.ElementStyle) bool {
    if ((if (state.cached) |*cached| cached.rendered else return false) != .yes) return false;
    var at = node;
    var leads = true;
    while (shadowIncludingParentElement(at)) |parent| : (at = parent) {
        const walk = (styleOf(parent) orelse return false).walk;
        if (!walk.descendants and !walk.subtree or details_contents.skips(parent, at)) return false;
        leads = leads and walk.descendants;
    }
    // One that is all to be styled leads an update to what is in it, and may have no mark for what is below (`engine.leftToStyle`), which is what
    // `tellMarked` goes by. A read of a size that makes no update had the old box then (GitHub #2495).
    if (!leads) {
        at = node;
        while (shadowIncludingParentElement(at)) |parent| : (at = parent) if (styleOf(parent)) |above| {
            above.walk.descendants = true;
        };
    }
    if (later.untold == 0) {
        later.last_untold = @max(1, later.last_untold +% 1);
        later.untold = later.last_untold;
    }
    return true;
}

/// The layout hears of each element in `root`, and of itself, whose style is marked and was made by no update since: the marks on what is above
/// them lead there.
pub fn tellMarked(root: *NodeBase) void {
    const document = if (root.node_type == NodeBase.DOCUMENT_NODE) root else root.getNodeDocument() orelse return;
    var at: ?*NodeBase = root;
    while (at) |node| {
        var descend = true;
        if (node.node_type == NodeBase.ELEMENT_NODE) {
            const state = styleOf(node);
            if (state) |own| if (own.walk.subtree) layoutIsTold(node, document);
            descend = node == root or if (state) |own| own.walk.descendants else false;
        }
        at = nextInSubtree(node, root, descend);
    }
}

/// ... and of every element in `root`: an update of them ended early.
pub fn tellAll(root: *NodeBase) void {
    const document = if (root.node_type == NodeBase.DOCUMENT_NODE) root else root.getNodeDocument() orelse return;
    var at: ?*NodeBase = root;
    while (at) |node| : (at = nextInSubtree(node, root, true)) if (node.node_type == NodeBase.ELEMENT_NODE) layoutIsTold(node, document);
}

/// The parent element in the shadow-including tree: a shadow root's host
/// for the elements at the top of its tree; null at the document.
fn shadowIncludingParentElement(node: *NodeBase) ?*NodeBase {
    const parent = node.parent_node orelse return null;
    switch (parent.node_type) {
        NodeBase.ELEMENT_NODE => return parent,
        NodeBase.DOCUMENT_FRAGMENT_NODE => {
            const root = parent.registeredInstance() orelse return null;
            if (root.vtable != &interfaces.ShadowRoot.vtable) return null;
            const host = interfaces.ShadowRoot.get_host(root) catch return null;
            return instance_bridge.getNodeBase(host);
        },
        else => return null,
    }
}

fn elementSibling(node: *NodeBase, comptime forward: bool) ?*NodeBase {
    var at = if (forward) node.next_sibling else node.previousSibling();
    while (at) |sibling| : (at = if (forward) sibling.next_sibling else sibling.previousSibling()) {
        if (sibling.node_type == NodeBase.ELEMENT_NODE) return sibling;
    }
    return null;
}

/// DOM "handle attribute changes" for `element`, after its node document's
/// tree version moved for the change (refcount.attributeChanged): the
/// change's cached styles invalidated, and the change handled - unless it
/// reaches what this does not model, when the tree version's move stands
/// and every style of the document is stale, as before.
///
/// `node` is the element's, `document` its node document's, and `old` and `new`
/// are the values' numbers (`AttributeChange`).
///
/// `record`: what `name` names, which the change has at hand, as it has the document.
///
/// Answers whether some style may be another than before: false only when it
/// is known that nothing read what changed.
pub fn attributeChanged(node: *NodeBase, document_base: *NodeBase, name: NameId, record: *const attribute_names.QualifiedName, old: ValueId, new: ValueId) bool {
    // A document whose style was never read has none cached: the move
    // costs nothing, and nothing here is looked up (NodeBase.DocumentBits.
    // styles_read; tests/perf's dom.setter-loop, dom.class-list).
    if (!document_base.documentBits().styles_read) return true;
    // An element out of the document has no style a read uses (Blink's
    // ShouldSkipInvalidationFor: !InActiveDocument), and the insertion that
    // brings it back invalidates it (markInserted): handled with nothing to
    // invalidate - script builds a new element's attributes before it
    // inserts it, and the read after the insertion would otherwise resolve
    // the document. First, and before any lookup but the cheap ones
    // (`readEngine`): tests/perf's dom.setter-loop and dom.class-list build
    // detached trees attribute by attribute.
    if (!node.is_connected) {
        detachedChangeHandled(document_base);
        return false;
    }
    const element = node.registeredInstance() orelse return true;
    const of: AttributeChange = .{ .node = node, .scope = runtime.BrowserScope.ofInstance(element), .name = name, .record = record, .old = old, .new = new };
    const reads = of.readers();
    if (reads.document) return true;
    const which = reads.which;
    const engine = engineOfNode(document_base) orelse return true;
    // A document whose style was never read has none cached: the move
    // costs nothing.
    if (!engine.hasActiveSheets()) return true;
    // Quotation marks are a language's (`quotes: auto`), and are written in boxes; and so are the places where a line of its text may end.
    if (reads.pseudo.lang and old != new) {
        if (generated_text.languageMoved(engine)) layout_source.changedIn(document_base, element, .style);
        if (engine.rare) |rare| if (rare.language_laid_out) layout_source.languageMoved(document_base, node);
    }
    // A change made while a style of the document resolves (an animated
    // attribute) is not modelled: Blink skips invalidation in style recalc
    // (StyleEngine::ShouldSkipInvalidationFor).
    if (engine.resolving) return true;
    // An attribute set to the value it had reaches no style: no selector,
    // attr() or declaration reads anything that changed (Blink's
    // Element::AttributeChanged returns for an unchanged class value, and
    // Element::WillModifyAttribute calls StyleEngine::
    // AttributeChangedForElement only when the values differ). Only the
    // style invalidation is skipped: DOM "change an attribute" still queued
    // its mutation record and custom element callback, and the attribute's
    // own change steps ran. A removal and an addition are each a change.
    // The style attribute is the exception: its text is parsed again
    // whatever it was (CSSOM's attribute change steps set the declarations
    // to the result of parsing it; Blink's Element::StyleAttributeChanged
    // and WebKit's StyledElement::styleAttributeChanged reparse and
    // invalidate unconditionally), and a relative URL in it resolves
    // against the base URL in force - so may a CSSOM change that serializes
    // to the text it had (css/cssom/css-style-attr-decl-block.html).
    if (which != .style and old == new) {
        engine.domChangesUnread(1);
        return false;
    }
    // An invalidated element's descendants and pseudo-elements follow it
    // through the serial chain: each cached style records its parent's
    // serial (Cached.parent_serial), and a parent resolved again takes a new
    // one. The serials are counted on the realm's animation registry
    // (effect_stack.nextStyleSerial: one counter per event loop, kept there
    // so the StyleEngine embedded in Document's state does not grow; made
    // first for an animated parent resolved alone, H-R3-ENGINE-KEY). Every
    // window realm of a Browser's tab has a registry - the tab's frame
    // clock's (browser/rendering.zig `framesOf`, made on first use) - so a
    // document with no browsing context in such a realm (DOMParser's,
    // createHTMLDocument's, a template's contents) is handled too. A realm
    // no event loop runs has none: tests/v8's standalone harness (and a
    // worker's realm, which has no styled document). There every serial is
    // 0, the chain never moves, and a parent resolved again would leave its
    // children cached - so every change stays document-wide, as before.
    if (!countsSerials(engine, document_base)) return true;
    // An element of a use element's shadow tree matches another tree's
    // sheets (svg_use_shadow.ruleSourceOf): its instance tree, whole
    // (invalidateUseTree).
    if (inUseShadowTreeOf(node, document_base)) {
        if (invalidateUseTree(node)) handled(engine);
        return true;
    }
    const features = featuresOf(engine) orelse return true;
    if (features.opaque_selector) return true;
    // A control elsewhere may name its form by the ID.
    var form_hears = false;
    if (which == .id and features.asksFor(form_invalidation.shared_states)) {
        features.noteSerial(node);
        form_hears = form_invalidation.idChanged(features, document_base, node, old, new) orelse return true;
    }
    const numbers = features.numbersIn(of.scope);
    // No selector reaches another element by the name or the values, and
    // nothing else reads the attribute: the element's own style is all there
    // is - a rule for the element itself, a presentational hint, or an attr().
    // None of them reads most of what script writes: a class or an ID that no
    // rule names, a page's own data-* names and aria-*. Such a change leaves
    // every style as it is, and marks none (`isUnread`). (Blink invalidates
    // for a name of an invalidation set, of IsPresentationAttribute or of an
    // element with HasAttributeDependentStyle, and for no other: StyleEngine::
    // AttributeChangedForElement, Element::AttributeChanged. Before, the
    // element was resolved again, and in a page with a transition the frame
    // that did it walked all of its children: GitHub #59.)
    if (reads.isNobodyElse()) if (numbers) |known| if (!of.isMentioned(known, which)) {
        if (audits and !changeAsBefore(features, which, &of).eql(&.{})) invariant.fail(@src(), "a change of names and values that no selector mentions reaches something by their texts");
        if (which == .style) {
            if (invalidateOwn(node, document_base, engine, styleOf(node))) handled(engine);
        } else if (hasNoStyle(node) or features.isUnread(&of, which)) {
            if (which == .class) noteOrder(engine, &of);
            if (!form_hears) {
                engine.domChangesUnread(1);
                return false;
            }
            handled(engine);
        } else if (invalidateIn(node, document_base, !isReadBelow(node))) handled(engine);
        return true;
    };
    // The serial this change's walk memos stand under (WalkMemo).
    features.noteSerial(node);
    var change = changeOf(features, numbers, which, &of);
    // A class more or less beside one that is mentioned, and no rule for it.
    if (change.relation == Relation{} and reads.isNobodyElse() and !form_hears and (hasNoStyle(node) or features.isUnread(&of, which))) {
        if (which == .class) noteOrder(engine, &of);
        engine.domChangesUnread(1);
        return false;
    }
    // What reads the attribute beyond the selectors naming it: the states
    // of the pseudo-classes it drives, where the sheets read them, and the
    // element's subtree for an inherited one (`readersOf`).
    if (reads.form and !form_invalidation.attributeChanged(features, document_base, node, name, old, new, reads.subtree)) return true;
    const pseudo = features.pseudoRelation(reads.pseudo);
    change.relation = change.relation.merge(pseudo);
    if (pseudo.in_has) change.arguments |= features.pseudoArguments(reads.pseudo);
    if (pseudo.ancestor or reads.subtree) {
        change.relation.ancestor = true;
        change.whole = true;
    }
    if (reads.auto_dir_ancestor) if (autoDirectionAncestor(node)) |ancestor| if (!textReaderChanged(features, ancestor)) return true;
    const relation = change.relation;
    if (relation.document) return true;
    // A :has() argument names it: the anchors above it and before it
    // (Blink's StyleEngine::ClassChangedForElement and its id and attribute
    // siblings -> InvalidateAncestorsOrSiblingsAffectedByHas with
    // ForAttributeOrPseudoStateChange; WebKit's ClassChangeInvalidation
    // through the :has() rule sets).
    if (relation.in_has) {
        if (change.arguments & features.bounds.unbounded != 0) return true;
        var anchors: Anchors = .{ .features = features };
        // A state the element's descendants take from it (`reads.subtree`:
        // lang, dir, headingoffset, a fieldset's disabled): the element is
        // an anchor above them as well, whose :has() rules reach its
        // siblings (Blink's PseudoStateChangedForThisAndDescendants and
        // Gecko's UpdateHeadingElementsOffsetChange change each
        // descendant's state, and each change invalidates that
        // descendant's :has() anchors - the element among them; WPT's
        // css/selectors/invalidation/heading-pseudo-class-in-has-with-
        // headingoffset.html, `#ancestor:has(:heading(1)) ~ #x`).
        if (reads.subtree) if (styleOf(node)) |state| if (!anchors.reached(node, state.structure, change.arguments & features.bounds.above, .around)) return true;
        const parent = node.parent_node orelse return true;
        if (!eachHasAnchor(&anchors, features, parent, elementSibling(node, false), change.arguments, Anchors.reached) or !anchors.end()) return true;
    }
    // A name in an ancestor position reaches, under the element, the
    // descendants its rules' subjects can match (`descendant_sets`): the
    // element then keeps its subtree's caches when its own style comes out
    // equal, and those descendants are invalidated one by one (Blink's
    // StyleInvalidator::Invalidate over the descendant invalidation sets;
    // WebKit's Invalidator::invalidateStyleForDescendants). A set some
    // subject names nothing in is the whole subtree, as before.
    const kept = !isReadBelow(node);
    const by_sets = relation.ancestor and kept and !change.whole;
    var own = relation;
    if (by_sets) own.ancestor = false;
    // Its style attribute's change reaches no other element through a selector:
    // it moves what the attribute declares for it, and the rules that matched it
    // still do, unless one names the attribute in its subject
    // (engine.styleAttributeNamed).
    const state = if (which == .style and relation == Relation{}) element_style.existingOf(element) else null;
    const rules_moved = if (state) |its| its.known.rules_moved else true;
    if (!invalidate(node, keepsSubtree(own) and kept)) return true;
    if (state) |its| its.known.rules_moved = rules_moved;
    if (by_sets and !invalidateDescendantsOnce(features, node, &change.sets)) return true;
    if (!invalidateSiblings(node, relation)) return true;
    handled(engine);
    return true;
}

/// A dynamic pseudo-class state of `element` changed with no DOM mutation
/// (engine.dynamicStateChanged: a form control's value, checkedness,
/// indeterminacy, validity or picker, a custom element's definition or
/// custom states, a media element's playback or muted state): the styles
/// that read the states the element's kind has (`stateGroupsOf`)
/// invalidated - the element, and what the sheets reach from it (its
/// siblings, its subtree, the :has() anchors above it) - and, when the
/// sheets read a state that others have by it, those: its form, the
/// fieldsets and the select around it, its radio group
/// (form_invalidation.stateChanged).
/// [ruling stylerecalc1-23]: Blink's Element::PseudoStateChanged per state,
/// keyed here by the element's kind rather than per call. Returns whether it
/// was handled; when not (what the invalidation does not model), the caller
/// makes every style of the document stale.
/// `node` is `element`'s, connected, `document_base` its document's own node
/// and `engine` that document's.
pub fn stateChanged(node: *NodeBase, element: *runtime.Instance, document_base: *NodeBase, engine: *engine_mod.StyleEngine) bool {
    if (!document_base.documentBits().styles_read) return true;
    if (!engine.hasActiveSheets()) return true;
    if (refcount.countsOfDocumentNode(document_base) == null) return false;
    if (engine.resolving) return false;
    if (!countsSerials(engine, document_base)) return false;
    if (inUseShadowTreeOf(node, document_base)) return invalidateUseTree(node);
    const features = featuresOf(engine) orelse return false;
    if (features.opaque_selector) return false;
    const kind = stateGroupsOf(node, element);
    features.noteSerial(node);
    if (!stateReaches(features, node, kind.groups)) return false;
    return !kind.form or form_invalidation.stateChanged(features, document_base, node);
}

/// The states an element's kind has (`stateChanged`): a form control's,
/// a media element's, a custom element's (its definition and custom
/// states), the document element's (a view transition of its document); `form` when a form owner's or radio group's state may follow.
fn stateGroupsOf(node: *const NodeBase, element: *runtime.Instance) struct { groups: PseudoGroups, form: bool } {
    var groups: PseudoGroups = .{ .defined = true, .custom_state = true, .view_transition = true };
    var form = false;
    const data = element_data.ofNode(node) orelse return .{ .groups = all_states, .form = true };
    // An input's or a button's is the state that changes most: its name's record says so.
    if (data.name.styling.reaches == .form) return .{ .groups = @bitCast(@as(u32, @bitCast(groups)) | @as(u32, @bitCast(all_form_states))), .form = true };
    const tag = data.localName();
    const is = struct {
        fn eq(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.eq;
    if (is(tag, "input") or is(tag, "button") or is(tag, "select") or is(tag, "textarea") or is(tag, "option") or
        is(tag, "optgroup") or is(tag, "output") or is(tag, "fieldset") or is(tag, "form") or is(tag, "progress") or
        is(tag, "meter") or is(tag, "object") or @import("../custom_elements.zig").isFormAssociated(element))
    {
        groups = @bitCast(@as(u32, @bitCast(groups)) | @as(u32, @bitCast(all_form_states)));
        form = true;
    }
    if (is(tag, "video") or is(tag, "audio")) groups.media = true;
    return .{ .groups = groups, .form = form };
}

const all_states: PseudoGroups = blk: {
    var groups = all_form_states;
    groups.media = true;
    groups.defined = true;
    groups.custom_state = true;
    groups.view_transition = true;
    break :blk groups;
};

/// The styles `node`'s state change in `groups` reaches, invalidated: the
/// element, and what the sheets' relations for those states reach from it.
pub fn stateReaches(features: *Features, node: *NodeBase, groups: PseudoGroups) bool {
    const relation = features.pseudoRelation(groups);
    if (relation.document) return false;
    if (relation.in_has) {
        const parent = node.parent_node orelse return false;
        if (!walkHasAnchors(features, parent, elementSibling(node, false), features.pseudoArguments(groups))) return false;
    }
    // What asks an ancestor for its validity is known by its rules' subjects,
    // as for a class (`attributeChanged`): a form may hold most of a page.
    const by_subjects = relation.ancestor and groups == PseudoGroups{ .validity = true } and !features.validity_subjects.whole;
    var own = relation;
    if (by_subjects) own.ancestor = false;
    if (!invalidate(node, keepsSubtree(own))) return false;
    if (by_subjects) {
        var sets: SetList = .{};
        _ = sets.add(&features.validity_subjects);
        if (!invalidateDescendantsOnce(features, node, &sets)) return false;
    }
    return invalidateSiblings(node, relation);
}

/// Elements in `node` have another state of `groups` than before, which a
/// :has() argument asks for: the anchors that can match by it are `node`, and
/// those above and before it (Blink's PseudoStateChangedForThisAndDescendants).
/// What is in `node` is the caller's to invalidate.
pub fn stateInsideReaches(features: *Features, node: *NodeBase, groups: PseudoGroups) bool {
    const asked = features.pseudoArguments(groups);
    if (asked & features.bounds.unbounded != 0) return false;
    var anchors: Anchors = .{ .features = features };
    if (styleOf(node)) |state| if (!anchors.reached(node, state.structure, asked & features.bounds.above, .around)) return false;
    return eachHasAnchor(&anchors, features, node.parent_node orelse return false, elementSibling(node, false), asked & features.bounds.deep, Anchors.reached) and anchors.end();
}

/// What the sheets of a document ask of a state that something designates an element to
/// (`Designation`), for its layout. A style that asked for the state is found stale by its
/// key whenever it is read (element_style.Key.singletons, StyleEngine.observeTopLayer),
/// and no mark is put on it: a mark would say that a style may be another where only the
/// pointer has been there and gone (GitHub #1090). The layout keeps
/// what it has read, and has to hear of each element that may be styled otherwise: a menu
/// that `.menu:hover > ul` shows had no box until something else changed (GitHub #1053).
/// Who tells it, and when: dom/style/designations.zig.
pub const StateReads = struct {
    /// Null where that is not modelled, as for `stateChanged`: whatever asks for the state may be anywhere.
    known: ?struct { features: *Features, place: *Designated, sheets_version: u64 },

    /// Null where no selector asks for `state`.
    pub fn of(engine: *engine_mod.StyleEngine, state: Designation) ?StateReads {
        if (!engine.hasActiveSheets()) return null;
        if (engine.resolving) return .{ .known = null };
        const features = featuresOf(engine) orelse return .{ .known = null };
        if (features.opaque_selector) return .{ .known = null };
        const place = &features.designated[@backingInt(state)];
        if (!place.read) return null;
        return .{ .known = .{ .features = features, .place = place, .sheets_version = engine.sheets_version } };
    }

    /// Whether a layout has anything to hear of it: a rule that asks for the state sets more than
    /// what is painted (`Designated.moves_boxes`), or a container is asked for its style.
    pub fn movesBoxes(self: StateReads) bool {
        const known = self.known orelse return true;
        return known.features.asks_styles or known.place.movesBoxes(known.sheets_version);
    }

    /// Whether some selector may ask for the state of `node`.
    pub fn mayAsk(self: StateReads, node: *NodeBase) bool {
        const known = self.known orelse return true;
        if (known.place.readers.whole or (known.place.hosts and node.is_shadow_host)) return true;
        var probe: Probe = .of(&.{&known.place.readers}, node);
        return probe.carriedBy(node);
    }

    /// `node`, an element of the document whose own node is `document`, has come to the state
    /// or lost it: the document's layout, which is kept, hears of it and of each element that
    /// the sheets reach from it. False where that is not modelled.
    pub fn tell(self: StateReads, document: *NodeBase, node: *NodeBase) bool {
        const known = self.known orelse return false;
        const reports: Reports = .{ .features = known.features, .document = document };
        if (inUseShadowTreeOf(node, document)) {
            // As for `invalidateUseTree`: the use element, with the whole of its instance tree.
            var root = node;
            while (root.parent_node) |parent| root = parent;
            const host = shadowHostOf(root) orelse return false;
            if (host.is_connected) reports.all(host);
            return true;
        }
        const relation = known.place.relation;
        if (relation.document) return false;
        if (relation.in_has) {
            if (known.place.arguments & known.features.bounds.unbounded != 0) return false;
            const parent = node.parent_node orelse return false;
            if (!eachHasAnchor(reports, known.features, parent, elementSibling(node, false), known.place.arguments, Reports.anchor)) return false;
        }
        reports.from(node, relation, &known.place.subjects);
        return true;
    }
};

/// The layout of the document whose own node is `document` hears of elements that a state
/// reaches: the ones whose styles `invalidate` and its walks mark for a change of a name.
const Reports = struct {
    features: *const Features,
    document: *NodeBase,

    /// `element`, whose own style may be another. What inherits from it hears of that when
    /// the style is made again (engine.resolvedStyle).
    fn own(self: Reports, element: *NodeBase) void {
        layoutIsTold(element, self.document);
    }

    /// `root`, and every element in it.
    fn all(self: Reports, root: *NodeBase) void {
        var at: ?*NodeBase = root;
        while (at) |node| : (at = nextInSubtree(node, root, true)) if (node.node_type == NodeBase.ELEMENT_NODE) layoutIsTold(node, self.document);
    }

    /// `element`, and what `relation` reaches from it: of what is in it, the elements that
    /// carry a key of `subjects` - all of them, where a rule's subject names nothing, as one
    /// for what is in a slot does.
    fn from(self: Reports, element: *NodeBase, relation: Relation, subjects: *const Subjects) void {
        if (relation.ancestor and subjects.whole) {
            self.all(element);
        } else {
            self.own(element);
            if (relation.ancestor) {
                var probe: Probe = .of(&.{subjects}, element);
                var at = nextInSubtree(element, element, true);
                while (at) |node| : (at = nextInSubtree(node, element, true)) {
                    if (node.node_type == NodeBase.ELEMENT_NODE and probe.carriedBy(node)) self.own(node);
                }
            }
        }
        // As `invalidateSiblings`.
        if (relation.any_siblings) {
            var at = elementSibling(element, false);
            while (at) |node| : (at = elementSibling(node, false)) self.sibling(node, relation);
        }
        if (relation.any_siblings or relation.following_siblings) {
            var at = elementSibling(element, true);
            while (at) |node| : (at = elementSibling(node, true)) self.sibling(node, relation);
        } else if (relation.next_sibling) {
            if (elementSibling(element, true)) |node| self.sibling(node, relation);
        }
    }

    fn sibling(self: Reports, node: *NodeBase, relation: Relation) void {
        if (relation.sibling_subtree) self.all(node) else self.own(node);
    }

    /// As `Anchors.reached`.
    fn anchor(self: Reports, element: *NodeBase, structure: element_style.ElementStyle.Structure, asked: Arguments, comptime _: FromChange) bool {
        if (!structure.has_anchor and !structure.has_non_subject_anchor) return true;
        var left = asked;
        while (left != 0) : (left &= left - 1) {
            const argument = &self.features.arguments.items[@ctz(left)];
            if (!argument.isAskedOf(element)) continue;
            if (structure.has_non_subject_anchor) self.from(element, argument.outer, &argument.subjects) else self.own(element);
        }
        return true;
    }
};

/// The engine's Features for the active sheets (`invalidationFeatures`),
/// writable: the engine keeps it as `StyleEngine.Rare.invalidation.features`
/// and hands it out read-only, and its walk count and walk memos change with
/// every walk.
fn featuresOf(engine: *engine_mod.StyleEngine) ?*Features {
    _ = (engine.invalidationFeatures() catch return null) orelse return null;
    const rare = engine.rare orelse return null;
    return rare.invalidation.features;
}

/// The descendant sets one change reaches; more than fit is the whole
/// subtree.
const SetList = struct {
    items: [16]*Subjects = undefined,
    len: usize = 0,

    fn add(self: *SetList, set: *Subjects) bool {
        if (self.len == self.items.len) return false;
        for (self.items[0..self.len]) |known| if (known == set) return true;
        self.items[self.len] = set;
        self.len += 1;
        return true;
    }
};

/// The style engine of the Document whose own node `document` is: both are in its State block, so it is found from the node,
/// as refcount.countsOfDocumentNode finds its counts. Null before the Document's state is made, and once it is torn down.
pub inline fn engineOfNode(document: *const NodeBase) ?*engine_mod.StyleEngine {
    const engine: ?*engine_mod.StyleEngine = if (document.live & refcount.document_level == 0) null else @ptrFromInt(@intFromPtr(document) + engine_from_node);
    if (audits) if (document.registeredInstance()) |instance| {
        if (hooks.engineOf(instance) != engine) invariant.fail(@src(), "a Document's style engine found from its node is not the one its own accessor answers");
    };
    return engine;
}

const engine_from_node: usize = @offsetOf(interfaces.Document.State, "_embedded") +
    @offsetOf(@FieldType(interfaces.Document.State, "_embedded"), "style_engine") -
    @import("../node_base.zig").offset_in_state;

/// An attribute of a connected element of `document` changed, whose name can bring no style resource: the ones the document
/// uses are looked for again at its next rendering turn (what resource_loading.attributeChanged does for such a name).
/// Whether the document ever had one.
pub inline fn usedResourcesStale(document: *const NodeBase) bool {
    const state = (engineOfNode(document) orelse return false).resourceState() orelse return false;
    state.invalidate();
    return true;
}

/// Whether the styles of the document whose own node is `document_base`, and whose engine is `engine`, take serials
/// (attributeChanged says who counts them): a realm that has a counter keeps
/// it for as long as it has its tab, and the document's features remember that
/// it was there. A document may outlive that: a page that goes changes the
/// state of its elements in its last steps, and script of another page may hold
/// those of a frame that is gone.
inline fn countsSerials(engine: *engine_mod.StyleEngine, document_base: *const NodeBase) bool {
    const features = if (engine.rare) |rare| rare.invalidation.features else null;
    if (features) |known| if (known.serials_counted and hasTab(document_base)) return true;
    if (!realmCountsSerials(document_base)) return false;
    if (features) |known| known.serials_counted = true;
    return true;
}

/// Whether the document's realm is a Window's that has not ended: such a one
/// has its tab at hand, any other is asked in full (runtime.TabScope.ofRealm).
inline fn hasTab(document_base: *const NodeBase) bool {
    const document = document_base.registeredInstance() orelse return false;
    return document.ctx.tab_scope != null;
}

noinline fn realmCountsSerials(document_base: *const NodeBase) bool {
    const document = document_base.registeredInstance() orelse return false;
    return @import("../animations/registry.zig").of(document.ctx) != null;
}

const style_attribute = attribute_names.comptimeLocalId("style");

/// `attributeChanged` for the style attribute of `node` when CSSOM changed its
/// declarations and its value waits for a reader: `engine` is the engine of
/// `document_base`, its document, and `state` the element's style state. In a
/// document none of whose selectors names the attribute, nothing but the
/// element's own style reads it, and a script that moves an element pays the
/// marks of that alone.
pub fn inlineStyleChanged(node: *NodeBase, document_base: *NodeBase, engine: *engine_mod.StyleEngine, state: *element_style.ElementStyle, old: ValueId) void {
    const record = comptime attribute_names.staticRecord(style_attribute);
    const alone = node.is_connected and !engine.resolving and engine.hasActiveSheets() and
        (if (engine.rare) |rare| if (rare.invalidation.features) |features| features.style_unnamed and features.serials_counted and !features.opaque_selector else false else false) and
        hasTab(document_base) and
        !inUseShadowTreeOf(node, document_base);
    if (!alone) {
        _ = attributeChanged(node, document_base, style_attribute, record, old, .unwritten);
        return;
    }
    if (audits) {
        const of: AttributeChange = .{ .node = node, .scope = runtime.BrowserScope.ofInstance(node.instance()), .name = style_attribute, .record = record, .old = old, .new = .unwritten };
        if (!of.readers().isNobodyElse() or !countsSerials(engine, document_base) or !changeAsBefore(engine.rare.?.invalidation.features.?, .style, &of).eql(&.{})) invariant.fail(@src(), "a style attribute that no selector names is read by more than its element");
    }
    if (invalidateOwn(node, document_base, engine, state)) handled(engine);
}

/// What is declared for `node`'s element besides its style attribute and the rules
/// is something else than before, and no attribute of its own says so: what SVG's
/// animations declare (the override style of SVG Animations 2 2.6), or presentational
/// hints that it has from another element (engine.hintsChanged).
/// No selector asks for it, so its own style is stale, and what inherits from it
/// finds that by its serial. So it is for an instance that a `use` element shows:
/// its animation is its own. False where that cannot be told: the caller makes
/// every style of the document stale. `document_base` is its document's own node
/// and `engine` that document's.
pub fn declarationsChanged(node: *NodeBase, document_base: *NodeBase, engine: *engine_mod.StyleEngine) bool {
    if (!document_base.documentBits().styles_read) return true;
    if (!engine.hasActiveSheets()) return true;
    if (refcount.countsOfDocumentNode(document_base) == null) return false;
    if (engine.resolving) return false;
    if (!countsSerials(engine, document_base)) return false;
    return invalidateIn(node, document_base, !node.is_shadow_host);
}

/// `invalidateIn` of `node`, whose style state `state` is, for a change of its
/// style attribute that no other element's style reads: it moves what the
/// attribute declares, and the rules that matched the element still do, unless
/// one names the attribute (engine.styleAttributeNamed, which its resolution
/// asks).
inline fn invalidateOwn(node: *NodeBase, document_base: *NodeBase, engine: *engine_mod.StyleEngine, state: ?*element_style.ElementStyle) bool {
    layoutHearsOnce(node, document_base, engine);
    const its = state orelse return true;
    const rules_moved = its.known.rules_moved;
    defer its.known.rules_moved = rules_moved;
    return invalidateState(node, its, !isReadBelow(node), null);
}

/// A change handled (StyleEngine.domChangeHandled).
fn handled(engine: *engine_mod.StyleEngine) void {
    engine.domChangeHandled();
}

/// Whether an element a change reaches by `relation` may keep its serial
/// when its own style comes out equal: nothing under it matches on the
/// change - its siblings, when the relation names them, are invalidated
/// apart (`invalidateSiblings`).
fn keepsSubtree(relation: Relation) bool {
    return !relation.ancestor and !relation.document;
}

/// `invalidateDescendants` for the sets in `sets` whose memo does not
/// already name `root` (`WalkMemo`: no style resolved and no walked root
/// removed since that walk; the caller noted the change's serial first,
/// `Features.noteSerial`). While no style was resolved, nothing consumed
/// what that walk marked; what entered the subtree since was marked by its
/// insertion (markInserted), and a descendant whose own names changed was
/// invalidated by that change.
fn invalidateDescendantsOnce(features: *Features, root: *NodeBase, sets: *SetList) bool {
    const memo = features.memo();
    const address = @intFromPtr(root);
    var todo: SetList = .{};
    for (sets.items[0..sets.len]) |set| {
        if (set.hasWalked(memo, address)) continue;
        _ = todo.add(set);
    }
    if (todo.len == 0) return true;
    if (!invalidateDescendants(features, root, todo.items[0..todo.len])) return false;
    for (todo.items[0..todo.len]) |set| set.noteWalked(memo, address);
    features.noteMemoRoot(address);
    return true;
}

/// The last serial a style of `node`'s event loop took (effect_stack.
/// nextStyleSerial; the registry `readEngine` and attributeChanged require),
/// or 0 where no loop runs.
fn styleSerialOf(node: *NodeBase) u64 {
    const document_base = node.getNodeDocument() orelse return 0;
    const document = document_base.registeredInstance() orelse return 0;
    const registry = @import("../animations/registry.zig").of(document.ctx) orelse return 0;
    return registry.style_serial;
}

/// Invalidate the shadow-including descendants of `root` that carry a
/// feature of one of `sets` (Blink's InvalidationSet::InvalidatesElement:
/// one of its classes, ids, attributes or tag names), each as a subject. A
/// :host() argument's rules style the host's shadow tree; a descendant
/// combinator's the light tree: both are walked.
fn invalidateDescendants(features: *Features, root: *NodeBase, sets: []const *const Subjects) bool {
    features.descendant_walks +%= 1;
    var probe: Probe = .of(sets, root);
    const later = tellsLater(root);
    var at: ?*NodeBase = nextInSubtree(root, root, true);
    while (at) |node| : (at = nextInSubtree(node, root, true)) {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        if (!probe.carriedBy(node)) continue;
        if (later) |untold| if (styleOf(node)) |state| {
            if (!invalidateState(node, state, true, null)) return false;
            if (!isToldLater(untold, node, state)) if (node.getNodeDocument()) |document| layoutHears(node, document);
            continue;
        };
        if (!invalidate(node, true)) return false;
    }
    return true;
}

/// The node after `node` in `root`'s shadow-including subtree, in tree
/// order (a host's shadow tree before its light children), or null.
fn nextInSubtree(node: *NodeBase, root: *NodeBase, descend: bool) ?*NodeBase {
    if (descend) {
        if (node.is_shadow_host) if (@import("../tree_helpers.zig").shadowRootForHost(node)) |shadow| if (shadow.firstChild()) |first| return first;
        if (node.firstChild()) |child| return child;
    }
    var up: ?*NodeBase = node;
    while (up) |u| {
        if (u == root) return null;
        if (u.next_sibling) |next| return next;
        // The end of a shadow tree: on to its host's light children.
        const parent = u.parent_node orelse return null;
        if (shadowHostOf(parent)) |host| {
            if (host == root) {
                if (host.firstChild()) |child| return child;
                return null;
            }
            if (host.firstChild()) |child| return child;
            up = host;
            continue;
        }
        up = parent;
    }
    return null;
}

/// What a walk that begins at or below `root` looks for in each element: a key of one of `sets` (Blink's
/// InvalidationSet::InvalidatesElement, core/css/invalidation/
/// invalidation_set.cc, which reads an element's id, classes, tag name or
/// attributes only when the set holds that kind; and its Backing keeps one
/// name as a string, a hash set only past one - invalidation_set.h).
const Probe = struct {
    sets: []const *const Subjects,
    kinds: Kinds = .{},
    /// The sets' one key, when together they hold one (interned:
    /// `Features.subject_keys`): compared, not hashed.
    single: ?[]const u8 = null,
    /// Reads the elements, which are all of one Browser. (None installed: a fixture's.)
    reader: ?element_data.NodeReader = null,
    /// What was said of the class values met last, by their numbers: the rows of a list have the same ones.
    asked: [16]Asked = @splat(.{}),

    const Asked = struct { value: attribute_values.ValueId = .empty, carried: bool = false };

    fn of(sets: []const *const Subjects, root: *NodeBase) Probe {
        var probe: Probe = .{ .sets = sets };
        if (root.registeredInstance()) |instance| probe.reader = .of(runtime.BrowserScope.ofInstance(instance));
        var single: ?[]const u8 = null;
        var many = false;
        for (sets) |set| {
            probe.kinds = probe.kinds.merge(set.kinds);
            if (many or set.keys.count() == 0) continue;
            if (set.keys.count() > 1) {
                many = true;
                continue;
            }
            var keys = set.keys.keyIterator();
            const key = (keys.next() orelse continue).*;
            if (single) |known| {
                if (known.ptr != key.ptr) many = true;
            } else single = key;
        }
        if (!many) probe.single = single;
        return probe;
    }

    /// Whether `node` carries a key of the sets - or may: an element with no
    /// data to read reads as carrying one.
    fn carriedBy(self: *Probe, node: *NodeBase) bool {
        const reader = self.reader orelse return true;
        if (self.kinds.class) {
            const value = reader.classIdOf(node);
            if (value != .empty) {
                const asked = &self.asked[@backingInt(value) % self.asked.len];
                if (asked.value != value) asked.* = .{ .value = value, .carried = self.hasClassOf(reader.viewOf(node)) };
                if (asked.carried) return true;
            }
        }
        if (!self.kinds.tag and !self.kinds.id and !self.kinds.attribute) return false;
        const data = reader.viewOf(node);
        if (self.kinds.tag and self.has(.tag, data.localName())) return true;
        if (self.kinds.id) {
            const id = data.idValue();
            if (id.len != 0 and self.has(.id, id)) return true;
        }
        if (self.kinds.attribute) {
            var index: usize = 0;
            while (data.attributeAt(index)) |attribute| : (index += 1) {
                if (attribute.namespace_uri != null) continue;
                if (self.has(.attribute, attribute.local_name)) return true;
            }
        }
        return false;
    }

    noinline fn hasClassOf(self: *const Probe, data: element_data.View) bool {
        var classes: Tokens = .of(data.classValue());
        while (classes.next()) |class| if (self.has(.class, class)) return true;
        return false;
    }

    /// Whether `kind`:`name` is a key of the sets: ASCII case-insensitively,
    /// as the keys are lowercased (`keyOf`). The one key is compared with no
    /// key built - its kind, its length, then its bytes; a name too long to
    /// key is no key of hashed sets either, but reads as one there.
    fn has(self: *const Probe, kind: Kind, name: []const u8) bool {
        if (self.single) |single| return single[0] == @backingInt(kind) and single.len - 2 == name.len and std.ascii.eqlIgnoreCase(single[2..], name);
        var buffer: [key_capacity]u8 = undefined;
        const key = keyOf(&buffer, kind, name) orelse return true;
        for (self.sets) |set| if (set.keys.contains(key)) return true;
        return false;
    }
};

/// The siblings `relation` names of `element`: as subjects alone, keeping
/// their subtrees' caches, unless their descendants match on it too
/// (`sibling_subtree`).
fn invalidateSiblings(element: *NodeBase, relation: Relation) bool {
    const keep = !relation.sibling_subtree;
    if (relation.any_siblings) {
        var at = elementSibling(element, false);
        while (at) |sibling| : (at = elementSibling(sibling, false)) if (!invalidate(sibling, keep)) return false;
    }
    if (relation.any_siblings or relation.following_siblings) {
        var at = elementSibling(element, true);
        while (at) |sibling| : (at = elementSibling(sibling, true)) if (!invalidate(sibling, keep)) return false;
    } else if (relation.next_sibling) {
        if (elementSibling(element, true)) |sibling| if (!invalidate(sibling, keep)) return false;
    }
    return true;
}

/// A change in an SVG `<use>` element's instance tree (svg_use_shadow): the
/// instances match the referenced element's tree's sheets, not the tree
/// they are in, so no selector relation of this document's features reads
/// them; the use element and its whole instance tree are resolved again, as
/// Blink's SVGUseElement::InvalidateShadowTree rebuilds and restyles the
/// instances of its use element alone (core/svg/svg_use_element.cc; read for
/// the design), not the document. False when the use element cannot be
/// marked.
fn invalidateUseTree(node: *NodeBase) bool {
    var root = node;
    while (root.parent_node) |parent| root = parent;
    const host = shadowHostOf(root) orelse return false;
    if (!host.is_connected) return true;
    return invalidate(host, false);
}

/// Whether `node`, of `document`, which says whether it ever had one, is in a use element's shadow tree.
inline fn inUseShadowTreeOf(node: *NodeBase, document: *const NodeBase) bool {
    if (!document.documentBitsConst().use_trees_seen) {
        if (audits and isInUseShadowTree(node)) invariant.fail(@src(), "a use element's shadow tree in a document that says it never had one");
        return false;
    }
    return isInUseShadowTree(node);
}

fn isInUseShadowTree(node: *NodeBase) bool {
    // SVG's elements alone are copied into one (svg_use_shadow.zig `isLeftOut`).
    if (node.node_type == NodeBase.ELEMENT_NODE and element_data.ofElement(node).name.namespace != .svg) return false;
    var root = node;
    while (root.parent_node) |parent| root = parent;
    return @import("../svg_use_shadow.zig").ruleSourceOf(root) != null;
}

// ============================================================================
// Child-list and text changes (queue 211)
// ============================================================================

/// A document's engine and features (`styledDocument`).
const Styled = struct { engine: *engine_mod.StyleEngine, features: *Features };

/// `document_base`, a document whose styles a change in it can make stale:
/// its engine and features - null when the change is left to the
/// document-wide answer (the tree version's move stands). Cheap returns
/// first, before any lookup: a document whose style was never read, or a
/// realm with no animation registry (main's condition for every mutation's
/// hook; tests/perf's dom.* rows mutate documents never read).
fn styledDocument(document_base: *NodeBase) ?Styled {
    const engine = readEngine(document_base) orelse return null;
    const features = featuresOf(engine) orelse return null;
    if (features.opaque_selector) return null;
    return .{ .engine = engine, .features = features };
}

/// The style engine of the document `document_base` when a style of it was read
/// and could be handled (attributeChanged's conditions), else null: the
/// cheap checks alone, no features.
fn readEngine(document_base: *NodeBase) ?*engine_mod.StyleEngine {
    // A document whose style was never read: no call at all.
    if (!document_base.documentBits().styles_read) return null;
    const engine = engineOfNode(document_base) orelse return null;
    if (!engine.hasActiveSheets()) return null;
    // As attributeChanged: no registry, no serial chain (every serial 0).
    if (!countsSerials(engine, document_base)) return null;
    if (engine.resolving) return null;
    return engine;
}

/// A change in a tree out of the document - an attribute of a detached
/// element, a child of a fragment or a removed subtree: nothing there has a
/// style a read uses (an element out of the document resolves none:
/// engine.flatParent), and the insertion that brings it back marks it
/// (markInserted). Handled with nothing to invalidate.
fn detachedChangeHandled(document_base: *NodeBase) void {
    const engine = readEngine(document_base) orelse return;
    engine.domChangesUnread(1);
}

/// Whether an element in the shadow tree of `node` may have a value of `node`'s
/// attributes: attr() in a rule for a part reads those of the host that the rule names
/// (engine.attributeOrigin), and no selector says so. The whole tree is made anew then,
/// through the host's serial.
inline fn isReadBelow(node: *NodeBase) bool {
    return node.is_shadow_host and readsAttributes(node);
}

/// Whether attr() was asked for an attribute of `node`'s, for a style that is made
/// (`ElementStyle.Structure.reads_attributes`).
inline fn readsAttributes(node: *NodeBase) bool {
    const state = styleOf(node) orelse return false;
    return state.structure.reads_attributes;
}

/// `node`, a control, has another form owner now, or has come to be a control, and no node moved: just after the tree version of `document`, its node
/// document's, moved for it (refcount.formAssociationChanged).
pub fn formOwnerChanged(node: *NodeBase, document: *NodeBase) void {
    if (!node.is_connected) return detachedChangeHandled(document);
    const styled = styledDocument(document) orelse return;
    styled.features.noteSerial(node);
    if (form_invalidation.ownerChanged(styled.features, document, node)) handled(styled.engine);
}

/// DOM "adopt" set `node`'s node document, and refcount.nodeDocumentChanged
/// moved the tree version of `document` - the old document or the new one -
/// for it (GitHub #427, [ruling walk2-4]). The node is out of every tree:
/// adopt removes it from its parent first (that removal is the child-list
/// change, invalidated as any), and its descendants go with it. So no cached
/// style of either document reads it, and the insertion that brings it into
/// a tree marks it (`markInserted`): handled with nothing to invalidate, as
/// a change in a detached tree (`detachedChangeHandled`). Blink restyles
/// nothing when it adopts either: TreeScopeAdopter::MoveTreeToNewScope
/// moves the donating document's DOM tree version for its collection caches
/// only (core/dom/tree_scope_adopter.cc; LGPL, read for the idea). A node
/// still connected - never so for adopt - leaves the move standing. On
/// nytimes.com, forced full updates of 320-355 ms had nothing in their
/// window but an adoption (lane walk2's census, wpt-results/lanes/walk2/
/// census2-4134da95e).
pub fn adoptionHandled(node: *NodeBase, document: *runtime.Instance) void {
    if (node.is_connected) return;
    const document_base = instance_bridge.getNodeBase(document) orelse return;
    if (document_base.node_type != NodeBase.DOCUMENT_NODE) return;
    // readEngine's conditions, for this document rather than the node's.
    if (!document_base.documentBits().styles_read) return;
    const engine = hooks.engineOf(document) orelse return;
    if (!engine.hasActiveSheets()) return;
    if (@import("../animations/registry.zig").of(document.ctx) == null) return;
    if (engine.resolving) return;
    handled(engine);
}

/// A document sheet's rules were added or removed (StyleEngine.ensureActive,
/// `sheets` the added and the removed ones, no global rule among them):
/// the elements of the document tree that carry one of those rules'
/// subject features, each as a subject - its pseudo-elements with it, its
/// children following through its serial - and all that is in an element that
/// carries a name of the rule's where its subject names nothing, as Blink's StyleEngine::
/// InvalidateForRuleSetChanges schedules the changed rule sets' invalidation
/// sets on the document (core/css/style_engine.cc; read for the design).
/// The document tree only: its sheets' selectors match nothing in a shadow
/// tree but through ::part(), which reaches elements that carry none of the
/// subject's names. False when the rules reach what no name of theirs says -
/// one that names nothing (`*`, a pseudo-class alone), ::part(), an
/// unresolved `&`, an @scope - or a mark cannot be made: every cached style
/// is keyed again.
pub fn invalidateRuleSubjects(allocator: Allocator, document: *NodeBase, sheets: []const *const sheet_mod.Contents) bool {
    var features: Features = .{ .allocator = allocator };
    defer features.deinit();
    for (sheets) |contents| if (!(features.addRuleSubjects(contents) catch return false)) return false;
    return invalidateCarriers(&features, document, document.documentBitsConst().use_trees_seen);
}

/// Of the light tree of `top`, a document or a shadow root: the elements that carry a
/// name of `features.rule_subjects`, and all in one that carries a name of
/// `features.rule_roots`. `uses`: the document may have use elements. False when a mark
/// cannot be made.
fn invalidateCarriers(features: *const Features, top: *NodeBase, uses: bool) bool {
    if (features.rule_subjects.keys.count() == 0 and features.rule_roots.keys.count() == 0) return true;
    var subjects: Probe = .of(&.{&features.rule_subjects}, top);
    var roots: Probe = .of(&.{&features.rule_roots}, top);
    // The node behind the element that the walk is in, whose names say all that is in it.
    var in_root = false;
    var behind: ?*NodeBase = null;
    var at: ?*NodeBase = top.firstChild();
    while (at) |node| : (at = nextInLightTree(node, top)) {
        if (in_root and node == behind) in_root = false;
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        // The instances that a use element shows are in a shadow tree of its own,
        // and matched by the sheets of the tree that their originals are in.
        if (uses and node.is_shadow_host) if (@import("../tree_helpers.zig").shadowRootForHost(node)) |shadow| {
            if (@import("../svg_use_shadow.zig").ruleSourceOf(shadow) != null and !invalidateTree(shadow)) return false;
        };
        if ((in_root or subjects.carriedBy(node)) and !invalidate(node, true)) return false;
        if (!in_root and features.rule_roots.keys.count() != 0 and roots.carriedBy(node)) {
            in_root = true;
            behind = nextBehind(node, top);
        }
    }
    return true;
}

/// The elements of the document whose own node is `document`, and of its shadow trees, whose animations, or those of their pseudo-elements, have a name of the
/// @keyframes in `sheets`: which rule a name finds is another now. False when a mark cannot be made. (An element that has no style yet finds it when it gets one.)
pub fn invalidateNaming(document: *NodeBase, sheets: []const *const sheet_mod.Contents) bool {
    var walk: @import("../tree_helpers.zig").ShadowIncludingWalk = .init(document);
    while (walk.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE or !node.child_facts.styled) continue;
        const state = element_style.existingOfNode(node) orelse continue;
        const own = if (state.cached) |*cached| cached else continue;
        const names = namesKeyframesOf(own, sheets) or for (state.pseudo.items) |*pseudo| {
            if (namesKeyframesOf(&pseudo.cached, sheets)) break true;
        } else false;
        if (names and !invalidate(node, true)) return false;
    }
    return true;
}

fn namesKeyframesOf(cached: *const element_style.Cached, sheets: []const *const sheet_mod.Contents) bool {
    // (What an effect puts on the element has no part in it: CSS Animations 1 4.2.)
    const names = (cached.base orelse cached.style).get(.animation_name);
    if (names != .animation_list) return false;
    for (names.animation_list.items.items) |item| if (item == .name) {
        for (sheets) |contents| for (contents.keyframes_rules.items) |entry| if (std.mem.eql(u8, entry.rule.prelude, item.name)) return true;
    };
    return false;
}

/// The node after `node` in `root`'s light subtree, in tree order.
fn nextInLightTree(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    return node.firstChild() orelse nextBehind(node, root);
}

/// The first node after `node` in `root`'s light subtree that is not in `node`.
fn nextBehind(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    var up: *NodeBase = node;
    while (up != root) {
        if (up.next_sibling) |next| return next;
        up = up.parent_node orelse return null;
    }
    return null;
}

/// The sheets of the shadow tree whose root is `root` changed
/// (StyleEngine.ensureActive, no global rule among them): every element of
/// that tree and of the shadow trees under it - a sheet's rules match
/// there, and through ::part() in the trees under it - its host (:host
/// rules), and the host's children (::slotted() rules), as Blink's
/// StyleEngine::UpdateActiveStyleSheetsInShadow applies the changed rule
/// sets to that tree scope alone (core/css/style_engine.cc; read for the
/// design). False when a mark cannot be made: every cached style is keyed
/// again.
pub fn invalidateShadowScope(root: *NodeBase) bool {
    const host = shadowHostOf(root) orelse return false;
    if (!host.is_connected) return true;
    return invalidate(host, false) and invalidateSlotted(host, 0) and invalidateTree(root);
}

/// `invalidateRuleSubjects` for the shadow tree whose root is `root`, which stays:
/// `sheets` have the rules that came to it, went from it or were written to. The
/// elements of the tree that carry a subject's names, its host for a `:host` rule,
/// and what is assigned to its slots for a ::slotted() one. The whole of it
/// (`invalidateShadowScope`) for rules that name less, or where it has fewer
/// elements than there are rules, which is less to do.
pub fn invalidateScopeSubjects(allocator: Allocator, root: *NodeBase, sheets: []const *const sheet_mod.Contents) bool {
    const host = shadowHostOf(root) orelse return false;
    if (!host.is_connected) return true;
    var rules: usize = 0;
    for (sheets) |contents| rules += contents.rules.items.len;
    var at: ?*NodeBase = root.firstChild();
    while (at) |node| : (at = nextInLightTree(node, root)) {
        if (rules == 0) break;
        if (node.node_type == NodeBase.ELEMENT_NODE) rules -= 1;
    } else return invalidateShadowScope(root);
    var features: Features = .{ .allocator = allocator };
    defer features.deinit();
    for (sheets) |contents| if (!(features.addRuleSubjects(contents) catch return invalidateShadowScope(root))) return invalidateShadowScope(root);
    if (features.host_subject and !invalidate(host, false)) return false;
    if (features.slotted_subject and !invalidateSlotted(host, 0)) return false;
    return invalidateCarriers(&features, root, false);
}

/// What ::slotted() of the tree of `host` names: the host's children, and where one
/// of them is a slot, what is assigned to that, "after flattening" (CSS Scoping 3
/// 3.2.2) - as far out as style matching goes (engine.zig `collectMatchedWith`).
fn invalidateSlotted(host: *NodeBase, hops: usize) bool {
    var child = host.firstChild();
    while (child) |c| : (child = c.next_sibling) {
        if (c.node_type != NodeBase.ELEMENT_NODE) continue;
        if (!invalidate(c, true)) return false;
        if (slot_helpers.isSlot(c) and !invalidateAssigned(c, hops + 1)) return false;
    }
    return true;
}

/// The nodes assigned to `slot`, a child of another host than theirs.
fn invalidateAssigned(slot: *NodeBase, hops: usize) bool {
    if (hops == 64) return true;
    var root = slot;
    while (root.parent_node) |parent| root = parent;
    const host = shadowHostOf(root) orelse return true;
    var child = host.firstChild();
    while (child) |c| : (child = c.next_sibling) {
        if (c.node_type != NodeBase.ELEMENT_NODE) continue;
        const assigned = (slot_helpers.slottable(c) orelse continue).state.assignedSlot() orelse continue;
        if (assigned != slot) continue;
        if (!invalidate(c, true)) return false;
        if (slot_helpers.isSlot(c) and !invalidateAssigned(c, hops + 1)) return false;
    }
    return true;
}

/// Every element under `root`, a shadow root, and under each shadow root a host
/// among them has, invalidated with its subtree. One loop over the links, with
/// no frame a level: both kinds of tree are as deep as a page's script makes
/// them (GitHub #796).
fn invalidateTree(root: *NodeBase) bool {
    var at = nextUnderShadowRoot(root, root);
    while (at) |node| : (at = nextUnderShadowRoot(node, root)) {
        if (node.node_type == NodeBase.ELEMENT_NODE and !invalidate(node, false)) return false;
    }
    return true;
}

/// The node after `node` in shadow-including tree order under `root`, a shadow
/// root: a host's shadow tree, then its children. The shadow roots under it are
/// passed over.
fn nextUnderShadowRoot(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.is_shadow_host) if (@import("../tree_helpers.zig").shadowRootForHost(node)) |shadow| {
        if (shadow.firstChild()) |child| return child;
    };
    if (node.firstChild()) |child| return child;
    var up = node;
    while (up != root) {
        if (up.next_sibling) |next| return next;
        up = up.parent_node orelse above: {
            // The end of a shadow tree: its host's children come next.
            const host = shadowHostOf(up) orelse return null;
            if (host.firstChild()) |child| return child;
            break :above host;
        };
    }
    return null;
}

/// DOM "assign slottables" changed `slot`'s assigned nodes from `old` to
/// `new` (engine.slotAssignmentChanged, before the assignment's step 3):
/// each node in one list and not the other moves in the flat tree - its
/// inherited values are another slot's, or none, and the ::slotted() rules
/// it matches are another tree's - so it is invalidated as a subject, its
/// children following through its serial when its style changes; and the
/// slot. Blink's SlotAssignment::RecalcAssignment calls
/// Node::FlatTreeParentChanged on each slottable whose assigned slot
/// changed, which sets its style recalc (core/dom/slot_assignment.cc,
/// core/dom/node.cc; read for the design), and leaves the rest of the
/// document alone. A slot inserted into or removed from a shadow tree
/// reaches styles only through the assignment it changes, which comes here
/// (DOM "assign slottables for a tree"); and a shadow host's light child
/// inserted or removed is a child-list change like any other
/// (childListInvalidation), its slot's part coming here (DOM insert's
/// "assign a slot", remove's "assign slottables").
/// False when the change cannot be handled here: every cached style is
/// keyed again (StyleEngine.moveSlotVersion).
pub fn slotAssignmentChanged(slot: *NodeBase, old: []const slot_helpers.NodeRef, new: []const slot_helpers.NodeRef) bool {
    // The slot's flat-tree children changed: a laid-out document's layout
    // generates its boxes again (GitHub #547).
    layout_source.changedNode(slot, .tree);
    _ = styledDocument(slot.getNodeDocument() orelse return false) orelse return false;
    if (!invalidate(slot, true) or !fallbackMoved(slot, slot.getNodeDocument())) return false;
    for ([_][]const slot_helpers.NodeRef{ old, new }, [_][]const slot_helpers.NodeRef{ new, old }) |list, other| {
        for (list) |ref| {
            const node = ref.get() orelse continue;
            if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) continue;
            if (listHolds(other, node)) continue;
            if (!invalidate(node, true)) return false;
        }
    }
    return true;
}

/// `slotAssignmentChanged` in its two parts (engine.SlotChange): this is `slot`'s own, whose node document is `document`.
pub fn slotChanged(slot: *NodeBase, document: *NodeBase) bool {
    if (refcount.countsOfDocumentNode(document)) |counts| if (counts.version.layout_watch) layout_source.changedNode(slot, .tree);
    _ = styledDocument(document) orelse return false;
    return invalidateIn(slot, document, true) and fallbackMoved(slot, document);
}

/// The slot's own children, which are in the flat tree while no node is assigned to the slot: they come into it with the last one that
/// goes, and go from it with the first that comes. (Not asked whether this change is that one: few slots have any, and few of those.)
fn fallbackMoved(slot: *NodeBase, document: ?*NodeBase) bool {
    var child = slot.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node.node_type == NodeBase.ELEMENT_NODE and !invalidateIn(node, document, true)) return false;
    }
    return true;
}

/// ... and this the part of `node`, which came to the slot or went from it.
pub fn slottedMoved(node: *NodeBase, document: *NodeBase) bool {
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return true;
    return invalidateIn(node, document, true);
}

fn listHolds(list: []const slot_helpers.NodeRef, node: *NodeBase) bool {
    for (list) |ref| if (ref.is(node)) return true;
    return false;
}

const Reaches = @import("../element_name.zig").Styling.Reaches;

/// What `node`, an element that comes to the page or goes, reaches beside what
/// the selectors read of the tree.
pub fn reachedBy(node: *NodeBase) Reaches {
    const view = element_data.ofNode(node) orelse return .nothing;
    const by_name = view.name.styling.reaches;
    // A form-associated custom element's name says nothing of it.
    const found = if (by_name == .nothing and node.element.customElementState() == .custom and @import("../custom_elements.zig").isFormAssociated(node.instance())) .form else by_name;
    if (audits and found != reachedByText(node.instance())) invariant.fail(@src(), "what an element's name says of its insertion is not what the name as text says");
    return found;
}

/// Debug: `reachedBy` by the names' texts.
fn reachedByText(element: *runtime.Instance) Reaches {
    const data = element_data.of(element) orelse return .nothing;
    const ns = data.namespaceSlice() orelse return .nothing;
    if (!std.mem.eql(u8, ns, "http://www.w3.org/1999/xhtml")) return .nothing;
    const name = data.localName();
    const table = .{
        .{ "form", Reaches.form },
        .{ "button", Reaches.form },
        .{ "fieldset", Reaches.form },
        .{ "legend", Reaches.form },
        .{ "input", Reaches.form },
        .{ "object", Reaches.form },
        .{ "output", Reaches.form },
        .{ "select", Reaches.form },
        .{ "textarea", Reaches.form },
        .{ "option", Reaches.form },
        .{ "optgroup", Reaches.form },
        .{ "datalist", Reaches.form },
        .{ "meta", Reaches.document_metadata },
        .{ "base", Reaches.document_metadata },
        .{ "html", Reaches.root },
        .{ "head", Reaches.root },
        .{ "body", Reaches.root },
    };
    inline for (table) |entry| if (std.mem.eql(u8, name, entry[0])) return entry[1];
    if (@import("../custom_elements.zig").isFormAssociated(element)) return .form;
    return .nothing;
}

/// Whether every style of the document may be another for `node` that came or
/// went, a base or a meta element, a document element, a head or a body. A
/// meta: only for the pragma that sets the content language (:lang();
/// Document.zig's pragma, which makes no style call) and for the name of the
/// color schemes (the root's used color scheme) - Blink
/// HTMLMetaElement::ProcessContent. A base (relative url() values resolve
/// against it) and the root elements (the root's metrics, the quirks-mode body
/// rules): always.
pub fn reachesDocument(node: *NodeBase) bool {
    const view = element_data.ofNode(node) orelse return true;
    if (!view.name.is(.html, "meta")) return true;
    if (view.findValue(null, "http-equiv")) |pragma| if (std.ascii.eqlIgnoreCase(pragma, "content-language")) return true;
    if (view.findValue(null, "name")) |name| if (std.ascii.eqlIgnoreCase(name, "color-scheme")) return true;
    return false;
}

/// What a text change under `parent` reaches besides :empty (which reads
/// whether it has data: `emptinessChanged`): the nearest element whose direction is
/// its text's (dir=auto, or a bdi with no dir attribute: HTML's auto
/// directionality, which `:dir()` and the UA's `[dir]:dir(rtl)` rules read
/// - an element with any other dir attribute stops the walk, its text
/// leaving the auto ancestors above it), and `area`, a textarea (its value while
/// clean: `areaTextChanged`). And the select that it is in, whose
/// options have their text by it (`form_invalidation.selectChanged`).
const TextReaders = struct {
    element: ?*NodeBase = null,
    area: ?*NodeBase = null,
    select: ?*NodeBase = null,
    /// The change is left to the whole document: a shadow host's light tree
    /// whose text a dir=auto slot reads (HTML "auto directionality" of a slot
    /// reads what is assigned to it). A host's light tree that no dir=auto
    /// slot reads is like any other: what it assigns to slots reaches styles
    /// through the assignment (slotAssignmentChanged).
    document_wide: bool = false,

    const whole_document: TextReaders = .{ .document_wide = true };

    inline fn isNone(self: TextReaders) bool {
        return self.element == null and self.area == null and self.select == null and !self.document_wide;
    }
};

/// `element` reads a text that is another one now (`TextReaders.element`): its
/// direction may be another, and that of what is in it and says none of its own.
/// What a :dir() reaches beyond them hears of it: the anchors of a :has() and the
/// siblings.
fn textReaderChanged(features: *Features, element: *NodeBase) bool {
    const direction: PseudoGroups = .{ .dir = true };
    if (features.asksFor(direction) and !(stateReaches(features, element, direction) and stateInsideReaches(features, element, direction))) return false;
    return invalidate(element, false);
}

/// What is in the textarea `area` is another text, or other children. "The children changed steps for textarea elements must, if the element's dirty value flag
/// is false, set the element's raw value to its child text content" (HTML 4.10.11): so `:valid`, `:placeholder-shown` and the others of a control may be others,
/// as with a value that is written (`stateChanged`), and so may the states of its form and of the fieldsets around it.
fn areaTextChanged(features: *Features, document: *NodeBase, area: *NodeBase) bool {
    return stateReaches(features, area, all_form_states) and form_invalidation.stateChanged(features, document, area);
}

fn textReaders(parent: *NodeBase) TextReaders {
    work_counts.add(.text_readers);
    const found = textReadersByName(parent);
    if (audits and !std.meta.eql(found, textReadersByText(parent))) invariant.fail(@src(), "who reads the text under an element is not what the names of its ancestors as text say");
    return found;
}

/// The `dir` attribute, by its number.
const dir_name = attribute_names.comptimeLocalId("dir");

fn textReadersByName(parent: *NodeBase) TextReaders {
    if (parent.node_type != NodeBase.ELEMENT_NODE) return .{};
    const elements = element_data.NodeReader.of(runtime.BrowserScope.ofInstance(parent.registeredInstance() orelse return .whole_document)) orelse return textReadersByText(parent);
    // Its light children are assigned to slots: a dir=auto slot reads
    // the text of what is assigned to it. Changed among the children
    // themselves, any such slot of its shadow tree may.
    if (parent.is_shadow_host and hasAutoDirectionSlot(parent)) return .whole_document;
    var found: TextReaders = .{};
    var node = parent;
    var direction_settled = false;
    // Every element above a text that changes, and above a child that comes or goes: what nearly none of them is, is asked
    // by one test, and a node says the next one.
    while (true) {
        const view = elements.viewOf(node);
        const styling = view.name.styling;
        if (styling.readsText()) {
            if (styling.select and found.select == null) found.select = node;
            if (styling.textarea and node == parent) found.area = node;
        }
        const above = node.parent_node;
        // A host's light child: its text is read by the slot it is assigned
        // to when that slot's direction is auto.
        if (above) |host| if (host.is_shadow_host) if (slot_helpers.slottable(node)) |slottable| if (slottable.state.assignedSlot()) |slot| if (autoDirection(slot)) return .whole_document;
        if (!direction_settled) {
            const dir = for (view.data.stored(), 0..) |entry, index| {
                if (entry.name == dir_name) break index;
            } else null;
            if (dir) |index| {
                direction_settled = true;
                if (std.ascii.eqlIgnoreCase(view.attributeAt(index).?.value, "auto")) found.element = node;
            } else if (styling.bdi) {
                direction_settled = true;
                found.element = node;
            }
        }
        node = above orelse break;
        if (node.node_type != NodeBase.ELEMENT_NODE) break;
    }
    return found;
}

/// Debug: `textReaders` by the names' texts.
fn textReadersByText(parent: *NodeBase) TextReaders {
    var found: TextReaders = .{};
    var at: ?*NodeBase = parent;
    var direction_settled = false;
    while (at) |node| : (at = node.parent_node) {
        if (node.node_type != NodeBase.ELEMENT_NODE) break;
        // Its light children are assigned to slots: a dir=auto slot reads
        // the text of what is assigned to it. Changed among the children
        // themselves, any such slot of its shadow tree may.
        if (node.is_shadow_host and node == parent and hasAutoDirectionSlot(node)) return .whole_document;
        const element = node.registeredInstance() orelse return .whole_document;
        const data = element_data.of(element) orelse return .whole_document;
        const html = if (data.namespaceSlice()) |ns| std.mem.eql(u8, ns, "http://www.w3.org/1999/xhtml") else false;
        const name = data.localName();
        if (html and std.mem.eql(u8, name, "select") and found.select == null) found.select = node;
        // A host's light child: its text is read by the slot it is assigned
        // to when that slot's direction is auto.
        if (node.parent_node) |above| if (above.is_shadow_host) if (slot_helpers.slottable(node)) |s| if (s.state.assignedSlot()) |slot| if (autoDirection(slot)) return .whole_document;
        if (node == parent and html and std.mem.eql(u8, name, "textarea")) found.area = node;
        if (!direction_settled) {
            if (data.findAttribute(null, "dir")) |dir| {
                direction_settled = true;
                if (std.ascii.eqlIgnoreCase(dir.value, "auto")) found.element = node;
            } else if (html and std.mem.eql(u8, name, "bdi")) {
                direction_settled = true;
                found.element = node;
            }
        }
    }
    return found;
}

/// Whether `node` is an element whose dir attribute is in the auto state.
fn autoDirection(node: *NodeBase) bool {
    const element = node.registeredInstance() orelse return true;
    const data = element_data.of(element) orelse return true;
    const dir = data.findAttribute(null, "dir") orelse return false;
    return std.ascii.eqlIgnoreCase(dir.value, "auto");
}

/// Whether the shadow tree of the host `host` holds an HTML slot whose
/// direction is auto (its own tree only: a nested host's slots read that
/// host's light children).
fn hasAutoDirectionSlot(host: *NodeBase) bool {
    const root = @import("../tree_helpers.zig").shadowRootForHost(host) orelse return false;
    var at: ?*NodeBase = root.firstChild();
    while (at) |node| {
        if (node.node_type == NodeBase.ELEMENT_NODE) if (node.registeredInstance()) |element| if (element_data.of(element)) |data| {
            const html = if (data.namespaceSlice()) |ns| std.mem.eql(u8, ns, "http://www.w3.org/1999/xhtml") else false;
            if (html and std.mem.eql(u8, data.localName(), "slot") and autoDirection(node)) return true;
        };
        if (node.firstChild()) |child| {
            at = child;
            continue;
        }
        var up: *NodeBase = node;
        at = null;
        while (true) {
            if (up.next_sibling) |next| {
                at = next;
                break;
            }
            const parent = up.parent_node orelse break;
            if (parent == root) break;
            up = parent;
        }
    }
    return false;
}

/// Whether `parent` has a child other than `except` that counts for :empty.
fn hasContentChild(parent: *NodeBase, except: ?*NodeBase) bool {
    var child = parent.firstChild();
    while (child) |c| : (child = c.next_sibling) {
        if (c != except and isContent(c)) return true;
    }
    return false;
}

fn elementAtOrBefore(node: ?*NodeBase) ?*NodeBase {
    var at = node;
    while (at) |n| : (at = n.previousSibling()) if (n.node_type == NodeBase.ELEMENT_NODE) return n;
    return null;
}

fn elementAtOrAfter(node: ?*NodeBase) ?*NodeBase {
    var at = node;
    while (at) |n| : (at = n.next_sibling) if (n.node_type == NodeBase.ELEMENT_NODE) return n;
    return null;
}

/// Invalidate `element`, whose structural state changed, by the relation
/// its reads have in the sheets: itself (keeping its serial when the reads
/// are its own compound's alone), and its later or all siblings when a
/// sibling compound reads it. False to leave the change to the document.
fn invalidateStructural(element: *NodeBase, relation: Relation) bool {
    if (relation.document) return false;
    if (!invalidate(element, keepsSubtree(relation))) return false;
    return invalidateSiblings(element, relation);
}

/// An element whose :first-child or :last-child state changed
/// (`invalidateStructural`), read by `relation`: in an ancestor position,
/// itself as a subject and the descendants the rules' subjects name
/// (`set`, Blink's pseudo invalidation set for kPseudoFirstChild or
/// kPseudoLastChild with its descendant features, scheduled by
/// Element::PseudoStateChanged from ContainerNode::
/// CheckForSiblingStyleChanges) - the subtree when one of those subjects
/// names nothing.
fn invalidatePositional(features: *Features, element: *NodeBase, relation: Relation, set: *Subjects) bool {
    if (relation.document) return false;
    if (!relation.ancestor or set.whole) return invalidateStructural(element, relation);
    var own = relation;
    own.ancestor = false;
    if (!invalidate(element, keepsSubtree(own))) return false;
    var sets: SetList = .{};
    _ = sets.add(set);
    if (!invalidateDescendantsOnce(features, element, &sets)) return false;
    return invalidateSiblings(element, relation);
}

/// An element brought into the document (or put back): it has no style
/// for its new place, its old one invalid (never keeping its serial, so its
/// descendants resolve again through the serial chain), and the update
/// resolves its whole subtree as a browser's frame does (Blink's
/// Node::InsertedInto -> SetNeedsStyleRecalc(kSubtreeStyleChange); WebKit's
/// Element::insertedIntoAncestor -> invalidateStyleForSubtree), so a CSS
/// animation on it starts there. False when its ancestors cannot be marked.
fn markInserted(node: *NodeBase) bool {
    if (node.registeredInstance() == null) return false;
    // A laid-out document's layout reads its style again: an element moved
    // keeps its boxes, which its new place may restyle (GitHub #547). One with
    // no style state has no box - a layout that makes one reads the style,
    // which makes the state - so the layout is told of its insertion alone,
    // and makes its box from the style it has by then (GitHub #1125).
    if (node.child_facts.styled) if (node.getNodeDocument()) |document| layoutHears(node, document);
    // An element never styled carries no mark and gets no style state here
    // ([ruling stylerecalc1-18]): a control's first ElementStyle is its first
    // style (its style-state-created hook, read by
    // font_loading.controlValueChanged). The marked update resolves a
    // state-less element it reaches under a marked ancestor as a whole
    // subtree (engine.collectMarked) - Blink's inserted node carries its own
    // NeedsStyleRecalc flag (Node::SetNeedsStyleRecalc), no ComputedStyle.
    if (styleOf(node)) |state| {
        if (state.cached) |*cached| {
            cached.keep_serial = false;
            cached.invalidated = true;
            state.known.rules_moved = true;
            for (state.pseudo.items) |*p| p.cached.invalidated = true;
        }
        state.walk.subtree = true;
    }
    // The ancestors that have a style state carry the mark down to it
    // (Blink's Node::MarkAncestorsWithChildNeedsStyleRecalc); one never
    // styled is passed over - the update reaches it under the next marked
    // ancestor up, and resolves its whole subtree.
    var at = node;
    while (shadowIncludingParentElement(at)) |parent| {
        at = parent;
        if (parent.registeredInstance() == null) return false;
        const parent_state = styleOf(parent) orelse continue;
        if (parent_state.walk.descendants) break;
        parent_state.walk.descendants = true;
    }
    return true;
}

/// Whether `node` is a summary: asked of each node that goes from a page whose styles were read, twice, so it stands where it is asked.
fn isSummary(node: *const NodeBase) callconv(invariant.hot) bool {
    return node.node_type == NodeBase.ELEMENT_NODE and element_data.ofElement(node).name.styling.summary;
}

/// The summary that `parent`, a closed details, shows once `removed`, a
/// summary, is not among its children.
fn summaryNowShown(parent: *NodeBase, removed: *NodeBase) ?*NodeBase {
    if (!details_contents.isDetails(parent) or details_contents.isShown(parent)) return null;
    var child = parent.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node != removed and isSummary(node)) return node;
    }
    return null;
}

/// `removed`, a summary, has gone from `parent`: what the one that it shows now uses of images and fonts is looked for, whatever style it had (resource_loading).
fn tellOfSummary(engine: *engine_mod.StyleEngine, parent: *NodeBase, removed: *NodeBase) void {
    const resources = engine.resourceState() orelse return;
    resources.placed(summaryNowShown(parent, removed) orelse return);
}

/// The :has() arguments that inserting or removing `node` (and its subtree)
/// can have match otherwise, for an anchor that it came to or left, or that is
/// beside it: one that reads positions or matches any element, or names a
/// class, id, attribute or type that an element of the
/// subtree has (Blink's RuleInvalidationData::
/// NeedsHasInvalidationForInsertedOrRemovedElement over the inclusive
/// descendants, StyleEngine::ScheduleInvalidationsForHasPseudoAffectedBy*;
/// WebKit's ChildChangeInvalidation::invalidateForChangedElement keyed by
/// makePseudoClassInvalidationKeys). A text or comment child reaches an
/// argument by :empty alone.
fn argumentsReachedBy(features: *Features, node: *NodeBase) Arguments {
    if (node.node_type != NodeBase.ELEMENT_NODE) return if (isContent(node)) features.argument_empty else 0;
    // (What an element brings with it is further in than among the anchor's children.)
    var found = features.argument_universal | features.argument_structural | argumentsNamingElement(features, node);
    var at = nodeAfter(node, node);
    while (at) |inner| : (at = nodeAfter(inner, node)) {
        if (features.bounds.deep & ~found == 0) break;
        if (inner.node_type == NodeBase.ELEMENT_NODE) found |= argumentsNamingElement(features, inner) & features.bounds.deep;
    }
    return found;
}

/// The next node in tree order in `root`.
fn nodeAfter(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var up = node;
    while (up != root) : (up = up.parent_node orelse return null) if (up.next_sibling) |next| return next;
    return null;
}

/// The :has() arguments that name `node`'s type, id, a class of its or an
/// attribute it has.
fn argumentsNamingElement(features: *Features, node: *NodeBase) Arguments {
    const element = node.registeredInstance() orelse return features.bounds.all();
    const data = element_data.of(element) orelse return features.bounds.all();
    var found: Arguments = 0;
    if (features.argument_tags.count() != 0) {
        TextQuestions.count(data.scope);
        var buffer: [key_capacity]u8 = undefined;
        const name = data.localName();
        if (name.len > buffer.len) return features.bounds.all();
        found = features.argument_tags.get(std.ascii.lowerString(buffer[0..name.len], name)) orelse 0;
    }
    if (features.numbersIn(data.scope)) |numbers| if (argumentsNamingAttributes(numbers, node, data)) |naming| {
        if (audits and naming != argumentsNamingAttributesByText(features, data)) invariant.fail(@src(), "the :has() arguments that name an attribute, a class or an ID of an element are others by their texts");
        return found | naming;
    };
    TextQuestions.count(data.scope);
    return found | argumentsNamingAttributesByText(features, data);
}

/// The :has() arguments that name an attribute, a class or the ID of the element whose attributes `data` has, by their
/// numbers. Null when one of them has none.
fn argumentsNamingAttributes(numbers: *const Numbers, node: *NodeBase, data: element_data.View) ?Arguments {
    const names = attribute_names.tableOf(data.scope);
    var found: Arguments = 0;
    for (data.data.stored()) |entry| {
        const of: AttributeChange = .{ .node = node, .scope = data.scope, .name = entry.name, .record = attribute_names.record(names, entry.name), .old = .none, .new = entry.value };
        if (!of.isStaticLocal() and (entry.name.isStatic() or of.record.namespace_uri != null)) continue;
        found |= numbers.argumentsNaming(.attribute, of.nameNumber() orelse return null);
        if (entry.name == AttributeChange.class_name) {
            var alone: [1]ValueId = undefined;
            for (of.classesOf(entry.value, &alone) orelse return null) |class| found |= numbers.argumentsNaming(.class, of.numberOf(class) orelse return null);
        } else if (entry.name == AttributeChange.id_name and entry.value != .empty) {
            found |= numbers.argumentsNaming(.id, of.numberOf(entry.value) orelse return null);
        }
    }
    // The class that an SVG animation gives is no attribute's: by its text.
    return if (data.hasAnimatedClass()) null else found;
}

fn argumentsNamingAttributesByText(features: *const Features, data: element_data.View) Arguments {
    var found: Arguments = 0;
    if (data.hasAnimatedClass()) {
        var classes: Tokens = .of(data.classValue());
        while (classes.next()) |class| found |= features.argumentsNaming(.class, class);
    }
    var index: usize = 0;
    while (data.attributeAt(index)) |attribute| : (index += 1) {
        if (attribute.namespace_uri != null) continue;
        found |= features.argumentsNaming(.attribute, attribute.local_name);
        if (std.mem.eql(u8, attribute.local_name, "class")) {
            var classes: Tokens = .of(attribute.value);
            while (classes.next()) |class| found |= features.argumentsNaming(.class, class);
        } else if (std.mem.eql(u8, attribute.local_name, "id")) {
            if (attribute.value.len != 0) found |= features.argumentsNaming(.id, attribute.value);
        }
    }
    return found;
}

/// Invalidate the :has() anchors a change at `parent` - after `before`, the
/// last element before it among `parent`'s children, or null - may reach,
/// where one of `asked` may match otherwise by it:
/// up the ancestors, each one that is an anchor (WebKit's Invalidator::
/// invalidateStyleWithMatchElement, HasRelation::Descendant: every
/// ancestor); and at each level whose parent's children are anchors of a
/// `+` or `~` argument, the siblings that are (HasRelation::
/// IndirectSibling and SiblingDescendant: every earlier sibling of the
/// element and of its ancestors), as far as the argument looks (`Bounds`) -
/// the flags style matching recorded
/// bounding the walk, as Blink's StyleEngine::
/// InvalidateAncestorsOrSiblingsAffectedByHas does by its
/// AncestorsOrAncestorSiblingsAffectedByHas and SiblingsAffectedByHas
/// flags. At a shadow root, its host (Blink's IsFirstElementShadowHost:
/// :host:has() reads the shadow tree), and no further. An ancestor with no
/// style state is passed over (GitHub #119, [rulings nyt1-1, load119-15]):
/// a state is made on an element's first style and kept, so one without was
/// never matched - no :has() was evaluated on it or recorded on its
/// children (selector_matching.recordHas), and no style of it or under it is
/// cached - and the anchors above it are what the change can reach. Blink's
/// walk passes through the elements a :has() match visited, and an element
/// no match visited carries no flag (core/css/style_engine.cc
/// InvalidateAncestorsOrSiblingsAffectedByHas, read for the design). Giving
/// up there left the change to the whole document: on espn.com, six full
/// updates a run from lists filled before their container's first style.
/// False to leave the change to the document: an anchor `invalidate`
/// cannot mark, or an argument that is not bounded.
fn walkHasAnchors(features: *Features, from: *NodeBase, before: ?*NodeBase, asked: Arguments) bool {
    if (asked & features.bounds.unbounded != 0) return false;
    var anchors: Anchors = .{ .features = features };
    return eachHasAnchor(&anchors, features, from, before, asked, Anchors.reached) and anchors.end();
}

/// Where an anchor is from a change.
const FromChange = enum { around, beside };

/// The walk of `walkHasAnchors`: `reached` is given `whom`, and each anchor with its structure, what of `asked` it may have been asked for from
/// where it is, and that.
fn eachHasAnchor(whom: anytype, features: *const Features, from: *NodeBase, previous: ?*NodeBase, asked: Arguments, comptime reached: fn (@TypeOf(whom), *NodeBase, element_style.ElementStyle.Structure, Arguments, comptime FromChange) bool) bool {
    const bounds = &features.bounds;
    var parent = from;
    var before = previous;
    var left = asked;
    while (left != 0) {
        const host: ?*NodeBase = if (parent.node_type == NodeBase.ELEMENT_NODE) null else shadowHostOf(parent);
        if (parent.node_type != NodeBase.ELEMENT_NODE and host == null) return true;
        const holder = host orelse parent;
        if (holder.registeredInstance() == null) return false;
        if (styleOf(holder)) |holder_state| {
            if (holder_state.structure.sibling_has_anchors and left & bounds.beside() != 0) {
                // From the last child there is, where one after the change may be an anchor too.
                var of_each = left & bounds.beside() & bounds.placed;
                var at = if (of_each != 0) elementAtOrBefore(parent.lastChild()) else before;
                while (at) |sibling| : (at = elementSibling(sibling, false)) {
                    const of_this = if (sibling == before) left & bounds.beside() else of_each;
                    if (sibling == before) of_each |= left & bounds.before;
                    if (of_this == 0) break;
                    if (sibling.registeredInstance() == null) return false;
                    const sibling_state = styleOf(sibling) orelse continue;
                    if (!reached(whom, sibling, sibling_state.structure, of_this, .beside)) return false;
                }
            }
            if (left & bounds.above != 0 and !reached(whom, holder, holder_state.structure, left & bounds.above, .around)) return false;
        }
        if (host != null) return true;
        left &= bounds.deep;
        before = elementSibling(parent, false);
        parent = parent.parent_node orelse return true;
    }
    return true;
}

/// The :has() anchors that one change reaches, whose match may be another now:
/// each itself - keeping its serial when its style comes out equal - where a
/// rule that asks is for it, and what matches on it: its next or later
/// siblings, and what those rules are for in it (Blink's
/// StyleEngine::InvalidateElementAffectedByHas: SetNeedsStyleRecalc for a
/// subject :has(), the :has() invalidation sets for a non-subject one).
const Anchors = struct {
    features: *Features,
    /// The arguments with an anchor around the change whose descendants match on
    /// it, and the uppermost one so far for each: the others are in it, so what
    /// is in them is looked for once (`end`).
    of_descendants: Arguments = 0,
    uppermost: [Argument.most]*NodeBase = undefined,

    /// `asked`: what `anchor` may have been asked for from where it is.
    fn reached(self: *Anchors, anchor: *NodeBase, structure: element_style.ElementStyle.Structure, asked: Arguments, comptime place: FromChange) bool {
        const features = self.features;
        // Asked as what a rule is for alone? (Of a rule for a part the match
        // sees the host's compound as its last one,
        // `x-card:has(.a)::part(title)`: what the rule is for is in the host's tree.)
        const as_subject = !structure.has_non_subject_anchor and !(structure.has_anchor and anchor.is_shadow_host and features.uses_part);
        if (as_subject and !structure.has_anchor) return true;
        var own = false;
        var beside: Relation = .{};
        var within: Arguments = 0;
        var left = asked;
        while (left != 0) : (left &= left - 1) {
            const argument = &features.arguments.items[@ctz(left)];
            if (!argument.isAskedOf(anchor)) continue;
            own = own or argument.of_anchor;
            if (as_subject) continue;
            beside = beside.merge(argument.outer);
            if (argument.outer.ancestor) within |= left & (~left + 1);
        }
        if (own and !invalidate(anchor, true)) return false;
        switch (place) {
            .around => {
                self.of_descendants |= within;
                while (within != 0) : (within &= within - 1) self.uppermost[@ctz(within)] = anchor;
            },
            .beside => if (within != 0 and !self.subjectsIn(anchor, within)) return false,
        }
        return invalidateSiblings(anchor, beside);
    }

    /// What is left to be done once each anchor was reached.
    fn end(self: *Anchors) bool {
        while (self.of_descendants != 0) {
            const anchor = self.uppermost[@ctz(self.of_descendants)];
            var its: Arguments = 0;
            var left = self.of_descendants;
            while (left != 0) : (left &= left - 1) {
                if (self.uppermost[@ctz(left)] == anchor) its |= left & (~left + 1);
            }
            self.of_descendants &= ~its;
            if (!self.subjectsIn(anchor, its)) return false;
        }
        return true;
    }

    /// What the rules that ask for one of `arguments` are for in `anchor`: the descendants
    /// that their subjects can match (queue 233), or all of them, where one of
    /// those names nothing.
    ///
    /// Once between updates, however many changes under it reach the anchor
    /// (Blink schedules the anchor's :has() invalidation sets and walks them at
    /// the next update; WPT's css/selectors/invalidation/has-complexity.html
    /// appends and removes 25,000 elements under one).
    fn subjectsIn(self: *Anchors, anchor: *NodeBase, arguments: Arguments) bool {
        var sets: SetList = .{};
        var left = arguments;
        while (left != 0) : (left &= left - 1) {
            const subjects = &self.features.arguments.items[@ctz(left)].subjects;
            if (subjects.whole or !sets.add(subjects)) return invalidate(anchor, false);
        }
        return invalidateDescendantsOnce(self.features, anchor, &sets);
    }
};

/// A shadow root's host; null for any other node.
pub fn shadowHostOf(node: *NodeBase) ?*NodeBase {
    if (node.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return null;
    const root = node.registeredInstance() orelse return null;
    if (root.vtable != &interfaces.ShadowRoot.vtable) return null;
    const host = interfaces.ShadowRoot.get_host(root) catch return null;
    return instance_bridge.getNodeBase(host);
}

/// DOM insert or remove steps for `node` under `parent`, just after its
/// node document's tree version moved for the link or unlink
/// (refcount.linkChild, refcount.unlinkChildHeld): `previous` and `next`
/// are its siblings at the change (for a removal, the ones it had). The
/// styles the change can make stale invalidated, and the change handled -
/// unless it reaches what this does not model (`reachesDocument`,
/// `textReaders`, :has()), when the move stands and every style of the
/// document is stale, as before. Blink's Element::ChildrenChanged:
/// CheckForEmptyStyleChange, then ContainerNode::CheckForSiblingStyleChanges
/// (core/dom/container_node.cc), whose flags the matcher records
/// (ElementStyle.Structure); WebKit's Style::ChildChangeInvalidation::
/// checkForSiblingStyleChanges (Source/WebCore/style/
/// ChildChangeInvalidation.cpp).
pub fn childListChanged(parent: *NodeBase, node: *NodeBase, previous: ?*NodeBase, next: ?*NodeBase, inserted: bool) void {
    // A change in a tree out of the document (a fragment, a removed
    // subtree, a template's contents in this document).
    const document = parent.getNodeDocument() orelse return;
    if (!parent.is_connected) return detachedChangeHandled(document);
    const styled = styledDocument(document) orelse return;
    // The serial this change's walk memos stand under, and a removed walked
    // root forgets them all before it can be freed (WalkMemo).
    styled.features.noteSerial(parent);
    if (!inserted) styled.features.noteRemoved(node);
    if (!inserted and isSummary(node)) tellOfSummary(styled.engine, parent, node);
    if (childListInvalidation(styled.features, parent, .of(styled.features, document, parent, .change), node, previous, next, inserted)) handled(styled.engine);
}

/// `childListChanged` for several children that come to one parent, or go from it, in one change of the tree: what is the
/// parent's to say - whether its document's styles were read, who reads the text under it - is asked once for all of them
/// (lane ins653, GitHub #856). Each child is a call of `changed`, after its own tree version move, as there.
///
/// It stands while nothing but those links and unlinks happens. A step that runs between two of them may change what it says:
/// its holder asks again then (`of`).
pub const ChildList = struct {
    parent: *NodeBase,
    /// Null where every change is left to the tree version's move, or `detached` is.
    styled: ?Styled = null,
    of_parent: OfParent = .document_wide,
    /// The engine of a parent that is out of its document (`detachedChangeHandled`).
    detached: ?*engine_mod.StyleEngine = null,

    /// `parent`'s, whose node document's own node is `document`.
    pub fn of(parent: *NodeBase, document: *NodeBase) ChildList {
        if (!parent.is_connected) return .{ .parent = parent, .detached = readEngine(document) };
        const styled = styledDocument(document) orelse return .{ .parent = parent };
        return .{ .parent = parent, .styled = styled, .of_parent = .of(styled.features, document, parent, .change) };
    }

    pub fn changed(self: *const ChildList, node: *NodeBase, previous: ?*NodeBase, next: ?*NodeBase, inserted: bool) void {
        const parent = self.parent;
        if (self.detached) |engine| return engine.domChangesUnread(1);
        const styled = self.styled orelse return;
        if (audits) if (parent.getNodeDocument()) |document| if (!std.meta.eql(OfParent.of(styled.features, document, parent, .audit), self.of_parent)) invariant.fail(@src(), "what several children's parent says of its styles changed between two of them");
        styled.features.noteSerial(parent);
        if (!inserted) styled.features.noteRemoved(node);
        if (!inserted and isSummary(node)) tellOfSummary(styled.engine, parent, node);
        if (childListInvalidation(styled.features, parent, self.of_parent, node, previous, next, inserted)) handled(styled.engine);
    }
};

/// What a change among `parent`'s children reaches, whichever child it is.
const OfParent = union(enum) {
    /// Every style of the document, by one of the reasons at `childListChanged`.
    document_wide,
    /// A use element's instance tree, whole.
    use_tree,
    /// The styles that `childListInvalidation` finds, and who reads the text and the elements under the parent.
    readers: TextReaders,

    /// `asked_by`: a Debug check of the answer is no question of a change's (work_counts).
    fn of(features: *const Features, document: *const NodeBase, parent: *NodeBase, comptime asked_by: enum { change, audit }) OfParent {
        // Document-wide, by what the change reaches (each a reason above):
        // a :has() in an @scope boundary;
        if (features.has_in_scope) return .document_wide;
        // a Document's children (a shadow root's are handled below, with every
        // structural relation taken as read), and a use element's instances,
        // which match another tree's sheets;
        const shadow_root = isShadowRootOfHost(parent);
        if (parent.node_type != NodeBase.ELEMENT_NODE and !shadow_root) return .document_wide;
        // a use element's instances match another tree's sheets: its
        // instance tree, whole (invalidateUseTree);
        if (inUseShadowTreeOf(parent, document)) return .use_tree;
        if (parent.registeredInstance() == null) return .document_wide;
        // what reads the text and the elements under the parent: a dir=auto
        // element's direction, a textarea's value; a host's light tree, a
        // select's contents.
        const readers = if (asked_by == .change) textReaders(parent) else textReadersByName(parent);
        return if (readers.document_wide) .document_wide else .{ .readers = readers };
    }
};

fn isShadowRootOfHost(parent: *NodeBase) bool {
    return parent.node_type == NodeBase.DOCUMENT_FRAGMENT_NODE and shadowHostOf(parent) != null;
}

fn childListInvalidation(features: *Features, parent: *NodeBase, of_parent: OfParent, node: *NodeBase, previous: ?*NodeBase, next: ?*NodeBase, inserted: bool) bool {
    const readers = switch (of_parent) {
        .document_wide => return false,
        .use_tree => return invalidateUseTree(parent),
        .readers => |readers| readers,
    };
    const shadow_root = isShadowRootOfHost(parent);
    const document = parent.getNodeDocument() orelse return false;
    // What reaches a style outside the selectors: a control the form, the
    // fieldsets and the radio buttons that have a state by it, and a few
    // elements every style of the document (`reachesDocument`).
    if (node.node_type == NodeBase.ELEMENT_NODE and !form_invalidation.elementMoved(features, document, parent, node)) return false;
    // A parent whose style was never resolved records no structure (the
    // matcher records it while it matches the parent's children:
    // selector_matching.recordStructure), and no cached style under it can
    // exist - a read of anything under it resolves it first (the lineage):
    // its :empty and its children's positions reach no cached style (Blink's
    // ContainerNode::ChildrenChanged checks the ChildrenAffectedBy* flags
    // style recalc sets, none on an element never recalculated). The :has()
    // anchors above it and the text readers are still reached.
    //
    // A shadow root records no structure: the matcher records a child's
    // structural reads on its parent element, and a shadow root is none
    // (Blink records them on the ShadowRoot itself - SelectorChecker sets
    // the ContainerNode's ChildrenAffectedBy* restyle flags on the
    // parentNode, and ContainerNode::CheckForSiblingStyleChanges reads them
    // for any container). Every structural relation of its children is
    // taken as read: the cost is its children, not the document's elements.
    const flags: element_style.ElementStyle.Structure = if (shadow_root) .{
        .first_child = true,
        .last_child = true,
        .forward = true,
        .backward = true,
        .direct_adjacent = true,
        .indirect_adjacent = true,
    } else if (styleOf(parent)) |state| state.structure else .{};
    // The :has() anchors the change may reach: when an argument reads
    // positions or any element, or names something in the inserted or
    // removed subtree (Blink's StyleEngine::
    // ScheduleInvalidationsForHasPseudoAffectedByInsertion and ...ByRemoval,
    // filtered by RuleInvalidationData::
    // NeedsHasInvalidationForInsertedOrRemovedElement; WebKit's
    // ChildChangeInvalidation::traverseAddedElements and
    // traverseRemovedElements).
    if (features.uses_has) {
        if (!walkHasAnchors(features, parent, elementAtOrBefore(previous), argumentsReachedBy(features, node))) return false;
    }

    if (readers.element) |element| if (!textReaderChanged(features, element)) return false;
    if (readers.area) |area| if (!areaTextChanged(features, document, area)) return false;
    if (readers.select) |select| if (!form_invalidation.selectChanged(features, document, select)) return false;
    if (node.node_type == NodeBase.ELEMENT_NODE and inserted) {
        if (!markInserted(node)) return false;
    }
    // A summary that goes from a closed details leaves the next one shown,
    // below which no update resolved a style (engine.updateSubtreeWith).
    if (!inserted and isSummary(node)) if (summaryNowShown(parent, node)) |shown| {
        if (!markInserted(shown)) return false;
    };
    if (flags.goByContents()) {
        // :empty: the parent's state flips when the node was its only element
        // or text with data (Blink's Element::CheckForEmptyStyleChange).
        if (flags.empty and isContent(node) and !hasContentChild(parent, if (inserted) node else null)) {
            if (!invalidateStructural(parent, features.structural.empty)) return false;
        }
        // HTML 15.3.9: in quirks mode what is first or last in a body or a cell, and what has nothing in
        // it, has other margins of the sheet's, where a style match asked (html-quirks.css).
        if ((flags.edge_nodes or flags.blank) and margin_quirks.isSubstantial(node) and !quirkMarginsMoved(parent, flags, previous, next)) return false;
    }
    // The sibling checks see elements only (an element was inserted or
    // removed; a text or comment child moves no element's position).
    if (node.node_type != NodeBase.ELEMENT_NODE) return true;
    const before = elementAtOrBefore(previous);
    const after = elementAtOrAfter(next);
    // A drop-down shows its first child, where that is a button, and has the
    // others in its picker, whose style they inherit (engine.isSelectButton).
    if (before == null and readers.select == parent) if (after) |first| {
        if (element_data.ofElement(first).name.is(.html, "button") and !invalidate(first, false)) return false;
    };
    // Forward positional reads (:nth-child, :nth-of-type, :first-of-type,
    // :only-of-type, sibling-index()) of the elements after it, backward
    // ones of those before it: every child (Blink's
    // StyleEngine::ScheduleNthPseudoInvalidations; WebKit's
    // invalidateForForward/BackwardPositionalRules walk one side).
    if ((flags.forward and after != null) or (flags.backward and before != null)) {
        const relation = features.structural.forward.merge(features.structural.backward);
        if (relation.document) return false;
        // Every child, as a subject (Blink's NthSiblingInvalidationSet
        // matches every sibling): a sibling relation of the reads reaches no
        // element but them, and their subtrees only through a sibling
        // compound in an ancestor position (`sibling_subtree`). Reads in an
        // ancestor position reach, under each child, the elements their
        // rules' subjects name (`positional_subjects`, Blink's
        // sibling-descendant set) - or, when some subject names nothing, the
        // child's subtree.
        const narrowed = !relation.ancestor or !features.positional_subjects.whole;
        const keep = narrowed and !relation.sibling_subtree;
        var child = parent.firstChild();
        while (child) |c| : (child = c.next_sibling) {
            if (c == node or c.node_type != NodeBase.ELEMENT_NODE) continue;
            // (Or its contents asked for its place themselves.)
            const is_whole = !keep or (if (styleOf(c)) |state| state.structure.contents_count else false);
            if (!invalidate(c, !is_whole)) return false;
            if (is_whole or !relation.ancestor or (c.firstChild() == null and !c.is_shadow_host)) continue;
            var sets: SetList = .{};
            _ = sets.add(&features.positional_subjects);
            if (!invalidateDescendantsOnce(features, c, &sets)) return false;
        }
    }
    // :first-child: the element after it was first before an insertion,
    // or is first after a removal; :last-child, the element before it.
    if (flags.first_child and before == null) if (after) |first| {
        if (!invalidatePositional(features, first, features.structural.first_child, &features.first_child_subjects)) return false;
    };
    if (flags.last_child and after == null) if (before) |last| {
        if (!invalidatePositional(features, last, features.structural.last_child, &features.last_child_subjects)) return false;
    };
    // `+` and `~`: the elements after it read their earlier siblings
    // (Blink's ScheduleInvalidationsForInsertedSibling and
    // ScheduleInvalidationsForRemovedSibling, reduced to the flags). `~`:
    // every following element. `+`: the next one, and the ones a longer
    // run of `+` reaches from it (its relation's sibling bits).
    if (flags.indirect_adjacent) {
        const relation = features.structural.adjacent;
        if (relation.document) return false;
        var at = after;
        while (at) |sibling| : (at = elementSibling(sibling, true)) {
            if (!invalidate(sibling, relation.subjectOnly())) return false;
        }
    } else if (flags.direct_adjacent) if (after) |next_element| {
        if (!invalidateStructural(next_element, features.structural.adjacent)) return false;
    };
    return true;
}

/// What counts for the margins of quirks mode (margin_quirks.zig) came or went between `previous` and
/// `next`, children of `parent`: the styles that a match asked it for are stale. The first element is
/// the one that may have been first, or is now, and the last one the last. None of them is for
/// anything but its own margins: nothing inherits these.
noinline fn quirkMarginsMoved(parent: *NodeBase, asked: element_style.ElementStyle.Structure, previous: ?*NodeBase, next: ?*NodeBase) bool {
    if (asked.blank and !invalidate(parent, true)) return false;
    if (!asked.edge_nodes) return true;
    const before = elementAtOrBefore(previous);
    const after = elementAtOrAfter(next);
    if (before == null) if (after) |first| if (!invalidate(first, true)) return false;
    if (after == null) if (before) |last| if (!invalidate(last, true)) return false;
    return true;
}

/// DOM "replace data" for `node`, just after its node document's tree
/// version moved for the change (refcount.characterDataChanged): a text's
/// data reaches the selectors Crane matches through the readers of
/// `textReaders` and through :empty, which reads whether there is any
/// (`was_empty`: there was none before), and a comment's or processing
/// instruction's none (an xml-stylesheet's moves the sheets by its own
/// path). Blink's CharacterData::DidModifyData ->
/// ContainerNode::ChildrenChanged(kTextChanged).
pub fn characterDataChanged(node: *NodeBase, was_empty: bool) void {
    textChanged(node, was_empty, node.getNodeDocument() orelse return, 1);
}

/// `characterDataChanged` in `document`, the node document's own node, for `moves` moves of its tree version. New data is
/// one. Two are a Text that is the one child of its parent, in the place of a Text that was: `childListInvalidation` would
/// look at the same elements for the one that went and for the one that came. It would find no more. :empty reads of either
/// whether it has data, a :has() argument reads a text by nothing else (`argumentsReachedBy`), and it is no element that has
/// a position, a style or a style of others to reach.
pub fn textChanged(node: *NodeBase, was_empty: bool, document: *NodeBase, comptime moves: u2) void {
    const engine = readEngine(document) orelse return;
    const parent = node.parent_node orelse return engine.domChangesUnread(moves);
    if (engine.resourceState()) |resources| if (parent.is_connected) resources.textsChanged(parent);
    // Out of the document; or a comment's or a processing instruction's
    // data, which no style reads (an xml-stylesheet's moves the sheets by
    // its own path); or a shadow root's text, assigned nowhere and read by
    // no auto direction above the root (a Document has no text child).
    if (!parent.is_connected or (node.node_type != NodeBase.TEXT_NODE and node.node_type != NodeBase.CDATA_SECTION_NODE) or
        parent.node_type != NodeBase.ELEMENT_NODE) return engine.domChangesUnread(moves);
    if (inUseShadowTreeOf(parent, document)) {
        if (invalidateUseTree(parent)) engine.domChangesHandled(moves);
        return;
    }
    const readers = textReaders(parent);
    if (!readers.isNone()) {
        // A style changed by a text may bring a resource; no other element's does.
        _ = usedResourcesStale(document);
        if (readers.document_wide) return;
        const features = featuresOf(engine) orelse return;
        if (features.opaque_selector) return;
        features.noteSerial(parent);
        if (readers.element) |reader| if (!textReaderChanged(features, reader)) return;
        if (readers.area) |area| if (!areaTextChanged(features, document, area)) return;
        if (readers.select) |select| if (!form_invalidation.selectChanged(features, document, select)) return;
    }
    const emptied = was_empty == isContent(node);
    if (emptied and !emptinessChanged(engine, document, parent, node)) return;
    // In quirks mode it may be white space now, or be that no more: margins go by it.
    const asked = engine.inQuirksMode() and if (styleOf(parent)) |state| state.structure.edge_nodes or state.structure.blank else false;
    if (asked and !quirkMarginsMoved(parent, styleOf(parent).?.structure, node.previousSibling(), node.next_sibling)) return;
    engine.domChangesHandled(moves);
    // Most text is read by no style.
    if (readers.isNone() and !emptied and !asked) engine.handledUnread(moves);
}

/// `node`, a text in `parent`, got its first data or lost all it had: with no other child that counts, `parent` is :empty now
/// or is no more. That reaches `parent` and what the sheets match on it, where a style match asked (`Structure.empty`), and
/// the anchors of a :has() whose argument asks. False to leave the change to the document.
///
/// No other change of a text's data is asked about, as in WebKit (CharacterData.cpp makeChildChange: only data in the place of
/// data is TextChanged, for which ChildChangeInvalidation::emptyStateMayChange is false). Gecko knows it of data that is
/// appended (RestyleManager::CharacterDataChanged), and Blink asks the siblings at each change (Element::
/// CheckForEmptyStyleChange).
noinline fn emptinessChanged(engine: *engine_mod.StyleEngine, document: *const NodeBase, parent: *NodeBase, node: *NodeBase) bool {
    if (hasContentChild(parent, node)) return true;
    const features = featuresOf(engine) orelse return false;
    const relation = features.structural.empty;
    // In an @scope boundary, or in an argument that can match above its anchor: every style's, as for a child.
    if (features.opaque_selector or relation.document or (relation.in_has and features.has_in_scope)) return false;
    const asked = if (styleOf(parent)) |state| state.structure.empty else false;
    if (!asked and !relation.in_has) return true;
    // A style changed by a text may bring a resource.
    _ = usedResourcesStale(document);
    if (relation.in_has) if (parent.parent_node) |above| {
        features.noteSerial(parent);
        if (!walkHasAnchors(features, above, elementSibling(parent, false), features.argument_empty)) return false;
    };
    return !asked or invalidateStructural(parent, relation);
}
