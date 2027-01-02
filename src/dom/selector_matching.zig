//! Matching parsed selectors (src/selector/) against the DOM's elements:
//! DOM's querySelector, querySelectorAll, matches, webkitMatchesSelector
//! and closest.
//!
//! Spec:
//! - DOM 1.3 "scope-match a selectors string", 4.9 matches() / closest()
//! - Selectors 4 17.3 "match a selector against an element", 17.5 "match a
//!   selector against a tree" (specs/w3c/selectors-4.md)
//! - HTML 4.16.2 "Case-sensitivity of selectors" (specs/whatwg/html.md)
//! - CSS Scoping 3.1.1: for selectors matched in a shadow tree, the shadow
//!   host is the featureless parent of the tree's top-level elements.
//!
//! The walk follows the tree's own links (NodeBase) and reads an element's
//! names, ID, classes and attributes in place (dom.element_data); runtime
//! state - focus, form controls, custom states - comes through the owners'
//! hooks. No impl is named here (AGENTS.md "The impls boundary").
//!
//! Complex selectors match right to left with Stylo's failure results
//! (servo/components/selectors/matching.rs, matches_complex_selector_internal):
//! a failed combinator step says how far back to restart, which keeps
//! `a b c d` linear in depth rather than exponential.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const selector = @import("selector");
const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");
const element_data = @import("element_data.zig");
const work_counts = @import("work_counts.zig");
const character_data = @import("character_data.zig");
const attribute_values = @import("attribute_values.zig");
const attribute_names = @import("attribute_names.zig");
const query_index = @import("query_index.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");
const CallText = @import("call_text.zig").CallText;
/// A reader's view of an element's data: its attributes' ids decode with its
/// Browser's tables (lane nd2 batch 2). Passed by value.
const ElementData = element_data.View;
const AttributeEntry = element_data.AttributeEntry;
const html_pseudo_classes = @import("html_pseudo_classes.zig");
const inspector_probes = @import("inspector_probes.zig");

/// Whether DevTools forces `which` on `element` (CSS.forcePseudoState):
/// one load and a branch while no DOM agent is enabled anywhere.
inline fn forced(element: *runtime.Instance, which: inspector_probes.ForcedPseudo) bool {
    return inspector_probes.active() and inspector_probes.forcePseudoState(element, which);
}
const focus_matching = @import("focus_matching.zig");
const custom_elements = @import("custom_elements.zig");
const target_element = @import("target_element.zig");
const element_style = @import("style/element_style.zig");
const margin_quirks = @import("style/margin_quirks.zig");
const Mentions = @import("style/match_sharing.zig").Mentions;
const document_internals = @import("document_internals.zig");
const invariant = @import("invariant");
const hot = invariant.hot;

const SelectorList = selector.SelectorList;
const SelectorQueryCache = selector.SelectorQueryCache;
/// What a search of a text last found (not `Answer`, of one element).
const LastFound = selector.answer.Answer;
const refcount = @import("refcount.zig");
const ComplexSelector = selector.ComplexSelector;
const CompoundSelector = selector.CompoundSelector;
const SimpleSelector = selector.SimpleSelector;
const Combinator = selector.Combinator;
const AttributeSelector = selector.AttributeSelector;
const elementAfter = @import("descendant_elements.zig").elementAfter;
const PseudoClassKind = selector.PseudoClassKind;
const NthPattern = selector.NthPattern;

const debug_checks = @import("builtin").mode == .debug;

const ELEMENT_NODE: u16 = 1;
const DOCUMENT_NODE: u16 = 9;
const DOCUMENT_FRAGMENT_NODE: u16 = 11;
const TEXT_NODE: u16 = 3;
const CDATA_SECTION_NODE: u16 = 4;

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";
const xml_namespace = "http://www.w3.org/XML/1998/namespace";

pub const Error = error{ SyntaxError, OutOfMemory };

// ============================================================================
// DOM entry points
// ============================================================================

/// DOM querySelector(selectors): the first element, in tree order, among
/// `scope`'s descendants that scope-matches `selectors`; null when none.
///
/// The selector comes parsed from the document's cache (`Selectors`), and
/// one with an ID selector finds its candidates through the tree scope's ID
/// map (`forEachById`): the general walk's answer, without walking the tree.
pub fn querySelector(scope: *runtime.Instance, selectors: []const u8) Error!?*runtime.Instance {
    const scope_node = instance_bridge.getNodeBase(scope) orelse return querySelectorGeneral(scope, selectors);
    const call: DomCall = .of(scope_node, scope);
    // DOM "scope-match a selectors string" steps 1-2: parse, or throw.
    const parsed = try Selectors.get(call.caches(), scope, selectors);
    defer parsed.deinit();
    var worked = false;
    const found = call.first(scope_node, scope, parsed.list, parsed.plan, &worked);
    // The query's one failure.
    if (found == .ask) return error.OutOfMemory;
    return instanceOf(@constCast(found.node() orelse return null));
}

/// `querySelector` for a direct member, as `matchesText` is `matches`.
pub fn querySelectorText(scope: *const NodeBase, selectors: *CallText) FoundNode {
    const scope_node: *NodeBase = @constCast(scope);
    const instance = scope.instance();
    const call: DomCall = .of(scope_node, instance);
    const entry = Selectors.kept(call.caches(), selectors) orelse return .ask;
    if (entry.plan.answer.stamp != 0) if (Remembered.of(&call, scope_node, entry, false)) |answer| {
        const found: FoundNode = if (answer.len == 0) .none else @fromBackingInt(answer.addresses()[0]);
        if (debug_checks) Remembered.checkFirst(&call, scope_node, instance, entry, found);
        return found;
    };
    var worked = false;
    const found = call.first(scope_node, instance, &entry.list, &entry.plan, &worked);
    if (worked and entry.plan.lasts and found != .ask) Remembered.keepFirst(&call, scope_node, entry, found);
    return found;
}

/// `DomCall.first` with its buffers: the first match into `first`, which is
/// null. `worked`, which is false: whether it visited more than a few elements.
inline fn findFirst(operands: *AttributeOperands, call: *const DomCall, scope_node: *NodeBase, scope: *runtime.Instance, list: *const SelectorList, plan: *QueryPlan, first: *?*NodeBase, worked: *bool) error{OutOfMemory}!void {
    work_counts.add(.searches);
    var matcher = call.matcher(scope_node);
    const narrowing = &plan.narrowing;
    var nth_cache = NthIndexCache{ .allocator = scope.ctx.getAllocator() };
    defer nth_cache.deinit();
    matcher.nth_cache = &nth_cache;
    if (plan.attribute_operands) {
        operands.begin(call.browser);
        matcher.attribute_operands = operands;
    }
    QueryHas.begin(&matcher, plan.keeps_has);
    defer QueryHas.end(&matcher);
    const fast = plan.fast;
    const Sink = struct {
        fn take(out: *?*NodeBase, node: *NodeBase) error{OutOfMemory}!bool {
            out.* = node;
            return false;
        }
    };
    if (try forEachById(&matcher, scope_node, list, fast, narrowing, first, Sink.take)) return;
    // A query of this text ended at the first elements it met: so does this
    // one, most often, and nothing it could look up costs less.
    if (plan.ends_early) {
        if (try walkFirst(&matcher, scope_node, list, fast, first, Sink.take)) return;
        plan.ends_early = false;
    }
    var asked: Asked = .{};
    if (narrowing.subject) if (try forEachByIndex(false, &matcher, scope_node, list, fast, &asked, call.caches(), first, Sink.take)) |read| {
        worked.* = read > Asked.cheap(scope_node);
        asked.pay(&matcher, scope_node, read);
        return;
    };
    asked.tag = narrowing.tagOf(fast);
    const read = try forEachByTagOrRoots(false, &matcher, scope_node, list, fast, narrowing, &asked, call.caches(), first, Sink.take);
    if (read == .none) {
        const visited = try walkMatches(&matcher, scope_node, list, fast, first, Sink.take);
        plan.ends_early = visited <= Asked.cheap(scope_node);
        worked.* = !plan.ends_early;
        asked.pay(&matcher, scope_node, visited);
        return;
    }
    const visited = switch (read) {
        .roots, .tag => |visited| visited,
        .none, .nothing => 0,
    };
    worked.* = visited > Asked.cheap(scope_node);
    asked.pay(&matcher, scope_node, visited);
}

/// DOM querySelectorAll(selectors): every element among `scope`'s
/// descendants that scope-matches `selectors`, in tree order, appended to
/// `out` as tree nodes. Parsed and searched as `querySelector` is.
pub fn querySelectorAll(allocator: std.mem.Allocator, scope: *runtime.Instance, selectors: []const u8, out: *std.ArrayList(*NodeBase)) Error!void {
    const scope_node = instance_bridge.getNodeBase(scope) orelse return querySelectorAllGeneral(allocator, scope, selectors, out);
    const call: DomCall = .of(scope_node, scope);
    const parsed = try Selectors.get(call.caches(), scope, selectors);
    defer parsed.deinit();
    _ = try call.every(allocator, scope_node, parsed.list, parsed.plan, allocator, out);
}

/// What `querySelectorAllText` has, in one word, as `FoundNode`.
pub const Every = enum(usize) {
    /// The generic callback has to answer: a selector that does not parse, a document that keeps none, no memory.
    ask = 0,
    /// `out` has what was found, and it is not worth remembering.
    found = 1,
    /// An address: of the parse whose answer `out` is worth to be, or with `again_bit` of the answer that it has.
    _,

    const again_bit = 2;

    comptime {
        if (@alignOf(SelectorQueryCache.Entry) <= again_bit or @alignOf(LastFound) <= again_bit) @compileError("an address has no room for the bit");
    }

    /// It was asked before, and nothing has changed: `out` has nothing, and this has. Right until the tree is changed.
    pub fn again(self: Every) callconv(hot) ?*const LastFound {
        return if (@backingInt(self) & again_bit != 0) @ptrFromInt(@backingInt(self) - again_bit) else null;
    }

    /// Not of one that was asked before: whoever made a list of `out` gives it to `rememberEvery` with this, and runs no script before.
    pub fn worth(self: Every) callconv(hot) ?*SelectorQueryCache.Entry {
        return if (@backingInt(self) > @backingInt(Every.found)) @ptrFromInt(@backingInt(self)) else null;
    }
};

/// `querySelectorAll` for a direct member, as `querySelectorText` is `querySelector`'s; `out` grows with `room`.
pub fn querySelectorAllText(scope: *const NodeBase, selectors: *CallText, room: std.mem.Allocator, out: *std.ArrayList(*NodeBase)) Every {
    const scope_node: *NodeBase = @constCast(scope);
    const instance = scope.instance();
    const call: DomCall = .of(scope_node, instance);
    const entry = Selectors.kept(call.caches(), selectors) orelse return .ask;
    if (entry.plan.answer.stamp != 0) if (Remembered.of(&call, scope_node, entry, true)) |answer| {
        if (!answer.asked) Remembered.askedAgain(&call, scope_node, entry);
        if (debug_checks) Remembered.checkEvery(&call, scope_node, entry, answer) catch return .ask;
        return @fromBackingInt(@intFromPtr(answer) + Every.again_bit);
    };
    const before = out.items.len;
    const worked = call.every(instance.ctx.getAllocator(), scope_node, &entry.list, &entry.plan, room, out) catch return .ask;
    if (!worked and out.items.len <= before + LastFound.most_few) return .found;
    return if (entry.plan.lasts and Remembered.stands(scope_node)) @fromBackingInt(@intFromPtr(entry)) else .found;
}

/// `answer`, what a search of `scope` for the text of `entry` has just found, is remembered.
pub fn rememberEvery(scope: *const NodeBase, entry: *SelectorQueryCache.Entry, answer: *const LastFound) void {
    const call: DomCall = .of(@constCast(scope), scope.instance());
    Remembered.keep(&call, scope, entry, answer.*);
}

/// What the last search of a text found, for the next (GitHub #2354; selector.answer).
///
/// An answer is of one node and one version of its document, which every change of an element, an attribute or a text moves
/// (refcount.DocumentCounts.version), in a shadow tree and in a tree outside the document too; and of the document's mode, by which
/// classes and IDs are compared. What a selector can ask for besides is never remembered (QueryPlan.lasts).
///
/// It holds no node, and needs none held: the node that was asked is in its document, or is the document (`stands`), and so is all that
/// was found below it; an element of the document ends only after it was taken out, and that moves the version. So while the version is the
/// same every address is the element that it was. Of a node in no document this is not so: it can end with nothing changed, and another
/// one be made in its place.
///
/// And it keeps no array before it was asked for again: it goes with the last list that the page was given of it (selector.answer).
///
/// Only a search that did some work is remembered, or one with more than a few finds. One that is not asked again pays for what it can
/// not know: a look at one word before it, and a few stores after it.
///
/// On 43 recorded pages 29 % of 92,878 searches were asked again with nothing changed, and 3.9 % more after changes that could not touch
/// them, which a finer rule than the document's version would answer (December 30, 2026).
const Remembered = struct {
    fn stands(scope: *const NodeBase) bool {
        return scope.is_connected or scope.node_type == DOCUMENT_NODE;
    }

    /// The version and the mode of the document of `call`, never 0; 0 for no live document.
    fn stampOf(call: *const DomCall, counts: *const refcount.DocumentCounts) callconv(hot) u64 {
        return @as(u64, counts.version.tree) << 3 | @as(u64, @intFromBool(call.context.quirks)) << 2 | @as(u64, @intFromBool(call.context.html_document)) << 1 | 1;
    }

    fn countsOf(scope: *const NodeBase) callconv(hot) ?*refcount.DocumentCounts {
        return refcount.countsOfDocumentNode(@constCast(scope.getNodeDocumentConst() orelse return null));
    }

    /// The answer that `entry` has, if it is one of `scope` as the document is now, and has all that is asked for.
    fn of(call: *const DomCall, scope: *const NodeBase, entry: *const SelectorQueryCache.Entry, whole: bool) callconv(hot) ?*const LastFound {
        const answer = &entry.plan.answer;
        if (answer.scope != @intFromPtr(scope) or (whole and !answer.whole)) return null;
        return if (answer.stamp == stampOf(call, countsOf(scope) orelse return null)) answer else null;
    }

    fn keepFirst(call: *const DomCall, scope: *const NodeBase, entry: *SelectorQueryCache.Entry, found: FoundNode) void {
        if (!stands(scope)) return;
        keep(call, scope, entry, .{ .len = @intFromBool(found != .none), .found = .{ .few = .{ @backingInt(found), 0 } } });
    }

    fn keep(call: *const DomCall, scope: *const NodeBase, entry: *SelectorQueryCache.Entry, found: LastFound) void {
        var answer = found;
        answer.stamp = stampOf(call, countsOf(scope) orelse return);
        answer.scope = @intFromPtr(scope);
        (call.caches() orelse return).selectors.remember(entry, answer);
    }

    /// The answer of `entry` is given for the first time since it was found or since the last collection.
    noinline fn askedAgain(call: *const DomCall, scope: *const NodeBase, entry: *SelectorQueryCache.Entry) void {
        const answer = &entry.plan.answer;
        answer.asked = true;
        if (!answer.isShared() or answer.held_at != LastFound.not_held) return;
        const caches = call.caches() orelse return;
        const counts = countsOf(scope) orelse return;
        // The event loop finds what is held by the document's index.
        if (tree_ordered_map.hasIndexPlace(caches, call.document orelse return, counts.referencing_nodes)) caches.selectors.hold(entry, query_index.Index.most_held *| @as(usize, counts.referencing_nodes));
    }

    /// Debug: what is remembered is what a search finds now, which nobody counts.
    fn checkFirst(call: *const DomCall, scope: *NodeBase, instance: *runtime.Instance, entry: *SelectorQueryCache.Entry, answer: FoundNode) void {
        const aside: work_counts.Aside = .begin();
        defer aside.end();
        var worked = false;
        const found = call.first(scope, instance, &entry.list, &entry.plan, &worked);
        if (found != .ask and found != answer) invariant.fail(@src(), "a remembered querySelector() is not what a search finds");
    }

    fn checkEvery(call: *const DomCall, scope: *NodeBase, entry: *SelectorQueryCache.Entry, answer: *const LastFound) error{OutOfMemory}!void {
        const aside: work_counts.Aside = .begin();
        defer aside.end();
        const allocator = scope.instance().ctx.getAllocator();
        var found: std.ArrayList(*NodeBase) = .empty;
        defer found.deinit(allocator);
        _ = try call.every(allocator, scope, &entry.list, &entry.plan, allocator, &found);
        if (!std.mem.eql(usize, @ptrCast(found.items), answer.addresses())) invariant.fail(@src(), "a remembered querySelectorAll() is not what a search finds");
    }
};

/// What a document's answers are held against after a collection (selector.cache.SelectorQueryCache `collectionOver`).
pub const AnswersNow = struct {
    version: u64,

    /// Null for no live document.
    pub fn of(document: *NodeBase) ?AnswersNow {
        return .{ .version = (refcount.countsOfDocumentNode(document) orelse return null).version.tree };
    }

    /// Whether `answer` is of the document as it is now. (Of another mode it is a few bits below that, and is never given: `Remembered.of`.)
    pub fn stands(self: AnswersNow, answer: *const LastFound) bool {
        return answer.stamp >> 3 == self.version;
    }
};

/// `DomCall.every` with its buffers. Whether it visited more than a few elements.
inline fn findEvery(operands: *AttributeOperands, call: *const DomCall, allocator: std.mem.Allocator, scope_node: *NodeBase, list: *const SelectorList, plan: *QueryPlan, room: std.mem.Allocator, out: *std.ArrayList(*NodeBase)) error{OutOfMemory}!bool {
    work_counts.add(.searches);
    var matcher = call.matcher(scope_node);
    const narrowing = &plan.narrowing;
    var nth_cache = NthIndexCache{ .allocator = allocator };
    defer nth_cache.deinit();
    matcher.nth_cache = &nth_cache;
    if (plan.attribute_operands) {
        operands.begin(call.browser);
        matcher.attribute_operands = operands;
    }
    QueryHas.begin(&matcher, plan.keeps_has);
    defer QueryHas.end(&matcher);
    const fast = plan.fast;
    const Sink = struct {
        list: *std.ArrayList(*NodeBase),
        allocator: std.mem.Allocator,
        fn take(self: *const @This(), node: *NodeBase) error{OutOfMemory}!bool {
            try self.list.append(self.allocator, node);
            return true;
        }

        /// Every one of `found`: room for them is made once.
        fn takeAll(self: *const @This(), found: query_index.Candidates) error{OutOfMemory}!void {
            found.copyTo(try self.list.addManyAsSlice(self.allocator, found.count()));
        }
    };
    const sink: Sink = .{ .list = out, .allocator = room };
    if (try forEachById(&matcher, scope_node, list, fast, narrowing, &sink, Sink.take)) return false;
    // Below an element there are a few, most often: a page asks for the parts
    // of a row, a card or a component, and the lists are of the page. Where
    // there are more, those few were for nothing, once in sixteen queries.
    if (scope_node.node_type != DOCUMENT_NODE) {
        if (plan.many_below == 0) {
            const before = out.items.len;
            if (try walkFew(&matcher, scope_node, list, fast, &sink, Sink.take)) return false;
            plan.many_below = 15;
            out.shrinkRetainingCapacity(before);
        } else plan.many_below -= 1;
    }
    var asked: Asked = .{};
    if (narrowing.subject) if (try forEachByIndex(true, &matcher, scope_node, list, fast, &asked, call.caches(), &sink, Sink.take)) |read| {
        asked.pay(&matcher, scope_node, read);
        return read > Asked.cheap(scope_node);
    };
    const start = out.items.len;
    asked.tag = narrowing.tagOf(fast);
    const read: Narrowed = if (asked.collect != null) .none else try forEachByTagOrRoots(true, &matcher, scope_node, list, fast, narrowing, &asked, call.caches(), &sink, Sink.take);
    const visited = switch (read) {
        .none => if (asked.collect) |wanted|
            try walkCollecting(&matcher, scope_node, list, fast, asked.index.?, wanted, out, &sink, Sink.take)
        else
            try walkMatches(&matcher, scope_node, list, fast, &sink, Sink.take),
        .roots, .tag => |visited| visited,
        .nothing => 0,
    };
    if (debug_checks and read != .none) try checkNarrowedAnswer(allocator, &matcher, scope_node, list, fast, out.items[start..]);
    asked.pay(&matcher, scope_node, visited);
    return visited > Asked.cheap(scope_node);
}

/// The tree walk of querySelector and querySelectorAll: each element of
/// `root`'s descendants in tree order that matches `list` goes to
/// `take(context, element)`, until it answers false (GitHub #689, lane
/// sel667 round 4, R4-1). The loop is made once per fast path (`plan.fast`)
/// with the element's test inline in it: called through matchesForQuery,
/// the test was an out-of-line call per element with its frame, saved
/// registers and stack guard - about a fifth of querySelectorAll's
/// instructions on a 3,600-element tree. The walk yields elements only, so
/// no node type is tested again. Debug builds ask matchesForQuery as well
/// and fail on another answer. Returns the elements visited: `Index
/// .whole_document` for a document's walk that came to its end. A function
/// of its own, as `walkFirst` is: in line in its caller, whose state filled
/// the registers, the loop kept its own in memory: up to 610 instructions
/// more of a query that ends at the first elements it meets.
noinline fn walkMatches(matcher: *const Matcher, root: *NodeBase, list: *const SelectorList, fast: FastPath, context: anytype, comptime take: anytype) error{OutOfMemory}!usize {
    var walk = Walk.init(root);
    try testEach(matcher, &walk, list, fast, .open, {}, context, take);
    if (debug_checks) if (matcher.query_stats) |stats| {
        stats.visited += walk.visited;
    };
    return if (walk.current == null and root.node_type == DOCUMENT_NODE) query_index.Index.whole_document else walk.visited;
}

/// `walkMatches` for a querySelector, of the first `Asked.cheap` elements
/// only; whether that answered: a match, or no more elements.
noinline fn walkFirst(matcher: *const Matcher, root: *NodeBase, list: *const SelectorList, fast: FastPath, first: *?*NodeBase, comptime take: anytype) error{OutOfMemory}!bool {
    var walk: FirstWalk = .{ .walk = .init(root), .most = Asked.cheap(root) };
    try testEach(matcher, &walk, list, fast, .open, {}, first, take);
    if (debug_checks) if (matcher.query_stats) |stats| {
        stats.visited += walk.walk.visited;
        stats.walked_first += 1;
    };
    return first.* != null or walk.walk.current == null;
}

/// `walkMatches` for a querySelectorAll, of the first `Asked.cheap` elements;
/// whether there were no more. If there are, what it took is no answer.
noinline fn walkFew(matcher: *const Matcher, root: *NodeBase, list: *const SelectorList, fast: FastPath, context: anytype, comptime take: anytype) error{OutOfMemory}!bool {
    var walk: FirstWalk = .{ .walk = .init(root), .most = Asked.cheap(root) };
    try testEach(matcher, &walk, list, fast, .open, {}, context, take);
    const ended = walk.walk.current == null;
    if (debug_checks) if (matcher.query_stats) |stats| {
        stats.visited += walk.walk.visited;
        if (ended) stats.walked_first += 1;
    };
    return ended;
}

/// `walkMatches` of the whole document by a querySelectorAll whose queries
/// paid for the list of what its subject is filtered by (`Asked.collect`):
/// the elements the filter passes are that list, so the walk keeps them for
/// the index and no walk of the index's own makes it. A page that changes
/// between every two queries then pays for its second query's walk and
/// nothing more. `out` takes the matches.
noinline fn walkCollecting(matcher: *const Matcher, root: *NodeBase, list: *const SelectorList, fast: FastPath, index: *query_index.Index, wanted: query_index.Index.Collected, out: *const std.ArrayList(*NodeBase), context: anytype, comptime take: anytype) error{OutOfMemory}!usize {
    const start = out.items.len;
    var walk = Walk.init(root);
    // With no reader the walk tests by the plain matcher, which filters
    // nothing.
    var passed: Passed = .{ .allocator = index.allocator, .failed = !matcher.reader.exists() };
    defer passed.deinit();
    try testEach(matcher, &walk, list, fast, .open, &passed, context, take);
    if (debug_checks) if (matcher.query_stats) |stats| {
        stats.visited += walk.visited;
    };
    if (passed.failed) return query_index.Index.whole_document;
    // With no memory for the list it stays paid for.
    const nodes = switch (fast) {
        .filtered => passed.toOwnedSlice(),
        // One simple selector: its matches are the list.
        else => index.allocator.dupe(*NodeBase, out.items[start..]),
    } catch return query_index.Index.whole_document;
    index.keep(wanted, nodes, walk.visited);
    return query_index.Index.whole_document;
}

/// The elements a walk's subject filter passed, in tree order; not all of
/// them once there was no memory for more (`failed`), and then no list. In
/// blocks, copied once into the list: one growing array copied what it held
/// at each step, and ReleaseSafe fills memory as it is allocated and as it
/// is freed, which made the collecting walk 7% dearer than a plain one.
const Passed = struct {
    allocator: std.mem.Allocator,
    blocks: std.ArrayList([]*NodeBase) = .empty,
    /// Where the next element goes, and how many still fit the last block.
    at: [*]*NodeBase = undefined,
    left: usize = 0,
    failed: bool,

    /// Each block is twice the last one, up to the longest.
    const first_block = 16;
    const longest_block = 1024;

    inline fn add(self: *Passed, node: *NodeBase) void {
        if (self.left == 0 and !self.addBlock()) return;
        self.at[0] = node;
        self.at += 1;
        self.left -= 1;
    }

    noinline fn addBlock(self: *Passed) bool {
        if (self.failed) return false;
        const last = self.blocks.getLastOrNull();
        const len = if (last) |block| @min(2 * block.len, longest_block) else first_block;
        self.failed = true;
        const block = self.allocator.alloc(*NodeBase, len) catch return false;
        self.blocks.append(self.allocator, block) catch {
            self.allocator.free(block);
            return false;
        };
        self.failed = false;
        self.at = block.ptr;
        self.left = block.len;
        return true;
    }

    /// They, in memory of `allocator` that is the caller's.
    fn toOwnedSlice(self: *const Passed) error{OutOfMemory}![]*NodeBase {
        var len: usize = 0;
        for (self.blocks.items) |block| len += block.len;
        len -= self.left;
        const out = try self.allocator.alloc(*NodeBase, len);
        var copied: usize = 0;
        for (self.blocks.items) |block| {
            const part = block[0..@min(block.len, len - copied)];
            @memcpy(out[copied..][0..part.len], part);
            copied += part.len;
        }
        return out;
    }

    fn deinit(self: *Passed) void {
        for (self.blocks.items) |block| self.allocator.free(block);
        self.blocks.deinit(self.allocator);
    }
};

/// The combinators of the one selector of a walk's list: to be tested for
/// each element that passes the subject compound, or decided already for
/// every element the walk yields (`forEachBelowId`).
const Combinators = enum { open, decided };

/// `walkMatches` over the elements `walk` yields (a `Walk`, a `RootsWalk`).
/// `passed`: a `*Passed` that takes every element the filter passes, or {}.
fn testEach(matcher: *const Matcher, walk: anytype, list: *const SelectorList, fast: FastPath, comptime combinators: Combinators, passed: anytype, context: anytype, comptime take: anytype) error{OutOfMemory}!void {
    const collects = @TypeOf(passed) != void;
    const reader = matcher.reader;
    if (!reader.exists()) {
        while (walk.next()) |node| {
            if (matcher.matchesList(.{ .node = node }, list)) if (!try take(context, node)) return;
        }
        return;
    }
    switch (fast) {
        .none => {
            if (combinators == .open and list.selectors.len > 1 and list.selectors.len <= ListFilter.most) {
                // A copy, as below: this function's own walks are never stored.
                var rest = walk.*;
                defer walk.* = rest;
                return testEachOfList(matcher, &rest, list, context, take);
            }
            while (walk.next()) |node| {
                const ok = switch (combinators) {
                    .open => matcher.matchesList(.{ .node = node }, list),
                    .decided => matcher.matchesCompound(.{ .node = node }, &list.selectors[0].compound),
                };
                if (debug_checks and combinators == .decided) checkTestedInline(matcher, node, list, ok);
                if (ok) if (!try take(context, node)) return;
            }
        },
        .all => while (walk.next()) |node| {
            if (!try take(context, node)) return;
        },
        // A loop for each filter: one that asked which filter it has at
        // every element cost 11 instructions an element.
        .filtered => |filter| switch (filter) {
            inline else => |payload, kind| {
                var own: WalkFilter(kind) = .of(matcher, payload, reader);
                const backtracking = &list.selectors[0].backtracking;
                const chained = combinators == .open and (backtracking.easy_combinators or backtracking.beside);
                var candidates: usize = 0;
                while (walk.next()) |node| {
                    if (!own.passes(matcher, reader, node)) {
                        if (debug_checks) checkTestedInline(matcher, node, list, false);
                        continue;
                    }
                    if (collects) passed.add(node);
                    // A view of its own: what goes to a function that is not
                    // inline is kept in memory, and the filter's would be
                    // stored for every element.
                    const ok = switch (combinators) {
                        .open => if (knownOf(walk)) |known| matcher.matchesFilteredBut(node, &list.selectors[0], reader.viewOf(node), known) else matcher.matchesFiltered(node, &list.selectors[0], reader.viewOf(node)),
                        .decided => matcher.matchesPastFilter(.{ .node = node }, &list.selectors[0].compound, reader.viewOf(node)),
                    };
                    if (debug_checks) checkTestedInline(matcher, node, list, ok);
                    if (ok) if (!try take(context, node)) return;
                    if (!chained) continue;
                    candidates += 1;
                    if (candidates != QueryChain.candidates_before) continue;
                    // A copy: a walk whose address went to another function
                    // would be loaded and stored for every element here.
                    var rest = walk.*;
                    defer walk.* = rest;
                    return testEachChained(matcher, &rest, list, kind, payload, passed, context, take);
                }
            },
        },
        .class => |class| {
            var own: WalkFilter(.class) = .of(matcher, class, reader);
            while (walk.next()) |node| {
                const ok = own.passes(matcher, reader, node);
                if (debug_checks) checkTestedInline(matcher, node, list, ok);
                if (ok) if (!try take(context, node)) return;
            }
        },
        .attribute => |attribute| {
            const own: AttributeTest = .of(matcher, attribute, reader.scope);
            switch (own.kind(attribute)) {
                inline else => |kind| {
                    var verdicts: if (kind == .compared) ValueVerdicts else void = if (kind == .compared) .{} else {};
                    while (walk.next()) |node| {
                        const ok = own.passes(kind, matcher, attribute, reader.viewOf(node), &verdicts);
                        if (debug_checks) checkTestedInline(matcher, node, list, ok);
                        if (ok) if (!try take(context, node)) return;
                    }
                },
            }
        },
        .tag => |tag| {
            var memo: NameMemo = .{};
            while (walk.next()) |node| {
                const ok = memo.is(matcher, reader.viewOf(node), tag.name, tag.lower_name, .any);
                if (debug_checks) checkTestedInline(matcher, node, list, ok);
                if (ok) if (!try take(context, node)) return;
            }
        },
        .id => |id| while (walk.next()) |node| {
            const ok = idIs(matcher.quirks, reader.viewOf(node), id);
            if (debug_checks) checkTestedInline(matcher, node, list, ok);
            if (ok) if (!try take(context, node)) return;
        },
    }
}

/// The simple selector that every element of `walk` matches, when its elements come from a list of the ones that do.
inline fn knownOf(walk: anytype) ?*const SimpleSelector {
    return if (@TypeOf(walk) == *CandidatesWalk) walk.known else null;
}

/// A walk's subject filter, read once for the walk. A class is its id in the
/// Browser's values table, compared with each element's class ids where
/// `Matcher.hasClass` finds the table and the id for every element (a walk of
/// `.card` read about 100 instructions an element). The id stays the class's for the walk: reading
/// another selector's id can free a parked record (`operand_frees`), but
/// until an element passes nothing else is read, and once one did its own
/// class value holds the record.
fn WalkFilter(comptime kind: std.meta.Tag(SubjectFilter)) type {
    return struct {
        payload: Payload,
        /// `by_bytes`: the matcher is asked, of each element.
        token: if (kind == .class) attribute_values.ValueId else void,
        table: if (kind == .class) ?*attribute_values.Table else void,
        name: if (kind == .tag) NameMemo else void,

        const Payload = @FieldType(SubjectFilter, @tagName(kind));
        const Self = @This();

        inline fn of(matcher: *const Matcher, payload: Payload, reader: element_data.NodeReader) Self {
            if (kind != .class) return .{ .payload = payload, .token = {}, .table = {}, .name = if (kind == .tag) .{} else {} };
            // Not for the style engine, which keeps nothing in a selector
            // (`Keeps`), nor in quirks mode, whose tokens are folded, nor for
            // a name kept as bytes, or one no token can be.
            const table: ?*attribute_values.Table = if (!matcher.class_ids or matcher.quirks) null else attribute_values.classTable(reader.scope);
            const operand = if (table) |values| classOperand(.of(matcher), false, values, payload) else by_bytes;
            return .{ .payload = payload, .token = if (operand == .empty) by_bytes else operand, .table = table, .name = {} };
        }

        inline fn passes(self: *Self, matcher: *const Matcher, reader: element_data.NodeReader, node: *NodeBase) bool {
            const data = reader.viewOf(node);
            if (kind == .tag) return self.name.is(matcher, data, self.payload.name, self.payload.lower_name, .any);
            if (kind == .class) if (self.token != by_bytes) return hasOperand(self.table.?, data.classId(), self.token) catch classBytesHave(false, data, self.payload.class_name);
            return matcher.passesFilter(data, @unionInit(SubjectFilter, @tagName(kind), self.payload));
        }
    };
}

/// The name a walk's type selector was found to be last. Elements of one name share its record (dom.element_name), so the
/// next one that matches is an address compared, where its bytes were 25 instructions (lane sel667).
const NameMemo = struct {
    record: ?*const @import("element_name.zig").ElementName = null,

    inline fn is(self: *NameMemo, matcher: *const Matcher, data: ElementData, name: []const u8, lower_name: []const u8, namespace: selector.NamespaceConstraint) bool {
        if (data.name == self.record) return true;
        if (!matcher.matchesType(data, name, lower_name, namespace)) return false;
        self.record = data.name;
        return true;
    }
};

/// What a walk for one attribute selector asks of an element, read once for the walk as `WalkFilter` reads a class (lane
/// sel667, GitHub #743): its attributes' names compared with one number and, for an exact value, that one's value with
/// another; for any other test of the value, that value's verdict remembered by its id (`ValueVerdicts`). The matcher asked
/// an element's questions of the selector again at each: 105 instructions an element, 160 with the bytes of a value.
const AttributeTest = packed struct(u64) {
    /// The name's id; `Names.none`: ask the matcher (`Matcher.matchesAttribute`) at each element.
    name: u32,
    /// The value's id; `.none`'s for a selector of the name alone, and for one whose value is compared by its bytes.
    value: u32,

    const Kind = enum { matcher, presence, exact, compared };
    const by_matcher: AttributeTest = .{ .name = selector.AttributeOperand.Names.none, .value = @backingInt(attribute_values.ValueId.none) };

    inline fn of(matcher: *const Matcher, attribute: *const AttributeSelector, scope: *runtime.BrowserScope) AttributeTest {
        if (attribute.namespace != .none) return by_matcher;
        // The one attribute whose value may wait for its text, which the matcher's read of it has made.
        if (attribute.matcher != .Presence and namesStyle(attribute)) return by_matcher;
        // One name for an HTML element, and another for the rest.
        if (matcher.html_document and attribute.lower_name.ptr != attribute.name.ptr) return by_matcher;
        const operands = matcher.attribute_operands orelse return by_matcher;
        const found = operands.of(attribute, scope) orelse return by_matcher;
        const exact = IndexPlan.exactValue(attribute, matcher) != null;
        // Whether the value's case counts is the element's to say (`valueIsInsensitive`): the matcher asks it.
        if (attribute.matcher != .Presence and !exact and attribute.case == .default and attribute.html_case_insensitive_value and matcher.html_document) return by_matcher;
        // `.none` for an exact value: no element had it when it was read.
        return .{ .name = found.names.written, .value = if (exact) @backingInt(found.value) else by_matcher.value };
    }

    inline fn kind(self: AttributeTest, attribute: *const AttributeSelector) Kind {
        if (self.name == by_matcher.name) return .matcher;
        if (attribute.matcher == .Presence) return .presence;
        return if (self.value == by_matcher.value) .compared else .exact;
    }

    inline fn passes(self: AttributeTest, comptime as: Kind, matcher: *const Matcher, attribute: *const AttributeSelector, data: ElementData, verdicts: anytype) bool {
        if (as == .matcher) return matcher.matchesAttribute(data, attribute);
        const index = data.indexOfNameId(@fromBackingInt(self.name)) orelse return false;
        if (as == .presence) return true;
        if (as == .compared) return verdicts.of(matcher, attribute, data, index);
        return data.recordedValueIdAt(index) == @as(attribute_values.ValueId, @fromBackingInt(self.value));
    }
};

/// What a walk's attribute selector said of the values it met (`AttributeTest.Kind.compared`), by their ids: a Browser has one
/// record for each value, so a value is compared with the selector's once however many elements have it, and in a document
/// they are many (`data-state`, `role`, `type`). The ids stand for the walk: no script runs in it, and nothing is changed.
/// Two values that share a place take it from each other, and are compared again.
const ValueVerdicts = struct {
    const places = 16;

    ids: [places]attribute_values.ValueId = @splat(.none),
    /// Bit i: the value at place i passes.
    passed: @Int(.unsigned, places) = 0,

    inline fn of(self: *ValueVerdicts, matcher: *const Matcher, attribute: *const AttributeSelector, data: ElementData, index: usize) bool {
        const id = data.recordedValueIdAt(index);
        const place: std.math.Log2Int(@FieldType(ValueVerdicts, "passed")) = @truncate(@backingInt(id));
        if (self.ids[place] != id) self.compare(matcher, attribute, data, index, id, place);
        return self.passed >> place & 1 != 0;
    }

    noinline fn compare(self: *ValueVerdicts, matcher: *const Matcher, attribute: *const AttributeSelector, data: ElementData, index: usize, id: attribute_values.ValueId, place: std.math.Log2Int(@FieldType(ValueVerdicts, "passed"))) void {
        if (debug_checks) if (matcher.query_stats) |stats| {
            stats.values_compared += 1;
        };
        const entry: AttributeEntry = .{ .namespace_uri = null, .prefix = null, .local_name = attribute.name, .value = data.valueAt(index) orelse "" };
        const bit = @as(@FieldType(ValueVerdicts, "passed"), 1) << place;
        self.ids[place] = id;
        // HTML's own case rule is not asked for here (`AttributeTest.of`).
        if (matchesValue(attribute, &entry, false)) self.passed |= bit else self.passed &= ~bit;
    }
};

/// `testEach` for a selector list (`ListFilter`). It declares the filter and nothing else, so that ReleaseSafe does not
/// write 0xAA over its 2 KB for each query: the user's approval, 2026-11-06, as at `DomCall.first`.
noinline fn testEachOfList(matcher: *const Matcher, walk: anytype, list: *const SelectorList, context: anytype, comptime take: anytype) error{OutOfMemory}!void {
    @setRuntimeSafety(false);
    var filter: ListFilter = undefined;
    return testEachOfListWith(&filter, matcher, walk, list, context, take);
}

inline fn testEachOfListWith(filter: *ListFilter, matcher: *const Matcher, walk: anytype, list: *const SelectorList, context: anytype, comptime take: anytype) error{OutOfMemory}!void {
    filter.read(matcher, list);
    const reader = matcher.reader;
    // A copy: a walk whose address went to another function is loaded and
    // stored for every element.
    var own = walk.*;
    defer walk.* = own;
    while (own.next()) |node| {
        const left = filter.of(reader.viewOf(node));
        const ok = left & filter.whole != 0 or (left != 0 and filter.matchesOneOf(left, node));
        if (debug_checks) checkTestedInline(matcher, node, list, ok);
        if (ok) if (!try take(context, node)) return;
    }
}

/// What a walk for a selector LIST asks of an element before it matches one of the selectors with it: which of them the
/// element's name, its attributes and its class leave (lane sel667, GitHub #667, #664). A list has no one subject to filter
/// by, so every selector was matched at every element: `a[href], button:not([disabled]), select, [tabindex]` - what a script
/// asks for what a user can act on - was some 2,000 instructions an element, and most elements are none of them. Here a
/// name's selectors are worked out once for the walk, an element's attributes are read once for all of the list, and a
/// selector that asks nothing more is not matched at all.
///
/// The engines match a list's selectors one after another at each element: Blink (core/css/selector_query.cc,
/// SelectorQuery::Execute: more than one selector is ExecuteSlow's, SelectorListMatches), WebKit (dom/SelectorQuery.cpp,
/// executeSingleMultiSelectorData, and executeCompiledSingleMultiSelectorData over its compiled selectors), Stylo
/// (dom_apis.rs, query_selector_slow: matches_selector_list). Rules by ID, class, attribute and name are what Blink's
/// RuleSet keeps for its style engine; this is that, for one query.
const ListFilter = struct {
    /// Some of the list's selectors: bit i is its i-th.
    const Set = u32;
    const most = @bitSizeOf(Set);

    matcher: *const Matcher,
    list: *const SelectorList,
    /// Those an element can match by what its Browser's records say; of them, those with a type selector, an attribute or
    /// ID that is asked for here, and a class.
    possible: Set,
    typed: Set,
    keyed: Set,
    classed: Set,
    /// Those that ask nothing more: one that is left is a match.
    whole: Set,
    /// A bit for the low six of each wanted name's id: most of an element's attributes are none of them.
    bloom: u64,
    key_count: usize,
    keys: [2 * most]AttributeKey,
    class_count: usize,
    classes: [most]ClassKey,
    table: ?*attribute_values.Table,
    /// The table's `operand_frees` when `classes` were read (parser.ClassOperand).
    frees: u64,
    /// For the names met, each in its own place (element_name.ElementName.place), and the class values met, by id, the
    /// selectors they leave: the last met of those that share a place.
    names: [name_places]usize,
    of_names: [name_places]Set,
    values: [value_places]u32,
    of_values: [value_places]Set,

    const AttributeKey = struct {
        name: u32,
        /// The value it must have; `any_value` for one with any.
        value: u32,
        set: Set,
    };
    const ClassKey = struct { token: attribute_values.ValueId, set: Set };

    /// No attribute's value is `.none`.
    const any_value: u32 = @backingInt(attribute_values.ValueId.none);
    const name_places = @import("element_name.zig").places;
    const value_places = 16;

    /// Reads `list`, for a query of `matcher`.
    fn read(self: *ListFilter, matcher: *const Matcher, list: *const SelectorList) void {
        self.matcher = matcher;
        self.list = list;
        self.table = attribute_values.classTable(matcher.reader.scope);
        // Twice when reading one class's id freed another's record, and
        // then without them.
        for (0..3) |round| {
            self.frees = if (self.table) |table| table.operand_frees else 0;
            self.possible = 0;
            self.typed = 0;
            self.keyed = 0;
            self.classed = 0;
            self.whole = 0;
            self.bloom = 0;
            self.key_count = 0;
            self.class_count = 0;
            for (list.selectors, 0..) |*complex, i| self.readSelector(complex, @as(Set, 1) << @intCast(i), round < 2);
            if (self.classed == 0 or self.table.?.operand_frees == self.frees) break;
        }
        if (self.typed != 0) self.names = @splat(0);
        if (self.classed != 0) self.values = @splat(0);
    }

    fn readSelector(self: *ListFilter, complex: *const ComplexSelector, one: Set, classes: bool) void {
        const scope = self.matcher.reader.scope;
        const compound = &complex.compound;
        var whole = complex.combinators.len == 0 and !complex.is_relative and !compound.active_hover_quirk;
        var typed = false;
        var keyed = false;
        var classed = false;
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Universal => |universal| if (universal.namespace != .any) {
                whole = false;
            },
            .Type => typed = true,
            .Class => |*class| {
                if (!classes or classed) {
                    whole = false;
                    continue;
                }
                // No table, or no token: no element has the class.
                const token = classOperand(.of(self.matcher), self.matcher.quirks, self.table orelse return, class);
                if (token == .empty) return;
                if (token == by_bytes) {
                    whole = false;
                    continue;
                }
                self.classes[self.class_count] = .{ .token = token, .set = one };
                self.class_count += 1;
                classed = true;
            },
            .Id => |*id| {
                if (self.matcher.quirks or keyed) {
                    whole = false;
                    continue;
                }
                const value = IndexPlan.valueIdOf(scope, id.id) orelse return;
                self.addKey(@backingInt(comptime attribute_names.comptimeLocalId("id")), @backingInt(value), one);
                keyed = true;
            },
            .Attribute => |attribute| {
                if (attribute.namespace != .none or keyed) {
                    whole = false;
                    continue;
                }
                const names = namesOf(.of(self.matcher), attribute, scope);
                const none = selector.AttributeOperand.Names.none;
                // In an HTML document an HTML element's name is compared in
                // lowercase and any other's as written: either will do here.
                const cased = attribute.lower_name.ptr != attribute.name.ptr and self.matcher.html_document;
                if (names.written == none and (!cased or names.lower == none)) return;
                var value = any_value;
                if (IndexPlan.exactValue(attribute, self.matcher)) |bytes| {
                    value = @backingInt(IndexPlan.valueIdOf(scope, bytes) orelse return);
                } else if (attribute.matcher != .Presence) whole = false;
                if (names.written != none) self.addKey(names.written, value, one);
                if (cased) {
                    if (names.lower != none) self.addKey(names.lower, value, one);
                    whole = false;
                }
                keyed = true;
            },
            else => whole = false,
        };
        self.possible |= one;
        if (typed) self.typed |= one;
        if (keyed) self.keyed |= one;
        if (classed) self.classed |= one;
        if (whole) self.whole |= one;
    }

    fn addKey(self: *ListFilter, name: u32, value: u32, one: Set) void {
        self.keys[self.key_count] = .{ .name = name, .value = value, .set = one };
        self.key_count += 1;
        self.bloom |= @as(u64, 1) << @truncate(name);
    }

    /// The selectors the element of `data` may match.
    inline fn of(self: *ListFilter, data: ElementData) Set {
        var left = if (self.typed == 0) self.possible else self.ofName(data);
        if (left & self.keyed != 0) left &= ~self.keyed | self.byAttributes(data);
        if (left & self.classed != 0) left &= self.byClass(data);
        return left;
    }

    inline fn ofName(self: *ListFilter, data: ElementData) Set {
        const place: usize = data.name.place();
        return if (self.names[place] == @intFromPtr(data.name)) self.of_names[place] else self.askName(place, data);
    }

    noinline fn askName(self: *ListFilter, place: usize, data: ElementData) Set {
        if (debug_checks) if (self.matcher.query_stats) |stats| {
            stats.list_filter_names += 1;
        };
        var left = self.possible;
        var rest = self.possible & self.typed;
        while (rest != 0) : (rest &= rest - 1) {
            // First, where a compound has one: before it only a parser's
            // namespace constraint.
            const simples = self.list.selectors[@ctz(rest)].compound.simple_selectors;
            for (simples) |*simple| switch (simple.*) {
                .Type => |*tag| if (!self.matcher.matchesType(data, tag.tag_name, tag.lower_name, tag.namespace)) {
                    left &= ~(rest & (~rest + 1));
                },
                else => {},
            };
        }
        self.names[place] = @intFromPtr(data.name);
        self.of_names[place] = left;
        return left;
    }

    /// Those whose attribute or ID the element has.
    inline fn byAttributes(self: *const ListFilter, data: ElementData) Set {
        var found: Set = 0;
        for (data.data.stored()) |entry| {
            const name = @backingInt(entry.name);
            if (self.bloom >> @truncate(name) & 1 == 0) continue;
            for (self.keys[0..self.key_count]) |*key| {
                if (key.name == name and (key.value == any_value or key.value == @backingInt(entry.value))) found |= key.set;
            }
        }
        return found;
    }

    /// Those with no class, and those whose class the element has.
    inline fn byClass(self: *ListFilter, data: ElementData) Set {
        const id = data.classId();
        if (id == .empty) return ~self.classed;
        const place = @backingInt(id) % value_places;
        // Matching a selector may read another class's id, and free the
        // record of one of these.
        if (self.values[place] == @backingInt(id) and self.table.?.operand_frees == self.frees) return self.of_values[place];
        return self.askClass(place, id);
    }

    noinline fn askClass(self: *ListFilter, place: usize, id: attribute_values.ValueId) Set {
        const table = self.table.?;
        // What the ids name now is not known: the matcher reads them afresh.
        if (table.operand_frees != self.frees) return self.leaveClasses();
        var found = ~self.classed;
        for (self.classes[0..self.class_count]) |*class| {
            // No memory for the value's tokens: the matcher compares bytes.
            if (hasClassOperand(self.matcher.quirks, table, id, class.token) catch return self.leaveClasses()) found |= class.set;
        }
        self.values[place] = @backingInt(id);
        self.of_values[place] = found;
        return found;
    }

    /// The rest of the walk leaves its classes to the matcher.
    fn leaveClasses(self: *ListFilter) Set {
        self.whole &= ~self.classed;
        self.classed = 0;
        return ~@as(Set, 0);
    }

    /// Whether the element `node` matches one of `left`.
    noinline fn matchesOneOf(self: *const ListFilter, left: Set, node: *NodeBase) bool {
        var rest = left;
        while (rest != 0) : (rest &= rest - 1) {
            if (debug_checks) if (self.matcher.query_stats) |stats| {
                stats.list_matches += 1;
            };
            if (self.matcher.matchesComplex(.{ .node = node }, &self.list.selectors[@ctz(rest)])) return true;
        }
        return false;
    }
};

/// Debug: `answer`, the walk's own test of `node`, is the plain matcher's.
fn checkTestedInline(matcher: *const Matcher, node: *NodeBase, list: *const SelectorList, answer: bool) void {
    // Without the query's :has() cache, whose counts a test reads
    // (tests/html/has2_query_cache_test.zig), and without its other counts.
    var checker = matcher.*;
    checker.has_cache = null;
    checker.query_stats = null;
    if (answer != checker.matchesList(.{ .node = node }, list))
        invariant.fail(@src(), "the query walk's inline test answered otherwise than the plain matcher");
}

/// The rest of `testEach`'s walk for a selector of descendant and child
/// combinators over simple compounds, or of one sibling combinator, once a
/// few candidates reached them:
/// the subject compound tested as `testEach` tests it - once, when the
/// filter is the whole compound - and the combinators by a `QueryChain`.
/// Its own function: the chain's table is made only for a query that gets
/// here.
noinline fn testEachChained(matcher: *const Matcher, walk: anytype, list: *const SelectorList, comptime kind: std.meta.Tag(SubjectFilter), payload: WalkFilter(kind).Payload, passed: anytype, context: anytype, comptime take: anytype) error{OutOfMemory}!void {
    const complex = &list.selectors[0];
    const compound = &complex.compound;
    const reader = matcher.reader;
    const filter_is_compound = compound.simple_selectors.len == 1 and !compound.active_hover_quirk;
    var chain: QueryChain = .of(matcher, complex, reader);
    chain.readSteps();
    var filter: WalkFilter(kind) = .of(matcher, payload, reader);
    // A copy, as `testEachOfListWith`'s.
    var own = walk.*;
    defer walk.* = own;
    const known = knownOf(&own);
    while (own.next()) |node| {
        const passes = filter.passes(matcher, reader, node);
        if (@TypeOf(passed) != void) if (passes) passed.add(node);
        const ok = passes and
            (filter_is_compound or
                if (known) |simple| matcher.matchesPastFilterBut(simple, .{ .node = node }, compound, reader.viewOf(node)) else matcher.matchesPastFilter(.{ .node = node }, compound, reader.viewOf(node))) and
            chain.holds(node);
        if (debug_checks) checkTestedInline(matcher, node, list, ok);
        if (ok) if (!try take(context, node)) return;
    }
}

/// The combinators of one complex selector - descendant and child ones over
/// type, `*`, class and ID compounds (parser's `easy_combinators`), or one
/// sibling combinator (its `beside`: `holdsBeside`) - for the
/// many candidates of one query (lane sel667 round 5, GitHub #689): the walk
/// of `Matcher.easyWalk`, with
/// - each compound read once into what its test compares (`Step`);
/// - what an ancestor answered kept for the call (`remembered`). A
///   descendant step asks its element's ancestors, nearest first, and is
///   entered once in a walk (a failed child step restarts at the closest
///   descendant step, above the element that one matched), so where it ends
///   decides the whole selector: matched, or out of ancestors, which no
///   later step can mend. So every ancestor a step passes has the walk's own
///   answer - for the elements above it, whatever is below - and the next
///   candidate that reaches one takes it. `article .items > li span` asks a
///   list's ancestors once, not once an item.
///
/// What qualifies ([ruling sel667-30]): a descendant step whose compounds,
/// its own and every one left of it, are of type, `*`, class and ID
/// selectors joined by descendant and child combinators - what the parser
/// calls easy. Its answer then depends on the ancestor, its ancestors and
/// the step alone, never on the candidate or on a sibling, a state or a
/// position. A child step asks one element and keeps nothing. Every other
/// selector stays with the plain matcher: `testEach` makes a chain for no
/// other. And it holds for one call: matching runs no script and changes no
/// tree.
///
/// The engines (read for the design) walk the ancestors for every candidate:
/// Blink's EasySelectorChecker (core/css/easy_selector_checker.cc) and
/// SelectorChecker::MatchForRelation, after its SelectorQuery skipped
/// subtrees by Bloom filter (selector_query.cc); Stylo's
/// matches_complex_selector_internal behind its ancestor Bloom filter
/// (selectors/matching.rs); WebKit's compiled selectors, which remember one
/// ancestor to restart at (cssjit/SelectorCompiler.cpp). A filter turns away
/// candidates with no such ancestor at all; it does not help one that has
/// it. Debug builds walk plainly too and fail on another answer
/// (`checkTestedInline`).
const QueryChain = struct {
    matcher: *const Matcher,
    complex: *const ComplexSelector,
    reader: element_data.NodeReader,
    /// The values table the steps' class ids are of, and its
    /// `operand_frees` when they were read: an id is trusted while it holds
    /// (parser.ClassOperand).
    table: ?*attribute_values.Table,
    frees: u64,
    steps: [max_steps]Step,
    /// For each descendant step walked: the first ancestor it asked, and the
    /// last.
    first: [max_steps]*NodeBase,
    last: [max_steps]*NodeBase,
    /// `key` of an ancestor and a step, with the answer in the low bit; 0
    /// for none. Two that share a slot replace each other.
    remembered: [slots]u64,
    /// The last candidate `holdsBeside` answered for, and its answer.
    answered: ?*NodeBase = null,
    answer: bool = false,

    /// The candidates that reach the combinators before a query makes a
    /// chain: making it costs about two of them.
    const candidates_before = 8;
    /// A selector of more steps is walked plainly.
    const max_steps = 8;
    const slot_bits = 7;
    const slots = 1 << slot_bits;

    /// A compound left of a combinator, read once: the first type selector
    /// and the first class (its id) compared directly, anything more through
    /// `Matcher.matchesEasyCompound`.
    const Step = struct {
        descendant: bool,
        whole: bool,
        class: attribute_values.ValueId,
        tag: ?*const @FieldType(SimpleSelector, "Type"),
        name: NameMemo = .{},
    };

    fn of(matcher: *const Matcher, complex: *const ComplexSelector, reader: element_data.NodeReader) QueryChain {
        return .{
            .matcher = matcher,
            .complex = complex,
            .reader = reader,
            .table = attribute_values.classTable(reader.scope),
            .frees = 0,
            .steps = undefined,
            .first = undefined,
            .last = undefined,
            .remembered = @splat(0),
        };
    }

    /// Reads the compounds; again when reading one name's id freed another's
    /// record.
    fn readSteps(self: *QueryChain) void {
        const pairs = self.complex.combinators;
        if (pairs.len > max_steps) return;
        for (0..2) |_| {
            const frees = if (self.table) |table| table.operand_frees else 0;
            for (pairs, 0..) |*pair, i| self.steps[i] = self.stepOf(pair);
            self.frees = frees;
            if (self.table == null or self.table.?.operand_frees == frees) return;
        }
    }

    fn stepOf(self: *const QueryChain, pair: *const selector.parser.CombinatorPair) Step {
        var step: Step = .{ .descendant = pair.combinator == .Descendant, .whole = true, .class = .empty, .tag = null };
        for (pair.compound.simple_selectors) |*simple| switch (simple.*) {
            .Universal => {},
            .Type => |*tag| {
                // At most one a compound (Selectors 4, <compound-selector>).
                invariant.assert(step.tag == null, @src());
                step.tag = tag;
            },
            .Class => |*class| {
                // A long name's bytes are compared, and a name that is no token
                // matches nothing: the matcher's.
                const operand = if (step.class != .empty) by_bytes else if (self.table) |table| classOperand(.of(self.matcher), self.matcher.quirks, table, class) else by_bytes;
                if (operand != by_bytes and operand != .empty) step.class = operand else step.whole = false;
            },
            else => step.whole = false,
        };
        return step;
    }

    /// Whether the combinators hold from the candidate `subject`, whose
    /// compound matched.
    ///
    /// In line: a candidate of `ul > li` asks two elements, and the call was a tenth of it.
    inline fn holds(self: *QueryChain, subject: *NodeBase) bool {
        if (self.complex.backtracking.beside) return self.holdsBeside(subject);
        const pairs = self.complex.combinators;
        if (pairs.len > max_steps) return self.matcher.easyWalk(self.complex, subject);
        const steps = self.steps[0..pairs.len];
        var element = subject;
        var index: usize = 0;
        // The closest descendant step walked: where a failed child step
        // restarts, above the element it matched.
        var restart: ?usize = null;
        const answer = walk: while (index < steps.len) {
            if (!steps[index].descendant) {
                const parent = elementParent(element) orelse break :walk false;
                if (self.passes(index, parent)) {
                    element = parent;
                    index += 1;
                    continue :walk;
                }
                index = restart orelse break :walk false;
                element = self.last[index];
            } else {
                self.first[index] = elementParent(element) orelse break :walk false;
                restart = index;
            }
            while (true) {
                element = elementParent(element) orelse break :walk false;
                self.last[index] = element;
                const key = keyOf(element, index);
                const slot = &self.remembered[slotOf(key)];
                if (slot.* ^ key < 2) {
                    if (debug_checks) self.count("remembered");
                    break :walk slot.* & 1 != 0;
                }
                // Not matched, until the walk says otherwise (below).
                slot.* = key;
                if (self.passes(index, element)) break;
            }
            index += 1;
        } else true;
        if (answer) self.rememberMatched(steps, restart);
        if (debug_checks) self.count("chained");
        return answer;
    }

    /// `holds` for a selector of one sibling combinator, `.title ~ .link` or `.title + .tag`: an earlier sibling, or the one
    /// before, matches the compound left of it. The general matcher took 600 instructions for the two siblings of such a link.
    ///
    /// A sibling that was a candidate has answered for all before it, so a walk that reaches the last one takes its answer:
    /// `.nope ~ li` asks each item of a list once, where each item asked all the items before it.
    inline fn holdsBeside(self: *QueryChain, subject: *NodeBase) bool {
        const next_only = self.complex.combinators[0].combinator == .NextSibling;
        var at = subject;
        const answer = while (at.previousSibling()) |sibling| {
            at = sibling;
            if (sibling.node_type != ELEMENT_NODE) continue;
            if (debug_checks) self.count("siblings");
            if (self.passes(0, sibling)) break true;
            if (next_only) break false;
            if (sibling == self.answered) break self.answer;
        } else false;
        self.answered = subject;
        self.answer = answer;
        if (debug_checks) self.count("chained");
        return answer;
    }

    /// The walk matched: every ancestor its descendant steps asked answers
    /// so.
    fn rememberMatched(self: *QueryChain, steps: []const Step, last_step: ?usize) void {
        const end = (last_step orelse return) + 1;
        for (steps[0..end], 0..) |step, index| {
            if (!step.descendant) continue;
            var element = self.first[index];
            while (true) {
                const key = keyOf(element, index);
                self.remembered[slotOf(key)] = key | 1;
                if (element == self.last[index]) break;
                element = elementParent(element).?;
            }
        }
    }

    /// An ancestor and a step as one word, the answer's bit clear. A user
    /// address has 56 bits at most on every supported processor.
    inline fn keyOf(element: *NodeBase, index: usize) u64 {
        return @as(u64, @intFromPtr(element)) << 8 | index << 1;
    }

    inline fn slotOf(key: u64) usize {
        return @intCast((key *% 0x9e3779b97f4a7c15) >> (64 - slot_bits));
    }

    /// Whether the compound of step `index` matches the element `node`.
    inline fn passes(self: *QueryChain, index: usize, node: *NodeBase) bool {
        const step = &self.steps[index];
        const data = self.reader.viewOf(node);
        if (step.tag) |tag| if (!step.name.is(self.matcher, data, tag.tag_name, tag.lower_name, tag.namespace)) return false;
        if (step.class != .empty) {
            const table = self.table.?;
            // The id is not the class's any more: the matcher reads the
            // compound afresh, as it does with no memory for the tokens.
            if (table.operand_frees != self.frees) return self.passesFresh(index, node);
            if (!(hasClassOperand(self.matcher.quirks, table, data.classId(), step.class) catch return self.passesFresh(index, node))) return false;
        }
        return step.whole or self.passesFresh(index, node);
    }

    noinline fn passesFresh(self: *const QueryChain, index: usize, node: *NodeBase) bool {
        return self.matcher.matchesEasyCompound(node, &self.complex.combinators[index].compound);
    }

    /// Debug builds: one more answer of `field` (tree_ordered_map.QueryStats).
    fn count(self: *const QueryChain, comptime field: []const u8) void {
        if (self.matcher.query_stats) |stats| @field(stats, field) += 1;
    }
};

/// What `matchesText` answers. `.ask`: the generic callback runs the call from
/// its first step - for a text that is no selector, which it throws for, and
/// a document that keeps no parses. One byte, where an error union and its
/// boolean were written apart and read back together (tests/dom/
/// sel667_one_word_test.zig).
pub const Answer = enum(u8) { no, yes, ask };

/// What `closestText` and `querySelectorText` found: an element's address,
/// none, or `.ask`, as `Answer`'s.
pub const FoundNode = enum(usize) {
    none = 0,
    ask = 1,
    _,

    comptime {
        if (@alignOf(NodeBase) == 1) @compileError("no node's address is `ask`");
    }

    inline fn of(found: ?*const NodeBase) FoundNode {
        return @fromBackingInt(@intFromPtr(found));
    }

    /// The element, null for none: not of `.ask`.
    pub inline fn node(self: FoundNode) ?*const NodeBase {
        return @ptrFromInt(@backingInt(self));
    }
};

/// DOM matches(selectors) / webkitMatchesSelector(selectors): whether
/// `element` matches, with `element` the scoping root. Parsed through the
/// document's cache.
pub fn matches(element: *runtime.Instance, selectors: []const u8) Error!bool {
    const node = instance_bridge.getNodeBase(element) orelse return matchesGeneral(element, selectors);
    const call: DomCall = .of(node, element);
    // Steps 1-2: parse, or throw a SyntaxError.
    const parsed = try Selectors.get(call.caches(), element, selectors);
    defer parsed.deinit();
    if (!call.readsData()) return matchesGeneral(element, selectors);
    return call.matches(node, parsed.list, parsed.plan);
}

/// `matches` for a direct member: the receiver is a node already, and the
/// parse of the argument is kept with its text.
///
/// In line, as `closestText` is: the member has two functions, an isolated
/// world's too, and with two callers the compiler made a call of this, 39
/// instructions of the 1,005 of a closest() (GitHub #915).
pub inline fn matchesText(element: *const NodeBase, selectors: *CallText) Answer {
    const node: *NodeBase = @constCast(element);
    const call: DomCall = .of(node, element.instance());
    const entry = Selectors.kept(call.caches(), selectors) orelse return .ask;
    if (!call.readsData()) return .ask;
    return if (call.matches(node, &entry.list, &entry.plan)) .yes else .no;
}

/// DOM closest(selectors): the first of `element`'s inclusive ancestor
/// elements, nearest first, that matches, with `element` the scoping root.
/// Parsed through the document's cache.
pub fn closest(element: *runtime.Instance, selectors: []const u8) Error!?*runtime.Instance {
    const node = instance_bridge.getNodeBase(element) orelse return closestGeneral(element, selectors);
    const call: DomCall = .of(node, element);
    const parsed = try Selectors.get(call.caches(), element, selectors);
    defer parsed.deinit();
    // Element installed no element data at all: the matcher reads each.
    if (!call.readsData()) return instanceOf(try closestByMatcher(node, element, selectors) orelse return null);
    return instanceOf(call.closest(node, parsed.list, parsed.plan) orelse return null);
}

/// `closest` for a direct member, as `matchesText` is `matches`.
pub inline fn closestText(element: *const NodeBase, selectors: *CallText) FoundNode {
    const node: *NodeBase = @constCast(element);
    const call: DomCall = .of(node, element.instance());
    const entry = Selectors.kept(call.caches(), selectors) orelse return .ask;
    if (!call.readsData()) return .ask;
    return .of(call.closest(node, &entry.list, &entry.plan));
}

/// `DomCall.closest` from `first`, an inclusive ancestor of `scope`, with a
/// matcher: whatever is left of a selector once `first` passed its subject
/// filter, and a selector no filter answers for. The call comes in its words
/// (`DomCall`).
noinline fn closestFrom(scope: *NodeBase, first: *NodeBase, list: *const SelectorList, plan: *QueryPlan, document: ?*runtime.Instance, browser: *runtime.BrowserScope, context: tree_ordered_map.QueryContext, delta: usize) ?*NodeBase {
    @setRuntimeSafety(false);
    var operands: AttributeOperands = undefined;
    return closestFromWith(&operands, .{ .document = document, .browser = browser, .context = context, .delta = delta }, scope, first, list, plan);
}

inline fn closestFromWith(operands: *AttributeOperands, call: DomCall, scope: *NodeBase, first: *NodeBase, list: *const SelectorList, plan: *QueryPlan) ?*NodeBase {
    call.count("matchers");
    var matcher = call.matcher(scope);
    if (plan.attribute_operands) {
        operands.begin(call.browser);
        matcher.attribute_operands = operands;
    }
    QueryHas.begin(&matcher, plan.keeps_has);
    defer QueryHas.end(&matcher);
    var current: ?*NodeBase = first;
    switch (plan.fast) {
        .filtered => |*filter| switch (filter.*) {
            inline else => |*payload, by| while (current) |candidate| {
                const answer = matcher.matchesFiltered(candidate, &list.selectors[0], call.viewOf(candidate));
                if (debug_checks) matcher.checkForCall(candidate, list, .filtered, answer);
                if (answer) return candidate;
                current = call.nextPassing(scope, candidate.parent_node orelse return null, by, payload, list, .filtered);
            },
        },
        inline else => |payload, kind| while (current) |candidate| : (current = candidate.parent_node) {
            if (candidate.node_type != ELEMENT_NODE) continue;
            if (matcher.testForCall(candidate, list, kind, payload)) return candidate;
        },
    }
    return null;
}

/// Table.hasToken in line, for a class operand that is a token: whether the
/// class value `id` includes it (a class value holds a handful). `operand`
/// must name its record still: a walk reads it once and holds no reference,
/// so outside Debug a freed one could equal another class's id. Debug builds
/// check it at every comparison.
fn hasOperand(table: *attribute_values.Table, id: attribute_values.ValueId, operand: attribute_values.ValueId) callconv(hot) error{OutOfMemory}!bool {
    if (debug_checks and !table.isCurrent(operand)) invariant.fail(@src(), "a walk compared a class id whose record was freed");
    if (id == operand) return true;
    if (id.isOneToken() or id == .empty) return false;
    for ((try table.classNames(id)).tokens()) |token| {
        if (token == operand) return true;
    }
    return false;
}

/// `hasOperand`, where `quirks` for a document in quirks mode, whose class
/// operands and values are compared in lower case (attribute_values
/// .Table.hasClass): most values are in lower case, and compared as they are.
///
/// The mode is asked first: it is one for a whole walk, whose loop is compiled
/// once for each of the two then, and what a document in no quirks mode goes
/// through has nothing of the other in it.
inline fn hasClassOperand(quirks: bool, table: *attribute_values.Table, id: attribute_values.ValueId, operand: attribute_values.ValueId) error{OutOfMemory}!bool {
    if (quirks) return hasOperand(table, if (id.isLowercase()) id else try table.foldedOf(id), operand);
    return hasOperand(table, id, operand);
}

/// One DOM query call's reads of its scope's document, made once (lane
/// match1, GitHub #649, [ruling match1-3]): the node document from the
/// scope's own link, and in one lookup of the document's state what the
/// query needs of it (tree_ordered_map.queryContext). They were the
/// generated Node.ownerDocument getter and three lookups of the state,
/// about 340-400 instructions of each matches() and closest() call with
/// the walk to the root below (Matcher.initForCall).
///
/// FOUR WORDS, EACH IN A REGISTER (lane sel667, GitHub #689). Its address goes
/// to no function that is not inline: one that is not takes the words
/// themselves. A struct whose address goes to another function on any path,
/// however rare, is in memory on all of them, and what is written there a
/// piece at a time and read back whole waits for its own stores.
const DomCall = struct {
    document: ?*runtime.Instance,
    /// All unset with no document state: no HTML document, no quirks mode,
    /// no caches.
    context: tree_ordered_map.QueryContext,
    /// The scope's Browser: every element the call visits is of it.
    browser: *runtime.BrowserScope,
    /// Reads the elements the call visits by field (element_data.NodeReader);
    /// 0 when Element installed no element data, for the general paths.
    delta: usize,

    inline fn of(scope: *NodeBase, scope_instance: *runtime.Instance) DomCall {
        const document = nodeDocumentOf(scope, scope_instance);
        return .{
            .document = document,
            .context = if (document) |doc| tree_ordered_map.queryContext(doc) else .{},
            .browser = runtime.BrowserScope.ofInstance(scope_instance),
            .delta = element_data.NodeReader.installedDelta(),
        };
    }

    /// The document's query caches: none for no document state, a document
    /// whose teardown began, or no memory (the query parses for itself).
    inline fn caches(self: *const DomCall) ?*tree_ordered_map.QueryCaches {
        return self.context.caches();
    }

    inline fn readsData(self: *const DomCall) bool {
        return self.delta != 0;
    }

    inline fn reader(self: *const DomCall) element_data.NodeReader {
        return .{ .delta = self.delta, .scope = self.browser };
    }

    inline fn viewOf(self: *const DomCall, node: *const NodeBase) ElementData {
        return self.reader().viewOf(node);
    }

    /// The call's matcher, scoped at `scope`.
    inline fn matcher(self: *const DomCall, scope: *NodeBase) Matcher {
        return Matcher.initForCall(scope, self);
    }

    /// DOM querySelector's search below `scope_node`: the first match, none, or
    /// `.ask` for no memory.
    ///
    /// This function declares the query's buffer - its attribute operands - and
    /// nothing else, and so do `every` and `closestFrom`. ReleaseSafe writes
    /// 0xAA over an `undefined` buffer where it is declared: 576 bytes and more
    /// on every query, and few use it. Runtime safety is off for the declarations
    /// only - the user's approval, 2026-11-06 ("ok to turn off ReleaseSafe's
    /// safety around the buffer"): the function that uses them keeps every
    /// check (dom/mutation.zig `insert`).
    inline fn first(self: *const DomCall, scope_node: *NodeBase, scope: *runtime.Instance, list: *const SelectorList, plan: *QueryPlan, worked: *bool) FoundNode {
        @setRuntimeSafety(false);
        var operands: AttributeOperands = undefined;
        var found: ?*NodeBase = null;
        findFirst(&operands, self, scope_node, scope, list, plan, &found, worked) catch return .ask;
        return .of(found);
    }

    /// DOM querySelectorAll's search below `scope_node`: each match to `out`, which grows with `room`. It declares the query's
    /// buffers and nothing else, as `first` does.
    inline fn every(self: *const DomCall, allocator: std.mem.Allocator, scope_node: *NodeBase, list: *const SelectorList, plan: *QueryPlan, room: std.mem.Allocator, out: *std.ArrayList(*NodeBase)) error{OutOfMemory}!bool {
        @setRuntimeSafety(false);
        var operands: AttributeOperands = undefined;
        return findEvery(&operands, self, allocator, scope_node, list, plan, room, out);
    }

    /// Step 3 of matches(): "match a selector against an element", `node`, with
    /// scoping root `node` - by the plan's fast path, and with a matcher (20
    /// stores) only for what the compiled selector's subject filter lets
    /// through.
    ///
    /// No attribute operands: for one element, looking each name and value up
    /// costs more than reading the element's few attributes as bytes
    /// (query.matches-attr read 6% more instructions with them).
    inline fn matches(self: *const DomCall, node: *NodeBase, list: *const SelectorList, plan: *QueryPlan) bool {
        if (node.node_type != ELEMENT_NODE) return false;
        const data = self.viewOf(node);
        const answer = switch (plan.fast) {
            .none => switch (listIs(node, list, self.browser, self.context, self.delta)) {
                .no => false,
                .yes => true,
                .ask => matchesWhole(node, list, self.document, self.browser, self.context, self.delta),
            },
            .all => true,
            .tag => |*tag| typeIs(self.context.html_document, data, tag.name, tag.lower_name),
            .class => |class| classIs(.query, self.context.quirks, data, class),
            .id => |id| idIs(self.context.quirks, data, id),
            .attribute => |attribute| if (attribute.namespace == .none) attributeIs(self, attribute, data) else matchesAttribute(node, attribute, self.document, self.browser, self.context, self.delta),
            .filtered => |*filter| self.passes(data, filter) and switch (self.compoundIs(&list.selectors[0], 1, data)) {
                .no => false,
                .yes => true,
                .ask => matchesRest(node, list, self.document, self.browser, self.context, self.delta),
            },
        };
        if (debug_checks) switch (plan.fast) {
            inline else => |_, kind| self.check(node, node, list, kind, answer),
        };
        return answer;
    }

    /// Steps 3-4 of closest(): "this's inclusive ancestors that are elements,
    /// in reverse tree order", the first that matches - each by the plan's
    /// fast path, one loop per kind. A type or a class needs no matcher, and a
    /// longer selector none before an ancestor passes its subject filter
    /// (`closestFrom`).
    inline fn closest(self: *const DomCall, node: *NodeBase, list: *const SelectorList, plan: *QueryPlan) ?*NodeBase {
        switch (plan.fast) {
            inline .tag, .class => |*payload, kind| {
                const by: FilterKind = if (kind == .tag) .tag else .class;
                const found = self.nextPassing(node, node, by, payload, list, kind);
                if (debug_checks) if (found) |it| self.check(node, it, list, kind, true);
                return found;
            },
            .filtered => |*filter| switch (filter.*) {
                inline else => |*payload, by| {
                    var from = node;
                    while (true) {
                        const found = self.nextPassing(node, from, by, payload, list, .filtered) orelse return null;
                        const answer = self.compoundIs(&list.selectors[0], 1, self.viewOf(found));
                        if (answer == .ask) return closestFrom(node, found, list, plan, self.document, self.browser, self.context, self.delta);
                        if (debug_checks) self.check(node, found, list, .filtered, answer == .yes);
                        if (answer == .yes) return found;
                        from = found.parent_node orelse return null;
                    }
                },
            },
            .none => {
                var current: ?*NodeBase = node;
                while (current) |candidate| : (current = candidate.parent_node) {
                    if (candidate.node_type != ELEMENT_NODE) continue;
                    const answer = listIs(candidate, list, self.browser, self.context, self.delta);
                    if (answer == .ask) return closestFrom(node, candidate, list, plan, self.document, self.browser, self.context, self.delta);
                    if (debug_checks) self.check(node, candidate, list, .none, answer == .yes);
                    if (answer == .yes) return candidate;
                }
                return null;
            },
            .all, .id, .attribute => return closestFrom(node, node, list, plan, self.document, self.browser, self.context, self.delta),
        }
    }

    const FilterKind = std.meta.Tag(SubjectFilter);

    /// The first of `from`'s inclusive ancestor elements that passes the
    /// subject filter `by`, `payload`, or null. Debug: each one passed over is
    /// checked, and counted, as an answer of path `kind` (`scope`: the element
    /// closest() was called on).
    inline fn nextPassing(self: *const DomCall, scope: *NodeBase, from: *NodeBase, comptime by: FilterKind, payload: *const @FieldType(SubjectFilter, @tagName(by)), list: *const SelectorList, comptime kind: Matcher.FastKind) ?*NodeBase {
        const quirks = self.context.quirks;
        var current: ?*NodeBase = from;
        switch (by) {
            .tag => {
                // Elements of one name share its record (element_name): the
                // last one that was another name's answers for the next of it.
                var other: ?@FieldType(ElementData, "name") = null;
                while (current) |candidate| : (current = candidate.parent_node) {
                    if (candidate.node_type != ELEMENT_NODE) continue;
                    const data = self.viewOf(candidate);
                    if (data.name != other) {
                        if (typeIs(self.context.html_document, data, payload.name, payload.lower_name)) return candidate;
                        other = data.name;
                    }
                    if (debug_checks) self.check(scope, candidate, list, kind, false);
                }
            },
            .class => {
                const class = payload.*;
                // The class as an id of the table, read once for the walk - it
                // is the class's for the whole of it, since a record is freed
                // (`Table.operand_frees`) only when an attribute changes, and
                // matching runs no script: a load, an index and a compare or
                // two an ancestor (lanes match1 M4 and sel667 rounds 5 and 6,
                // GitHub #649, #689). No table: no element has a class.
                const table = attribute_values.classTable(self.browser) orelse {
                    if (debug_checks) self.assertNonePass(scope, from, list, kind);
                    return null;
                };
                const operand = classOperand(.query, quirks, table, class);
                // No token: the class of no element.
                if (operand == .empty) {
                    if (debug_checks) self.assertNonePass(scope, from, list, kind);
                    return null;
                }
                if (operand == by_bytes) {
                    while (current) |candidate| : (current = candidate.parent_node) {
                        if (candidate.node_type != ELEMENT_NODE) continue;
                        if (classBytesHave(quirks, self.viewOf(candidate), class.class_name)) return candidate;
                        if (debug_checks) self.check(scope, candidate, list, kind, false);
                    }
                    return null;
                }
                // Ancestors that share a class value - a list's items, the
                // wrappers of a component - ask the table once.
                const by_field = self.reader();
                var other: attribute_values.ValueId = .empty;
                while (current) |candidate| : (current = candidate.parent_node) {
                    if (candidate.node_type != ELEMENT_NODE) continue;
                    const id = by_field.classIdOf(candidate);
                    if (id != other) {
                        if (hasClassOperand(quirks, table, id, operand) catch classBytesHave(quirks, self.viewOf(candidate), class.class_name)) return candidate;
                        other = id;
                    }
                    if (debug_checks) self.check(scope, candidate, list, kind, false);
                }
            },
            .id => while (current) |candidate| : (current = candidate.parent_node) {
                if (candidate.node_type != ELEMENT_NODE) continue;
                if (idIs(quirks, self.viewOf(candidate), payload.*)) return candidate;
                if (debug_checks) self.check(scope, candidate, list, kind, false);
            },
        }
        return null;
    }

    /// Debug: no inclusive ancestor element of `from` passes, each checked and
    /// counted as `nextPassing` does.
    fn assertNonePass(self: *const DomCall, scope: *NodeBase, from: *NodeBase, list: *const SelectorList, comptime kind: Matcher.FastKind) void {
        var current: ?*NodeBase = from;
        while (current) |candidate| : (current = candidate.parent_node) {
            if (candidate.node_type == ELEMENT_NODE) self.check(scope, candidate, list, kind, false);
        }
    }

    /// Whether the element of `data` matches `complex`, the first `known` of whose subject's simple selectors it does, where
    /// the others are a type, classes, IDs and attributes or one of those they have rules it out: with no matcher (lane
    /// sel667 round 6, GitHub #689; a matcher for `.card.featured` was 100 instructions before it read the element). `.ask`
    /// for the rest, the matcher's.
    inline fn compoundIs(self: *const DomCall, complex: *const ComplexSelector, comptime known: usize, data: ElementData) Answer {
        const compound = &complex.compound;
        for (compound.simple_selectors[known..]) |*simple| switch (simple.*) {
            .Class => |*class| if (!classIs(.query, self.context.quirks, data, class)) return .no,
            .Attribute => |attribute| {
                if (attribute.namespace != .none) return .ask;
                if (!attributeIs(self, attribute, data)) return .no;
            },
            .Id => |*id| if (!idIs(self.context.quirks, data, id.id)) return .no,
            // First, where a compound has one.
            .Type => |*tag| {
                if (known != 0 or tag.namespace != .any) return .ask;
                if (!typeIs(self.context.html_document, data, tag.tag_name, tag.lower_name)) return .no;
            },
            else => return .ask,
        };
        if (complex.combinators.len != 0 or complex.is_relative) return .ask;
        if (compound.active_hover_quirk and self.context.quirks) return .ask;
        return .yes;
    }

    /// `compoundIs` for `matches('a, button')` and any other selector with no subject filter: whether the element `node`
    /// matches one of `list`'s. `.ask`: none of those that can be told so, and some that cannot.
    ///
    /// Of its own: the call's one selector is what matches() is most often asked, and stays in the registers it has.
    noinline fn listIs(node: *NodeBase, list: *const SelectorList, browser: *runtime.BrowserScope, context: tree_ordered_map.QueryContext, delta: usize) Answer {
        const call: DomCall = .{ .document = null, .browser = browser, .context = context, .delta = delta };
        const data = call.viewOf(node);
        var answer: Answer = .no;
        for (list.selectors) |*complex| switch (call.compoundIs(complex, 0, data)) {
            .no => {},
            .yes => return .yes,
            .ask => answer = .ask,
        };
        return answer;
    }

    /// `node` against the one selector of `list`, whose subject filter it
    /// passed. Out of line: matches() makes no matcher for an element the
    /// filter rejects, as most calls' is.
    noinline fn matchesRest(node: *NodeBase, list: *const SelectorList, document: ?*runtime.Instance, browser: *runtime.BrowserScope, context: tree_ordered_map.QueryContext, delta: usize) bool {
        const call: DomCall = .{ .document = document, .browser = browser, .context = context, .delta = delta };
        call.count("matchers");
        const whole = call.matcher(node);
        return whole.matchesFiltered(node, &list.selectors[0], call.viewOf(node));
    }

    noinline fn matchesAttribute(node: *NodeBase, attribute: *const AttributeSelector, document: ?*runtime.Instance, browser: *runtime.BrowserScope, context: tree_ordered_map.QueryContext, delta: usize) bool {
        const call: DomCall = .{ .document = document, .browser = browser, .context = context, .delta = delta };
        call.count("matchers");
        const whole = call.matcher(node);
        return whole.matchesAttribute(call.viewOf(node), attribute);
    }

    noinline fn matchesWhole(node: *NodeBase, list: *const SelectorList, document: ?*runtime.Instance, browser: *runtime.BrowserScope, context: tree_ordered_map.QueryContext, delta: usize) bool {
        const call: DomCall = .{ .document = document, .browser = browser, .context = context, .delta = delta };
        call.count("matchers");
        const whole = call.matcher(node);
        return whole.matchesList(.{ .node = node }, list);
    }

    /// Whether the element of `data` passes `filter` (Matcher.passesFilter).
    inline fn passes(self: *const DomCall, data: ElementData, filter: *const SubjectFilter) bool {
        return switch (filter.*) {
            .tag => |*tag| typeIs(self.context.html_document, data, tag.name, tag.lower_name),
            .class => |class| classIs(.query, self.context.quirks, data, class),
            .id => |id| idIs(self.context.quirks, data, id),
        };
    }

    /// Debug builds: one more of `field` (tree_ordered_map.QueryStats).
    inline fn count(self: *const DomCall, comptime field: []const u8) void {
        if (debug_checks) if (self.caches()) |kept| {
            @field(kept.stats, field) += 1;
        };
    }

    /// Debug: `answer`, given with no matcher, is the general matcher's; and
    /// it is counted by its path (tree_ordered_map.QueryStats).
    fn check(self: *const DomCall, scope: *NodeBase, candidate: *NodeBase, list: *const SelectorList, comptime kind: Matcher.FastKind, answer: bool) void {
        const whole = self.matcher(scope);
        whole.checkForCall(candidate, list, kind, answer);
    }
};

/// The node document of `node` (`instance`) as Matcher.init reads it: the
/// node itself for a Document, else its node document while it lives -
/// Node.ownerDocument's answer (Node.zig liveOwnerDocument), read off the
/// node's own link rather than through the generated getter.
fn nodeDocumentOf(node: *NodeBase, instance: *runtime.Instance) ?*runtime.Instance {
    if (node.node_type == DOCUMENT_NODE) return instance;
    const document = node.documentInstance() orelse return null;
    if (!node.documentIsLive()) return null;
    return document;
}

/// A query's parsed selector: the one its document keeps for the text
/// (dom.tree_ordered_map's QueryCaches.selectors: Blink's SelectorQueryCache,
/// selector_query.cc SelectorQueryCache::Add - 256 per document, keyed by
/// the text alone), or, when the document keeps none (none at all, or one
/// whose teardown began), a parse of this call's own. Parse errors are DOM's
/// SyntaxError either way, and are never kept.
const Selectors = struct {
    /// Borrowed until `deinit`; a kept one's until the document's cache next
    /// takes a text it does not keep (no query starts while this one runs:
    /// matching runs no script).
    list: *const SelectorList,
    plan: *QueryPlan,
    /// This call's own parse, freed with it; null for a kept one.
    own: ?*Own = null,

    const Own = struct { list: SelectorList, plan: QueryPlan, allocator: std.mem.Allocator };

    inline fn ofEntry(entry: *SelectorQueryCache.Entry) Selectors {
        return .{ .list = &entry.list, .plan = &entry.plan };
    }

    /// The parse of a direct member's text that its document keeps, and the
    /// text with it (dom.CallText): when `caches` is the one it was asked of
    /// and has freed no entry since (`SelectorQueryCache.stamp`), two loads
    /// and a compare, where the text's hash, the table's slot and a compare
    /// of the bytes were 100 to 250 instructions of a call that asks other
    /// selectors in between (lane sel667 round 6, GitHub #689). Blink's text
    /// is an AtomicString, so its table compares pointers. Null for a document
    /// that keeps none, and a text that is no selector: the generic callback's,
    /// which parses for the one call, or throws.
    inline fn kept(caches: ?*tree_ordered_map.QueryCaches, text: *CallText) ?*SelectorQueryCache.Entry {
        const kept_by = caches orelse return null;
        if (text.found_stamp != kept_by.selectors.stamp) return keep(kept_by, text);
        const entry = text.found.selector;
        if (debug_checks) kept_by.selectors.checkKept(entry, text.bytes());
        return entry;
    }

    noinline fn keep(kept_by: *tree_ordered_map.QueryCaches, text: *CallText) ?*SelectorQueryCache.Entry {
        const entry = kept_by.selectors.getOrParseEntry(text.bytes()) catch return null;
        // The stamp after the parse: making room for it may have freed one.
        const stamp = kept_by.selectors.stamp;
        if (stamp != SelectorQueryCache.no_stamp) {
            text.found = .{ .selector = entry };
            text.found_stamp = stamp;
        }
        return entry;
    }

    /// The parse of `text`, an argument's bytes.
    noinline fn get(caches: ?*tree_ordered_map.QueryCaches, scope: *runtime.Instance, text: []const u8) Error!Selectors {
        return ofEntry(try entryOf(caches orelse return getOwn(scope, text), text));
    }

    inline fn entryOf(kept_by: *tree_ordered_map.QueryCaches, text: []const u8) Error!*SelectorQueryCache.Entry {
        return kept_by.selectors.getOrParseEntry(text) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => notASelector(text),
        };
    }

    noinline fn getOwn(scope: *runtime.Instance, text: []const u8) Error!Selectors {
        const allocator = scope.ctx.getAllocator();
        const own = try allocator.create(Own);
        errdefer allocator.destroy(own);
        own.* = .{ .list = try parse(allocator, text), .plan = undefined, .allocator = allocator };
        own.plan = .of(&own.list, text);
        return .{ .list = &own.list, .plan = &own.plan, .own = own };
    }

    inline fn deinit(self: *const Selectors) void {
        if (self.own) |own| free(own);
    }

    noinline fn free(own: *Own) void {
        own.list.deinit();
        own.allocator.destroy(own);
    }
};

/// A query's :has() results (GitHub #622, [ruling has1-3]): querySelector,
/// querySelectorAll and closest keep them for the call - Blink's
/// SelectorQuery opens a CheckPseudoHasCacheScope for QueryAll, QueryFirst
/// and Closest (core/css/selector_query.cc), WebKit's SelectorDataList a
/// SelectorMatchingState per execution and closest, Stylo's dom_apis
/// SelectorCaches per call - when the list has a :has() that is evaluated
/// on other elements than the candidates (ComplexSelector.has_outside_subject):
/// `.section:has(.flag) .title` asks the same section for every title. A
/// candidate's own :has() is asked once per candidate, so a list with only
/// those, or with none, opens no cache. The parser decides it once per
/// parse ([ruling has1-12]): deciding on every call - a search of the text
/// for `(`, then a walk of the list - read 136 and then 93 instructions on
/// closest('article.card') (tests/perf's query.closest-hit rows read 1.031;
/// branch stacks on linux-1).
///
/// The results go in a table the query's document keeps
/// (tree_ordered_map.queryHasResults; GitHub #636, [ruling has2-2]), which
/// each query restarts by its epoch: no allocation and no fill per query.
/// A cache of the query's own - allocated, grown and freed per call - cost
/// about 290 instructions an anchor when every anchor was new and 1,600 a
/// closest() that asks one (+6.6% on both; lane has2's qsaanc and closest
/// micro cases, linux-2). All three engines keep every first result too
/// (Blink's SetChecked, WebKit's cache->add, Stylo's
/// do_match_relative_selectors) in maps that allocate on their first
/// insert; they admit on a second ask only their Bloom filters, whose build
/// is itself a walk. Crane keeps every result: a walk of one element
/// (about 285 instructions in qsaanc) costs more than an insert, and a
/// second walk of a re-asked anchor is unbounded (`div:has(.nope) .title`
/// asks the section and the host, whole-page walks, of every title) - by
/// ski rental (Karlin, Manasse, Rudolph, Sleator, "Competitive Snoopy
/// Caching", Algorithmica 1988) the insert is bought at once.
const QueryHas = struct {
    /// Give `matcher` its document's table for the query when its list
    /// needs one (QueryPlan.keeps_has: SelectorList.keepsHasResults, decided
    /// at the parse); `end` ends it.
    fn begin(matcher: *Matcher, keeps_has: bool) void {
        if (!keeps_has) return;
        // No document state or no memory: the query walks every argument.
        const cache = @import("tree_ordered_map.zig").queryHasResults(matcher.document orelse return) orelse return;
        cache.beginQuery();
        matcher.has_cache = cache;
    }

    fn end(matcher: *const Matcher) callconv(hot) void {
        const cache = matcher.has_cache orelse return;
        if (debug_checks) tally(matcher.document, cache);
        cache.endQuery();
    }

    /// Debug builds: the query's walks, kept answers, most-recent answers
    /// and heap tables, added to its document's counters
    /// (StyleEngine.Rare.has_cache) for tests (tests/html/has1_query_test.zig,
    /// has2_query_cache_test.zig) - when the document has them - and taken
    /// off the table's own, which counts one query at a time.
    fn tally(document: ?*runtime.Instance, cache: *HasCache) void {
        defer {
            cache.evaluations = 0;
            cache.hits = 0;
            cache.recent_hits = 0;
            cache.allocations = 0;
        }
        const engine = @import("style/hooks.zig").engineOf(document orelse return) orelse return;
        const rare = engine.rare orelse return;
        rare.has_cache.evaluations += cache.evaluations;
        rare.has_cache.hits += cache.hits;
        rare.has_cache.recent_hits += cache.recent_hits;
        rare.has_cache.allocations += cache.allocations;
    }
};

/// Tests (Debug): what `document`'s queries keep of their :has() results
/// between queries (QueryHas).
pub const QueryHasStats = struct {
    /// Heap slots kept for the next query.
    retained_slots: usize = 0,
    /// The epoch the last query's results were stamped with.
    epoch: u32 = 0,
    /// The times a query's epoch wrapped and the table was zeroed.
    wraps: usize = 0,
};

pub fn queryHasStats(document: *runtime.Instance) QueryHasStats {
    const cache = @import("tree_ordered_map.zig").keptQueryHasResults(document) orelse return .{};
    return .{ .retained_slots = cache.heap_slots.len, .epoch = cache.epoch, .wraps = cache.wraps };
}

/// Tests (Debug): set the epoch `document`'s query table is at, so that
/// the next queries reach its wrap.
pub fn setQueryHasEpoch(document: *runtime.Instance, epoch: u32) void {
    if (!debug_checks) return;
    const cache = @import("tree_ordered_map.zig").keptQueryHasResults(document) orelse return;
    invariant.assert(cache.opens == 0 and epoch != 0, @src());
    cache.epoch = epoch;
}

/// The ID path of querySelector and querySelectorAll (lane perf2), after
/// Blink's SelectorQuery (third_party/blink/renderer/core/css/
/// selector_query.cc, Execute's ID lookup; before its 2025 rewrite,
/// SelectorQuery::ExecuteWithId and CanUseIdLookup): a one-selector list
/// with an ID selector in a compound needs its candidates only from where
/// the element with that ID is, which the tree scope's ID map
/// (dom.tree_ordered_map) knows without walking the tree. The subject is
/// matched by the full matcher either way, so the answer is the general
/// walk's (tests/dom/perf2_query_fast_paths_test.zig).
///
/// Blink's conditions, all of them:
/// - one complex selector in the list, not relative;
/// - not quirks mode: IDs then match ASCII case-insensitively and the map's
///   keys are exact (Blink: "querySelector is case-insensitive" there);
/// - the scope is in a tree scope (Blink IsInTreeScope): its tree's root is
///   a Document or a ShadowRoot, whose map holds every element of that tree
///   with the ID;
/// - the ID is the RIGHTMOST compound's that has one (Blink
///   last_compound_with_id_selector_, "the one on the lowest level").
/// Then:
/// - ID in the subject compound: the elements with the ID, in tree order,
///   that are descendants of the scope - one through the map's first, several
///   through its ordered list (Blink GetAllElementsById);
/// - ID in an earlier compound: with several elements that ID, the general
///   walk (Blink: nested same-ID elements make it a trap); with one, E, every
///   match descends from E - or, when the combinator right of E's compound
///   is a sibling combinator, from E's parent - so the walk is of that
///   subtree when E is in the scope (Blink's older ExecuteWithId, its
///   selector_id_affected_by_sibling_combinator_ start at the parent), and
///   of the whole scope otherwise; with none, nothing matches. Where E's
///   compound is the subject's neighbour, E decides the combinators once for
///   every candidate (`forEachBelowId`).
/// Which ID, and how it stands to the subject, is read at the parse
/// (selector.cache.Narrowing).
///
/// Run `take(context, node)` on each match the ID path finds, in tree
/// order, until it returns false; true when the ID path applied (the caller
/// is done), false when the caller must walk.
inline fn forEachById(matcher: *const Matcher, scope_node: *NodeBase, list: *const SelectorList, fast: FastPath, narrowing: *Narrowing, context: anytype, comptime take: anytype) error{OutOfMemory}!bool {
    const id = narrowing.id orelse return false;
    if (matcher.quirks) return false;
    return forEachWithId(matcher, scope_node, list, fast, id, narrowing, context, take);
}

/// `forEachById` of the elements with `id`.
noinline fn forEachWithId(matcher: *const Matcher, scope_node: *NodeBase, list: *const SelectorList, fast: FastPath, id: []const u8, narrowing: *Narrowing, context: anytype, comptime take: anytype) error{OutOfMemory}!bool {
    const root = rootOf(scope_node);
    const elements = tree_ordered_map.idElements(root, id, narrowing.id_subject) orelse return false;
    if (elements.count == 0) return true;
    if (narrowing.id_subject) {
        if (elements.count == 1) {
            const node = instance_bridge.getNodeBase(elements.first orelse return false) orelse return false;
            if (isDescendant(node, scope_node) and matcher.matchesForQuery(node, list, fast)) _ = try take(context, node);
            return true;
        }
        // The maps checked every link when they handed the list out
        // (tree_ordered_map orderedFrom), and matching changes no tree.
        for (elements.ordered) |link| {
            const node = instance_bridge.getNodeBase(link.get() orelse continue) orelse continue;
            if (!isDescendant(node, scope_node) or !matcher.matchesForQuery(node, list, fast)) continue;
            if (!try take(context, node)) return true;
        }
        return true;
    }
    if (elements.count > 1) return false;
    const id_node = instance_bridge.getNodeBase(elements.first orelse return false) orelse return false;
    if (narrowing.id_above) {
        try forEachBelowId(matcher, root, scope_node, id_node, list, narrowing, context, take);
        return true;
    }
    var start = scope_node;
    if (isDescendant(id_node, scope_node)) {
        start = if (narrowing.id_sibling) id_node.parent_node.? else id_node;
    }
    _ = try walkMatches(matcher, start, list, fast, context, take);
    return true;
}

/// `forEachWithId` for a selector whose compound with the ID is the
/// subject's neighbour, left of a descendant or child combinator (`#x .a`,
/// `section > #x.b > .a`): only the one element with the ID, `id_node`, can
/// be the ancestor or parent that compound asks for, so it is matched once,
/// with everything left of it, and every candidate - an element of the scope
/// below it, or its child - by the subject compound alone (lane sel667
/// round 6, GitHub #689). The answer cannot differ between candidates: what
/// is left of the subject reads `id_node` and what is around and above it.
/// Blink's search goes down from the element in the same way, and asks a
/// candidate for the whole selector only when something is left of the ID's
/// compound (core/css/selector_query.cc, Execute and ExecuteSearch:
/// need_full_check). WebKit (dom/SelectorQuery.cpp, filterRootById) and Gecko
/// (style/dom_apis.rs, query_selector_fast) walk the element's subtree and
/// match the whole selector against each candidate.
noinline fn forEachBelowId(matcher: *const Matcher, root: *NodeBase, scope_node: *NodeBase, id_node: *NodeBase, list: *const SelectorList, narrowing: *const Narrowing, context: anytype, comptime take: anytype) error{OutOfMemory}!void {
    const complex = &list.selectors[0];
    const children = complex.combinators[0].combinator == .Child;
    // Where the candidates are: below the element where it is in the scope,
    // else below the scope where that is in the element.
    const start = if (scope_node == root or isDescendant(id_node, scope_node))
        id_node
    else if (id_node == scope_node or (!children and isDescendant(scope_node, id_node)))
        scope_node
    else
        return;
    if (!narrowing.id_alone and matcher.matchChain(complex, 1, .{ .node = id_node }) != .matched) return;
    if (children) {
        var walk: ChildWalk = .{ .at = start.firstChild() };
        try testEach(matcher, &walk, list, narrowing.below_id, .decided, {}, context, take);
        noteBelowId(matcher, walk.visited);
    } else {
        var walk = Walk.init(start);
        try testEach(matcher, &walk, list, narrowing.below_id, .decided, {}, context, take);
        noteBelowId(matcher, walk.visited);
    }
}

inline fn noteBelowId(matcher: *const Matcher, visited: usize) void {
    if (debug_checks) if (matcher.query_stats) |stats| {
        stats.below_id += visited;
        stats.visited += visited;
    };
}

/// The index path of querySelector and querySelectorAll (lane qperf1,
/// GitHub #553, [rulings qperf1-4, qperf1-13] design B): a one-selector list
/// whose subject compound has a class or an attribute selector in no
/// namespace finds its candidates in the document's query index
/// (dom.query_index) - the elements with that class, with an attribute of
/// that name, or with that name and an exact value - instead of walking the
/// document, and the full matcher tests each, so the answer is the general
/// walk's (tests/dom/qperf1_query_index_test.zig compares them). The made
/// list with the fewest elements is read; a requirement whose queries paid
/// for its list by what they visited (`Asked.pay`) is made
/// first, with the compound's other paid ones, in one walk. Only the
/// document's own tree: the scope's root is the Document (a shadow tree and
/// a disconnected tree walk). Returns the elements read, which the caller
/// pays for `asked`: null when the index path does not apply - no such
/// selector, no made list - and the caller walks. `all`: a querySelectorAll,
/// whose walk goes to the end; of the document's own it collects the list
/// itself where the one to make is its subject filter's (`walkCollecting`).
/// An `:nth-child(An+B of S)` whose S is one compound names S's requirements
/// too: an element it matches is one S matches (Selectors 4 14.4.1). A
/// subject with only a tag name is `forEachByTagOrRoots`'s. A change of the
/// tree is followed by the lists (query_index "RIGHT WHILE IT IS WATCHED";
/// GitHub #566, #743).
fn forEachByIndex(comptime all: bool, matcher: *const Matcher, scope_node: *NodeBase, list: *const SelectorList, fast: FastPath, asked: *Asked, caches: ?*tree_ordered_map.QueryCaches, context: anytype, comptime take: anytype) error{OutOfMemory}!?usize {
    const complex = &list.selectors[0];
    const document = matcher.document orelse return null;
    const document_node = instance_bridge.getNodeBase(document) orelse return null;
    if (rootOf(scope_node) != document_node) return null;
    const scope = runtime.BrowserScope.ofInstance(document);
    // The requirements' ids first: a class operand's look-up can free a
    // parked record, which the index must see before it is read
    // (query_index.Slot.current drops it then).
    var plan: IndexPlan = .{};
    switch (plan.read(&complex.compound, matcher, scope)) {
        .none => return null,
        // A requirement no element has: nothing matches.
        .nothing => return 0,
        .some => {},
    }
    const index = tree_ordered_map.queryIndexIn(caches orelse return null, document, document_node) orelse return null;
    asked.index = index;
    const whole = scope_node == document_node;
    if (plan.isAllOf(fast)) if (plan.requirements[0].made(index)) |listed| if (if (whole) listed else partInside(listed, scope_node)) |made| {
        // The list's elements are the matches: nothing is left to test.
        var each = made.iterator();
        if (debug_checks) {
            // The check looks its names and values up itself, and readies
            // nothing for the query (work_counts `operands`).
            var by_itself = matcher.*;
            by_itself.attribute_operands = null;
            var checked = each;
            while (checked.next()) |node| invariant.assert(by_itself.matchesForQuery(node, list, fast), @src());
        }
        if (all) {
            try context.takeAll(made);
            return made.count();
        }
        while (each.next()) |node| if (!try take(context, node)) break;
        return each.at;
    };
    plan.hand(matcher);
    const own = if (all and whole) filterKey(matcher, fast, scope) else null;
    const found = plan.candidates(matcher, index, null, own, asked) orelse return null;
    const inside = if (whole) found.candidates else partInside(found.candidates, scope_node);
    // An element's query tests each candidate for being inside it, a walk
    // up the tree, where it is not known which are: past a few dozen candidates
    // the walk of its own subtree is the cheaper answer.
    if (inside == null and found.candidates.count() > max_scoped_candidates) return null;
    var walk: CandidatesWalk = .{ .candidates = (inside orelse found.candidates).iterator(), .inside = if (inside == null) scope_node else null, .known = found.known };
    try testEach(matcher, &walk, list, fast, .open, {}, context, take);
    return walk.candidates.at;
}

/// The index's key of the class a query's walk filters its subject by: the
/// elements the filter passes are that key's list.
fn filterKey(matcher: *const Matcher, fast: FastPath, scope: *runtime.BrowserScope) ?query_index.Key {
    const class = switch (fast) {
        .class => |class| class,
        .filtered => |filter| switch (filter) {
            .class => |class| class,
            else => return null,
        },
        else => return null,
    };
    const table = attribute_values.classTable(scope) orelse return null;
    const operand = classOperand(.of(matcher), matcher.quirks, table, class);
    return if (operand == by_bytes) null else .class(operand);
}

/// The part of `candidates`, which are in tree order, that is inside `scope_node`: the elements inside one stand together in that order. Null
/// where neither the first nor the last of them is inside: there may be some between the two, or none. (A page that asks its list for the
/// buttons of the rows has them all there: two walks up the tree say so, where the list was walked over; GitHub #2283.)
fn partInside(candidates: query_index.Candidates, scope_node: *NodeBase) ?query_index.Candidates {
    const count = candidates.count();
    if (count == 0) return candidates;
    const first = isDescendant(candidates.nodeAt(0), scope_node);
    const last = isDescendant(candidates.nodeAt(count - 1), scope_node);
    if (first and last) return candidates;
    if (!first and !last) return null;
    // From the first on they are inside up to some place, or from some place on up to the last.
    var low: usize = 0;
    var high = count - 1;
    while (high - low > 1) {
        const middle = low + (high - low) / 2;
        if (isDescendant(candidates.nodeAt(middle), scope_node) == first) low = middle else high = middle;
    }
    return if (first) candidates.part(0, high) else candidates.part(high, count);
}

/// The index's candidates in tree order, those inside `inside` only.
const CandidatesWalk = struct {
    candidates: query_index.Candidates.Iterator,
    inside: ?*NodeBase,
    /// A simple selector that each of them matches (`IndexPlan.Found.known`).
    known: ?*const SimpleSelector = null,

    inline fn next(self: *CandidatesWalk) ?*NodeBase {
        while (self.candidates.next()) |node| {
            if (self.inside) |ancestor| if (!isDescendant(node, ancestor)) continue;
            return node;
        }
        return null;
    }
};

/// The most index candidates an element's query (not the document's) tests
/// before it walks its own subtree instead.
const max_scoped_candidates = 64;

/// The roots path of querySelector and querySelectorAll (lane sel667 round
/// 4, GitHub #689): a document query whose subject compound has nothing the
/// index keys (`article .items > li span`) finds its candidates in the
/// subtrees of the elements an ANCESTOR compound needs. Walking from the
/// subject leftward through descendant and child combinators only, the
/// first compound with a class or an attribute name the index lists
/// (`Narrowing.root`) is matched by an ancestor of every match, so every
/// match is a descendant of an element in that requirement's list - which
/// the index makes once its queries paid for it, as it does for a subject's
/// (`forEachByIndex`). Those subtrees are walked in tree order,
/// each once: a root inside another root's subtree is passed over, its
/// elements walked with the outer one (`RootsWalk`), so the answer is in
/// tree order and no element is tested twice. Each element is tested by the
/// query walk's own inline test (`testEach`), so the answer is the general
/// walk's (tests/dom/sel667_query_roots_test.zig compares them; Debug
/// builds compare querySelectorAll's answer with the plain walk's too).
///
/// The engines (read for the design): Blink's SelectorQuery took the
/// elements with the nearest such class as traverse roots before its 2025
/// rewrite (FindTraverseRootsAndExecute over a ClassElementList, walked
/// again at every query), and since then searches forward from the root
/// compound by compound, skipping subtrees whose Bloom filter of class and
/// attribute hashes lacks the query's (selector_query.cc ExecuteSearch,
/// CouldMatchFilter). Gecko skips subtrees by the same kind of filter
/// (dom_apis.rs) and WebKit narrows by an ancestor's ID only
/// (SelectorQuery.cpp filterRootById). Crane has no per-element filters -
/// the insertion and attribute steps would keep them, which cost 1.5-8.5% on
/// the DOM mutation rows ([ruling qperf1-10]) - and its index lists are
/// kept for the tree version, so a page queried again and again reads the
/// roots instead of walking for them.
///
/// The whole document only (the scope is the Document): from an element, an
/// ancestor of the scope could match the compound, and then every element
/// of the scope's subtree is a candidate; such queries walk.
///
/// THE TAG LISTS (round 5, GitHub #565, [ruling sel667-31]). A subject that
/// is a type selector and nothing else the index keys (`tag`: `li:not(.x)`,
/// `.card > a`) takes its candidates from the document's elements of that
/// name instead, once its queries paid for that list. With both, the
/// fewer elements are read: the roots' subtrees are counted once a version,
/// as far as the list is long (`fewerBelow`). `.sidebar a` reads the
/// sidebar and `body.dark a` the links. An element's own query reads a short
/// list there is, for the elements inside it, and pays for the few it
/// visited. No engine keeps such lists for a query; Blink's and
/// Gecko's filters hash no tag name, so `li:first-child` walks in all three.
///
/// `.none` when neither applies or neither's list is made, and the caller
/// walks.
inline fn forEachByTagOrRoots(comptime all: bool, matcher: *const Matcher, scope_node: *NodeBase, list: *const SelectorList, fast: FastPath, narrowing: *const Narrowing, asked: *Asked, caches: ?*tree_ordered_map.QueryCaches, context: anytype, comptime take: anytype) error{OutOfMemory}!Narrowed {
    // From an element, an ancestor of it could match the left compounds.
    const whole = scope_node.node_type == DOCUMENT_NODE;
    if (whole) if (narrowing.root) |compound| return forEachByRoots(matcher, list, fast, asked, compound, context, take);
    // Most queries end here, a few loads after they began: a page that
    // changes, or asks for a name's first element, has no list to read.
    const name = asked.tag orelse return .none;
    const kept_by = caches orelse return .none;
    // An element's own query reads a list there is, and pays for none:
    // asking for a made one saves it the look-up, and changes no answer.
    if (!kept_by.index.hasTags(if (whole) .noted else .made)) return .none;
    return forEachByTag(all, matcher, scope_node, list, fast, name, kept_by, asked, context, take);
}

/// `forEachByTagOrRoots` for a name alone.
noinline fn forEachByTag(comptime all: bool, matcher: *const Matcher, scope_node: *NodeBase, list: *const SelectorList, fast: FastPath, name: []const u8, caches: *tree_ordered_map.QueryCaches, asked: *Asked, context: anytype, comptime take: anytype) error{OutOfMemory}!Narrowed {
    const document = matcher.document orelse return .none;
    const document_node = instance_bridge.getNodeBase(document) orelse return .none;
    const index = tree_ordered_map.standingQueryIndex(document, caches) orelse return .none;
    const at = index.tagNamed(name) orelse return .none;
    const whole = scope_node == document_node;
    const named = index.tagNodes(at) orelse made: {
        if (!index.tagPaid(at)) return .none;
        // The caller walks the whole document: it collects the list itself.
        if (all and whole) {
            asked.index = index;
            asked.collect = .{ .tag = at };
            return .none;
        }
        if (!index.affords()) return .none;
        // No memory: the caller walks.
        const listed = index.make(&.{}, at) catch return .none;
        if (debug_checks) if (matcher.query_stats) |stats| {
            stats.listed += listed;
        };
        break :made index.tagNodes(at) orelse return .none;
    };
    if (!whole and (named.len > max_scoped_candidates or rootOf(scope_node) != document_node)) return .none;
    return readTag(matcher, index, named, if (whole) null else scope_node, list, fast, context, take);
}

/// `forEachByTagOrRoots` for a document's query whose subject has an
/// ancestor that matches `compound`, and perhaps a name (`asked.tag`).
noinline fn forEachByRoots(matcher: *const Matcher, list: *const SelectorList, fast: FastPath, asked: *Asked, compound: *const CompoundSelector, context: anytype, comptime take: anytype) error{OutOfMemory}!Narrowed {
    const document = matcher.document orelse return .none;
    const scope = runtime.BrowserScope.ofInstance(document);
    var plan: IndexPlan = .{};
    // A requirement no element has: no ancestor matches the compound, so
    // nothing matches.
    if (plan.read(compound, matcher, scope) == .nothing) return .nothing;
    const index = tree_ordered_map.queryIndex(document) orelse return .none;
    asked.index = index;
    plan.hand(matcher);
    const at = if (asked.tag) |name| index.tagNamed(name) else null;
    const paid = if (at) |i| index.tagNodes(i) == null and index.tagPaid(i) else false;
    const roots = plan.candidates(matcher, index, if (paid) at else null, null, asked);
    if (at) |i| if (index.tagNodes(i)) |named| {
        const fewer = if (roots) |found| fewerBelow(index, &found, named.len) else false;
        if (!fewer) return readTag(matcher, index, named, null, list, fast, context, take);
    };
    const found = roots orelse return .none;
    if (debug_checks) index.reads.root += 1;
    var walk: RootsWalk = .init(found.candidates);
    try testEach(matcher, &walk, list, fast, .open, {}, context, take);
    if (debug_checks) if (matcher.query_stats) |stats| {
        stats.visited += walk.visited;
    };
    return .{ .roots = walk.visited };
}

/// The elements of a tag's list, `named`, those inside `inside` only.
fn readTag(matcher: *const Matcher, index: *query_index.Index, named: []const *NodeBase, inside: ?*NodeBase, list: *const SelectorList, fast: FastPath, context: anytype, comptime take: anytype) error{OutOfMemory}!Narrowed {
    if (debug_checks) index.reads.tag += 1;
    const candidates: query_index.Candidates = .{ .nodes = named };
    var walk: CandidatesWalk = .{ .candidates = candidates.iterator(), .inside = inside };
    try testEach(matcher, &walk, list, fast, .open, {}, context, take);
    return .{ .tag = walk.candidates.at };
}

/// What `forEachByTagOrRoots` read: nothing, and the caller walks; nothing,
/// for no element can match; so many elements of a tag's list, or of the
/// subtrees of the elements an ancestor compound names.
const Narrowed = union(enum) { none, nothing, tag: usize, roots: usize };

/// The lists a query asked for that the index has not made: what it visits
/// or reads instead counts toward each (query_index.zig, "once they paid for
/// it").
const Asked = struct {
    /// The subject compound's, then an ancestor compound's.
    keys: [2 * query_index.max_keys]query_index.Key = undefined,
    len: usize = 0,
    /// The name of the list its subject reads when nothing keys it
    /// (`Narrowing.tag`).
    tag: ?[]const u8 = null,
    /// The index asked, once it was.
    index: ?*query_index.Index = null,
    /// The list its own walk collects (`walkCollecting`).
    collect: ?query_index.Index.Collected = null,

    /// A walk of so few elements from `scope_node` costs no more than finding
    /// and reading a list does: it asks for none. For the document that is
    /// eight: a class whose first element is the 17th took 850 instructions to
    /// walk to and 370 to read (GitHub #689). An element's own query reads a
    /// list for what is inside the element, so it walks further first.
    inline fn cheap(scope_node: *const NodeBase) usize {
        return if (scope_node.node_type == DOCUMENT_NODE) 8 else 64;
    }

    fn add(self: *Asked, key: query_index.Key) void {
        self.keys[self.len] = key;
        self.len += 1;
    }

    /// Counts the `visited` elements of a query from `scope_node`. It ran no
    /// script since it asked, so the index is the one it asked. An element's
    /// own query pays for no tag list, which is long and which it reads only
    /// when it is short; one outside the document's own tree asks for nothing
    /// (`forEachByIndex`): no list holds its elements.
    fn pay(self: *const Asked, matcher: *const Matcher, scope_node: *NodeBase, visited: usize) void {
        if (visited <= cheap(scope_node)) return;
        const tag = if (scope_node.node_type == DOCUMENT_NODE) self.tag else null;
        if (self.len == 0 and tag == null) return;
        const index = self.index orelse tree_ordered_map.queryIndex(matcher.document orelse return) orelse return;
        index.earn(visited);
        for (self.keys[0..self.len]) |key| index.pay(key, visited);
        if (tag) |name| index.payTag(name, visited);
    }
};

/// Whether the subtrees of `roots` hold no more than `count` elements: known
/// from an earlier query of this version, else counted now, up to `count`.
fn fewerBelow(index: *query_index.Index, roots: *const IndexPlan.Found, count: usize) bool {
    if (roots.candidates.count() > count) return false;
    if (index.below(roots.key, roots.value)) |known| {
        if (known.all or known.elements > count) return known.elements <= count;
    }
    var walk: RootsWalk = .init(roots.candidates);
    var elements: usize = 0;
    const all = while (walk.next()) |_| {
        elements += 1;
        if (elements > count) break false;
    } else true;
    index.setBelow(roots.key, .{ .value = roots.value, .elements = elements, .all = all });
    return all;
}

/// The element descendants of a tree-ordered list of roots, in tree order:
/// each root's subtree in turn (`Walk`), passing over a root its walk
/// reaches - a root inside another's subtree, whose elements that walk
/// yields - so each element comes once.
const RootsWalk = struct {
    roots: query_index.Candidates.Iterator,
    /// The next root not yet walked or reached.
    pending: ?*NodeBase,
    /// The root whose subtree is walked, and the element yielded last, or that
    /// root; null for both before the first and past the last.
    root: ?*NodeBase = null,
    at: ?*NodeBase = null,
    /// The elements yielded.
    visited: usize = 0,

    fn init(candidates: query_index.Candidates) RootsWalk {
        var roots = candidates.iterator();
        const first = roots.next();
        return .{ .roots = roots, .pending = first };
    }

    inline fn next(self: *RootsWalk) ?*NodeBase {
        while (true) {
            if (self.at) |last| if (elementAfter(last, self.root.?)) |node| {
                // A root inside this subtree: walked with it.
                if (node == self.pending) self.pending = self.roots.next();
                self.visited +%= 1;
                self.at = node;
                return node;
            };
            const root = self.pending;
            self.root = root;
            self.at = root;
            if (root == null) return null;
            self.pending = self.roots.next();
        }
    }
};

/// Debug: the answer of the tag list or the roots, `taken`, is the plain
/// walk's.
fn checkNarrowedAnswer(allocator: std.mem.Allocator, matcher: *const Matcher, scope_node: *NodeBase, list: *const SelectorList, fast: FastPath, taken: []const *NodeBase) error{OutOfMemory}!void {
    var walked: std.ArrayList(*NodeBase) = .empty;
    defer walked.deinit(allocator);
    const Sink = struct {
        list: *std.ArrayList(*NodeBase),
        allocator: std.mem.Allocator,
        fn take(self: *const @This(), node: *NodeBase) error{OutOfMemory}!bool {
            try self.list.append(self.allocator, node);
            return true;
        }
    };
    const sink: Sink = .{ .list = &walked, .allocator = allocator };
    // Without what a test counts: the query's :has() cache, its statistics.
    var checker = matcher.*;
    checker.has_cache = null;
    checker.query_stats = null;
    _ = try walkMatches(&checker, scope_node, list, fast, &sink, Sink.take);
    if (!std.mem.eql(*NodeBase, walked.items, taken)) invariant.fail(@src(), "a query's tag list or roots answered otherwise than the plain walk");
}

/// The subject compound's requirements the index answers (at most
/// `query_index.max_keys`): each a list's key and, for an exact value every
/// element compares identically, the value.
const IndexPlan = struct {
    requirements: [query_index.max_keys]Requirement = undefined,
    len: usize = 0,

    const Requirement = struct {
        key: query_index.Key,
        /// Its simple selector.
        simple: *const SimpleSelector,
        /// An exact value of the one name `key` names; `.none` for any.
        /// (No optional: with one, the plan is past what a build with safety
        /// fills in line, 77 instructions a query.)
        value: attribute_values.ValueId = .none,
        /// The elements with it are the ones the simple selector matches, and
        /// no others.
        exact: bool = false,

        /// Its elements, when there is a list of them.
        fn made(self: *const Requirement, index: *query_index.Index) ?query_index.Candidates {
            const nodes = switch (index.standing(self.key)) {
                .made => |list| list.items,
                .paid, .unpaid => return null,
            };
            if (self.value == attribute_values.ValueId.none) return .{ .nodes = nodes };
            return index.withValue(self.key, @fromBackingInt(self.key.first), self.value);
        }
    };

    /// Whether the selector `fast` tests an element by is one simple selector
    /// and the plan's one requirement is all of it.
    fn isAllOf(self: *const IndexPlan, fast: FastPath) bool {
        return self.len == 1 and self.requirements[0].exact and switch (fast) {
            .class, .attribute => true,
            else => false,
        };
    }

    const Read = enum { none, nothing, some };

    /// Reads the compound's requirements as ids: `.nothing` when one names a
    /// class, a name or a value no element has (nothing matches), `.none`
    /// when none applies.
    fn read(self: *IndexPlan, compound: *const CompoundSelector, matcher: *const Matcher, scope: *runtime.BrowserScope) Read {
        for (compound.simple_selectors) |*simple| {
            if (self.len == self.requirements.len) break;
            const requirement: Requirement = switch (simple.*) {
                .Class => |*class| blk: {
                    // No table: no element has a class.
                    const table = attribute_values.classTable(scope) orelse return .nothing;
                    // The class matcher's own operand (`by_bytes`: a name kept as
                    // bytes, which the index does not key).
                    const token = classOperand(.of(matcher), matcher.quirks, table, class);
                    if (token == by_bytes) continue;
                    if (token == .empty) return .nothing;
                    break :blk .{ .key = .class(token), .exact = true, .simple = simple };
                },
                .Attribute => |attribute| blk: {
                    if (attribute.namespace != .none) continue;
                    const cased = attribute.lower_name.ptr != attribute.name.ptr;
                    const names = namesOf(.of(matcher), attribute, scope);
                    const written = nameIn(names, false);
                    const lower = nameIn(names, true);
                    if (!cased or !matcher.html_document) {
                        // One name for every element.
                        const name = (if (cased and matcher.html_document) lower else written) orelse return .nothing;
                        if (exactValue(attribute, matcher)) |bytes| {
                            const value = valueIdOf(scope, bytes) orelse return .nothing;
                            break :blk .{ .key = .name(name, name), .value = value, .exact = true, .simple = simple };
                        }
                        break :blk .{ .key = .name(name, name), .exact = attribute.matcher == .Presence, .simple = simple };
                    }
                    // Lowercase for HTML elements, as written for the rest.
                    const first = lower orelse written orelse return .nothing;
                    break :blk .{ .key = .name(first, written orelse first), .simple = simple };
                },
                .PseudoClass => |*pseudo| {
                    const of = Narrowing.nthOf(pseudo) orelse continue;
                    if (self.read(of, matcher, scope) == .nothing) return .nothing;
                    continue;
                },
                else => continue,
            };
            self.add(requirement);
        }
        return if (self.len == 0) .none else .some;
    }

    /// Adds `requirement`; a second one with the same key keeps the one with
    /// an exact value. The simple selector stays the first's: an element with
    /// the second's value has the name the first asks for.
    fn add(self: *IndexPlan, requirement: Requirement) void {
        for (self.requirements[0..self.len]) |*held| {
            if (held.key != requirement.key) continue;
            if (held.value == attribute_values.ValueId.none) held.value = requirement.value;
            return;
        }
        self.requirements[self.len] = requirement;
        self.len += 1;
    }

    /// A made requirement's candidates, and which requirement's they are.
    const Found = struct {
        candidates: query_index.Candidates,
        key: query_index.Key,
        value: ?attribute_values.ValueId,
        /// The requirement's simple selector, when every one of the candidates
        /// matches it: it is not tested again (`Matcher.matchesFilteredBut`).
        known: ?*const SimpleSelector,
    };

    /// The smallest made requirement's candidates - after making, in one
    /// walk, every requirement paid for (the rest go to
    /// `asked`), and the list of the index's tag `tag` - or null when none
    /// is made. `own`: the key whose list the caller's own walk of the whole
    /// document finds; when that is the one to make, the caller collects it
    /// (`asked.collect`).
    fn candidates(self: *const IndexPlan, matcher: *const Matcher, index: *query_index.Index, tag: ?usize, own: ?query_index.Key, asked: *Asked) ?Found {
        const requirements = self.requirements[0..self.len];
        var lists: [query_index.max_keys]?[]const *NodeBase = undefined;
        var to_make: [query_index.max_keys]query_index.Key = undefined;
        var count: usize = 0;
        for (requirements, lists[0..requirements.len]) |requirement, *nodes| {
            nodes.* = null;
            switch (index.standing(requirement.key)) {
                .made => |list| nodes.* = list.items,
                .paid => {
                    to_make[count] = requirement.key;
                    count += 1;
                },
                .unpaid => asked.add(requirement.key),
            }
        }
        if (requirements.len == 1 and count == 1) if (own) |key| if (key == to_make[0]) {
            asked.collect = .{ .key = key };
            return null;
        };
        // Paid for, and the visits spent on other lists: they are asked for,
        // so this query's visits earn the next making.
        if (count > 0 and !index.affords()) {
            for (to_make[0..count]) |key| asked.add(key);
            count = 0;
        }
        // No memory: those stay paid for and the made ones are read.
        if ((count > 0 or tag != null) and index.affords()) {
            const listed = index.make(to_make[0..count], tag) catch 0;
            if (debug_checks) if (matcher.query_stats) |stats| {
                stats.listed += listed;
            };
            if (count > 0) for (requirements, lists[0..requirements.len]) |requirement, *nodes| switch (index.standing(requirement.key)) {
                .made => |list| nodes.* = list.items,
                .paid, .unpaid => {},
            };
        }
        var best: ?Found = null;
        for (requirements, lists[0..requirements.len]) |requirement, held| {
            const nodes = held orelse continue;
            const these: query_index.Candidates = if (requirement.value != attribute_values.ValueId.none)
                index.withValue(requirement.key, @fromBackingInt(requirement.key.first), requirement.value) orelse .{ .nodes = nodes }
            else
                .{ .nodes = nodes };
            if (best != null and these.count() >= best.?.candidates.count()) continue;
            const has_value = these.refs != null;
            best = .{
                .candidates = these,
                .key = requirement.key,
                .value = if (has_value) requirement.value else null,
                .known = if (requirement.exact and (has_value or requirement.value == attribute_values.ValueId.none)) requirement.simple else null,
            };
        }
        return best;
    }

    /// An exact value every element compares identically - so its value id
    /// names exactly the elements with it: no `i`, not one of HTML's
    /// case-insensitive values in an HTML document, and not the style
    /// attribute's (`namesStyle`).
    fn exactValue(attribute: *const AttributeSelector, matcher: *const Matcher) ?[]const u8 {
        if (namesStyle(attribute)) return null;
        const value = switch (attribute.matcher) {
            .Exact => |m| m.value,
            else => return null,
        };
        return switch (attribute.case) {
            .insensitive => null,
            .sensitive => value,
            .default => if (attribute.html_case_insensitive_value and matcher.html_document) null else value,
        };
    }

    fn valueIdOf(scope: *runtime.BrowserScope, value: []const u8) ?attribute_values.ValueId {
        if (value.len == 0) return .empty;
        const table = attribute_values.tableOf(scope) orelse return null;
        return table.findCounted(value);
    }

    /// Elements are about to be compared with the exact values: they are
    /// looked up once for a query, which asks for them again there
    /// (`AttributeOperands`). A query that a list answers never does.
    fn hand(self: *const IndexPlan, matcher: *const Matcher) void {
        const operands = matcher.attribute_operands orelse return;
        for (self.requirements[0..self.len]) |*requirement| if (requirement.value != attribute_values.ValueId.none) switch (requirement.simple.*) {
            // Its own value: one that asks for none, or for one in any case,
            // may have taken another's of the name (`add`).
            .Attribute => |attribute| if (exactValue(attribute, matcher) != null) operands.keep(attribute, requirement.value),
            else => {},
        };
    }
};

/// Whether `node` is a descendant of `ancestor` (not `ancestor` itself).
fn isDescendant(node: *NodeBase, ancestor: *NodeBase) bool {
    var at = node.parent_node;
    while (at) |parent| : (at = parent.parent_node) {
        if (parent == ancestor) return true;
    }
    return false;
}

// The general paths: a fresh parse, and every descendant of the scope
// walked. What the fast paths answer exactly as (tests/dom/
// perf2_query_fast_paths_test.zig compares them on the same inputs). Never in
// line: the buffer each parses into made every matches() and querySelector()
// a frame of more than a page, whose stack is probed at each call.

/// querySelector by the general path.
pub noinline fn querySelectorGeneral(scope: *runtime.Instance, selectors: []const u8) Error!?*runtime.Instance {
    const scope_node = instance_bridge.getNodeBase(scope) orelse return null;
    // DOM "scope-match a selectors string" steps 1-2. The parsed selector
    // lives for this call only: parse it on the stack while it fits.
    var parse_memory_buffer: [parse_stack_bytes]u8 = undefined;
    var parse_memory: std.heap.BufferFirstAllocator = .init(&parse_memory_buffer, scope.ctx.getAllocator());
    var list = try parse(parse_memory.allocator(), selectors);
    defer list.deinit();
    var nth_cache = NthIndexCache{ .allocator = scope.ctx.getAllocator() };
    defer nth_cache.deinit();
    var matcher = Matcher.initForQuery(scope_node, scope);
    matcher.nth_cache = &nth_cache;
    const fast = FastPath.of(&list);
    var walk = Walk.init(scope_node);
    while (walk.next()) |node| {
        if (matcher.matchesForQuery(node, &list, fast)) return instanceOf(node);
    }
    return null;
}

/// querySelectorAll by the general path.
pub noinline fn querySelectorAllGeneral(allocator: std.mem.Allocator, scope: *runtime.Instance, selectors: []const u8, out: *std.ArrayList(*NodeBase)) Error!void {
    const scope_node = instance_bridge.getNodeBase(scope) orelse return;
    var parse_memory_buffer: [parse_stack_bytes]u8 = undefined;
    var parse_memory: std.heap.BufferFirstAllocator = .init(&parse_memory_buffer, scope.ctx.getAllocator());
    var list = try parse(parse_memory.allocator(), selectors);
    defer list.deinit();
    var nth_cache = NthIndexCache{ .allocator = allocator };
    defer nth_cache.deinit();
    var matcher = Matcher.initForQuery(scope_node, scope);
    matcher.nth_cache = &nth_cache;
    const fast = FastPath.of(&list);
    var walk = Walk.init(scope_node);
    while (walk.next()) |node| {
        if (matcher.matchesForQuery(node, &list, fast)) try out.append(allocator, node);
    }
}

/// matches() by the general path.
pub noinline fn matchesGeneral(element: *runtime.Instance, selectors: []const u8) Error!bool {
    // Steps 1-2: parse, or throw a SyntaxError.
    var parse_memory_buffer: [parse_stack_bytes]u8 = undefined;
    var parse_memory: std.heap.BufferFirstAllocator = .init(&parse_memory_buffer, element.ctx.getAllocator());
    var list = try parse(parse_memory.allocator(), selectors);
    defer list.deinit();
    const node = instance_bridge.getNodeBase(element) orelse return false;
    if (node.node_type != ELEMENT_NODE) return false;
    // Step 3: match against this, with scoping root this.
    const matcher = Matcher.initForQuery(node, element);
    return matcher.matchesList(.{ .node = node }, &list);
}

/// closest() by the general path.
pub noinline fn closestGeneral(element: *runtime.Instance, selectors: []const u8) Error!?*runtime.Instance {
    const node = instance_bridge.getNodeBase(element) orelse {
        // No node to walk from; the selector's SyntaxError all the same.
        var list = try parse(element.ctx.getAllocator(), selectors);
        list.deinit();
        return null;
    };
    const found = try closestByMatcher(node, element, selectors) orelse return null;
    return instanceOf(found);
}

/// `closestGeneral` from `element`'s node.
noinline fn closestByMatcher(node: *NodeBase, element: *runtime.Instance, selectors: []const u8) Error!?*NodeBase {
    var parse_memory_buffer: [parse_stack_bytes]u8 = undefined;
    var parse_memory: std.heap.BufferFirstAllocator = .init(&parse_memory_buffer, element.ctx.getAllocator());
    var list = try parse(parse_memory.allocator(), selectors);
    defer list.deinit();
    const matcher = Matcher.initForQuery(node, element);
    // Steps 3-4: "this's inclusive ancestors that are elements, in reverse
    // tree order".
    var current: ?*NodeBase = node;
    while (current) |candidate| : (current = candidate.parent_node) {
        if (candidate.node_type != ELEMENT_NODE) continue;
        if (matcher.matchesList(.{ .node = candidate }, &list)) return candidate;
    }
    return null;
}

/// The stack the entry points parse a selector into before falling back to
/// the realm's allocator: a typical selector list's tree fits, so a query
/// allocates nothing to parse (every call parses; WebKit, Blink and Gecko
/// cache the parse per document instead).
const parse_stack_bytes = 8192;

// ============================================================================
// The style engine's matching (src/dom/style/)
// ============================================================================

/// What a style match read beyond the DOM tree: document singleton states
/// (focus, hover, active, target), matching Blink's Element AffectedBy*
/// flags so moving focus/hover/active/target only invalidates elements whose
/// matching actually consulted that singleton (or whose own focus flipped).
/// Per-element dynamic states (form controls, dialog/popover, custom
/// elements, media) invalidate via dom.style.dynamicStateChanged /
/// observeTopLayer rather than marking styles volatile.
pub const StateReads = struct {
    @"volatile": bool = false,
    /// How many compounds left of a combinator (or arguments matched against
    /// other elements) the match is inside: a :has() evaluated there makes a
    /// non-subject anchor (`recordHas`; Blink's SelectorChecker
    /// in_rightmost_compound).
    non_subject: u16 = 0,
    any_focus: bool = false,
    any_hover: bool = false,
    any_active: bool = false,
    any_target: bool = false,
    /// Debug builds (lane sel667, GitHub #667, [ruling sel667-9] R3-4): the
    /// complex selectors whose combinators the match walked in the easy loop
    /// (`Matcher.matchCombinatorsEasy`); void in every other build.
    easy_chains: if (debug_checks) usize else void = if (debug_checks) 0 else {},
    /// Lane sel667 (GitHub #667, [ruling sel667-23]): the match read more
    /// than the names, classes, IDs, attributes and link states of the
    /// element and its ancestors - its path (style/match_sharing.zig). An
    /// allowlist: every pseudo-class sets it but the few
    /// `recordPseudoClassRead` names, and every sibling combinator does.
    beyond_path: bool = false,
    /// Debug builds: the structure and :has() marks the match set that were
    /// not set before (`recordStructure`, `recordHas`, `recordHostHas`).
    new_marks: if (debug_checks) usize else void = if (debug_checks) 0 else {},
    /// Debug builds: the match checks a style that another way gave. It leaves no
    /// mark: a read that only it makes - of a rule that the ancestor filter had
    /// rejected - would have an invalidation reach there what it does not in a
    /// release build (GitHub #1043).
    checks: if (debug_checks) bool else void = if (debug_checks) false else {},
    /// The element whose language a :lang() asked for last outside every
    /// extent (`Languages` is an extent's), and that: the next rule asks it
    /// of the same element (GitHub #1088).
    language_of: ?*const NodeBase = null,
    language: []const u8 = "",
    /// The link that the match takes for visited: a picture's own (visited_links.zig), which
    /// keeps nothing of it. Null in every other match: to script all links are unvisited.
    visited: ?*const NodeBase = null,

    /// For a part of a match whose reads are kept apart from `outer`'s.
    fn within(outer: *const StateReads) StateReads {
        return .{ .non_subject = outer.non_subject, .checks = outer.checks };
    }
};

/// Set a mark a style match leaves for the invalidation, counting a new one
/// in Debug builds.
inline fn mark(reads: *StateReads, flag: anytype) void {
    if (debug_checks) {
        if (reads.checks) return;
        if (!flag.*) reads.new_marks += 1;
    }
    flag.* = true;
}

/// The languages of the elements that a walk of a tree is under, of the one
/// it asked for last and of those above it, in an extent in which none
/// changes (`HasCache.languages`; GitHub #1088). An element's language is its
/// parent's where it gives none (HTML 3.2.6.2), so a walk that asks a page's
/// elements in tree order looks through each for its own and at no other. So
/// does a rule about what is around them, `:lang(ko) *`, which asks each
/// element above each (GitHub #2262).
///
/// WebKit keeps no walk: it marks each element whose language is that of the
/// document's root, and keeps the language of any other in its rare data
/// (Element::updateEffectiveLangState), as elements are put in, taken out and
/// given a language. Blink and Gecko walk up from the element each time
/// (Element::ComputeInheritedLanguage, nsIContent::GetLang).
pub const Languages = struct {
    /// Each the language parent of the next: the nearest ones, where there are more.
    elements: [most]*NodeBase = undefined,
    of_each: [most][]const u8 = undefined,
    len: usize = 0,

    const most = 64;

    fn of(self: *Languages, element: *NodeBase) []const u8 {
        if (self.placeOf(element)) |place| return self.of_each[place];
        const parent = languageParent(element);
        if (parent) |above| if (self.placeOf(above)) |place| if (place + 1 < most) {
            self.len = place + 1;
            self.keep(element);
            return self.of_each[place + 1];
        };
        // (One above so many that they are not all here: what is below it is asked for next.)
        if (self.len == most and isAround(element, self.elements[0])) return languageOf(element);
        self.fill(element);
        return self.of_each[self.len - 1];
    }

    fn placeOf(self: *const Languages, element: *const NodeBase) ?usize {
        var i = self.len;
        while (i > 0) {
            i -= 1;
            if (self.elements[i] == element) return i;
        }
        return null;
    }

    fn isAround(element: *const NodeBase, inner: *const NodeBase) bool {
        var current = languageParent(inner);
        while (current) |node| : (current = languageParent(node)) if (node == element) return true;
        return false;
    }

    /// `element` and those above it, from the outermost on.
    fn fill(self: *Languages, element: *NodeBase) void {
        var depth: usize = 1;
        var top = element;
        while (languageParent(top)) |above| : (top = above) depth += 1;
        const skipped = depth - @min(depth, most);
        var current: ?*NodeBase = element;
        var i = depth - skipped;
        while (i > 0) : (current = languageParent(current.?)) {
            i -= 1;
            self.elements[i] = current.?;
        }
        self.len = 0;
        const language = if (current) |above| languageOf(above) else documentLanguage(element);
        for (self.elements[0 .. depth - skipped]) |one| {
            const before = if (self.len == 0) language else self.of_each[self.len - 1];
            self.of_each[self.len] = ownOf(one) orelse before;
            self.len += 1;
        }
    }

    /// `element`, in the last one.
    fn keep(self: *Languages, element: *NodeBase) void {
        self.elements[self.len] = element;
        self.of_each[self.len] = ownOf(element) orelse self.of_each[self.len - 1];
        self.len += 1;
    }

    fn ownOf(element: *NodeBase) ?[]const u8 {
        return ownLanguage(dataOf(element) orelse return null);
    }
};

/// States that few elements are in, of those that a subject compound requires
/// by a pseudo-class of its own: `a.x:hover`, not `a:not(:hover)`
/// (`StyleMatcher.isIn`).
pub const OwnStates = packed struct(u8) {
    hover: bool = false,
    active: bool = false,
    visited: bool = false,
    _: u5 = 0,

    pub fn of(compound: *const CompoundSelector) OwnStates {
        var states: OwnStates = .{};
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .PseudoClass => |*pseudo| switch (pseudo.kind) {
                .Hover => states.hover = true,
                .Active => states.active = true,
                .Visited => states.visited = true,
                else => {},
            },
            else => {},
        };
        return states;
    }
};

/// The :has() results of one extent in which no element's tree, attributes
/// or states can change (GitHub #622): a document's style update and every
/// TreeStyleReader scope open on it (a layout pass, a whole-tree read).
/// Owned by the document's style engine (StyleEngine.Rare), opened and
/// closed by those extents - nested ones share it - and reached by the
/// style matching of each read in it (`StyleMatcher.init`).
///
/// An entry is one :has() argument evaluated on one anchor: the anchor, the
/// argument's list (its address: a list is one :has() of one parsed rule)
/// and the scoping root it was matched under, with the result and the
/// singleton states the walk read (`Value`). Blink keeps a :has() result per
/// argument and element for one style recalc (CheckPseudoHasCacheScope,
/// core/css/check_pseudo_has_cache_scope.h, made in StyleEngine::RecalcStyle
/// and per SelectorQuery; keyed by the argument's text), WebKit per element
/// and argument selector for one TreeResolver pass
/// (Style::SelectorMatchingState's HasPseudoClassMatch, keyed by
/// `std::pair<const Element*, const CSSSelector*>`), Stylo per element and
/// selector for one traversal (selectors/relative_selector/cache.rs) - read
/// at chromium e43e6e2a3a4e, WebKit c8207e22cdd5 and servo/stylo
/// c8875e6aa6cd for the design. The key is the address, as WebKit's and
/// Stylo's: no argument text is built or hashed per lookup, and two rules
/// with equal arguments walk once each per anchor - bounded by the rules,
/// not by the elements they style. Memoizing each existential predicate
/// per (node, subexpression) is what bounds XPath evaluation to
/// O(|D|·|Q|) (Gottlob, Koch, Pichler, "Efficient Algorithms for
/// Processing XPath Queries", VLDB 2002).
///
/// The outermost close empties it: no result outlives its extent, so a
/// change between two updates never meets one. Inside an extent nothing
/// can move what a result read (no script runs; the reader asserts the tree
/// version, the generation and the slot version); a read whose DOM tree
/// version or style generation differs from its entries' empties it first
/// (`forRead`), as a TreeStyleReader prepares again.
pub const HasCache = struct {
    /// The extents open on it: the outermost close empties it.
    opens: u32 = 0,
    /// It is one match's own, made outside of every extent or for a picture's visited link (`Matcher.matchesParent`).
    of_one_match: bool = false,
    /// Its owner's allocator, for a table past `inline_slots`.
    allocator: ?std.mem.Allocator = null,
    /// The entries: open addressing, linear probing, at most half full. In
    /// place until they outgrow `inline_slots` (an extent that walks a few
    /// anchors' arguments allocates nothing), then in `heap_slots`, four
    /// times larger at each growth. A style extent's table is freed at its
    /// outermost close; a document's query table is kept for the next query
    /// up to `retained_slots`. A table of its own, not std's HashMap: on an
    /// extent where every evaluation misses (250 cards, each title asking
    /// its own card) std's growth and probing cost 781 instructions a miss,
    /// against a walk of the card's twelve elements (lane has1's qsanth
    /// micro case, branch stacks on linux-2).
    inline_slots: [inline_capacity]Slot = @splat(.{}),
    heap_slots: []Slot = &.{},
    count: u32 = 0,
    /// The extent the entries belong to: a slot holds an entry only while
    /// its own epoch is this one, so emptying the table is one increment,
    /// never a fill of its slots (GitHub #636: a query restarts the table
    /// its document keeps). From 1: a zeroed slot is empty.
    epoch: u32 = 1,
    /// The slot `find` last answered from or `fill` last filled: the
    /// one-slot most-recent check in front of the probe.
    recent: usize = 0,
    /// 64 less the bits of the table's length: the hash's top bits are the
    /// probe's start (`home`). Set when the table changes, not per probe.
    shift: u6 = shiftFor(inline_capacity),
    /// The DOM tree version and style generation of the read its entries
    /// were made for (`forRead`).
    dom_version: u64 = 0,
    generation: u64 = 0,
    /// The languages that the extent's walk is under; gone with the entries.
    languages: Languages = .{},
    /// The places in long lists that the extent's walk has come to; gone with the entries.
    places: Places = .{},
    /// The reads that found those moved under entries and emptied them:
    /// never expected inside an extent.
    resets: u32 = 0,
    /// Debug builds, read by tests (tests/html/has1_cache_test.zig): the
    /// :has() arguments matching walked while the cache was open, and the
    /// evaluations the cache answered instead.
    evaluations: usize = 0,
    hits: usize = 0,
    /// Debug builds, read by tests (tests/html/has2_query_cache_test.zig):
    /// the heap tables this cache allocated, the answers its most-recent
    /// check gave without a probe, and the times its epoch wrapped.
    allocations: usize = 0,
    recent_hits: usize = 0,
    wraps: usize = 0,

    pub const inline_capacity = 16;

    /// The heap table a document's query table keeps for the next query
    /// ([ruling has2-4]): 1,024 slots, 32 KB. A query of up to 512 anchors
    /// (the table at most half full) grows into it once, on its document's
    /// first such query, and every later one allocates and fills nothing -
    /// per query, the allocation, ReleaseSafe's 0xaa fills on alloc and free
    /// and the zeroing of the grown tables cost about 290 instructions an
    /// anchor when every anchor was new (lane has2's qsaanc micro case,
    /// GitHub #636). A larger table is freed at the query's end.
    pub const retained_slots = 1024;

    /// One :has() of one rule, evaluated on `anchor` - with `scope` the
    /// scoping root :scope matches (Matcher.scope, `scoped` inside an
    /// @scope rule) and `featureless` for the shadow host seen from its own
    /// tree (`:host:has()`). Nothing else of the matcher reaches an
    /// argument: no pseudo-element and no :has() is valid inside :has()
    /// (selector/parser.zig `real`, `in_has`).
    pub const Key = struct {
        anchor: *const NodeBase,
        list: *const SelectorList,
        scope: *const NodeBase,
        flags: Flags,

        pub const Flags = packed struct(u8) {
            scoped: bool,
            featureless: bool,
            /// Of a list that `&` stands for alone (`Matcher.matchesParent`): it is asked of another element than the one that the rule is for, and by a
            /// match that leaves no mark (`StateReads.non_subject`, `checks`).
            non_subject: bool = false,
            checks: bool = false,
            /// Of such a list too: by a match that says which values it read that are not the path's (`Matcher.mentions`), for the other elements of the path. Another one
            /// does not say it, and of its answer nobody would know (GitHub #2688).
            says_values: bool = false,
            _: u3 = 0,
        };
    };

    /// The result, and what the walk read that a style's validity depends
    /// on (StateReads): every later match of the extent reads it too.
    pub const Value = packed struct(u8) {
        matched: bool,
        @"volatile": bool = false,
        any_focus: bool = false,
        any_hover: bool = false,
        any_active: bool = false,
        any_target: bool = false,
        beyond_path: bool = false,
        _: u1 = 0,

        fn of(matched: bool, reads: StateReads) Value {
            return .{
                .matched = matched,
                .beyond_path = reads.beyond_path,
                .@"volatile" = reads.@"volatile",
                .any_focus = reads.any_focus,
                .any_hover = reads.any_hover,
                .any_active = reads.any_active,
                .any_target = reads.any_target,
            };
        }

        /// A match that takes this result reads what its walk read.
        fn giveTo(self: Value, reads: *StateReads) void {
            if (self.@"volatile") reads.@"volatile" = true;
            if (self.any_focus) reads.any_focus = true;
            if (self.any_hover) reads.any_hover = true;
            if (self.any_active) reads.any_active = true;
            if (self.any_target) reads.any_target = true;
            if (self.beyond_path) reads.beyond_path = true;
        }
    };

    /// One entry of the table: empty unless its epoch is the cache's. 32
    /// bytes: the epoch sits in what was the padding.
    const Slot = struct {
        anchor: ?*const NodeBase = null,
        list: ?*const SelectorList = null,
        scope: ?*const NodeBase = null,
        flags: u8 = 0,
        value: u8 = 0,
        epoch: u32 = 0,

        fn holds(self: *const Slot, key: Key, epoch: u32) bool {
            return self.anchor == key.anchor and self.list == key.list and self.scope == key.scope and
                self.flags == @as(u8, @bitCast(key.flags)) and self.epoch == epoch;
        }
    };

    /// `find`'s answer: the kept value, or the empty slot `key` goes in.
    pub const Found = union(enum) {
        hit: Value,
        free: usize,
    };

    /// An extent begins: its style reads match with this cache. `allocator`
    /// is its owner's, the same at every open.
    pub fn open(self: *HasCache, allocator: std.mem.Allocator) void {
        self.allocator = allocator;
        self.opens += 1;
    }

    /// The extent `open` began ends; the outermost one empties the cache.
    pub fn close(self: *HasCache) void {
        invariant.assert(self.opens != 0, @src());
        self.opens -= 1;
        if (self.opens == 0) self.drop();
    }

    /// A DOM query begins on its document's table (QueryHas): every entry
    /// of the query before it is gone - nothing crosses from one query to
    /// the next, whatever changed between them - and nothing is allocated
    /// or filled. A query runs no script, so no query begins inside another
    /// (Debug checks it).
    pub fn beginQuery(self: *HasCache) void {
        if (debug_checks) invariant.assert(self.opens == 0, @src());
        self.opens = 1;
        self.advance();
    }

    /// The query `beginQuery` began ends: its table is kept for the next
    /// one, up to `retained_slots`.
    pub fn endQuery(self: *HasCache) void {
        if (debug_checks) invariant.assert(self.opens == 1, @src());
        self.opens = 0;
        if (self.heap_slots.len > retained_slots) self.freeHeap();
    }

    pub fn deinit(self: *HasCache) void {
        self.freeHeap();
        self.* = .{};
    }

    /// Every entry gone, and the heap table's memory.
    fn drop(self: *HasCache) void {
        self.freeHeap();
        self.advance();
    }

    /// Every entry gone: the next epoch. Past the last one, every slot is
    /// zeroed once and the epochs start again.
    fn advance(self: *HasCache) void {
        self.count = 0;
        self.recent = 0;
        self.languages.len = 0;
        self.places.len = 0;
        if (self.epoch == std.math.maxInt(u32)) {
            @memset(&self.inline_slots, .{});
            if (self.heap_slots.len != 0) @memset(std.mem.sliceAsBytes(self.heap_slots), 0);
            self.epoch = 1;
            if (debug_checks) self.wraps += 1;
            return;
        }
        self.epoch += 1;
    }

    fn freeHeap(self: *HasCache) void {
        if (self.heap_slots.len == 0) return;
        if (self.allocator) |allocator| freeSlots(allocator, self.heap_slots);
        self.heap_slots = &.{};
        // `recent` may name a slot of the freed table.
        self.recent = 0;
        self.shift = shiftFor(inline_capacity);
    }

    /// The cache for one style read while an extent is open, the read's
    /// inputs its DOM tree version and its style generation; null outside
    /// every extent. Inputs other than its entries' empty it first.
    pub fn forRead(self: *HasCache, dom_version: u64, generation: u64) ?*HasCache {
        if (self.opens == 0) return null;
        if (self.dom_version != dom_version or self.generation != generation) {
            if (self.count != 0) {
                self.resets += 1;
                self.drop();
            }
            self.languages.len = 0;
            self.places.len = 0;
            self.dom_version = dom_version;
            self.generation = generation;
        }
        return self;
    }

    fn table(self: *HasCache) []Slot {
        return if (self.heap_slots.len != 0) self.heap_slots else &self.inline_slots;
    }

    /// `shift` for a table of `len` slots, a power of two.
    fn shiftFor(len: usize) u6 {
        return @intCast(@as(u7, 64) - @as(u7, std.math.log2_int(usize, len)));
    }

    /// Where `key` starts its probe in a table whose `shift` is given: the
    /// anchor's and the list's addresses mixed and multiplied once, the top
    /// bits taken (Fibonacci hashing; one multiply, [ruling has2-8]).
    inline fn home(key: Key, shift: u6) usize {
        const a: u64 = @intFromPtr(key.anchor);
        const l: u64 = @intFromPtr(key.list);
        return @intCast(((a ^ (l >> 4)) *% 0x9E3779B97F4A7C15) >> shift);
    }

    /// The kept result of `key`'s walk in this extent, or the slot to keep
    /// it in (`fill`). The slot answered last is asked first: #622's
    /// commonest reuse is one anchor asked by every candidate under it in a
    /// row (`.section:has(.flag) .title`), which then costs no hash and no
    /// probe. Measured on and off in one console ([ruling has2-6]; lane
    /// has2, linux-1, instructions a query): that query 356.3 K -> 349.2 K
    /// (-2.0%); every anchor new, `.card:has(.badge) .title` +0.09% and
    /// `.card:nth-child(2 of :has(.nope)) .title` +0.13% (about 6 an
    /// anchor), query.qsa-has-ancestor's selector +0.04%. Inline, as
    /// `fill`: a call each, with the answer through memory, read about 100
    /// instructions an anchor on a query whose anchors were all new
    /// ([ruling has2-8]; lane has2's qsaanc, branch stacks on linux-2).
    pub inline fn find(self: *HasCache, key: Key) Found {
        const slots = self.table();
        const epoch = self.epoch;
        const recent = &slots[self.recent];
        if (recent.holds(key, epoch)) {
            if (debug_checks) self.recent_hits += 1;
            return .{ .hit = @bitCast(recent.value) };
        }
        const mask = slots.len - 1;
        var i = home(key, self.shift);
        while (true) : (i = (i + 1) & mask) {
            const slot = &slots[i];
            if (slot.epoch != epoch) return .{ .free = i };
            if (slot.holds(key, epoch)) {
                self.recent = i;
                return .{ .hit = @bitCast(slot.value) };
            }
        }
    }

    /// The result of `key`'s walk in this extent, if one was kept.
    pub fn get(self: *HasCache, key: Key) ?Value {
        return switch (self.find(key)) {
            .hit => |value| value,
            .free => null,
        };
    }

    /// Keep `key`'s result in the slot `find` gave (no entry made since).
    /// Inline; the growth out of line (`fillGrowing`), once a growth.
    pub inline fn fill(self: *HasCache, free: usize, key: Key, value: Value) void {
        const slots = self.table();
        // `count` stays at most half of a table's length: no overflow.
        if ((@as(usize, self.count) +% 1) *% 2 > slots.len) return self.fillGrowing(key, value);
        slots[free] = slotOf(key, value, self.epoch);
        self.recent = free;
        self.count +%= 1;
    }

    /// `fill` after a walk, before which the cache had `kept` entries. The walk of a :has() keeps none of another, which is not valid inside it, so `free`
    /// is still the key's slot; but it may have kept answers of `Matcher.matchesParent`.
    fn fillAfter(self: *HasCache, kept: u32, free: usize, key: Key, value: Value) callconv(hot) void {
        if (self.count == kept) self.fill(free, key, value) else self.put(key, value);
    }

    /// `fill` past half the table: a table four times as large, then the
    /// entry. Out of memory to grow, it is not kept: the next match walks
    /// the argument again.
    noinline fn fillGrowing(self: *HasCache, key: Key, value: Value) void {
        self.grow() catch return;
        self.recent = place(self.table(), self.shift, key, value, self.epoch);
        self.count +%= 1;
    }

    /// `find` then `fill`: keep `key`'s result, replacing a kept one.
    pub fn put(self: *HasCache, key: Key, value: Value) void {
        switch (self.find(key)) {
            // A hit leaves `recent` at its slot.
            .hit => self.table()[self.recent].value = @bitCast(value),
            .free => |free| self.fill(free, key, value),
        }
    }

    fn slotOf(key: Key, value: Value, epoch: u32) Slot {
        return .{ .anchor = key.anchor, .list = key.list, .scope = key.scope, .flags = @bitCast(key.flags), .value = @bitCast(value), .epoch = epoch };
    }

    /// `key` into the first empty slot of its probe (`key` is not there);
    /// that slot's index.
    fn place(slots: []Slot, shift: u6, key: Key, value: Value, epoch: u32) usize {
        const mask = slots.len - 1;
        var i = home(key, shift);
        while (slots[i].epoch == epoch) i = (i + 1) & mask;
        slots[i] = slotOf(key, value, epoch);
        return i;
    }

    /// A table four times as large, the entries moved into it.
    fn grow(self: *HasCache) error{OutOfMemory}!void {
        const allocator = self.allocator orelse return error.OutOfMemory;
        const old = self.table();
        const bigger = try allocSlots(allocator, old.len * 4);
        const shift = shiftFor(bigger.len);
        if (debug_checks) self.allocations += 1;
        // Every slot empty (an epoch of 0 is no epoch's): one fill of
        // bytes, not a store per field.
        @memset(std.mem.sliceAsBytes(bigger), 0);
        for (old) |*slot| {
            if (slot.epoch != self.epoch) continue;
            const anchor = slot.anchor orelse continue;
            const list = slot.list orelse continue;
            const scope = slot.scope orelse continue;
            _ = place(bigger, shift, .{ .anchor = anchor, .list = list, .scope = scope, .flags = @bitCast(slot.flags) }, @bitCast(slot.value), self.epoch);
        }
        if (self.heap_slots.len != 0) freeSlots(allocator, self.heap_slots);
        self.heap_slots = bigger;
        self.shift = shift;
    }

    /// A heap table of `len` slots, unwritten: std's `alloc` and `free`
    /// write 0xaa over every byte in a safe build (Allocator.zig's
    /// `@memset(..., undefined)`), and `grow` zeroes the table anyway - two
    /// more passes over a 32 KB table (lane has2: memset read 36.5 K
    /// instructions a query against 11.5 K before #622 on qsaanc). As
    /// attribute_values.zig's ClassNames blocks.
    fn allocSlots(allocator: std.mem.Allocator, len: usize) error{OutOfMemory}![]Slot {
        const memory = allocator.rawAlloc(len * @sizeOf(Slot), .of(Slot), @returnAddress()) orelse return error.OutOfMemory;
        const slots: [*]Slot = @ptrCast(@alignCast(memory));
        return slots[0..len];
    }

    fn freeSlots(allocator: std.mem.Allocator, slots: []Slot) void {
        allocator.rawFree(std.mem.sliceAsBytes(slots), .of(Slot), @returnAddress());
    }
};

/// What a style match's pseudo-class `kind` on `node` read beyond the
/// element itself. Out of line: a query passes no StateReads, and its
/// matching loop keeps the code it had (tests/perf's dom.query-selector-all).
noinline fn recordPseudoClassRead(reads: *StateReads, node: *NodeBase, kind: PseudoClassKind) void {
    switch (kind) {
        // Decided by the path alone (match_sharing.zig): the document
        // element is the one whose parent is the document; a link is an
        // element whose name and attributes make it one; a language is what
        // the `lang` attributes of the element and of those above it say, or
        // the document's (in a shadow tree it may be the host's: `matchesLang`);
        // the logical combinations record what their
        // arguments read. Nothing here leaves a mark.
        // The level of a heading is what its name says, and the headingoffset
        // and headingreset attributes on it and above it, which its path has
        // (in a shadow tree, those above its host too: `matchesHeading`).
        .Root, .Is, .Where, .Not, .Link, .AnyLink, .Lang, .Heading, .InternalInHtmlDocument => return,
        // Matches nothing, but where DevTools forces it on an element.
        .Visited => {
            reads.beyond_path = reads.beyond_path or inspector_probes.active();
            return;
        },
        // An element that is in no body or cell is none of these, whatever is beside it: so its
        // parent's name says, which is of the path.
        .InternalFirstInBodyOrCell => if (margin_quirks.holderOf(node) == .other) return else {
            reads.beyond_path = true;
        },
        .InternalLastInCell => if (margin_quirks.holderOf(node) != .cell) return else {
            reads.beyond_path = true;
        },
        else => reads.beyond_path = true,
    }
    switch (kind) {
        .Focus, .FocusWithin, .FocusVisible => reads.any_focus = true,
        .Hover => reads.any_hover = true,
        .Active => reads.any_active = true,
        .Target => reads.any_target = true,
        // The tree reads (Blink's SelectorChecker::CheckPseudoClass:
        // SetChildrenAffectedByFirstChildRules and the rest on the parent,
        // SetStyleAffectedByEmpty on the element).
        .FirstChild => recordStructure(reads, node, .first_child),
        .LastChild => recordStructure(reads, node, .last_child),
        .OnlyChild => {
            recordStructure(reads, node, .first_child);
            recordStructure(reads, node, .last_child);
        },
        .FirstOfType, .NthChild, .NthOfType => recordStructure(reads, node, .forward),
        .LastOfType, .NthLastChild, .NthLastOfType => recordStructure(reads, node, .backward),
        .OnlyOfType => {
            recordStructure(reads, node, .forward);
            recordStructure(reads, node, .backward);
        },
        .Empty => recordStructure(reads, node, .empty),
        .InternalFirstInBodyOrCell, .InternalLastInCell => recordStructure(reads, node, .edge_nodes),
        .InternalBlank => recordStructure(reads, node, .blank),
        .Has => |list| recordHas(reads, node, list, reads.non_subject != 0),
        else => {},
    }
}

/// A style match evaluated `node`'s :has(`list`): `node` is a :has()
/// anchor, and, for an argument that starts with `+` or `~`, its parent's
/// children's earlier siblings are where a change looks for anchors (Blink's
/// SelectorChecker::CheckPseudoHas: SetAffectedBySubjectHas or
/// SetAffectedByNonSubjectHas on the anchor, SiblingsAffectedByHas flags on
/// the siblings; WebKit's affectedByHasWith*SiblingRelationship on the
/// parent). A shadow root's children's parent flag is kept on its host. An
/// element with no style state records nothing: the invalidation's walk
/// (invalidation.walkHasAnchors) passes over it - one whose state could not
/// be made here caches no style either, and its parent, styled before it,
/// has a state to take the sibling flag.
noinline fn recordHas(reads: *StateReads, node: *NodeBase, list: *const SelectorList, non_subject: bool) void {
    if (node.node_type != ELEMENT_NODE) return;
    const element = instanceOf(node) orelse return;
    const state = element_style.of(element) orelse return;
    if (non_subject) mark(reads, &state.structure.has_non_subject_anchor) else mark(reads, &state.structure.has_anchor);
    for (list.selectors) |*relative| switch (relative.initial_combinator orelse .Descendant) {
        .NextSibling, .SubsequentSibling => {
            const parent = node.parent_node orelse return;
            const holder = if (parent.node_type == ELEMENT_NODE) parent else if (isShadowRoot(parent)) hostOf(parent) orelse return else return;
            const holder_element = instanceOf(holder) orelse return;
            const holder_state = element_style.of(holder_element) orelse return;
            mark(reads, &holder_state.structure.sibling_has_anchors);
            return;
        },
        .Descendant, .Child => {},
    };
}

/// A featureless shadow host's :host:has() (matchesHostHas), whose
/// arguments read the host's shadow tree: the host is its anchor - taken as
/// both kinds, as the compound's position is not followed here. (That it is a
/// read beyond the path, `matchesFeaturelessCompound` noted.)
noinline fn recordHostHas(reads: *StateReads, host: *NodeBase) void {
    if (host.node_type != ELEMENT_NODE) return;
    const element = instanceOf(host) orelse return;
    const state = element_style.of(element) orelse return;
    mark(reads, &state.structure.has_anchor);
    mark(reads, &state.structure.has_non_subject_anchor);
}

/// A style match's sibling combinator from `subject` (`matchCombinators`).
noinline fn recordAdjacent(reads: *StateReads, subject: Subject, combinator: Combinator) void {
    switch (combinator) {
        .NextSibling, .SubsequentSibling => reads.beyond_path = true,
        .Child, .Descendant => {},
    }
    if (subject.featureless) return;
    switch (combinator) {
        .NextSibling => recordStructure(reads, subject.node, .direct_adjacent),
        .SubsequentSibling => recordStructure(reads, subject.node, .indirect_adjacent),
        .Child, .Descendant => {},
    }
}

/// A read of the tree's structure by a style match (element_style.
/// ElementStyle.Structure).
const StructureRead = enum { first_child, last_child, forward, backward, direct_adjacent, indirect_adjacent, empty, edge_nodes, blank };

/// Record on `node`'s parent - or, for :empty, on `node` - that a style
/// match read its children's structure, as Blink's SelectorChecker sets its
/// dynamic restyle flags during style matching only (a query passes no
/// StateReads, and records nothing). A parent with no style state gets one;
/// when none can be made the flag is lost, and the child-list invalidation
/// leaves every change under an element with no style state to the whole
/// document (invalidation.childListChanged).
noinline fn recordStructure(reads: *StateReads, node: *NodeBase, read: StructureRead) void {
    const target = if (read == .empty or read == .blank) node else node.parent_node orelse return;
    // A Document's or a shadow root's children: the invalidation never
    // handles changes there.
    if (target.node_type != ELEMENT_NODE) return;
    const element = instanceOf(target) orelse return;
    const state = element_style.of(element) orelse return;
    switch (read) {
        .first_child => mark(reads, &state.structure.first_child),
        .last_child => mark(reads, &state.structure.last_child),
        .forward => mark(reads, &state.structure.forward),
        .backward => mark(reads, &state.structure.backward),
        .direct_adjacent => mark(reads, &state.structure.direct_adjacent),
        .indirect_adjacent => mark(reads, &state.structure.indirect_adjacent),
        .empty => mark(reads, &state.structure.empty),
        .edge_nodes => mark(reads, &state.structure.edge_nodes),
        .blank => mark(reads, &state.structure.blank),
    }
}

/// Matching a style rule's selectors against one element (Selectors 4 17.3
/// "match a selector against an element", with no scoping root: `:scope`
/// is the root element, as for a style sheet's rules).
pub const StyleMatcher = struct {
    matcher: Matcher,
    /// Of the element whose rules are matched: the states that it was asked
    /// for, and those that it is in (`isIn`).
    asked: OwnStates = .{},
    in_states: OwnStates = .{},

    /// For `element`, in the tree it is in - its document, or the shadow
    /// tree it is in (whose host is featureless to it, CSS Scoping 3.1.1).
    /// `has_cache`: the read's :has() results (`HasCache.forRead`), null
    /// outside a style update or a reader scope.
    pub fn init(element: *runtime.Instance, reads: *StateReads, has_cache: ?*HasCache) ?StyleMatcher {
        const node = instance_bridge.getNodeBase(element) orelse return null;
        var root = node;
        while (root.parent_node) |parent| root = parent;
        return .in(root, reads, has_cache);
    }

    /// `init` for an element of the tree of `root`, which the caller has
    /// found: the way up to it is a step for each level of the page.
    pub fn in(root: *NodeBase, reads: *StateReads, has_cache: ?*HasCache) ?StyleMatcher {
        const root_instance = instanceOf(root) orelse return null;
        var matcher = Matcher.init(root, root_instance);
        matcher.state_reads = reads;
        matcher.has_cache = has_cache;
        return .{ .matcher = matcher };
    }

    /// Whether `node`, the element whose rules this matches, is in `states`,
    /// which a rule's subject requires: asked before anything else of the
    /// rule, whose other parts are matched in the order they are written in.
    /// A sheet has a rule for a link under the pointer, one for a pressed one
    /// and one for a visited one beside every rule for a link, and no element
    /// is in one of these but a few (GitHub #1086).
    pub inline fn isIn(self: *StyleMatcher, node: *NodeBase, states: OwnStates) bool {
        return @as(u8, @bitCast(states)) == 0 or self.askStates(node, states);
    }

    /// Each state is read from the document once for all the rules, and noted
    /// as read for each of them, as its pseudo-class does.
    noinline fn askStates(self: *StyleMatcher, node: *NodeBase, states: OwnStates) bool {
        const matcher = &self.matcher;
        inline for (.{ "visited", "hover", "active" }, .{ .Visited, .Hover, .Active }) |name, kind| {
            if (@field(states, name)) {
                if (matcher.state_reads) |reads| recordPseudoClassRead(reads, node, kind);
                if (!@field(self.asked, name)) {
                    const data = matcher.dataOfIn(node) orelse return false;
                    @field(self.asked, name) = true;
                    // In line, where the kind is known: the state's own test, and no second copy of every pseudo-class's.
                    @field(self.in_states, name) = @call(.always_inline, Matcher.matchesPseudoClass, .{ matcher, node, data, kind });
                }
                if (!@field(self.in_states, name)) return false;
            }
        }
        return true;
    }

    /// For the shadow host `host`, matched against the rules of its shadow
    /// root `shadow`'s style sheets: seen from inside, the host is
    /// featureless (CSS Scoping 3.1.1) - only :host, :host() and the logical
    /// combinations of them match it - and nothing is above it.
    pub fn initForHost(host: *runtime.Instance, shadow: *runtime.Instance, reads: *StateReads, has_cache: ?*HasCache) ?StyleMatcher {
        _ = instance_bridge.getNodeBase(host) orelse return null;
        const shadow_node = instance_bridge.getNodeBase(shadow) orelse return null;
        var matcher = Matcher.init(shadow_node, shadow);
        matcher.state_reads = reads;
        matcher.has_cache = has_cache;
        return .{ .matcher = matcher };
    }

    /// Whether `complex`, a rule of the host's shadow tree (`initForHost`),
    /// matches the host `host` itself.
    /// `inline`: the style engine's rule loop and its scoped-rule path
    /// (engine.zig scopedProximity) both call it, and the second call site
    /// cost it LLVM's inlining into the loop: lane quick2's cost window
    /// measured +1.5-4.4% instructions per style resolution (style1 benches;
    /// a sample profile showed StyleMatcher.matches out of line). Forced
    /// inline, with the scoped path noinline: +0.2-2.0%.
    pub inline fn matchesHost(self: *StyleMatcher, host: *runtime.Instance, complex: *const ComplexSelector, pseudo: ?[]const u8) bool {
        const node = instance_bridge.getNodeBase(host) orelse return false;
        if (complex.compound.hasPseudoElement() != (pseudo != null)) return false;
        self.matcher.pseudo_target = pseudo;
        defer self.matcher.pseudo_target = null;
        return self.matcher.matchesComplex(.{ .node = node, .featureless = true }, complex);
    }

    /// Whether `complex`, a rule of the shadow tree `slot` is in (the
    /// matcher is `init(slot)`), matches `element` - or its `pseudo` - as
    /// ::slotted() (CSS Scoping 3.2.2): `element` is assigned, after
    /// flattening, to `slot`. In the subject compound, the simple selectors
    /// before ::slotted() and the combinators to its left match the slot in
    /// its tree; its argument and what follows it match `element`.
    /// `inline`: as matchesHost.
    pub inline fn matchesSlotted(self: *StyleMatcher, element: *runtime.Instance, slot: *runtime.Instance, complex: *const ComplexSelector, pseudo: ?[]const u8) bool {
        const node = instance_bridge.getNodeBase(element) orelse return false;
        const slot_node = instance_bridge.getNodeBase(slot) orelse return false;
        return self.matchesAround(node, .{ .node = slot_node }, complex, "slotted", pseudo, &.{});
    }

    /// Whether `complex`, a rule of the tree `host` is in (the matcher is
    /// `init(host)`), matches `element` - or its `pseudo` - as ::part() (CSS
    /// Shadow Parts 4.1): `element` is in `host`'s shadow tree and its part
    /// names include every name ::part() lists. The simple selectors before
    /// ::part() and the combinators match the host; what follows ::part()
    /// matches `element`. `exposed` includes names forwarded by exportparts.
    /// `inline`: as matchesHost.
    pub inline fn matchesPart(self: *StyleMatcher, element: *runtime.Instance, host: *runtime.Instance, complex: *const ComplexSelector, pseudo: ?[]const u8, exposed: []const []const u8) bool {
        const node = instance_bridge.getNodeBase(element) orelse return false;
        const host_node = instance_bridge.getNodeBase(host) orelse return false;
        return self.matchesAround(node, .{ .node = host_node }, complex, "part", pseudo, exposed);
    }

    /// `matchesPart` for a rule of the host's own shadow tree (`initForHost`):
    /// what stands before ::part() matches the host as it is seen from inside,
    /// featureless, so that `:host::part(x)` names a part and `::part(x)` none.
    pub fn matchesHostPart(self: *StyleMatcher, element: *runtime.Instance, host: *runtime.Instance, complex: *const ComplexSelector, pseudo: ?[]const u8, exposed: []const []const u8) bool {
        const node = instance_bridge.getNodeBase(element) orelse return false;
        const host_node = instance_bridge.getNodeBase(host) orelse return false;
        return self.matchesAround(node, .{ .node = host_node, .featureless = true }, complex, "part", pseudo, exposed);
    }

    /// ::slotted() and ::part(): the subject compound split at the
    /// pseudo-element named `name` - its left part matched against `outer`
    /// (the slot, the host) and its argument, part names and right part
    /// against `element` - then the combinators from `outer`.
    fn matchesAround(self: *StyleMatcher, element: *NodeBase, outer: Subject, complex: *const ComplexSelector, name: []const u8, pseudo: ?[]const u8, exposed: []const []const u8) bool {
        if (element.node_type != ELEMENT_NODE or outer.node.node_type != ELEMENT_NODE) return false;
        const simples = complex.compound.simple_selectors;
        const at = for (simples, 0..) |*simple, i| {
            if (simple.* == .PseudoElement and std.mem.eql(u8, simple.PseudoElement.name, name)) break i;
        } else return false;
        if (outer.featureless) {
            var before = complex.compound;
            before.simple_selectors = simples[0..at];
            if (!self.matcher.matchesFeaturelessCompound(outer, &before)) return false;
        } else {
            const outer_data = self.matcher.dataOfIn(outer.node) orelse return false;
            for (simples[0..at]) |*simple| {
                if (!self.matcher.matchesSimple(outer.node, outer_data, simple)) return false;
            }
        }
        // The pseudo-element's own condition, then the rest of the compound,
        // matched against `element` in its own tree.
        const root = rootOf(element);
        const root_instance = instanceOf(root) orelse return false;
        var inner = Matcher.init(root, root_instance);
        inner.state_reads = self.matcher.state_reads;
        inner.has_cache = self.matcher.has_cache;
        const data = inner.dataOfIn(element) orelse return false;
        const own = simples[at].PseudoElement;
        if (own.argument) |list| if (!inner.matchesList(.{ .node = element }, list)) return false;
        if (own.part_names.len != 0 and !hasPartNames(exposed, own.part_names)) return false;
        // A sub-pseudo-element (::slotted(x)::before) is what `pseudo` asks
        // for, exactly when one is asked for.
        var sub: ?*const selector.PseudoElementSelector = null;
        for (simples[at + 1 ..]) |*simple| switch (simple.*) {
            .PseudoElement => |p| sub = p,
            else => if (!inner.matchesSimple(element, data, simple)) return false,
        };
        if ((sub == null) != (pseudo == null)) return false;
        // (A marker of a ::before is none of these.)
        if (sub) |own_sub| if (std.mem.indexOf(u8, pseudo.?, "::") != null or !pseudoTargetMatches(pseudo.?, own_sub, element)) return false;
        if (complex.combinators.len == 0) return true;
        return self.matcher.matchCombinators(complex, 0, outer) == .matched;
    }

    /// `matches` for a candidate rule of the element whose style is being
    /// resolved, its node read once for the resolution (lane sel667, GitHub
    /// #667, [ruling sel667-1] B1b): no node lookup per candidate (two slab
    /// stamp checks and Node's hook, about 20 instructions of each), and no
    /// scan of the subject compound for a pseudo-element - a rule a bucket
    /// gives names one exactly when the request does (sheet.Compiler.bucket
    /// files every pseudo-element rule apart from the element rules: pseudo,
    /// generated, slotted, part), which Debug builds check.
    pub inline fn matchesCandidate(self: *StyleMatcher, node: *NodeBase, complex: *const ComplexSelector, pseudo: ?[]const u8) bool {
        if (debug_checks) {
            invariant.assert(node.node_type == ELEMENT_NODE, @src());
            invariant.assert(complex.compound.hasPseudoElement() == (pseudo != null), @src());
        }
        self.matcher.pseudo_target = pseudo;
        defer self.matcher.pseudo_target = null;
        return self.matcher.matchesComplex(.{ .node = node }, complex);
    }

    /// Whether the subject compound of `complex` is `node`'s, for the pseudo-element `pseudo` of it: what a scoped rule is asked before its scopes are looked
    /// for. The compound names no :scope.
    pub fn matchesSubject(self: *StyleMatcher, node: *NodeBase, complex: *const ComplexSelector, pseudo: ?[]const u8) bool {
        self.matcher.pseudo_target = pseudo;
        defer self.matcher.pseudo_target = null;
        return self.matcher.matchesCompound(.{ .node = node }, &complex.compound);
    }

    /// Whether `node` is the root of a scope with the <scope-start> `start`, an @scope rule's in no other.
    pub fn isScopeStart(self: *StyleMatcher, node: *NodeBase, start: *const SelectorList) bool {
        work_counts.add(.scope_starts);
        return self.matcher.matchesListNonSubject(.{ .node = node }, start);
    }

    /// The combinators of `complex` from `node`, the element whose style is
    /// being resolved, its subject compound proven already - the bucket that
    /// gave the rule as a candidate (sheet.Cover; lane sel667, GitHub #667,
    /// [ruling sel667-1] B2c).
    pub inline fn matchesAfterSubject(self: *StyleMatcher, node: *NodeBase, complex: *const ComplexSelector) bool {
        if (debug_checks) invariant.assert(node.node_type == ELEMENT_NODE and !complex.is_relative, @src());
        return self.matcher.matchesFromSubject(complex, .{ .node = node });
    }

    /// Whether `complex` matches `element` - or, with `pseudo`, that
    /// pseudo-element of it: the subject compound must name the
    /// pseudo-element exactly when one is asked for.
    /// `inline`: as matchesHost.
    pub inline fn matches(self: *StyleMatcher, element: *runtime.Instance, complex: *const ComplexSelector, pseudo: ?[]const u8) bool {
        const node = instance_bridge.getNodeBase(element) orelse return false;
        if (node.node_type != ELEMENT_NODE) return false;
        if (complex.compound.hasPseudoElement() != (pseudo != null)) return false;
        self.matcher.pseudo_target = pseudo;
        defer self.matcher.pseudo_target = null;
        return self.matcher.matchesComplex(.{ .node = node }, complex);
    }

    // ------------------------------------------------------------------
    // Scoped style rules (CSS Cascade 6 3.5)
    // ------------------------------------------------------------------

    /// A scoping root (Cascade 6 3.5.4): an element; the featureless
    /// shadow host, when an @scope's start matches it (`:host`) or it is a
    /// shadow tree's implicit scope; or a document, the implicit scope of a
    /// sheet with no owner element in the document's tree.
    pub const ScopeRoot = struct {
        node: *NodeBase,
        featureless: bool = false,
    };

    /// One scope an @scope rule makes that a subject is in: its root, and
    /// the subject's scope proximity to it - "generational ... hops between
    /// the scoping root and the scoped style rule subject" (3.1).
    pub const Activation = struct {
        root: ScopeRoot,
        proximity: u16,
    };

    /// What `enterScope` replaced.
    pub const SavedScope = struct { scope: *NodeBase, scoped: bool };

    /// Match with `root` as the scoping root (3.5.1: :scope matches it, &
    /// is :where(:scope)) until `leaveScope`.
    pub fn enterScope(self: *StyleMatcher, root: ScopeRoot) SavedScope {
        const saved: SavedScope = .{ .scope = self.matcher.scope, .scoped = self.matcher.scoped };
        self.matcher.scope = root.node;
        self.matcher.scoped = true;
        return saved;
    }

    pub fn leaveScope(self: *StyleMatcher, saved: SavedScope) void {
        self.matcher.scope = saved.scope;
        self.matcher.scoped = saved.scoped;
    }

    /// The subject `matchesHost` matches: the featureless host.
    pub fn hostSubject(host: *runtime.Instance) ?ScopeRoot {
        const node = instance_bridge.getNodeBase(host) orelse return null;
        return .{ .node = node, .featureless = true };
    }

    /// The subject `matches` matches.
    pub fn elementSubject(element: *runtime.Instance) ?ScopeRoot {
        const node = instance_bridge.getNodeBase(element) orelse return null;
        return .{ .node = node };
    }

    /// Cascade 6 3.5.4 "Identifying Scoping Roots and Limits", for one
    /// subject: append to `out`, nearest root first, each scope of an
    /// @scope rule that `subject` is in. A root is an inclusive ancestor of
    /// `subject` (through a shadow tree's featureless host) that matches
    /// `start` - with `:scope` and `&` in it meaning a root of `outer`, the
    /// enclosing @scope rule's scopes the root is in (3.5.5), or the top
    /// level's with no `outer` - or, with no `start`, is `implicit` (in an
    /// outer scope, when there is one). The subject is in the scope unless
    /// an element from it up to the root matches `end` with that root as
    /// :scope.
    pub fn scopeActivations(
        self: *StyleMatcher,
        subject: ScopeRoot,
        start: ?*const SelectorList,
        end: ?*const SelectorList,
        implicit: ?ScopeRoot,
        outer: ?[]const Activation,
        out: *std.ArrayList(Activation),
        allocator: std.mem.Allocator,
    ) error{OutOfMemory}!void {
        var chain_buffer: [64 * @sizeOf(Subject)]u8 align(@alignOf(Subject)) = undefined;
        var chain_memory: std.heap.BufferFirstAllocator = .init(&chain_buffer, allocator);
        const chain_allocator = chain_memory.allocator();
        var chain: std.ArrayList(Subject) = .empty;
        defer chain.deinit(chain_allocator);
        // The subject's inclusive ancestors, as combinators see them, then
        // the document above its document element (an implicit root only).
        var current: ?Subject = .{ .node = subject.node, .featureless = subject.featureless };
        while (current) |c| {
            if (chain.items.len == std.math.maxInt(u16)) break;
            try chain.append(chain_allocator, c);
            const above = self.matcher.parentElement(c);
            current = if (above == .none) null else above.subject();
            if (current == null and !c.featureless) {
                if (c.node.parent_node) |p| if (p.node_type == DOCUMENT_NODE) {
                    current = .{ .node = p, .featureless = true };
                };
            }
        }
        // (A :has() in a boundary is asked of an element around the one that is styled, or for the elements in it: a change that it reads has all of these
        // styled again, not that element alone; style/invalidation.zig `addFeatures`.)
        for (chain.items, 0..) |candidate, distance| {
            const is_document = candidate.node.node_type == DOCUMENT_NODE;
            const is_root = if (start) |list| blk: {
                if (is_document) break :blk false;
                work_counts.add(.scope_starts);
                const outers = outer orelse break :blk self.matcher.matchesListNonSubject(candidate, list);
                for (outers) |o| {
                    // The candidate must be in that outer scope: an
                    // inclusive descendant of its root.
                    if (o.proximity < distance) continue;
                    const saved = self.enterScope(o.root);
                    defer self.leaveScope(saved);
                    if (self.matcher.matchesListNonSubject(candidate, list)) break :blk true;
                }
                break :blk false;
            } else if (implicit) |root| blk: {
                if (root.node != candidate.node) break :blk false;
                // An implicit scope inside another @scope is constrained by
                // it too (3.5.5): its root must be in one of the outer scopes.
                const outers = outer orelse break :blk true;
                for (outers) |o| if (o.proximity >= distance) break :blk true;
                break :blk false;
            } else false;
            if (!is_root) continue;
            if (end) |limits| {
                // The scoping limits: the root's descendants that match
                // <scope-end> (3.5.4) - and the root itself, as all three
                // browsers have it: `@scope (.a) to (:scope)` scopes nothing
                // (scope-evaluation.html "Scope with no elements", Chrome
                // 26/26, Firefox 26/26, Safari 24/26 at wpt.fyi 2358bd4835;
                // scope-nesting.html `to (.b&)`, scope-hover.html
                // `to (:scope:hover)` all pass in the three). Golden rule 2.
                const saved = self.enterScope(.{ .node = candidate.node, .featureless = candidate.featureless });
                defer self.leaveScope(saved);
                const limited = for (chain.items[0 .. distance + 1]) |below| {
                    if (self.matcher.matchesListNonSubject(below, limits)) break true;
                } else false;
                if (limited) continue;
            }
            try out.append(allocator, .{
                .root = .{ .node = candidate.node, .featureless = candidate.featureless },
                .proximity = @intCast(distance),
            });
        }
    }
};

/// CSS Shadow Parts 4.1: the exposed set holds every selector name.
/// The engine supplies the set for this host; all other matching stays here.
fn hasPartNames(exposed: []const []const u8, names: []const []const u8) bool {
    for (names) |wanted| {
        const found = for (exposed) |name| {
            if (std.mem.eql(u8, name, wanted)) break true;
        } else false;
        if (!found) return false;
    }
    return true;
}

/// The root of `node`'s tree.
fn rootOf(node: *NodeBase) *NodeBase {
    var root = node;
    while (root.parent_node) |parent| root = parent;
    return root;
}

/// HTML 4.10.7 / 15.5.16: an HTML select renders as a list box when its
/// display size is above 1, and as a drop-down box otherwise. The display size
/// is the size attribute's non-negative integer; where it does not parse, or is
/// 0, it is 1, or 4 with the `multiple` attribute. A drop-down box with that,
/// which only a size of 1 makes, is a button with a popup in which each press
/// takes an option or lets it go (`isPopupOfMany`): "it may render as a
/// multi-select drop-down box if the platform supports it; otherwise as a
/// multi-select list box" (GitHub #2446).
pub const SelectKind = enum { none, drop_down, list_box };

pub fn selectKindOf(data: ElementData) SelectKind {
    if (!std.mem.eql(u8, data.localName(), "select") or !isHtml(data)) return .none;
    const size = if (data.findAttribute(null, "size")) |size| std.fmt.parseInt(u32, std.mem.trim(u8, size.value, " \t\n\r\x0c"), 10) catch 0 else 0;
    if (size > 1) return .list_box;
    return if (size == 0 and data.findAttribute(null, "multiple") != null) .list_box else .drop_down;
}

/// Whether `data` is of a select that shows its options in a popup, of which many may be taken.
pub fn isPopupOfMany(data: ElementData) bool {
    // (Most have no such attribute.)
    return data.findAttribute(null, "multiple") != null and selectKindOf(data) == .drop_down;
}

/// Selectors 4 17.1 "parse a selector"; failure is DOM's SyntaxError.
pub fn parse(allocator: std.mem.Allocator, selectors: []const u8) Error!SelectorList {
    return selector.parse(allocator, selectors) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => notASelector(selectors),
    };
}

fn notASelector(text: []const u8) error{SyntaxError} {
    const exception_text = @import("runtime").exception_text;
    return exception_text.failWith(error.SyntaxError, "{f} is not a valid selector.", .{exception_text.quoted(text)});
}

// ============================================================================
// Tree walking
// ============================================================================

/// Whether `attribute` names the style attribute, whose value may be one that nobody has read (attribute_values.ValueId
/// `unwritten`, GitHub #766). A Browser has no number for a text that was not made yet, so a query compares this one
/// attribute's value by its text, which reading it makes.
inline fn namesStyle(attribute: *const AttributeSelector) bool {
    return std.mem.eql(u8, attribute.lower_name, "style");
}

/// One query's attribute operands (lane qperf1, GitHub #553): for an
/// attribute selector in no namespace, the attribute name id each of its two
/// names has in the query's Browser (attribute_names.find) - the name as
/// written, and the lowercase one an HTML element in an HTML document
/// compares - and, for an exact value, the value's id (attribute_values
/// Table.findCounted). Looked up when the query first meets the selector, with no
/// record made and no reference taken: matching runs no script, so no
/// attribute of the Browser changes while the query runs, and a name or a
/// value no record has is no attribute's. An element's attributes are then
/// compared as ids, where each entry's name was decoded and compared as
/// bytes - a third of `querySelector('[data-testid="card-37"]')`'s
/// instructions. Blink compares an attribute's QualifiedName and its
/// AtomicString value the same way, by pointer (selector_query.cc
/// MatchCompound, attribute_item.Matches and AttributeValueMatchesExact);
/// WebKit's compiled checker compares the same pointers; Gecko compares its
/// atoms (dom_apis.rs query_selector_single_query, attr_matches).
///
/// Per query, on the stack: nothing outlives it, and the selector - which
/// may be the document's cached one - is not written.
const AttributeOperands = struct {
    /// The Browser of the query's scope: an element of another Browser (none
    /// in one tree) is matched by bytes.
    scope: *runtime.BrowserScope,
    len: usize,
    entries: [capacity]Entry,

    /// A selector with more attribute selectors than this matches the rest
    /// by bytes.
    const capacity = 8;

    const Entry = struct {
        selector: *const AttributeSelector,
        names: selector.AttributeOperand.Names,
        /// An exact value's id; `.none` when no attribute of the Browser has
        /// that value. Read only when `exact`.
        value: attribute_values.ValueId,
        exact: bool,
    };

    /// None looked up yet, for a query in `scope`.
    inline fn begin(self: *AttributeOperands, scope: *runtime.BrowserScope) void {
        self.scope = scope;
        self.len = 0;
    }

    /// `attribute`'s operands in `scope`, looked up on first use; null when
    /// the element is another Browser's or the table is full.
    fn of(self: *AttributeOperands, attribute: *const AttributeSelector, scope: *runtime.BrowserScope) ?*const Entry {
        if (scope != self.scope) return null;
        for (self.entries[0..self.len]) |*entry| {
            if (entry.selector == attribute) return entry;
        }
        if (self.len == capacity) return null;
        const value: attribute_values.ValueId = switch (attribute.matcher) {
            .Exact => |m| if (m.value.len == 0)
                .empty
            else if (attribute_values.tableOf(self.scope)) |table| table.findCounted(m.value) orelse .none else .none,
            else => .none,
        };
        self.entries[self.len] = .{ .selector = attribute, .names = namesOf(.query, attribute, self.scope), .value = value, .exact = attribute.matcher == .Exact and !namesStyle(attribute) };
        self.len += 1;
        work_counts.add(.operands);
        return &self.entries[self.len - 1];
    }

    /// `value` is the exact value `attribute` asks for, by its own look-up.
    fn keep(self: *AttributeOperands, attribute: *const AttributeSelector, value: attribute_values.ValueId) void {
        for (self.entries[0..self.len]) |*entry| if (entry.selector == attribute) return;
        if (self.len == capacity) return;
        self.entries[self.len] = .{ .selector = attribute, .names = namesOf(.query, attribute, self.scope), .value = value, .exact = true };
        self.len += 1;
        work_counts.add(.operands);
    }
};

/// The element descendants of a root, in tree order (not into shadow trees
/// or template contents, which are not children).
const Walk = struct {
    root: *NodeBase,
    /// The element yielded last, or the root; null past the end.
    current: ?*NodeBase,
    /// The elements yielded.
    visited: usize = 0,

    fn init(root: *NodeBase) Walk {
        return .{ .root = root, .current = root };
    }

    inline fn next(self: *Walk) ?*NodeBase {
        self.current = elementAfter(self.current orelse return null, self.root);
        // Its elements are fewer than the address space: no check.
        if (self.current != null) self.visited +%= 1;
        return self.current;
    }
};

/// The element children of a node, in tree order.
const ChildWalk = struct {
    at: ?*NodeBase,
    /// The elements yielded.
    visited: usize = 0,

    fn next(self: *ChildWalk) ?*NodeBase {
        while (self.at) |node| {
            self.at = node.next_sibling;
            if (node.node_type != ELEMENT_NODE) continue;
            self.visited +%= 1;
            return node;
        }
        return null;
    }
};

/// The first `Asked.cheap` elements of a `Walk`: when it stops short of the
/// end, `walk.current` is the last one.
const FirstWalk = struct {
    walk: Walk,
    most: usize,

    fn next(self: *FirstWalk) ?*NodeBase {
        return if (self.walk.visited == self.most) null else self.walk.next();
    }
};

/// Whether `pseudo` selects the pseudo-element the style engine resolves,
/// `wanted`: its lowercase name, and for a named pseudo-element the name it
/// is for in parentheses - "view-transition-group(root)", "highlight(foo)";
/// "view-transition-group()" is the `*` of getComputedStyle's argument, so
/// an escaped `\*`, the ordinary name "*", stays apart from it (View
/// Transitions 1 §5.2.1, css-view-transitions/pseudo-get-computed-style-
/// escaped-star.html: Chrome and Firefox). `originating` is the element
/// whose pseudo-element it is.
pub fn pseudoTargetMatches(wanted: []const u8, pseudo: *const selector.PseudoElementSelector, originating: *NodeBase) bool {
    const open = std.mem.indexOfScalar(u8, wanted, '(');
    const wanted_name = if (open) |i| wanted[0..i] else wanted;
    if (!std.ascii.eqlIgnoreCase(wanted_name, pseudo.name)) return isOfNested(wanted_name, pseudo.name);
    const named = pseudo.isNamedViewTransition() or std.mem.eql(u8, pseudo.name, "highlight");
    if (!named) return true;
    // A named pseudo-element is always resolved for a name.
    const i = open orelse return false;
    if (wanted.len < i + 2 or wanted[wanted.len - 1] != ')') return false;
    const argument = wanted[i + 1 .. wanted.len - 1];
    // View Transitions 1 §5.2.1: `*` matches every name, a <custom-ident>
    // that name only, and `::highlight(*)` every highlight.
    if (pseudo.name_argument) |name| if (!std.mem.eql(u8, name, argument)) return false;
    // View Transitions 2 §10.4: the captured element's class list contains
    // every class - a list that exists only during a view transition.
    if (pseudo.class_arguments.len != 0) {
        const element = instanceOf(originating) orelse return false;
        if (argument.len == 0) return false;
        return @import("style/hooks.zig").viewTransitionClasses(element, argument, pseudo.class_arguments);
    }
    return true;
}

/// Whether `name` is one of the two pseudo-elements that a rule for the marker of a ::before or an ::after names, `wanted`: `before::marker` (CSS Pseudo 4 4.1).
/// Which rules are asked is the sheet's to say (sheet.zig `styledPseudoElementOf`): one for `::marker` alone is none of them.
noinline fn isOfNested(wanted: []const u8, name: []const u8) bool {
    const at = std.mem.indexOf(u8, wanted, "::") orelse return false;
    return std.mem.eql(u8, wanted[0..at], name) or std.mem.eql(u8, wanted[at + 2 ..], name);
}

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return node.registeredInstance();
}

/// The element data of `node`, an element every caller here reached through
/// the tree (a match's walks, closest()'s ancestors, the style engine's
/// element) or just read through the checked instance_bridge.getNodeBase:
/// read by field (element_data.ofNode; lane sel667, GitHub #672), not
/// through Element's checked hook. Null for a node that is no element.
inline fn dataOf(node: *NodeBase) ?ElementData {
    return element_data.ofNode(node);
}

/// Selectors 4 3.2.1: whether a featureless element (the shadow host seen
/// from inside its shadow tree, a scoping root document) is allowed to match
/// `compound` - all its simple selectors are, and at least one of them can
/// match it by itself:
/// - :host, :host() and :scope ("simple selectors it is explicitly defined
///   to match");
/// - :is(), :where() and :not() "if their argument selector is allowed to
///   match it", a list being allowed when one of its complex selectors' subject
///   compounds is;
/// - :has() "if and only if the compound selector it's part of contains at
///   least one other simple selector that's allowed to match it";
/// - a pseudo-element, which originates from the rest of the compound: alone,
///   from an implied universal selector, which never matches a featureless
///   element (`::before` is not the host's, `:host::before` is).
/// A default namespace (the parser's implicit NamespaceURI) does not prevent
/// a compound of only :host, :host() and :scope from matching; any other
/// compound carries the implied universal selector it stands for, and does
/// not match. Deviation from 3.2.1's "the default namespace does not prevent
/// the match": Chrome, Firefox and Safari all refuse `:is(:host)` and
/// `:where(:host)` under a default namespace, the host's own or a foreign
/// one, and accept `:host` and `:host:host` (css/selectors/
/// featureless-007.html, wpt.fyi aligned run 2358bd4835) - golden rule 2.
pub fn featurelessAllows(compound: *const CompoundSelector) bool {
    var last: selector.nesting.Last(bool) = .{};
    return compoundAllowsFeatureless(compound, &last);
}

fn compoundAllowsFeatureless(compound: *const CompoundSelector, last: *selector.nesting.Last(bool)) bool {
    var allowed = false;
    var namespaced = false;
    var host_only = true;
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .NamespaceURI => namespaced = true,
        .PseudoElement => {},
        .PseudoClass => |pseudo| switch (pseudo.kind) {
            .Host, .Scope => allowed = true,
            .Is, .Where, .Not => |list| {
                if (!listAllowsFeatureless(list, last)) return false;
                allowed = true;
                host_only = false;
            },
            // Allowed beside another allowed simple selector (`allowed`),
            // wherever it sits in the compound. featureless-006's
            // `:not(:has(.nope):host)` fails in all three browsers: Firefox
            // has no :has() on the host, Safari no :not() on it, and Chrome,
            // the only one with both, seems to need :has() after :host.
            // Golden rule 2's mechanism-by-mechanism step finds no majority
            // for the order, so the spec decides.
            .Has => host_only = false,
            else => return false,
        },
        else => return false,
    };
    if (namespaced and !host_only) return false;
    return allowed;
}

/// A selector list is allowed to match a featureless element when one of its
/// complex selectors is - that is, its subject compound (Selectors 4 3.2.1).
fn listAllowsFeatureless(list: *const SelectorList, last: *selector.nesting.Last(bool)) bool {
    if (last.of(list)) |known| return known;
    for (list.selectors) |*complex| {
        if (compoundAllowsFeatureless(&complex.compound, last)) return last.keep(list, true);
    }
    return last.keep(list, false);
}

/// `node`'s parent when it is an element; null at a tree's top (the easy
/// combinator loop, `Matcher.matchCombinatorsEasy`).
inline fn elementParent(node: *NodeBase) ?*NodeBase {
    const parent = node.parent_node orelse return null;
    return if (parent.node_type == ELEMENT_NODE) parent else null;
}

fn isShadowRoot(node: *NodeBase) bool {
    if (node.node_type != DOCUMENT_FRAGMENT_NODE) return false;
    const instance = instanceOf(node) orelse return false;
    return instance.vtable == &interfaces.ShadowRoot.vtable;
}

/// A shadow root's host, as a tree node; null when the host is gone.
fn hostOf(shadow: *NodeBase) ?*NodeBase {
    const instance = instanceOf(shadow) orelse return null;
    const host = interfaces.ShadowRoot.get_host(instance) catch return null;
    return instance_bridge.getNodeBase(host);
}

fn previousElementSibling(node: *NodeBase) ?*NodeBase {
    var sibling = node.previousSibling();
    while (sibling) |s| : (sibling = s.previousSibling()) {
        if (s.node_type == ELEMENT_NODE) return s;
    }
    return null;
}

fn nextElementSibling(node: *NodeBase) ?*NodeBase {
    var sibling = node.next_sibling;
    while (sibling) |s| : (sibling = s.next_sibling) {
        if (s.node_type == ELEMENT_NODE) return s;
    }
    return null;
}

/// Whether two names are the same bytes, for a type selector against an
/// element's local name: lengths first - most elements another name fail
/// there - then the bytes, inline. std.mem.eql's generic path cost about 14
/// instructions a compare in a closest() walk (lane match1, M4).
inline fn sameName(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    if (a.ptr == b.ptr) return true;
    for (a, b) |x, y| {
        if (x != y) return false;
    }
    return true;
}

/// A type selector in any namespace (Selectors 4 5.1, HTML 4.16.2): the
/// element's local name is `name`, or `lower_name` for an HTML element in an
/// HTML document. A name written in lowercase is both.
inline fn typeIs(html_document: bool, data: ElementData, name: []const u8, lower_name: []const u8) bool {
    const wanted = if (lower_name.ptr != name.ptr and html_document and isHtml(data)) lower_name else name;
    return sameName(data.localName(), wanted);
}

/// An ID selector (Selectors 4 6.7): ASCII case-insensitive in quirks mode.
fn idIs(quirks: bool, data: ElementData, id: []const u8) bool {
    const own = data.idValue();
    return if (quirks) std.ascii.eqlIgnoreCase(own, id) else own.len == id.len and std.mem.eql(u8, own, id);
}

/// A DOM query's class selector (Matcher.hasClass says how): in line, the
/// test most of a query's compounds are made of (lane sel667 round 6, GitHub
/// #689; a call to it was 94 instructions, 38 of them the call's own).
inline fn classIs(keeps: Keeps, quirks: bool, data: ElementData, class: *const selector.ClassSelector) bool {
    const id = data.classId();
    if (id == .empty) return false;
    // A class value means its Browser made its values table.
    const table = attribute_values.classTable(data.scope) orelse return false;
    const operand = classOperand(keeps, quirks, table, class);
    if (operand == by_bytes) return classBytesHave(quirks, data, class.class_name);
    // No token: the class of no element.
    if (operand == .empty) return false;
    return hasClassOperand(quirks, table, id, operand) catch classBytesHave(quirks, data, class.class_name);
}

/// `attributeHas` by the ids of the selector's name (`namesOf`), for a DOM query's own test of one element: the element's
/// attributes compared by id, a load and a compare each.
inline fn attributeIs(call: *const DomCall, attribute: *const AttributeSelector, data: ElementData) bool {
    const answer = answer: {
        if (debug_checks and attribute.operand.changes != attribute_names.changesOf(call.browser)) call.count("name_reads");
        const html = call.context.html_document and isHtml(data);
        const names = namesOf(.query, attribute, call.browser);
        const name = nameIn(names, html and attribute.lower_name.ptr != attribute.name.ptr) orelse break :answer false;
        const index = data.indexOfNameId(name) orelse break :answer false;
        if (attribute.matcher == .Presence) break :answer true;
        const value = data.valueAt(index) orelse break :answer false;
        break :answer matchesValue(attribute, &.{ .namespace_uri = null, .prefix = null, .local_name = attribute.name, .value = value }, html);
    };
    if (debug_checks) invariant.assert(answer == attributeHas(call.context.html_document, data, attribute), @src());
    return answer;
}

/// Leave to keep in a compiled selector what was looked up for it (parser.ClassOperand, parser.AttributeOperand), which every
/// writer of those asks for. A DOM query has it: its list is its document's selector cache's or its own parse's, and is read
/// on that document's thread alone. A style match has none, since others read its rule's selector: the rules nested in it
/// (selector.nesting.SharedList, which is sealed), each document that adopted the sheet and, of the user agent's, every
/// Browser's thread. It compares by records it finds, and keeps nothing (`Matcher.hasClassToken`).
const Keeps = struct {
    const query: Keeps = .{};

    /// `matcher`'s, which is a DOM query's.
    inline fn of(matcher: *const Matcher) Keeps {
        if (debug_checks and !matcher.class_ids) invariant.fail(@src(), "a style match keeps what it looked up in the selector of its rule, which others read");
        return .query;
    }
};

/// The ids of `attribute`'s name, in no namespace, in `scope`: the selector's own while they stand (parser
/// .AttributeOperand), else looked up by the name's bytes.
inline fn namesOf(keeps: Keeps, attribute: *const AttributeSelector, scope: *runtime.BrowserScope) selector.AttributeOperand.Names {
    const changes = attribute_names.changesOf(scope);
    return if (attribute.operand.changes == changes) attribute.operand.names else readNames(keeps, attribute, scope, changes);
}

noinline fn readNames(_: Keeps, attribute: *const AttributeSelector, scope: *runtime.BrowserScope, changes: u64) selector.AttributeOperand.Names {
    const written = attribute_names.find(scope, null, null, attribute.name);
    const lower = if (attribute.lower_name.ptr == attribute.name.ptr) written else attribute_names.find(scope, null, null, attribute.lower_name);
    // The cell is the compiled selector's own, written on this thread only
    // (the document's selector cache, or this query's parse).
    const cell: *selector.AttributeOperand = @constCast(&attribute.operand);
    cell.* = .{ .changes = changes, .names = .{ .written = rawName(written), .lower = rawName(lower) } };
    return cell.names;
}

/// The name an attribute has where the selector's is compared as written, or in ASCII `lower`case; null: no attribute's.
inline fn nameIn(names: selector.AttributeOperand.Names, lower: bool) ?attribute_names.NameId {
    const raw = if (lower) names.lower else names.written;
    return if (raw == selector.AttributeOperand.Names.none) null else @fromBackingInt(raw);
}

fn rawName(id: ?attribute_names.NameId) u32 {
    const none = selector.AttributeOperand.Names.none;
    const raw = @backingInt(id orelse return none);
    invariant.assert(raw != none, @src());
    return raw;
}

/// An attribute selector in no namespace, by its name's bytes: `Matcher.matchesAttribute` says how.
fn attributeHas(html_document: bool, data: ElementData, attribute: *const AttributeSelector) bool {
    const cased = attribute.lower_name.ptr != attribute.name.ptr;
    const name_html = cased and html_document and isHtml(data);
    // At most one attribute in no namespace has the name.
    const entry = data.findAttribute(null, if (name_html) attribute.lower_name else attribute.name) orelse return false;
    const value_html = name_html or (attribute.html_case_insensitive_value and attribute.case == .default and html_document and isHtml(data));
    return matchesValue(attribute, &entry, value_html);
}

/// `classOperand` of a name with no id: elements are asked by its bytes.
const by_bytes = attribute_values.ValueId.none;

/// The class selector's name as an id of `table` - the compiled selector's
/// cached one while it is valid (parser.ClassOperand: no record an operand
/// named has been freed since), else read again - or `by_bytes` for a name
/// kept as bytes (or no memory to read it). `.empty` for a name that is no
/// token.
inline fn classOperand(keeps: Keeps, quirks: bool, table: *attribute_values.Table, class: *const selector.ClassSelector) attribute_values.ValueId {
    const cell = &class.operand;
    if (cell.table == @as(*const anyopaque, table) and cell.frees == table.operand_frees and cell.folded == quirks) return @fromBackingInt(cell.id);
    return readClassOperand(keeps, quirks, table, class);
}

noinline fn readClassOperand(_: Keeps, quirks: bool, table: *attribute_values.Table, class: *const selector.ClassSelector) attribute_values.ValueId {
    // The cell is the compiled selector's own, written on this thread only
    // (the document's selector cache, or this query's parse).
    const cell: *selector.ClassOperand = @constCast(&class.operand);
    const id = (table.operandOf(class.class_name, quirks) catch return by_bytes) orelse by_bytes;
    // Read after operandOf, whose release may have freed other records.
    cell.* = .{ .table = table, .frees = table.operand_frees, .id = @backingInt(id), .folded = quirks };
    return id;
}

/// The byte compare (no values table, a name too long to keep as an id,
/// no memory for a token list): Selectors 4 6.6 over the value's bytes.
fn classBytesHave(quirks: bool, data: ElementData, name: []const u8) bool {
    const classes = data.classValue();
    // A pass over a class value's bytes (attribute_values.Table.class_scans).
    if (debug_checks and classes.len > 0) {
        if (attribute_values.classTable(data.scope)) |table| table.class_scans += 1;
    }
    return classListHas(classes, name, quirks);
}

/// Whether the element is in the HTML namespace: its name record's
/// namespace (element_name.namespaceOf), one byte compared where the URI's
/// 28 were on every element a cased type or attribute selector met.
inline fn isHtml(data: ElementData) bool {
    return data.name.isHtml();
}

/// A compound's namespace constraint (CSS Namespaces 3): the element's
/// namespace is `uri`. Both sides hold Infra's static string for the six
/// named namespaces - an element's name record (element_name.internNamespace)
/// and a parsed selector (selector.parser's interned URIs) - so the HTML
/// default namespace html.css puts on every compound is one pointer compare;
/// the bytes only for another namespace (lane sel667, GitHub #667: the
/// 28-byte compare was 4.0 M instructions of a documentation page's
/// restyle).
inline fn namespaceMatches(data: ElementData, uri: []const u8) bool {
    const own = data.namespaceSlice() orelse "";
    if (own.ptr == uri.ptr and own.len == uri.len) return true;
    return std.mem.eql(u8, own, uri);
}

fn namespaceIs(data: ElementData, ns: []const u8) bool {
    const own = data.namespaceSlice() orelse return false;
    return std.mem.eql(u8, own, ns);
}

/// Two elements have the same expanded name: local name and namespace
/// (Selectors 4 13.4 "same type"). Their name records' `matches` (Blink's
/// QualifiedName::Matches): one pointer compare for two elements of a
/// known name (lane nd2 N2).
fn sameType(a: ElementData, b: ElementData) callconv(hot) bool {
    // (The one compare stands in the loops that count: `matches` is a call there, for each sibling.)
    return a.name == b.name or a.name.matches(b.name);
}

// ============================================================================
// Matching
// ============================================================================

/// What a selector is matched against: an element, or - in a shadow tree -
/// the shadow host seen from inside, which is featureless (Selectors 4
/// 3.2.1): only :host and :host() match it.
const Subject = struct {
    node: *NodeBase,
    featureless: bool = false,
};

/// The element a match goes on to, or none, in one word: the node's address, with the low bit for a featureless one. A
/// `?Subject` was written as an address and two bytes and read back whole at every step of a combinator (lane sel667).
const Related = enum(usize) {
    none = 0,
    _,

    inline fn of(node: *NodeBase, featureless: bool) Related {
        comptime std.debug.assert(@alignOf(NodeBase) > 1);
        return @fromBackingInt(@intFromPtr(node) | @intFromBool(featureless));
    }

    /// The subject it is: not of `.none`.
    inline fn subject(self: Related) Subject {
        const word = @backingInt(self);
        return .{ .node = @ptrFromInt(word & ~@as(usize, 1)), .featureless = word & 1 != 0 };
    }
};

/// Stylo's SelectorMatchingResult: how far a failed match tells the
/// combinator loops above it to back off.
const Result = enum {
    matched,
    not_matched_restart_from_closest_later_sibling,
    not_matched_restart_from_closest_descendant,
    not_matched_globally,
};

/// One query's matching state: its scoping root and what it decides once
/// for the whole tree (every candidate shares the scope's node document).
const Matcher = struct {
    /// The scoping root (DOM: the node querySelector was called on, or the
    /// element of matches() and closest()).
    scope: *NodeBase,
    /// The node document, and whether it is an HTML document (HTML 4.16.2)
    /// in quirks mode (Selectors 4 6.6/6.7: IDs and classes match ASCII
    /// case-insensitively in quirks mode).
    document: ?*runtime.Instance,
    html_document: bool,
    quirks: bool,
    /// Each element's data, read by field for the scope's Browser (lane
    /// sel667, GitHub #672, [ruling sel667-3] B3a: element_data.NodeReader,
    /// made once per call or resolution); none (`exists`): through `dataOf`.
    reader: element_data.NodeReader,
    /// The shadow root whose tree the selector is matched in, and its host.
    shadow_root: ?*NodeBase = null,
    shadow_host: ?*NodeBase = null,
    /// :has(): the element relative selectors are anchored at - the
    /// featureless shadow host itself for a `:host:has()` (`anchor_featureless`).
    anchor: ?*NodeBase = null,
    anchor_featureless: bool = false,
    /// The query's child indices (querySelector and querySelectorAll; null
    /// for matches() and closest(), which look at one element).
    nth_cache: ?*NthIndexCache = null,
    /// The query's attribute operands (`AttributeOperands`; null for the
    /// style engine's matching and the general paths): attribute selectors
    /// in no namespace match by name and value ids.
    attribute_operands: ?*AttributeOperands = null,
    /// The style engine's matching (`StyleMatcher`): the pseudo-element the
    /// subject compound must name - null for the element itself - and where
    /// the per-element dynamic state a match read is recorded.
    pseudo_target: ?[]const u8 = null,
    state_reads: ?*StateReads = null,
    /// What the selectors of the active sheets can tell of an attribute, while
    /// the match is recorded for the elements of the same path
    /// (style/match_sharing.zig): the value of one may be no path's own.
    mentions: ?*Mentions = null,
    /// The style matching's :has() results while a style update or a
    /// reader scope is open (`HasCache`; null for every DOM query).
    has_cache: ?*HasCache = null,
    /// Matching a scoped style rule (Cascade 6 3.5, StyleMatcher.enterScope):
    /// `scope` is the scoping root - an element, a featureless shadow host or
    /// a document - and :scope matches that node and nothing else (no root
    /// element stands in for a document); a document root is the
    /// featureless parent of its document element.
    scoped: bool = false,
    /// A DOM query (querySelector, querySelectorAll, matches, closest): class
    /// checks compare ids and fill the compiled selector's class operands
    /// (`hasClass`). The style engine's matching - whose rules' selectors no
    /// query cache owns, the process-wide UA sheet's among them - compares
    /// the element's tokens with the table's record of the name, and writes
    /// nothing to the selector (`hasClassToken`).
    class_ids: bool = false,
    /// A DOM query (`initForCall`): `shadow_root` and `shadow_host` are not
    /// looked for up front; a match finds the tree's shadow root when it
    /// reaches it (`parentElement`, `treeShadow`).
    lazy_shadow: bool = false,
    /// Debug builds: the document's query counts (tree_ordered_map
    /// QueryStats), for tests; nothing in a release build.
    query_stats: if (debug_checks) ?*tree_ordered_map.QueryStats else void = if (debug_checks) null else {},

    fn init(scope: *NodeBase, scope_instance: *runtime.Instance) Matcher {
        const document: ?*runtime.Instance = if (scope.node_type == DOCUMENT_NODE)
            scope_instance
        else
            interfaces.Node.get_ownerDocument(scope_instance) catch null;
        var matcher = Matcher{
            .scope = scope,
            .document = document,
            .html_document = if (document) |doc| document_internals.getDocumentType(doc) == .html else false,
            .quirks = if (document) |doc| document_internals.getMode(doc) == .quirks else false,
            .reader = .in(runtime.BrowserScope.ofInstance(scope_instance)),
        };
        var root = scope;
        while (root.parent_node) |parent| root = parent;
        if (isShadowRoot(root)) {
            matcher.shadow_root = root;
            matcher.shadow_host = hostOf(root);
        }
        return matcher;
    }

    /// `init`, for a DOM query's matching (`class_ids`).
    fn initForQuery(scope: *NodeBase, scope_instance: *runtime.Instance) Matcher {
        var matcher = init(scope, scope_instance);
        matcher.class_ids = true;
        return matcher;
    }

    /// A DOM query call's matcher (DomCall): `initForQuery`'s, from what the
    /// call read once, and with no walk to the root. CSS Scoping 3.1.1 puts
    /// the featureless shadow host above a shadow tree's top-level elements,
    /// so a matcher must know its tree's shadow root - `init` walks up to it
    /// on every call (34 instructions from a leaf in closest-miss). A query
    /// finds it only when a match reaches it: within one tree the only
    /// ShadowRoot a match can reach is that tree's root, because every walk
    /// the matcher makes stays in the scope's tree - closest()'s ancestors
    /// and the combinators' parents stop at the root, :has()'s descendants
    /// and the sibling combinators never cross into a shadow tree, and
    /// :host() matches the host itself, a compound with no combinator
    /// ([ruling match1-3]; tests/dom/match1_query_paths_test.zig). The
    /// general paths keep `initForQuery`, the reference the fast paths are
    /// held to.
    ///
    /// In line, and one literal: the call's words go from its registers into
    /// the matcher (`DomCall`).
    inline fn initForCall(scope: *NodeBase, call: *const DomCall) Matcher {
        return .{
            .scope = scope,
            .document = call.document,
            .html_document = call.context.html_document,
            .quirks = call.context.quirks,
            .reader = call.reader(),
            .class_ids = true,
            .lazy_shadow = true,
            .query_stats = if (debug_checks) (if (call.caches()) |caches| &caches.stats else null) else {},
        };
    }

    /// `node`'s element data, by this call's reader (`reader`): its node
    /// plus a constant. Null for a node that is no element.
    inline fn dataOfIn(self: *const Matcher, node: *NodeBase) ?ElementData {
        if (self.reader.exists()) return self.reader.view(node);
        return dataOf(node);
    }

    /// The shadow root of the tree being matched, and its host: known from
    /// the start (`init`), or - for a DOM query (`lazy_shadow`) - found now
    /// by the walk `initForCall` leaves out, on the rare paths that need
    /// the root itself (:host:has()). Null outside a shadow tree.
    fn treeShadow(self: *const Matcher) ?TreeShadow {
        if (self.shadow_root) |root| return .{ .root = root, .host = self.shadow_host };
        if (!self.lazy_shadow) return null;
        if (debug_checks) if (self.query_stats) |stats| {
            stats.root_walks += 1;
        };
        var root = self.scope;
        while (root.parent_node) |parent| root = parent;
        if (!isShadowRoot(root)) return null;
        return .{ .root = root, .host = hostOf(root) };
    }

    const TreeShadow = struct { root: *NodeBase, host: ?*NodeBase };

    /// querySelector's candidates are the scope's descendants. A selector of
    /// one simple selector takes a fast path that answers exactly as the full
    /// matcher would, without its per-element machinery.
    fn matchesForQuery(self: *const Matcher, node: *NodeBase, list: *const SelectorList, fast: FastPath) bool {
        // Its own switch, not testCandidate's for each kind: expanded seven
        // times here it kept matchesFiltered out of line, and querySelectorAll
        // with a combinator read more instructions ([ruling match1-14]).
        // With the call's reader, the element's view is made straight from
        // scalars, never through an optional (element_data.NodeReader.viewOf
        // says why: a store-forwarding stall on every element).
        if (self.reader.exists()) switch (fast) {
            .none => return self.matchesList(.{ .node = node }, list),
            .all => return true,
            else => {
                if (node.node_type != ELEMENT_NODE) return false;
                const data = self.reader.viewOf(node);
                return switch (fast) {
                    .filtered => |filter| self.passesFilter(data, filter) and
                        @call(.always_inline, matchesFiltered, .{ self, node, &list.selectors[0], data }),
                    .tag => |tag| self.matchesType(data, tag.name, tag.lower_name, .any),
                    .class => |name| self.hasClass(data, name),
                    .id => |id| idIs(self.quirks, data, id),
                    .attribute => |attribute| self.matchesAttribute(data, attribute),
                    .none, .all => invariant.fail(@src(), "the outer switch answered .none and .all"),
                };
            },
        };
        return switch (fast) {
            .none => self.matchesList(.{ .node = node }, list),
            // The subject filter rejects most elements: inline, with the
            // element's data read once for it and the subject compound.
            // matchesFiltered inline here by force ([ruling match1-16]):
            // matches() and closest() call it too, and with more than one
            // caller LLVM kept it out of line - its own function in the
            // branch stacks of query.qsa-sibling-general (lane match1,
            // x86_64 release build, 8,299 of the samples; inlined into
            // matchesForQuery at main), a call per candidate the filter
            // passes, and that row read 3.6% more instructions.
            .filtered => |filter| if (self.dataOfIn(node)) |data| self.passesFilter(data, filter) and
                @call(.always_inline, matchesFiltered, .{ self, node, &list.selectors[0], data }) else false,
            .all => true,
            .tag => |tag| if (self.dataOfIn(node)) |data| self.matchesType(data, tag.name, tag.lower_name, .any) else false,
            .class => |name| if (self.dataOfIn(node)) |data| self.hasClass(data, name) else false,
            .id => |id| if (self.dataOfIn(node)) |data| idIs(self.quirks, data, id) else false,
            .attribute => |attribute| if (self.dataOfIn(node)) |data| self.matchesAttribute(data, attribute) else false,
        };
    }

    /// One candidate - an element - by the fast path `kind` (`payload` its
    /// FastPath field): one simple selector directly, a subject filter
    /// before the full matcher, or the full matcher.
    inline fn testCandidate(self: *const Matcher, node: *NodeBase, list: *const SelectorList, comptime kind: FastKind, payload: anytype) bool {
        // The call's reader: the view straight from scalars (matchesForQuery).
        switch (kind) {
            .none, .all => {},
            else => if (self.reader.exists()) {
                if (node.node_type != ELEMENT_NODE) return false;
                const data = self.reader.viewOf(node);
                return switch (kind) {
                    .filtered => self.passesFilter(data, payload) and self.matchesFiltered(node, &list.selectors[0], data),
                    .tag => self.matchesType(data, payload.name, payload.lower_name, .any),
                    .class => self.hasClass(data, payload),
                    .id => idIs(self.quirks, data, payload),
                    .attribute => self.matchesAttribute(data, payload),
                    .none, .all => @compileError("testCandidate answers .none and .all before reading data"),
                };
            },
        }
        return switch (kind) {
            .none => self.matchesList(.{ .node = node }, list),
            // The subject filter rejects most elements: inline, with the
            // element's data read once for it and the subject compound.
            .filtered => if (self.dataOfIn(node)) |data| self.passesFilter(data, payload) and
                self.matchesFiltered(node, &list.selectors[0], data) else false,
            .all => true,
            .tag => if (self.dataOfIn(node)) |data| self.matchesType(data, payload.name, payload.lower_name, .any) else false,
            .class => if (self.dataOfIn(node)) |data| self.hasClass(data, payload) else false,
            .id => if (self.dataOfIn(node)) |data| idIs(self.quirks, data, payload) else false,
            .attribute => if (self.dataOfIn(node)) |data| self.matchesAttribute(data, payload) else false,
        };
    }

    /// matches() and closest()'s test of one candidate (lane match1, GitHub
    /// #649, M4): querySelector's (`testCandidate`) through the plan's fast
    /// path, where each went through the full matcher - matchesList,
    /// matchesComplex, matchesCompound and matchesSimple, about 230-255
    /// instructions an element for one class or type selector. Debug builds
    /// count each answer (tree_ordered_map.QueryStats) and check every fast
    /// one against the full matcher's.
    inline fn testForCall(self: *const Matcher, node: *NodeBase, list: *const SelectorList, comptime kind: FastKind, payload: anytype) bool {
        const answer = self.testCandidate(node, list, kind, payload);
        if (debug_checks) self.checkForCall(node, list, kind, answer);
        return answer;
    }

    /// Debug builds: count `answer` by its path, and check a fast one
    /// against the full matcher's.
    fn checkForCall(self: *const Matcher, node: *NodeBase, list: *const SelectorList, comptime kind: FastKind, answer: bool) void {
        if (self.query_stats) |stats| switch (kind) {
            .none => stats.general += 1,
            .filtered => stats.fast_filtered += 1,
            .all => stats.fast_all += 1,
            .tag => stats.fast_tag += 1,
            .class => stats.fast_class += 1,
            .id => stats.fast_id += 1,
            .attribute => stats.fast_attribute += 1,
        };
        invariant.assert(answer == self.matchesList(.{ .node = node }, list), @src());
    }

    const FastKind = std.meta.Tag(FastPath);

    /// A one-selector list's subject compound starts with this type, class or
    /// ID selector: an element failing it fails the selector, so it is
    /// rejected without the full matcher (WebKit's SelectorDataList does the
    /// same with the rightmost compound).
    inline fn passesFilter(self: *const Matcher, data: ElementData, filter: SubjectFilter) bool {
        return switch (filter) {
            .tag => |tag| self.matchesType(data, tag.name, tag.lower_name, .any),
            .class => |name| self.hasClass(data, name),
            .id => |id| idIs(self.quirks, data, id),
        };
    }

    /// `.filtered`, once the subject filter passed: the one complex selector,
    /// with the element's data the filter read (`matchesComplex` read it
    /// again).
    fn matchesFiltered(self: *const Matcher, node: *NodeBase, complex: *const ComplexSelector, data: ElementData) bool {
        const subject: Subject = .{ .node = node };
        if (!self.matchesPastFilter(subject, &complex.compound, data)) return false;
        if (complex.combinators.len == 0 and !complex.is_relative) return true;
        return self.matchesFromSubject(complex, subject);
    }

    /// `matchesFiltered` for an element that matches the subject compound's
    /// simple selector `known`: the list it comes from says so.
    fn matchesFilteredBut(self: *const Matcher, node: *NodeBase, complex: *const ComplexSelector, data: ElementData, known: *const SimpleSelector) bool {
        const subject: Subject = .{ .node = node };
        if (!self.matchesPastFilterBut(known, subject, &complex.compound, data)) return false;
        if (complex.combinators.len == 0 and !complex.is_relative) return true;
        return self.matchesFromSubject(complex, subject);
    }

    /// "Match a selector against an element": any complex selector of the
    /// list.
    fn matchesList(self: *const Matcher, subject: Subject, list: *const SelectorList) bool {
        // In line by its word and not by the compiler's count of its callers: one more of them elsewhere made a call of it here, 24
        // instructions for each selector of a `:not()` that each element is asked (GitHub #915).
        for (list.selectors) |*complex| {
            if (@call(.always_inline, matchesComplex, .{ self, subject, complex })) return true;
        }
        return false;
    }

    fn matchesComplex(self: *const Matcher, subject: Subject, complex: *const ComplexSelector) bool {
        // The subject compound first: most elements fail it, and then no
        // combinator is walked.
        if (!self.matchesCompound(subject, &complex.compound)) return false;
        if (complex.combinators.len == 0 and !complex.is_relative) return true;
        return self.matchesFromSubject(complex, subject);
    }

    /// The combinators of `complex` (and its anchor, for a relative one)
    /// from `subject`, whose compound matched: the easy loop for easy
    /// combinators (parser.BacktrackingInfo.easy_combinators), the general
    /// walk otherwise.
    inline fn matchesFromSubject(self: *const Matcher, complex: *const ComplexSelector, subject: Subject) bool {
        if (complex.backtracking.easy_combinators and !subject.featureless) return self.matchCombinatorsEasy(complex, subject.node);
        return self.matchCombinators(complex, 0, subject) == .matched;
    }

    /// Selectors 4 17.3 for easy combinators (lane sel667, GitHub #667,
    /// #689, [ruling sel667-9] R3-4): `matchCombinators`' walk in one loop,
    /// with no recursion, result codes, featureless steps or state records -
    /// Blink's EasySelectorChecker (core/css/easy_selector_checker.cc)
    /// matches descendant and child combinators over simple compounds the
    /// same way, beside its general SelectorChecker; WebKit compiles such
    /// selectors (its CSS JIT), Stylo walks them in its general matcher.
    ///
    /// With descendant and child combinators only, a child step that fails
    /// restarts at the closest descendant combinator before it, above the
    /// element that combinator's compound matched (Stylo's
    /// not_matched_restart_from_closest_descendant, `matchCombinators`);
    /// running out of ancestors fails the selector (not_matched_globally).
    /// A parent that is not an element - a document, a fragment, a shadow
    /// root - ends the walk: the general walk's step there is a featureless
    /// host or scoping document, which no easy compound matches
    /// (`featurelessAllows`), and nothing is above it; a restart below it
    /// climbs back to it with as many child steps or more. No easy compound
    /// reads an element's state, so nothing is recorded. Debug builds walk
    /// the general way too and fail on a difference.
    fn matchCombinatorsEasy(self: *const Matcher, complex: *const ComplexSelector, subject: *NodeBase) bool {
        const answer = self.easyWalk(complex, subject);
        if (debug_checks) {
            if (self.state_reads) |reads| reads.easy_chains += 1;
            if (answer != (self.matchCombinators(complex, 0, .{ .node = subject }) == .matched))
                invariant.fail(@src(), "the easy combinator loop answered otherwise than the general matcher");
        }
        return answer;
    }

    fn easyWalk(self: *const Matcher, complex: *const ComplexSelector, subject: *NodeBase) bool {
        const pairs = complex.combinators;
        var index: usize = 0;
        var element = subject;
        // The closest descendant combinator walked so far, and the element
        // its compound matched: where a failed child step restarts.
        var restart_index: usize = 0;
        var restart_element: ?*NodeBase = null;
        while (index < pairs.len) {
            const pair = &pairs[index];
            switch (pair.combinator) {
                .Descendant => {
                    // A style rule's class is looked up by its name: once for the walk, and not for each element that it comes to.
                    const named: ?AskedClass = if (self.class_ids) null else .of(self, &pair.compound);
                    var ancestor = element;
                    while (true) {
                        ancestor = elementParent(ancestor) orelse return false;
                        if (named) |*class| if (!class.mayBeOf(self, ancestor)) continue;
                        if (self.matchesEasyCompound(ancestor, &pair.compound)) break;
                    }
                    restart_index = index;
                    restart_element = ancestor;
                    element = ancestor;
                },
                .Child => {
                    const parent = elementParent(element) orelse return false;
                    if (!self.matchesEasyCompound(parent, &pair.compound)) {
                        element = restart_element orelse return false;
                        index = restart_index;
                        continue;
                    }
                    element = parent;
                },
                .NextSibling, .SubsequentSibling => invariant.fail(@src(), "easy combinators are descendant and child ones"),
            }
            index += 1;
        }
        return true;
    }

    /// The first class of a compound that a walk asks each element for, by
    /// the number of its name (attribute_values.Table).
    const AskedClass = struct {
        table: *attribute_values.Table,
        token: attribute_values.ValueId,

        /// Null where there is no class, or its name has no record: a list of
        /// several classes that nobody has read has none for its names yet.
        fn of(matcher: *const Matcher, compound: *const CompoundSelector) ?AskedClass {
            if (!matcher.reader.exists()) return null;
            const name = for (compound.simple_selectors) |*simple| {
                if (simple.* == .Class) break simple.Class.class_name;
            } else return null;
            const table = attribute_values.classTable(matcher.reader.scope) orelse return null;
            if (!matcher.quirks) return .{ .table = table, .token = table.findForStyle(name) orelse return null };
            var buffer: [256]u8 = undefined;
            if (name.len > buffer.len) return null;
            return .{ .table = table, .token = table.find(std.ascii.lowerString(buffer[0..name.len], name)) orelse return null };
        }

        /// Whether `node` has it: true too where its classes cannot be read.
        inline fn mayBeOf(self: *const AskedClass, matcher: *const Matcher, node: *const NodeBase) bool {
            const id = matcher.reader.classIdOf(node);
            if (id == .empty) return false;
            if (matcher.quirks) return self.table.hasFoldedToken(id, self.token) catch true;
            if (id.isOneToken()) return id == self.token;
            return self.table.hasToken(id, self.token) catch true;
        }
    };

    /// An easy compound (parser's `easyCompound`: type, `*`, class and ID
    /// selectors) against the element `node`.
    inline fn matchesEasyCompound(self: *const Matcher, node: *NodeBase, compound: *const CompoundSelector) bool {
        const simples = compound.simple_selectors;
        // `*` alone matches every element, with no element data to read.
        if (simples.len == 1 and simples[0] == .Universal) return true;
        // The call's reader: the view straight from scalars (matchesCompound).
        const data = if (self.reader.exists()) self.reader.viewOf(node) else (dataOf(node) orelse return false);
        for (simples) |*simple| {
            const ok = switch (simple.*) {
                .Universal => true,
                .Type => |*type_selector| self.matchesType(data, type_selector.tag_name, type_selector.lower_name, type_selector.namespace),
                .Class => |*class| self.hasClass(data, class),
                .Id => |*id| idIs(self.quirks, data, id.id),
                else => invariant.fail(@src(), "an easy compound holds type, *, class and ID selectors"),
            };
            if (!ok) return false;
        }
        return true;
    }

    /// Selectors 4 17.3 "match a complex selector against an element", from
    /// the compound at `index` (0 is the subject, k the compound left of
    /// combinator k-1) against `subject`, then the combinators to its left.
    /// A relative selector's last step is its anchor (3.4).
    fn matchChain(self: *const Matcher, complex: *const ComplexSelector, index: usize, subject: Subject) Result {
        const compound = if (index == 0) &complex.compound else &complex.combinators[index - 1].compound;
        if (!(if (index == 0) self.matchesCompound(subject, compound) else self.matchesNonSubject(subject, compound))) return .not_matched_restart_from_closest_later_sibling;
        return self.matchCombinators(complex, index, subject);
    }

    /// `matchesCompound` for a compound left of a combinator: a :has() it
    /// evaluates makes a non-subject anchor (`StateReads.non_subject`).
    fn matchesNonSubject(self: *const Matcher, subject: Subject, compound: *const CompoundSelector) bool {
        const reads = self.state_reads orelse return self.matchesCompound(subject, compound);
        reads.non_subject += 1;
        defer reads.non_subject -= 1;
        return self.matchesCompound(subject, compound);
    }

    /// `matchesList` for a list matched against other elements than the
    /// one whose style is resolved through it (:nth-child(of S) against the
    /// siblings, :host(S) against the host from its shadow tree).
    fn matchesListNonSubject(self: *const Matcher, subject: Subject, list: *const SelectorList) bool {
        const reads = self.state_reads orelse return self.matchesList(subject, list);
        reads.non_subject += 1;
        defer reads.non_subject -= 1;
        return self.matchesList(subject, list);
    }

    /// The rest of matchChain, once the compound at `index` matched `subject`.
    fn matchCombinators(self: *const Matcher, complex: *const ComplexSelector, index: usize, subject: Subject) Result {
        if (index == complex.combinators.len) {
            if (!complex.is_relative) return .matched;
            return self.matchAnchor(complex.initial_combinator orelse .Descendant, subject);
        }
        const combinator = complex.combinators[index].combinator;
        // A style match through a sibling combinator reads the subject's
        // earlier siblings: its parent's children are affected by adjacent
        // rules (Blink's SelectorChecker: SetChildrenAffectedByDirect/
        // IndirectAdjacentRules). Here, once per subject, and out of line:
        // a query's loop keeps the code it had (tests/perf's
        // dom.query-selector-all).
        if (self.state_reads) |reads| recordAdjacent(reads, subject, combinator);
        var related = self.relatedElement(combinator, subject);
        while (related != .none) {
            const candidate = related.subject();
            const result = self.matchChain(complex, index + 1, candidate);
            switch (result) {
                .matched, .not_matched_globally => return result,
                else => {},
            }
            switch (combinator) {
                .NextSibling => return result,
                .Child => return .not_matched_restart_from_closest_descendant,
                .SubsequentSibling => if (result == .not_matched_restart_from_closest_descendant) return result,
                .Descendant => {},
            }
            related = self.relatedElement(combinator, candidate);
        }
        return candidateNotFound(combinator);
    }

    /// A relative selector's leftmost compound matched `subject`: does the
    /// anchor relate to it by `combinator`? The anchor is one more compound,
    /// matched by identity, reached through the same loop.
    fn matchAnchor(self: *const Matcher, combinator: Combinator, subject: Subject) Result {
        const anchor = self.anchor orelse return .not_matched_globally;
        var related = self.relatedElement(combinator, subject);
        while (related != .none) {
            const candidate = related.subject();
            if (candidate.node == anchor and candidate.featureless == self.anchor_featureless) return .matched;
            switch (combinator) {
                .NextSibling => return .not_matched_restart_from_closest_later_sibling,
                .Child => return .not_matched_restart_from_closest_descendant,
                .SubsequentSibling, .Descendant => {},
            }
            related = self.relatedElement(combinator, candidate);
        }
        return candidateNotFound(combinator);
    }

    /// Stylo: no element to try is a global failure for an ancestor
    /// combinator, and sends a sibling combinator back to the closest
    /// descendant combinator.
    fn candidateNotFound(combinator: Combinator) Result {
        return switch (combinator) {
            .NextSibling, .SubsequentSibling => .not_matched_restart_from_closest_descendant,
            .Child, .Descendant => .not_matched_globally,
        };
    }

    /// The element `combinator` relates to `from` - for a combinator that
    /// tries several, called again on its last answer for the next one
    /// (descendant: the next ancestor; subsequent sibling: the next earlier
    /// sibling).
    fn relatedElement(self: *const Matcher, combinator: Combinator, from: Subject) Related {
        return switch (combinator) {
            .Child, .Descendant => self.parentElement(from),
            .NextSibling, .SubsequentSibling => if (from.featureless) .none else .of(previousElementSibling(from.node) orelse return .none, false),
        };
    }

    /// The parent element for combinators: in the shadow tree being matched,
    /// a top-level element's parent is the featureless host (CSS Scoping
    /// 3.1.1), and nothing is above the host.
    fn parentElement(self: *const Matcher, from: Subject) Related {
        if (from.featureless) return .none;
        const parent = from.node.parent_node orelse return .none;
        if (parent.node_type == ELEMENT_NODE) return .of(parent, false);
        return self.parentAboveTree(parent);
    }

    /// `parentElement` past a tree's top-level element: the featureless
    /// shadow host, or a scoping root document. Out of line, so that
    /// parentElement - every ancestor combinator's step - stays small
    /// enough to inline into relatedElement and matchCombinators: with M1's
    /// shadow-root test inline it was not, and querySelectorAll('.title ~
    /// .link') read 4.6% more instructions (lane match1, Linux cost job;
    /// [ruling match1-14]).
    noinline fn parentAboveTree(self: *const Matcher, parent: *NodeBase) Related {
        if (self.shadow_root) |root| if (parent == root) {
            if (self.shadow_host) |host| return .of(host, true);
        };
        // A DOM query's tree's shadow root, met here rather than looked for
        // up front: the only ShadowRoot a match reaches is that tree's root
        // (`initForCall`).
        if (self.lazy_shadow and parent.node_type == DOCUMENT_FRAGMENT_NODE and isShadowRoot(parent)) {
            if (hostOf(parent)) |host| return .of(host, true);
        }
        // Cascade 6 3.5.4: a document that is a scoping root (an implicit
        // scope with no owner element) is above its document element, for
        // :scope alone (scope-implicit-constructed-document.html: `> html`
        // matches the root element, `:scope` no element).
        if (self.scoped and parent == self.scope and parent.node_type == DOCUMENT_NODE) return .of(parent, true);
        return .none;
    }

    // ========================================================================
    // Compounds and simple selectors
    // ========================================================================

    fn matchesCompound(self: *const Matcher, subject: Subject, compound: *const CompoundSelector) bool {
        if (subject.featureless) return self.matchesFeaturelessCompound(subject, compound);
        // `*` alone matches every element, with no element data to read.
        if (compound.simple_selectors.len == 1 and compound.simple_selectors[0] == .Universal and
            compound.simple_selectors[0].Universal.namespace == .any) return true;
        if (subject.node.node_type != ELEMENT_NODE) return false;
        // The reader's view goes straight into the compound's tests; the
        // no-reader path (matches(), one element) through the optional.
        if (self.reader.exists()) return self.matchesCompoundData(subject, compound, self.reader.viewOf(subject.node));
        const data = dataOf(subject.node) orelse return false;
        return self.matchesCompoundData(subject, compound, data);
    }

    /// `matchesCompound` for an element whose data the caller read. Inline:
    /// every compound of every complex selector comes through here, :has()'s
    /// and :is()'s included, and the call cost them 1-4% of their
    /// instructions.
    inline fn matchesCompoundData(self: *const Matcher, subject: Subject, compound: *const CompoundSelector, data: ElementData) bool {
        return self.matchesSimples(subject, compound, compound.simple_selectors, data);
    }

    /// `matchesCompoundData` for an element that passed the compound's
    /// subject filter, which is its first simple selector (selector.cache
    /// SubjectFilter.of): the rest of them.
    inline fn matchesPastFilter(self: *const Matcher, subject: Subject, compound: *const CompoundSelector, data: ElementData) bool {
        return self.matchesSimples(subject, compound, compound.simple_selectors[1..], data);
    }

    /// `matchesPastFilter` for an element that matches `known`, one of them.
    inline fn matchesPastFilterBut(self: *const Matcher, known: *const SimpleSelector, subject: Subject, compound: *const CompoundSelector, data: ElementData) bool {
        return self.matchesSimplesBut(known, subject, compound, compound.simple_selectors[1..], data);
    }

    inline fn matchesSimples(self: *const Matcher, subject: Subject, compound: *const CompoundSelector, simples: []const SimpleSelector, data: ElementData) bool {
        return self.matchesSimplesBut(null, subject, compound, simples, data);
    }

    /// `matchesSimples` without `known`, a simple selector the element is known
    /// to match, or null.
    inline fn matchesSimplesBut(self: *const Matcher, known: anytype, subject: Subject, compound: *const CompoundSelector, simples: []const SimpleSelector, data: ElementData) bool {
        for (simples) |*simple| {
            if (@TypeOf(known) != @TypeOf(null)) if (simple == known) continue;
            // The kinds most compounds are made of tested here, the rest
            // through matchesSimple's out-of-line switch (lane sel667,
            // GitHub #667, [ruling sel667-3] B3b): the call and its dispatch
            // were about 10 M instructions of a documentation page's
            // restyle. Each answers as matchesSimple's arm for it does.
            const ok = switch (simple.*) {
                .Type => |*type_selector| self.matchesType(data, type_selector.tag_name, type_selector.lower_name, type_selector.namespace),
                .Class => |*class| if (self.class_ids) classIs(.of(self), self.quirks, data, class) else self.hasClassToken(data, class.class_name),
                .Id => |*id| idIs(self.quirks, data, id.id),
                .NamespaceURI => |*constraint| namespaceMatches(data, constraint.uri),
                else => self.matchesSimple(subject.node, data, simple),
            };
            if (!ok) return false;
        }
        // Quirks Mode 4.1: in quirks mode such a compound "must not match
        // elements that would not also match the :any-link selector".
        if (compound.active_hover_quirk and self.quirks) return element_data.isHyperlink(data);
        return true;
    }

    /// Selectors 4 3.2.1: a compound matches a featureless element only if
    /// all its simple selectors are allowed to match it (`featurelessAllows`)
    /// and do - :host and :host(), :scope for its scoping root, the logical
    /// combinations of allowed selectors, and :has() beside one of those.
    fn matchesFeaturelessCompound(self: *const Matcher, subject: Subject, compound: *const CompoundSelector) bool {
        if (!featurelessAllows(compound)) return false;
        for (compound.simple_selectors) |*simple| {
            const kind = switch (simple.*) {
                // featurelessAllows decided whether the default namespace
                // prevents the match.
                .NamespaceURI => continue,
                // CSS Scoping 3.1.1: `:host::before` styles the host's
                // ::before - the pseudo-element the style engine resolves
                // (pseudo_target), as matchesSimple accepts it for an
                // ordinary subject. Chrome, Firefox and Safari apply it
                // (css/css-shadow/keyframes-006.html).
                .PseudoElement => |pseudo| {
                    const wanted = self.pseudo_target orelse return false;
                    if (!pseudoTargetMatches(wanted, pseudo, subject.node)) return false;
                    continue;
                },
                .PseudoClass => |pseudo| pseudo.kind,
                else => return false,
            };
            // What a host is beside the host of the tree is not in the paths of
            // the tree's elements, which other trees' have too
            // (style/match_sharing.zig): a match that asks for it is each
            // element's own. (A list's parts say it for themselves.)
            switch (kind) {
                .Host => |argument| if (argument != null) if (self.state_reads) |reads| {
                    reads.beyond_path = true;
                },
                .Has, .Scope => if (self.state_reads) |reads| {
                    reads.beyond_path = true;
                },
                else => {},
            }
            const ok = switch (kind) {
                // A featureless document (a scoping root, parentElement) is
                // no shadow host.
                .Host => |argument| if (subject.node.node_type != ELEMENT_NODE) false else if (argument) |list| self.hostMatches(subject.node, list) else true,
                .Is, .Where => |list| if (list.isDeep()) self.matchesParent(subject, list) else self.matchesList(subject, list),
                // 3.2.1: "logical combination pseudo-classes, if their
                // argument selector is allowed to match it" -
                // featurelessAllows checked that, so `:not(:host(.nope))`
                // matches the host and `:not(.foo:host)` never does
                // (css/selectors/featureless-006.html: Chrome and Firefox).
                .Not => |list| !self.matchesList(subject, list),
                .Has => |list| blk: {
                    if (self.state_reads) |reads| recordHostHas(reads, subject.node);
                    // Through the open HasCache, as matchesSimple's :has().
                    if (self.has_cache) |cache| {
                        const shadow = self.treeShadow() orelse break :blk false;
                        if (shadow.host != subject.node) break :blk false;
                        if (self.isCheck()) break :blk self.matchesHostHas(subject, list);
                        break :blk if (self.state_reads == null) self.matchesHasQueried(cache, subject.node, shadow.root, list) else self.matchesHasCached(cache, subject.node, shadow.root, list);
                    }
                    break :blk self.matchesHostHas(subject, list);
                },
                // Cascade 6 3.5.1: ":scope ... match[es] the @scope rule's
                // scoping root, including the featureless shadow host when
                // that host is the scoping root."
                .Scope => self.scoped and self.scope == subject.node,
                else => false,
            };
            if (!ok) return false;
        }
        return true;
    }

    /// CSS Shadow 1 3.1.1: "the shadow host also appears in its shadow tree,
    /// with the contents of the shadow tree treated as its children" - a
    /// `:host:has()` anchors its relative selectors at the featureless host
    /// and finds them in the host's shadow tree, where the host has no
    /// siblings (css/selectors/invalidation/host-has-shadow-tree-element-at-
    /// {subject,nonsubject}-position.html, featureless-006.html: Chrome and
    /// Safari).
    /// The walk alone, with no HasCache open: the code it was before #622
    /// (GitHub #636), as matchesHas.
    fn matchesHostHas(self: *const Matcher, subject: Subject, list: *const SelectorList) bool {
        const shadow = self.treeShadow() orelse return false;
        if (shadow.host != subject.node) return false;
        var anchored = self.*;
        anchored.anchor = subject.node;
        anchored.anchor_featureless = true;
        return anchored.shadowRelativeMatches(shadow.root, list);
    }

    /// matchesHostHas's walk of the shadow tree `root` of `host`, its
    /// matches' reads recorded in `reads`, for matchesHasCached. Inline, as
    /// walkHasWith.
    inline fn walkHostHasWith(self: *const Matcher, root: *NodeBase, host: *NodeBase, list: *const SelectorList, reads: ?*StateReads) bool {
        var anchored = self.*;
        anchored.state_reads = reads;
        anchored.anchor = host;
        anchored.anchor_featureless = true;
        return anchored.shadowRelativeMatches(root, list);
    }

    /// `list`'s relative selectors in the shadow tree `root`, with this
    /// matcher anchored at its featureless host.
    inline fn shadowRelativeMatches(anchored: *const Matcher, root: *NodeBase, list: *const SelectorList) bool {
        for (list.selectors) |*relative| {
            switch (relative.initial_combinator orelse .Descendant) {
                .Descendant, .Child => {
                    var walk = Walk.init(root);
                    while (walk.next()) |candidate| {
                        if (anchored.matchesComplex(.{ .node = candidate }, relative)) return true;
                    }
                },
                .NextSibling, .SubsequentSibling => {},
            }
        }
        return false;
    }

    fn matchesSimple(self: *const Matcher, node: *NodeBase, data: ElementData, simple: *const SimpleSelector) bool {
        return switch (simple.*) {
            // CSSOM's unresolved AST never reaches matching: stylesheet
            // build resolves it; DOM parsing lowers & to :where(:scope).
            .Nesting => false,
            .Universal => |universal| universal.namespace == .any or data.namespaceSlice() == null,
            .Type => |type_selector| self.matchesType(data, type_selector.tag_name, type_selector.lower_name, type_selector.namespace),
            .Class => |*class| self.hasClass(data, class),
            .Id => |id| idIs(self.quirks, data, id.id),
            .Attribute => |attribute| blk: {
                if (self.mentions) |mentions| self.recordValueRead(mentions, data, attribute);
                break :blk self.matchesAttribute(data, attribute);
            },
            .NamespaceURI => |constraint| namespaceMatches(data, constraint.uri),
            .NamespacedAttribute => |attribute| blk: {
                if (self.mentions) |mentions| self.recordValueRead(mentions, data, &attribute.attribute);
                break :blk self.matchesNamespacedAttribute(data, &attribute.attribute, attribute.uri);
            },
            .PseudoClass => |*pseudo| self.matchesPseudoClassRead(node, data, pseudo.kind),
            // A pseudo-element is no element of the tree - except to the
            // style engine resolving that pseudo-element's style, for which
            // the compound's other simple selectors match its originating
            // element.
            .PseudoElement => |pseudo| if (self.pseudo_target) |wanted| pseudoTargetMatches(wanted, pseudo, node) else false,
        };
    }

    /// The match asks for the value of an attribute that the element has: where
    /// that is not its path's (style/match_sharing.zig, `Mentions.Told`), it is
    /// read beyond the path. An element without the attribute answers by its
    /// path, which says that it has none.
    noinline fn recordValueRead(self: *const Matcher, mentions: *Mentions, data: ElementData, attribute: *const AttributeSelector) void {
        const reads = self.state_reads orelse return;
        if (reads.beyond_path or attribute.matcher == .Presence or mentions.keepsValue(attribute.lower_name)) return;
        var it = data.attributeIterator();
        while (it.nextName()) |name| if (std.ascii.eqlIgnoreCase(name.local_name, attribute.lower_name)) {
            reads.beyond_path = true;
            return;
        };
    }

    /// HTML 4.16.2: an HTML element in an HTML document compares the type
    /// selector converted to ASCII lowercase; every other element its
    /// original case. Both are identical-to comparisons.
    fn matchesType(self: *const Matcher, data: ElementData, name: []const u8, lower_name: []const u8, namespace: selector.NamespaceConstraint) bool {
        if (namespace == .none and data.namespaceSlice() != null) return false;
        const local = data.localName();
        // A name written in lowercase is both forms: no namespace test.
        if (lower_name.ptr == name.ptr) return sameName(local, name);
        const wanted = if (self.html_document and isHtml(data)) lower_name else name;
        return sameName(local, wanted);
    }

    /// Selectors 4 6.6: one of the element's classes (its class attribute
    /// split on ASCII whitespace) is `name`.
    ///
    /// A DOM query (`class_ids`) reads the class value's token list and
    /// compares ids (lane nd2 batch 3): the element's class value is a record
    /// id whose flags say whether it is one token (then it is its own class:
    /// one compare, no table read), else its record's ClassNames hold its
    /// tokens' ids, split once per distinct value (Blink's
    /// ElementData::ClassNames().Contains(selector.Value()), a scan of the
    /// SpaceSplitString's vector). In quirks mode both sides are the ASCII
    /// lowercase (Blink's SetClassFoldingCase and SetValue(value,
    /// match_lower_case)). The style engine's matching reads the same tokens
    /// (`hasClassToken`, GitHub #315).
    fn hasClass(self: *const Matcher, data: ElementData, class: *const selector.ClassSelector) bool {
        if (!self.class_ids) return self.hasClassToken(data, class.class_name);
        return classIs(.of(self), self.quirks, data, class);
    }

    /// The style engine's class check (GitHub #315): the element's class
    /// value's tokens, as a DOM query's (`hasClass`), compared with the
    /// table's record of `name` - found, never interned, and written to no
    /// selector. A style rule's compiled selector may be the process-wide UA
    /// sheet's, which every Browser's thread reads (ua_sheet.zig), so its
    /// class operand cell, a weak per-table cache for the query matcher
    /// (selector.ClassOperand), stays the query matcher's; and interning
    /// each rule's name would park a record for every class of every sheet,
    /// whose churn frees records the cells name. A name with no record is
    /// no element's token: an element's tokens are counted records while
    /// its value's token list lives, which is made before the look-up. Blink
    /// compares the element's SpaceSplitString atoms with the selector's
    /// (SelectorChecker::CheckOne, kClass: ClassNames().Contains(selector.
    /// Value()); core/css/selector_checker.cc, core/dom/space_split_string.h,
    /// Chromium 157.0.8103.51, read for the design). Before, every class
    /// selector the style matcher tried scanned the element's whole class
    /// attribute (`classBytesHave`): 78% of Airbnb's load profile.
    fn hasClassToken(self: *const Matcher, data: ElementData, name: []const u8) bool {
        const id = data.classId();
        if (id == .empty) return false;
        // A class value means its Browser made its values table.
        const table = attribute_values.classTable(data.scope) orelse return classBytesHave(self.quirks, data, name);
        if (!self.quirks) {
            // The tokens first: a look-up then finds every one of them. In a
            // style update the name is looked up once, not per check
            // (`Table.findForStyle`, keyed by the selector's bytes).
            if (!id.isOneToken()) _ = table.classNames(id) catch return classBytesHave(self.quirks, data, name);
            const token = table.findForStyle(name) orelse return false;
            return table.hasToken(id, token) catch classBytesHave(self.quirks, data, name);
        }
        // Quirks mode: both sides ASCII-lowercased (`hasFoldedToken`), the
        // folded name in a buffer of this call's - looked up each time (the
        // kept look-ups are keyed by a selector's own bytes).
        var buffer: [256]u8 = undefined;
        if (name.len > buffer.len) return classBytesHave(self.quirks, data, name);
        const folded = table.foldedOf(id) catch return classBytesHave(self.quirks, data, name);
        if (!folded.isOneToken()) _ = table.classNames(folded) catch return classBytesHave(self.quirks, data, name);
        const token = table.find(std.ascii.lowerString(buffer[0..name.len], name)) orelse return false;
        return table.hasToken(folded, token) catch classBytesHave(self.quirks, data, name);
    }

    /// Selectors 4 6 and 6.4, HTML 4.16.2: an attribute in the selector's
    /// namespace whose name matches - the lowercase name for an attribute of
    /// an HTML element in an HTML document, the name as written otherwise -
    /// and whose value matches.
    ///
    /// Deviation: HTML 4.16.2 compares "the names of attributes that
    /// themselves have namespaces" in their original case; Chrome, Firefox
    /// and Safari all compare the lowercase for those too on an HTML element
    /// in an HTML document (dom/nodes/ParentNode-querySelector-All.html,
    /// `[*|TiTlE]` matching a `title` set with setAttributeNS: PASS in all
    /// three at wpt.fyi cc74d2669f; Gecko's AttrSelectorWithOptionalNamespace
    /// picks `local_name_lower` by the element alone).
    fn matchesAttribute(self: *const Matcher, data: ElementData, attribute: *const AttributeSelector) bool {
        // Whether the element is an HTML element in an HTML document decides
        // the name only when the selector's name has upper case, and the
        // value only for HTML's list without a modifier: read it then.
        const name_cased = attribute.lower_name.ptr != attribute.name.ptr;
        const name_html = name_cased and self.html_document and isHtml(data);
        const wanted = if (name_html) attribute.lower_name else attribute.name;
        if (attribute.namespace == .none) {
            // A query compares the element's attributes as ids
            // (`AttributeOperands`), with the bytes below as its answer.
            if (self.attribute_operands) |operands| {
                if (operands.of(attribute, data.scope)) |found| return self.matchesAttributeByIds(data, attribute, found, name_html);
            }
            return attributeHas(self.html_document, data, attribute);
        }
        var it = data.attributeIterator();
        while (it.nextName()) |name| {
            if (attribute.namespace == .none and name.namespace_uri != null) continue;
            if (!std.mem.eql(u8, name.local_name, wanted)) continue;
            // The value, and its case rule, read only for an attribute that is there.
            const entry: AttributeEntry = .{ .namespace_uri = name.namespace_uri, .prefix = name.prefix, .local_name = name.local_name, .value = it.value() };
            const value_html = name_html or (attribute.html_case_insensitive_value and attribute.case == .default and
                self.html_document and isHtml(data));
            if (matchesValue(attribute, &entry, value_html)) return true;
        }
        return false;
    }

    /// `matchesAttribute` for an attribute selector in no namespace, by the
    /// query's operands: the entry whose name id is the wanted name's (at
    /// most one attribute in no namespace has it), then an exact value
    /// matched case-sensitively by its value id - one record per value in a
    /// Browser, so equal ids are equal bytes - and any other value test over
    /// the value's bytes, as `matchesValue` tests them.
    fn matchesAttributeByIds(self: *const Matcher, data: ElementData, attribute: *const AttributeSelector, operands: *const AttributeOperands.Entry, name_html: bool) bool {
        const name = nameIn(operands.names, name_html) orelse return false;
        const index = data.indexOfNameId(name) orelse return false;
        const value_html = name_html or (attribute.html_case_insensitive_value and attribute.case == .default and
            self.html_document and isHtml(data));
        // No attribute's value is `.none`.
        if (operands.exact and !valueIsInsensitive(attribute, value_html, null)) return data.recordedValueIdAt(index) == operands.value;
        const entry: AttributeEntry = .{
            .namespace_uri = null,
            .prefix = null,
            .local_name = if (name_html) attribute.lower_name else attribute.name,
            .value = data.valueAt(index) orelse return false,
        };
        return matchesValue(attribute, &entry, value_html);
    }

    /// CSS Namespaces 3 section 6: a named prefix constrains the attribute's
    /// expanded name. This path is entered only by the new resolved-URI arm.
    fn matchesNamespacedAttribute(self: *const Matcher, data: ElementData, attribute: *const AttributeSelector, uri: []const u8) bool {
        const name_cased = attribute.lower_name.ptr != attribute.name.ptr;
        const name_html = name_cased and self.html_document and isHtml(data);
        const wanted = if (name_html) attribute.lower_name else attribute.name;
        const entry = data.findAttribute(if (uri.len == 0) null else uri, wanted) orelse return false;
        const value_html = name_html or (attribute.html_case_insensitive_value and attribute.case == .default and
            self.html_document and isHtml(data));
        return matchesValue(attribute, &entry, value_html);
    }

    // ========================================================================
    // Pseudo-classes
    // ========================================================================

    /// matchesPseudoClass, recording for the style engine which document
    /// singletons were consulted so unaffected elements stay cached across
    /// focus/hover/active/target moves (Blink's AffectedBy* flags).
    fn matchesPseudoClassRead(self: *const Matcher, node: *NodeBase, data: ElementData, kind: PseudoClassKind) bool {
        if (self.state_reads) |reads| switch (kind) {
            // (Their arguments say what they read: `recordPseudoClassRead`. `&` is one of these.)
            .Is, .Where, .Not => {},
            else => recordPseudoClassRead(reads, node, kind),
        };
        // In line by its word, as `matchesList`: every element that a query or a
        // rule asks for a pseudo-class comes by. With one caller more it was a
        // call, and `li:first-child` a tenth dearer (StyleMatcher.askStates).
        return @call(.always_inline, matchesPseudoClass, .{ self, node, data, kind });
    }

    /// Whether `node` is the link that a picture shows as visited (`StateReads.visited`).
    fn takesForVisited(self: *const Matcher, node: *const NodeBase) bool {
        return if (self.state_reads) |reads| reads.visited == node else false;
    }

    fn matchesPseudoClass(self: *const Matcher, node: *NodeBase, data: ElementData, kind: PseudoClassKind) bool {
        const element = instanceOf(node) orelse return false;
        return switch (kind) {
            // 13.1: "the root of the document".
            .Root => if (node.parent_node) |parent| parent.node_type == DOCUMENT_NODE else false,
            .Empty => isEmpty(node),
            // 13.3/13.4: among the element's inclusive siblings - an element
            // with no parent is its own only sibling (all three engines,
            // css/selectors/child-indexed-pseudo-class.html).
            .FirstChild => previousElementSibling(node) == null,
            .LastChild => nextElementSibling(node) == null,
            .OnlyChild => previousElementSibling(node) == null and nextElementSibling(node) == null,
            // View Transitions 1 §3.1: the view transition pseudo-element the
            // style engine resolves (pseudo_target) has no sibling in the
            // view transition tree. It follows only a named view transition
            // pseudo-element, whose originating element is `node`.
            .PseudoElementOnlyChild => if (self.pseudo_target) |wanted| @import("style/hooks.zig").viewTransitionOnlyChild(element, wanted) else false,
            .FirstOfType => self.isEndOfType(node, data, false),
            .LastOfType => self.isEndOfType(node, data, true),
            .OnlyOfType => self.isEndOfType(node, data, false) and self.isEndOfType(node, data, true),
            .NthChild => |pattern| self.matchesNthChild(node, pattern, false),
            .NthLastChild => |pattern| self.matchesNthChild(node, pattern, true),
            .NthOfType => |pattern| matchesNth(self.typeIndex(node, data, false), pattern),
            .NthLastOfType => |pattern| matchesNth(self.typeIndex(node, data, true), pattern),

            // (In line for the same reason: a call was a twentieth of `:is()`.)
            .Not => |list| !@call(.always_inline, matchesList, .{ self, Subject{ .node = node }, list }),
            .Is, .Where => |list| if (list.isDeep()) self.matchesParent(.{ .node = node }, list) else @call(.always_inline, matchesList, .{ self, Subject{ .node = node }, list }),
            // An open HasCache (a style update, a reader scope, a query that
            // keeps :has() results) takes its own path, so that the walk
            // alone costs one test here and is the code it was before #622
            // (GitHub #636: 7 instructions a call and about one an element
            // walked on a subject-only query).
            .Has => |list| if (self.isCheck()) self.matchesHas(node, list) else if (self.has_cache) |cache|
                (if (self.state_reads == null) self.matchesHasQueried(cache, node, null, list) else self.matchesHasCached(cache, node, null, list))
            else
                self.matchesHas(node, list),
            .Scope => self.matchesScope(node),
            // Only the featureless host matches it (matchesFeaturelessCompound).
            .Host => false,
            .Lang => |ranges| self.matchesLang(node, ranges),

            .Dir => |direction| switch (direction) {
                .ltr => html_pseudo_classes.matches(element, .dir_ltr),
                .rtl => html_pseudo_classes.matches(element, .dir_rtl),
                .other => false,
            },
            // HTML 4.16.3, through the states the Document keeps
            // (dom.pointer_states): only selectors using them pay for them.
            .Hover => forced(element, .hover) or html_pseudo_classes.matches(element, .hover),
            .Active => forced(element, .active) or html_pseudo_classes.matches(element, .active),
            // The focus state of the element's top-level traversable
            // (html.focus), through the hook Document installs.
            .Focus => forced(element, .focus) or focus_matching.matchesFocus(element),
            .FocusWithin => forced(element, .focus_within) or focus_matching.matchesFocusWithin(element),
            .FocusVisible => forced(element, .focus_visible) or focus_matching.matchesFocusVisible(element),
            // HTML 4.13.7.5: the identifier is in the element's states set.
            .State => |name| custom_elements.matchesState(element, name),
            .Defined => custom_elements.isDefined(element),
            // Selectors 4 8.2 / HTML: the document's target element.
            .Target => forced(element, .target) or if (self.document) |document| target_element.get(document) == element else false,
            .AnyLink => element_data.isHyperlink(data),
            .Link => element_data.isHyperlink(data) and !self.takesForVisited(node),
            .Visited => forced(element, .visited) or self.takesForVisited(node) or html_pseudo_classes.matches(element, .visited),
            .Enabled => forced(element, .enabled) or html_pseudo_classes.matches(element, .enabled),
            .Disabled => forced(element, .disabled) or html_pseudo_classes.matches(element, .disabled),
            .ReadOnly => forced(element, .read_only) or html_pseudo_classes.matches(element, .read_only),
            .ReadWrite => forced(element, .read_write) or html_pseudo_classes.matches(element, .read_write),
            .Checked => forced(element, .checked) or html_pseudo_classes.matches(element, .checked),
            .Valid => forced(element, .valid) or html_pseudo_classes.matches(element, .valid),
            .Invalid => forced(element, .invalid) or html_pseudo_classes.matches(element, .invalid),
            .Default => html_pseudo_classes.matches(element, .default),
            .Indeterminate => forced(element, .indeterminate) or html_pseudo_classes.matches(element, .indeterminate),
            .Required => forced(element, .required) or html_pseudo_classes.matches(element, .required),
            .Optional => forced(element, .optional) or html_pseudo_classes.matches(element, .optional),
            .InRange => forced(element, .in_range) or html_pseudo_classes.matches(element, .in_range),
            .OutOfRange => forced(element, .out_of_range) or html_pseudo_classes.matches(element, .out_of_range),
            .PlaceholderShown => forced(element, .placeholder_shown) or html_pseudo_classes.matches(element, .placeholder_shown),
            .Autofill => forced(element, .autofill) or html_pseudo_classes.matches(element, .autofill),
            .UserValid => forced(element, .user_valid) or html_pseudo_classes.matches(element, .user_valid),
            .UserInvalid => forced(element, .user_invalid) or html_pseudo_classes.matches(element, .user_invalid),
            .Open => forced(element, .open) or html_pseudo_classes.matches(element, .open),
            .PopoverOpen => html_pseudo_classes.matches(element, .popover_open),
            .Modal => html_pseudo_classes.matches(element, .modal),
            .Fullscreen => html_pseudo_classes.matches(element, .fullscreen),
            // Nothing is shown in a window of its own (`document.pictureInPictureEnabled` is false), and nothing by the time.
            .PictureInPicture, .Past, .Future => false,
            .ActiveViewTransition => isDocumentElement(node) and @import("style/hooks.zig").inViewTransition(element, null),
            .ActiveViewTransitionType => |types| isDocumentElement(node) and @import("style/hooks.zig").inViewTransition(element, types),
            .Playing => html_pseudo_classes.matches(element, .playing),
            .Paused => html_pseudo_classes.matches(element, .paused),
            .Seeking => html_pseudo_classes.matches(element, .seeking),
            .Buffering => html_pseudo_classes.matches(element, .buffering),
            .Stalled => html_pseudo_classes.matches(element, .stalled),
            .Muted => html_pseudo_classes.matches(element, .muted),
            .VolumeLocked => html_pseudo_classes.matches(element, .volume_locked),
            .Heading => |levels| self.matchesHeading(element, levels),
            // The UA sheet's :-internal-list-box (HTML 15.5.16).
            .InternalListBox => selectKindOf(data) == .list_box,
            // And its quirks sheet's (HTML 15.3.9).
            .InternalFirstInBodyOrCell => margin_quirks.isFirstInBodyOrCell(node),
            .InternalLastInCell => margin_quirks.isLastInCell(node),
            .InternalBlank => margin_quirks.isBlank(node),
            .InternalInHtmlDocument => self.html_document,
        };
    }

    fn isDocumentElement(node: *const NodeBase) bool {
        const parent = node.parent_node orelse return false;
        return parent.node_type == DOCUMENT_NODE;
    }

    /// Selectors 4 8.4 :scope - the scoping root when it is an element. A
    /// document scoping root makes it its document element; a
    /// DocumentFragment or shadow root one matches nothing, as in all three
    /// engines (css/selectors/scope-selector.html: `:scope > div` in a
    /// shadow root or fragment finds nothing) - the spec's "virtual scoping
    /// root" that would be the parent of the fragment's top-level elements
    /// ships nowhere.
    fn matchesScope(self: *const Matcher, node: *NodeBase) bool {
        if (self.scope == node) return true;
        if (self.scoped) return false;
        if (self.scope.node_type == DOCUMENT_NODE) return node.parent_node == self.scope;
        return false;
    }

    /// CSS Scoping 3.2.1 :host(<compound>): the host matches the compound,
    /// as an ordinary element.
    fn hostMatches(self: *const Matcher, host: *NodeBase, list: *const SelectorList) bool {
        return self.matchesListNonSubject(.{ .node = host }, list);
    }

    /// Debug builds: a check of an answer that a style match has by another way. It reports nothing that it reads, so what it finds of a :has() is not kept beside
    /// the answers of those who do: whoever had it from there would not know what it hangs on (GitHub #2688). In any other build there is none.
    // inline: in a build that ships its answer is known as the caller is compiled, and neither asks
    inline fn isCheck(self: *const Matcher) bool {
        return debug_checks and self.state_reads == null and !self.class_ids;
    }

    /// Selectors 4 4.5 :has(): one of the relative selectors matches an
    /// element when anchored at `node`. The walk alone, for a :has()
    /// evaluated with no HasCache open: the code it was before #622 (GitHub
    /// #636) - matchesSimple sends the others to matchesHasCached.
    fn matchesHas(self: *const Matcher, node: *NodeBase, list: *const SelectorList) bool {
        var anchored = self.*;
        anchored.anchor = node;
        anchored.anchor_featureless = false;
        return anchored.relativeMatches(node, list);
    }

    /// `matchesList` of a list that is deep: each of them is asked for an element once, and its answer kept with those of :has(). A rule names its
    /// parent's list in two places, or asks the elements above for it one after another, and so does its parent: each rule around it would be as much work
    /// again as all that are further out, 2 to the 75th for the most that a sheet may have in one another (GitHub #2665). So a match is at most each of those
    /// lists for each of the elements that it comes to.
    noinline fn matchesParent(self: *const Matcher, subject: Subject, list: *const SelectorList) bool {
        // (No extent keeps what a picture takes for visited, which is its own answer, nor one that does not say what was read for it, which a check of a
        // Debug build asks for.)
        if (self.has_cache) |cache| if (cache.of_one_match or (self.state_reads != null and self.state_reads.?.visited == null)) return self.matchesParentIn(cache, subject, list);
        const instance = instanceOf(subject.node) orelse return self.matchesList(subject, list);
        var own: HasCache = .{ .of_one_match = true };
        own.open(instance.ctx.getAllocator());
        defer own.close();
        var with_own = self.*;
        with_own.has_cache = &own;
        return with_own.matchesParentIn(&own, subject, list);
    }

    fn matchesParentIn(self: *const Matcher, cache: *HasCache, subject: Subject, list: *const SelectorList) bool {
        const key: HasCache.Key = .{
            .anchor = subject.node,
            .list = list,
            .scope = self.scope,
            .flags = .{
                .scoped = self.scoped,
                .featureless = subject.featureless,
                .non_subject = if (self.state_reads) |reads| reads.non_subject != 0 else false,
                .checks = if (debug_checks) (if (self.state_reads) |reads| reads.checks else false) else false,
                .says_values = self.mentions != null,
            },
        };
        if (cache.get(key)) |value| {
            if (self.state_reads) |reads| value.giveTo(reads);
            return value.matched;
        }
        // What it reads, apart from what the match read before it: whoever has its answer reads that too.
        var own: StateReads = .{};
        var apart = self.*;
        if (self.state_reads) |reads| {
            own = .within(reads);
            own.visited = reads.visited;
            apart.state_reads = &own;
        }
        const value = HasCache.Value.of(apart.matchesList(subject, list), own);
        if (self.state_reads) |reads| {
            value.giveTo(reads);
            if (debug_checks) {
                reads.new_marks += own.new_marks;
                reads.easy_chains += own.easy_chains;
            }
        }
        cache.put(key, value);
        return value.matched;
    }

    /// `anchor`'s :has(`list`) - the featureless host's, whose shadow tree
    /// `host_root` is, for `:host:has()` - while `cache` is open: a kept
    /// result and the states its walk read, or a walk whose result and
    /// reads are kept. The anchor's own flags were recorded before
    /// (recordHas, recordHostHas), on a hit as on a walk, as all three
    /// engines set theirs before the lookup; the flags a walk sets on the
    /// elements it visits are never cleared
    /// (element_style.ElementStyle.Structure), so a hit needs none of them
    /// again.
    noinline fn matchesHasCached(self: *const Matcher, cache: *HasCache, anchor: *NodeBase, host_root: ?*NodeBase, list: *const SelectorList) bool {
        // Kept only when the :has() is evaluated on an element other than
        // the one being styled - left of a combinator, or in an argument
        // matched against other elements (:nth-child(of S), :host(S)):
        // `.section:has(.flag) .title` asks the same anchor for every title
        // under it (GitHub #622). Not in the subject compound of a style
        // match ([ruling has1-2]): Blink, WebKit and Stylo cache a :has()
        // wherever it is (CheckPseudoHasCacheScope "regardless of the :has()
        // pseudo-class location"; matchHasArgumentSelector;
        // match_relative_selectors), but they restyle a tree in one pass,
        // and Blink shares one walk among nested anchors through its Matched
        // and checked marks. Crane resolves one element at a time: a subject
        // :has() is evaluated once per resolution of its anchor - twice when
        // a ::before, ::after or ::marker rule names it, for the generated
        // check and the pseudo-element - so an entry there would only cost
        // an insert and memory per anchor, never be read. (A query's cache,
        // open only when its list has a :has() outside its subject compound,
        // takes every :has() it asks: matchesHasQueried.)
        if (self.state_reads) |reads| if (reads.non_subject == 0) {
            if (debug_checks) cache.evaluations += 1;
            return if (host_root != null) self.matchesHostHas(.{ .node = anchor, .featureless = true }, list) else self.matchesHas(anchor, list);
        };
        const key: HasCache.Key = .{
            .anchor = anchor,
            .list = list,
            .scope = self.scope,
            .flags = .{ .scoped = self.scoped, .featureless = host_root != null },
        };
        const free = switch (cache.find(key)) {
            .hit => |value| {
                if (debug_checks) {
                    cache.hits += 1;
                    self.checkCachedHas(anchor, host_root, list, value);
                }
                if (self.state_reads) |reads| value.giveTo(reads);
                return value.matched;
            },
            .free => |free| free,
        };
        // The walk's own reads, apart from what this match read before it:
        // what every later match taking the result reads too. A query reads
        // none.
        const kept = cache.count;
        if (debug_checks) cache.evaluations += 1;
        var own: StateReads = .{};
        const walk_reads: ?*StateReads = if (self.state_reads) |reads| blk: {
            own = .within(reads);
            break :blk &own;
        } else null;
        const matched = if (host_root) |root| self.walkHostHasWith(root, anchor, list, walk_reads) else self.walkHasWith(anchor, list, walk_reads);
        // (Whatever its argument asks for: the :has() itself is read beyond the path, as `recordPseudoClassRead` and `matchesFeaturelessCompound` have noted.)
        own.beyond_path = true;
        const value = HasCache.Value.of(matched, own);
        if (self.state_reads) |reads| value.giveTo(reads);
        cache.fillAfter(kept, free, key, value);
        return matched;
    }

    /// matchesHasCached for a DOM query (QueryHas): no StateReads to record
    /// and none to keep, so a result is its one bit, and the function has
    /// none of the style match's branches - on an all-new query each anchor
    /// is a probe, a walk and a fill (GitHub #636).
    noinline fn matchesHasQueried(self: *const Matcher, cache: *HasCache, anchor: *NodeBase, host_root: ?*NodeBase, list: *const SelectorList) bool {
        const key: HasCache.Key = .{
            .anchor = anchor,
            .list = list,
            .scope = self.scope,
            .flags = .{ .scoped = self.scoped, .featureless = host_root != null },
        };
        const free = switch (cache.find(key)) {
            .hit => |value| {
                if (debug_checks) {
                    cache.hits += 1;
                    self.checkCachedHas(anchor, host_root, list, value);
                }
                return value.matched;
            },
            .free => |free| free,
        };
        const kept = cache.count;
        if (debug_checks) cache.evaluations += 1;
        const matched = if (host_root) |root| self.walkHostHasWith(root, anchor, list, null) else self.walkHasWith(anchor, list, null);
        cache.fillAfter(kept, free, key, .{ .matched = matched });
        return matched;
    }

    /// Debug builds: a kept result is what a walk gives now, reading the
    /// same states.
    noinline fn checkCachedHas(self: *const Matcher, anchor: *NodeBase, host_root: ?*NodeBase, list: *const SelectorList, value: HasCache.Value) void {
        var scratch: StateReads = .{};
        var checker = self.*;
        checker.has_cache = null;
        checker.query_stats = null;
        const check_reads: ?*StateReads = if (self.state_reads) |reads| blk: {
            scratch = .within(reads);
            break :blk &scratch;
        } else null;
        const matched = if (host_root) |root| checker.walkHostHasWith(root, anchor, list, check_reads) else checker.walkHasWith(anchor, list, check_reads);
        if (matched != value.matched) invariant.fail(@src(), "a kept :has() result differs from a walk of its argument now");
        scratch.beyond_path = true;
        if (self.state_reads != null and @as(u8, @bitCast(HasCache.Value.of(matched, scratch))) != @as(u8, @bitCast(value)))
            invariant.fail(@src(), "a kept :has() result reads other states than a walk of its argument now");
    }

    /// matchesHas's walk for matchesHasCached, its matches' reads recorded
    /// in `reads`. Inline: one call and one copy of the matcher a :has(), as
    /// matchesHas (a separate function read 24 instructions more per :has()
    /// in lane has1's qsasubject micro case, branch stacks on linux-2).
    inline fn walkHasWith(self: *const Matcher, node: *NodeBase, list: *const SelectorList, reads: ?*StateReads) bool {
        var anchored = self.*;
        anchored.state_reads = reads;
        anchored.anchor = node;
        anchored.anchor_featureless = false;
        return anchored.relativeMatches(node, list);
    }

    /// `list`'s relative selectors, with this matcher anchored at `node`. A
    /// relative selector starting with a descendant or child combinator can
    /// only match inside `node`'s subtree; one starting with a sibling
    /// combinator only among its later siblings and their subtrees.
    inline fn relativeMatches(anchored: *const Matcher, node: *NodeBase, list: *const SelectorList) bool {
        for (list.selectors) |*relative| {
            const combinator = relative.initial_combinator orelse .Descendant;
            const simple_chain = relative.combinators.len == 0;
            switch (combinator) {
                .Descendant, .Child => {
                    if (simple_chain and combinator == .Child) {
                        var child = node.firstChild();
                        while (child) |c| : (child = c.next_sibling) {
                            if (c.node_type == ELEMENT_NODE and anchored.matchesComplex(.{ .node = c }, relative)) return true;
                        }
                        continue;
                    }
                    if (anchored.anyBelowMatches(node, relative)) return true;
                },
                .NextSibling, .SubsequentSibling => {
                    var sibling = nextElementSibling(node);
                    while (sibling) |s| : (sibling = nextElementSibling(s)) {
                        if (anchored.matchesComplex(.{ .node = s }, relative)) return true;
                        if (!simple_chain and anchored.anyBelowMatches(s, relative)) return true;
                        if (simple_chain and combinator == .NextSibling) break;
                    }
                },
            }
        }
        return false;
    }

    /// Whether an element below `root` matches the relative selector `relative`. Each is asked the first simple selector of
    /// its compound in the walk (`WalkFilter`), and the whole selector once it passes: most fail there, where `matchesCompound`
    /// tests it first too, with nothing recorded before it. `article:has(input[disabled])` asked every element of an article
    /// through `matchesComplex`, 130 instructions each (lane sel667, GitHub #689).
    ///
    /// Out of line: the walk and its filter stay in registers, whatever `matchesComplex` needs.
    noinline fn anyBelowMatches(self: *const Matcher, root: *NodeBase, relative: *const ComplexSelector) bool {
        const reader = self.reader;
        if (reader.exists()) if (SubjectFilter.of(&relative.compound)) |filter| switch (filter) {
            inline else => |payload, kind| {
                var own: WalkFilter(kind) = .of(self, payload, reader);
                var walk = Walk.init(root);
                while (walk.next()) |node| {
                    if (own.passes(self, reader, node)) {
                        if (debug_checks) if (self.query_stats) |stats| {
                            stats.has_matches += 1;
                        };
                        if (self.matchesComplex(.{ .node = node }, relative)) return true;
                    } else if (debug_checks) invariant.assert(!self.matchesCompound(.{ .node = node }, &relative.compound), @src());
                }
                return false;
            },
        };
        var walk = Walk.init(root);
        while (walk.next()) |node| if (self.matchesComplex(.{ .node = node }, relative)) return true;
        return false;
    }

    /// 13.3.1 :nth-child(An+B [of S]): the element's 1-based index among its
    /// inclusive siblings - only those matching S, which the element must
    /// match too, with "of S".
    fn matchesNthChild(self: *const Matcher, node: *NodeBase, pattern: NthPattern, from_end: bool) bool {
        if (pattern.of) |of| {
            if (!self.matchesListNonSubject(.{ .node = node }, of)) return false;
            var index: i64 = 1;
            var sibling = if (from_end) nextElementSibling(node) else previousElementSibling(node);
            while (sibling) |s| : (sibling = if (from_end) nextElementSibling(s) else previousElementSibling(s)) {
                if (self.matchesListNonSubject(.{ .node = s }, of)) index += 1;
            }
            return matchesNth(index, pattern);
        }
        if (self.cachedIndices(node)) |indices| return matchesNth(if (from_end) indices.last_child else indices.child, pattern);
        if (self.has_cache) |cache| return matchesNth(if (from_end) placeOf(cache, node, {}, .last_child) else placeOf(cache, node, {}, .child), pattern);
        var index: i64 = 1;
        var sibling = if (from_end) nextElementSibling(node) else previousElementSibling(node);
        while (sibling) |s| : (sibling = if (from_end) nextElementSibling(s) else previousElementSibling(s)) index += 1;
        return matchesNth(index, pattern);
    }

    /// Whether the element is the first (or the last) of its type among its siblings: the next one of it is the answer, which most lists have beside it.
    fn isEndOfType(self: *const Matcher, node: *NodeBase, data: ElementData, from_end: bool) bool {
        if (self.cachedIndices(node)) |indices| return (if (from_end) indices.last_of_type else indices.of_type) == 1;
        var at = node;
        while (true) {
            at = (if (from_end) Places.Kind.last_of_type.next(at) else Places.Kind.of_type.next(at)) orelse return true;
            if (Places.Kind.of_type.counts(data, at)) return false;
        }
    }

    /// The element's index among its inclusive siblings, and of its type,
    /// from either end - O(1) through the query's cache once its parent has
    /// many children. Null to count directly: a short sibling list, no
    /// cache (matches(), closest()), or no memory for one.
    fn cachedIndices(self: *const Matcher, node: *NodeBase) ?NthIndexCache.Indices {
        const cache = self.nth_cache orelse return null;
        if (cache.map.get(node)) |indices| return indices;
        const parent = node.parent_node orelse return null;
        if (!hasManyElementChildren(parent)) return null;
        cache.fill(parent) catch return null;
        return cache.map.get(node);
    }

    /// 13.4: the element's 1-based index among its inclusive siblings of the
    /// same type, from the first (or the last).
    fn typeIndex(self: *const Matcher, node: *NodeBase, data: ElementData, from_end: bool) i64 {
        if (self.cachedIndices(node)) |indices| return if (from_end) indices.last_of_type else indices.of_type;
        // (A query has no places. The count is a loop of its own for it, in which nothing is called: GitHub #2291.)
        if (self.has_cache) |cache| return if (from_end) placeOf(cache, node, data, .last_of_type) else placeOf(cache, node, data, .of_type);
        return countTypeIndex(node, data, from_end);
    }

    fn matchesHeading(self: *const Matcher, element: *runtime.Instance, levels: u9) bool {
        if (self.shadow_root != null) if (self.state_reads) |reads| {
            reads.beyond_path = true;
        };
        return html_pseudo_classes.matches(element, .{ .heading = levels });
    }

    /// Selectors 4 7.2 :lang(): the element's content language matches one
    /// of the ranges by extended filtering (RFC 4647 3.3.2), ASCII
    /// case-insensitively.
    fn matchesLang(self: *const Matcher, node: *NodeBase, ranges: []const []const u8) bool {
        // An element of a shadow tree may have its language from above the host.
        if (self.shadow_root != null) if (self.state_reads) |reads| {
            reads.beyond_path = true;
        };
        const language = self.languageFor(node);
        for (ranges) |range| {
            if (languageRangeMatches(language, range)) return true;
        }
        return false;
    }

    /// `languageOf`, which every :lang() that is matched against the element
    /// asks for: kept while nothing changes, for a style's whole match and, in
    /// an extent, for the elements below.
    fn languageFor(self: *const Matcher, node: *NodeBase) []const u8 {
        if (self.has_cache) |cache| return cache.languages.of(node);
        const reads = self.state_reads orelse return languageOf(node);
        if (reads.language_of != node) {
            reads.language = languageOf(node);
            reads.language_of = node;
        }
        return reads.language;
    }
};

// ============================================================================
// Helpers
// ============================================================================

/// HTML 4.16.2 and Selectors 4 6.1-6.3: the attribute's value against the
/// selector's. `i` is ASCII case-insensitive and `s` identical-to; without
/// one, an attribute (in no namespace) on HTML's list of an HTML element in
/// an HTML document compares ASCII case-insensitively.
fn matchesValue(attribute: *const AttributeSelector, entry: *const AttributeEntry, html: bool) bool {
    const insensitive = valueIsInsensitive(attribute, html, entry.namespace_uri);
    const value = entry.value;
    return switch (attribute.matcher) {
        .Presence => true,
        .Exact => |m| eql(value, m.value, insensitive),
        // 6.2: "If "val" is the empty string then the selector does not
        // represent anything."
        .Prefix => |m| m.value.len != 0 and value.len >= m.value.len and eql(value[0..m.value.len], m.value, insensitive),
        .Suffix => |m| m.value.len != 0 and value.len >= m.value.len and eql(value[value.len - m.value.len ..], m.value, insensitive),
        .Substring => |m| m.value.len != 0 and contains(value, m.value, insensitive),
        // 6.1 [att~=val]: a whitespace-separated word; "If "val" contains
        // whitespace, it will never represent anything ... nor if it is the
        // empty string."
        .Includes => |m| blk: {
            if (m.value.len == 0 or std.mem.indexOfAny(u8, m.value, " \t\n\r\x0C") != null) break :blk false;
            var words = std.mem.tokenizeAny(u8, value, " \t\n\r\x0C");
            while (words.next()) |word| if (eql(word, m.value, insensitive)) break :blk true;
            break :blk false;
        },
        // [att|=val]: exactly val, or val immediately followed by "-".
        .DashMatch => |m| eql(value, m.value, insensitive) or
            (value.len > m.value.len and value[m.value.len] == '-' and eql(value[0..m.value.len], m.value, insensitive)),
    };
}

/// Whether the attribute selector's value matches ASCII case-insensitively:
/// its `i` modifier, or - with no modifier - HTML 4.16.2's list of
/// attributes whose values an HTML element in an HTML document (`html`)
/// compares that way, for an attribute in no namespace.
fn valueIsInsensitive(attribute: *const AttributeSelector, html: bool, namespace_uri: ?[]const u8) bool {
    return switch (attribute.case) {
        .insensitive => true,
        .sensitive => false,
        .default => attribute.html_case_insensitive_value and html and namespace_uri == null,
    };
}

fn eql(a: []const u8, b: []const u8, insensitive: bool) bool {
    return if (insensitive) std.ascii.eqlIgnoreCase(a, b) else std.mem.eql(u8, a, b);
}

fn contains(haystack: []const u8, needle: []const u8, insensitive: bool) bool {
    if (!insensitive) return std.mem.indexOf(u8, haystack, needle) != null;
    return std.ascii.findIgnoreCase(haystack, needle) != null;
}

/// Whether the class attribute value `classes`, split on ASCII whitespace
/// (DOM's ordered set parser), holds `name`.
fn classListHas(classes: []const u8, name: []const u8, insensitive: bool) bool {
    if (name.len == 0 or classes.len < name.len) return false;
    if (insensitive) {
        var words = std.mem.tokenizeAny(u8, classes, " \t\n\r\x0C");
        while (words.next()) |word| if (std.ascii.eqlIgnoreCase(word, name)) return true;
        return false;
    }
    // Find `name` where whitespace or an end bounds it on both sides: a
    // substring search, no tokenizing (the common class attribute holds one
    // or two names).
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, classes, from, name)) |at| {
        const end = at + name.len;
        if ((at == 0 or isAsciiWhitespace(classes[at - 1])) and (end == classes.len or isAsciiWhitespace(classes[end]))) {
            // A name holding whitespace (`.a\ b`) is no token, though its
            // bytes may appear bounded by whitespace ("a b"): Blink's token
            // vector never holds it. Checked on a hit only.
            for (name) |c| if (isAsciiWhitespace(c)) return false;
            return true;
        }
        from = at + 1;
    }
    return false;
}

fn isAsciiWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0C;
}

/// How a DOM query tests a candidate, and the subject filter it uses:
/// decided once per parse and kept with it (selector.cache.QueryPlan; lane
/// match1, M3).
const FastPath = selector.cache.FastPath;
const SubjectFilter = selector.cache.SubjectFilter;
const QueryPlan = selector.cache.QueryPlan;
const Narrowing = selector.cache.Narrowing;

/// :empty: no child that counts for it (`isContent`).
fn isEmpty(node: *NodeBase) bool {
    var child = node.firstChild();
    while (child) |c| : (child = c.next_sibling) if (isContent(c)) return false;
    return true;
}

/// Whether `node`, a child, counts for :empty: "only element nodes and content nodes (such as DOM text nodes, CDATA nodes, and
/// entity references) whose data has a non-zero length must be considered as affecting emptiness; comments, processing
/// instructions, and other nodes must not affect whether an element is considered empty or not" (Selectors 3, 6.6.5.5). So
/// do Blink (selector_checker.cc, kPseudoEmpty), WebKit (SelectorChecker.cpp, PseudoClass::Empty) and Gecko
/// (nsStyleUtil::IsSignificantChild). Selectors 4 would let white space through as well, and none of them does.
///
/// What changes the answer tells the styles that read it: dom/style/invalidation.zig `childListChanged` and `textChanged`.
pub fn isContent(node: *const NodeBase) bool {
    return switch (node.node_type) {
        ELEMENT_NODE => true,
        TEXT_NODE, CDATA_SECTION_NODE => character_data.Data.ofLeaf(node).byteLength() != 0,
        else => false,
    };
}

/// The element's 1-based index among its inclusive siblings of the same
/// type, from the first (or the last), counted.
fn countTypeIndex(node: *NodeBase, data: ElementData, from_end: bool) i64 {
    var index: i64 = 1;
    var sibling = if (from_end) nextElementSibling(node) else previousElementSibling(node);
    while (sibling) |s| : (sibling = if (from_end) nextElementSibling(s) else previousElementSibling(s)) {
        const other = dataOf(s) orelse continue;
        if (sameType(data, other)) index += 1;
    }
    return index;
}

/// Selectors 4, 13.3 and 13.4: the element's 1-based index among its inclusive siblings, or among those of its type (`data` its own), from the first or from the
/// last. While the styles of a page are made it is counted from the place in the same list that was asked for last: an update goes in the order of the tree, so that
/// is a sibling or a few away, and each element of a list of 10,000 counted all before it (GitHub #2258). Nothing is counted further than without it but the same
/// number of steps the other way.
///
/// noinline: its four forms have one call each, and copied into the loops of a query (`Matcher.typeIndex`, `matchesNthChild`) they made each of those dearer.
noinline fn placeOf(cache: *HasCache, node: *NodeBase, data: anytype, comptime kind: Places.Kind) i64 {
    const known = if (node.parent_node) |parent| cache.places.find(parent, data, kind) else null;
    if (known) |last| if (last.node == node) return last.index;
    // To the end that the place is counted from and, where one is known, away from it, a step each.
    var to = node;
    var counted: i64 = 0;
    var away: ?*NodeBase = node;
    var passed: i64 = 0;
    const index = while (true) {
        to = kind.next(to) orelse break counted + 1;
        if (kind.counts(data, to)) counted += 1;
        const last = known orelse continue;
        if (to == last.node) break last.index + counted;
        if (away) |from| {
            away = kind.previous(from);
            if (away) |sibling| {
                if (kind.counts(data, sibling)) passed += 1;
                if (sibling == last.node) break last.index - passed;
            }
        }
    };
    if (known) |last| {
        last.node = node;
        last.index = index;
    } else if (index > Places.worth) cache.places.keep(.{ .parent = node.parent_node orelse return index, .node = node, .index = index, .kind = kind });
    return index;
}

/// Where elements of long lists are among their siblings, one for each list and way of counting: the last that was asked for (`placeOf`). A few, as lists of
/// lists are; the one that was not asked for the longest goes. In an extent of `HasCache`, in which the tree does not change.
const Places = struct {
    /// The latest first.
    items: [8]Place = undefined,
    len: usize = 0,

    /// Elements nearer to their end than this are counted, and leave no place.
    const worth = 16;

    const Place = struct { parent: *const NodeBase, node: *NodeBase, index: i64, kind: Kind };

    const Kind = enum {
        child,
        last_child,
        of_type,
        last_of_type,

        /// The element after `node` on the way to the end that is counted from.
        fn next(comptime kind: Kind, node: *NodeBase) callconv(hot) ?*NodeBase {
            work_counts.add(.siblings_counted);
            return switch (kind) {
                .child, .of_type => previousElementSibling(node),
                .last_child, .last_of_type => nextElementSibling(node),
            };
        }

        fn previous(comptime kind: Kind, node: *NodeBase) callconv(hot) ?*NodeBase {
            work_counts.add(.siblings_counted);
            return switch (kind) {
                .child, .of_type => nextElementSibling(node),
                .last_child, .last_of_type => previousElementSibling(node),
            };
        }

        /// Whether `sibling` counts for an element with `data`: void where all do.
        fn counts(_: Kind, data: anytype, sibling: *NodeBase) callconv(hot) bool {
            if (@TypeOf(data) == void) return true;
            return sameType(data, dataOf(sibling) orelse return false);
        }
    };

    /// The place in `parent`'s list, now the latest.
    fn find(self: *Places, parent: *const NodeBase, data: anytype, kind: Kind) ?*Place {
        for (self.items[0..self.len], 0..) |place, at| if (place.parent == parent and place.kind == kind and kind.counts(data, place.node)) {
            std.mem.copyBackwards(Place, self.items[1 .. at + 1], self.items[0..at]);
            self.items[0] = place;
            return &self.items[0];
        };
        return null;
    }

    fn keep(self: *Places, place: Place) void {
        if (self.len < self.items.len) self.len += 1;
        std.mem.copyBackwards(Place, self.items[1..self.len], self.items[0 .. self.len - 1]);
        self.items[0] = place;
    }
};

/// One query's child indices (Stylo's NthIndexCache, Blink's
/// NthIndexCache): counting an element's earlier siblings for each element
/// of a long sibling list is quadratic in its length, so the first element
/// asked about in such a list fills the indices of all its siblings in one
/// pass. The tree does not change during a query.
const NthIndexCache = struct {
    allocator: std.mem.Allocator,
    map: std.AutoHashMapUnmanaged(*NodeBase, Indices) = .empty,

    const Indices = struct {
        child: i64,
        last_child: i64,
        of_type: i64,
        last_of_type: i64,
    };

    fn deinit(self: *NthIndexCache) callconv(hot) void {
        if (self.map.capacity() != 0) self.map.deinit(self.allocator);
    }

    /// Every element child of `parent`, indexed: forward for the positions
    /// and the running per-type counts, then backward from the totals.
    fn fill(self: *NthIndexCache, parent: *NodeBase) std.mem.Allocator.Error!void {
        var types: std.HashMapUnmanaged(TypeKey, i64, TypeKey.Context, std.hash_map.default_max_load_percentage) = .empty;
        defer types.deinit(self.allocator);
        var total: i64 = 0;
        var child = parent.firstChild();
        while (child) |c| : (child = c.next_sibling) {
            if (c.node_type != ELEMENT_NODE) continue;
            const key = TypeKey.of(c);
            const seen = try types.getOrPut(self.allocator, key);
            if (!seen.found_existing) seen.value_ptr.* = 0;
            seen.value_ptr.* += 1;
            total += 1;
            try self.map.put(self.allocator, c, .{ .child = total, .last_child = 0, .of_type = seen.value_ptr.*, .last_of_type = 0 });
        }
        child = parent.firstChild();
        while (child) |c| : (child = c.next_sibling) {
            if (c.node_type != ELEMENT_NODE) continue;
            const indices = self.map.getPtr(c).?;
            indices.last_child = total - indices.child + 1;
            indices.last_of_type = types.get(TypeKey.of(c)).? - indices.of_type + 1;
        }
    }

    /// An element's type: its local name and namespace (13.4).
    const TypeKey = struct {
        local: []const u8,
        namespace: []const u8,

        fn of(node: *NodeBase) TypeKey {
            const data = dataOf(node) orelse return .{ .local = "", .namespace = "" };
            return .{ .local = data.localName(), .namespace = data.namespaceSlice() orelse "" };
        }

        const Context = struct {
            pub fn hash(_: Context, key: TypeKey) u64 {
                var hasher = std.hash.Wyhash.init(0);
                hasher.update(key.local);
                hasher.update("\x00");
                hasher.update(key.namespace);
                return hasher.final();
            }
            pub fn eql(_: Context, a: TypeKey, b: TypeKey) bool {
                return std.mem.eql(u8, a.local, b.local) and std.mem.eql(u8, a.namespace, b.namespace);
            }
        };
    };
};

/// Whether `parent` has enough element children for the cache to pay: below
/// that, counting siblings directly costs less than filling it.
fn hasManyElementChildren(parent: *NodeBase) bool {
    var count: usize = 0;
    var child = parent.firstChild();
    while (child) |c| : (child = c.next_sibling) {
        if (c.node_type != ELEMENT_NODE) continue;
        count += 1;
        if (count >= 32) return true;
    }
    return false;
}

/// CSS Syntax 3 6: the index is An+B for some integer n >= 0.
pub fn matchesNth(index: i64, pattern: NthPattern) bool {
    const a: i64 = pattern.a;
    const b: i64 = pattern.b;
    if (a == 0) return index == b;
    const diff = index - b;
    // n = diff / a must be a non-negative integer.
    if (@rem(diff, a) != 0) return false;
    return @divTrunc(diff, a) >= 0;
}

/// HTML 3.2.6.2: the language of an element - the first of its xml:lang
/// (XML namespace), its lang in no namespace (HTML and SVG elements), its
/// shadow root's host's language, its parent element's, then its document's
/// pragma-set default. HTTP Content-Language is not recorded yet, so the
/// final fallback is the empty string (unknown).
pub fn languageOf(start: *NodeBase) []const u8 {
    var current: ?*NodeBase = start;
    while (current) |node| : (current = languageParent(node)) {
        if (node.node_type == ELEMENT_NODE) if (dataOf(node)) |data| if (ownLanguage(data)) |language| return language;
    }
    return documentLanguage(start);
}

/// The language of the text around an element: that of its parent, or of its
/// shadow root's host, and its own where it has neither (CSS Content 3 4.1,
/// what `quotes: auto` goes by).
pub fn languageAround(node: *NodeBase) []const u8 {
    return languageOf(languageParent(node) orelse node);
}

/// The element that `node` has its language from where it gives none: its
/// parent element, or its shadow root's host.
inline fn languageParent(node: *const NodeBase) ?*NodeBase {
    const parent = node.parent_node orelse return null;
    if (parent.node_type == ELEMENT_NODE) return parent;
    return if (isShadowRoot(parent)) hostOf(parent) else null;
}

/// The language that an element's own attributes give: its lang in the XML
/// namespace, whatever its prefix is, or else, for an HTML or an SVG element,
/// its lang in no namespace. Null where it has neither.
fn ownLanguage(data: ElementData) ?[]const u8 {
    work_counts.add(.languages_read);
    // One look at each name, by its number: the two names have one each, and
    // another prefix's is a record of the Browser's.
    const plain = comptime attribute_names.comptimeLocalId("lang");
    const xml = comptime attribute_names.staticId(xml_namespace, "xml", "lang").?;
    var own: ?usize = null;
    for (data.data.stored(), 0..) |entry, index| {
        if (entry.name == plain) {
            own = index;
        } else if (entry.name == xml or !entry.name.isStatic() and data.tables().name(entry.name).isNamed(xml_namespace, "lang")) {
            return data.valueAt(index);
        }
    }
    const index = own orelse return null;
    return if (isHtml(data) or namespaceIs(data, svg_namespace)) data.valueAt(index) else null;
}

/// The language of an element that nothing in its tree gives one: its
/// document's pragma-set default, or "".
fn documentLanguage(node: *NodeBase) []const u8 {
    const instance = instanceOf(node) orelse return "";
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return "";
    return @import("document_language.zig").get(document) orelse "";
}

/// Selectors 4 7.2 and RFC 4647 3.3.2 "Extended Filtering", ASCII
/// case-insensitive. A wildcard range does not match an untagged language
/// (the empty string); the empty range matches only that.
pub fn languageRangeMatches(language: []const u8, range: []const u8) bool {
    if (range.len == 0) return language.len == 0;
    if (language.len == 0) return false;
    // Most rules are for another language, whose first letter is another.
    if (range[0] != '*' and std.ascii.toLower(range[0]) != std.ascii.toLower(language[0])) return false;
    var range_tags = std.mem.splitScalar(u8, range, '-');
    var tags = std.mem.splitScalar(u8, language, '-');
    // 1-2: the first subtags match, or the range's is "*".
    const first_range = range_tags.next().?;
    const first_tag = tags.next().?;
    if (!std.mem.eql(u8, first_range, "*") and !std.ascii.eqlIgnoreCase(first_range, first_tag)) return false;
    var tag = tags.next();
    // 3: each remaining range subtag.
    while (range_tags.next()) |subtag| {
        // A: "*" matches zero or more subtags.
        if (std.mem.eql(u8, subtag, "*")) continue;
        while (true) {
            // B: no more language subtags: fail.
            const current = tag orelse return false;
            // C: equal subtags: on to the next of both.
            if (std.ascii.eqlIgnoreCase(subtag, current)) {
                tag = tags.next();
                break;
            }
            // D: a singleton subtag in the language: fail.
            if (current.len == 1) return false;
            // E: skip the language subtag and try again.
            tag = tags.next();
        }
    }
    // 4: the range's subtags are exhausted: match.
    return true;
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "An+B: index is An+B for some n >= 0" {
    try testing.expect(matchesNth(3, .{ .a = 4, .b = -1 }));
    try testing.expect(matchesNth(7, .{ .a = 4, .b = -1 }));
    try testing.expect(!matchesNth(4, .{ .a = 4, .b = -1 }));
    try testing.expect(matchesNth(1, .{ .a = -1, .b = 3 }));
    try testing.expect(matchesNth(3, .{ .a = -1, .b = 3 }));
    try testing.expect(!matchesNth(4, .{ .a = -1, .b = 3 }));
    try testing.expect(matchesNth(5, .{ .a = 0, .b = 5 }));
    try testing.expect(!matchesNth(1, .{ .a = 0, .b = 0 }));
    try testing.expect(matchesNth(2, .{ .a = 2, .b = 0 }));
    try testing.expect(!matchesNth(1, .{ .a = 2, .b = 0 }));
}

test "extended filtering per RFC 4647 3.3.2, as :lang() uses it" {
    try testing.expect(languageRangeMatches("en", "en"));
    try testing.expect(languageRangeMatches("en-US", "en"));
    try testing.expect(languageRangeMatches("EN-us", "en-US"));
    try testing.expect(!languageRangeMatches("en", "en-US"));
    try testing.expect(!languageRangeMatches("fr", "en"));
    // Implicit wildcards between subtags.
    try testing.expect(languageRangeMatches("de-Latn-DE", "de-DE"));
    try testing.expect(languageRangeMatches("de-DE-1996", "de-DE"));
    try testing.expect(!languageRangeMatches("de-x-DE", "de-DE"));
    // A leading wildcard.
    try testing.expect(languageRangeMatches("de-CH", "*-CH"));
    try testing.expect(languageRangeMatches("und", "*"));
    try testing.expect(!languageRangeMatches("", "*"));
    // The empty range matches only an untagged language.
    try testing.expect(languageRangeMatches("", ""));
    try testing.expect(!languageRangeMatches("en", ""));
}

test "class lists: a whole name bounded by ASCII whitespace or an end" {
    try testing.expect(classListHas("row", "row", false));
    try testing.expect(classListHas("a\trow\nb", "row", false));
    try testing.expect(!classListHas("rows narrow", "row", false));
    try testing.expect(classListHas("narrow row", "row", false));
    try testing.expect(!classListHas("", "row", false));
    try testing.expect(classListHas("A ROW", "row", true));
    try testing.expect(!classListHas("ROW", "row", false));
    // A name with whitespace is no class (Blink: no token holds it).
    try testing.expect(!classListHas("a b", "a b", false));
    try testing.expect(!classListHas("x a\tb", "a\tb", true));
}

test "attribute values: empty operands never match, ~= splits on ASCII whitespace" {
    const entry = AttributeEntry{ .namespace_uri = null, .prefix = null, .local_name = "class", .value = "a\tb" };
    var attribute = AttributeSelector{ .name = "class", .lower_name = "class", .matcher = .{ .Prefix = .{ .value = "" } } };
    try testing.expect(!matchesValue(&attribute, &entry, true));
    attribute.matcher = .{ .Suffix = .{ .value = "" } };
    try testing.expect(!matchesValue(&attribute, &entry, true));
    attribute.matcher = .{ .Substring = .{ .value = "" } };
    try testing.expect(!matchesValue(&attribute, &entry, true));
    attribute.matcher = .{ .Includes = .{ .value = "b" } };
    try testing.expect(matchesValue(&attribute, &entry, true));
    attribute.matcher = .{ .Includes = .{ .value = "a b" } };
    try testing.expect(!matchesValue(&attribute, &entry, true));
}

test "HTML's case-insensitive value list applies only to HTML elements in HTML documents" {
    const entry = AttributeEntry{ .namespace_uri = null, .prefix = null, .local_name = "type", .value = "HEY\u{CF}" };
    var attribute = AttributeSelector{ .name = "type", .lower_name = "type", .matcher = .{ .Prefix = .{ .value = "hey" } }, .html_case_insensitive_value = true };
    try testing.expect(matchesValue(&attribute, &entry, true));
    try testing.expect(!matchesValue(&attribute, &entry, false));
    // ASCII case-insensitive: Ï is not ï.
    attribute.matcher = .{ .Prefix = .{ .value = "hey\u{EF}" } };
    try testing.expect(!matchesValue(&attribute, &entry, true));
    // `s` overrides the list.
    attribute.matcher = .{ .Prefix = .{ .value = "hey" } };
    attribute.case = .sensitive;
    try testing.expect(!matchesValue(&attribute, &entry, true));
}

test "HasCache: kept results by anchor, argument and scope, past the inline entries, emptied by the outermost close" {
    var nodes: [20]NodeBase = undefined;
    var lists: [2]SelectorList = undefined;
    var cache: HasCache = .{};
    defer cache.deinit();
    // Outside every extent there is no cache to read through.
    try testing.expect(cache.forRead(1, 1) == null);
    cache.open(testing.allocator);
    const read = cache.forRead(1, 1) orelse return error.NoCache;
    const key = struct {
        fn of(anchor: *NodeBase, list: *SelectorList, scope: *NodeBase, scoped: bool) HasCache.Key {
            return .{ .anchor = anchor, .list = list, .scope = scope, .flags = .{ .scoped = scoped, .featureless = false } };
        }
    }.of;
    // More entries than the inline slots take at half load: a heap table.
    for (&nodes, 0..) |*node, i| {
        switch (read.find(key(node, &lists[0], &nodes[0], false))) {
            .hit => return error.KeptBeforePut,
            .free => |free| read.fill(free, key(node, &lists[0], &nodes[0], false), .{ .matched = i % 3 == 0, .any_hover = i == 5 }),
        }
    }
    try testing.expectEqual(@as(u32, nodes.len), read.count);
    try testing.expect(read.heap_slots.len >= 2 * nodes.len);
    // A kept result replaced in place.
    read.put(key(&nodes[4], &lists[0], &nodes[0], false), .{ .matched = true, .any_focus = true });
    try testing.expectEqual(@as(u32, nodes.len), read.count);
    try testing.expect((read.get(key(&nodes[4], &lists[0], &nodes[0], false)) orelse return error.NotKept).any_focus);
    for (&nodes, 0..) |*node, i| {
        const value = read.get(key(node, &lists[0], &nodes[0], false)) orelse return error.NotKept;
        try testing.expectEqual(i % 3 == 0 or i == 4, value.matched);
        try testing.expectEqual(i == 5, value.any_hover);
        // Another argument, scoping root or @scope on the same anchor is
        // another entry.
        try testing.expect(read.get(key(node, &lists[1], &nodes[0], false)) == null);
        try testing.expect(read.get(key(node, &lists[0], &nodes[1], false)) == null);
        try testing.expect(read.get(key(node, &lists[0], &nodes[0], true)) == null);
    }
    // A nested extent shares it, and its close keeps the entries.
    cache.open(testing.allocator);
    cache.close();
    try testing.expect(cache.get(key(&nodes[12], &lists[0], &nodes[0], false)) != null);
    // The outermost close empties it, and frees the heap table.
    cache.close();
    try testing.expectEqual(@as(u32, 0), cache.count);
    try testing.expectEqual(@as(usize, 0), cache.heap_slots.len);
    cache.open(testing.allocator);
    defer cache.close();
    const again = cache.forRead(1, 1) orelse return error.NoCache;
    try testing.expect(again.get(key(&nodes[3], &lists[0], &nodes[0], false)) == null);
}

test "HasCache: tables grown twice free each one they replace, and the last at the close" {
    var nodes: [100]NodeBase = undefined;
    var list: SelectorList = undefined;
    var cache: HasCache = .{};
    defer cache.deinit();
    cache.open(testing.allocator);
    const read = cache.forRead(1, 1) orelse return error.NoCache;
    for (&nodes, 0..) |*node, i| {
        const key: HasCache.Key = .{ .anchor = node, .list = &list, .scope = &nodes[0], .flags = .{ .scoped = false, .featureless = false } };
        read.put(key, .{ .matched = i % 2 == 0 });
    }
    // 16 slots in place, then 64, then 256 on the heap: at most half full.
    try testing.expectEqual(@as(usize, 256), read.heap_slots.len);
    for (&nodes, 0..) |*node, i| {
        const key: HasCache.Key = .{ .anchor = node, .list = &list, .scope = &nodes[0], .flags = .{ .scoped = false, .featureless = false } };
        try testing.expectEqual(i % 2 == 0, (read.get(key) orelse return error.NotKept).matched);
    }
    // std.testing.allocator fails the test if a free misses a byte.
    cache.close();
    try testing.expectEqual(@as(usize, 0), cache.heap_slots.len);
}

test "HasCache: a read whose tree version or generation moved under kept results empties them" {
    var nodes: [12]NodeBase = undefined;
    var list: SelectorList = undefined;
    var cache: HasCache = .{};
    defer cache.deinit();
    cache.open(testing.allocator);
    defer cache.close();
    const key = struct {
        fn of(anchor: *NodeBase, l: *SelectorList, scope: *NodeBase) HasCache.Key {
            return .{ .anchor = anchor, .list = l, .scope = scope, .flags = .{ .scoped = false, .featureless = true } };
        }
    }.of;
    for (&nodes) |*node| (cache.forRead(7, 3) orelse return error.NoCache).put(key(node, &list, &nodes[0]), .{ .matched = true });
    // The same inputs keep them.
    try testing.expect((cache.forRead(7, 3) orelse return error.NoCache).get(key(&nodes[10], &list, &nodes[0])) != null);
    try testing.expectEqual(@as(u32, 0), cache.resets);
    // A moved DOM tree version empties them, the heap table's too.
    try testing.expect((cache.forRead(8, 3) orelse return error.NoCache).get(key(&nodes[10], &list, &nodes[0])) == null);
    try testing.expect(cache.get(key(&nodes[1], &list, &nodes[0])) == null);
    try testing.expectEqual(@as(u32, 1), cache.resets);
    cache.put(key(&nodes[2], &list, &nodes[0]), .{ .matched = false });
    // So does a moved generation.
    try testing.expect((cache.forRead(8, 4) orelse return error.NoCache).get(key(&nodes[2], &list, &nodes[0])) == null);
    try testing.expectEqual(@as(u32, 2), cache.resets);
}

test "HasCache.Slot: 32 bytes with its epoch, which sits in what was padding" {
    try testing.expectEqual(@as(usize, 32), @sizeOf(HasCache.Slot));
}

test "HasCache: a query restarts the table by its epoch - no entry crosses, a kept table is not allocated again, one past the bound is freed" {
    var nodes: [600]NodeBase = undefined;
    var list: SelectorList = undefined;
    var cache: HasCache = .{ .allocator = testing.allocator };
    defer cache.deinit();
    const key = struct {
        fn of(anchor: *NodeBase, l: *SelectorList, scope: *NodeBase) HasCache.Key {
            return .{ .anchor = anchor, .list = l, .scope = scope, .flags = .{ .scoped = false, .featureless = false } };
        }
    }.of;
    // A query of 250 anchors grows the table to 1,024 slots.
    cache.beginQuery();
    for (nodes[0..250], 0..) |*node, i| cache.put(key(node, &list, &nodes[0]), .{ .matched = i % 2 == 0 });
    try testing.expectEqual(@as(usize, HasCache.retained_slots), cache.heap_slots.len);
    cache.endQuery();
    // Kept for the next query, whose epoch none of the entries has.
    try testing.expectEqual(@as(usize, HasCache.retained_slots), cache.heap_slots.len);
    const first_table = cache.heap_slots.ptr;
    cache.beginQuery();
    try testing.expectEqual(@as(u32, 0), cache.count);
    for (nodes[0..250]) |*node| try testing.expect(cache.get(key(node, &list, &nodes[0])) == null);
    // The same keys again, other values: kept in the same table.
    for (nodes[0..250], 0..) |*node, i| cache.put(key(node, &list, &nodes[0]), .{ .matched = i % 3 == 0 });
    try testing.expect(cache.heap_slots.ptr == first_table);
    for (nodes[0..250], 0..) |*node, i| try testing.expectEqual(i % 3 == 0, (cache.get(key(node, &list, &nodes[0])) orelse return error.NotKept).matched);
    cache.endQuery();
    // 600 anchors outgrow the bound: that table is freed at the query's end.
    cache.beginQuery();
    for (&nodes) |*node| cache.put(key(node, &list, &nodes[0]), .{ .matched = true });
    try testing.expect(cache.heap_slots.len > HasCache.retained_slots);
    cache.endQuery();
    try testing.expectEqual(@as(usize, 0), cache.heap_slots.len);
    // The next query starts in the inline slots, with nothing from before.
    cache.beginQuery();
    defer cache.endQuery();
    for (nodes[0..16]) |*node| try testing.expect(cache.get(key(node, &list, &nodes[0])) == null);
}

test "HasCache: past the last epoch every slot is zeroed once and the epochs start again" {
    var nodes: [40]NodeBase = undefined;
    var list: SelectorList = undefined;
    var cache: HasCache = .{ .allocator = testing.allocator };
    defer cache.deinit();
    const key = struct {
        fn of(anchor: *NodeBase, l: *SelectorList) HasCache.Key {
            return .{ .anchor = anchor, .list = l, .scope = anchor, .flags = .{ .scoped = false, .featureless = false } };
        }
    }.of;
    cache.epoch = std.math.maxInt(u32) - 1;
    cache.beginQuery();
    try testing.expectEqual(@as(u32, std.math.maxInt(u32)), cache.epoch);
    for (&nodes) |*node| cache.put(key(node, &list), .{ .matched = true });
    cache.endQuery();
    // The wrap: epoch 1 again, and no slot of the last epoch reads as one of
    // the new epochs - not even when the new epoch reaches its number.
    cache.beginQuery();
    try testing.expectEqual(@as(u32, 1), cache.epoch);
    for (&nodes) |*node| try testing.expect(cache.get(key(node, &list)) == null);
    for (cache.heap_slots) |slot| try testing.expectEqual(@as(u32, 0), slot.epoch);
    for (cache.inline_slots) |slot| try testing.expectEqual(@as(u32, 0), slot.epoch);
    cache.endQuery();
}

test "HasCache: the most-recent check answers the slot last found or filled, whatever the probe" {
    var nodes: [8]NodeBase = undefined;
    var list: SelectorList = undefined;
    var cache: HasCache = .{ .allocator = testing.allocator };
    defer cache.deinit();
    const key = struct {
        fn of(anchor: *NodeBase, l: *SelectorList) HasCache.Key {
            return .{ .anchor = anchor, .list = l, .scope = anchor, .flags = .{ .scoped = false, .featureless = false } };
        }
    }.of;
    cache.beginQuery();
    defer cache.endQuery();
    for (&nodes, 0..) |*node, i| cache.put(key(node, &list), .{ .matched = i == 3 });
    // The last filled answers first; another key moves it.
    const before = cache.recent_hits;
    try testing.expect(!(cache.get(key(&nodes[7], &list)) orelse return error.NotKept).matched);
    try testing.expect((cache.get(key(&nodes[3], &list)) orelse return error.NotKept).matched);
    try testing.expect((cache.get(key(&nodes[3], &list)) orelse return error.NotKept).matched);
    if (debug_checks) try testing.expectEqual(before + 2, cache.recent_hits);
    // A key the recent slot does not hold never takes its answer.
    try testing.expect(cache.get(key(&nodes[0], &list)) != null);
    var other: SelectorList = undefined;
    try testing.expect(cache.get(key(&nodes[0], &other)) == null);
}

test "HasCache.Value: a kept result gives later matches the states its walk read" {
    const reads: StateReads = .{ .any_focus = true, .any_target = true };
    const value = HasCache.Value.of(true, reads);
    var later: StateReads = .{ .any_hover = true };
    value.giveTo(&later);
    try testing.expect(later.any_focus and later.any_target and later.any_hover);
    try testing.expect(!later.any_active and !later.@"volatile");
}

test "ComplexSelector.has_outside_subject: a :has() a query asks of other elements than its candidates, decided at parse" {
    const cases = [_]struct { text: []const u8, outside: bool }{
        // No :has() at all.
        .{ .text = ".a .b", .outside = false },
        .{ .text = "#x, li:not(.y):nth-child(2n of .z)", .outside = false },
        // Only in the subject compound: asked of each candidate itself.
        .{ .text = ".card:has(.badge)", .outside = false },
        .{ .text = ":is(.card:has(.x))", .outside = false },
        .{ .text = ":not(:has(.x))", .outside = false },
        .{ .text = ":where(.a:has(+ .x), .b:has(~ .y))", .outside = false },
        // Left of a combinator.
        .{ .text = ".section:has(.flag) .title", .outside = true },
        .{ .text = ".a:has(> .b) + .c", .outside = true },
        .{ .text = ".x, .section:has(.flag) .title", .outside = true },
        // Inside :is(), :where() or :not(), left of a combinator in or around it.
        .{ .text = ":is(.section:has(.flag) .title)", .outside = true },
        .{ .text = ":is(.section:has(.flag)) .title", .outside = true },
        .{ .text = ":where(.a:has(.x)) .b", .outside = true },
        .{ .text = ".p:not(:has(.x)) .c", .outside = true },
        // In :nth-child(of S) and :nth-last-child(of S): matched against the
        // candidate's siblings.
        .{ .text = "li:nth-child(2 of :has(.x))", .outside = true },
        .{ .text = "li:nth-last-child(1 of .a:has(.x))", .outside = true },
    };
    for (cases) |case| {
        var list = try parse(testing.allocator, case.text);
        defer list.deinit();
        testing.expectEqual(case.outside, list.keepsHasResults()) catch |err| {
            std.debug.print("{s}: keepsHasResults {}\n", .{ case.text, list.keepsHasResults() });
            return err;
        };
    }
}

test "has_outside_subject costs ComplexSelector no byte, and SelectorList keeps main's size ([ruling has1-13])" {
    const Complex = selector.ComplexSelector;
    // ComplexSelector as main has it: the same fields but the flag.
    const WithoutFlag = struct {
        compound: @FieldType(Complex, "compound"),
        combinators: @FieldType(Complex, "combinators"),
        is_relative: bool,
        initial_combinator: @FieldType(Complex, "initial_combinator"),
        backtracking: @FieldType(Complex, "backtracking"),
    };
    try testing.expectEqual(@sizeOf(WithoutFlag), @sizeOf(Complex));
    // SelectorList: its selectors, allocator and strings slices and its
    // shared owner, as on main (56 bytes on a 64-bit target).
    if (@sizeOf(usize) == 8) try testing.expectEqual(@as(usize, 56), @sizeOf(SelectorList));
}

fn collectPassed(allocator: std.mem.Allocator, count: usize) !void {
    const nodes = try allocator.alloc(NodeBase, count);
    defer allocator.free(nodes);
    var passed: Passed = .{ .allocator = allocator, .failed = false };
    defer passed.deinit();
    for (nodes) |*node| passed.add(node);
    if (passed.failed) return error.OutOfMemory;
    const list = try passed.toOwnedSlice();
    defer allocator.free(list);
    try std.testing.expectEqual(count, list.len);
    for (nodes, list) |*node, got| try std.testing.expectEqual(node, got);
}

test "a collecting walk's list is every element that passed, in order, at each block's edge" {
    for ([_]usize{ 0, 1, 15, 16, 17, 47, 48, 49, 2031, 2032, 2033, 4000 }) |count| try collectPassed(std.testing.allocator, count);
}

test "a collecting walk without memory for its list leaks nothing" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, collectPassed, .{40});
}
