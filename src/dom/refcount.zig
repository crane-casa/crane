//! Reference counting for DOM nodes: the types (lane rc12, step 2 of
//! docs/refcount-design.md; decisions in docs/refcount-decisions.md).
//!
//! The counts - the tree links (step 3), the wrapper's reference (step 4),
//! the holders' references (step 5) - DECIDE every free of a node since step
//! 7 (lane refcount9's 7a, docs/refcount9-design.md B1-B2;
//! dom.refcount_teardown): a tree is freed only once nothing holds it, in
//! every agent made with a deferred teardown queue - every production agent
//! (Browser.zig, html/worker_host.zig), and since the wrapper redesign's P2 in
//! every agent: the V8 adapter frees no node, and gives an agent made without
//! a queue (a test's own) one of its own. Since step 7b (lane rc7b, design B4)
//! that holds at a realm's end too: the end lets go of the references the
//! realm itself holds - its Window's on its document, its documents' queued
//! tasks, its close watchers, its parsers, its fetches - and the counts decide
//! the rest, so a node another realm still holds outlives its realm, in its
//! whole tree, as in WebKit and Blink. The one free made whatever the counts
//! say is the Browser's final sweep (dom.teardown_sweeps), after its agent's
//! last drain; the holders' generation and teardown-begun checks
//! (`node_holds.Hold`) stay for it. Lane wr1 batch 2:
//! tests/v8/wr1_counted_hold_test.zig, node_wrapper_inline_test.zig; lane
//! rc7b: tests/v8/rc7b_realm_end_test.zig.
//!
//! What a node count is, from WebKit (Source/WebCore/dom/Node.h, NodeInlines.h):
//! `NodeBase.rc` holds the count of `Ref`s in units of `NodeBase.rc_one` with
//! bit 0 as the parent bit; a node is born with one reference. Counts are
//! non-atomic: nodes belong to one agent and one thread (design section 4).
//!
//! What differs from WebKit is decision D1: the TREE is the unit. A node in a
//! tree has no count of its own to keep itself alive; a tree is alive while any
//! node in it is held, and a held node is one whose count is not zero.
//! `NodeBase.subtree_holds` says whether a node's host-including subtree holds
//! anything: one for the node itself when it is held, and one for each child,
//! shadow root and template contents whose own word is not zero. So the root's
//! says whether any node holds the tree. When it reaches zero the whole tree is
//! garbage and the root goes to the agent's deferred teardown queue
//! (`Ledger.on_garbage`), never freed inline (D8).
//!
//! It is an indicator, not a total (lane node650, GitHub #650). Until then the
//! word was the number of held nodes below, so every hold and every end of one -
//! each wrapper made, each wrapper that died, each insertion of a held subtree -
//! wrote every ancestor's word up to the root, and the document's. An
//! indicator's change goes up only while it takes a word from zero or back to
//! it: under an ancestor something else keeps, it stops there. The scheme is
//! the Scalable NonZero Indicator's (F. Ellen, Y. Lev, V. Luchangco, M. Moir,
//! PODC 2007), on the tree the nodes already are and with no atomics, because
//! an agent's nodes have one thread. No browser has a counterpart, because in
//! none do counts keep a whole tree: Blink traces a tree from any node of it,
//! and Gecko and WebKit count each node by itself.
//!
//! Four types carry ownership (as `engine.Owned` does at the engine seam,
//! docs/engine-protocol.md section 2):
//!   * `Ref(T)`: one counted reference. It ends with exactly one `release` (or
//!     `take`). `?Ref(T)` is WebKit's RefPtr.
//!   * `GCReachableRef(T)`: a `Ref` that also keeps the node's wrapper
//!     reachable by script, for holders that hand the node to script later
//!     while no wrapper of their own reaches it (WebKit GCReachableRef.h). The
//!     engine reads `Ledger.gcReachable`.
//!   * `WeakRef(T)`: a raw pointer plus the slab generation; `get` is null once
//!     the node was freed or its tree is garbage. Generation checks remain in
//!     Crane only as the implementation of weak references.
//!   * `Ledger`: the agent's books. It is the agent's, not a global: one per
//!     agent, owned by whoever owns the agent.
//!
//! Zig has no destructors and copies `Ref` values, so a value-side flag cannot
//! catch two releases. In Debug builds every `Ref` carries an id the ledger
//! issued, and a second release of the same id is a violation; outstanding ids
//! at `Ledger.finish` are leaks. Violations are fatal in unit tests and
//! logged and counted elsewhere (decision D9: "logged and counted like crashes"
//! in WPT sweeps, so a sweep's report can show them).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const engine = @import("engine");
const NodeBase = @import("node_base.zig").NodeBase;
const interfaces = @import("interfaces");
const instance_bridge = @import("instance_bridge.zig");
const Hook = @import("hook.zig").Hook;
const tree_helpers = @import("tree_helpers.zig");
const slot_helpers = @import("slot_helpers.zig");
const template_contents = @import("template_contents.zig");
const refcount_audit = @import("refcount_audit.zig");
const refcount_teardown = @import("refcount_teardown.zig");
const wrapper_tracing = @import("wrapper_tracing.zig");
const dying_trees = @import("dying_trees.zig");

const log = std.log.scoped(.refcount);

/// The Debug bookkeeping (ids, entries, stacks) exists only in Debug builds.
/// Everything else - underflow, ref on a garbage node, the thread check in
/// Debug - works in every mode.
pub const tracking = builtin.mode == .debug;

/// What a violation does.
pub const Mode = enum {
    /// Panic at the violation: unit tests.
    fatal,
    /// Log it, count it in `Ledger.violations`, and make the operation a
    /// no-op: WPT sweeps, where a violation is reported like a crash.
    log,
};

pub const Kind = enum { ref, gc_reachable_ref };

/// A tree nothing holds any more: the root, flagged `garbage`. The sink
/// queues it for teardown between tasks (defertd's `DeferredTeardown`); it
/// must not free anything, and must not run script.
pub const GarbageSink = struct {
    context: ?*anyopaque = null,
    push: *const fn (context: ?*anyopaque, root: *NodeBase) void,
};

/// The parent of a parentless node that is a shadow root or a template's
/// contents: its host. Null for any other root. The chain of a node's
/// host-including ancestors is parent, else host (design section 1.4).
pub const HostOf = *const fn (root: *NodeBase) ?*NodeBase;

/// Told when a node's GC-reachable count goes between zero and not zero, so the
/// engine can keep or release the node's wrapper (the counted
/// `keepPlatformObjectAlive` of design section 2.3).
pub const GcReachableObserver = struct {
    context: ?*anyopaque = null,
    changed: *const fn (context: ?*anyopaque, node: *NodeBase, reachable: bool) void,
};

pub const Options = struct {
    /// Defaults to `.fatal` in a test binary and `.log` otherwise.
    mode: Mode = if (builtin.is_test) .fatal else .log,
    /// Capture the acquisition stack of every `Ref` so a leak report can print
    /// it (WebKit `trackForDebugging`; the design's `-Drefcount-trace`, as a
    /// runtime option: the host that makes the agent decides). Debug builds only.
    trace: bool = false,
    on_garbage: ?GarbageSink = null,
    host_of: ?HostOf = null,
    gc_reachable_observer: ?GcReachableObserver = null,
    /// Where `.log` mode's messages go; null logs them as errors through
    /// `std.log` (scope `.refcount`). A unit test that provokes a violation
    /// passes a quiet reporter: an error log fails a test.
    report: ?*const fn (message: []const u8) void = null,
};

const trace_depth = 12;

const Entry = struct {
    node: *NodeBase,
    kind: Kind,
    addresses: [trace_depth]usize = @as([trace_depth]usize, @splat(0)),
    address_count: usize = 0,
};

pub const Ledger = struct {
    gpa: std.mem.Allocator,
    options: Options,
    /// The thread of the agent that owns this ledger and every node counted in it.
    thread: std.Thread.Id,
    /// Violations seen (in `.log` mode; in `.fatal` mode the first one panics).
    violations: u64 = 0,
    /// A garbage tree that a re-check found held again (design 1.4 step 2).
    resurrections: u64 = 0,
    finished: bool = false,
    /// Debug: ids issued, and the references outstanding.
    next_id: if (tracking) u64 else void = if (tracking) 1 else {},
    entries: if (tracking) std.AutoHashMapUnmanaged(u64, Entry) else void = if (tracking) .empty else {},
    /// The counted set of GC-reachable nodes (WebKit's `GCReachableRefMap` is a
    /// `HashCountedSet`).
    gc_reachable: std.AutoHashMapUnmanaged(*NodeBase, u32) = .empty,

    pub fn init(gpa: std.mem.Allocator, options: Options) Ledger {
        return .{ .gpa = gpa, .options = options, .thread = std.Thread.getCurrentId() };
    }

    /// Ends the books: returns the number of references still outstanding
    /// (leaks, each logged with its acquisition stack when tracing; Debug builds
    /// only, 0 elsewhere) and frees the ledger. A leak is a violation: fatal in
    /// `.fatal` mode.
    pub fn finish(self: *Ledger) usize {
        if (self.finished) return 0;
        self.finished = true;
        var leaks: usize = 0;
        if (tracking) {
            var it = self.entries.iterator();
            while (it.next()) |item| {
                leaks += 1;
                self.logEntry("leaked reference", item.value_ptr.*);
            }
            self.entries.deinit(self.gpa);
        }
        self.gc_reachable.deinit(self.gpa);
        if (leaks > 0) self.violation("{d} counted reference(s) outstanding at the end of the agent", .{leaks});
        return leaks;
    }

    /// Counted references not yet released (Debug builds; 0 elsewhere).
    pub fn outstanding(self: *const Ledger) usize {
        if (!tracking) return 0;
        return self.entries.count();
    }

    /// Whether any `GCReachableRef` holds `node`: the engine keeps such a
    /// node's wrapper reachable (WebKit `GCReachableRefMap::contains`).
    pub fn gcReachable(self: *const Ledger, node: *NodeBase) bool {
        return self.gc_reachable.contains(node);
    }

    fn violation(self: *Ledger, comptime fmt: []const u8, args: anytype) void {
        self.violations += 1;
        switch (self.options.mode) {
            .fatal => std.debug.panic("refcount: " ++ fmt, args),
            .log => self.say("refcount: " ++ fmt, args),
        }
    }

    /// One line to `options.report`, or to the error log.
    fn say(self: *Ledger, comptime fmt: []const u8, args: anytype) void {
        if (self.options.report) |report| {
            var buffer: [512]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, fmt, args) catch buffer[0..];
            report(message);
        } else {
            log.err(fmt, args);
        }
    }

    fn logEntry(self: *Ledger, what: []const u8, entry: Entry) void {
        self.say("{s}: node {*} ({s})", .{ what, entry.node, @tagName(entry.kind) });
        if (entry.address_count > 0) {
            self.say("  acquired at (resolve with atos):", .{});
            for (entry.addresses[0..entry.address_count]) |address| self.say("    0x{x}", .{address});
        }
    }

    fn checkThread(self: *Ledger) void {
        if (!tracking) return;
        if (std.Thread.getCurrentId() != self.thread) {
            self.violation("a reference was taken or released on a thread other than its agent's", .{});
        }
    }

    // ---- Debug ids ------------------------------------------------------

    fn issue(self: *Ledger, node: *NodeBase, kind: Kind, first_address: usize) if (tracking) u64 else void {
        if (!tracking) return;
        const id = self.next_id;
        self.next_id += 1;
        var entry: Entry = .{ .node = node, .kind = kind };
        if (self.options.trace) {
            var buffer: [trace_depth]usize = undefined;
            const trace = std.debug.captureCurrentStackTrace(.{ .first_address = first_address }, &buffer);
            const n = @min(trace.return_addresses.len, trace_depth);
            @memcpy(entry.addresses[0..n], trace.return_addresses[0..n]);
            entry.address_count = n;
        }
        self.entries.put(self.gpa, id, entry) catch @panic("refcount ledger: out of memory");
        return id;
    }

    /// Ends `id`'s entry. False when it was not outstanding: a second release
    /// of one reference (already reported).
    fn retire(self: *Ledger, id: if (tracking) u64 else void, node: *NodeBase) bool {
        if (!tracking) return true;
        if (id == 0) {
            self.violation("released a Ref that was moved out or never acquired (node {*})", .{node});
            return false;
        }
        const removed = self.entries.fetchRemove(id) orelse {
            self.violation("a Ref was released twice (id {d}, node {*})", .{ id, node });
            return false;
        };
        if (removed.value.node != node) {
            self.violation("a Ref's id {d} belongs to node {*}, released on node {*}", .{ id, removed.value.node, node });
            return false;
        }
        return true;
    }
};

// ============================================================================
// The count word
// ============================================================================

/// The number of references held on `node` (WebKit `Node::refCount`), not
/// counting the parent bit.
pub fn count(node: *const NodeBase) u32 {
    return node.rc / NodeBase.rc_one;
}

/// Whether `node` has a parent, as the parent bit says. Step 3 keeps the bit in
/// step with `parent_node`; until then it is false.
pub fn hasParentBit(node: *const NodeBase) bool {
    return node.rc & NodeBase.rc_parent_bit != 0;
}

/// Sets the parent bit (WebKit `Node::setParentNode`): the one write of it.
pub fn setParentBit(node: *NodeBase, has_parent: bool) void {
    node.rc = (node.rc & ~NodeBase.rc_parent_bit) | @intFromBool(has_parent);
}

/// Whether `node` is held: its count is not zero.
pub fn isHeld(node: *const NodeBase) bool {
    return count(node) != 0;
}

/// Whether something holds `node` beside the one that made it.
pub fn isHeldByAnother(node: *const NodeBase) bool {
    return count(node) > @intFromBool(node.rc_flags.creator);
}

/// The host-including parent: the parent, else the host of a shadow root or a
/// template's contents, else null. A ledger's `host_of` (hand-linked trees in
/// tests) answers first; in the DOM a parentless node with a live host is
/// flagged `hosted`, and only those pay the host lookup.
fn up(ledger: ?*const Ledger, node: *NodeBase) ?*NodeBase {
    if (node.parent_node) |parent| return parent;
    if (ledger) |books| if (books.options.host_of) |host_of| return host_of(node);
    if (!node.rc_flags.hosted) return null;
    return hostOf(node);
}

/// The live host of a `hosted` node, a shadow root or a template's contents.
fn hostOf(node: *NodeBase) ?*NodeBase {
    // Null for a node already released (a teardown walks up from a node
    // whose hosted root went first).
    const instance = node.registeredInstance() orelse return null;
    if (template_contents.hostOf(node, instance)) |template| return template;
    // A shadow root says it with what the slots ask of it.
    const tree = slot_helpers.slotTree(node) orelse return null;
    return instance_bridge.getNodeBaseUnaudited(tree.host orelse return null);
}

/// `node`'s host-including parent - its parent, else the live host of a
/// shadow root or a template's contents (`hosted`), else null: the climb of
/// dom.wrapper_tracing's walk, read-only and allocation-free.
pub fn hostIncludingParent(node: *NodeBase) ?*NodeBase {
    return up(null, node);
}

/// The root of `node`'s host-including tree.
pub fn root(ledger: ?*const Ledger, node: *NodeBase) *NodeBase {
    var current = node;
    while (up(ledger, current)) |next| current = next;
    return current;
}

/// Something at `start` holds its tree that did not before - the node itself,
/// or one of its children or hosted roots - and `start`'s word says so. Where
/// the word was zero the node above hears of it too, and so on up. The answer
/// is the tree's root when its word was zero as well: nothing held the tree,
/// and something does now. Null when an ancestor was kept already, which is
/// where the climb stopped: nothing above it changes.
fn raise(ledger: ?*Ledger, start: *NodeBase) ?*NodeBase {
    var current = start;
    while (true) {
        const before = current.subtree_holds;
        // One for the node and one a child or hosted root: far from the end
        // of the word.
        current.subtree_holds = before + 1;
        if (before != 0) return null;
        current = up(ledger, current) orelse {
            // A tree the counts called garbage, held again before its
            // teardown slice, is a resurrection (step 7: the flag goes, and
            // the slice keeps the tree). Its words were all zero, so the
            // climb reaches the flagged root.
            if (current.rc_flags.garbage) refcount_teardown.resurrect(current);
            return current;
        };
    }
}

/// `raise` undone: what held `start`'s tree at `start` holds it no more. The
/// answer is the tree's root when its word reached zero: nothing holds the
/// tree. Null when an ancestor is kept by something else. A word that is zero
/// already is a violation, and the climb stops: the counts are wrong.
fn lower(ledger: ?*Ledger, start: *NodeBase) ?*NodeBase {
    var current = start;
    while (true) {
        if (current.subtree_holds == 0) {
            violate(ledger, "subtree_holds of node {*} would become -1", .{current});
            return null;
        }
        current.subtree_holds -= 1;
        if (current.subtree_holds != 0) return null;
        current = up(ledger, current) orelse return current;
    }
}

/// A violation: the ledger's (fatal or logged), or - for the tree links, which
/// run in production with no ledger yet - an error log, which fails a unit
/// test and is counted in a WPT run's output.
fn violate(ledger: ?*Ledger, comptime fmt: []const u8, args: anytype) void {
    if (ledger) |books| return books.violation(fmt, args);
    log.err("refcount: " ++ fmt, args);
}

/// A tree whose root's word is zero is garbage: flag the root and hand it to
/// the sink, once (a flagged root is queued already).
fn settleRoot(ledger: *Ledger, tree_root: *NodeBase) void {
    if (tree_root.subtree_holds != 0) return;
    if (tree_root.parent_node != null) return;
    if (tree_root.rc_flags.hosted) return;
    if (tree_root.rc_flags.garbage) return;
    tree_root.rc_flags.garbage = true;
    if (ledger.options.on_garbage) |sink| sink.push(sink.context, tree_root);
}

// ============================================================================
// ref, deref, moves
// ============================================================================

fn refusedOn(ledger: *Ledger, node: *NodeBase, what: []const u8) bool {
    if (node.rc_flags.garbage) {
        ledger.violation("{s} on node {*}, the root of a garbage tree", .{ what, node });
        return true;
    }
    if (node.rc_flags.destroying) {
        ledger.violation("{s} on node {*} during its teardown", .{ what, node });
        return true;
    }
    return false;
}

/// Takes one reference on `node` (WebKit `Node::ref`). A count going from zero
/// to one makes the node a hold, and its ancestors hear of it (`raise`). The
/// caller wraps the result in a `Ref`.
pub fn ref(ledger: *Ledger, node: *NodeBase) void {
    ledger.checkThread();
    if (refusedOn(ledger, node, "ref")) return;
    if (node.rc > std.math.maxInt(u32) - NodeBase.rc_one) {
        ledger.violation("the reference count of node {*} overflowed", .{node});
        return;
    }
    const was_held = isHeld(node);
    node.rc += NodeBase.rc_one;
    if (!was_held) if (raise(ledger, node)) |tree_root| treeHeld(tree_root);
}

/// Drops one reference (WebKit `Node::deref`). Underflow is a violation. The
/// count reaching zero ends a hold (`lower`), and a root whose word reaches zero
/// is garbage and goes to the sink. Nothing is freed here.
pub fn deref(ledger: *Ledger, node: *NodeBase) void {
    ledger.checkThread();
    if (!isHeld(node)) {
        ledger.violation("deref of node {*} whose count is zero", .{node});
        return;
    }
    node.rc -= NodeBase.rc_one;
    if (isHeld(node)) return;
    const tree_root = lower(ledger, node) orelse return;
    treeLetGo(tree_root);
    settleRoot(ledger, tree_root);
}

/// A subtree moved: what `from`'s word said of it, `to`'s says now
/// (insertion: `from` null; removal: `to` null; a move: both). The caller has
/// already linked or unlinked the subtree's root (and set the parent bit).
///
/// A subtree that holds nothing - the parse and innerHTML case - changes no
/// word, and costs nothing; removed (`to` null) it is a tree nothing holds, so
/// it is garbage at once (design 5.2, "Remove a subtree": this frees innerHTML
/// garbage). A tree whose root's word falls to zero is garbage.
pub fn moveHolds(ledger: *Ledger, subtree_root: *NodeBase, from: ?*NodeBase, to: ?*NodeBase) void {
    ledger.checkThread();
    if (subtree_root.subtree_holds == 0) {
        if (to == null) settleRoot(ledger, subtree_root);
        return;
    }
    if (from) |old| if (lower(ledger, old)) |old_root| settleRoot(ledger, old_root);
    if (to) |new| _ = raise(ledger, new);
}

/// A garbage root's re-check at slice time (design 1.4 step 2): whether it is
/// still garbage. A root that is no longer parentless or whose word is not zero
/// is a resurrection: the flag is cleared and the root dropped from the queue; a
/// bug in Debug unless `allowed` (a caller on the allowlist).
pub fn recheck(ledger: *Ledger, garbage_root: *NodeBase, allowed: bool) bool {
    if (garbage_root.parent_node == null and garbage_root.subtree_holds == 0) return true;
    garbage_root.rc_flags.garbage = false;
    ledger.resurrections += 1;
    if (tracking and !allowed) ledger.violation("garbage tree {*} was held again before its teardown", .{garbage_root});
    return false;
}

/// Marks `node` as being torn down: a `Ref` or `ref` on it is a violation from
/// here on (WebKit `applyRefDuringDestructionCheck`).
pub fn beginDestroy(node: *NodeBase) void {
    node.rc_flags.destroying = true;
}

// ============================================================================
// The Document's two counts (decision D6, design 1.5)
// ============================================================================

/// What a Document counts beside its own node (design 1.5). They live in the
/// Document's state, not in NodeBase; the Document impl hands them out
/// through `installDocument`.
pub const DocumentCounts = struct {
    /// The nodes whose node document this is, the document itself excluded:
    /// up at a node's first node document and at adoption in, down at its
    /// free and at adoption out (WebKit `Document::m_referencingNodeCount`).
    /// The document's storage may go only at zero; step 7 makes its free wait
    /// for it (this step keeps it, and frees nothing differently).
    referencing_nodes: u32 = 0,
    /// The detached trees of this document that something holds, each once:
    /// its parentless, unhosted nodes other than itself (the nodes flagged
    /// `foreign`) whose `subtree_holds` is not zero. A document's tree is
    /// garbage only when its own word and this are both zero: a held detached
    /// node keeps its document's tree (Blink; decision D6).
    foreign_holds: u32 = 0,
    /// The detached trees of this document not freed yet, held or not: its
    /// parentless, unhosted nodes other than itself (the nodes flagged
    /// `foreign`). A garbage document is FREED only once this is zero: a
    /// detached tree's teardown reads its node document (an element's own
    /// teardown steps: dom.document_rendering.unblock), so the document goes
    /// after the last of them (`documentWaitsForTrees`, `foreignRootLeft`).
    /// Its garbage moment does not move - a held detached tree keeps it
    /// (`foreign_holds`, decision D6), an unheld one is garbage itself and
    /// already queued - so what the collector predicts dead and what the
    /// queue takes stay one (dom.dying_trees). WebKit deletes a Document
    /// only once no node references it (Source/WebCore/dom/Document.h,
    /// Document::decrementReferencingNodeCount; Node.cpp, Node::~Node: "This
    /// may destroy the document"). Crane counts the trees' roots, not their
    /// nodes: a tree's nodes go with its root's teardown, the root last
    /// (dom.tree_teardown). The deferred teardown queue freed a garbage
    /// document before a detached tree of it that went garbage at the same
    /// moment, and the tree's teardown read the freed document (lane
    /// docfree1).
    foreign_roots: u32 = 0,
    /// The document's garbage teardown found detached trees of it still to
    /// be freed and left the queue (`documentWaitsForTrees`): the last of
    /// them queues it again (`foreignRootLeft`).
    awaiting_trees: bool = false,
    /// The DOM tree version (Blink `Document::dom_tree_version_`, WebKit
    /// `Document::m_domTreeVersion`): it moves on every mutation of a node of
    /// this document, its detached trees included - every insert, remove,
    /// replace and move, adoption into and out of it, every attribute set or
    /// removal, every character data change - and on two changes of form
    /// association that are not mutations (`formAssociationChanged`: a
    /// parser association recorded, a form-associated custom element's
    /// upgrade), and on nothing else. A free is not a mutation: a node is freed only once nothing can reach its tree -
    /// after the removal that moved the version, in a garbage detached tree,
    /// or in its document's teardown, which takes these counts first. A live
    /// collection caches its walk under it and walks again once it has moved
    /// (Blink's InvalidateNodeListCaches); an XPath iterator is invalid once
    /// it has moved (Blink and WebKit `XPathResult::invalidIteratorState`).
    ///
    /// Beside it, in the same word (Document's state stays in its 2,048-byte
    /// allocation class), the RENDERING WATCH (dom.update_the_rendering):
    /// while set, the next move of what is in the document is noted, once,
    /// and clears it: somebody waits for a change - an element is focused,
    /// and a mutation may make it unfocusable (update the rendering step 17,
    /// the focus fixup) - and hears of it at a rendering opportunity, which is
    /// asked for when the task is over, if there is anything to hear. And the LAYOUT WATCH: set once
    /// the platform's layout laid the document out (a geometry read,
    /// html.layout_reads), every move from then on is reported to it as it
    /// happens - the node whose children, data or attributes moved it
    /// (dom.layout_source.changed; protocol 6.9 invalidateLayout; GitHub
    /// #547) - so it lays out what changed, not the whole document. And the
    /// QUERY WATCH: set while the document's query index holds something
    /// (dom.query_index; GitHub #566), every move that can be one of its
    /// lists' is reported to it, and it notes it on those. And the FORMS
    /// WATCH: set while a form keeps what it was found to hold, or a
    /// collection of controls does (`forms`). And the LISTS WATCH: set while
    /// a live list of elements stands (`lists`).
    version: Version = .{},
    /// The version of what the document's forms hold: which elements are a form's controls and images, and what those are
    /// named. It moves with the first mutation that can change any of it since something was kept (dom.form_watch says
    /// which can), where the tree version moves with every one: a form's names were found again, by a walk of its whole
    /// tree, after a class was set anywhere in the page (lane bind621, GitHub #621). Watched only while something is kept:
    /// a page that asks no form for anything looks at no mutation.
    forms: u32 = 0,
    /// With the forms watch: a bit for each ID a control names its form by (dom.form_watch.idBit). An element of such an ID that
    /// comes, goes or is given it may give the control another form.
    forms_ids: u32 = 0,
    /// What the live lists of elements stand by: numbers that move with the changes that can touch one, where the tree version
    /// moves with every one (dom.list_watch; GitHub #1112).
    lists: list_watch.Watch = .{},
    /// With the layout watch: how many of the version's moves were nothing that a layout reads, a change outside the
    /// document (`Told`). As the version that a layout compares, modulo 2^16 (`layoutAsks`).
    outside: u16 = 0,
    /// With the layout watch: a node may have left the document since its layout asked for the version last.
    left: bool = false,
    /// Somebody who waits for a change of a box - a ResizeObserver, an IntersectionObserver, a lazy load, a frame's Window -
    /// was asked about one of this document's, or of a document's in it, in the last update of its rendering
    /// (html.layout_reads.asked) ...
    boxes_asked: bool = false,
    /// ... as this layout of it had them (platform.currentLayout), 0 where no layout could be named.
    boxes_layout: u32 = 0,
    /// The user has moved a caret in this document, or in one in it, or the page has chosen an option of a list box there, since
    /// anybody asked where something is: the first who asks is told after its line is in view, or the option (html.caret_view).
    caret_unseen: bool = false,
    /// A declaration has reached the document by which a scroll container snaps: a layout may scroll one, before anybody hears where something is
    /// (html.scroll_snap `settle`).
    may_snap: bool = false,
    /// What is in the document may look otherwise than when its first paint was looked for last, with no change of its tree: a style sheet came, or a picture (dom.paint_timing).
    looks_otherwise: bool = true,
    /// The kinds of element, by the places of their names (dom.element_name ElementName.place), of whose attributes the layout read one:
    /// a box may be another one for an attribute of such an element, and for no other's (`attributeChanged`; dom.layout_source).
    boxed_kinds: u64 = 0,

    pub const Version = packed struct(u64) {
        rendering_watch: bool = false,
        layout_watch: bool = false,
        query_watch: bool = false,
        forms_watch: bool = false,
        /// With the forms watch: a form that was asked is in a shadow tree, or in no document, so a change of any tree may be
        /// one of its own. While none is, what a page builds before it shows it is asked nothing.
        forms_elsewhere: bool = false,
        /// With the forms watch, which it keeps on: each form of the document's own tree that holds an element from outside it
        /// is marked, so a form with no mark is searched and nothing else is (html.forms.held_elements).
        forms_known: bool = false,
        lists_watch: bool = false,
        /// With the query watch: the attribute names a list is of, `class` for
        /// a class token's, each the bit its id chooses. A change of any other
        /// attribute - most changes, on a page that sets styles and titles -
        /// is no list's and is not reported: two loads and a test.
        query_names: u16 = 0,
        /// The word's last field, so one mutation more is one addition to the
        /// word (`move`). It wraps after 2^41 mutations, weeks of nothing
        /// else; a reader is wrong then only if it kept a number exactly so
        /// many ago.
        tree: u41 = 0,

        inline fn move(self: *Version) void {
            self.* = @bitCast(@as(u64, @bitCast(self.*)) +% (1 << @bitOffsetOf(Version, "tree")));
        }

        /// Nobody watches: one question at every mutation, whoever may.
        inline fn unwatched(self: Version) bool {
            return !(self.rendering_watch or self.layout_watch or self.query_watch or self.forms_watch or self.lists_watch);
        }

        /// In a document that somebody watches: whether he waits for nothing but what may be seen (dom.update_the_rendering).
        fn renderingAlone(self: Version) callconv(hot) bool {
            var others = self;
            others.rendering_watch = false;
            return others.unwatched();
        }

        /// In a document that somebody watches: whether the layout is the only one.
        inline fn layoutAlone(self: Version) bool {
            var others = self;
            others.layout_watch = false;
            return others.unwatched();
        }

        inline fn nameBit(name: NameId) u16 {
            return @as(u16, 1) << @truncate(@backingInt(name));
        }

        /// Whether a query's list can be of the attribute `name`.
        inline fn mayList(self: Version, name: NameId) bool {
            return self.query_watch and self.query_names & nameBit(name) != 0;
        }
    };

    /// What the forms watch asks a change by.
    inline fn formsWatch(self: *const DocumentCounts) form_watch.Watch {
        return .{ .ids = self.forms_ids, .elsewhere = self.version.forms_elsewhere, .known = self.version.forms_known };
    }

    /// A change was asked what it can do to what the forms hold.
    inline fn formsChanged(self: *DocumentCounts, effect: form_watch.Effect) void {
        if (effect != .none) self.formsMoved(effect);
    }

    /// What the forms hold may be another from here on. The watch ends with the kept answers it was for, unless it is known which
    /// forms hold an element from outside: that stands until a control may be given another form (`.names_form`).
    fn formsMoved(self: *DocumentCounts, effect: form_watch.Effect) void {
        if (!self.version.forms_watch) return;
        self.forms +%= 1;
        self.version.forms_elsewhere = false;
        if (self.version.forms_known and effect == .moves) return;
        self.version.forms_known = false;
        self.version.forms_watch = false;
        self.forms_ids = 0;
    }

    /// A child of `parent` came or went, and the layout reads the list anyway (NodeBase.ChildFacts.layout_told): the version has moved, and
    /// nobody is told.
    inline fn layoutKnows(self: *DocumentCounts, parent: *const NodeBase, change: LayoutChange) void {
        self.outside +%= 1;
        if (change == .removed) self.left = self.left or parent.is_connected;
    }

    /// The layout reads an attribute of an element named `name` for a box (`boxed_kinds`).
    pub fn boxReads(self: *DocumentCounts, name: *const ElementName) void {
        self.boxed_kinds |= kindBit(name);
    }

    /// Whether the layout has read the labels of a select.
    pub fn readsLabels(self: *const DocumentCounts) callconv(hot) bool {
        return self.boxed_kinds & select_kind != 0;
    }

    inline fn kindBit(name: *const ElementName) u64 {
        comptime std.debug.assert(@import("element_name.zig").places == 64);
        return @as(u64, 1) << name.place();
    }

    /// Nodes of the document's went to another, or came from one, in its tree (`connected`) or in none: no list is asked whether they are
    /// its.
    fn listsMoved(self: *DocumentCounts, connected: bool) void {
        if (!self.version.lists_watch or !(connected or self.lists.elsewhere)) return;
        self.lists.moved();
        self.version.lists_watch = false;
    }

    /// An element came under `parent` or left it (`lists`).
    inline fn elementMoved(self: *DocumentCounts, parent: *const NodeBase) void {
        if (self.version.lists_watch) self.version.lists_watch = self.lists.elementMoved(parent);
    }

    /// The query index has a list of the attribute `name`: its changes are reported from here on.
    pub fn listsName(self: *DocumentCounts, name: NameId) void {
        self.version.query_names |= Version.nameBit(name);
    }
};

const form_watch = @import("form_watch.zig");
const list_watch = @import("list_watch.zig");
const QueryChange = @import("query_index.zig").Change;
const NameId = @import("attribute_names.zig").NameId;
const QualifiedName = @import("attribute_names.zig").QualifiedName;
const ValueId = @import("attribute_values.zig").ValueId;
const ElementName = @import("element_name.zig").ElementName;

/// The kinds of a select and of an option among those that a layout reads (`DocumentCounts.boxed_kinds`).
const select_kind = kindOf("select");
const option_kind = kindOf("option");

fn kindOf(comptime html_name: []const u8) u64 {
    return comptime blk: {
        @setEvalBranchQuota(10_000);
        for (@import("element_name.zig").common_names, 0..) |name, place| if (name[0] == .html and std.mem.eql(u8, name[1], html_name)) break :blk 1 << place;
        @compileError("no place of its own has " ++ html_name);
    };
}

/// What moved a document's tree version: the node, whose document a
/// rendering watch asks a frame of - `own`'s caller has the document's node.
const Mutated = union(enum) { instance: *runtime.Instance, node: *NodeBase, own: struct { instance: *runtime.Instance, document: *NodeBase } };

/// What a move of the tree version is to a laid-out document's layout.
const Told = union(enum) {
    /// Why, of the node that moved it.
    report: LayoutChange,
    /// The same, and the layout reads what changed anyway (NodeBase.ChildFacts.layout_told).
    already: LayoutChange,
    /// Its caller's to say.
    by_caller,
    /// Nothing that a layout reads (`DocumentCounts.outside`).
    outside,

    /// `reason`, when `node` is of the document counted by `counts`: nothing else has a
    /// box, and what is inserted is read as it then is. A page that made a thousand rows
    /// and then inserted them told its layout of each write into each, and what a layout
    /// cannot keep it lays out whole (GitHub #918). But what left the document has its
    /// boxes until the layout is made again, and may come back to them before.
    inline fn of(counts: *const DocumentCounts, node: *const NodeBase, reason: LayoutChange) Told {
        if (!node.is_connected and node.node_type != NodeBase.DOCUMENT_NODE and !(counts.left and mayHaveBoxes(counts, node))) return .outside;
        return switch (reason) {
            .tree, .inserted, .removed, .text => if (node.child_facts.layout_told) .{ .already = reason } else .{ .report = reason },
            .style, .attribute, .inherited, .adopted, .transform => .{ .report = reason },
        };
    }
};

/// Whether a layout may still have boxes of `node`, which is in no document now, or of what is in it: only of an element whose style was asked
/// for once (NodeBase.ChildFacts.styled), of what is in a select or an option that was, and of the shadow tree of one. What a page makes and fills before it
/// puts it in has none, whatever left the page before: five hundred new lists were told of one by one (GitHub #1125).
fn mayHaveBoxes(counts: *const DocumentCounts, node: *const NodeBase) bool {
    return switch (node.node_type) {
        NodeBase.ELEMENT_NODE => node.child_facts.styled or (counts.readsLabels() and labelledAround(node) != null),
        NodeBase.DOCUMENT_FRAGMENT_NODE => if (!node.rc_flags.hosted) false else if (hostOf(@constCast(node))) |host| host.is_shadow_host and host.child_facts.styled else false,
        // A Text has no word that says so.
        else => true,
    };
}

/// The nearest select or option that has a style and `node` in its own tree: the box of a select is as wide as the labels of its options, which have no style
/// of their own, and that of an option in a list box shows its label (layout_source.labelsRead; GitHub #1270). An option that left its list has its box until
/// the next layout, and keeps it if it is back by then (GitHub #2198). Asked only where the layout has read the labels of some select
/// (`DocumentCounts.readsLabels`): it goes up through all that the node is in.
pub fn labelledAround(node: *const NodeBase) ?*NodeBase {
    var at = node.parent_node;
    while (at) |above| : (at = above.parent_node) {
        if (above.node_type != NodeBase.ELEMENT_NODE) return null;
        const data = @import("element_data.zig").ofNode(above) orelse return null;
        if (above.child_facts.styled and DocumentCounts.kindBit(data.name) & (select_kind | option_kind) != 0 and (data.name.is(.html, "select") or data.name.is(.html, "option"))) return above;
    }
    return null;
}

inline fn bumpTreeVersion(counts: *DocumentCounts, mutated: Mutated, layout: Told, query: QueryChange) void {
    counts.version.move();
    if (counts.version.unwatched()) return;
    if (query != .none and counts.version.query_watch) queryChanged(counts, mutated, query);
    if (counts.version.layout_watch) switch (layout) {
        .report => |reason| {
            if (reason == .tree) counts.left = true;
            layoutChanged(mutated, reason);
        },
        .already => |reason| {
            if (reason == .tree) counts.left = true;
            counts.outside +%= 1;
        },
        .by_caller => {},
        .outside => counts.outside +%= 1,
    };
    if (counts.version.rendering_watch) renderingWatchFired(counts, mutated);
}

/// `bumpTreeVersion` for an insertion (`.inserted`) or a removal
/// (`.removed`) of `child` under `parent`: the layout is told both (GitHub
/// #584: it attaches or detaches the child's boxes, not its parent's level).
inline fn bumpTreeVersionChild(counts: *DocumentCounts, parent: *NodeBase, child: *NodeBase, layout: LayoutChange) void {
    // In a document that nobody watches the version moves, and that is all.
    if (counts.version.unwatched()) return counts.version.move();
    // So it does where the layout alone watches, and reads the children of `parent` anyway (GitHub #1125).
    if (parent.child_facts.layout_told and counts.version.layoutAlone()) {
        counts.version.move();
        return counts.layoutKnows(parent, layout);
    }
    if (isSeenByNone(counts, parent)) return counts.version.move();
    watchedChildChanged(counts, parent, child, layout);
}

noinline fn watchedChildChanged(counts: *DocumentCounts, parent: *NodeBase, child: *NodeBase, layout: LayoutChange) void {
    counts.version.move();
    if (child.node_type == NodeBase.ELEMENT_NODE) counts.elementMoved(parent);
    if (counts.version.forms_watch) counts.formsChanged(form_watch.linkMatters(parent, child, counts.formsWatch()));
    if (counts.version.query_watch and parent.isConnected()) queryChanged(counts, .{ .node = parent }, .{ .child = .{ .parent = parent, .node = child, .came = layout == .inserted } });
    if (counts.version.layout_watch) switch (Told.of(counts, parent, layout)) {
        .report => {
            if (layout == .removed) counts.left = true;
            layoutChildChanged(parent, child, layout);
        },
        .already => counts.layoutKnows(parent, layout),
        .outside, .by_caller => counts.outside +%= 1,
    };
    if (counts.version.rendering_watch) renderingWatchFired(counts, .{ .node = parent });
}

/// A document whose query index holds something mutated. The watch ends when the index let go of all it had, and begins
/// again with the next query that asks for a list (tree_ordered_map.queryIndex).
noinline fn queryChanged(counts: *DocumentCounts, mutated: Mutated, change: QueryChange) void {
    switch (change) {
        .none => return,
        .all => return stopQueryWatch(counts),
        .child => {},
        // The lists are of the document's own tree.
        .attribute => |attribute| if (!attribute.element.isConnected()) return,
    }
    const instance: ?*runtime.Instance = switch (mutated) {
        .instance => |node_instance| node_instance,
        .node => |node| node.registeredInstance(),
        .own => |of| of.instance,
    };
    const mutated_node = instance orelse return stopQueryWatch(counts);
    const document = nodeDocument(mutated_node) orelse return stopQueryWatch(counts);
    if (!@import("tree_ordered_map.zig").queryIndexFollows(document, change)) stopQueryWatch(counts);
}

fn stopQueryWatch(counts: *DocumentCounts) void {
    counts.version.query_watch = false;
}

noinline fn layoutChildChanged(parent: *NodeBase, child: *NodeBase, reason: LayoutChange) void {
    @import("layout_source.zig").childChanged(parent, child, reason);
}

/// What a tree version move is to the platform's layout.
const LayoutChange = @import("platform").InvalidationReason;

/// A laid-out document's tree version moved: its layout is told what moved
/// it (`DocumentCounts.version.layout_watch`).
noinline fn layoutChanged(mutated: Mutated, reason: LayoutChange) void {
    const layout_source = @import("layout_source.zig");
    const instance: *runtime.Instance = switch (mutated) {
        .instance => |node_instance| node_instance,
        .node => |node| node.registeredInstance() orelse return,
        .own => |of| return layout_source.changedIn(of.document, of.instance, reason),
    };
    layout_source.changed(instance, reason);
}

/// Start reporting `document`'s mutations to the platform's layout
/// (`DocumentCounts.version.layout_watch`): html.layout_reads', before the
/// read that lays it out, which goes on with what is counted. Stays set for the
/// document's life.
pub fn watchLayout(document: *runtime.Instance) ?*DocumentCounts {
    const counts = documentCounts(document) orelse return null;
    if (!counts.version.layout_watch) counts.version.layout_watch = true;
    return counts;
}

/// Whether `document`'s mutations are reported to the platform's layout.
pub fn layoutWatched(document: *runtime.Instance) bool {
    const counts = documentCounts(document) orelse return false;
    return counts.version.layout_watch;
}

/// A watched document mutated: whether somebody hears of it is looked at when
/// the task is over (update_the_rendering.noteChange). Not what is in no
/// document: nothing there has a style or a box, and what takes it into one is
/// a change of its own. The watch goes on.
noinline fn renderingWatchFired(counts: *DocumentCounts, mutated: Mutated) void {
    const instance: *runtime.Instance = switch (mutated) {
        .instance => |node_instance| node_instance,
        .node => |node| node.registeredInstance() orelse return,
        .own => |of| of.instance,
    };
    const node = @import("node_base.zig").ofState(instance.state);
    if (!node.is_connected and node.node_type != NodeBase.DOCUMENT_NODE) return;
    counts.version.rendering_watch = false;
    @import("update_the_rendering.zig").noteChange(nodeDocument(instance) orelse return);
}

/// The document of the node `instance`, itself for a Document. Read from the node's own document word, not the
/// ownerDocument getter through the generated interface (lane ins653 D7, [ruling ins653-8]); null for a document freed
/// under the node, as the getter's InvalidStateError said.
fn nodeDocument(instance: *runtime.Instance) ?*runtime.Instance {
    const base = @import("node_base.zig").ofState(instance.state);
    if (base.node_type == NodeBase.DOCUMENT_NODE) return instance;
    const named = base.documentInstance() orelse return instance;
    return if (base.documentIsLive()) named else null;
}

/// Report `document`'s mutations to its query index from now on. Whether they were reported until now: if not, the index
/// has no list, and says so of each it makes (`DocumentCounts.listsName`).
pub inline fn watchQueries(counts: *DocumentCounts) bool {
    if (counts.version.query_watch) return true;
    counts.version.query_watch = true;
    counts.version.query_names = 0;
    return false;
}

/// The version of what `document`'s forms hold (`DocumentCounts.forms`), or null for an instance that is no live Document:
/// what was found under it is still so while the number is the same.
pub fn formsVersion(document: *runtime.Instance) ?u32 {
    const counts = documentCounts(document) orelse return null;
    return counts.forms;
}

/// `formsVersion`, for something found now of the form or the fieldset `of`, that will be kept: a mutation that can change it
/// moves the number from here on. `ids`: those that the controls the walk passed name their forms by (dom.form_watch.idBit).
pub fn watchForms(document: *runtime.Instance, of: ?*const NodeBase, ids: u32) ?u32 {
    const counts = documentCounts(document) orelse return null;
    counts.version.forms_watch = true;
    counts.forms_ids |= ids;
    if (!inDocumentTree(of)) counts.version.forms_elsewhere = true;
    return counts.forms;
}

/// A walk of `document`'s whole tree marked each form there that holds an element from outside it; `ids` as `watchForms`' are.
pub fn knowForms(document: *runtime.Instance, ids: u32) void {
    const counts = documentCounts(document) orelse return;
    counts.version.forms_watch = true;
    counts.version.forms_known = true;
    counts.forms_ids |= ids;
}

/// The elements below `top`, a node of `document`'s, are found now for a list that asks them for `asks`: the number that it stands by,
/// until a change of what it is of or `unwatchList`. Null for an instance that is no live Document.
pub fn watchList(document: *runtime.Instance, top: *const NodeBase, asks: list_watch.Asks) ?u64 {
    const counts = documentCounts(document) orelse return null;
    counts.version.lists_watch = true;
    return counts.lists.begin(top, asks);
}

/// The list that `watchList` gave `at` is no more, or is another. `document` lives.
pub fn unwatchList(document: *runtime.Instance, by_attributes: bool, at: u64) void {
    const counts = documentCounts(document) orelse return;
    if (counts.version.lists_watch) counts.version.lists_watch = counts.lists.end(by_attributes, at);
}

/// The number that a list of `document`'s stands by now.
pub fn listVersion(document: *runtime.Instance, by_attributes: bool) ?u64 {
    const counts = documentCounts(document) orelse return null;
    return counts.lists.version(by_attributes);
}

/// Whether such a walk's marks stand (`DocumentCounts.Version.forms_known`).
pub fn formsKnown(document: *runtime.Instance) bool {
    const counts = documentCounts(document) orelse return false;
    return counts.version.forms_known;
}

/// Debug: whether what a form of `document` keeps is compared with a walk of the whole document at the first read after each change:
/// not in a large one, where a test counts what a read costs.
pub fn comparesForms(document: *runtime.Instance) bool {
    const counts = documentCounts(document) orelse return false;
    return counts.referencing_nodes <= 4096;
}

/// Whether `node` is in its document's own tree: in no shadow tree, and in no tree of its own.
fn inDocumentTree(node: ?*const NodeBase) bool {
    var at = node orelse return false;
    if (!at.is_connected) return false;
    while (at.parent_node) |parent| at = parent;
    return at.node_type == NodeBase.DOCUMENT_NODE;
}

/// Start (`on`) or stop watching `document`'s rendering
/// (`DocumentCounts.version.rendering_watch`). dom.update_the_rendering's.
pub fn watchRendering(document: *runtime.Instance, on: bool) void {
    const counts = documentCounts(document) orelse return;
    counts.version.rendering_watch = on;
}

/// `document`'s DOM tree version (see `DocumentCounts.version`), or
/// null for an instance that is not a live Document. A cache keyed on it is
/// valid while the number is unchanged.
pub fn treeVersion(document: *runtime.Instance) ?u64 {
    const counts = documentCounts(document) orelse return null;
    return counts.version.tree;
}

/// `treeVersion` for the document's layout, which asks for it before it reads what it
/// was told of and compares it: without the moves that were nothing of what is in the
/// document, which nobody told it of. A move of it that no report came with lays the
/// whole document out.
pub fn layoutAsks(document: *runtime.Instance) ?u64 {
    const counts = documentCounts(document) orelse return null;
    counts.left = false;
    // Compared with the last one only, and beside the reports: 2^16 moves that nobody
    // told of, and no fewer, would not be seen.
    return @as(u16, @truncate(counts.version.tree)) -% counts.outside;
}

/// An attribute of `element` was set, changed or removed (DOM "handle
/// attribute changes"): its node document's tree version moves. `document`
/// is that document's own node, null when it was freed under the element.
/// `name` is the attribute's, `record` what it names, and `old` the value it
/// had, held by the caller; null when it had none. `kind` is the element's name.
///
/// A layout is told of it here, but for what no box reads: the style attribute, a class,
/// an ID, the names that only rules read (attribute_names.isReadByRulesAlone), and any
/// name on an element of a kind that no box was made from an attribute of
/// (`DocumentCounts.boxed_kinds`): the x of an SVG shape, the title of a div. What
/// one of those does to a style is the style invalidation's to say, or it leaves every
/// style of the document stale (dom.style.engine.inlineStyleChanged, attributeChanged).
pub inline fn attributeChanged(element: *runtime.Instance, document: ?*NodeBase, kind: *const ElementName, name: NameId, record: *const QualifiedName, old: ?ValueId) void {
    const its = document orelse return;
    const counts = countsOfDocumentNode(its) orelse return;
    // In a document that nobody watches the version moves, and that is all.
    if (counts.version.unwatched()) return counts.version.move();
    // So it does for an element in no document, where he who watches waits for what may be seen (`isSeenByNone`).
    if (counts.version.renderingAlone()) {
        if (!@import("node_base.zig").ofState(element.state).is_connected) return counts.version.move();
    }
    // And where the layout alone watches, and has nothing to read of such an element's attributes (GitHub #1125).
    else if (counts.version.layoutAlone() and name != style_attribute and counts.boxed_kinds & DocumentCounts.kindBit(kind) == 0) {
        counts.version.move();
        counts.outside +%= 1;
        return;
    }
    watchedAttributeChanged(element, its, counts, kind, name, record, old);
}

const style_attribute = @import("attribute_names.zig").comptimeLocalId("style");

/// Whether a change of `node` is nothing to anybody: it is in no document, and who watches this one waits for what may be seen of it. (A page that has shown nothing yet waits so, and may
/// make all of its elements before it shows one.)
fn isSeenByNone(counts: *const DocumentCounts, node: *const NodeBase) callconv(hot) bool {
    return !node.is_connected and node.node_type != NodeBase.DOCUMENT_NODE and counts.version.renderingAlone();
}

noinline fn watchedAttributeChanged(element: *runtime.Instance, its: *NodeBase, counts: *DocumentCounts, kind: *const ElementName, name: NameId, record: *const QualifiedName, old: ?ValueId) void {
    const node = @import("node_base.zig").ofState(element.state);
    if (counts.version.forms_watch) counts.formsChanged(form_watch.attributeMatters(node, name, old, counts.formsWatch()));
    if (counts.version.lists_watch) counts.version.lists_watch = counts.lists.attributeMoved(node, name, old);
    const change: QueryChange = if (!counts.version.mayList(name)) .none else change: {
        // A list of a class's elements does not follow the attribute of an
        // element whose class is an SVG animation's.
        if (name == comptime @import("attribute_names.zig").comptimeLocalId("class")) {
            if (@import("element_data.zig").ofNode(node)) |data| if (data.hasAnimatedClass()) break :change .all;
        }
        break :change .{ .attribute = .{ .element = node, .name = name, .old = old } };
    };
    const read_by_none = @import("attribute_names.zig").isReadByRulesAlone(name, record) or (name != style_attribute and counts.boxed_kinds & DocumentCounts.kindBit(kind) == 0);
    // (What a new element is given for its style is nothing to a layout until it comes into the document, which marks its style
    // and tells of it: dom.style.invalidation `markInserted`. The caller says nothing of it before that, so the version that the
    // layout compares stays where it is.)
    const told: Told = if (read_by_none or name == style_attribute and !node.is_connected) .outside else .of(counts, node, .attribute);
    bumpTreeVersion(counts, .{ .own = .{ .instance = element, .document = its } }, if (name == style_attribute and told == .report) .by_caller else told, change);
}

/// The class that selectors match on `element` is another, and no attribute
/// changed: an SVG animation gives it, or gives it no more (dom.smil; GitHub
/// #140). Its node document's tree version moves as for the attribute, and
/// the lists of its queries are made again.
pub fn animatedClassChanged(element: *runtime.Instance) void {
    const node = @import("node_base.zig").ofState(element.state);
    const counts = countsOfNodeDocument(node) orelse return;
    if (counts.version.lists_watch) counts.version.lists_watch = counts.lists.classesAnimated();
    bumpTreeVersion(counts, .{ .instance = element }, .of(counts, node, .attribute), .all);
}

/// `node`'s data changed (DOM "replace data", steps 5-7): its node
/// document's tree version moves, whether or not `node` has a parent - as
/// Blink's CharacterData::SetDataAndUpdate and WebKit's
/// CharacterData::notifyParentAfterChange move theirs. A live collection of
/// elements does not read data, but an XPath iterator's nodes may.
pub fn characterDataChanged(node: *runtime.Instance) void {
    const base = @import("node_base.zig").ofState(node.state);
    if (countsOfNodeDocument(base)) |counts| bumpTreeVersion(counts, .{ .instance = node }, .of(counts, base, .text), .none);
}

/// `characterDataChanged` for a caller that has `counts`, those of the node document of `node`.
pub inline fn characterDataChangedIn(node: *NodeBase, counts: *DocumentCounts) void {
    bumpTreeVersion(counts, .{ .node = node }, .of(counts, node, .text), .none);
}

/// Which form owns `element`, or whether it is listed at all, changed without
/// a tree mutation: the parser recorded its form association (HTML "create
/// an element for a token" step 15 - after insertion when the inert parser
/// converts a whole tree), or a form-associated custom element's upgrade
/// made it listed (HTML "upgrade an element" steps 11-12). Its node
/// document's tree version moves, so a cache of form membership keyed on the
/// version - a form's elements collection, its named properties - reads the
/// tree again. Blink's HTMLFormElement::Associate and Disassociate invalidate
/// the form's listed elements and collections the same way.
pub fn formAssociationChanged(element: *runtime.Instance) void {
    const node = @import("node_base.zig").ofState(element.state);
    if (countsOfNodeDocument(node)) |counts| {
        counts.formsMoved(.names_form);
        bumpTreeVersion(counts, .{ .instance = element }, .of(counts, node, .attribute), .none);
        // Its styles, and those of the form that it had and of the one that it has, for a document whose style was ever read.
        const document = node.documentBase() orelse return;
        if (document.documentBits().styles_read) @import("style/invalidation.zig").formOwnerChanged(node, document);
    }
}

/// What the owners supply: the Document impl its counts, the Node impl the
/// counts of a node's live node document (it keeps the document's slab
/// generation beside the pointer, so a document freed under its node reads
/// as none, without the ownerDocument getter's warning).
pub const Hooks = struct {
    document_counts: ?*const fn (document: *runtime.Instance) ?*DocumentCounts = null,
    node_document_counts: ?*const fn (node: *runtime.Instance) ?*DocumentCounts = null,
    /// The Node impl's: `list`, `node`'s childNodes list, is being freed.
    child_nodes_freed: ?*const fn (node: *runtime.Instance, list: *runtime.Instance) void = null,
    /// This module's own: engine.keepWrapperInYoungCollections for `node`. Where nothing is installed there is no engine, and
    /// none is linked: a tree is linked in src/dom's own tests too (`wrapperStays`).
    wrapper_stays: ?*const fn (node: *runtime.Instance) void = null,
};

// process-wide: the Document and Node impls' accessors for the counts - the same functions for every Browser, installed only at process start (process_start.zig)
var hooks: Hook(Hooks) = .init(.{});

/// Called by Document's and Node's installHooks, once each, at process
/// start; each installs only its own entry. The wrapper link's two hooks
/// (runtime.lifetime) are this module's own and go in with them.
///
/// Installing what is installed writes nothing (`merged`, and Hook.install
/// compares): a test start's re-install while another Browser's thread
/// reads the hooks is then no data race (ThreadSanitizer, the many-Browsers
/// variant: lane tsanfix1's instances_isolation, parser_stable_activity,
/// rf_url_accessors, script_delivery_drop and parser_ownership).
pub fn install(owned: Hooks) void {
    const current = hooks.get();
    var ours = owned;
    ours.wrapper_stays = keepInYoungCollections;
    // Through install even when nothing changes: the slot refuses a write
    // outside the process start either way.
    hooks.install(merged(current, ours) orelse current);
    runtime.lifetime.install(.{
        .acquire = wrapperAcquire,
        .release = wrapperRelease,
        .slot_of = wrapperSlotOf,
        .target_of_slot = wrapperTargetOfSlot,
        // The wrapper redesign's P5: the walk the engine's collector runs
        // from a reachable or kept node (dom.wrapper_tracing).
        .trace_tree = wrapper_tracing.traceTree,
        // Refcount step 8: a node that keeps values for script gets a
        // wrapper young-generation collections keep (wrapperKeepsValues).
        .keeps_values = wrapperKeepsValues,
        // Lane dm2, batch B: which trees die with the wrappers a full
        // collection found dead, asked at the end of its marking
        // (dom.dying_trees).
        .dying_with = dying_trees.dyingWith,
        // Lane node650: the references of a collection's dead wrappers go
        // together, and the lone nodes they alone held with them.
        .release_dead = refcount_teardown.releaseDead,
        .weigh = refcount_teardown.weighEvenly,
    });
}

/// `current` with `owned`'s non-null entries, or null when that changes
/// nothing - the install then writes nothing.
fn merged(current: Hooks, owned: Hooks) ?Hooks {
    var next = current;
    inline for (@typeInfo(Hooks).@"struct".field_names) |field_name| {
        if (@field(owned, field_name)) |accessor| @field(next, field_name) = accessor;
    }
    return if (std.meta.eql(next, current)) null else next;
}

test "installing the counts' accessors already installed writes nothing; a new one is a write" {
    const T = struct {
        fn counts(_: *runtime.Instance) ?*DocumentCounts {
            return null;
        }
        fn nodeCounts(_: *runtime.Instance) ?*DocumentCounts {
            return null;
        }
    };
    const installed: Hooks = .{ .document_counts = &T.counts, .node_document_counts = &T.nodeCounts };
    // A test start's re-install: Document's entry, then Node's, again.
    try std.testing.expect(merged(installed, .{ .document_counts = &T.counts }) == null);
    try std.testing.expect(merged(installed, .{ .node_document_counts = &T.nodeCounts }) == null);
    // The process start's first install of an entry.
    const first = merged(.{}, .{ .document_counts = &T.counts }) orelse return error.TestExpectedWrite;
    try std.testing.expect(first.document_counts == &T.counts);
    try std.testing.expect(first.node_document_counts == null);
}

// ============================================================================
// The wrapper link (design 2.1, section 7 step 4): a node's wrapper owns one
// reference. The adapter takes it when it caches the wrapper and releases it
// when the wrapper is finalized, through runtime.lifetime, which reaches these
// two. No ledger is wired to the agent (the references are `ref`/`deref`
// without one); since step 7 a release that leaves a tree with no hold queues
// it (`lowered` -> dom.refcount_teardown.settle).
// ============================================================================

/// runtime.lifetime's acquire hook: `instance` (a node: its VTable is
/// counted) got a wrapper, which takes one reference on its NodeBase - the
/// target the adapter keeps beside the wrapper. A node's first wrapper adopts
/// the reference the node was born with when its creator still offers it
/// (refcount7): WebKit's binding moves the created `Ref` into the new wrapper
/// (bindings/js/JSDOMWrapperCache.h `createWrapper`, reached from
/// `toJSNewlyCreated`), so a node script made counts its wrapper's alone.
pub fn wrapperAcquire(instance: *runtime.Instance) ?*anyopaque {
    const node = instance_bridge.getNodeBase(instance) orelse return null;
    if (node.rc_flags.creator) {
        // Adopted: the count already holds it.
        node.rc_flags.creator = false;
        return node;
    }
    wrapperRef(node);
    return node;
}

/// `wrapperAcquire` for a node an adapter has in hand, whose own words it has
/// read (`NodeBase.wrapsPlainly`: it stands, its teardown has not begun, it has
/// no wrapper): the new wrapper's reference, in place. The V8 adapter's one
/// entry calls it (plain_node_wrap.zig; GitHub #650).
pub inline fn wrapperTakes(node: *NodeBase) void {
    refcount_audit.checkRead(node, .reference, @returnAddress());
    if (builtin.mode == .debug) invariant.assert(!node.rc_flags.destroying and node.wrapper.isEmpty(), @src());
    if (node.rc_flags.creator) {
        // Adopted: the count already holds it.
        node.rc_flags.creator = false;
        return;
    }
    takeReference(node, null);
}

/// The engine dropped `node`'s wrapper in a collection that may free nothing
/// and run nothing (V8's young ones): the wrapper's reference goes here and
/// now when that is all there is to it. True when it went. False, with
/// nothing changed, when it may be the last hold of the node's tree - which is
/// then queued for its teardown - or the node is a Document, whose reference
/// let go has work to do (`refcount_teardown.documentDereffed`): the caller
/// keeps it for its agent's safe point (`wrapperRelease`).
///
/// On the agent's thread, wherever the engine may collect. What it writes is
/// the node's count, and the words up to the first ancestor something else
/// keeps: never a root's to zero, so no document's count. The code a
/// collection interrupts stands between two of its own changes to the counts,
/// or has made its change to these words already: a link writes them with no
/// allocation between (`linkChild`, `unlink`, `moveChild`, `hostAttached`), and
/// what it writes after the platform's layout or a rendering request was told -
/// a document's foreign holds - is about a root whose word this leaves as it
/// was.
pub inline fn wrapperLeaves(node: *NodeBase) bool {
    return wrapperLeavesHere(node) orelse wrapperLeavesAny(node);
}

/// `wrapperLeaves` for the two kinds of node nearly every wrapper a page drops
/// is one's; null, with nothing changed, for any other (`wrapperLeavesAny`).
/// Each has its wrapper's reference alone, and nothing held below it.
pub inline fn wrapperLeavesHere(node: *NodeBase) ?bool {
    if (node.subtree_holds != 1) return null;
    // The root of its tree, which that reference is the last hold of: an
    // element made, looked at and dropped. (Of a shadow root whose host
    // something keeps it is not the last; the safe point finds that.)
    if (node.rc == NodeBase.rc_one) return false;
    // With a parent something else keeps: a child of a tree script walked
    // (`takeReference`'s one step).
    if (node.rc == NodeBase.rc_one | NodeBase.rc_parent_bit) if (node.parent_node) |parent| if (parent.subtree_holds > 1) {
        node.rc = NodeBase.rc_parent_bit;
        node.subtree_holds = 0;
        parent.subtree_holds -= 1;
        return true;
    };
    return null;
}

/// Whether nothing but the wrapper in `slot` leads to that wrapper's node, or ever will: it is in no tree, and that reference is the last
/// hold of what is below it. A young collection asks, of a wrapper that script has changed (engines/v8/young_nodes.zig `begins`). False
/// for a node that another has without a hold of its own - an attribute its element, a shadow root or a template's contents their host.
pub fn onlyItsWrapperHolds(slot: *engine.NodeWrapperSlot) callconv(hot) bool {
    const node = nodeOfWrapperSlot(slot);
    if (node.rc != NodeBase.rc_one or node.subtree_holds != 1 or node.rc_flags.hosted) return false;
    return switch (node.node_type) {
        NodeBase.ELEMENT_NODE, NodeBase.TEXT_NODE, NodeBase.COMMENT_NODE => true,
        else => false,
    };
}

pub noinline fn wrapperLeavesAny(node: *NodeBase) bool {
    const count_before = node.rc;
    if (node.node_type == NodeBase.DOCUMENT_NODE) return false;
    if (count_before >= 2 * NodeBase.rc_one) {
        node.rc = count_before - NodeBase.rc_one;
        return true;
    }
    // Its only reference, which should be there.
    if (count_before < NodeBase.rc_one) return false;
    // Up to the first of the node and its ancestors that something else keeps.
    var keeper: *NodeBase = node;
    while (keeper.subtree_holds == 1) keeper = up(null, keeper) orelse return false;
    if (keeper.subtree_holds == 0) return false;
    node.rc = count_before - NodeBase.rc_one;
    keeper.subtree_holds -= 1;
    var kept_by_it: *NodeBase = node;
    while (kept_by_it != keeper) {
        kept_by_it.subtree_holds = 0;
        kept_by_it = up(null, kept_by_it) orelse invariant.fail(@src(), "a node's keeper is above it");
    }
    return true;
}

/// runtime.lifetime's release hook: the wrapper that took a reference on
/// `target` (what `wrapperAcquire` answered) lets it go.
pub fn wrapperRelease(target: *anyopaque) void {
    wrapperDeref(@ptrCast(@alignCast(target)));
}

/// `wrapperRelease` at a point where a tree that nothing holds may be freed at once (refcount_teardown.releaseDead): when
/// that reference was the last hold of a tree, the tree's root, its document not told yet. The caller frees the tree and
/// tells the document of all it freed (`loneTreesFreed`), or gives the tree to its queue (`treeHeldNoMore`). Null when
/// something holds the tree still, or it is one the counts end elsewhere: a document's, a host's. Never a Document's own
/// reference, whose end has work to do (`refcount_teardown.documentDereffed`).
pub fn wrapperReleaseHere(node: *NodeBase) ?*NodeBase {
    if (builtin.mode == .debug) invariant.assert(node.node_type != NodeBase.DOCUMENT_NODE, @src());
    if (!isHeld(node)) {
        violate(null, "a wrapper released node {*}, whose count is zero", .{node});
        return null;
    }
    node.rc -= NodeBase.rc_one;
    if (isHeld(node)) return null;
    const tree_root = lower(null, node) orelse return null;
    if (tree_root.node_type != NodeBase.DOCUMENT_NODE and tree_root.parent_node == null and !tree_root.rc_flags.hosted and !tree_root.rc_flags.garbage) return tree_root;
    treeHeldNoMore(tree_root);
    return null;
}

/// Nothing holds the tree of `tree_root`: its document hears of it, and it is queued for its teardown.
pub fn treeHeldNoMore(tree_root: *NodeBase) void {
    treeLetGo(tree_root);
    lowered(tree_root);
}

/// runtime.lifetime's slotOf hook: the engine's wrapper slot of `target`
/// (what `wrapperAcquire` answers: a NodeBase) - NodeBase.wrapper, which the
/// adapter reads and writes through this and never by name (the wrapper
/// redesign's P1, tmp/redesign/wrapper-redesign-design.md section 3.3).
pub fn wrapperSlotOf(target: *anyopaque) *engine.NodeWrapperSlot {
    const node: *NodeBase = @ptrCast(@alignCast(target));
    return &node.wrapper;
}

/// runtime.lifetime's keeps_values hook: whether the node keeps values for
/// script that the walk comes to by the node's wrapper alone - its event
/// listener list was made, or an observer is registered on it, and it is or
/// was below another node (dom.wrapper_tracing.stay; `traces_held.stays`,
/// never cleared). The engine asks where it wraps the node.
pub fn wrapperKeepsValues(target: *anyopaque) bool {
    const node: *NodeBase = @ptrCast(@alignCast(target));
    return node.traces_held.stays;
}

fn keepInYoungCollections(node: *runtime.Instance) void {
    engine.keepWrapperInYoungCollections(node, true);
}

/// Each wrapper that `node` has stays through young-generation collections from here (dom.wrapper_tracing.stay).
pub fn wrapperStays(node: *runtime.Instance) void {
    (hooks.read().wrapper_stays orelse return)(node);
}

/// runtime.lifetime's targetOfSlot hook: the node whose wrapper slot `slot`
/// is - `wrapperSlotOf`'s inverse (the wrapper redesign's P4: V8's node
/// anchor holds the slot, tmp/redesign/wrapper-redesign-design.md 4.1).
pub fn wrapperTargetOfSlot(slot: *engine.NodeWrapperSlot) *anyopaque {
    return nodeOfWrapperSlot(slot);
}

/// `wrapperTargetOfSlot`, typed: for the binding's direct members (engines/v8 direct_members.zig, lane bind621).
pub fn nodeOfWrapperSlot(slot: *engine.NodeWrapperSlot) callconv(hot) *NodeBase {
    return @fieldParentPtr("wrapper", slot);
}

/// A wrapper's reference on `node` (`ref` without a ledger): a count going
/// from zero to one makes the node a hold along its host-including chain.
pub fn wrapperRef(node: *NodeBase) void {
    unledgeredRef(node, "a wrapper");
}

/// A wrapper's reference on `node` ends (`deref` without a ledger): the count
/// reaching zero ends the hold along the host-including chain, and a root
/// whose word reaches zero is flagged and queued on its agent's deferred
/// teardown queue (refcount step 7) - never freed here.
pub fn wrapperDeref(node: *NodeBase) void {
    unledgeredDeref(node, "a wrapper");
}

// ============================================================================
// Holders' references (design section 7, step 5): a holder that is not the
// tree - a MutationRecord, a static NodeList, a live collection - takes one
// reference on each node it holds, for as long as it holds it (WebKit's
// ChildListRecord keeps `Ref<ContainerNode> m_target`, StaticNodeList a
// `Vector<Ref<Node>>`, a collection `Ref<ContainerNode> m_ownerNode`).
// No ledger is wired to the agent yet, so these are `ref` and `deref` without
// one, as the wrapper's are. They decide frees since step 7: a node a holder
// counts outlives its wrapper's collection (tests/v8/wr1_counted_hold_test.zig).
// A holder still keeps its old net - a node freed under it is FORGOTTEN,
// never released (dom.node_holds) - for the free made whatever the counts say
// (a forced realm end's coordinated teardown; see the file's header).
// ============================================================================

/// A holder's reference on `node` (`ref` without a ledger).
///
/// An add in line where the node is held already and no teardown of it runs: a querySelectorAll() result takes one on each of
/// its nodes, and most of them have one from the result before it. Out of line it was 17 instructions of each node (lane
/// sel667, GitHub #689).
pub inline fn holderRef(node: *NodeBase) void {
    // From one reference to the last but one.
    if (node.rc -% NodeBase.rc_one < std.math.maxInt(u32) - 2 * NodeBase.rc_one and !node.rc_flags.destroying) {
        refcount_audit.checkRead(node, .reference, @returnAddress());
        node.rc +%= NodeBase.rc_one;
        return;
    }
    firstHolderRef(node);
}

/// `holderRef` as many times as one owner holds `node`: a new range starts and ends in one node.
pub inline fn holderRefs(node: *NodeBase, comptime times: u32) void {
    if (node.rc -% NodeBase.rc_one < std.math.maxInt(u32) - (times + 1) * NodeBase.rc_one and !node.rc_flags.destroying) {
        refcount_audit.checkRead(node, .reference, @returnAddress());
        node.rc +%= times * NodeBase.rc_one;
        return;
    }
    for (0..times) |_| holderRef(node);
}

noinline fn firstHolderRef(node: *NodeBase) void {
    unledgeredRef(node, "a holder");
}

/// A holder's reference on `node` ends (`deref` without a ledger): in line, as `holderRef`, where the node is held after it
/// too. Of a Document each end is looked at (`unledgeredDeref`).
pub inline fn holderDeref(node: *NodeBase) void {
    if (node.rc >= 2 * NodeBase.rc_one and node.node_type != NodeBase.DOCUMENT_NODE) {
        node.rc -%= NodeBase.rc_one;
        return;
    }
    lastHolderDeref(node);
}

/// Whether `node` is held by more than one reference: a holder that lets it go (`holderDeref`) frees nothing and has nothing
/// to look at. Of a Document the references that are its own pending work do not count (`unledgeredDeref`): what is left when
/// there are no others is looked at (refcount_teardown.documentDereffed).
pub inline fn isHeldBesides(node: *const NodeBase) bool {
    return isHeldBesidesBy(node, 1);
}

/// `isHeldBesides` for a holder with `ends` references that lets all of them go.
pub inline fn isHeldBesidesBy(node: *const NodeBase, ends: u32) bool {
    const held = node.rc / NodeBase.rc_one;
    return held > ends and (node.node_type != NodeBase.DOCUMENT_NODE or held - ends > refcount_teardown.ownWorkOf(@constCast(node)));
}

/// The `ends` references that `isHeldBesidesBy` answered for end: `node` has others, so nothing is freed and nothing looked at.
pub inline fn holderDerefBesides(node: *NodeBase, ends: u32) void {
    if (builtin.mode == .debug) invariant.assert(isHeldBesidesBy(node, ends), @src());
    node.rc -%= ends * NodeBase.rc_one;
}

noinline fn lastHolderDeref(node: *NodeBase) void {
    unledgeredDeref(node, "a holder");
}

/// `holderDeref` by the plain end of a dead object that held `node`, `instance`'s, since `generation`
/// (runtime.VTable.ends_plainly). The last reference is `queue`'s from here where it takes it: it ends it once every object
/// of the run has ended (gc.DeferredTeardown.takeLastHold), as a dead wrapper's.
pub inline fn holderLeaves(node: *NodeBase, instance: *runtime.Instance, generation: u64, queue: ?*runtime.gc.DeferredTeardown) void {
    if (isHeldBesides(node)) {
        node.rc -%= NodeBase.rc_one;
        return;
    }
    if (node.node_type != NodeBase.DOCUMENT_NODE) if (queue) |last| if (last.takeLastHold(.{ .target = node, .instance = instance, .generation = generation })) return;
    lastHolderDeref(node);
}

/// Whether the counts free `document` - a Document whose holder has just
/// let it go (`holderDeref`) - by themselves: it is queued as garbage
/// already, or something still holds it or a tree of it (its wrapper, a
/// holder, a node of its tree, a held detached tree - decision D6), whose
/// end queues it. False where the counts cannot free it: its realm has no
/// deferred teardown queue (an engine-less realm), or the queue is closed
/// (its agent ending) - the holder then frees it itself, as before the
/// counts decided (the realm's or the Browser's end).
pub fn countsFreeDocument(document: *NodeBase) bool {
    const instance = document.registeredInstance() orelse return false;
    const queue = refcount_teardown.queueOf(instance) orelse return false;
    if (queue.closed) return false;
    if (document.rc_flags.garbage) return true;
    if (document.subtree_holds != 0) return true;
    const counts = countsOfDocumentNode(document) orelse return false;
    return counts.foreign_holds != 0;
}

/// `ref` without a ledger, for the references production takes before step 7
/// wires one to the agent: a violation is an error log naming `who`.
fn unledgeredRef(node: *NodeBase, comptime who: []const u8) void {
    unledgeredRefIn(node, who, null);
}

/// `unledgeredRef` where the caller has read `node`'s node document (`document`).
inline fn unledgeredRefIn(node: *NodeBase, comptime who: []const u8, document: ?SharedDocument) void {
    refcount_audit.checkRead(node, .reference, @returnAddress());
    // A reference on a garbage tree's root is a resurrection (the walk below
    // reaches the flagged root and clears it): counted, never refused - a
    // refused reference would leave a holder the slice then frees under.
    if (node.rc_flags.destroying) {
        violate(null, who ++ " took a reference on node {*} during its teardown", .{node});
        return;
    }
    if (node.rc > std.math.maxInt(u32) - NodeBase.rc_one) {
        violate(null, "the reference count of node {*} overflowed", .{node});
        return;
    }
    takeReference(node, document);
}

/// One reference more on `node`, whatever took it; `document` as `unledgeredRefIn` has it.
inline fn takeReference(node: *NodeBase, document: ?SharedDocument) void {
    const was_held = isHeld(node);
    node.rc += NodeBase.rc_one;
    if (was_held) return;
    // The climb's one step, for a node nothing held at or below whose parent
    // keeps something already: a child of a tree script walks.
    if (node.subtree_holds == 0) if (node.parent_node) |parent| if (parent.subtree_holds != 0) {
        node.subtree_holds = 1;
        parent.subtree_holds += 1;
        return;
    };
    if (raise(null, node)) |tree_root| treeHeldIn(tree_root, document);
}

/// `deref` without a ledger (see `unledgeredRef`).
fn unledgeredDeref(node: *NodeBase, comptime who: []const u8) void {
    unledgeredDerefIn(node, who, null);
}

/// `unledgeredDeref` where the caller has read `node`'s node document (`document`).
inline fn unledgeredDerefIn(node: *NodeBase, comptime who: []const u8, document: ?SharedDocument) void {
    if (!isHeld(node)) {
        violate(null, who ++ " released node {*}, whose count is zero", .{node});
        return;
    }
    node.rc -= NodeBase.rc_one;
    // A Document whose last reference from outside its own pending work went
    // (its wrapper's, a holder's, its creator's; a Window holds its document
    // counted): its parser detaches and, unobserved, its lifecycle tasks drop
    // (refcount_teardown.documentDereffed, WebKit's removedLastRef).
    if (node.node_type == NodeBase.DOCUMENT_NODE and refcount_teardown.mayHaveOwnWork(node)) refcount_teardown.documentDereffed(node);
    if (isHeld(node)) return;
    const tree_root = lower(null, node) orelse return;
    treeLetGoIn(tree_root, document);
    lowered(tree_root);
}

// ---- The garbage moments (step 7: counts decide, dom.refcount_teardown) -----

/// `tree_root`'s word was lowered, or it is a root since just now: when that
/// left it garbage, it is flagged and queued for teardown (never freed here:
/// decision D8).
inline fn lowered(tree_root: *NodeBase) void {
    // Still held, linked or hosted, or queued already: field tests only (the
    // common case - a removal of a held subtree, a deref that is not the last).
    if (tree_root.subtree_holds != 0 or tree_root.parent_node != null or tree_root.rc_flags.hosted or tree_root.rc_flags.garbage) return;
    settleTree(tree_root);
}

noinline fn settleTree(tree_root: *NodeBase) void {
    refcount_teardown.settle(tree_root, if (tree_root.node_type == NodeBase.DOCUMENT_NODE) documentForeignHolds(tree_root) else null);
}

/// The foreign holds of `node`'s node document fell: the document may be
/// garbage now (decision D6: its tree waits for them).
fn documentLowered(node: *NodeBase) void {
    lowered(node.documentBase() orelse return);
}

/// `node`'s node document's NodeBase while that document is alive (the
/// Node impl's generation check answers counts for it), else null; a
/// Document is its own. Diagnostics only (refcount_audit's report URLs).
pub fn liveNodeDocument(node: *NodeBase) ?*NodeBase {
    if (node.node_type == NodeBase.DOCUMENT_NODE) return node;
    _ = countsOfNodeDocument(node) orelse return null;
    return node.documentBase();
}

/// The foreign holds of `document` (a Document's NodeBase), or null when it
/// has no counts.
pub fn documentForeignHolds(document: *NodeBase) ?u32 {
    const counts = countsOfDocumentNode(document) orelse return null;
    return counts.foreign_holds;
}

/// About how much of its Browser's DOM memory the nodes hold that have `document` for their node document, its tree and its detached ones, each as
/// much as the Browser's nodes do on average.
pub fn documentHolds(document: *runtime.Instance) usize {
    const counts = countsOfDocumentNode(instance_bridge.getNodeBase(document) orelse return 0) orelse return 0;
    const scope = runtime.BrowserScope.ofInstance(document);
    return scope.dom_memory.live / @max(1, instance_bridge.entryCount(scope)) * counts.referencing_nodes;
}

/// Whether `document`, a garbage Document whose teardown slice has come,
/// must wait: detached trees of it are still to be freed (`foreign_roots`),
/// whose teardown reads it. Then it is marked to be queued again when the
/// last of them goes (`foreignRootLeft`), and its slice frees nothing.
pub fn documentWaitsForTrees(document: *NodeBase) bool {
    const counts = countsOfDocumentNode(document) orelse return false;
    if (counts.foreign_roots == 0) return false;
    counts.awaiting_trees = true;
    return true;
}

/// A node became a detached root of its document (flagged `foreign`; the
/// document's counts are `counts`): the document's free waits for it.
fn foreignRootJoined(counts: ?*DocumentCounts) void {
    if (counts) |c| addTo(&c.foreign_roots, 1, "foreign_roots");
}

/// A node is no longer a detached root of the document whose counts are
/// `counts` and whose NodeBase is `document` (linked, hosted, adopted out or
/// freed). The last of them gone, a garbage document waiting for them is
/// queued again (`documentWaitsForTrees`).
fn foreignRootLeft(counts: ?*DocumentCounts, document: ?*NodeBase) void {
    foreignRootsLeft(counts orelse return, document, 1);
}

fn foreignRootsLeft(counts: *DocumentCounts, document: ?*NodeBase, n: u32) void {
    addTo(&counts.foreign_roots, -@as(i64, n), "foreign_roots");
    if (counts.foreign_roots != 0 or !counts.awaiting_trees) return;
    counts.awaiting_trees = false;
    if (document) |d| refcount_teardown.queueWaitingDocument(d);
}

// ============================================================================
// The creator's reference (refcount7; design 1.2, "the creator of a node
// until it hands the node on"). A node is born with one reference, its
// creator's (`rc_one`), flagged `RcFlags.creator` while the creator still has
// it to offer. WebKit's create functions return `Ref<T>` (Document::
// createTextNode returns `Text::create(...)`): the binding moves it into the
// new wrapper (bindings/js/JSDOMWrapperCache.h `createWrapper`, reached from
// `toJSNewlyCreated`: "domObject is moved into the wrapper, which keeps it
// alive"), and a native creator's `Ref` ends at its scope once the parent bit
// keeps the node. Blink has no such reference: `MakeGarbageCollected` objects
// live while traced (core/dom/text.cc `Text::Create`). Here the creator's
// reference is handed on in one of four ways:
//   * the node's first wrapper adopts it (`wrapperAcquire`): every node a
//     script-facing creator returns - Document's create methods, the
//     constructors, cloneNode/importNode, createContextualFragment, a custom
//     element's construction - is wrapped as it is returned;
//   * the node's first insertion ends it (`linkChild`, `hostAttached`): every
//     node a native creator builds into a tree - the fragment parser,
//     DOMParser, cloning's descendants, createHTMLDocument's elements, a
//     shadow root, a template's contents;
//   * a creator that hands its reference on itself claims it at creation
//     (`claimCreatorReference`): the HTML parser (decision D-A);
//   * a creator that drops its node unwrapped and uninserted frees it
//     (`dom.node_creation.destroyUninserted`: the old net, until step 7 makes
//     that a release, `releaseCreatorReference`).
// A Document is born offering its reference too (step 5i, lane refcount8):
// the holder it is made for takes it over (`takeOverCreatorReference`), or
// its first wrapper does.
// ============================================================================

/// A holder that would take a reference on `node` takes its creator's over
/// instead, when the creator still offers it (the HTML parser's structures,
/// decision D-A): true when it did - the count is unchanged, the claimer
/// holds it now; false when something took it first (a custom element
/// constructor's wrapper can), and the claimer takes its own.
pub fn claimCreatorReference(node: *NodeBase) bool {
    if (!node.rc_flags.creator) return false;
    node.rc_flags.creator = false;
    return true;
}

/// A Document's creator hands the document to script (DOMParser,
/// DOMImplementation, `new Document()`, parseHTMLUnsafe, XHR's response
/// document): its first wrapper takes its born reference over. Nothing to
/// do since refcount step 5i (lane refcount8): a Document is born offering
/// its reference like every node, and the holder a document is made for
/// takes it over itself (`takeOverCreatorReference`: a Window, a template's
/// owner document's holder, an SVG resource). Kept so the creators' hand-offs
/// stay named where they happen.
pub fn offerDocument(document: *runtime.Instance) void {
    _ = document;
}

/// A holder that keeps `node` for as long as it lives - a Window its
/// associated Document, a document its template contents owner document,
/// an SVG resource its parsed document - takes its counted reference and
/// ends the creator's, if the creator still offers it (refcount step 5i):
/// the count stays one per holder, whoever wrapped the node first. The
/// caller has taken its own reference (`holderRef`, a node_holds hold).
pub fn takeOverCreatorReference(node: *NodeBase) void {
    releaseCreatorReference(node);
}

/// The creator drops `node` neither wrapped nor inserted: its born reference
/// ends, if it still has it. Nothing is freed here (shadow mode: the
/// creator's `dom.node_creation.destroyUninserted` frees it; step 7 makes
/// this the free's cause).
pub fn releaseCreatorReference(node: *NodeBase) void {
    if (!node.rc_flags.creator) return;
    node.rc_flags.creator = false;
    unledgeredDeref(node, "a creator");
}

/// `releaseCreatorReference` where the creator tears `node` down itself, now
/// (`dom.node_creation.destroyUninserted`): nothing is queued, which the
/// teardown would only take back out of the queue. A Document's reference ends
/// as any other's: its parser and its pending work hear of it.
pub fn endCreatorReferenceForTeardown(node: *NodeBase) void {
    if (node.node_type == NodeBase.DOCUMENT_NODE) return releaseCreatorReference(node);
    if (!node.rc_flags.creator) return;
    node.rc_flags.creator = false;
    dropRootReferenceForLink(node, "a creator's reference", null);
}

/// `node`, a root about to be linked under a parent or a host, has its
/// creator's reference still: the tree takes it over, so it ends now (the
/// parent bit, or the hosted link, keeps the node). O(1): only the node's
/// own word moves (and, a detached root of its document, its document's
/// foreign holds) - the link then carries what is left. Never garbage: the
/// node is being linked.
inline fn endCreatorReferenceForLink(node: *NodeBase, document: ?SharedDocument) void {
    if (!node.rc_flags.creator) return;
    node.rc_flags.creator = false;
    dropRootReferenceForLink(node, "a creator's reference", document);
}

/// `node`, a root about to be linked, lets go of one reference the link
/// takes over (the creator's, a remover's): O(1), only the node's own word
/// and - a detached root of its document - its document's foreign holds
/// move; the link then carries what is left. Never garbage: the node is
/// being linked, or torn down by the caller. `document`: the node's, where the
/// caller has read it.
fn dropRootReferenceForLink(node: *NodeBase, comptime what: []const u8, document: ?SharedDocument) void {
    if (node.rc < NodeBase.rc_one) {
        violate(null, "node {*} gave up " ++ what ++ " it does not hold", .{node});
        return;
    }
    node.rc -= NodeBase.rc_one;
    if (isHeld(node)) return;
    if (node.subtree_holds == 0) {
        violate(null, "subtree_holds of node {*} would become -1", .{node});
        return;
    }
    node.subtree_holds -= 1;
    if (node.subtree_holds == 0) treeLetGoIn(node, document);
}

/// The nodes of `tree_root`'s host-including tree whose born reference is
/// still their creator's: all of them, and those it alone holds (count 1).
/// CRANE_REFCOUNT_CHECK's census at a document's free (Document.deinitOwn).
pub const CreatorCensus = struct { holding: u64 = 0, alone: u64 = 0 };

pub fn creatorCensus(tree_root: *NodeBase) CreatorCensus {
    var census: CreatorCensus = .{};
    addCreatorCensus(tree_root, &census);
    return census;
}

/// Iterative over the tree (a deep tree must not overflow the stack);
/// recursive only into hosted roots, which nest as shallowly as shadow trees
/// and templates do.
fn addCreatorCensus(tree_root: *NodeBase, census: *CreatorCensus) void {
    var node: *NodeBase = tree_root;
    while (true) {
        if (node.rc_flags.creator) {
            census.holding += 1;
            if (count(node) == 1) census.alone += 1;
        }
        var hosted: [2]?*NodeBase = undefined;
        for (hostedRootsOf(node, &hosted)) |maybe| if (maybe) |hosted_root| addCreatorCensus(hosted_root, census);
        node = nextInTree(tree_root, node) orelse return;
    }
}

/// The node after `node` in tree order within `tree_root`'s tree (not into
/// hosted roots), or null at the end.
pub fn nextInTree(tree_root: *NodeBase, node: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var current = node;
    while (current != tree_root) {
        if (current.next_sibling) |sibling| return sibling;
        current = current.parent_node orelse return null;
    }
    return null;
}

/// `list`, the childNodes list of `node` (live, and holding `node`), is
/// being freed: `node`'s caches of it let it go. A node's caches of its
/// collections are RAW - the list holds the node, never the reverse (design
/// section 3, "node -> childNodes list -> node"), so no cycle - and must not
/// outlive the list: the next read makes a new one.
pub fn childNodesFreed(node: *runtime.Instance, list: *runtime.Instance) void {
    const accessor = hooks.read().child_nodes_freed orelse return;
    accessor(node, list);
}

/// `document`'s counts, or null for an instance that is not a live Document
/// (or before the Document impl installed its hook).
pub fn documentCounts(document: *runtime.Instance) ?*DocumentCounts {
    const accessor = hooks.read().document_counts orelse return null;
    return accessor(document);
}

/// Where a Document's counts sit from its own NodeBase: both are in its State
/// block, which every interface below Document starts with - as Element's
/// data is found from its node (element_data.zig). One load and one test in
/// place of two accessor calls (lane ins653 D16, [ruling ins653-28] 4).
const counts_from_node: usize = @offsetOf(interfaces.Document.State, "_embedded") +
    @offsetOf(@FieldType(interfaces.Document.State, "_embedded"), "refcounts") -
    @import("node_base.zig").offset_in_state;

/// Document's bit of `NodeBase.live`: its state is made and not torn down.
pub const document_level: u8 = 1 << 1;
comptime {
    if (@FieldType(interfaces.Document.State, "base") != interfaces.Node.State) @compileError("Document is no longer one level above Node: its bit of NodeBase.live moved (runtime.OwnState)");
}

/// The counts of the Document whose own node `document` is. The caller knows
/// it is alive: it is a root it just walked to, a node in its tree, or what
/// `NodeBase.documentBase` answered. Null once its own teardown took them.
pub inline fn countsOfDocumentNode(document: *NodeBase) ?*DocumentCounts {
    const counts: ?*DocumentCounts = if (document.live & document_level == 0) null else @ptrFromInt(@intFromPtr(document) + counts_from_node);
    if (builtin.mode == .debug) if (document.registeredInstance()) |instance| {
        if (documentCounts(instance) != counts) invariant.fail(@src(), "a Document's counts read from its node are not the ones its own accessor answers");
    };
    return counts;
}

/// The counts of `node`'s node document: none for a document freed under its
/// node (the slab generation the node keeps; lane ownerdoc) rather than read
/// freed memory.
fn countsOfNodeDocument(node: *NodeBase) ?*DocumentCounts {
    if (node.getNodeDocument()) |document| return countsOfDocumentNode(document);
    // A document that had no node of its own when this one was given it
    // (NodeBase.document_no_base_tag): through its accessor.
    if (node.documentInstance() == null) return null;
    const instance = node.registeredInstance() orelse return null;
    const accessor = hooks.read().node_document_counts orelse return null;
    return accessor(instance);
}

fn addTo(field: *u32, delta: i64, what: []const u8) void {
    const next = @as(i64, field.*) + delta;
    if (next < 0 or next > std.math.maxInt(u32)) {
        violate(null, "a document's {s} would become {d}", .{ what, next });
        return;
    }
    field.* = @intCast(next);
}

/// `tree_root`'s word left zero: something holds the tree. A detached one is
/// one more its document waits for (`foreign_holds`).
fn treeHeld(tree_root: *NodeBase) void {
    if (!tree_root.rc_flags.foreign) return;
    const document = countsOfNodeDocument(tree_root) orelse return;
    addTo(&document.foreign_holds, 1, "foreign_holds");
}

/// `tree_root`'s word reached zero: nothing holds the tree. A detached one is
/// one less its document waits for, and the document may be garbage with it.
fn treeLetGo(tree_root: *NodeBase) void {
    if (!tree_root.rc_flags.foreign) return;
    const document = countsOfNodeDocument(tree_root) orelse return;
    addTo(&document.foreign_holds, -1, "foreign_holds");
    documentLowered(tree_root);
}

/// `treeHeld` where the caller has read a node document (`known`): asked of it when it is the one
/// `tree_root` names.
inline fn treeHeldIn(tree_root: *NodeBase, known: ?SharedDocument) void {
    if (!tree_root.rc_flags.foreign) return;
    const document = namedBy(tree_root, known) orelse return treeHeld(tree_root);
    addTo(&document.counts.foreign_holds, 1, "foreign_holds");
}

/// `treeLetGo` where the caller has read a node document, as `treeHeldIn`.
inline fn treeLetGoIn(tree_root: *NodeBase, known: ?SharedDocument) void {
    if (!tree_root.rc_flags.foreign) return;
    const document = namedBy(tree_root, known) orelse return treeLetGo(tree_root);
    addTo(&document.counts.foreign_holds, -1, "foreign_holds");
    lowered(document.node);
}

/// `known` when it is `node`'s node document.
inline fn namedBy(node: *const NodeBase, known: ?SharedDocument) ?SharedDocument {
    const document = known orelse return null;
    return if (node.documentKey() == document.node.keyAsDocument()) document else null;
}

/// Whether `node` may be a detached root that counts in its document: not a
/// Document, and named by one.
fn countsAsForeign(node: *const NodeBase) bool {
    return node.node_type != NodeBase.DOCUMENT_NODE and node.documentKey() != 0;
}

// ============================================================================
// Tree links (design section 7, step 3): every parent and host link, with the
// holds it moves. SHADOW MODE: no ledger, no garbage sink - the counts are
// kept and checked, and decide nothing until step 7.
// ============================================================================

/// The node document that a node and its parent both name, read once for everything a link or an
/// unlink asks of it: its own node, and its counts (dom.mutation Around has read it already).
pub const SharedDocument = struct {
    node: *NodeBase,
    counts: *DocumentCounts,

    /// The one `node` and `parent` both name; null when they name two, or one that is gone or has no
    /// counts: then each is asked for on its own.
    inline fn of(node: *NodeBase, parent: *NodeBase) ?SharedDocument {
        if (!sameNodeDocument(node, parent)) return null;
        const document = parent.getNodeDocument() orelse return null;
        return .{ .node = document, .counts = countsOfDocumentNode(document) orelse return null };
    }

    /// Debug: it is what the two name.
    fn check(self: SharedDocument, node: *NodeBase, parent: *NodeBase) void {
        if (builtin.mode != .debug) return;
        invariant.assert(node.documentKey() == self.node.keyAsDocument() and sameNodeDocument(node, parent), @src());
        invariant.assert(countsOfDocumentNode(self.node) == self.counts, @src());
    }
};

/// Insertion (DOM insert 7, append, the batch inserts): `node`, a root, is
/// linked under `parent`. A tree something holds is no longer one of its
/// document's foreign holds; it is one thing below `parent`, which its
/// ancestors hear of (`raise`) - and the document of the detached root they
/// end at, when nothing held that tree. The caller has linked the sibling and
/// child lists; this is the parent write.
pub fn linkChild(node: *NodeBase, parent: *NodeBase) void {
    if (SharedDocument.of(node, parent)) |document| return link(node, parent, document, @returnAddress());
    link(node, parent, null, @returnAddress());
}

/// `linkChild` for a node and a parent of one node document, `document`, which the caller has read.
pub fn linkChildIn(node: *NodeBase, parent: *NodeBase, document: SharedDocument) void {
    document.check(node, parent);
    link(node, parent, document, @returnAddress());
}

/// Whether `node`, a child of `fragment`, can go from there to its next parent in one step (`passChild`): nothing holds it or anything in it, so no
/// count above it is another for its going, and it is no root of its own on the way.
pub fn passesOn(node: *const NodeBase, fragment: *const NodeBase) callconv(hot) bool {
    return node.parent_node == fragment and node.subtree_holds == 0 and !node.rc_flags.garbage;
}

/// `unlinkChildHeld` and `linkChildIn` in one, for a child that `passesOn`, of a fragment that a parser built for this insertion and that nobody has seen
/// (NodeBase.FragmentBits.holds_unnotified_children): the parent write, from the one to the other. The node is a parent's child the whole time, and the
/// fragment, whose creator holds it, and `parent` stand; so it is never without somebody that keeps it, and needs no remover's hold. Nobody has asked for
/// anything that the fragment was in: the version moves for `parent` alone. The caller has written the links.
pub fn passChild(node: *NodeBase, parent: *NodeBase, document: SharedDocument) void {
    document.check(node, parent);
    if (node.parent_node == null or node.subtree_holds != 0 or node.rc_flags.hosted or node.rc_flags.creator or node.rc_flags.removal_held or node.rc_flags.foreign)
        violate(null, "passChild: node {*} is a root, or held", .{node});
    refcount_audit.checkRead(node, .reinsertion, @returnAddress());
    refcount_audit.checkRead(parent, .reinsertion, @returnAddress());
    node.setParent(parent);
    bumpTreeVersionChild(document.counts, parent, node, .inserted);
}

/// `linkChild`; `shared` is the node document `node` and `parent` both name, where there is one.
inline fn link(node: *NodeBase, parent: *NodeBase, shared: ?SharedDocument, address: usize) void {
    if (node.parent_node != null) violate(null, "linkChild: node {*} already has a parent", .{node});
    if (node.rc_flags.hosted) violate(null, "linkChild: node {*} is a shadow root or template contents", .{node});
    // The tree takes the node over: its creator's reference ends (refcount7),
    // and so does the hold its remover kept it by across a move (refcount8).
    endCreatorReferenceForLink(node, shared);
    endRemovalHoldForLink(node, shared);
    refcount_audit.checkRead(node, .reinsertion, address);
    refcount_audit.checkRead(parent, .reinsertion, address);
    if (node.rc_flags.garbage) refcount_teardown.resurrect(node);
    const subtree_held = node.subtree_holds != 0;
    const was_foreign = node.rc_flags.foreign;
    node.rc_flags.foreign = false;
    node.setParent(parent);
    // Nothing held in the subtree changes no word above it. The tree
    // version's counts are the parent's node document's either way.
    const now_held: ?*NodeBase = if (subtree_held) raise(null, parent) else null;
    const parents = if (shared) |document| document.counts else if (now_held) |r| countsAt(parent, r) else countsOfParent(parent);
    if (parents) |counts| bumpTreeVersionChild(counts, parent, node, .inserted);
    // No longer a detached root of its document.
    const own_counts = if (!was_foreign) null else if (shared != null or sameNodeDocument(node, parent)) parents else countsOfNodeDocument(node);
    if (was_foreign) foreignRootLeft(own_counts, if (shared) |document| document.node else node.documentBase());
    if (!subtree_held) return;
    // The tree it joined before the one it was: in one document the count
    // does not pass through zero.
    if (now_held) |tree_root| treeHeldIn(tree_root, shared);
    if (!was_foreign) return;
    if (own_counts) |counts| addTo(&counts.foreign_holds, -1, "foreign_holds");
    if (shared) |document| lowered(document.node) else documentLowered(node);
}

/// `copies` copies that a clone made from their sources (dom.node_copy) name their node document,
/// whose counts are `counts`: `nodeDocumentChanged` for a node's first document, without its place
/// among the document's detached trees - which a copy's link takes at once (`linkCopy`), or
/// `copyStandsAlone` gives it.
pub fn copiesMade(counts: *DocumentCounts, copies: usize) void {
    addTo(&counts.referencing_nodes, @intCast(copies), "referencing_nodes");
}

/// A node just made as its document's others are (dom.prepared_elements), its own flags written: `copiesMade` and
/// `copyStandsAlone` of one node its creator holds.
pub inline fn detachedNodeMade(counts: *DocumentCounts) void {
    counts.referencing_nodes += 1;
    counts.foreign_holds += 1;
    counts.foreign_roots += 1;
}

/// The copy `node`, just made, is not linked at once: the root of a detached tree of its document.
pub fn copyStandsAlone(node: *NodeBase, counts: *DocumentCounts) void {
    node.rc_flags.foreign = true;
    // Its creator's reference, and nothing else yet.
    addTo(&counts.foreign_holds, @intFromBool(node.subtree_holds != 0), "foreign_holds");
    foreignRootJoined(counts);
}

/// `linkChild` for a copy and its parent's copy, in one document whose counts are `counts`, but for
/// the tree version, which moves once for all a clone's links (`copiesLinked`). A copy as it was
/// made - one reference, its creator's, and no hold but that - is taken over with one write:
/// nothing of it is counted in its document's detached trees, and what its creator's reference held
/// never reaches the parent's chain. Any other takes the full link.
pub inline fn linkCopy(node: *NodeBase, parent: *NodeBase, counts: *DocumentCounts) void {
    const made: NodeBase.RcFlags = .{ .creator = true };
    if (@as(u8, @bitCast(node.rc_flags)) != @as(u8, @bitCast(made)) or node.rc != NodeBase.rc_one or node.subtree_holds != 1) return linkChild(node, parent);
    if (builtin.mode == .debug) invariant.assert(node.parent_node == null and countsOfParent(parent) == counts, @src());
    node.rc_flags = .{ .creator = false };
    node.rc = 0;
    node.subtree_holds = 0;
    node.setParent(parent);
}

/// The tree version's move for every link `linkCopy` made in `copy`, a clone's copy, whose
/// document's counts are `counts`: at the clone's end, once. Until then only the clone has seen
/// the copies, so an answer kept against the version about one of them is a step's of the clone,
/// and this move ends it; about any other node of the document a detached copy changes nothing.
/// Blink and WebKit move theirs at each append (ContainerNode::AppendChildCommon's
/// IncDOMTreeVersion).
pub fn copiesLinked(copy: *NodeBase, counts: *DocumentCounts) void {
    const last = copy.lastChild() orelse return;
    // (The last of the children may be a text, and one before it an element.)
    if (counts.version.lists_watch and copy.firstElementChild() != null) counts.elementMoved(copy);
    bumpTreeVersionChild(counts, copy, last, .inserted);
}

/// Removal (DOM remove 7): `node` leaves its parent and is the root of a
/// detached tree of its document from here on: when something holds it, one
/// thing less below the old parent and one more of its document's foreign
/// holds.
pub fn unlinkChild(node: *NodeBase) void {
    unlinkChildOf(node, null, .none);
}

/// `unlinkChild` by a remover that keeps `node` across the steps that follow
/// the removal - the removing steps, transient observers and the mutation
/// record (DOM remove 11-16), and for a move the insertion that links it
/// again: WebKit's ContainerNode::removeChild keeps `Ref protectedOldChild`,
/// insertBefore the NodeVector of Ref<Node> collectChildrenAndRemoveFromOldParent
/// returns (refcount step 7's prerequisites (b) and (b2), lane refcount8).
/// One counted reference, taken AT the unlink - O(1): the node is a root by
/// then, so only its own word and its document's foreign holds move - so
/// the removed tree's word never passes through zero while the remover
/// still works on it. Ended by the node's next link (`linkChild`, O(1)
/// before its climb) or by the remover (`endRemovalHold`).
pub fn unlinkChildHeld(node: *NodeBase) void {
    unlinkChildOf(node, null, .remover);
}

/// `unlinkChild`, or `unlinkChildHeld`, for a caller that has read the node document the node and
/// its parent both name: `known`, null where it knows none.
pub fn unlinkChildOf(node: *NodeBase, known: ?SharedDocument, comptime hold: UnlinkHold) void {
    const parent = parentToLeave(node) orelse return;
    const document = known orelse return unlink(node, SharedDocument.of(node, parent), hold);
    document.check(node, parent);
    unlink(node, document, hold);
}

/// Whether a remover holds the node from its unlink on (`unlinkChildHeld`). `dropped`: nobody does and nobody will -
/// a child "replace all" throws away (dom.mutation dropChildren): its tree counts in no document's detached trees and is
/// queued nowhere until its caller has put it among the others (`dropUnder`, `dropAlone`), before anything else runs.
pub const UnlinkHold = enum { none, remover, dropped };

/// `node`, just unlinked and dropped (`UnlinkHold.dropped`), becomes the last child of `tree_root`, dropped before it:
/// one dead tree of both, whose holds are none. No document's tree is touched, so no version moves.
pub fn dropUnder(node: *NodeBase, tree_root: *NodeBase) void {
    if (builtin.mode == .debug) invariant.assert(node.parent_node == null and node.subtree_holds == 0 and !node.rc_flags.foreign and sameNodeDocument(node, tree_root), @src());
    node.setParent(tree_root);
    tree_root.linkChildBefore(node, null);
}

/// `node`, just unlinked and dropped, is the root of a dead tree of the document whose counts are `counts`: the document
/// waits for it, as for any detached tree. It is queued next (refcount_teardown.Dropped).
pub fn dropAlone(node: *NodeBase, counts: *DocumentCounts) void {
    node.rc_flags.foreign = true;
    foreignRootJoined(counts);
}

fn parentToLeave(node: *NodeBase) ?*NodeBase {
    return node.parent_node orelse {
        violate(null, "unlinkChild: node {*} has no parent", .{node});
        return null;
    };
}

/// `endRemovalHold` where the caller has read `node`'s node document, `document`.
pub fn endRemovalHoldIn(node: *NodeBase, document: SharedDocument) void {
    if (!node.rc_flags.removal_held) return;
    node.rc_flags.removal_held = false;
    unledgeredDerefIn(node, "a holder", document);
}

/// A remover's hold on `node` (`unlinkChildHeld`) ends, if its next link did
/// not end it first: O(1) while the node is still a root, and the moment its
/// tree may be garbage.
pub fn endRemovalHold(node: *NodeBase) void {
    if (!node.rc_flags.removal_held) return;
    node.rc_flags.removal_held = false;
    holderDeref(node);
}

/// `linkChild`'s end of a remover's hold: the link takes the node over.
inline fn endRemovalHoldForLink(node: *NodeBase, document: ?SharedDocument) void {
    if (!node.rc_flags.removal_held) return;
    node.rc_flags.removal_held = false;
    dropRootReferenceForLink(node, "a remover's hold", document);
}

/// The remover's hold on `node`, a root just unlinked (`unlinkChildHeld`), whose node document is
/// `document` where the caller has read it.
inline fn holdRemovedRoot(node: *NodeBase, document: ?SharedDocument) void {
    if (node.rc_flags.removal_held) {
        violate(null, "node {*} already carries a remover's hold", .{node});
        return;
    }
    node.rc_flags.removal_held = true;
    unledgeredRefIn(node, "a holder", document);
}

/// `unlinkChild` of `node`, which has a parent; `shared` is the node document the two both name,
/// where there is one, and `hold` whether a remover holds `node` from here on.
inline fn unlink(node: *NodeBase, shared: ?SharedDocument, comptime hold: UnlinkHold) void {
    const parent = node.parent_node.?;
    const subtree_held = node.subtree_holds != 0;
    node.setParent(null);
    if (hold == .dropped) {
        invariant.assert(!subtree_held, @src());
        return bumpTreeVersionChild(shared.?.counts, parent, node, .removed);
    }
    const foreign = shared != null or countsAsForeign(node);
    node.rc_flags.foreign = foreign;
    // Nothing held in the subtree changes no word above it (as linkChild).
    // The answer is the root of the tree it left, when that has no hold now.
    const let_go: ?*NodeBase = if (subtree_held) lower(null, parent) else null;
    const parents = if (shared) |document| document.counts else if (let_go) |r| countsAt(parent, r) else countsOfParent(parent);
    // A detached tree of its document from here on: the document waits for
    // it (`foreign_roots`), held or not.
    const own_counts: ?*DocumentCounts = if (!foreign) null else if (shared != null or sameNodeDocument(node, parent)) parents else countsOfNodeDocument(node);
    if (foreign) foreignRootJoined(own_counts);
    if (parents) |counts| bumpTreeVersionChild(counts, parent, node, .removed);
    if (subtree_held) {
        // The tree it is now before the one it left: in one document the count
        // does not pass through zero.
        if (own_counts) |counts| addTo(&counts.foreign_holds, 1, "foreign_holds");
        if (let_go) |tree_root| treeLetGoIn(tree_root, shared);
    }
    // A remover's hold goes on once the node's own holds are counted where
    // they now belong, and before the audit looks at it.
    if (hold == .remover) holdRemovedRoot(node, shared);
    // The removed subtree, and the tree it left, may be garbage (step 7).
    lowered(node);
    if (let_go) |tree_root| lowered(tree_root);
}

/// Move (DOM move 19-20): `node`, still linked to its old parent, goes under
/// `new_parent` in the same tree (move requires one shadow-including root).
/// The new chain gains first, so the root's word does not pass through zero.
pub fn moveChild(node: *NodeBase, new_parent: *NodeBase) void {
    const old_parent = node.parent_node orelse {
        violate(null, "moveChild: node {*} has no parent", .{node});
        return;
    };
    refcount_audit.checkRead(node, .reinsertion, @returnAddress());
    refcount_audit.checkRead(new_parent, .reinsertion, @returnAddress());
    node.setParent(new_parent);
    const moves = node.subtree_holds != 0 and old_parent != new_parent;
    const now_held: ?*NodeBase = if (moves) raise(null, new_parent) else null;
    if (countsOfParent(new_parent)) |counts| {
        if (counts.version.forms_watch) counts.formsChanged(form_watch.linkMatters(new_parent, node, counts.formsWatch()));
        if (node.node_type == NodeBase.ELEMENT_NODE) counts.elementMoved(new_parent);
        bumpTreeVersion(counts, .{ .node = new_parent }, .of(counts, new_parent, .tree), .all);
        // The old parent's children changed too (a move is one version move).
        if (counts.version.layout_watch and old_parent != new_parent and Told.of(counts, old_parent, .tree) == .report) layoutChanged(.{ .node = old_parent }, .tree);
    }
    if (!moves) return;
    // Within one tree its root was held and is: neither.
    if (now_held) |new_root| treeHeld(new_root);
    if (lower(null, old_parent)) |old_root| treeLetGo(old_root);
}

/// The counts of `parent`'s node document - a Document's own - with no walk
/// to the root (refcount step 7's prerequisite (e), lane refcount8): a
/// connected parent's node document is its root, alive while it is; a
/// detached one's is read through the Node impl's generation-checked
/// accessor (a document freed under its node answers none).
fn countsOfParent(parent: *NodeBase) ?*DocumentCounts {
    if (parent.node_type == NodeBase.DOCUMENT_NODE) return countsOfDocumentNode(parent);
    if (parent.is_connected) if (parent.documentBase()) |document| return countsOfDocumentNode(document);
    return countsOfNodeDocument(parent);
}

/// The counts of `parent`'s node document, where `tree_root` is the root of
/// `parent`'s host-including tree: one lookup when that root is the document
/// itself (the common case), else through the Node impl's accessor.
fn countsAt(parent: *NodeBase, tree_root: *NodeBase) ?*DocumentCounts {
    if (parent.node_type == NodeBase.DOCUMENT_NODE) return countsOfDocumentNode(parent);
    if (isNodeDocumentOf(parent, tree_root)) return countsOfDocumentNode(tree_root);
    return countsOfNodeDocument(parent);
}

/// Whether `node`'s node document is `parent`'s (key compares only: nothing
/// is read through either node's document word).
fn sameNodeDocument(node: *const NodeBase, parent: *const NodeBase) bool {
    const parents: usize = if (parent.node_type == NodeBase.DOCUMENT_NODE) parent.keyAsDocument() else parent.documentKey();
    return node.documentKey() == parents;
}

/// A dying tree's teardown unlinks a child (dom.tree_teardown): the pointer
/// and the bit only. The words above it stay as they are; a held root leaves
/// its document's foreign holds when it is freed itself (`nodeFreed`).
pub fn unlinkForTeardown(node: *NodeBase) void {
    node.setParent(null);
}

/// A shadow root is attached to `host`, or a template's contents get their
/// template (`root` is parentless): held, it is one thing below its host.
pub fn hostAttached(hosted_root: *NodeBase, host: *NodeBase) void {
    // As it was made, none of its document's detached trees (dom.node_copy.newUnplaced), its creator's reference all that
    // holds it: that ends as its place begins, as a copy's does (`linkCopy`), and nothing of it reaches the host's chain.
    const made: NodeBase.RcFlags = .{ .creator = true };
    if (@as(u8, @bitCast(hosted_root.rc_flags)) == @as(u8, @bitCast(made)) and hosted_root.rc == NodeBase.rc_one and hosted_root.subtree_holds == 1) {
        if (builtin.mode == .debug) invariant.assert(hosted_root.parent_node == null and host.registeredInstance() != null, @src());
        hosted_root.rc_flags = .{ .hosted = true, .creator = false };
        hosted_root.rc = 0;
        hosted_root.subtree_holds = 0;
        if (hosted_root.traces_held.values) wrapper_tracing.stay(hosted_root);
        const counts = countsOfDocumentNode(host.documentBase() orelse return) orelse return;
        if (counts.version.layout_watch) @import("layout_source.zig").changedNode(host, .tree);
        return;
    }
    if (hosted_root.parent_node != null) violate(null, "hostAttached: node {*} has a parent", .{hosted_root});
    // The host takes it over: its creator's reference ends (refcount7).
    endCreatorReferenceForLink(hosted_root, null);
    refcount_audit.checkRead(hosted_root, .reinsertion, @returnAddress());
    refcount_audit.checkRead(host, .reinsertion, @returnAddress());
    if (hosted_root.rc_flags.garbage) refcount_teardown.resurrect(hosted_root);
    const was_foreign = hosted_root.rc_flags.foreign;
    hosted_root.rc_flags.foreign = false;
    hosted_root.rc_flags.hosted = true;
    if (hosted_root.traces_held.values) wrapper_tracing.stay(hosted_root);
    // The host's word first: from the flag on, the hosted tree's holds climb
    // through the host, and a collection may let one go (`wrapperLeaves`).
    const held = hosted_root.subtree_holds != 0;
    const now_held: ?*NodeBase = if (held) raise(null, host) else null;
    // A shadow root attached: the host's flat-tree children are its own now
    // (no tree version moves; a laid-out document's layout is told).
    if (host.registeredInstance()) |host_instance| @import("layout_source.zig").changed(host_instance, .tree);
    const own_counts = if (was_foreign) countsOfNodeDocument(hosted_root) else null;
    // No longer a detached root of its document.
    if (was_foreign) foreignRootLeft(own_counts, hosted_root.documentBase());
    if (!held) return;
    // The host's tree before the tree it was, as linkChild.
    if (now_held) |tree_root| treeHeld(tree_root);
    if (own_counts) |counts| {
        addTo(&counts.foreign_holds, -1, "foreign_holds");
        documentLowered(hosted_root);
    }
}

/// The host of `hosted_root` - a shadow root - is being torn down. In the
/// counts' own teardown of a garbage tree (a deferred teardown slice, not a
/// realm's coordinated teardown), when nothing holds the hosted tree (its
/// word is zero: no wrapper, holder or other reference on any node of it,
/// so nothing can reach it) it is garbage with its host and goes with it:
/// the answer is true, and the caller frees it now, in the host's teardown.
/// WebKit's Element::~Element drops the host's reference to its shadow root
/// (Element.cpp, Element::removeShadowRoot), and an unreferenced shadow tree
/// dies there, with its host - before the document whose teardown frees the
/// host. Handed to the deferred teardown queue as a root of its own
/// instead, a Document's shadow trees were freed after the Document, and
/// their nodes' teardown read the freed document (lane docfree1).
/// Otherwise - held, or a host torn down outside the counts (a realm's end,
/// a native owner's teardown, which frees the shadow root on its own) - it
/// lives on as a detached root of its document (`hostGone`): false.
pub fn hostTornDown(hosted_root: *NodeBase) bool {
    if (!hosted_root.rc_flags.hosted) return false;
    if (goesWithItsHost(hosted_root)) {
        hostedGoes(hosted_root);
        return true;
    }
    hostGone(hosted_root);
    return false;
}

/// Whether `shadow_root`, a shadow root, is garbage with its host, which is about to be torn down or is being (`hostTornDown`).
pub fn goesWithItsHost(shadow_root: *NodeBase) bool {
    return shadow_root.subtree_holds == 0 and refcount_teardown.inCountsTeardown(shadow_root);
}

/// `hosted_root` goes with its host, whose teardown frees it as its next step:
/// unhosted, and never a detached root of its document (`hostGone`). Made one,
/// it was garbage, and the deferred teardown queue was handed a tree about to
/// be freed: its bytes left the DOM memory figure at the queueing and again at
/// the free, and came back once, with the item (lane parse2).
pub fn hostedGoes(hosted_root: *NodeBase) void {
    hosted_root.rc_flags.hosted = false;
}

/// The host of a shadow root or of a template's contents is torn down, and
/// `hosted_root` lives on as a detached root of its document. The words of
/// the host's dying tree stay as they are until its root is freed
/// (`nodeFreed`), so nothing climbs the host's chain; held, this root is one
/// of its document's foreign holds from now on.
pub fn hostGone(hosted_root: *NodeBase) void {
    if (!hosted_root.rc_flags.hosted) return;
    hosted_root.rc_flags.hosted = false;
    const foreign = countsAsForeign(hosted_root);
    hosted_root.rc_flags.foreign = foreign;
    // A hosted root whose host is gone is a root of its own now: garbage
    // when nothing holds it.
    defer lowered(hosted_root);
    if (!foreign) return;
    const own_counts = countsOfNodeDocument(hosted_root);
    // A detached tree of its document: the document waits for it.
    foreignRootJoined(own_counts);
    if (hosted_root.subtree_holds == 0) return;
    if (own_counts) |counts| addTo(&counts.foreign_holds, 1, "foreign_holds");
}

/// `node`'s node document changes from the one counted by `old` to the one
/// counted by `new` (a node's first document, and adopt): it moves its
/// reference, and - a detached root, held - its tree's place in the foreign
/// holds. Null counts are a document already freed, or none.
///
/// Adoption moves both documents' tree versions. A node's first node
/// document - its creation, `old` null - moves none: making a node mutates
/// no tree, and neither Blink nor WebKit moves the version for it (only
/// their ChildrenChanged, attribute and character data paths do), so
/// `document.createElement()` between `evaluate()` and `iterateNext()`
/// leaves an XPath iterator valid. No cache can hold a node no tree has
/// held yet; its insertion moves the version.
///
/// A detached root moves from the old document's detached trees to the new
/// one's (`foreign_roots`); `old_document` is the old document's NodeBase
/// while it lives, queued again if its free was waiting for that tree.
pub fn nodeDocumentChanged(node: *NodeBase, old: ?*DocumentCounts, new: ?*DocumentCounts, old_document: ?*NodeBase) void {
    if (node.node_type == NodeBase.DOCUMENT_NODE) return;
    nodesChangedDocument(node, 1, old, new);
    rootChangedDocument(node, old, new, old_document);
}

/// The books of `nodes` nodes of one tree, `node` one of them, that went from the
/// document counted by `old` to the one counted by `new`: a reference each, and
/// one move of each document's tree version for all of them. (`node`'s own part
/// as a detached root: `rootChangedDocument`.)
pub fn nodesChangedDocument(node: *NodeBase, nodes: u32, old: ?*DocumentCounts, new: ?*DocumentCounts) void {
    // Adoption takes a node out of its tree first (DOM "adopt" step 2), so
    // it is in none of a query's lists.
    const connected = node.isConnected();
    const lists: QueryChange = if (connected) .all else .none;
    // A form in no document that was asked goes with its tree; no control in one names a form.
    const forms: form_watch.Effect = if (connected) .names_form else .moves;
    if (old) |counts| {
        addTo(&counts.referencing_nodes, -@as(i64, nodes), "referencing_nodes");
        if (connected or counts.version.forms_elsewhere) counts.formsMoved(forms);
        counts.listsMoved(connected);
        // (The layout of it hears that the tree went: `rootChangedDocument`.)
        bumpTreeVersion(counts, .{ .node = node }, if (connected) .of(counts, node, .tree) else .outside, lists);
    }
    if (new) |counts| {
        addTo(&counts.referencing_nodes, nodes, "referencing_nodes");
        if (old != null) {
            if (connected or counts.version.forms_elsewhere) counts.formsMoved(forms);
            counts.listsMoved(connected);
            // The layout has no box of it that is of use, or was told so when it left (`rootChangedDocument`): its place is all that is new, which
            // its insertion says. New content that was parsed in a document of its own was told of each time, as a node that nobody asks for
            // (GitHub #1125).
            bumpTreeVersion(counts, .{ .node = node }, if (connected) .of(counts, node, .tree) else .outside, lists);
        }
    }
}

/// `node`, whose document changed as `nodesChangedDocument` says: a detached root
/// takes its holds along, and its place among the detached trees of its document.
pub fn rootChangedDocument(node: *NodeBase, old: ?*DocumentCounts, new: ?*DocumentCounts, old_document: ?*NodeBase) void {
    if (node.parent_node != null or node.rc_flags.hosted) return;
    // The layout of the document that it leaves has the boxes that it had there until it is made again, and is told nothing of what changes in
    // it from here on: they are of no use where it comes back.
    if (old) |counts| if (counts.version.layout_watch and counts.left) if (old_document) |document| @import("layout_source.zig").wentElsewhere(document, node);
    const held: i64 = @intFromBool(node.subtree_holds != 0);
    const was_foreign = node.rc_flags.foreign;
    if (was_foreign) if (old) |counts| {
        addTo(&counts.foreign_holds, -held, "foreign_holds");
        foreignRootLeft(counts, old_document);
    };
    node.rc_flags.foreign = new != null;
    if (new) |counts| {
        addTo(&counts.foreign_holds, held, "foreign_holds");
        foreignRootJoined(counts);
    }
    // What somebody had of the document that it left may have been this tree alone.
    if (was_foreign and held != 0 and old != null) if (old_document) |document| lowered(document);
}

/// `node` is freed, and `counts` are its node document's (null when that
/// document is gone): its reference ends, and a held detached root - its
/// whole tree goes with it - leaves the foreign holds. The tree
/// version stays: freeing a node no tree holds is not a mutation of the
/// document (neither Blink nor WebKit moves theirs when a node dies), and an
/// XPath iterator over the document must survive a collection of unrelated
/// garbage (crane/xp2-result-gc.html). Nothing a version-keyed cache
/// remembers is freed under it: see `live_collections.IndexCache.fresh`.
pub fn nodeFreed(node: *NodeBase, counts: ?*DocumentCounts) void {
    // The audit: a realm's teardown frees its nodes; its re-checks go first.
    if (refcount_audit.on() and runtime.cleanup_coordinator.isContextTearingDown()) refcount_audit.realmTearingDown(node);
    // A hosted root - a template's contents, a shadow root - freed while its
    // host lives (a realm's coordinated teardown frees what its wrapper cache
    // names, in the cache's order): held, it is no longer one thing below its
    // host, or the host's tree would say so for good and never be garbage
    // (refcount step 7a; tests/html/template_content_lifetime_test.zig).
    if (node.rc_flags.hosted and node.parent_node == null) {
        node.rc_flags.hosted = false;
        if (node.subtree_holds != 0) if (hostOf(node)) |host| if (lower(null, host)) |tree_root| {
            treeLetGo(tree_root);
            lowered(tree_root);
        };
    }
    // A node freed while its creator still had its born reference to offer:
    // its creator neither handed it to a wrapper or a tree nor dropped it
    // through `dom.node_creation.destroyUninserted` - a silent drop, which
    // step 7's counts would never free (refcount7; for step 7's agent-end
    // assertion). A Document too, since step 5i: its holder or its first
    // wrapper takes its reference over, or its creator ends it.
    if (diagnosticsOn() and node.rc_flags.creator)
        log.warn("a node was freed holding its creator's reference (node type {d}, {s})", .{ node.node_type, if (node.parent_node == null) "a root" else "in a tree" });
    // A remover that never ended its hold (refcount8: unlinkChildHeld's
    // pairing) - the counts would keep the tree for good once they decide.
    if (diagnosticsOn() and node.rc_flags.removal_held)
        log.warn("a node was freed carrying a remover's hold (node type {d})", .{node.node_type});
    if (node.node_type == NodeBase.DOCUMENT_NODE) return;
    const document = counts orelse return;
    addTo(&document.referencing_nodes, -1, "referencing_nodes");
    const lowers = node.rc_flags.foreign and node.subtree_holds != 0;
    if (node.rc_flags.foreign) {
        if (lowers) addTo(&document.foreign_holds, -1, "foreign_holds");
        // The document goes after the last tree that names it.
        foreignRootLeft(document, node.documentBase());
    }
    node.rc_flags.foreign = false;
    // The document's last foreign hold may have gone with this tree: its own
    // tree may be garbage now (decision D6), as a release of the hold would
    // have told it (treeLetGo).
    if (lowers) documentLowered(node);
}

/// `n` nodes of a document's trees, whose counts these are, were freed the
/// plain way (dom.plain_teardown), none of them a root: `nodeFreed`'s part for
/// all of them at once. No node of them was held, hosted or a detached root,
/// so nothing but the reference each had on its node document ends.
pub fn nodesFreed(counts: *DocumentCounts, n: u32) void {
    addTo(&counts.referencing_nodes, -@as(i64, n), "referencing_nodes");
}

/// `n` detached trees of the document whose counts these are and whose node is
/// `document`, each of which something held until now, were freed the
/// plain way: `nodeFreed`'s part for their roots, beside `nodesFreed`'s. The
/// document's own tree may have waited for them (decision D6).
pub fn loneTreesFreed(counts: *DocumentCounts, document: ?*NodeBase, n: u32) void {
    addTo(&counts.foreign_holds, -@as(i64, n), "foreign_holds");
    foreignRootsLeft(counts, document, n);
    if (document) |d| lowered(d);
}

/// Whether `tree_root` is `node`'s node document (a key compare: no read
/// through the node's document word).
fn isNodeDocumentOf(node: *const NodeBase, tree_root: *const NodeBase) bool {
    return tree_root.node_type == NodeBase.DOCUMENT_NODE and node.documentKey() == tree_root.keyAsDocument();
}

// ============================================================================
// Shadow-mode checks: the counts' invariants, after every mutation
// ============================================================================

// process-wide: a diagnostic switch, set once by the WPT runner from CRANE_REFCOUNT_CHECK before any page runs; it changes no behaviour, only whether mutations check the counts
var tree_checks_requested: bool = false;

/// Turn the after-mutation checks on outside unit tests (the WPT runner's
/// `CRANE_REFCOUNT_CHECK=1`).
pub fn enableTreeChecks() void {
    tree_checks_requested = true;
    log.warn("tree checks on: every mutation checks the reference counts (CRANE_REFCOUNT_CHECK)", .{});
}

/// Whether a runner asked for the checks: the counts' diagnostics (a node
/// that outlives its document's storage, a document's counts at its free)
/// are logged then, and only then - unit tests free documents before their
/// nodes on purpose.
pub fn diagnosticsOn() bool {
    return tree_checks_requested;
}

/// Whether mutations check the counts: always in unit tests, and when a
/// runner asked for it.
pub inline fn treeChecksOn() bool {
    return builtin.is_test or tree_checks_requested;
}

pub const CheckError = error{ ParentBitMismatch, SubtreeHoldsMismatch, FlagMismatch };

/// A node's children are looked at only up to this many: the after-mutation
/// check stays O(depth x fan-out) on a wide tree (verifyTree has no limit).
const check_fanout = 256;
/// Nor further up than this: a unit test makes a tree of 262,144 levels an
/// insertion at a time, and each climb to its root is as long as the tree.
/// What a mutation breaks shows where its own climb began.
const check_height = 64;

/// After a mutation at `node`: check `node` and its host-including
/// ancestors (each against its children's words). A violation is logged as
/// an error, which fails a unit test and is counted in a WPT run.
pub fn checkAround(node: *NodeBase) void {
    var current: ?*NodeBase = node;
    var height: usize = 0;
    while (current) |at| : (current = up(null, at)) {
        if (height == check_height or !checkAlone(at)) return;
        height += 1;
    }
}

/// `checkAround` for `node` alone: a clone's walk, which asks it of each copy that has its children. Whether it holds.
pub fn checkAlone(node: *NodeBase) bool {
    checkNode(node, check_fanout) catch |err| {
        log.err("refcount: {s} at node {*} ({s}) after a mutation", .{ @errorName(err), node, node.nodeName() });
        return false;
    };
    return true;
}

/// Check every node of `tree_root`'s host-including subtree (tests).
pub fn verifyTree(tree_root: *NodeBase) CheckError!void {
    try checkNode(tree_root, std.math.maxInt(usize));
    var child = tree_root.firstChild();
    while (child) |at| : (child = at.next_sibling) try verifyTree(at);
    var hosted: [2]?*NodeBase = undefined;
    for (hostedRootsOf(tree_root, &hosted)) |maybe| if (maybe) |hosted_root| try verifyTree(hosted_root);
}

/// The shadow root and the template contents `node` hosts (read without the
/// audit's report: refcount's own walk): both, or none of them for a node that
/// is no host and no template, as nearly every one of the thousands is that a
/// collection's walk or a tree's teardown asks.
pub const hostedRoots = hostedRootsOf;

fn hostedRootsOf(node: *NodeBase, out: *[2]?*NodeBase) []?*NodeBase {
    const instance = node.registeredInstance() orelse return out[0..0];
    // No interface derives from HTMLTemplateElement. By its key: the address of its vtable would bring its members, and with
    // them the engine, into every program that has the counts, this module's own tests among them.
    const is_template = instance.vtable.interface_key == comptime runtime.interfaceKey(interfaces.HTMLTemplateElement.Meta.name);
    if (!node.is_shadow_host and !is_template) return out[0..0];
    out.* = .{ null, null };
    if (node.is_shadow_host) out[0] = tree_helpers.shadowRootForHost(node);
    if (is_template) {
        if (template_contents.contentOf(instance)) |content| out[1] = instance_bridge.getNodeBaseUnaudited(content);
    }
    return out[0..2];
}

fn checkNode(node: *NodeBase, fanout: usize) CheckError!void {
    if (hasParentBit(node) != (node.parent_node != null)) return error.ParentBitMismatch;
    if (node.rc_flags.hosted and node.parent_node != null) return error.FlagMismatch;
    if (node.rc_flags.foreign and (node.parent_node != null or node.rc_flags.hosted or !countsAsForeign(node))) return error.FlagMismatch;
    // A detached root of a document is counted there - while it is
    // registered (a root already released by its teardown left the counts).
    if (node.registeredInstance() != null and node.parent_node == null and !node.rc_flags.hosted and countsAsForeign(node) and !node.rc_flags.foreign) return error.FlagMismatch;
    // A node with more children than `fanout` is not checked (a bounded
    // walk of its links: a node keeps no child list).
    {
        var children_seen: usize = 0;
        var walked = node.firstChild();
        while (walked) |at| : (walked = at.next_sibling) {
            children_seen += 1;
            if (children_seen > fanout) return;
        }
    }
    // The definition (NodeBase.subtree_holds): the node, and each child and
    // hosted root that says something is held in it.
    var says: u64 = @intFromBool(isHeld(node));
    var child = node.firstChild();
    while (child) |at| : (child = at.next_sibling) says += @intFromBool(at.subtree_holds != 0);
    var hosted: [2]?*NodeBase = undefined;
    for (hostedRootsOf(node, &hosted)) |maybe| if (maybe) |hosted_root| {
        if (!hosted_root.rc_flags.hosted) return error.FlagMismatch;
        says += @intFromBool(hosted_root.subtree_holds != 0);
    };
    if (says != node.subtree_holds) return error.SubtreeHoldsMismatch;
}

// ============================================================================
// Ref, GCReachableRef, WeakRef
// ============================================================================

/// The one counted type. `Ref(T)` and its siblings took any struct whose
/// first field was a NodeBase and cast to it - the shape of the WithBase node
/// types, which lane wb1 retired: a platform node's NodeBase is a field of
/// its State block, never the start of a struct. The parameter stays so the
/// call sites read as before (`Ref(NodeBase)`); anything else is refused.
pub const counts_only_node_base = true;

fn nodeBaseOf(comptime T: type, ptr: *T) *NodeBase {
    comptime assertNodeLike(T);
    return ptr;
}

fn assertNodeLike(comptime T: type) void {
    if (T != NodeBase) @compileError("Ref(" ++ @typeName(T) ++ "): the counted type is NodeBase");
}

/// One counted reference to a node (WebKit `Ref<T>`/`RefPtr<T>`; `?Ref(T)` is
/// the RefPtr). It ends with exactly one `release` or `take`; Zig copies it, so
/// a copy that outlives a release is a bug the ledger finds in Debug.
pub fn Ref(comptime T: type) type {
    comptime assertNodeLike(T);
    return struct {
        const Self = @This();

        ptr: *T,
        id: if (tracking) u64 else void,

        /// Adopts the reference `ptr` was born with (WebKit `adoptRef`): the
        /// count is unchanged. Exactly one adoption per node birth.
        pub fn adopt(ledger: *Ledger, ptr: *T) Self {
            ledger.checkThread();
            return .{ .ptr = ptr, .id = ledger.issue(nodeBaseOf(T, ptr), .ref, @returnAddress()) };
        }

        /// Takes a new reference to `ptr`.
        pub fn retain(ledger: *Ledger, ptr: *T) Self {
            ref(ledger, nodeBaseOf(T, ptr));
            return .{ .ptr = ptr, .id = ledger.issue(nodeBaseOf(T, ptr), .ref, @returnAddress()) };
        }

        /// Another reference to the same node.
        pub fn clone(self: Self, ledger: *Ledger) Self {
            return retain(ledger, self.ptr);
        }

        pub fn get(self: Self) *T {
            return self.ptr;
        }

        /// Ends this reference. `self` must not be used afterwards.
        pub fn release(self: *Self, ledger: *Ledger) void {
            const node = nodeBaseOf(T, self.ptr);
            const live = ledger.retire(self.id, node);
            if (tracking) self.id = 0;
            if (live) deref(ledger, node);
        }

        /// Hands the reference to code that holds it without a `Ref`: the
        /// ledger forgets it, the count is unchanged, and the caller owns
        /// ending it with `deref`.
        pub fn take(self: *Self, ledger: *Ledger) *T {
            const node = nodeBaseOf(T, self.ptr);
            _ = ledger.retire(self.id, node);
            if (tracking) self.id = 0;
            return self.ptr;
        }
    };
}

/// A `Ref` that also keeps the node's wrapper reachable by script
/// (WebKit `GCReachableRef<T>`): for tasks, pending mutation targets and
/// custom element reaction queues, holders that will hand the node to script
/// while no wrapper of their own reaches it. The node joins the ledger's
/// counted GC-reachable set, which the engine reads.
pub fn GCReachableRef(comptime T: type) type {
    return struct {
        const Self = @This();

        ref: Ref(T),

        pub fn retain(ledger: *Ledger, ptr: *T) error{OutOfMemory}!Self {
            const node = nodeBaseOf(T, ptr);
            const slot = try ledger.gc_reachable.getOrPut(ledger.gpa, node);
            const first = !slot.found_existing;
            if (first) slot.value_ptr.* = 0;
            const held = Ref(T).retain(ledger, ptr);
            // The ledger's entry kind says what to report on a leak.
            if (tracking) if (ledger.entries.getPtr(held.id)) |entry| {
                entry.kind = .gc_reachable_ref;
            };
            slot.value_ptr.* += 1;
            if (first) if (ledger.options.gc_reachable_observer) |observer| observer.changed(observer.context, node, true);
            return .{ .ref = held };
        }

        pub fn get(self: Self) *T {
            return self.ref.ptr;
        }

        pub fn release(self: *Self, ledger: *Ledger) void {
            const node = nodeBaseOf(T, self.ref.ptr);
            if (ledger.gc_reachable.getPtr(node)) |held| {
                held.* -= 1;
                if (held.* == 0) {
                    _ = ledger.gc_reachable.remove(node);
                    if (ledger.options.gc_reachable_observer) |observer| observer.changed(observer.context, node, false);
                }
            } else {
                ledger.violation("a GCReachableRef released on node {*}, which is in no GC-reachable set", .{node});
            }
            self.ref.release(ledger);
        }
    };
}

/// Whether a weak reference reads a node of a GARBAGE tree as gone (design
/// 1.4, "weak references see garbage at once": WebKit's WeakPtr is null from
/// the deletion on). True since step 7 (lane refcount9): a tree nothing
/// holds is flagged and queued for teardown, and nothing may hand its
/// nodes out again before its slice frees them.
pub const weak_refs_see_garbage = true;

/// Whether `node`'s tree is garbage: its root is flagged. A connected node's
/// root is its node document, read in O(1); a detached node walks to its
/// root (O(depth)).
pub fn inGarbageTree(node: *NodeBase) bool {
    if (node.rc_flags.garbage) return true;
    if (node.is_connected and node.node_type != NodeBase.DOCUMENT_NODE) {
        if (node.documentBase()) |document| {
            if (document.node_type == NodeBase.DOCUMENT_NODE and document.parent_node == null) return document.rc_flags.garbage;
        }
    }
    return root(null, node).rc_flags.garbage;
}

/// A registry's weak link - a raw pointer plus the slab generation it was
/// taken at, never counted (design 1.3: a node kept alive by its own
/// registration would be a cycle with no external owner) - still names its
/// object: `instance` is the one taken at `generation`, and not a node of a
/// garbage tree. The step-5i registries read their links through this: a
/// document's focused area and target element, a style sheet load's element
/// and document, a form's named-element cache and past names.
pub fn weakLinkLive(instance: *const runtime.Instance, generation: u64) bool {
    if (runtime.SlabAllocator.generationOf(instance) != generation) return false;
    if (comptime !weak_refs_see_garbage) return true;
    // Through the bridge, which forgets a node in Node.deinit before its
    // NodeBase goes: a teardown can leave the slot's generation live
    // (docs/lessons/debugging-a-nodes-slab-generation-can-outlive-its-nodebase.md).
    const opaque_instance: *anyopaque = @ptrCast(@constCast(instance));
    const node = instance_bridge.getNodeBaseUnaudited(opaque_instance) orelse return true;
    return !inGarbageTree(node);
}

/// A weak reference: a raw pointer plus the slab generation of the node's
/// Instance when it was taken. `get` is null once the node was freed (or its
/// slot reissued) and - once weak references see garbage
/// (`weak_refs_see_garbage`) - for a node in a garbage tree. A registry that
/// must not keep its node alive uses this where it cannot unregister at the
/// node's removal (design 1.3).
pub fn WeakRef(comptime T: type) type {
    comptime assertNodeLike(T);
    return struct {
        const Self = @This();

        ptr: *T,
        instance: *const runtime.Instance,
        generation: u64,

        /// Null for a node already released by its teardown: it has no
        /// slot generation to compare.
        pub fn of(ptr: *T) ?Self {
            const instance: *const runtime.Instance = nodeBaseOf(T, ptr).registeredInstance() orelse return null;
            return .{ .ptr = ptr, .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
        }

        /// The node, or null when it is gone. O(depth) once weak references
        /// see garbage: the flag is on the tree's root. `ledger` is the
        /// agent's books (a test's hand-linked trees answer their hosts
        /// through it); production passes null until step 7 wires one.
        pub fn get(self: Self, ledger: ?*const Ledger) ?*T {
            if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return null;
            if (comptime weak_refs_see_garbage) {
                const node = nodeBaseOf(T, self.ptr);
                if (if (ledger != null) root(ledger, node).rc_flags.garbage else inGarbageTree(node)) return null;
            }
            return self.ptr;
        }
    };
}

// Tests: tests/dom/refcount_test.zig and its siblings (real nodes and the
// slab; the count word's own test moved there with lane wb1).
