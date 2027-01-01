//! What one change of the tree, or one clone, asks and runs beside itself, counted for a test: the pages where a change is slow
//! are the ones where it asks the same thing twice, or asks each of many things that have nothing to do with it (lane ins653,
//! GitHub #653). It exists in test builds only: no other build has the variable or an add.

const builtin = @import("builtin");
const hook = @import("hook.zig");

pub const Counts = struct {
    /// Looks at the elements above a text, for one whose style or value reads it (style/invalidation.zig textReaders).
    text_readers: u64 = 0,
    /// Live ranges whose boundary points a direct writer's question read (mutation.zig RangesOf).
    ranges: u64 = 0,
    /// Live ranges and NodeIterators of a document that anybody went over, once for each pass (live_range_list.zig).
    live_visits: u64 = 0,
    /// Live ranges whose ends an editing command wrote again after a move (html execcommand/common.zig movePreservingRanges).
    ranges_rewritten: u64 = 0,
    /// Runs of a parent's children changed steps by a direct writer, or for a Text that stays and has new data (mutation.zig).
    children_steps: u64 = 0,
    /// Attribute selectors whose names and value a query readied for its matcher (selector_matching.zig AttributeOperands).
    operands: u64 = 0,
    /// Values serialized for an IndexedDB record: put()'s, add()'s and a cursor's update()'s.
    values_serialized: u64 = 0,
    /// Attributes that a property or an algorithm of Crane's own set or removed the direct way (element_attributes.zig).
    quiet_attributes: u64 = 0,
    /// Clones that nobody is told of and that read their documents, and had not what they need from the last one (node_copy.zig
    /// Last).
    clone_documents: u64 = 0,
    /// Fragments, texts and comments that script asked for and that the construction steps of their interface built (node_copy.zig
    /// newIn).
    built_by_steps: u64 = 0,
    /// Nodes that the axes of an XPath expression's steps came to (xpath/evaluation.zig).
    xpath_nodes: u64 = 0,
    /// XPath expressions compiled from their text (xpath/parser.zig).
    xpath_compiles: u64 = 0,
    /// Lists that were looked for in the tree, for the first time or again: a collection's elements (HTMLCollection), a control's labels
    /// and the elements by a name (NodeList).
    lists_filled: u64 = 0,
    /// Hrefs of links that a getter parsed (hyperlink_url.zig).
    link_urls_parsed: u64 = 0,
    /// Items that a NodeList or an HTMLCollection was asked for one by one (their `direct_item`).
    list_items: u64 = 0,
    /// Dead trees that were read once, in the order of their nodes, before those were freed (refcount_teardown.zig releaseDead): a node with
    /// nothing in it is none.
    dead_trees_read: u64 = 0,
    /// Looks at dead wrappers that wait, for what goes with them (refcount_teardown.zig `weighEvenly`), and the wrappers that those looked at.
    waiting_weighed: u64 = 0,
    waiting_looks: u64 = 0,
    /// Elements that the walks for live lists came to (HTMLCollection.zig `Taken.came`).
    list_elements: u64 = 0,
    /// `use` elements that a change of the tree or of an attribute was held against: whether it is in what they show, or moved an ID they name
    /// (svg_use_shadow.zig).
    icons_asked: u64 = 0,
    /// Children that a `childNodes` or a `children` list came to on its way to what it was asked for, or that a place among the siblings
    /// was counted by (child_index.zig, NodeBase.index).
    children_walked: u64 = 0,
    /// Walks over a document for the elements that have other fonts for a face that came or went (style/layout_fonts.zig `moved`), and the elements that were
    /// told of it.
    font_walks: u64 = 0,
    font_tells: u64 = 0,
    /// Cascades of an element for the computed values of one keyframe (animations/effect_stack.zig).
    keyframe_cascades: u64 = 0,
    /// Styles made of an element's own and the values that its animations give it now (style/engine.zig `resolveAnimated`).
    animated_styles: u64 = 0,
    /// Those that were made without a cascade, of the keyframes of the last one and the style without them (animations/effect_stack.zig `moved`).
    styles_moved: u64 = 0,
    /// Effects that were put in the index of who animates what, for the first time or again (animations/effect_stack.zig `current`).
    effects_indexed: u64 = 0,
    /// Animations that a frame looked at, once for each time (animations/registry.zig `awakeTimedBy`), and that it went through for what
    /// replaces what.
    animations_seen: u64 = 0,
    /// AnimationEvents and TransitionEvents that were made (animations/registry.zig).
    style_events_made: u64 = 0,
    /// Transitions that were handed to a script, which gives them and their effects wrappers (animations/css_transitions.zig `show`), and those that
    /// went without that ever having been (animations/registry.zig `free`).
    transitions_shown: u64 = 0,
    transitions_unseen: u64 = 0,
    /// Elements whose attributes were looked through for the language that an element has (selector_matching.zig).
    languages_read: u64 = 0,
    /// Elements that were asked for the next one beside them to count an element's place among its siblings (selector_matching.zig).
    siblings_counted: u64 = 0,
    /// Elements and pseudo-elements whose starting style was looked for, which matches all rules again (style/engine.zig `startingStyle`).
    starting_styles: u64 = 0,
    /// Sheets whose rules were gone through for the names that a change of an element is held against (style/engine.zig `invalidationFeatures`,
    /// `extendFeaturesWith`).
    sheets_named: u64 = 0,
    /// Names in the sheets' selectors that were given their numbers, or found again by them (style/invalidation.zig `Numbers`).
    names_numbered: u64 = 0,
    /// Elements that were held against the <scope-start> of an @scope rule (selector_matching.zig `StyleMatcher.scopeActivations`, `isScopeStart`).
    scope_starts: u64 = 0,
    /// Insertions whose nodes were gone over again for those with post-connection steps (mutation.zig).
    post_connection_walks: u64 = 0,
    /// Changes of a document, and elements of what came or went, that its query lists looked at (query_index.zig `mayLook`).
    query_looks: u64 = 0,
    /// querySelector() and querySelectorAll() calls that looked at the tree or at a list of the query index for their answer
    /// (selector_matching.zig `findFirst`, `findEvery`).
    searches: u64 = 0,
    /// Styles that the looks for pictures and fonts read (style/resource_loading.zig `State.last_selection_reads`).
    picture_styles: u64 = 0,
    /// PageSwapEvents that were made (navigation_api.zig).
    pageswaps_made: u64 = 0,
};

const test_build = if (builtin.is_test) struct {
    // process-wide: a test build's pointer to the counts its test owns, null but while that test's override lives (hook.zig restores it); no other build has it
    var owned: hook.Hook(?*Counts) = .init(null);
} else struct {};

/// Count into `counts` until the override is restored.
pub fn overrideForTest(counts: *Counts) @TypeOf(test_build.owned).Override {
    return test_build.owned.overrideForTest(counts);
}

/// What is counted between `begin` and `end` is taken back: a step's own check of itself, which only a test makes, is none of the work that the test counts.
pub const Aside = struct {
    before: if (builtin.is_test) ?Counts else void,

    pub fn begin() Aside {
        if (comptime !builtin.is_test) return .{ .before = {} };
        return .{ .before = if (test_build.owned.get()) |counts| counts.* else null };
    }

    pub fn end(self: *const Aside) void {
        if (comptime !builtin.is_test) return;
        if (self.before) |before| if (test_build.owned.get()) |counts| {
            counts.* = before;
        };
    }
};

/// One more of `what`, where a test counts.
pub inline fn add(comptime what: @TypeOf(.enum_literal)) void {
    addSome(what, 1);
}

/// `number` more of `what`.
// inline: `what` is known when Crane is compiled, and no build but a test's has anything of it.
pub inline fn addSome(comptime what: @TypeOf(.enum_literal), number: u64) void {
    if (comptime !builtin.is_test) return;
    if (test_build.owned.get()) |counts| @field(counts, @tagName(what)) += number;
}
