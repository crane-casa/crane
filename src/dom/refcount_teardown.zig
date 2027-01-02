//! Refcount step 7, the switch: counts decide when a tree is freed
//! (docs/refcount-design.md 1.4 and section 7 step 7; the lane's design
//! delta, docs/refcount9-design.md B1).
//!
//! A tree is alive while any node in it is held (decision D1). Where the
//! counts lower a tree's total to zero - a wrapper's, a holder's, a creator's
//! or a remover's reference ending, a removal leaving two roots, a host's end,
//! a document's last foreign hold - refcount.zig calls `settle` with the
//! tree's root. When the root is garbage (parentless, unhosted, no hold
//! anywhere in its tree; a Document also no held detached node of it,
//! decision D6) it is flagged `garbage` and queued on its agent's deferred
//! teardown queue (runtime.gc.DeferredTeardown, the AgentHost's). Nothing is
//! freed there, and nothing runs script (decision D8: "deref to zero frees
//! later").
//!
//! The queue's slices - between tasks, at a realm's end (`drainOwner`, its
//! items are its realm's), at a full collection and at the agent's end -
//! run `runGarbageTree`: the re-check (design 1.4 step 2: the same instance,
//! its teardown not begun, still flagged, still garbage), then the tree's
//! nodes a budget at a time, leaves first (dom.tree_teardown), and the root
//! last through its own type's teardown and its storage at once
//! (runtime.gc.onObjectFreed, as the collector's queue freed a collected
//! root - an Attr, a Document and an element alike): no wrapper reaches a
//! garbage tree (a wrapper holds a reference). A Document's own part goes before its tree
//! (dom.document_lifecycle.endBeforeItsTree), as in its teardown, and then the tree in slices like any other.
//!
//! What the realms leave that the collector took - the pages that a tab has left - waits in a row of its own
//! (`left_tree_steps`, DeferredTeardown.left; GitHub #2121): the page that a tab goes to runs between its slices.
//!
//! A tree held again before its slice - a reference reaching its root, or the
//! root linked under a parent or a host - is a RESURRECTION: the flag is
//! cleared where it happens (`resurrect`) and its item leaves the queue
//! there (the one a slice has in hand: that slice finds it unflagged and
//! drops it). In a correct DOM nothing reaches a garbage tree (it is
//! unreachable from script and from every counted holder; weak links read it
//! as gone), so a resurrection is a raw holder the counts did not see - the
//! zombie audit's class (refcount step 6). It is counted, and logged when a
//! runner asked for the counts' diagnostics (CRANE_REFCOUNT_CHECK).
//!
//! WebKit frees a node whose last `Ref` ends at once (Node::removedLastRef,
//! Source/WebCore/dom/Node.cpp; a container's children through
//! removeDetachedChildrenInContainer, ContainerNodeAlgorithms.cpp, unlinking
//! each before its deref). Crane frees the same trees one slice later, in the
//! same order.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");
const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");
const tree_teardown = @import("tree_teardown.zig");
const DeferredTeardown = runtime.gc.DeferredTeardown;
const DocumentCounts = @import("refcount.zig").DocumentCounts;

const log = std.log.scoped(.refcount);

/// The switch's books, kept on the agent's queue.
pub const Books = DeferredTeardown.Books;

/// The switch's books of `node`'s agent (tests, diagnostics); null for a
/// node of a realm whose agent has no queue.
pub fn booksOf(node: *NodeBase) ?*Books {
    const instance = instanceOf(node) orelse return null;
    const queue = queueOf(instance) orelse return null;
    return &queue.books;
}

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return node.registeredInstance();
}

/// The deferred teardown queue of `instance`'s realm's agent (a ShadowRealm's:
/// its principal realm's) - the one the agent was created with
/// (engine.deferredTeardownOf). Null for a realm with no agent, or an agent
/// made without a queue (an engine-less test's, or one the adapter did not
/// make): its trees the counts never free; its realm's end does. Never the
/// agent's `host` pointer cast to the html AgentHost: a host pointer an agent
/// was given is only its creator's type, and tests make agents with their
/// own.
pub fn queueOf(instance: *runtime.Instance) ?*DeferredTeardown {
    var current: ?runtime.Context = instance.ctx;
    while (current) |realm| : (current = realm.principal_realm) {
        const agent = realm.agent orelse continue;
        // (No lock that the agents of other pages take: each dispatch of an event asks, on the agent's own thread.)
        return realm.deferred_teardown orelse engine.deferredTeardownOf(agent);
    }
    return null;
}

/// Whether `root` is the root of a garbage tree: parentless, unhosted, no
/// hold anywhere in it - and, a Document, no held detached node of it
/// (`foreign_holds`, null when unknown: not garbage).
pub fn isGarbageRoot(root: *const NodeBase, foreign_holds: ?u32) bool {
    if (root.parent_node != null or root.rc_flags.hosted or root.subtree_holds != 0) return false;
    if (root.node_type == NodeBase.DOCUMENT_NODE) {
        const foreign = foreign_holds orelse return false;
        if (foreign != 0) return false;
    }
    return true;
}

/// The counts lowered the total of the tree rooted at `root`: when that left
/// it garbage, flag it and queue its teardown. `foreign_holds` is the root's
/// document's foreign holds when `root` is a Document. Frees nothing.
pub fn settle(root: *NodeBase, foreign_holds: ?u32) void {
    if (root.rc_flags.garbage) return;
    // (No counts: a Document a part of whose tree has gone in slices, and that something held again. Its own part took them with it,
    // `runGarbageTree`, and it has no foreign holds from then on. A teardown that began is told below.)
    if (!isGarbageRoot(root, foreign_holds orelse 0)) return;
    const instance = instanceOf(root) orelse return;
    // A node being torn down already is that teardown's (a realm's, a
    // tree's): a release inside it is not a garbage moment.
    if (runtime.instance_lifecycle.isCleanupStarted(instance)) return;
    const queue = queueOf(instance) orelse return;
    root.rc_flags.garbage = true;
    if (!queueGarbage(root, instance, queue)) {
        // The agent is ending (its queue closed): the old model frees it.
        root.rc_flags.garbage = false;
    }
}

/// The children one "replace all" throws away (dom.mutation dropChildren): roots of one document and one realm that
/// nobody holds a node of, and nobody will. Each is garbage as it leaves its parent, so they leave together: the first
/// element among them takes those after it for its last children, and the dead tree this makes is queued once, with the
/// weight the removal's walk summed. A list of a thousand rows was a thousand items, each weighed, queued, looked for
/// and settled by itself, which cost as much as freeing its nodes.
///
/// A dead tree takes no more than the queue frees at a return to script (DeferredTeardown.small_tree), since a longer one
/// waits for the event loop: a long list is a few, and its memory is there for the next one, as its rows' was.
///
/// WebKit frees such children one by one as it unlinks them (ContainerNode::removeDetachedChildren); Gecko and Blink leave
/// them to their collectors. No node of a garbage tree is ever read by its place in it again: the weak links to it read
/// as gone (refcount.weakLinkLive asks the root), and the teardown frees leaves first, whatever they hang from.
pub const Dropped = struct {
    root: ?*NodeBase = null,
    measure: tree_teardown.Measure = .none,

    /// `node`, just unlinked and dropped (refcount.UnlinkHold), whose tree weighs `weight`; `counts` are its document's.
    pub fn take(self: *Dropped, node: *NodeBase, weight: tree_teardown.Measure, counts: *DocumentCounts) void {
        const refcount = @import("refcount.zig");
        if (self.root) |root| if (self.measure.bytes + weight.bytes <= DeferredTeardown.small_tree) {
            refcount.dropUnder(node, root);
            return self.measure.join(weight);
        };
        refcount.dropAlone(node, counts);
        // A leaf takes no child: it goes by itself.
        if (node.child_facts.leaf) return dropRoot(node, weight);
        self.end();
        self.root = node;
        self.measure = weight;
    }

    /// Every child has gone, or the next begins a tree of its own: the tree is queued.
    pub fn end(self: *Dropped) void {
        const root = self.root orelse return;
        self.root = null;
        dropRoot(root, self.measure);
    }
};

/// `settle` for a root that is garbage and weighs `measure`.
fn dropRoot(root: *NodeBase, measure: tree_teardown.Measure) void {
    const instance = instanceOf(root) orelse return;
    const queue = queueOf(instance) orelse return;
    root.rc_flags.garbage = true;
    if (!queueMeasured(root, instance, queue, measure)) root.rc_flags.garbage = false;
}

/// `document`, a garbage Document whose teardown slice waited for detached
/// trees of it (refcount.documentWaitsForTrees: their teardown reads it),
/// has seen the last of them freed: it is queued again, as garbage as it
/// was - unless it was held again meanwhile (`resurrect` took its flag).
/// WebKit deletes a Document only once no node references it
/// (Source/WebCore/dom/Document.h, Document::decrementReferencingNodeCount;
/// lane docfree1).
///
/// Its agent's queue answers, open, for as long as a tree can be freed: a
/// slice frees it, and the agent's last drain runs before the agent is
/// forgotten and before the queue closes (Browser.deinit drains before it
/// ends its agent, and protocol_agents.endAgent before forgetAgent for a
/// host that did not: ruling docfree1-2), so the requeue lands in the drain
/// that freed the tree, which frees the document too. A requeue that finds
/// no queue, or a refused push, is a teardown order this rule does not
/// know: an error, which fails a unit test and is counted in a WPT run's
/// output, never a silent leak. The document is left, unflagged, as a
/// refused push leaves a tree (`settle`) - never freed here: this runs
/// inside the last tree root's own release (Node's releaseNodeBase ->
/// refcount.nodeFreed), and the document's teardown there would run in the
/// middle of another node's.
pub fn queueWaitingDocument(document: *NodeBase) void {
    if (!document.rc_flags.garbage) return;
    const instance = instanceOf(document) orelse return;
    if (runtime.instance_lifecycle.isCleanupStarted(instance)) return;
    const queue = queueOf(instance) orelse return notQueuedAgain(document, "its agent's queue is not answered any more");
    if (queueGarbage(document, instance, queue)) return;
    notQueuedAgain(document, "its agent's queue refused it: closed, or out of memory");
}

/// The requeue of a waiting Document failed (`queueWaitingDocument`): its
/// flag goes, and the error says why.
fn notQueuedAgain(document: *NodeBase, comptime why: []const u8) void {
    document.rc_flags.garbage = false;
    log.err("refcount: a garbage document waiting for its detached trees was not queued again ({s}): it is not freed", .{why});
}

/// Push the garbage tree rooted at `root` (`instance`) on `queue`; false
/// when the queue refused it (closed: its agent ending).
fn queueGarbage(root: *NodeBase, instance: *runtime.Instance, queue: *DeferredTeardown) bool {
    // Of a page that was left nothing is weighed: the queue's bounds do not count it (`DeferredTeardown.left`), and the walk through a
    // page of 84,000 nodes was a millisecond that the next page waited. Its bytes leave the figure as its nodes go. But a collection that
    // found the page's document dead has weighed it (dom.dying_trees), and what that one foretold is not put back: V8 would hear of a page's
    // memory anew in the moment behind the collection, and collect for it. (There may be more in it, of others: `finish` has it back.)
    if (instance.ctx.engineGone()) {
        const scope = runtime.BrowserScope.ofInstance(instance);
        if (!queue.push(.{
            .instance = instance,
            .generation = runtime.SlabAllocator.generationOf(instance),
            .owner = queueOwner(instance.ctx),
            .steps = &left_tree_steps,
            .dying = .{ .memory = &scope.dom_memory, .bytes = scope.dom_memory.predicted },
            .beside = &scope.slab,
        })) return false;
        queue.books.queued += 1;
        return true;
    }
    // The memory bound counts nodes, so the tree weighs its nodes - up to
    // the bound itself, past which one tree alone has the next safe point
    // free it. The walk is the one its slices then make to free them: one
    // more pass, read-only, over a tree freed anyway. A capped weight let
    // the bound admit trees instead of nodes (lane perf1: weighed at most
    // 64, 1,562 innerHTML-replaced lists of 900 nodes waited - 1.39M nodes,
    // 4 GB; the document-unreferenced item below weighs its tree the same
    // way).
    //
    // The same walk sums what the tree holds of its Browser's DOM memory:
    // THE TREE IS DECIDED DEAD HERE, so those bytes leave the figure the
    // engine is told at this push and not when its slices free them (lane
    // dm1's design, tmp/plans/dom-memory-figure-design.md 3.2 A: the moment
    // a tree's count reaches zero outside a full collection). The engine
    // sets its next threshold from what it is told is alive; a tree that
    // only waits for its slices is not. Both browsers tell their collector
    // survivors only (runtime.gc.ExternalMemory.dying has the sources).
    return queueMeasured(root, instance, queue, tree_teardown.measureUpTo(root, DeferredTeardown.high_water));
}

/// `queueGarbage` for a tree that weighs `measure`.
fn queueMeasured(root: *NodeBase, instance: *runtime.Instance, queue: *DeferredTeardown, measure: tree_teardown.Measure) bool {
    if (builtin.mode == .debug) invariant.assert(isGarbageRoot(root, if (root.node_type == NodeBase.DOCUMENT_NODE) 0 else null), @src());
    if (!queue.push(.{
        .instance = instance,
        .generation = runtime.SlabAllocator.generationOf(instance),
        .owner = queueOwner(instance.ctx),
        .steps = if (@import("plain_teardown.zig").rootIsPlain(root, instance)) &garbage_tree_steps else &costly_tree_steps,
        .weight = measure.nodes,
        .dying = .{ .memory = &runtime.BrowserScope.ofInstance(instance).dom_memory, .bytes = measure.bytes },
        // The fresh rule's evidence (DeferredTeardown.isFresh; 0 = OLD).
        .min_generation = measure.min_generation,
    })) return false;
    queue.books.queued += 1;
    queue.books.queued_bytes += measure.bytes;
    return true;
}

/// Whether `node` is being torn down by the counts: inside a slice of its
/// agent's deferred teardown queue (`runGarbageTree`'s), and not inside a
/// realm's coordinated teardown, which frees what its realm holds whatever
/// the counts say. There a tree's whole host-including subtree is garbage.
pub fn inCountsTeardown(node: *NodeBase) bool {
    const instance = instanceOf(node) orelse return false;
    const queue = queueOf(instance) orelse return false;
    return queue.slicing and !runtime.cleanup_coordinator.isContextTearingDown();
}

/// The owner a realm's garbage is queued under: its ContextData, whose end
/// drains it (`drainRealm`).
pub fn queueOwner(realm: runtime.Context) *const anyopaque {
    return @ptrCast(realm);
}

/// `realm` ends: the garbage its trees left goes now, while everything of the
/// realm lives - before its coordinated teardown, the conditions the
/// collector's queue had. The realm's adapter calls this beside its own
/// drain.
pub fn drainRealm(queue: *DeferredTeardown, realm: runtime.Context) void {
    queue.drainOwner(queueOwner(realm));
}

/// Markup so long that a call which makes nodes of it asks for their room first (`makeRoomFor`): what shorter markup makes beside a page
/// that was left is less than two megabytes, and the next look at what the pages made has it (DeferredTeardown.leftDue).
const long_markup = 32 * 1024;

/// A call in `realm` is about to make nodes of `markup` bytes of markup in one go. As many nodes of the pages that the agent's tabs have left
/// go before it, for one innerHTML may make a page as large as the one that was left (GitHub #2121): ten such pages one after the other
/// took 89 MB, and 79 where each page had gone before the next one was made. (A node takes eight bytes of markup at the least, but for a few
/// that are made of none.)
pub fn makeRoomFor(realm: runtime.Context, markup: usize) void {
    if (markup < long_markup) return;
    const queue = realm.deferred_teardown orelse engine.deferredTeardownOf(realm.agent orelse return) orelse return;
    queue.makeRoom(markup / 8);
}

/// `root`, flagged garbage, is held again (a reference reached it, or it was
/// linked): the flag goes now, so weak links read its tree as alive again,
/// and its item leaves the queue - with it the tree's bytes go back into the
/// figure the engine is told (they are alive again), and a tree that is
/// queued a second time later is counted once. The item a slice has in hand
/// is not in the queue: that slice finds the tree unflagged and drops it.
pub fn resurrect(root: *NodeBase) void {
    if (!root.rc_flags.garbage) return;
    root.rc_flags.garbage = false;
    const instance = instanceOf(root) orelse return;
    if (queueOf(instance)) |queue| {
        queue.books.resurrections += 1;
        // (Every garbage tree's steps run the same function, which `withdraw` asks for.)
        _ = queue.withdraw(instance, runtime.SlabAllocator.generationOf(instance), &garbage_tree_steps);
    }
    if (@import("refcount.zig").diagnosticsOn())
        log.warn("a garbage tree was held again before its teardown (root node type {d}): a holder the counts do not see", .{root.node_type});
}

/// runtime.lifetime's `release_dead` hook: the wrappers of `dead`, which
/// collections of the agent's engine took, let their references go, from the
/// last to the first, at the agent's safe point. How many did: it stops before
/// a Document's, whose release can end its parser (`documentDereffed`) and so
/// run anything; every other only counts, and may queue a tree.
///
/// THE LONE NODE. An element script made, looked at and dropped is a tree of
/// one node that its dead wrapper alone holds. Where the queue would be let
/// free it (`DeferredTeardown.freesHere`: this safe point is the one its
/// slices run at too) it is freed here, the plain way (dom.plain_teardown), and
/// never queued: an item, a walk to weigh the tree and two more to free it were
/// 3,400 of the 13,200 instructions of such an element (GitHub #650). Blink
/// sweeps such a node with its page; WebKit frees it at its last deref, which
/// is its wrapper's destructor's. The time is bounded as the releases
/// themselves are, by what one collection found dead, and less than they took.
/// So is a tree of up to a thousand nodes that a dead wrapper was the last hold of,
/// whichever of its nodes that wrapper was (dom.plain_teardown Slice.freeTree).
///
/// INSIDE A CALLBACK (`step.in_callback`; GitHub #680) they go so too: each was made in it, and no frame below it holds one
/// (DeferredTeardown.madeInCallback). Most of a page's script runs there, and one at a time a lone node cost 2,650 instructions
/// more. Of the trees, those whose every node was made in it (GitHub #758): what hangs from such a node may be older, and be in the
/// hand of a frame below (plain_teardown.Slice.oldest). Such a tree is queued, and goes by the queue's rules for a callback. One
/// step frees as much as the queue does at one return into a callback, and the rest of them wait for the next return.
///
/// NO MORE THAN THE PAGE HAS USE FOR, where script goes on (`step.in_script`; GitHub #758). What a collection finds dead was made
/// since the one before it: tens of megabytes. Freed at once a page stood still for it, and the trees past `Slice.most_below` were
/// weighed and queued besides, two walks more. So a step frees two megabytes, or a quarter more than the page made since the last one
/// (`stepOf`), and the rest waits with its references: until the page has made half a megabyte of nodes in trees
/// (ExternalMemory.becomeDue), or a document begins on the last of the storage that the step left it, of nodes it makes one by one
/// (runtime.DeadStorage.Busy.wakes). What waits is gone before the page has made as much again, which is when the next collection
/// comes. The event loop's next turn, and a collection that somebody asked for, take everything.
///
/// Counted on a quiet host (x86-64, 2 MB of cache a core; 23 December 2026), a tree of 841 nodes copied and dropped by turns: 295,500
/// cycles with nothing in steps and the longest stop 8.1 ms; 258,900 and 2.9 ms in steps of half a megabyte; 249,000 and 3.0 ms in
/// steps of two, and with the look at each tree that `releaseDead` takes 222,700 and 3.1 ms; all at once with none queued, 220,300 and
/// 12.3 ms. Chrome takes 304,600 and 4.9 ms. A small step leaves the dead to be read later, when they are out of the cache: a component
/// with a shadow tree took 10 % more cycles in steps of half a megabyte, and takes 3 % more in these.
///
/// It is the lazy sweep of a tracing collector, paced by what is made: Oilpan sweeps a page's arenas as they are allocated from
/// (V8 15.7 src/heap/cppgc-internal/object-allocator.cc), and Go sweeps in proportion to what is allocated, so that it is done
/// when the next cycle begins ("Proportional sweep", Go 1.5's pacer). H.-J. Boehm, "Reducing Garbage Collector Cache Misses"
/// (ISMM 2000), counts what a sweep saves whose memory is written again at once.
pub fn releaseDead(dead: []const runtime.lifetime.DeadWrapper, step: *const runtime.lifetime.ReleaseStep) runtime.lifetime.LetGo {
    if (dead.len == 0) return .{};
    const refcount = @import("refcount.zig");
    const plain_teardown = @import("plain_teardown.zig");
    const frees = if (step.queue) |queue| if (step.in_callback) queue.freesInCallback() else queue.freesHere() else false;
    var slice: plain_teardown.Slice = if (frees) .beginLone(dead[dead.len - 1].instance) else undefined;
    if (frees and step.in_callback) {
        slice.oldest = step.queue.?.firstOfCallback(&slice.scope.slab);
        slice.below = plain_teardown.Slice.most_of_a_tree + DeferredTeardown.small_slice;
    }
    const paced = frees and step.in_script;
    const most = if (paced) stepOf(&slice.scope.dom_memory, step) else std.math.maxInt(usize);
    var waits = false;
    // They, and what is in the trees they held, leave their storage with their document, for its next ones.
    const prepared_elements = @import("prepared_elements.zig");
    if (frees) prepared_elements.openStorage(slice.scope, step, step.of +| step.still_to_end +| @min(if (paced) std.math.maxInt(usize) else plain_teardown.Slice.most_below, step.of *| plain_teardown.Slice.most_of_a_tree));
    var left = dead.len;
    while (left != 0) : (left -= 1) {
        if (frees and slice.alike != .no) {
            // No more of them than the step has room for wrappers: in the loop a node goes in little more time than a wrapper whose node lives on.
            const turn = if (paced) @min(left, (most -| slice.bytes) / of_a_wrapper + 1) else left;
            left -= slice.freeAlike(dead[left - turn .. left]);
            if (left == 0) break;
        }
        waits = if (paced) slice.bytes + (dead.len - left) * of_a_wrapper >= most else frees and step.in_callback and slice.below < plain_teardown.Slice.most_of_a_tree;
        if (waits) break;
        if (frees) askAhead(dead[0..left]);
        const wrapper = dead[left - 1];
        // Freed, or its teardown begun, since the collection: that teardown
        // let the reference go.
        if (runtime.SlabAllocator.generationOf(wrapper.instance) != wrapper.generation or runtime.instance_lifecycle.isCleanupStarted(wrapper.instance)) {
            runtime.lifetime.wrapperForgotten();
            continue;
        }
        const node: *NodeBase = @ptrCast(@alignCast(wrapper.target));
        if (frees and slice.freeLone(node, wrapper.instance)) continue;
        if (node.node_type == NodeBase.DOCUMENT_NODE) break;
        // No wrapper since ([wrap_tracking]): nothing in script reaches the
        // node now, so its teardown may return its storage.
        if (node.wrapper.isEmpty()) runtime.instance_lifecycle.markWrapperGone(wrapper.instance);
        if (!frees) {
            refcount.wrapperRelease(node);
        } else if (refcount.wrapperReleaseHere(node)) |root| {
            // Its nodes lie one after another, as they were made, and are freed from the last to the first, each beside what its
            // neighbours have to forget: read once in the order in which they lie, they come out of memory before they are asked for.
            @import("work_counts.zig").add(.dead_trees_read);
            _ = tree_teardown.measureUpTo(root, plain_teardown.Slice.most_of_a_tree);
            if (!slice.freeTree(root)) refcount.treeHeldNoMore(root);
        }
    }
    if (frees) prepared_elements.closeStorage(slice.scope, step.leaves_some or step.still_to_end != 0 or left != 0);
    if (frees and slice.plain != 0) {
        const books = &step.queue.?.books;
        books.freed_trees += slice.trees;
        books.freed_nodes += slice.plain;
        books.freed_plain += slice.plain;
        books.freed_lone += slice.trees;
        books.freed_alike += slice.in_a_loop;
        if (step.in_callback) {
            books.freed_lone_in_callbacks += slice.trees;
            step.queue.?.freed_in_callbacks += slice.plain;
        }
        slice.settle();
    }
    if (paced and waits) {
        const memory = &slice.scope.dom_memory;
        // The dead are none of what the engine is told is alive, the ones that wait neither.
        if (!step.goes_on or memory.predicted == 0) memory.waits(weighEvenly(dead[0..left]));
        memory.step_held = memory.held();
        prepared_elements.askForTheNextStep(slice.scope);
    }
    return .{ .count = dead.len - left, .waits = waits };
}

/// What each wrapper of a step counts for beside what it frees, in bytes: one of a node that lives on, or of one that is gone,
/// takes as long as a sixth of a node that is freed.
const of_a_wrapper = 64;

/// How many bytes of nodes `step` frees: a quarter more than the page made since the last one, so that what waits comes to an end.
fn stepOf(memory: *const runtime.gc.ExternalMemory, step: *const runtime.lifetime.ReleaseStep) usize {
    const made = if (step.goes_on) memory.madeSinceStep() else 0;
    return @max(runtime.gc.ExternalMemory.step_bytes, made + made / 4);
}

const most_looks = 64;

/// About what the trees hold that go with the wrappers of `rest`: a look at some of these. Of one that is its tree's only hold,
/// that tree; of any other nothing. Too little is made up for by the next look, when that much was freed.
///
/// A look reads what the page made long ago, which the step will read again when it is its turn: so there are few, by their
/// nodes. Any first few of them are taken evenly from the whole list: their places are the multiples of the golden section
/// (D. Knuth, "The Art of Computer Programming" 3, 6.4, on multiplicative hashing).
///
/// And few by themselves: of a tree that several wrappers wait to let go of a look says nothing, and is a read of main memory all the
/// same. A page whose library asks for each element of the rows it drops has nothing but such, and 256 looks after each step (GitHub
/// #1995).
pub fn weighEvenly(rest: []const runtime.lifetime.DeadWrapper) usize {
    if (rest.len == 0) return 0;
    const refcount = @import("refcount.zig");
    const golden = 0x9E3779B97F4A7C15;
    var measured: tree_teardown.Measure = .none;
    var looked: usize = 0;
    @import("work_counts.zig").add(.waiting_weighed);
    defer if (@import("builtin").is_test) for (0..looked) |_| @import("work_counts.zig").add(.waiting_looks);
    while (looked < @min(rest.len, most_looks) and measured.nodes < 2048) : (looked += 1) {
        const wrapper = rest[@intCast(@as(u128, looked *% golden) * rest.len >> 64)];
        if (runtime.SlabAllocator.generationOf(wrapper.instance) != wrapper.generation or runtime.instance_lifecycle.isCleanupStarted(wrapper.instance)) continue;
        const node: *NodeBase = @ptrCast(@alignCast(wrapper.target));
        if (!node.wrapper.isEmpty() or refcount.count(node) != 1) continue;
        const root = refcount.root(null, node);
        if (root.subtree_holds != 1 or root.node_type == NodeBase.DOCUMENT_NODE) continue;
        const tree = tree_teardown.measureUpTo(root, @import("plain_teardown.zig").Slice.most_of_a_tree);
        measured.nodes += tree.nodes;
        measured.bytes += tree.bytes;
    }
    return measured.bytes * rest.len / looked;
}

/// Ask the processor for what the ends of the nodes before the last of `dead` will read and write, each address out of what
/// was asked for before it: a node's slot and State, then its rare block, or the listeners it has alone. A page that makes
/// tens of thousands of nodes between two collections used each of them last that long ago, and each read waited for the one
/// before: an element that a page had listened to took three reads of main memory with its end. (Of the ones that are alike
/// `Slice.freeAlike` asks for more, and earlier: they have no more than their State.)
///
/// Each is a hint. The State of an instance that stands is there to be read; one freed since is not asked further.
inline fn askAhead(dead: []const runtime.lifetime.DeadWrapper) void {
    if (dead.len > 16) {
        const next = &dead[dead.len - 17];
        @prefetch(next.instance, .{ .rw = .write });
        const state = @as([*]const u8, @ptrCast(next.target)) - @import("node_base.zig").offset_in_state;
        @prefetch(state, .{ .rw = .write });
        @prefetch(state + 64, .{ .rw = .write });
        @prefetch(state + 128, .{ .rw = .write });
    }
    if (dead.len > 8) {
        const next = &dead[dead.len - 9];
        if (runtime.SlabAllocator.generationOf(next.instance) != next.generation) return;
        const node: *const NodeBase = @ptrCast(@alignCast(next.target));
        if (node.rare.placeOf()) |place| @prefetch(place, .{ .rw = .write });
    }
}

const garbage_tree_steps: DeferredTeardown.Steps = .{ .run = runGarbageTree };
/// ... of a tree whose root, and so, as a rule, what is in it, takes its whole destruction chain: it waits for its slices,
/// however small.
const costly_tree_steps: DeferredTeardown.Steps = .{ .run = runGarbageTree, .at_return = false };
/// ... of a tree whose realm the collector took: what a page left that its tab has left.
const left_tree_steps: DeferredTeardown.Steps = .{ .run = runGarbageTree, .at_return = false, .left = true };

/// The refcount steps (design 1.4 steps 2-3): re-check, then free a budget
/// of the tree, leaves first, the root last.
fn runGarbageTree(item: *DeferredTeardown.Item, budget: usize) DeferredTeardown.Progress {
    const nothing: DeferredTeardown.Progress = .{ .freed = 0, .done = true };
    const instance = item.instance;
    // Freed since, by the old model's nets (a realm's teardown), or its slot
    // reissued.
    if (runtime.SlabAllocator.generationOf(instance) != item.generation) return nothing;
    if (runtime.instance_lifecycle.isCleanupStarted(instance)) return nothing;
    const root = instance_bridge.getNodeBaseUnaudited(instance) orelse return nothing;
    // Resurrected (the flag went where it was held again).
    if (!root.rc_flags.garbage) return nothing;
    const refcount = @import("refcount.zig");
    const is_document = root.node_type == NodeBase.DOCUMENT_NODE;
    const foreign = if (is_document) refcount.documentForeignHolds(root) orelse 0 else null;
    if (!isGarbageRoot(root, foreign)) {
        resurrect(root);
        return nothing;
    }
    // A tree of a realm that ended (a frame's retired realm) goes too, as the
    // collector's queue freed one (lane pageretention1): no wrapper of any
    // realm holds a count on a garbage tree, so it is unwrapped, and
    // Node.deinitNodeByType's retired-realm rule returns its storage.
    const books: ?*Books = if (queueOf(instance)) |queue| &queue.books else null;
    // A Document goes after every detached tree that names it: one still to
    // be freed - garbage itself, queued (a held one would have kept the
    // document from being garbage: decision D6) - keeps this slice waiting,
    // with the garbage flag kept,
    // and the last of them queues the document again
    // (refcount.documentWaitsForTrees, queueWaitingDocument). A detached
    // tree's teardown reads its node document (an HTMLScriptElement's or
    // HTMLLinkElement's: dom.document_rendering.unblock), and the queue's
    // order alone does not keep that (it runs fresh trees newest first);
    // freed first, the document was read freed (lane docfree1).
    if (is_document and refcount.documentWaitsForTrees(root)) return nothing;
    // Inside a realm's coordinated teardown (a realm ended
    // within another's runs its drain there): the root's own teardown, in
    // one go - it frees the whole tree.
    if (runtime.cleanup_coordinator.isContextTearingDown()) {
        root.rc_flags.garbage = false;
        runtime.gc.onObjectFreed(instance);
        if (books) |b| b.freed_trees += 1;
        return .{ .freed = 1, .done = true, .work = item.weight + DeferredTeardown.chain_cost };
    }
    if (is_document) @import("document_lifecycle.zig").endBeforeItsTree(instance);
    const freed = tree_teardown.freeDescendants(root, &item.position, budget);
    if (books) |b| {
        b.freed_nodes += freed.nodes;
        b.freed_plain += freed.plain;
    }
    const work = freed.plain + (freed.nodes - freed.plain) * DeferredTeardown.chain_cost;
    // Children left, or the budget spent on them: the root next slice.
    if (root.firstChild() != null or freed.nodes >= budget) return .{ .freed = freed.nodes, .done = false, .work = work };
    root.rc_flags.garbage = false;
    const plain = @import("plain_teardown.zig").freeRoot(root);
    if (!plain) runtime.gc.onObjectFreed(instance);
    if (books) |b| {
        b.freed_trees += 1;
        b.freed_nodes += 1;
        b.freed_plain += @intFromBool(plain);
    }
    return .{ .freed = freed.nodes + 1, .done = true, .work = work + if (plain) 1 else DeferredTeardown.chain_cost };
}

/// The references on `document` that are its own pending work: one per
/// lifecycle task still queued for it (Document.zig's LifecycleTask holds
/// its document counted from its queueing to its run or drop, and stands in
/// its Browser's dom.document_state.PendingLifecycleTasks meanwhile).
/// Read-only: dom.dying_trees asks inside a collection's pause.
pub fn ownWorkReferences(instance: *runtime.Instance) u32 {
    const pending = @import("document_state.zig").PendingLifecycleTasks.of(instance) orelse return 0;
    return pending.countFor(instance);
}

/// `ownWorkReferences` of the tree's node: 0 for nearly every document, and said at once. While it has more references than
/// these and the ones that end, their end leaves nothing to do (`documentDereffed`), its parser at work or not: a range that a
/// page's script made and dropped while the page was parsed was ended by itself, and looked its document up four times.
pub inline fn ownWorkOf(document: *NodeBase) u32 {
    const instance = instanceOf(document) orelse return 0;
    const pending = @import("document_state.zig").PendingLifecycleTasks.of(instance) orelse return 0;
    return if (pending.head == null) 0 else pending.countFor(instance);
}

/// Whether `document` has what `documentDereffed` looks for: a parser, a pending task, references of its own state. A document
/// that is loaded has none, and is asked at the end of every reference on it: a Range's two, a list's, a parentless node's.
pub inline fn mayHaveOwnWork(document: *NodeBase) bool {
    const instance = instanceOf(document) orelse return false;
    const internal = @import("document_state.zig").ofBase(document) orelse return false;
    if (internal.active_parser != null or internal.destroyed) return true;
    const pending = @import("document_state.zig").PendingLifecycleTasks.of(instance) orelse return false;
    return pending.head != null;
}

/// A reference on `document` ended. When what is left is only its own
/// pending work - nothing outside holds the Document: its wrapper is gone,
/// no holder names it, a Window would (refcount step 5i), and a held node of
/// it would keep its wrapper - it is unreachable. The trigger is "own count ==
/// its own pending lifecycle tasks": the same rule as "its last reference
/// went", measured honestly (each task's counted hold is a reference on the
/// Document node), and a held node or a listener closure still keeps the
/// count above it. WebKit's
/// Document::removedLastRef (Source/WebCore/dom/Document.cpp) then detaches
/// its parser ("detachParser()", before removeDetachedChildren) and stops its
/// pending work (commonTeardown); so does this, one slice later (never
/// inline: the deref can be a wrapper's second pass or a step of a DOM
/// algorithm). Without it a suspended parser's counted structures (refcount
/// step 5a), and a document's own lifecycle tasks (refcount8,
/// H-RC8-DOC-LIFECYCLE), keep a document nothing else reaches until they
/// end - a cycle, or, for a script that makes and drops documents, every
/// one of them until the script's task ends (the parser-write cost row).
/// A node of the document held elsewhere still keeps its tree (decision
/// D6: those holds are foreign). The detach is the Document's own
/// (dom.document_lifecycle.discardParser: its scheduled scripts discarded
/// without running, its input aborted, its parser reference released); its
/// lifecycle tasks go only when nothing listens to it
/// (dom.document_lifecycle.dropUnobservedLifecycleTasks).
pub fn documentDereffed(document: *NodeBase) void {
    const instance = instanceOf(document) orelse return;
    if (runtime.instance_lifecycle.isCleanupStarted(instance)) return;
    const internal = @import("document_internals.zig").getInternal(instance) orelse return;
    // Only a document with a parser to detach, lifecycle tasks to drop or -
    // destroyed - references of its own state to end, and nothing outside
    // its own pending work holding it.
    const own_work = ownWorkReferences(instance);
    if (internal.active_parser == null and own_work == 0 and !(internal.destroyed and holdsOwnReferences(internal))) return;
    if (@import("refcount.zig").count(document) > own_work) return;
    const queue = queueOf(instance) orelse return;
    _ = queue.push(.{
        .instance = instance,
        .generation = runtime.SlabAllocator.generationOf(instance),
        .owner = queueOwner(instance.ctx),
        .steps = &document_unreferenced_steps,
        // The tree its parser and tasks would let go: the memory bound counts
        // it, so a script that makes and drops documents gets its relief at
        // a binding exit once they pass high_water - not at its task's end
        // (the parser-write cost row: base freed them as their wrappers died).
        .weight = tree_teardown.countUpTo(document, DeferredTeardown.high_water),
    });
}

const document_unreferenced_steps: DeferredTeardown.Steps = .{ .run = runDocumentUnreferenced };

fn runDocumentUnreferenced(item: *DeferredTeardown.Item, budget: usize) DeferredTeardown.Progress {
    _ = budget;
    const done: DeferredTeardown.Progress = .{ .freed = 0, .done = true };
    const instance = item.instance;
    if (runtime.SlabAllocator.generationOf(instance) != item.generation) return done;
    if (runtime.instance_lifecycle.isCleanupStarted(instance)) return done;
    const document = instance_bridge.getNodeBaseUnaudited(instance) orelse return done;
    // Referenced again since from outside its own work (wrapped again,
    // held, given a Window).
    if (@import("refcount.zig").count(document) > ownWorkReferences(instance)) return done;
    const interfaces = @import("interfaces");
    if ((interfaces.Document.get_defaultView(instance) catch null) != null) return done;
    const document_lifecycle = @import("document_lifecycle.zig");
    document_lifecycle.discardParser(instance, null);
    // Its pending lifecycle tasks go too when nothing listens to it (the
    // integrator's ruling (c)): their holds were the last on it.
    document_lifecycle.dropUnobservedLifecycleTasks(instance);
    // A destroyed document's own state lets go of its nodes (refcount step
    // 7b): the references would keep its tree - and through its tree the
    // document - alive for ever, a cycle only the realm's forced free used
    // to break.
    document_lifecycle.releaseOwnReferences(instance);
    return done;
}

/// Whether `internal`, a document's state, keeps references on its own nodes:
/// its top layer (its popovers, modal dialogs and fullscreen elements, the
/// fullscreen events still pending, its pointer and hint targets, its open
/// dialogs), its autofocus candidates or its editor state (its editing undo
/// history's steps, dom.editor_states). Each is a counted hold on a node of
/// the document's tree, or of a subtree removed from it (a foreign hold,
/// decision D6) - so the document keeps itself alive through them.
fn holdsOwnReferences(internal: *const @import("document_state.zig").InternalState) bool {
    if (internal.editor_state) |editor_state| if (@import("editor_states.zig").holdsNodes(editor_state)) return true;
    const shared = internal.interaction_state orelse return false;
    return shared.top_layer != null or shared.autofocus != null;
}

/// A Browser's agent ended (Browser.deinit, after its last realm's end and
/// the queue's last drain): every node the counts could free is freed, so a
/// node still alive is one something held at the agent's end - a leak the
/// Browser's final sweep (dom.teardown_sweeps) hides. Debug only: an ERROR in
/// a unit test (decision D9: fatal there) unless the test said why it leaves
/// nodes (`allowLiveNodesAtAgentEnd`: it exercises the final sweep, or an
/// out-of-memory path) - the safe default, so a new test that leaks nodes
/// fails; a warning in a run that asked for the counts' diagnostics
/// (CRANE_REFCOUNT_CHECK), where a sweep's report counts it. Returns the
/// count.
pub fn agentEnded(scope: *runtime.BrowserScope, queue: *const DeferredTeardown) usize {
    if (@import("builtin").mode != std.builtin.OptimizeMode.Debug) return 0;
    reportPredictions(queue);
    const live = instance_bridge.entryCount(scope);
    if (live == 0) return 0;
    if (@import("builtin").is_test) {
        if (queue.live_nodes_at_end_allowed == null) {
            log.err("{d} node(s) alive at the agent's end: held past every realm's end, freed only by the final sweep", .{live});
            instance_bridge.visitNodes(scope, 12, {}, describeLiveNode);
        }
    } else if (@import("refcount.zig").diagnosticsOn()) {
        log.warn("{d} node(s) alive at the agent's end: held past every realm's end, freed only by the final sweep", .{live});
    }
    return live;
}

/// The agent's books of the trees its collections predicted dead
/// (dom.dying_trees), one line a sweep's log is summed from: how often the
/// marks' rule called a tree dead that lived (the integrator's ruling 2 on
/// lane dm1's design: that count decides whether the rule must be made
/// exact). Logged when a tree was mispredicted - Debug builds count them, so
/// the bug-finding WPT run prints a line for each agent that had one - and,
/// for the totals of an agent that had none, when a run asked for the
/// counts' diagnostics (CRANE_REFCOUNT_CHECK). Never in a unit test, where a
/// test reads the books itself. Not a violation: the line never begins with
/// the counts' "refcount: ".
fn reportPredictions(queue: *const DeferredTeardown) void {
    if (@import("builtin").is_test) return;
    const books = &queue.books;
    if (books.mispredicted == 0 and !(books.predicted != 0 and @import("refcount.zig").diagnosticsOn())) return;
    log.warn("dying trees: {d} tree(s) predicted dead at a collection's end of marking ({d} B), {d} of them alive at their release; {d} B put back into the figure", .{ books.predicted, books.predicted_bytes, books.mispredicted, books.put_back_bytes });
}

/// Up to `limit` live nodes of `scope`'s Browser, each with what holds it,
/// as warnings (the agent-end report's lines): a test that finds nodes it
/// expected freed says which.
pub fn describeLiveNodes(scope: *runtime.BrowserScope, limit: usize) void {
    instance_bridge.visitNodes(scope, limit, {}, describeLiveNode);
}

/// One node alive at the agent's end, for the report: what holds it.
fn describeLiveNode(_: void, node: *NodeBase) void {
    const refcount = @import("refcount.zig");
    var depth: usize = 0;
    var up: *NodeBase = node;
    while (up.parent_node) |p| : (depth += 1) up = p;
    const instance = instanceOf(node);
    log.warn("  alive: {s} type {d} realm ended {} count {d} subtree_holds {d} depth {d} root type {d} root holds {d} garbage {} creator {} removal_held {} hosted {} wrapped {}", .{
        if (instance) |i| i.vtable.name else "?",
        node.node_type,
        if (instance) |i| !i.ctx.hasEngine() else false,
        refcount.count(node),
        node.subtree_holds,
        depth,
        up.node_type,
        up.subtree_holds,
        up.rc_flags.garbage,
        node.rc_flags.creator,
        node.rc_flags.removal_held,
        node.rc_flags.hosted,
        !node.wrapper.isEmpty(),
    });
}

/// A test that leaves nodes alive at its agent's end on purpose - one that
/// exercises the final sweep, or an out-of-memory path that may leak a tree -
/// says why (`reason`, a static string), so `agentEnded` does not fail it.
pub fn allowLiveNodesAtAgentEnd(queue: *DeferredTeardown, reason: []const u8) void {
    queue.live_nodes_at_end_allowed = reason;
}
