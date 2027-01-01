//! GC integration for JavaScript engine
//!
//! This module provides callbacks for JavaScript engine garbage collectors.
//! It handles:
//! - Object finalization (onObjectFreed): the object's own cleanup, then its
//!   storage back to its Browser's slab and arena (releaseStorage)
//! - The deferred teardown queue (DeferredTeardown)
//!
//! Supported JavaScript engines:
//! - V8 (Chrome, Node.js)
//! - JavaScriptCore (Safari, Bun)
//! - SpiderMonkey (Firefox)
//!
//! Thread safety: Callbacks are called from GC thread
//! Memory model: Two-phase cleanup (deinit resources, then return the storage)
//!
//! ## Lifetime Contracts
//!
//! ### GC Finalizer Callbacks
//! - UserData MUST be heap-allocated (stack is invalid during GC)
//! - GC may call finalizer on ANY thread (must be thread-safe)
//! - After finalizer returns, object is fully collected
//! - Do NOT access JavaScript objects from finalizer (may trigger GC recursion)
//! - Do NOT allocate in finalizer (may cause deadlock)

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const Instance = @import("instance.zig").Instance;
const BrowserScope = @import("browser_scope.zig").BrowserScope;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;
const lifetime = @import("lifetime.zig");

/// GC finalizer callback - called when JS engine garbage collects an object
///
/// This is called by the JavaScript engine's GC when it determines an object
/// is no longer reachable. The callback must:
/// 1. Call the type-specific deinit function to clean up owned resources
/// 2. Return the Instance handle to the slab allocator
/// 3. NOT free FullState memory (arena handles that in batch)
///
/// Signature: extern "C" fn(user_data: ?*anyopaque) void
///
/// JavaScript engines register this as the finalizer when creating objects:
///   // V8 example:
///   v8::External::New(isolate, instance);
///   object->SetAlignedPointerInInternalField(0, instance);
///   // Register finalizer:
///   object.SetWeak(instance, onObjectFreed, v8::WeakCallbackType::kParameter);
///
/// Thread safety: Called from GC thread, must not allocate or access shared state
///
/// ## Type Safety Note (KEEP - C ABI boundary)
///
/// This function uses `?*anyopaque` because it must be compatible with the C ABI
/// for JavaScript engine callbacks. The `callconv(.c)` calling convention requires
/// C-compatible types.
pub fn onObjectFreed(user_data: ?*anyopaque) callconv(.c) void {
    // KEEP: @ptrCast/@alignCast required at C ABI boundary
    const inst = @as(*Instance, @ptrCast(@alignCast(user_data orelse return)));

    // Step 1: Call type-specific deinit to clean up owned resources
    // (strings, arrays, etc. allocated by the implementation)
    if (inst.vtable.deinit) |deinit| {
        deinit(inst); // Calls Node.deinit_wrapper → Node.deinit
    }

    releaseStorage(inst);
}

/// The storage half of `onObjectFreed`, for an instance whose deinit has
/// already run - a node its tree tore down (`instance_lifecycle.isCleanedUp`)
/// while its wrapper was still cached. The caller has established that the
/// slot was not reissued.
pub fn releaseStorage(inst: *Instance) void {
    // Step 2: Return the state block for reuse.
    //
    // The finalizer path, the counterpart to Instance.deinit - and the one that
    // actually runs for DOM nodes, since their lifetime is V8's to decide. Without
    // it a collected node returns its Instance handle to the slab but keeps its
    // state forever, which is what `zig build gc-bench` measures: live instances
    // fall to 9 under a forced GC while RSS keeps climbing.
    //
    // Step 3: Return Instance handle to slab allocator - with the state, in
    // one heap call (SlabAllocator.freeWithState: one lock, not two; a
    // zero-sized state has no block). The heap is its Browser's, read from its
    // address - never its context, which its realm's end may already have
    // freed.
    SlabAllocator.freeWithState(inst, inst.vtable.state_size, inst.vtable.state_align);
}

/// An owner tears down `child`, a platform object it made and keeps for
/// its own life - a [SameObject] child (dom same_object.KeptChild), an
/// element's attribute map, a window's Location and History - and frees it
/// WHOLE, as the abortsig1 rule asks: an interface's deinit is a destructor,
/// not a free (docs/lessons/architecture-an-interfaces-deinit-is-a-destructor-not-a-free.md).
///
/// The destructor chain runs now, once (the cleanup flags guard it and
/// record it). The storage - the state block and the slab slot - goes back
/// to whoever can reach it last:
/// - no engine object can reach the child (instance_lifecycle
///   .provablyUnwrapped: never wrapped, or its last wrapper finalized):
///   now, or, inside a coordinated realm teardown, once its last phase is
///   done (cleanup_coordinator.deferStorageRelease) - every later phase sees
///   what it saw before;
/// - otherwise its wrapper's end - its finalizer, or its realm's wrapper
///   cache's sweep - which returns the storage of an instance whose cleanup
///   completed, and never runs the destructor again.
///
/// Makes no engine call, so it is safe in any teardown, the collector's
/// included. Only for a child that is still the object the owner made (a
/// generation check, the caller's - same_object.Link).
pub fn releaseOwned(child: *Instance) void {
    const instance_lifecycle = @import("instance_lifecycle.zig");
    const cleanup_coordinator = @import("cleanup_coordinator.zig");
    const generation = SlabAllocator.generationOf(child);
    if (generation == SlabAllocator.dead_generation) return;
    if (instance_lifecycle.markCleanupStarted(child)) {
        if (child.vtable.deinit) |deinit| deinit(child);
        instance_lifecycle.markCleanupComplete(child);
    }
    // The destructor may have freed the child some other way (a type that
    // frees itself): its slot is no longer this child's.
    if (SlabAllocator.generationOf(child) != generation or !instance_lifecycle.isCleanedUp(child)) return;
    const tracked = @import("engine").capabilities.wrap_tracking != .unsupported;
    if (!instance_lifecycle.provablyUnwrapped(tracked, child)) return;
    if (cleanup_coordinator.isContextTearingDown())
        cleanup_coordinator.deferStorageRelease(child, generation)
    else
        releaseStorage(child);
}

/// The constructor steps of `instance` failed (WebIDL 3.7.1, the interface
/// object's step 1.9), so the binding never received it: the construction
/// that made it (step 1.8) drops its reference - the generated
/// `call_constructor`'s errdefer (lane ctor1).
///
/// - No engine object can reach it (instance_lifecycle.provablyUnwrapped:
///   never wrapped, or its last wrapper finalized): it is freed WHOLE,
///   destructor chain and storage, by releaseOwned's rules (an interface's
///   deinit is a destructor, not a free - docs/lessons/architecture-an-
///   interfaces-deinit-is-a-destructor-not-a-free.md).
/// - Its own steps wrapped it (a traced edge drew its wrapper, as a stream's
///   setup does): it is left WHOLE to that wrapper, whose end frees it like
///   any wrapped object's. Script may still reach it through another object
///   the steps handed out - a controller passed to start() - so neither its
///   destructor nor its storage may go now. That is the browsers' model:
///   Blink's Oilpan and WebKit's Ref<> free a failed construction's object
///   when nothing reaches it, not when the constructor threw.
///
/// An engine that does not track wraps (capabilities.wrap_tracking
/// .unsupported) cannot tell the two apart; the object is left to whatever
/// owns it, as releaseOwned leaves its storage. Makes no engine call.
pub fn releaseFailedConstruction(instance: *Instance) void {
    // A node is not this function's: it holds its creator's reference (the
    // DOM's refcount7), which only Node's own teardown ends - a node
    // constructor stays a factory and frees through
    // dom.node_creation.releaseIfUnwrapped.
    invariant.assert(instance.vtable.counted == null, @src());
    const instance_lifecycle = @import("instance_lifecycle.zig");
    const tracked = @import("engine").capabilities.wrap_tracking != .unsupported;
    if (!instance_lifecycle.provablyUnwrapped(tracked, instance)) return;
    releaseOwned(instance);
}

/// A fresh result - the platform object a member DECLARED to return a new
/// object made for this call (WebIDL [NewObject], or codegen's
/// fresh-results list for an attribute) - that the binding could not hand
/// to script: its wrap failed (OutOfMemory recording the wrapper, ruling
/// traceerr1-4), and the member threw. The binding was its one recipient,
/// so nothing else will free it (lane leak2, queue 107; [ruling leak2-5]).
///
/// It goes WHOLE, by releaseOwned's rules, when no engine object can reach
/// it (instance_lifecycle.provablyUnwrapped): what an owner keeps by a
/// traced edge was wrapped to draw the edge, so it is left to that wrapper.
/// The caller - the engine adapter's binding, which can read it - has
/// already left an instance with a pending-activity keep alone. Under those
/// two this is the end a successful wrap would have given it had script
/// dropped the result at once: its wrapper's finalizer (`onObjectFreed`)
/// runs the same destructor and frees the same storage at the next
/// collection, so no implementation can count on the result living longer.
///
/// A node is not this function's: it holds its creator's reference, which
/// only Node's own teardown ends (as `releaseFailedConstruction` says), and
/// a node's wrap records no wrapper in a cache - it fails only after
/// engine.releaseNodeWrappers, when no script runs. An engine that does not
/// track wraps cannot prove the instance unwrapped; it is left, as
/// releaseOwned leaves storage. Makes no engine call.
pub fn releaseFreshResult(instance: *Instance) void {
    if (instance.vtable.counted != null) return;
    const instance_lifecycle = @import("instance_lifecycle.zig");
    const tracked = @import("engine").capabilities.wrap_tracking != .unsupported;
    if (!instance_lifecycle.provablyUnwrapped(tracked, instance)) return;
    releaseOwned(instance);
}

/// A realm's global object - a Window - whose realm has ended: its
/// destructor chain ran (its cleanup is marked complete) and its owner, the
/// realm's end, severed every engine object that named it (the WindowProxy,
/// the hidden global, the WindowProperties object), so no wrapper can reach
/// its slot. Its storage goes back now, or, inside a coordinated teardown
/// still under way (a realm ended within another's), once that teardown's
/// last phase is done - releaseOwned's rule, for an instance whose wrapper
/// its owner severed rather than one no wrapper reached. Only while its slot
/// is still the one `generation` names. Makes no engine call.
pub fn releaseSevered(instance: *Instance, generation: u64) void {
    const instance_lifecycle = @import("instance_lifecycle.zig");
    const cleanup_coordinator = @import("cleanup_coordinator.zig");
    if (SlabAllocator.generationOf(instance) != generation) return;
    if (!instance_lifecycle.isCleanedUp(instance)) return;
    if (cleanup_coordinator.isContextTearingDown())
        cleanup_coordinator.deferStorageRelease(instance, generation)
    else
        releaseStorage(instance);
}

/// An agent's queue of native objects whose last owner went away - a node
/// root whose wrapper the collector took, today; an object whose reference
/// count reached zero, once the DOM counts references - to be torn down soon,
/// but not where the owner went away. A collected tree of thousands of nodes
/// torn down in V8's second pass landed in the middle of whatever script the
/// next collection interrupted; Blink sweeps incrementally (Oilpan's lazy and
/// concurrent sweeping) and WebKit frees by reference count as it goes. Here
/// the teardown runs:
///
/// - a bounded slice at a time from the agent's event loop, between tasks
///   (`runSlice`: at most `slice_budget` nodes, so a 10,000-node tree is freed
///   over several slices);
/// - fully at the end of the realm an item belongs to (`drainOwner`), and at
///   the agent's and the Browser's ends (`drainAll`, then `close`);
/// - inline past the memory bound (`relieve`): over `high_water` queued nodes,
///   the safe point that queued an item frees as many nodes as it added, and a
///   slice more, so churn inside one long script cannot grow the queue;
/// - inline too, at every safe point, for SMALL trees (`small_tree`): their
///   memory is still in the cache, and the next tree is built in it.
///
/// The queue never interprets an item: its `Steps` re-check whether the object
/// may still be freed (a new owner may have taken it in between - the queue
/// holds it, not a reference) and free it, a budget at a time. An item's
/// instance keeps its slab generation until its steps free it.
///
/// One per agent, on the agent's thread (the host's AgentHost owns it; the
/// engine adapter queues into it - engine.AgentOptions.deferred_teardown).
/// Not thread-safe.
/// A native frame's root (refcount step 8, decision D7): nodes a frame is
/// working through - an event dispatch's path, whose listeners it has still to
/// call - that the engine's collector must keep wrapped while the frame runs,
/// because the values the frame will use are traced from those wrappers (a
/// listener's callback, from its target's). The frame counts the nodes; this
/// keeps their wrappers, as Blink's collector traces an EventPath held on the
/// stack (core/dom/events/event_path.h: NodeEventContexts are Members, Node::
/// Trace reaching the listeners) and Gecko's chain items hold their targets
/// and its listeners are strong. Embedded in the frame's own struct, which
/// `trace` recovers with @fieldParentPtr. `trace` runs INSIDE a collection's
/// atomic pause: read-only, no allocation, no lock, no engine operation but
/// the tracing ones (dom.wrapper_tracing's rules).
pub const StackRoot = struct {
    next: ?*StackRoot = null,
    trace: *const fn (root: *StackRoot, tracer: *@import("engine").Tracer) void,
};

pub const DeferredTeardown = struct {
    allocator: std.mem.Allocator,
    /// The items queued, without the one that a slice has in hand and those of `left`.
    items: Row = .{},
    /// THE PAGES THAT WERE LEFT (GitHub #2121): the trees of realms that the collector took and that have ended (`Steps.left`),
    /// in a row of their own. No script reaches them and nobody waits for them, so the event loop frees them while it has
    /// nothing else to do, a small slice at a time (`runLeft`), and beside a page that always has something to do in step with
    /// what the pages make (`leftDue`). They count for no bound of the queue: what a page of 84,000 nodes leaves is no garbage
    /// that the next page's script made, and would else be freed inside its first calls into the DOM.
    left: Row = .{},
    /// The slab that the agent's pages make their objects in (`Request.beside`), whose generations say how many they made; and
    /// where it stood when `leftDue` last looked. BORROWED: it outlives the queue's items.
    left_beside: ?*const SlabAllocator = null,
    left_since: u64 = 0,
    /// Finished items, linked by `next`, which the next dead trees take
    /// (`push`), and how many: `keep`.
    kept: ?*Item = null,
    kept_count: usize = 0,
    /// The nodes the queued items stood for when queued, less those freed
    /// since: what the memory bound reads. (None of `left`.)
    pending: usize = 0,
    /// The bytes of the queued items that are small trees (`isSmall`).
    small_waiting: usize = 0,
    /// A slice is running: the memory bound waits for it to return instead of
    /// running one inside it (a collection during a teardown queues more).
    slicing: bool = false,
    /// The agent ended: `push` refuses, and its caller tears down inline.
    closed: bool = false,
    /// DOM algorithms on the agent's stack (refcount design 9, risk 4): the
    /// adapter counts every binding entry - script calling into the DOM - and
    /// every native-to-script callback invocation - a native dispatch, a
    /// custom element reaction, an observer callback calling script
    /// (docs/engine-protocol.md, "Deferred teardown"). Nothing of the queue
    /// is freed while it is not zero; what a push or a full collection asks
    /// for meanwhile is OWED and runs when the outermost binding exit brings
    /// it back to zero - back in script, no DOM frame below - or at the event
    /// loop's next slice. A callback's return into its native caller never
    /// runs it.
    algorithm_depth: u32 = 0,
    /// Native frames on the agent's stack whose nodes the engine's collector
    /// must keep WRAPPED while they run (`StackRoot`; refcount step 8): the
    /// path of an event dispatch in flight. Pushed and removed by their
    /// frames; walked in a full collection's atomic pause (`traceStackRoots`).
    stack_roots: ?*StackRoot = null,
    /// Debug: the holds native frames on the agent's stack own now - a held
    /// computed style (dom.style.HeldStyle) - which no script entry and no
    /// event-loop turn may find live (runtime.native_holds; lane cs1).
    /// `void` outside Debug.
    native_holds: @import("native_holds.zig").Count = @import("native_holds.zig").zero,
    /// What the queue owes the next safe point (see `algorithm_depth`). One
    /// byte, which the agent's adapter also writes (`owedWord`).
    owed: Owed = .{},
    /// What `owed.reaction` is of.
    reactions: Owing = undefined,
    /// THE FINALIZERS' PACING (lane finpace1): binding exits that let the
    /// finalizers owed pass without asking the adapter - a slice ran out of
    /// time and its pacing gap runs (FinalizerSteps.Ran.skip). A collection
    /// that queues more (`Owed.batch`) ends the wait at once. A decrement
    /// per exit, so a paced backlog costs a binding exit one compare more.
    finalizer_skip: u32 = 0,
    /// What the agent's adapter runs at a safe point when the agent's DOM
    /// memory moved past its report step (`Owed.report`; runtime.gc.
    /// ExternalMemory): it tells its engine. Set by the adapter while the
    /// agent lives (engine.AgentOptions.external_memory), null otherwise.
    report_steps: ?ReportSteps = null,
    /// What the agent's adapter runs at a safe point when its engine's
    /// collector found wrappers dead (`Owed.finalizers`, `Owed.fresh`): the
    /// finalizers the collector may not run itself. Set by the adapter while
    /// the agent lives, null otherwise.
    finalizer_steps: ?FinalizerSteps = null,
    /// The agent's callback clock (`Callbacks`): which native-to-script
    /// callback invocation is innermost on the stack, and when it began -
    /// what decides which finalizers may run inside a callback's script.
    callback: Callbacks = .{},
    /// The DOM memory the queued trees' dying bytes are counted in
    /// (`Item.dying`): the one the first push that decides bytes dead names
    /// (`Dying.memory`) - the agent's Browser's, one for the queue's life.
    /// BORROWED; it outlives the queue's items (a BrowserScope's). A push
    /// that names another decides nothing dead: its tree's bytes stay in
    /// that memory's figure until they are freed.
    memory: ?*ExternalMemory = null,
    /// The storage the agent's dead objects that are no nodes left with their
    /// realms (dead_objects.zig).
    dead_objects: @import("dead_objects.zig").DeadObjects.Agent = .{},
    /// The storages that its Browser's documents keep of dead nodes for their next ones (dom.prepared_elements, which says
    /// which at the first safe point that frees a node here): each is asked once a collection whether anybody uses it. BORROWED
    /// from the Browser's scope, which outlives the agent.
    dead_nodes: ?*@import("dead_storage.zig").DeadOfNodes = null,
    /// The DOM's books of the trees its counts queued here (refcount step 7,
    /// dom.refcount_teardown): diagnostics and tests.
    books: Books = .{},
    /// References that dead objects gave up, each the last there was of its
    /// node, and this queue's from then on (`takeLastHold`): `last_held` of
    /// them, for the time of one run of plain ends.
    last_holds: [64]lifetime.DeadWrapper = undefined,
    last_held: u8 = 0,
    /// Why the agent's end may find nodes alive - a test that exercises the
    /// final sweep or an out-of-memory path says so here
    /// (dom.refcount_teardown.allowLiveNodesAtAgentEnd); null, the default,
    /// makes any node alive there an error in a unit test.
    live_nodes_at_end_allowed: ?[]const u8 = null,
    /// Debug (`prediction_checks`): the roots predicted dead since the last
    /// `predictionsSettled`.
    predicted_roots: if (prediction_checks) std.ArrayListUnmanaged(PredictedRoot) else void = if (prediction_checks) std.ArrayListUnmanaged(PredictedRoot).empty else {},
    /// `runFreshTrees` looked at its `fresh_scan_budget` newest items and
    /// found no tree made inside the innermost callback, or that has just
    /// begun: it looks again once one is queued, or the callback below is the
    /// innermost again.
    fresh_scan_spent: bool = false,
    /// Totals for tests and diagnostics.
    queued_total: usize = 0,
    freed_total: usize = 0,
    /// Nodes freed at a return into a callback's script: by `runFreshTrees`, which are in `freed_total` too, or with the last
    /// reference to them (dom.refcount_teardown.releaseDead).
    freed_in_callbacks: usize = 0,
    probe: if (builtin.is_test) TeardownProbe else void = if (builtin.is_test) .{} else {}, // a test build's counts and hook (TeardownProbe); void in any other
    /// Nodes a slice frees at most.
    pub const slice_budget: usize = 512;
    /// THE IN-TASK BOUND IN BYTES (lane mem1, follow-up A): past
    /// `max(dying_floor, the live DOM)` of the agent's DOM memory decided dead
    /// and not yet freed (`ExternalMemory.dying` against `.live`), each safe
    /// point frees a slice - the binding exit at depth zero any item, the
    /// binding return into a callback's own script the trees made inside
    /// that callback (`runFreshTrees`) - as cppgc sweeps a slice per
    /// allocation while V8's incremental marking runs inside a long task
    /// (V8 15.7.112.43 src/heap/cppgc/object-allocator.cc ->
    /// Sweeper::SweepForAllocationIfRunning; heap.cc Heap::
    /// IncrementalMarkingLimitReached against Heap::GlobalSizeOfObjects,
    /// which counts the C++ heap). V8 lets a heap grow by at least its
    /// conservative growing step past what it found alive before it collects
    /// again (heap-controller.cc MinimumAllocationLimitGrowingStep: 2 MB in
    /// its low-memory mode, 8 regular): Crane takes the low-memory step,
    /// memory over time (the user's dm3 ruling). Before this only
    /// `high_water` nodes bounded a task, and nothing at all bounded one
    /// inside a callback: 8,000 delete-joins in one timer callback peaked at
    /// 56.6 MB Zig-side against 5.8 MB spread over 80 callbacks.
    pub const dying_floor: usize = 2 * 1024 * 1024;
    /// THE SMALL TREES (lane parse2, [ruling parse2-50], GitHub #774's batch): past
    /// `small_floor` bytes of dead trees of at most `small_tree` each, every safe
    /// point frees them, the newest first: at depth zero any of them, in a
    /// callback's own script those made inside the callback, as past the bound
    /// above. A script that sets a list of 900 nodes again and again dropped more
    /// at each return than the slice of the bound above frees: the queue grew to
    /// `high_water`, a hundred lists and 20 MB, and each new list was built in the
    /// memory used longest ago. The work is the same, and the script that dropped
    /// the trees pays for it, as in WebKit, which frees a tree inside the removal
    /// that drops its last reference (ContainerNode::removeDetachedChildren). A tree
    /// larger than the cache gains nothing so: it waits as before. And so does one
    /// whose nodes take their whole destruction chains (`Steps.at_return`): shadow
    /// hosts and slots cost 4,000 instructions a node, which no memory still in the
    /// cache gives back, and idle time takes them for nothing. A hundred thousand of
    /// them, dead since one collection, were 420 M instructions of the script that
    /// ran next (perf_bench dom.slot-assignment, 1.195).
    pub const small_floor: usize = 64 * 1024;
    pub const small_tree: usize = 512 * 1024;
    /// What one safe point spends on small trees at most, in frees of a plain
    /// node (dom.plain_teardown): as many as a small tree can have nodes, a node's
    /// storage being 128 bytes at the least. So a script that puts one tree where
    /// another was never drops more than is freed, and one that drops thousands of
    /// small ones at once pays for half a millisecond of it in one place. The bound
    /// is work, not nodes: one that takes its whole destruction chain costs about
    /// `chain_cost` plain ones (`Progress.work`; 3,000 instructions to 300).
    pub const small_slice: usize = small_tree / 128;
    pub const chain_cost: usize = 10;
    /// Items `runFreshTrees` looks at, newest first, per safe point: the
    /// trees a callback dropped are queued last, so its fresh ones are at the
    /// tail; past this many it stops looking until a fresh tree is queued.
    pub const fresh_scan_budget: usize = 64;
    /// Queued nodes past which the safe points that queue items free them.
    pub const high_water: usize = 100_000;
    /// Queued nodes an event loop's turn leaves at most: past it, the turn
    /// frees down to it whatever waits - a bounded pause between tasks - so a
    /// page whose every task makes more garbage than a turn's share never
    /// grows the queue into `high_water`, where it would be freed inside
    /// script again.
    pub const loop_low_water: usize = high_water / 4;
    /// Nodes of a page that was left (`left`) that an idle event loop frees between two looks at whether somebody waits: what the
    /// answer of a server or a client's command waits for at the most, 10 to 30 microseconds.
    pub const left_slice: usize = 256;
    /// ... that go in a turn of a loop where somebody waits, at the least, so that no page keeps one for ever that has always
    /// something to do; and for each object that the pages make.
    pub const left_least: usize = 32;
    pub const left_pace: u64 = 2;

    pub const Books = struct {
        /// Garbage trees queued, and the bytes of the Browser's DOM memory
        /// their queueing summed for them (DeferredTeardown.Dying).
        queued: u64 = 0,
        queued_bytes: u64 = 0,
        /// Trees freed, and their nodes.
        freed_trees: u64 = 0,
        freed_nodes: u64 = 0,
        /// Of those trees, the ones never queued: a lone node its dead
        /// wrapper alone held, freed at the safe point that let the wrapper's
        /// reference go (dom.refcount_teardown.releaseDead).
        freed_lone: u64 = 0,
        /// Of those, the ones freed in one loop as the same element of the
        /// same name as the one before them (dom.plain_teardown.Slice.
        /// freeAlike).
        freed_alike: u64 = 0,
        /// Of `freed_lone`, those freed at a binding's return into the script
        /// of the callback that made them.
        freed_lone_in_callbacks: u64 = 0,
        /// Of `freed_nodes`, those freed without their destruction chain
        /// (dom.plain_teardown).
        freed_plain: u64 = 0,
        /// Garbage trees held again before their slice (a raw holder the
        /// counts did not see).
        resurrections: u64 = 0,
        /// Trees a full collection's end of marking predicted dead with the
        /// wrappers it found dead (dom.dying_trees; ExternalMemory.
        /// predictDead), and the bytes that left the figure for them there.
        predicted: u64 = 0,
        predicted_bytes: u64 = 0,
        /// Of `predicted_bytes`, what no queueing had taken once those
        /// wrappers' references were all released, and went back into the
        /// figure (ExternalMemory.settlePredictions): trees predicted dead
        /// that lived - a native reference below a root, which the marks
        /// do not show (lane dm1's design 3.3) - less what trees nobody
        /// predicted took in the same window.
        put_back_bytes: u64 = 0,
        /// The trees predicted dead that were alive once those references
        /// were released, counted root by root: Debug builds only
        /// (`prediction_checks`), 0 elsewhere. The count that says how often
        /// the marks' rule is wrong (the integrator's ruling 2 on the
        /// design).
        mispredicted: u64 = 0,
    };

    /// Whether the queue keeps the roots a collection predicted dead, to
    /// count the mispredictions exactly (`Books.mispredicted`): Debug
    /// builds - unit tests and the bug-finding WPT run.
    pub const prediction_checks = @import("builtin").mode == std.builtin.OptimizeMode.Debug;

    /// A root a collection's end of marking predicted dead (Debug:
    /// `prediction_checks`), until the releases of that collection's dead
    /// wrappers have all run (`predictionsSettled`).
    pub const PredictedRoot = struct {
        instance: *Instance,
        generation: u64,
        /// Whether the root - still the object it was, its teardown not
        /// begun - is alive: not decided dead by the counts. The DOM's.
        lives: *const fn (root: *Instance) bool,
    };

    /// What is owed, one bit each, so the binding exit's check - is
    /// anything owed - is one byte's compare whatever is.
    pub const Owed = packed struct(u8) {
        /// Past `high_water`: free down to it.
        relief: bool = false,
        /// A full collection asked for everything (requestGarbageCollection).
        drain: bool = false,
        /// The agent's DOM memory moved past its report step
        /// (ExternalMemory.due): `report_steps` tell the engine.
        report: bool = false,
        /// The engine's collector found wrappers dead, and their finalizers
        /// wait on the agent's adapter: `finalizer_steps` run them. The one
        /// bit the ADAPTER sets, from inside its engine's collector, by a
        /// store through `owedWord` - the collector calls nothing of the
        /// host's - and clears once it has run every finalizer that waited,
        /// at whichever of its safe points that was.
        finalizers: bool = false,
        /// Some of those finalizers have not been looked at by a callback's
        /// exit yet, or waited there for an outer callback that script is
        /// back in: one of them may be FRESH - its object made by a
        /// script-called constructor since the innermost callback invocation
        /// on the stack began - and so may run at a binding's return into
        /// that callback's script (`runFresh`). Set by the adapter's
        /// collector callback with `finalizers`, and by `leaveCallback`.
        fresh: bool = false,
        /// A collection queued finalizers or recorded node releases since
        /// the queue last asked the adapter: the next binding exit asks
        /// whatever its pacing (`finalizer_skip`; lane finpace1). Set by the
        /// adapter's collector callback with `finalizers`.
        batch: bool = false,
        /// A collection asked for while a DOM algorithm was on the stack
        /// (`oweRequestedCollection`: engine.requestGarbageCollection, a
        /// critical memory-pressure notice) ran no finalizer there: the
        /// outermost binding exit runs EVERY one that waits, not a slice and
        /// whatever the pacing (`FinalizerSteps.run_all`), as the collection
        /// would have before it returned at depth zero. Never set by the
        /// adapter's collector callback.
        whole: bool = false,
        /// A direct writer changed what a custom element hears of, an
        /// attribute that its definition observes or its place in the tree:
        /// what `reactions` has of that is invoked at that same writer's
        /// exit (`takeReaction`). So no other exit ever sees this bit.
        reaction: bool = false,

        /// `finalizers`, `fresh` and `batch`, as the bits of the queue's
        /// owed word an adapter's collector callback sets.
        pub const finalizers_mask: u8 = @bitCast(Owed{ .finalizers = true });
        pub const fresh_mask: u8 = @bitCast(Owed{ .fresh = true });
        pub const batch_mask: u8 = @bitCast(Owed{ .batch = true });

        pub fn any(self: Owed) callconv(hot) bool {
            return @as(u8, @bitCast(self)) != 0;
        }

        /// Whether finalizers that may wait are all that a return to the script of a task would run.
        pub fn finalizersAlone(self: Owed) callconv(hot) bool {
            const elsewhere: u8 = comptime @bitCast(Owed{ .fresh = true, .reaction = true });
            return @as(u8, @bitCast(self)) & ~elsewhere == finalizers_mask;
        }
    };

    /// The adapter's steps for `Owed.report`, and their data.
    pub const ReportSteps = struct {
        run: *const fn (data: ?*anyopaque) void,
        /// The report at a binding's return into the innermost callback's
        /// own script (lane mem1): told, and NOTHING drained after it - what
        /// a collection it runs queued is the fresh steps' at the next
        /// return. False when it could not be made there (a finalizer on the
        /// stack, the binding's exception pending): still owed. Null: an
        /// adapter that reports at depth zero only.
        run_in_callback: ?*const fn (data: ?*anyopaque) bool = null,
        data: ?*anyopaque,
    };

    /// The adapter's steps for `Owed.finalizers`, and their data: run a
    /// SLICE of the finalizers that wait (lane finpace1: at most 500 us at a
    /// binding's return, then none for the pacing gap - Blink's mutator
    /// finalizes at most 500 us at an allocation, V8 15.7.112.43
    /// src/heap/cppgc-internal/object-allocator.cc:265). `Ran.done` false
    /// when some still wait - the slice ran out of time, the pacing gap
    /// runs, the returning binding left an exception pending, which engine
    /// work would clear, or a finalizer is already on the stack: the queue
    /// owes them to the next exit, and lets `Ran.skip` exits pass before it
    /// asks again (`finalizer_skip`).
    pub const FinalizerSteps = struct {
        run: *const fn (data: ?*anyopaque) Ran,
        /// Run the FRESH ones only (`runFresh`): those whose object was made
        /// at or after `innermost` on the callback clock (a script-called
        /// constructor's stamp, or what `freshSerialOf` answers for its
        /// slab generation). One made at or after `outermost` but before
        /// `innermost` waits where it is; anything else waits for depth
        /// zero. The same for the releases a collection recorded for node
        /// wrappers it found dead (lane mem1). Answers whether it could run
        /// here (as `run`) and the newest stamp it left waiting. `queue` is
        /// the queue asking: its `freshSerialOf` judges each one, and it has
        /// what they leave.
        run_fresh: *const fn (data: ?*anyopaque, queue: *DeferredTeardown, innermost: u32, outermost: u32) Fresh,
        /// Run EVERY finalizer that waits, and the node wrappers' releases,
        /// under the rules of `run` - not beneath a running finalizer, not
        /// while the returning binding's exception is pending - with no slice
        /// and no pacing (`Owed.whole`). Answers whether none still waits.
        /// Null: an adapter with no whole drain, whose owed finalizers run a
        /// slice at a time as any collection's.
        run_all: ?*const fn (data: ?*anyopaque) bool = null,
        /// The releases of node wrappers that `run` left for another step of
        /// it (runtime.lifetime.LetGo.waits) are wanted now: owe them to the next
        /// binding exit (`Owed.finalizers`). Null: an adapter that leaves none.
        owe_releases: ?*const fn (data: ?*anyopaque) void = null,
        data: ?*anyopaque,

        pub const Fresh = struct {
            done: bool,
            waiting: u32,
            /// As `Ran.skip`: the exits the queue lets pass before it asks
            /// again (a slice ran out of time, or its pacing gap runs).
            skip: u32 = 0,
            /// Some that may run here are left: a step is bounded. The next
            /// return into the callback asks again.
            more: bool = false,
        };

        pub const Ran = struct {
            done: bool,
            skip: u32 = 0,
        };
    };

    /// THE CALLBACK CLOCK. A tick for every native-to-script callback
    /// invocation of the agent (`enterCallback`: the adapter's
    /// invokeCallbackFunction, constructCallbackFunction and
    /// callUserObjectOperation), and the invocations on the stack now.
    ///
    /// Script inside a callback runs with the algorithm that called it on the
    /// stack, so its bindings never return at depth zero and nothing the
    /// queue owes runs there - and most of a page's script runs inside
    /// callbacks. ONE thing may: the finalizer of an object that did not
    /// exist when the innermost callback began. Every DOM algorithm on the
    /// stack has been suspended in its call into script since before such an
    /// object was made, so none holds a pointer to it; a pointer some
    /// binding stored in a longer-lived structure since is the question it
    /// already is at depth zero. The adapter stamps the objects its
    /// script-called constructors make with the clock (`freshStamp`), any
    /// other object earns a stamp from its slab generation against the
    /// invocations' entries (`freshSerialOf`), and a stamp at or after the
    /// innermost callback's beginning is FRESH.
    pub const Callbacks = struct {
        /// The clock: the callback invocations that have begun. It stops at
        /// its last value rather than wrap, and nothing is stamped from then
        /// on (`freshStamp`) - an old stamp must never compare as new.
        serial: u32 = 0,
        /// The innermost invocation on the stack: the clock when it began,
        /// and `algorithm_depth` with it counted. 0 and 0: none.
        active: u32 = 0,
        depth: u32 = 0,
        /// The outermost invocation's clock: nothing stamped before it can
        /// be fresh until the stack is empty again. 0: none.
        outermost: u32 = 0,
        /// The newest stamp a fresh run left waiting for an outer callback
        /// (made inside the callbacks on the stack, before the innermost
        /// began); 0: none. `leaveCallback` owes a fresh run again when the
        /// callback script returns into is at or before it.
        waiting: u32 = 0,
        /// The fresh run `owed` is owed for what waits alone (`leaveCallback`),
        /// for the callback that script may be back in. Another that begins
        /// first made none of it, and takes the run back (`enterCallback`).
        owed_to_outer: bool = false,
        /// The innermost invocation's entry generation: its Browser slab's
        /// next generation when it began (SlabAllocator.generationNow, read
        /// by the adapter at the invocation). An object whose slab
        /// generation is at or above it was made inside that invocation,
        /// after every native frame below it was suspended - the fresh
        /// rule's test for trees (`runFreshTrees`). 0: none known, and
        /// nothing is fresh.
        entry_generation: u64 = 0,
        /// The slab `entry_generation` was read from: generations of two
        /// slabs do not compare, so an object another slab issued is OLD.
        entry_slab: ?*const SlabAllocator = null,
        /// The outermost invocation's entry (with `outermost`): an object
        /// made after it began but before the innermost did waits for the
        /// outer callback's script (`freshSerialOf`).
        outermost_entry: Entry = .{},
    };

    /// The invocation `enterCallback` found innermost, for `leaveCallback`.
    pub const OuterCallback = struct {
        active: u32,
        depth: u32,
        entry: Entry = .{},
    };

    /// Where a callback invocation began in its Browser's allocation order
    /// (`Callbacks.entry_generation`, `entry_slab`); the default knows
    /// nothing, and nothing is fresh against it.
    pub const Entry = struct {
        slab: ?*const SlabAllocator = null,
        generation: u64 = 0,
    };

    /// The byte an adapter's collector callback sets `Owed.finalizers_mask`
    /// in, valid while the queue lives. The adapter registers it with its
    /// engine while its agent lives and withdraws it at the agent's end.
    pub fn owedWord(self: *DeferredTeardown) *u8 {
        return @ptrCast(&self.owed);
    }

    /// A collection's end of marking predicted the tree of `root` dead
    /// (dom.dying_trees): kept, in Debug builds, until that collection's
    /// releases have run (`predictionsSettled`). Called inside the
    /// collection's pause; allocates from the queue's allocator, never the
    /// engine's heaps. Out of memory: the root is not kept, and the exact
    /// count misses it.
    pub fn notePredicted(self: *DeferredTeardown, root: PredictedRoot) void {
        if (!prediction_checks) return;
        self.predicted_roots.append(self.allocator, root) catch {};
    }

    /// The references of the wrappers a collection found dead are all
    /// released (ExternalMemory.settlePredictions): `put_back` bytes of what
    /// its end of marking predicted dead went back into the figure. In
    /// Debug builds each root kept by `notePredicted` is looked at: one
    /// that is still the same object, not being torn down and alive by the
    /// counts was predicted dead and lived.
    fn predictionsSettled(self: *DeferredTeardown, put_back: usize) void {
        self.books.put_back_bytes += put_back;
        if (!prediction_checks) return;
        const instance_lifecycle = @import("instance_lifecycle.zig");
        for (self.predicted_roots.items) |root| {
            if (SlabAllocator.generationOf(root.instance) != root.generation) continue;
            if (instance_lifecycle.isCleanupStarted(root.instance)) continue;
            if (root.lives(root.instance)) self.books.mispredicted += 1;
        }
        // A burst's capacity is not kept for the agent's life.
        if (self.predicted_roots.capacity > 4096) self.predicted_roots.clearAndFree(self.allocator) else self.predicted_roots.clearRetainingCapacity();
    }

    /// The agent's DOM memory is due to be reported (ExternalMemory, where
    /// its figure moves): the next safe point runs `report_steps`.
    pub fn oweReport(self: *DeferredTeardown) void {
        self.owed.report = true;
    }

    /// What `push` takes.
    pub const Request = struct {
        /// The object; its slab slot stays issued until `steps` frees it.
        instance: *Instance,
        /// Its slab generation when it was queued.
        generation: u64,
        /// Whose end must drain it (`drainOwner`) - a realm's - or null.
        owner: ?*const anyopaque,
        steps: *const Steps,
        /// The steps' own, BORROWED while queued.
        data: ?*anyopaque = null,
        /// The nodes it stands for (an estimate is fine), for the memory bound.
        weight: usize = 1,
        /// What the object's tree holds of a Browser's DOM memory, decided
        /// dead by this push (`Dying`); null: nothing of it is counted there.
        dying: ?Dying = null,
        /// Of a page that was left (`Steps.left`): the slab that the agent's other pages make their objects in, which paces its end
        /// (`leftDue`). Null: `left_least` a turn is what is due.
        beside: ?*const SlabAllocator = null,
        /// The lowest slab generation in the object's tree
        /// (dom.tree_teardown.Measure.min_generation): the tree was made
        /// after any callback that began at a lower generation, and may be
        /// freed at that callback's safe points (`runFreshTrees`). 0, the
        /// default, is unknown, and unknown is OLD.
        min_generation: u64 = 0,
    };

    /// The bytes a queued tree holds of a Browser's DOM memory, and that
    /// memory (the one its nodes were counted in, which outlives the queue's
    /// items: a BrowserScope's). The tree is decided dead where it is queued,
    /// so its bytes leave the figure the engine is told THERE
    /// (ExternalMemory.decideDead) and not when its slices free them: an
    /// engine sets its next collection threshold from what it believes is
    /// alive, and a tree that waits for its slices is not (lane dm1's design,
    /// tmp/plans/dom-memory-figure-design.md 3.1 and 3.2 A). From the push on
    /// the queue owns them: the frees its steps make pay them down
    /// (`runSteps`), and whatever is left when the item leaves the queue -
    /// its tree freed with less than was summed, held again, forgotten with
    /// its owner - goes back into the figure (`finish`).
    pub const Dying = struct {
        memory: *ExternalMemory,
        bytes: usize,
    };

    /// An item's place in its own teardown, kept by its steps between slices:
    /// the object the next slice resumes from, and its slab generation.
    pub const Position = struct {
        instance: ?*Instance = null,
        generation: u64 = 0,
    };

    pub const Item = struct {
        prev: ?*Item = null,
        next: ?*Item = null,
        instance: *Instance,
        generation: u64,
        owner: ?*const anyopaque,
        steps: *const Steps,
        data: ?*anyopaque,
        /// The nodes it stands for, as the memory bound counts them: the
        /// request's weight, clamped to what 32 bits hold (the bound itself
        /// is 100,000).
        weight: u32,
        /// The part of `weight` already taken off `pending`.
        accounted: u32 = 0,
        position: Position = .{},
        /// What is left, in the queue's DOM memory (`DeferredTeardown.memory`),
        /// of the bytes this item's push decided dead (`Dying`); 0: none.
        ///
        /// The item is 88 bytes, as it was before it carried this (two
        /// 32-bit counts where two words were; the memory is the queue's,
        /// not each item's). A script that drops elements one by one queues
        /// an item an element, up to 100,000 at once, so an item's size is
        /// paid 100,000 times: batch A's first form was 104 bytes
        /// (tests/runtime/dm2_dying_figure_test.zig pins the size).
        dying: usize = 0,
        /// The request's `min_generation` (0: OLD). 8 bytes more an item -
        /// 88 to 96, at most 800 KB at 100,000 queued items - for the fresh
        /// rule, which frees a long callback's own garbage inside it (lane
        /// mem1): the item had no padding to hold it.
        min_generation: u64 = 0,
    };

    /// Items one behind the other, the one that goes first at the head.
    pub const Row = struct {
        head: ?*Item = null,
        tail: ?*Item = null,
        count: usize = 0,

        fn append(self: *Row, item: *Item) void {
            item.prev = self.tail;
            item.next = null;
            if (self.tail) |tail| tail.next = item else self.head = item;
            self.tail = item;
            self.count += 1;
        }

        fn prepend(self: *Row, item: *Item) void {
            item.prev = null;
            item.next = self.head;
            if (self.head) |head| head.prev = item else self.tail = item;
            self.head = item;
            self.count += 1;
        }

        fn remove(self: *Row, item: *Item) void {
            if (item.prev) |prev| prev.next = item.next else self.head = item.next;
            if (item.next) |next| next.prev = item.prev else self.tail = item.prev;
            item.prev = null;
            item.next = null;
            self.count -= 1;
        }
    };

    /// How a slice of one item went.
    pub const Progress = struct {
        /// Nodes freed (or found already gone).
        freed: usize,
        /// The item is finished: freed, or no longer the queue's to free.
        done: bool,
        /// What that cost, in frees of a plain node (`chain_cost`); null: one a
        /// node.
        work: ?usize = null,
    };

    pub const Steps = struct {
        /// Free at most `budget` nodes of `item` (at least one unless done);
        /// re-check first that it is still the queue's to free.
        run: *const fn (item: *Item, budget: usize) Progress,
        /// Whether a small tree of these steps goes at the next return to script
        /// (`small_tree`): its nodes' frees cost what a plain node's does. Any other
        /// waits for its slices, as a large one.
        at_return: bool = true,
        /// Its items are of a page that was left (`DeferredTeardown.left`).
        left: bool = false,
    };

    pub fn init(allocator: std.mem.Allocator) DeferredTeardown {
        return .{ .allocator = allocator };
    }

    /// The queue is empty by now: its agent's end drained it.
    pub fn deinit(self: *DeferredTeardown) void {
        invariant.assert(self.isEmpty(), @src());
        invariant.assert(self.dead_objects.first == null, @src());
        if (prediction_checks) self.predicted_roots.deinit(self.allocator);
        // Whatever a release build still holds goes without its teardown:
        // its instances go with the runtime's pools.
        while (self.popFront(&self.items) orelse self.popFront(&self.left)) |item| self.allocator.destroy(item);
        self.freeKept();
    }

    pub fn isEmpty(self: *const DeferredTeardown) bool {
        return self.items.head == null and self.left.head == null;
    }

    /// Whether something waits that is not of a page that was left (`left`).
    pub fn ownWaits(self: *const DeferredTeardown) bool {
        return self.items.head != null;
    }

    /// Whether something of a page that was left waits (`left`).
    pub fn leftWaits(self: *const DeferredTeardown) bool {
        return self.left.head != null;
    }

    pub fn len(self: *const DeferredTeardown) usize {
        return self.items.count + self.left.count;
    }

    pub fn pendingNodes(self: *const DeferredTeardown) usize {
        return self.pending;
    }

    /// Queue `request`: false when the queue is closed or out of memory - the
    /// caller then tears the object down itself, as before there was a queue.
    pub fn push(self: *DeferredTeardown, request: Request) bool {
        if (self.closed) return false;
        const item = self.takeKept() orelse self.allocator.create(Item) catch return false;
        item.* = .{
            .instance = request.instance,
            .generation = request.generation,
            .owner = request.owner,
            .steps = request.steps,
            .data = request.data,
            .weight = std.math.cast(u32, request.weight) orelse std.math.maxInt(u32),
            .min_generation = request.min_generation,
        };
        if (request.steps.left) {
            // What the pages make is counted from the first on that waits.
            if (self.left.head == null or self.left_beside == null) if (request.beside) |slab| {
                self.left_beside = slab;
                self.left_since = slab.generationNow();
            };
            if (request.dying) |of| {
                if (self.memory == null) self.memory = of.memory;
                if (self.memory == of.memory) item.dying = of.memory.decideDead(of.bytes);
            }
            item.weight = 0;
            self.left.append(item);
            self.queued_total += 1;
            self.lookAgain();
            return true;
        }
        if (request.dying) |dying| {
            if (self.memory == null) self.memory = dying.memory;
            if (self.memory == dying.memory) item.dying = dying.memory.decideDead(dying.bytes);
        }
        self.pushBack(item);
        self.pending += item.weight;
        self.queued_total += 1;
        // The memory bounds: past one, the next safe points free down to it.
        if (self.isFresh(item)) self.fresh_scan_spent = false;
        if (self.overBound() or self.smallTreesWait()) self.oweRelief();
        return true;
    }

    /// `root`, a frame's, is on the agent's stack until `removeStackRoot`:
    /// pushed in front (frames nest), no allocation.
    pub fn pushStackRoot(self: *DeferredTeardown, root: *StackRoot) void {
        root.next = self.stack_roots;
        self.stack_roots = root;
    }

    /// `root` leaves the agent's stack, wherever it is in the list (frames
    /// end innermost first, but a dispatch's end is not the only way out).
    /// A root not in the list changes nothing.
    pub fn removeStackRoot(self: *DeferredTeardown, root: *StackRoot) void {
        var link: *?*StackRoot = &self.stack_roots;
        while (link.*) |current| : (link = &current.next) {
            if (current != root) continue;
            link.* = current.next;
            current.next = null;
            return;
        }
    }

    /// Every stack root's trace, with `tracer`: the engine's collector, in a
    /// full collection's atomic pause (V8: the anchors' registry's keep
    /// walk). Read-only: no allocation, no lock.
    pub fn traceStackRoots(self: *const DeferredTeardown, tracer: *@import("engine").Tracer) void {
        var at = self.stack_roots;
        while (at) |root| : (at = root.next) root.trace(root, tracer);
    }

    /// A DOM algorithm begins on the agent's stack: a binding entry (`algorithm_depth`).
    pub fn enterAlgorithm(self: *DeferredTeardown) void {
        self.algorithm_depth += 1;
        if (comptime builtin.is_test) self.probe.binding_entries += 1;
    }

    /// A binding returns to script: the outermost one runs what is owed;
    /// one that returns into a callback's own script - no binding between
    /// it and the callback invocation - runs the fresh finalizers, and
    /// nothing else. With nothing owed it is the one check it always was,
    /// and that check is all a binding's exit carries: inline, the rest out
    /// of line (`leaveOwing`). (Left to the optimizer, this was a call from
    /// every binding exit into a function that had `runOwed` inlined in it -
    /// and paid its prologue with nothing owed; measured, lane v8up b6c.)
    pub inline fn leaveAlgorithmToScript(self: *DeferredTeardown) void {
        self.algorithm_depth -|= 1;
        self.returnToScript();
    }

    /// A binding returns to script that entered no algorithm (the adapter's
    /// direct writers): the exit of any other, but for the depth, which is
    /// script's own already.
    pub inline fn returnToScript(self: *DeferredTeardown) void {
        if (self.owed.any() and !self.letsPass()) self.leaveOwing();
    }

    /// What a direct writer owes the custom elements that it changed.
    pub const Owing = union(enum) {
        /// The reaction to the change of one attribute, which the stack of
        /// these scopes has (dom.custom_elements.OwedChange).
        change: *@import("infra").ReactionScopes,
        /// The reactions in the queue of this scope, opened for the first of
        /// them.
        scope: @import("ce_reactions.zig").Scope,
    };

    /// A direct writer owes a reaction (HTML [CEReactions] step 3): its exit
    /// takes it.
    pub inline fn oweReaction(self: *DeferredTeardown, owing: Owing) void {
        invariant.assert(!self.owed.reaction, @src());
        self.reactions = owing;
        self.owed.reaction = true;
    }

    /// What `oweReaction` left, once; null for nothing.
    pub inline fn takeReaction(self: *DeferredTeardown) ?Owing {
        if (!self.owed.reaction) return null;
        self.owed.reaction = false;
        return self.reactions;
    }

    /// `returnToScript` with something owed.
    noinline fn leaveOwing(self: *DeferredTeardown) void {
        invariant.assert(!self.owed.reaction, @src());
        if (self.algorithm_depth == 0) {
            self.runOwed();
        } else if (self.algorithm_depth == self.callback.depth) {
            if (self.owed.fresh) self.runFresh();
            if (self.owed.relief) self.runFreshTrees();
            // After the frees: the figure the engine is told is what they
            // left.
            if (self.owed.report) {
                self.paceLeft();
                self.runReportInCallback();
            }
        }
    }

    /// Whether a binding that returned to script where it is now would run
    /// something owed (`leaveAlgorithmToScript`, which finds the depth as it
    /// is here): asked, once, by a call that is no bracket of its own, which
    /// then either leaves the return to one that is, or is itself the return
    /// this one passes.
    ///
    /// Never true for long: what is owed runs at the next bracketed return.
    /// Finalizers alone stay owed while more wait than one slice runs, and
    /// between two slices no return runs any (`finalizer_skip`): each lets
    /// that many pass, and this counts as one of them.
    pub inline fn owesHere(self: *DeferredTeardown) bool {
        return self.owed.any() and !self.letsPass() and self.runsHere();
    }

    /// Whether a return to script where it is now passes with nothing run, though something is owed: finalizers alone, which let a number of
    /// returns pass between two slices - this counts as one of them - or wait for another return than one here. What nearly always is, where a
    /// page makes objects and drops them: it asks here at each one, and by the way through all that could be owed it was 35 of the 2,000
    /// instructions of a walker in a timer's callback.
    pub fn letsPass(self: *DeferredTeardown) callconv(hot) bool {
        const owed = self.owed;
        if (!owed.finalizersAlone() or owed.reaction) return false;
        // What a callback's own return runs of them is `fresh`, and a return inside an algorithm none.
        const here = self.algorithm_depth == 0 or (owed.fresh and self.algorithm_depth == self.callback.depth);
        if (here and self.finalizer_skip == 0) return false;
        if (comptime builtin.mode == .debug) {
            const skip = self.finalizer_skip;
            defer self.finalizer_skip = skip;
            invariant.assert(!self.runsHere(), @src());
        }
        if (here and !(self.algorithm_depth == 0 and self.slicing)) self.finalizer_skip -= 1;
        return true;
    }

    /// Whether a member that opened a bracket (`enterAlgorithm`) runs now, and not script that it called.
    pub inline fn inBracket(self: *const DeferredTeardown) bool {
        return self.algorithm_depth > self.callback.depth;
    }

    /// What `leaveOwing` would do, asked.
    noinline fn runsHere(self: *DeferredTeardown) bool {
        const owed = self.owed;
        if (self.algorithm_depth == 0) {
            if (self.slicing) return false;
            if (owed.relief or owed.drain or owed.report or owed.whole) return true;
            if (!owed.finalizers) return false;
        } else {
            if (self.algorithm_depth != self.callback.depth) return false;
            if (owed.relief or owed.report) return true;
            if (!owed.fresh) return false;
        }
        // The pacing of `runFinalizers` and `runFresh`.
        if (self.finalizer_skip == 0 or owed.batch) return true;
        self.finalizer_skip -= 1;
        return false;
    }

    /// A callback returns to the native algorithm that invoked it: nothing
    /// runs here, whatever is owed.
    pub fn leaveAlgorithmToNative(self: *DeferredTeardown) void {
        self.algorithm_depth -|= 1;
    }

    /// A native algorithm calls script (`enterAlgorithm` for a callback invocation): the clock ticks, and this invocation is the innermost.
    /// In line, as `leaveCallback`: a dozen loads and stores beside each call of a listener.
    pub inline fn enterCallback(self: *DeferredTeardown, entry: Entry) OuterCallback {
        if (comptime builtin.is_test) if (self.probe.on_callback) |hook| hook.call(hook.context);
        self.algorithm_depth += 1;
        const outer: OuterCallback = .{
            .active = self.callback.active,
            .depth = self.callback.depth,
            .entry = .{ .slab = self.callback.entry_slab, .generation = self.callback.entry_generation },
        };
        self.callback.entry_generation = entry.generation;
        self.callback.entry_slab = entry.slab;
        if (outer.active == 0) self.callback.outermost_entry = entry;
        // No tree that waits has been made inside this callback, which only
        // begins: there is none to look for until one is queued (`push`).
        self.fresh_scan_spent = true;
        // Script is not back in the callback below: the native algorithm there
        // goes on with this one, and all that waits was made before it. Its
        // own look, for nothing, was one for each callback of a loop at
        // everything the loop's callbacks had dropped. `leaveCallback` owes it
        // again. What a collection found since the last look is looked at here
        // (`Owed.batch`).
        if (self.callback.owed_to_outer) {
            self.callback.owed_to_outer = false;
            if (!self.owed.batch) self.owed.fresh = false;
        }
        if (self.callback.serial != std.math.maxInt(u32)) self.callback.serial += 1;
        self.callback.active = self.callback.serial;
        self.callback.depth = self.algorithm_depth;
        if (outer.active == 0) self.callback.outermost = self.callback.active;
        return outer;
    }

    /// The callback returns to the native algorithm that invoked it
    /// (`leaveAlgorithmToNative`): nothing runs here. Script may be back in
    /// the callback below, where a finalizer that waited for it is fresh:
    /// the next binding exit there looks.
    pub inline fn leaveCallback(self: *DeferredTeardown, outer: OuterCallback) void {
        self.algorithm_depth -|= 1;
        self.callback.active = outer.active;
        self.callback.depth = outer.depth;
        // What the inner callback made was made inside this one too: a tree
        // fresh for it is fresh here (a lower entry generation, at or below).
        self.callback.entry_generation = outer.entry.generation;
        self.callback.entry_slab = outer.entry.slab;
        self.fresh_scan_spent = false;
        if (outer.active == 0) {
            // No callback is on the stack: what waited runs with everything
            // else, at depth zero or the pump.
            self.callback.outermost = 0;
            self.callback.waiting = 0;
            self.callback.owed_to_outer = false;
            self.callback.outermost_entry = .{};
        } else if (self.callback.waiting >= outer.active) {
            if (!self.owed.fresh) self.callback.owed_to_outer = true;
            self.owed.fresh = true;
        }
    }

    /// The stamp of an object a script-called constructor has just made
    /// (the adapter's constructor trampoline, once the instance it created
    /// is wrapped): the clock, inside a callback; 0 - never fresh - outside
    /// one, where depth zero finalizes, and once the clock has stopped.
    /// A callback that began while the constructor ran (one it invoked) has
    /// ended by now, so the clock is at or past the beginning of every
    /// callback still on the stack, and before that of any to come.
    pub inline fn freshStamp(self: *const DeferredTeardown) u32 {
        if (self.callback.active == 0 or self.callback.serial == std.math.maxInt(u32)) return 0;
        return self.callback.serial;
    }

    /// Whether a DOM algorithm is on the agent's stack.
    pub fn inAlgorithm(self: *const DeferredTeardown) bool {
        return self.algorithm_depth != 0;
    }

    /// Whether a dead tree may be freed here and now, by who would queue it:
    /// where the queue's own slices run (`runOwed`) - no DOM algorithm on the
    /// agent's stack, no slice under way, and the agent not ending.
    pub fn freesHere(self: *const DeferredTeardown) bool {
        return self.algorithm_depth == 0 and !self.slicing and !self.closed;
    }

    /// Take over the reference that a dead object's plain end gives up (VTable.ends_plainly), the last there is of its node:
    /// `endLastHolds` ends it with those of the other objects of the run, where a node with nothing more to end is freed as one
    /// that its dead wrapper alone held is (dom.refcount_teardown.releaseDead).
    ///
    /// An event keeps its target, and a collection finds the two dead together. The safe point after it lets go of the
    /// wrappers' references in one go and ends only as many events as it has time for, so what the rest have is theirs alone.
    /// Each such element was weighed, queued, looked for and freed by itself, and its storage went to the heap: 1,300 of the
    /// 8,200 instructions of an element made, sent an event and dropped (GitHub #947).
    ///
    /// False, and nothing taken, where no dead tree may be freed; and in a callback for a node it did not make, which waits as
    /// that node's wrapper's reference does (`madeInCallback`): the caller gives the reference back.
    pub inline fn takeLastHold(self: *DeferredTeardown, held: lifetime.DeadWrapper) bool {
        if (!self.freesHere() and !(self.freesInCallback() and self.madeInCallback(held.instance, held.generation))) return false;
        if (self.last_held == self.last_holds.len) self.endLastHolds();
        self.last_holds[self.last_held] = held;
        self.last_held += 1;
        return true;
    }

    /// End the references taken over: at the end of the run of plain ends that gave them up, before anything else runs.
    pub noinline fn endLastHolds(self: *DeferredTeardown) void {
        while (self.last_held != 0) {
            // Of a collection whose first dead have been let go of: what they leave joins what those left (`goes_on`), and more
            // may follow (`leaves_some`).
            const ended = lifetime.releaseDead(self.last_holds[0..self.last_held], &.{
                .queue = self,
                .in_callback = self.algorithm_depth != 0,
                .of = self.last_held,
                .goes_on = true,
                .leaves_some = true,
            });
            self.last_held -= @intCast(ended.count);
            if (self.last_held == 0) return;
            // As many trees went as may in one go inside a callback.
            if (ended.waits) continue;
            // One whose end does more than count goes by itself.
            self.last_held -= 1;
            lifetime.wrapperReleased(self.last_holds[self.last_held].target);
        }
    }

    /// `freesHere` for what was made inside the innermost callback on the stack (`madeInCallback`), alone: a binding returns into
    /// that callback's own script, where the queue frees such trees (`runFreshTrees`).
    pub fn freesInCallback(self: *const DeferredTeardown) bool {
        return self.algorithm_depth != 0 and self.algorithm_depth == self.callback.depth and !self.slicing and !self.closed;
    }

    /// The least generation of an object of `slab`'s that was made inside the innermost callback on the stack, after every native
    /// frame below it was suspended (`madeInCallback`); above any object's where that is not known.
    pub fn firstOfCallback(self: *const DeferredTeardown, slab: *const SlabAllocator) u64 {
        const callback = &self.callback;
        const known = callback.entry_generation != 0 and callback.active != 0 and callback.serial != std.math.maxInt(u32) and slab == callback.entry_slab;
        return if (known) callback.entry_generation else std.math.maxInt(u64);
    }

    /// Whether `instance`, whose generation is `generation`, was made inside the innermost callback on the stack, after every
    /// native frame below it was suspended: when `freshSerialOf` answers that callback's serial.
    pub inline fn madeInCallback(self: *const DeferredTeardown, instance: *const Instance, generation: u64) bool {
        // The first question answers for an instance that was freed too: its generation is `dead_generation`, the least.
        return generation >= self.callback.entry_generation and self.madeSince(instance) != null;
    }

    /// `madeInCallback` for the objects of one Browser, of which `instance` is or was one: the least generation that one of them has
    /// that was made there; null: none was.
    pub inline fn madeSince(self: *const DeferredTeardown, instance: *const Instance) ?u64 {
        const callback = &self.callback;
        if (callback.entry_generation == 0 or callback.active == 0 or callback.serial == std.math.maxInt(u32)) return null;
        return if (SlabAllocator.ownerOf(instance) == callback.entry_slab) callback.entry_generation else null;
    }

    /// A full collection asked for while a DOM algorithm is on the agent's
    /// stack (engine.requestGarbageCollection - TestUtils.gc() is itself a
    /// binding entry - or a critical memory-pressure notice): the caller
    /// collected and ran nothing of what it found dead, and everything it
    /// would have run before returning at depth zero is owed to the
    /// outermost binding exit instead - every finalizer that waits
    /// (`Owed.whole`), then every queued tree (`Owed.drain`). A frame below
    /// - the binding whose conversion ran the script that asked - may hold
    /// an object the collection found dead (GitHub #505). False at depth
    /// zero: the caller runs them itself, before it returns.
    pub fn oweRequestedCollection(self: *DeferredTeardown) bool {
        if (self.algorithm_depth == 0) return false;
        self.owed.whole = true;
        self.owed.drain = true;
        return true;
    }

    /// What is owed, at a safe point (depth zero, back in script).
    fn runOwed(self: *DeferredTeardown) void {
        if (self.slicing) return;
        // The collector's finalizers first: what they let go of - a tree's
        // last reference, an object's native state - is what the frees below
        // free and what the report tells the engine about.
        if (self.owed.finalizers or self.owed.whole) self.runFinalizers();
        const owed = self.owed;
        // Finalizers that still wait stay owed - a requested collection's
        // whole drain too - and so does a batch a collection queued while
        // they ran.
        self.owed = .{ .finalizers = owed.finalizers, .fresh = owed.fresh, .batch = owed.batch, .whole = owed.whole };
        if (owed.drain) {
            self.drainAll();
        } else if (owed.relief) {
            // Past high_water, down to it at once (a tree weighs up to the
            // bound); past the byte bound, a slice a safe point.
            if (self.pending > high_water) {
                _ = self.runSlice(self.pending - high_water + slice_budget);
            } else if (self.overDyingBound()) {
                _ = self.runSlice(slice_budget);
            }
            // None among the newest: they are looked for again once another
            // tree is queued (`push`).
            if (self.smallTreesWait() and self.runNewest(.any, .small, small_slice) != 0 and self.smallTreesWait()) self.owed.relief = true;
            // Still past one: the next safe point frees another slice.
            if (self.overBound()) self.owed.relief = true;
        }
        // After the frees: the figure the engine is told is what they left.
        if (owed.report) {
            self.paceLeft();
            if (self.report_steps) |steps| steps.run(steps.data);
        }
    }

    /// The safe point for the finalizers of the wrappers the engine's
    /// collector found dead (`Owed.finalizers`, `finalizer_steps`): a script
    /// that makes and drops objects in one task reaches no other - the
    /// engine's collector may not run them (V8 15.7 runs its weak callbacks
    /// under DisallowJSObjectModification), and the event loop's pump is a task
    /// away, each dead wrapper keeping its native state until then. Blink
    /// releases a dead wrappable's native state the same way, inside the
    /// running script: a wrappable is a cppgc object (blink ScriptWrappable :
    /// v8::Object::Wrappable : cppgc::GarbageCollected), its destructor is
    /// its finalizer, and cppgc sweeps lazily on allocation ("Lazily sweep
    /// pages of this heap", V8 15.7.112.43 src/heap/cppgc-internal/
    /// object-allocator.cc ObjectAllocator::TryRefillLinearAllocationBuffer
    /// -> Sweeper::SweepForAllocationIfRunning -> HeapObjectHeader::Finalize).
    ///
    /// Only here: at depth zero, from the outermost binding exit - no DOM
    /// algorithm is below a finalizer it runs.
    ///
    /// A slice at a time (lane finpace1): while its pacing gap runs, the
    /// exit lets them pass (`finalizer_skip`) unless a collection queued
    /// more since (`Owed.batch`).
    fn runFinalizers(self: *DeferredTeardown) void {
        invariant.assert(self.algorithm_depth == 0, @src());
        // A collection asked for inside a DOM algorithm (`Owed.whole`): every
        // finalizer that waits, whatever the pacing - its caller would have
        // run them all before returning at depth zero. Still owed whole when
        // the adapter could not run them here (an exception pending, a
        // finalizer on the stack).
        if (self.owed.whole) {
            self.owed.whole = false;
            if (self.finalizer_steps) |steps| if (steps.run_all) |run_all| {
                self.owed.finalizers = false;
                self.owed.batch = false;
                self.finalizer_skip = 0;
                if (!run_all(steps.data)) {
                    self.owed.finalizers = true;
                    self.owed.whole = true;
                }
                return;
            };
            if (!self.owed.finalizers) return;
        }
        if (self.finalizer_skip != 0 and !self.owed.batch) {
            self.finalizer_skip -= 1;
            return;
        }
        self.owed.finalizers = false;
        self.owed.batch = false;
        const steps = self.finalizer_steps orelse return;
        const ran = steps.run(steps.data);
        self.finalizer_skip = ran.skip;
        if (!ran.done) self.owed.finalizers = true;
    }

    /// Whether the agent's adapter holds finalizers its collector queued
    /// that no safe point has run yet (`Owed.finalizers`): the event loop
    /// keeps turning - it runs a slice a turn - instead of waiting.
    pub fn finalizersWaiting(self: *const DeferredTeardown) bool {
        return self.owed.finalizers;
    }

    /// The safe point INSIDE A CALLBACK: a binding returned into the script
    /// of the innermost callback invocation, with no other DOM algorithm
    /// between the two (a binding whose conversion ran that script would be
    /// one, and then nothing runs). Only the fresh finalizers run
    /// (`Callbacks`), with the CLEARED ones - those a collection queued
    /// before the agent last passed a depth-zero safe point, which the
    /// adapter tells apart (V8: v8_wrapper.cpp `IsolateData::cleared_epoch`,
    /// lane finpile1); the rest of what the queue owes - every other
    /// finalizer, the trees, the relief, the report - waits for depth zero.
    fn runFresh(self: *DeferredTeardown) void {
        invariant.assert(self.algorithm_depth != 0 and self.algorithm_depth == self.callback.depth, @src());
        // The pacing of `runFinalizers` holds here too.
        if (self.finalizer_skip != 0 and !self.owed.batch) {
            self.finalizer_skip -= 1;
            return;
        }
        self.owed.fresh = false;
        self.owed.batch = false;
        self.callback.owed_to_outer = false;
        const steps = self.finalizer_steps orelse return;
        const result = steps.run_fresh(steps.data, self, self.callback.active, self.callback.outermost);
        self.finalizer_skip = result.skip;
        // Not here (as `runFinalizers`): nothing was looked at, and the next
        // exit of this callback looks again.
        if (result.done) self.callback.waiting = result.waiting else self.owed.fresh = true;
        if (result.more) self.owed.fresh = true;
    }

    /// THE REPORT INSIDE A CALLBACK (lane mem1): a binding returned into the
    /// innermost callback's own script and the agent's DOM memory moved a
    /// report step since the engine was last told. Told here - the engine
    /// may collect, as an allocation here could make it - and nothing else
    /// runs for it: the adapter's step drains nothing (ReportSteps.
    /// run_in_callback), and what a collection found dead is the fresh
    /// steps' at the next return. Owed still when the step could not report.
    fn runReportInCallback(self: *DeferredTeardown) void {
        invariant.assert(self.algorithm_depth != 0 and self.algorithm_depth == self.callback.depth, @src());
        const steps = self.report_steps orelse return;
        const run = steps.run_in_callback orelse return;
        // Reported (the figure's `markReported` also ends what was owed), or
        // nothing due any more: not owed. Refused here: owed still.
        if (run(steps.data)) self.owed.report = false;
    }

    /// The next binding exit lets go of another step of what the agent's
    /// collections found dead (`FinalizerSteps.owe_releases`): the page used
    /// up the storage the last one left, or made as much again.
    pub fn oweReleases(self: *DeferredTeardown) void {
        const steps = self.finalizer_steps orelse return;
        if (steps.owe_releases) |owe| owe(steps.data);
    }

    /// More bytes of small dead trees wait than `small_floor`.
    fn smallTreesWait(self: *const DeferredTeardown) bool {
        return self.small_waiting > small_floor;
    }

    /// Whether what is left of `item`'s tree is a small one: measured, at most
    /// `small_tree`, and cheap to free (`Steps.at_return`).
    fn isSmall(item: *const Item) bool {
        return item.dying != 0 and item.dying <= small_tree and item.steps.at_return;
    }

    /// Past a memory bound: `high_water` queued nodes, or the byte bound.
    fn overBound(self: *const DeferredTeardown) bool {
        return self.pending > high_water or self.overDyingBound();
    }

    /// Past the byte bound (`dying_floor`): more of the agent's DOM memory
    /// decided dead and not yet freed than `max(dying_floor, live)`. Not what
    /// a collection predicted dead, which no item here is for yet.
    fn overDyingBound(self: *const DeferredTeardown) bool {
        const memory = self.memory orelse return false;
        return memory.dying - memory.predicted > @max(dying_floor, memory.live);
    }

    /// Whether `item`'s whole tree was made inside the innermost callback on
    /// the stack: its lowest slab generation at or above that callback's
    /// entry generation. The ALLOWLIST: an item whose tree no walk vouched
    /// for (`min_generation` 0), and every item while no callback - or no
    /// entry generation - is known, is OLD.
    pub fn isFresh(self: *const DeferredTeardown, item: *const Item) bool {
        const entry = self.callback.entry_generation;
        const slab = self.callback.entry_slab orelse return false;
        if (self.callback.active == 0 or entry == 0) return false;
        if (item.min_generation == 0 or item.min_generation < entry) return false;
        // Issued by the slab the entry was read from (its address says).
        return SlabAllocator.ownerOf(item.instance) == slab;
    }

    /// The callback clock's stamp an object deserves by the fresh rule,
    /// whatever made it (lane mem1, follow-up A): `slab` issued it at
    /// `generation`. The innermost invocation's serial when that generation
    /// is at or above the invocation's entry - made inside it, after every
    /// native frame below it was suspended, so its finalizer may run at a
    /// binding's return into that callback's script; the OUTERMOST
    /// invocation's when it was made after the outermost began but before
    /// the innermost did - it waits, at least until script is back in the
    /// outermost callback (conservative: the invocations between keep no
    /// entry here, so one made inside a middle callback is not owed a look
    /// when an inner one returns into it; it runs when a later first pass
    /// owes one, or back in the outermost); 0 - never fresh, depth zero
    /// finalizes it - otherwise: made before every callback on the stack,
    /// generation unknown (`dead_generation`), another slab's (generations
    /// of two slabs do not compare), no callback on the stack, or once the
    /// clock has stopped (`freshStamp`: the invocations then share its last
    /// value, and an outermost serial would compare as innermost). The
    /// ALLOWLIST: fresh is proven by the two numbers, never assumed.
    ///
    /// The constructor stamp (`freshStamp`) knew only the objects a
    /// script-called constructor made; a factory method's (createRange)
    /// and the DOM's own (the Ranges and InputEvents editing makes) were
    /// never fresh and waited for depth zero - 56,000 Ranges after 8,000
    /// delete-joins in one timer callback. What a fresh finalizer releases
    /// is no wider for it: a `new Range()` was already fresh, and released
    /// its references to old nodes at the callback's binding exit.
    pub fn freshSerialOf(self: *const DeferredTeardown, slab: *const SlabAllocator, generation: u64) u32 {
        if (self.callback.active == 0 or self.callback.serial == std.math.maxInt(u32)) return 0;
        if (generation == SlabAllocator.dead_generation) return 0;
        if (self.callback.entry_slab == slab and self.callback.entry_generation != 0 and generation >= self.callback.entry_generation) return self.callback.active;
        const outermost = self.callback.outermost_entry;
        if (outermost.slab == slab and outermost.generation != 0 and generation >= outermost.generation) return self.callback.outermost;
        return 0;
    }

    /// THE SAFE POINT INSIDE A CALLBACK, for trees (lane mem1, follow-up
    /// A): a binding returned into the innermost callback's own script and
    /// a memory bound is passed. The frames below that callback - the
    /// native algorithm that invoked it, and everything under that - were
    /// suspended when it began, before any object made inside it existed,
    /// so none of them holds such an object: the argument by which the
    /// queue already runs that callback's FRESH finalizers here
    /// (`runFresh`). A garbage tree every node of which was made inside the
    /// callback (`isFresh`) is therefore freed here, a slice at a time -
    /// newest first, at most `fresh_scan_budget` items looked at per safe
    /// point - and every other item waits for depth zero or the event loop,
    /// as before. A pointer some binding stored in a longer-lived structure
    /// is the question it already is at depth zero. What the frees here let
    /// go of is queued, never freed inline (a teardown during this slice
    /// pushes; the slice does not chase it).
    fn runFreshTrees(self: *DeferredTeardown) void {
        if (self.slicing) return;
        invariant.assert(self.algorithm_depth != 0 and self.algorithm_depth == self.callback.depth, @src());
        if (!self.overBound() and !self.smallTreesWait()) {
            self.owed.relief = false;
            return;
        }
        if (self.fresh_scan_spent) return;
        var freed: usize = 0;
        if (self.overBound()) freed += self.runNewest(.fresh, .any, slice_budget);
        if (self.smallTreesWait()) freed += self.runNewest(.fresh, .small, small_slice);
        if (freed == 0) self.fresh_scan_spent = true;
        self.freed_in_callbacks += freed;
        if (!self.overBound() and !self.smallTreesWait()) self.owed.relief = false;
    }

    /// One slice, the newest item first of those that may go: `may` says of
    /// which age, `size` whether a small tree alone (`isSmall`). Looked for among
    /// the `fresh_scan_budget` newest. `budget` is in nodes, or, of small trees, in
    /// work (`small_slice`). The nodes freed.
    fn runNewest(self: *DeferredTeardown, comptime may: enum { any, fresh }, comptime size: enum { any, small }, budget: usize) usize {
        self.slicing = true;
        defer self.slicing = false;
        var freed: usize = 0;
        var spent: usize = 0;
        while (spent < budget) {
            // Looking again from the tail each time: a teardown may unlink or
            // free any item, so no pointer is kept across one.
            var at = self.items.tail;
            var looked: usize = 0;
            const item = while (at) |item| : (at = item.prev) {
                if (comptime builtin.is_test and may == .fresh) self.probe.fresh_looks += 1;
                if ((size == .any or isSmall(item)) and (may == .any or self.isFresh(item))) break item;
                looked += 1;
                if (looked == fresh_scan_budget) return freed;
            } else return freed;
            self.unlink(item);
            const left = budget - spent;
            // Of a small tree as many nodes as fit whichever way each is freed, a
            // few at the least; what plain ones left over goes to the next round.
            const progress = self.runSteps(item, if (size == .small) @max(left / chain_cost, 32) else left);
            self.account(item, progress.freed);
            freed += @max(progress.freed, 1);
            spent += @max(if (size == .small) progress.work orelse progress.freed else progress.freed, 1);
            if (progress.done) self.finish(item) else self.pushBack(item);
        }
        return freed;
    }

    /// One slice: items in the order they were queued, until `budget` nodes
    /// are freed or the queue is empty. An item left unfinished stays first.
    /// Returns the nodes freed.
    pub fn runSlice(self: *DeferredTeardown, budget: usize) usize {
        const was_slicing = self.slicing;
        self.slicing = true;
        defer self.slicing = was_slicing;
        var freed: usize = 0;
        while (freed < budget) {
            const item = self.popFront(&self.items) orelse break;
            const progress = self.runSteps(item, budget - freed);
            self.account(item, progress.freed);
            // An item that freed nothing and is not done would hold the
            // queue: count it as one, so the slice still ends.
            freed += @max(progress.freed, 1);
            if (progress.done) self.finish(item) else self.pushFront(item);
        }
        if (self.owed.relief and !self.overBound() and !self.smallTreesWait()) self.owed.relief = false;
        return freed;
    }

    /// A slice of the pages that were left, the oldest page first: at most `budget` nodes. How many went; 0 where none waits.
    ///
    /// Any safe point may run it, inside a callback too: such a tree was decided dead with nothing but the event loop on the
    /// stack, and its realm had gone, so no frame that began since has a node of it in its hand.
    pub fn runLeft(self: *DeferredTeardown, budget: usize) usize {
        if (self.slicing) return 0;
        self.slicing = true;
        defer self.slicing = false;
        var freed: usize = 0;
        while (freed < budget) {
            const item = self.popFront(&self.left) orelse break;
            const before = if (self.memory) |memory| memory.live else 0;
            const progress = self.runSteps(item, budget - freed);
            self.freed_total += progress.freed;
            freed += @max(progress.freed, 1);
            if (progress.done) self.finish(item) else self.left.prepend(item);
            if (self.memory) |memory| memory.leftWent(before);
        }
        return freed;
    }

    /// All that is left of the pages that were left, now: somebody asked for a collection, and may ask next what is there still.
    pub fn drainLeft(self: *DeferredTeardown) void {
        while (self.left.head != null) if (self.runLeft(std.math.maxInt(usize)) == 0) return;
    }

    /// One call is about to make about `nodes` nodes, a whole page of them perhaps: as many of the pages that were left go before it.
    /// Behind the call it would be too late, for the two would have been there together. Inside a DOM algorithm too, as `runLeft` may.
    pub fn makeRoom(self: *DeferredTeardown, nodes: usize) void {
        if (self.left.head != null) _ = self.runLeft(@max(nodes, self.leftDue(.a_return)));
    }

    /// What is due of the pages that were left where the script of another one goes on, which has made so much that the engine is told:
    /// a page that is made in one task is not held beside the one before it.
    fn paceLeft(self: *DeferredTeardown) void {
        if (self.left.head == null) return;
        _ = self.runLeft(self.leftDue(.a_return));
        self.lookAgain();
    }

    /// While something of a page that was left waits, `paceLeft` comes again when the pages have made a report step more, though it be of nodes that
    /// the engine is not told of yet (ExternalMemory.made).
    fn lookAgain(self: *DeferredTeardown) void {
        const memory = self.memory orelse return;
        memory.looks_at = if (self.left.head != null) @min(memory.made +| ExternalMemory.report_step, ExternalMemory.untold_most) else ExternalMemory.untold_most;
    }

    /// How many nodes of the pages that were left are due, whoever waits: `left_pace` for each object that the pages made since
    /// the last look, and `left_least` at the least where an event loop looks (`at_turn`). So the page that was left and the one
    /// that a tab makes are together never much more than the larger of the two, however fast a client goes from one to the next.
    pub fn leftDue(self: *DeferredTeardown, at: enum { a_turn, a_return }) usize {
        if (self.left.head == null) return 0;
        const due: u64 = if (self.left_beside) |slab| made: {
            const now = slab.generationNow();
            defer self.left_since = now;
            break :made (now -| self.left_since) *| left_pace;
        } else 0;
        return @max(std.math.cast(usize, due) orelse std.math.maxInt(usize), if (at == .a_turn) left_least else 0);
    }

    /// `owner`'s end - its realm's: every item of it, in full, now. Items a
    /// teardown queues meanwhile for the same owner go too.
    pub fn drainOwner(self: *DeferredTeardown, owner: *const anyopaque) void {
        self.drainMatching(owner, false);
    }

    /// The agent's end, a full collection, the host short of memory: every
    /// item, in full, now.
    pub fn drainAll(self: *DeferredTeardown) void {
        self.drainMatching(null, true);
        self.freeKept();
        self.owed.relief = false;
        self.owed.drain = false;
    }

    /// `owner` ends without teardowns (its objects go with the pools): forget
    /// its items.
    pub fn dropOwner(self: *DeferredTeardown, owner: *const anyopaque) void {
        for ([_]?*Item{ self.items.head, self.left.head }) |head| {
            var at = head;
            while (at) |item| {
                at = item.next;
                if (item.owner != @as(?*const anyopaque, owner)) continue;
                self.unlink(item);
                self.finish(item);
            }
        }
    }

    /// The agent is ending: nothing is queued from here on.
    pub fn close(self: *DeferredTeardown) void {
        self.closed = true;
    }

    /// What waits is over a bound: the next safe points free down to it.
    /// Where all of it is owed to depth zero (`Owed.drain`) that is enough
    /// there - but a callback, which may go on for long before then, has what
    /// it made itself freed as it goes all the same (GitHub #2625).
    fn oweRelief(self: *DeferredTeardown) void {
        if (!self.owed.drain or self.callback.active != 0) self.owed.relief = true;
    }

    /// The memory bound, at a safe point that just queued `added` nodes: under
    /// `high_water`, nothing; over it, free `added` nodes and a slice more -
    /// inline, as before there was a queue - so the queue shrinks instead of
    /// growing. A no-op inside a slice, which returns soon.
    pub fn relieve(self: *DeferredTeardown, added: usize) void {
        if (self.slicing or self.pending <= high_water) return;
        // A DOM algorithm on the stack: owed to its outermost exit.
        if (self.algorithm_depth != 0) {
            self.oweRelief();
            return;
        }
        _ = self.runSlice(added +| slice_budget);
    }

    fn drainMatching(self: *DeferredTeardown, owner: ?*const anyopaque, all: bool) void {
        const was_slicing = self.slicing;
        self.slicing = true;
        defer self.slicing = was_slicing;
        while (true) {
            // Take the matching items out first: a teardown may end another
            // realm, whose drain must not meet the items in hand.
            var taken: ?*Item = null;
            for ([_]?*Item{ self.left.head, self.items.head }) |head| {
                var at = head;
                while (at) |item| {
                    at = item.next;
                    if (!all and item.owner != owner) continue;
                    self.unlink(item);
                    item.next = taken;
                    taken = item;
                }
            }
            if (taken == null) return;
            // `taken` is in reverse; run in queue order.
            var ordered: ?*Item = null;
            while (taken) |item| {
                taken = item.next;
                item.next = ordered;
                ordered = item;
            }
            while (ordered) |item| {
                ordered = item.next;
                item.next = null;
                while (true) {
                    const progress = self.runSteps(item, std.math.maxInt(usize));
                    self.account(item, progress.freed);
                    if (progress.done) break;
                }
                self.finish(item);
            }
        }
    }

    fn account(self: *DeferredTeardown, item: *Item, freed: usize) void {
        self.freed_total += freed;
        const take: u32 = @intCast(@min(freed, item.weight - item.accounted));
        item.accounted += take;
        self.pending -|= take;
    }

    /// The item is done: what is left of its weight comes off `pending`,
    /// and what is left of its dying bytes goes back into its DOM memory's
    /// figure - they are not dying any more, whichever way the item ended:
    /// its tree was freed and held less than was summed, it is held again
    /// (a resurrection), or it goes with its owner's pools, whose frees are
    /// not this item's.
    fn finish(self: *DeferredTeardown, item: *Item) void {
        self.pending -|= item.weight - item.accounted;
        if (item.dying != 0) if (self.memory) |memory| memory.rescue(item.dying);
        self.keep(item);
    }

    /// `item` is out of the queue, and out of every hand: it waits for the next
    /// dead tree, all zero but its link - or goes back to the allocator, with
    /// `slice_budget` waiting already.
    ///
    /// Every tree that dies queues an item, so a script that replaces a text
    /// in a loop made and freed one a write, and the heap's quarantine held
    /// each (lane parse2, GitHub #735: about 700 of a textContent write's
    /// 13,700 instructions). The quarantine is for a block some stale pointer
    /// may name; an item is named by the queue alone.
    ///
    /// The bound is what one slice finishes (48 KB): a task past the byte
    /// bound frees a slice of one-node trees at a safe point, and its next
    /// writes queue as many. The host short of memory gets them back
    /// (`drainAll`).
    fn keep(self: *DeferredTeardown, item: *Item) void {
        if (self.kept_count == slice_budget) return self.allocator.destroy(item);
        @memset(std.mem.asBytes(item), 0);
        item.next = self.kept;
        self.kept = item;
        self.kept_count += 1;
    }

    /// The finished items that wait: `gc_bench` prints them, so that none is
    /// read as a leak, nor a leaked item as one of them.
    pub fn keptItems(self: *const DeferredTeardown) usize {
        return self.kept_count;
    }

    fn takeKept(self: *DeferredTeardown) ?*Item {
        const item = self.kept orelse return null;
        self.kept = item.next;
        self.kept_count -= 1;
        return item;
    }

    fn freeKept(self: *DeferredTeardown) void {
        while (self.takeKept()) |item| self.allocator.destroy(item);
    }

    /// One run of `item`'s steps. While they run, what they free of the
    /// item's DOM memory pays the item's dying bytes down first
    /// (ExternalMemory.beginTeardown): those bytes left the figure when the
    /// item was queued, and a free must not take them out of it twice. A
    /// teardown that runs another item's steps (a realm that ends inside it
    /// drains its own) nests: each run pays its own item - nothing, for an
    /// item whose push decided no bytes dead - and the outer one's rest is
    /// put back when the inner returns.
    fn runSteps(self: *DeferredTeardown, item: *Item, budget: usize) Progress {
        const memory = self.memory orelse return item.steps.run(item, budget);
        const outer = memory.beginTeardown(item.dying);
        const progress = item.steps.run(item, budget);
        item.dying = memory.endTeardown(outer);
        return progress;
    }

    /// The object queued as `instance` at `generation` with `steps` is held
    /// again before its teardown (a resurrection, dom.refcount_teardown.
    /// resurrect): its item, if one waits, leaves the queue now - its weight
    /// comes off the memory bound and its dying bytes go back into the
    /// figure at once, so a tree that is queued again later is counted
    /// once. Whether one was found: the item a slice has in hand is not in
    /// the queue, and that slice's own re-check drops it. A walk of the
    /// queue, for a path that is an anomaly (a holder the counts did not
    /// see).
    pub fn withdraw(self: *DeferredTeardown, instance: *const Instance, generation: u64, steps: *const Steps) bool {
        for ([_]?*Item{ self.items.head, self.left.head }) |head| {
            var at = head;
            while (at) |item| : (at = item.next) {
                if (item.instance != instance or item.generation != generation or item.steps.run != steps.run) continue;
                self.unlink(item);
                self.finish(item);
                return true;
            }
        }
        return false;
    }

    fn pushBack(self: *DeferredTeardown, item: *Item) void {
        self.items.append(item);
        if (isSmall(item)) self.small_waiting += item.dying;
    }

    fn pushFront(self: *DeferredTeardown, item: *Item) void {
        self.items.prepend(item);
        if (isSmall(item)) self.small_waiting += item.dying;
    }

    fn popFront(self: *DeferredTeardown, row: *Row) ?*Item {
        const item = row.head orelse return null;
        self.unlink(item);
        return item;
    }

    fn unlink(self: *DeferredTeardown, item: *Item) void {
        if (item.steps.left) return self.left.remove(item);
        self.items.remove(item);
        // An item's bytes change in a slice alone, which has it in hand.
        if (isSmall(item)) self.small_waiting -= item.dying;
    }
};

/// Native memory that a host's objects keep alive beside an agent's engine
/// heap, which the engine's collector cannot see: a Browser's DOM - every
/// node's slab slot, state block and NodeBase (runtime.BrowserScope.
/// dom_memory, counted by dom.instance_bridge as nodes are made and freed),
/// its rare data, its text in a block of its own and its attribute values'
/// records (`blockBytes`).
///
/// The engine collects when ITS heap grows. A wrapper is a few dozen bytes
/// of it and keeps a whole native tree alive (a dropped cloneNode(true) of
/// 840 nodes is ~2.5 MB native and 200 bytes of engine heap), so a script
/// that makes and drops trees ran no collection at all and kept every one
/// (lane perf1: 650 clones, 548,150 nodes, 1.7 GB). The host keeps `live`;
/// the agent's adapter tells its collector how it changed
/// (engine.AgentOptions.external_memory) at its safe points, in steps of
/// `report_step`. Blink did the same before its DOM moved into the
/// collector's heap: V8GCController::reportDOMMemoryUsageToV8 passed the
/// change of the DOM partition's size to Isolate::
/// AdjustAmountOfExternalAllocatedMemory after every task (Chromium 45,
/// Source/bindings/core/v8/V8GCController.cpp); since its unified heap V8
/// counts the DOM's bytes itself (CppHeap's allocated size, against V8's
/// global limit).
///
/// One per Browser, written and read only on its window agent's thread: a
/// node is made and freed on the thread of its window agent (workers have no
/// nodes), and only the window agent is given it. Debug builds check the
/// thread once an agent has claimed it (`claim`).
pub const ExternalMemory = struct {
    /// Bytes alive now: everything counted and not yet freed (`held`) less
    /// the trees decided dead (`dying`). THE FIGURE: what the agent's
    /// adapter tells its engine.
    live: usize = 0,
    /// Of `live`, the bytes of the nodes script made one by one since the
    /// last collection, each with its wrapper (`addMade`, `youngFromHere`), as
    /// many as are still there: what waits to be told (`told`). Never more
    /// than `live`.
    ///
    /// Why they wait (GitHub #837). A wrapper made at once with its node is
    /// young, and the next young collection frees both when script dropped
    /// them. An engine leaves its own young objects out of the figure its
    /// full collections go by - V8's limit after one is what lives, 8 MB, and
    /// the young generation's capacity (15.7.112.43 src/heap/
    /// heap-controller.cc:196-207) - but cannot see that the bytes behind
    /// them are as young. Told of each as it was made, V8 had 9.4 MB from the
    /// 65,000 divs of one young round, and 2 MB of new wrapper anchors beside
    /// them, before the young collection came: it reached the limit, began to
    /// mark, made that collection a full one, and set the same limit again.
    /// So from its first full collection on a page that made and dropped
    /// elements had no young collections, and each element cost 2,114
    /// instructions instead of 1,480. (Blink's nodes are on V8's own C++ heap,
    /// counted as they are made and freed by full collections alone: Chrome
    /// 160 runs one of those for four young ones in that loop.)
    made: usize = 0,
    /// How much `made` may be until it is looked at: `untold_most`, past which the engine is told as ever, or less while a page that was left waits on
    /// the agent's queue, which goes in step with what is made whether that is told or not (DeferredTeardown.paceLeft; GitHub #2121).
    looks_at: usize = untold_most,
    /// Of what is counted and not yet freed, the bytes of the trees decided
    /// dead: queued on the agent's deferred teardown queue, where each
    /// waits for its slices (DeferredTeardown.Dying). They leave `live` at
    /// the queueing and come off here as the tree's nodes are freed - or go
    /// back into `live` when the tree is held again. A counter that fell
    /// only at the free told the engine the dead were alive, and V8 set
    /// each next limit from it: 11.7 -> 54.8 -> 104.8 -> 162.1 -> 206.9 MB
    /// over four collections with 23 to 39 MB alive (lane dm1,
    /// tmp/plans/dom-memory-figure-design.md 0). Both browsers give their
    /// collector survivors only: Blink's nodes are on V8's C++ heap, whose
    /// MARKED bytes V8 reads (Chromium 157.0.8103.50 core/dom/node.h:165;
    /// V8 15.7.112.43 src/heap/cppgc-js/cpp-heap.cc:1016), and a full
    /// collection of JavaScriptCore zeroes its extra-memory sum and adds
    /// only what each visited wrapper keeps (WebKit 621b33b3b71
    /// Source/JavaScriptCore/heap/Heap.cpp:1811-1817, :2254-2270).
    dying: usize = 0,
    /// Of `dying`, the bytes of the trees a full collection's end of marking
    /// PREDICTED dead (`predictDead`), which no queueing has taken yet: the
    /// collector found their wrappers dead, and those wrappers' references
    /// are released at the agent's next safe point, where the counts queue
    /// each tree (`decideDead` takes its bytes from here first, so a tree
    /// is never taken out of the figure twice). What is left when those
    /// releases have all run was predicted dead and lived: it goes back
    /// into the figure (`settlePredictions`). The pool is bytes, not trees:
    /// `dying` is always the queued items' shares plus this.
    ///
    /// Why predict at all: the engine computes its next threshold when the
    /// collection ends, before any release runs - and a threshold computed
    /// with this collection's dead in it ratchets (V8's limits on the
    /// parser page: 105.7 MB after the first collection with 47 MB alive;
    /// lane dm1, tmp/plans/dom-memory-figure-design.md 2.1 and 3.2 B).
    predicted: usize = 0,
    /// While a queued tree's teardown steps run (`beginTeardown`): what is
    /// left of THAT tree's share of `dying`, which a free pays down first.
    /// 0 outside one.
    paying: usize = 0,
    /// What was counted and not yet freed (`held`) when the last step of the
    /// releases of a collection's dead was over and the rest waited
    /// (runtime.lifetime.LetGo.waits; dom.refcount_teardown.releaseDead): what is
    /// more now the page made since. Null before the first. It says nothing
    /// once none waits any more, which who is asked for a step knows.
    step_held: ?usize = null,
    /// `live` when the references of what the last collection found dead had been let go of, or the least since then (`grown`). It says
    /// nothing of a collection that found no wrapper of a node: a young one that was asked for says so itself (`countsFromHere`).
    after_collection: usize = 0,
    /// `told` has left the window around what the engine was last told
    /// (`low`..`high`, `report_step` either side): the adapter's next safe
    /// point tells it. Set here, where the figure moves - once per node made
    /// or freed - and owed on the agent's queue (`queue`), so the binding exit
    /// back into script pays nothing for it: its one check of what the queue
    /// owes covers this too (DeferredTeardown.Owed.report).
    due: bool = false,
    /// The queue of the agent that claimed it, whose safe points report it.
    queue: ?*DeferredTeardown = null,
    low: usize = 0,
    high: usize = report_step,
    /// The thread of the agent it was given to (Debug only; `claim`): every
    /// later change must come from it. Null while no agent has it - a
    /// Browser-less scope's nodes (unit tests) are counted unchecked.
    thread: if (debug_checks) ?std.Thread.Id else void = if (debug_checks) null else {},

    const debug_checks = @import("builtin").mode == std.builtin.OptimizeMode.Debug;

    /// The change an adapter waits for before it tells its engine: 128 KB,
    /// V8's own step - it re-checks its external memory limits every
    /// kExternalAllocationLimitForInterrupt (128 KB) of growth (V8 13.1
    /// src/heap/heap.h, ExternalMemoryAccounting), and cppgc reports the
    /// unified heap's allocations to it every kIncrementalMarkingCheckInterval
    /// (128 KB; src/heap/cppgc-js/cpp-heap.cc). A smaller step would only
    /// cost calls; a larger one would let the engine see the growth late.
    pub const report_step: usize = 128 * 1024;

    /// What a block of `bytes` from a Browser's general allocator is counted
    /// as: its bytes to the next multiple of 16, malloc's granule - macOS's
    /// nano and tiny zones hand out multiples of 16 bytes, and a glibc chunk
    /// is its request plus an 8-byte header to the next multiple of 16 (at
    /// least 32). A floor on both: the figure never says more than is held.
    /// A node's text block and an attribute value's record are counted so
    /// (dom.character_data, dom.attribute_values; lane vm1) - each added
    /// when its block is made and subtracted, the same amount, when it is
    /// freed.
    pub fn blockBytes(bytes: usize) usize {
        return (bytes + 15) & ~@as(usize, 15);
    }

    /// An agent takes it, on its own thread (the adapter's createAgent),
    /// with the queue whose safe points report it (null: its microtask
    /// checkpoints only): its engine has been told nothing yet.
    pub fn claim(self: *ExternalMemory, queue: ?*DeferredTeardown) void {
        if (debug_checks) self.thread = std.Thread.getCurrentId();
        self.queue = queue;
        self.low = 0;
        self.high = report_step;
        self.due = false;
        self.checkRise();
    }

    /// The agent ended: it no longer has it. What a collection predicted
    /// dead and no queueing took is back in the figure: no release of that
    /// agent's is still to come.
    pub fn release(self: *ExternalMemory) void {
        _ = self.settlePredictions();
        self.made = 0;
        self.looks_at = untold_most;
        if (debug_checks) self.thread = null;
        self.queue = null;
        self.due = false;
    }

    pub fn add(self: *ExternalMemory, bytes: usize) void {
        self.checkThread();
        self.live += bytes;
        self.checkRise();
    }

    /// The most of `made` that waits: past it the engine is told as ever, so
    /// that what a page keeps is never further from its limit than this.
    ///
    /// WHY 32 MB AND NOT 16. A young round of divs is 9.4 MB while nothing
    /// survives, and up to 38 MB once V8 has let the young generation grow to
    /// its 8 MB: with 16 MB the engine heard of a round in its middle, and the
    /// short collections of a page that makes and drops elements stopped
    /// again. What the larger bound could cost is a page that keeps what it
    /// makes, whose first full collection comes later: 200,000 kept elements
    /// peak at 70 to 73 MB with it and at 70 to 74 without (Linux, GitHub
    /// #837).
    pub const untold_most: usize = 32 * 1024 * 1024;

    /// `add` for a node script makes by itself, which has its wrapper before
    /// script goes on: it waits for the next collection to be told (`made`).
    pub inline fn addMade(self: *ExternalMemory, bytes: usize) void {
        self.checkThread();
        self.live += bytes;
        self.made += bytes;
        if (self.made <= self.looks_at) return;
        // What the engine is told moves by what is more than waits alone.
        if (self.looks_at == untold_most) return self.checkRise();
        self.looks_at = untold_most;
        if (self.queue) |queue| queue.oweReport();
    }

    /// A node of `bytes`, counted by `add`, got a wrapper and is in no tree:
    /// its bytes are as young as the wrapper, whoever made the node, and wait
    /// for the next collection with those `addMade` counts.
    pub inline fn youngFromHere(self: *ExternalMemory, bytes: usize) void {
        self.checkThread();
        self.made += bytes;
        self.checkFall();
    }

    /// What the engine is told is alive: `live`, less what waits.
    pub inline fn told(self: *const ExternalMemory) usize {
        return self.live - @min(self.made, untold_most);
    }

    /// A collection has run, a young or a full one, and the references of the
    /// wrappers it found dead are released: what is left of `made` lives, and
    /// is told with the next report. On the agent's thread, at its safe point.
    pub fn collected(self: *ExternalMemory) void {
        self.checkThread();
        self.made = 0;
        if (self.looks_at != untold_most) self.looks_at = report_step;
        self.countsFromHere();
        self.checkRise();
    }

    /// What the page makes from here on is what the next collection may find dead (`grown`).
    pub fn countsFromHere(self: *ExternalMemory) void {
        self.after_collection = self.live;
    }

    /// A slice of a page that was left has gone (DeferredTeardown.runLeft), before which `live` was `before`. A collection had found the page
    /// dead: what that one left moves with it, and what the pages have made since is what it was (GitHub #2121).
    pub fn leftWent(self: *ExternalMemory, before: usize) void {
        self.after_collection = self.after_collection +| self.live -| before;
    }

    /// How much more the page's nodes hold than the last collection left, a young one or a full one: what the next one may find dead,
    /// however the page made it. Asked between two tasks, which is often enough for the least of it.
    pub fn grown(self: *ExternalMemory) usize {
        self.checkThread();
        self.after_collection = @min(self.after_collection, self.live);
        return self.live - self.after_collection;
    }

    inline fn checkRise(self: *ExternalMemory) void {
        if (!self.due and self.told() > self.high) self.becomeDue();
    }

    /// `live` fell. What of `made` was among it is not known: what is left is
    /// no more than lives.
    inline fn checkFall(self: *ExternalMemory) void {
        self.made = @min(self.made, self.live);
        if (!self.due and self.told() < self.low) self.becomeDue();
    }

    pub fn sub(self: *ExternalMemory, bytes: usize) void {
        self.checkThread();
        // A free inside a queued tree's teardown, or one of more than the
        // figure holds: out of line, so every other free pays one compare
        // for them.
        if (self.paying != 0 or bytes > self.live) return self.subDying(bytes);
        self.live -= bytes;
        self.checkFall();
    }

    /// `sub` while a queued tree's teardown runs: the bytes freed come off
    /// that tree's share of `dying` first - they left `live` when the tree
    /// was queued - and only what is freed beyond it (what the queueing's
    /// walk did not sum) comes off `live`.
    ///
    /// And `sub` of more than `live` holds. Such a free is of bytes that
    /// already left the figure and that no running teardown pays for: a
    /// tree predicted dead (`predicted`) that a forced teardown - its
    /// realm's end - frees before its wrappers' references are released, or
    /// a queued tree freed outside its item, by who made it. What `live`
    /// cannot give comes off `dying`, the predicted first, so neither
    /// `settlePredictions` nor the item's end (`rescue`) puts back bytes
    /// that are freed: `held` is what was counted less what was freed,
    /// whoever freed it. It stopped at zero, and those bytes stayed in the
    /// figure for good (GitHub #776). Past all of it, it is a free of bytes
    /// nobody counted: a Debug build panics.
    noinline fn subDying(self: *ExternalMemory, bytes: usize) void {
        const paid = @min(bytes, self.paying, self.dying);
        self.paying -= paid;
        self.dying -= paid;
        const rest = bytes - paid;
        const alive = @min(rest, self.live);
        self.live -= alive;
        const over = rest - alive;
        if (debug_checks) invariant.assert(over <= self.dying, @src());
        self.predicted -|= over;
        self.dying -|= over;
        self.predicted = @min(self.predicted, self.dying);
        self.checkFall();
    }

    /// Everything counted and not yet freed: the counter the figure was
    /// before it knew which trees are dead (tests, diagnostics).
    pub fn held(self: *const ExternalMemory) usize {
        return self.live + self.dying;
    }

    /// A tree that holds `bytes` of what is counted is decided dead (queued
    /// for its sliced free): they leave the figure now. Returns what moved
    /// into `dying` - `bytes`, or all of `live` when the sum was more than
    /// is counted - which the queue keeps for the tree
    /// (DeferredTeardown.Item.dying). The engine hears it at the agent's
    /// next safe point, as a decrease.
    ///
    /// A tree a collection's end of marking predicted dead left the figure
    /// there (`predictDead`): its queueing takes its bytes from that pool
    /// first, and only the rest from `live`.
    pub fn decideDead(self: *ExternalMemory, bytes: usize) usize {
        self.checkThread();
        const taken = @min(bytes, self.predicted);
        self.predicted -= taken;
        const moved = @min(bytes - taken, self.live);
        self.live -= moved;
        self.dying += moved;
        self.checkFall();
        return taken + moved;
    }

    /// Trees that hold `bytes` of what is counted are decided dead and freed at
    /// once: `decideDead` and the free in one. Of trees a collection predicted
    /// dead the bytes left the figure there: they come off that pool first.
    pub fn freeDead(self: *ExternalMemory, bytes: usize) void {
        const predicted = @min(bytes, self.predicted, self.dying);
        self.predicted -= predicted;
        self.dying -= predicted;
        self.sub(bytes - predicted);
    }

    /// A full collection's end of marking found `trees` trees, holding
    /// `bytes` of what is counted, dead with the wrappers it found dead
    /// (runtime.lifetime's `dyingWith`; dom.dying_trees): they leave the
    /// figure now, inside the collection, and wait in `predicted` for the
    /// queueings that follow those wrappers' releases. Returns what moved -
    /// `bytes`, or all of `live` when the sum was more than is counted.
    /// Owes no report: the adapter that asked tells its engine in the same
    /// pause, as a decrease (engine.capabilities.
    /// external_memory_at_collection), and `markReported` then.
    pub fn predictDead(self: *ExternalMemory, bytes: usize, trees: usize) usize {
        self.checkThread();
        const moved = @min(bytes, self.live);
        self.live -= moved;
        self.made = @min(self.made, self.live);
        self.dying += moved;
        self.predicted += moved;
        if (self.queue) |queue| {
            queue.books.predicted += trees;
            queue.books.predicted_bytes += moved;
        }
        return moved;
    }

    /// What dies with wrappers that a collection found dead and whose
    /// references wait for another step (`step_held`) holds about `bytes`:
    /// `predictDead` for what no collection's end of marking predicted. A
    /// young collection does not, for no limit of the engine's is computed as
    /// it ends; but the figure is told to it as the steps go on.
    pub fn foretell(self: *ExternalMemory, bytes: usize) void {
        self.checkThread();
        const moved = @min(bytes, self.live);
        self.live -= moved;
        self.dying += moved;
        self.predicted += moved;
        self.checkFall();
    }

    /// All that wait to let go of their references, dead wrappers that no step under way will reach, hold about `bytes`, or more: as
    /// much is predicted from here on (`foretell`). What waits for a callback's end is as dead as what goes inside it; told that it
    /// lived, the engine ran a full collection for each few of its young ones in a page that drops many nodes in each of its tasks.
    /// (More, where a collection's end of marking predicted them: it goes through each tree, and a look says nothing of one that
    /// several of the wrappers hold.)
    pub fn waits(self: *ExternalMemory, bytes: usize) void {
        if (bytes > self.predicted) self.foretell(bytes - self.predicted);
    }

    /// How much was made since the last step, and is not freed yet.
    pub fn madeSinceStep(self: *const ExternalMemory) usize {
        return self.held() -| (self.step_held orelse return 0);
    }

    /// The least a step frees (dom.refcount_teardown.releaseDead, which has
    /// the counts it was chosen by).
    pub const step_bytes: usize = 2 * 1024 * 1024;
    /// How much a page makes until it is asked for the next step, of the nodes
    /// that the engine is told of as they are made: those of trees. (Of nodes
    /// made one by one, which wait to be told (`made`), the storage that the
    /// last step left says it: runtime.DeadStorage.Busy.wakes.) A quarter of
    /// what a step frees, so that what waits is gone before it is out of the
    /// cache, and long before the next collection.
    pub const step_due: usize = step_bytes / 4;

    /// The references of every wrapper a collection found dead are released
    /// (the adapter's drain emptied its list; or the agent ended): each
    /// tree that died with them has been queued and took its bytes out of
    /// `predicted`. What is left there was predicted dead and lived, and is
    /// back in the figure; returns it. The engine hears of it at the next
    /// report, as growth.
    pub fn settlePredictions(self: *ExternalMemory) usize {
        const left = self.predicted;
        if (self.queue) |queue| queue.predictionsSettled(left);
        if (left == 0) return 0;
        self.predicted = 0;
        self.rescue(left);
        return left;
    }

    /// `bytes` of `dying` are not dying any more and were not freed: the
    /// tree they were decided dead with is held again, or its item left the
    /// queue with a rest. They are back in the figure - as many as are still
    /// there: a tree freed outside its item may have taken them already
    /// (`subDying`).
    pub fn rescue(self: *ExternalMemory, bytes: usize) void {
        if (bytes == 0) return;
        self.checkThread();
        const moved = @min(bytes, self.dying);
        self.dying -= moved;
        self.predicted = @min(self.predicted, self.dying);
        self.live += moved;
        self.checkRise();
    }

    /// A queued tree's teardown steps begin: frees pay `dying` - what is
    /// left of the tree's share - down first, until `endTeardown`. Returns
    /// the share of the teardown this one runs inside (0: none), for
    /// `endTeardown`.
    pub fn beginTeardown(self: *ExternalMemory, dying: usize) usize {
        const outer = self.paying;
        self.paying = dying;
        return outer;
    }

    /// The steps returned: what is left of the tree's share, which its item
    /// keeps for its next slice; the teardown it ran inside pays `outer`
    /// again.
    pub fn endTeardown(self: *ExternalMemory, outer: usize) usize {
        const left = self.paying;
        self.paying = outer;
        return left;
    }

    fn becomeDue(self: *ExternalMemory) void {
        self.due = true;
        const queue = self.queue orelse return;
        queue.oweReport();
        // For nodes made one by one the storage does (runtime.DeadStorage.Busy.wakes).
        if (self.madeSinceStep() >= step_due) queue.oweReleases();
    }

    /// The adapter told its engine `bytes`: the window moves around it.
    pub fn markReported(self: *ExternalMemory, bytes: usize) void {
        self.low = bytes -| report_step;
        self.high = bytes +| report_step;
        self.due = false;
        if (self.queue) |queue| queue.owed.report = false;
    }

    fn checkThread(self: *const ExternalMemory) void {
        if (!debug_checks) return;
        const owner = self.thread orelse return;
        if (owner != std.Thread.getCurrentId()) @panic("a Browser's DOM memory was counted on a thread other than its window agent's");
    }
};

/// Error type for GC integration operations
pub const GCError = error{
    /// registerCallbacks was called but no JS engine implementation is available
    NotImplemented,
};

/// Register GC callbacks with JavaScript engine (engine-specific)
///
/// This is a helper that would be called during engine initialization.
/// The actual implementation depends on which JavaScript engine is used.
///
/// Returns error.NotImplemented if called without a specific JS engine binding.
/// In practice, engine-specific bindings (V8, JSC) provide their own registration.
///
/// Example for V8:
///   extern fn registerV8Callbacks(isolate: *v8.Isolate) void;
///
/// Example for JavaScriptCore:
///   extern fn registerJSCCallbacks(ctx: *JSC.JSContextRef) void;
pub fn registerCallbacks() GCError!void {
    // This is a placeholder - actual implementation depends on JS engine
    // In practice, this would be implemented in the JS engine binding layer
    return GCError.NotImplemented;
}

// ============================================================================
// Typed Wrapper for Internal Use
// ============================================================================

/// Create a typed finalizer function from a cleanup callback.
///
/// This is a convenience wrapper for internal Zig code that wants type safety
/// when registering GC finalizers. The underlying C ABI callback (`onObjectFreed`)
/// must still use `?*anyopaque` for engine compatibility.
///
/// ## Example
///
/// ```zig
/// const MyResource = struct {
///     buffer: []u8,
///     allocator: std.mem.Allocator,
///
///     pub fn cleanup(self: *MyResource) void {
///         self.allocator.free(self.buffer);
///     }
/// };
///
/// // Register with typed safety
/// const finalizer = TypedFinalizer(MyResource).init(&MyResource.cleanup);
/// // The finalizer can be stored and invoked with type safety
/// // For actual GC registration, use onObjectFreed which handles the C ABI
/// ```
pub fn TypedFinalizer(comptime T: type) type {
    return struct {
        const Self = @This();

        /// The typed cleanup function
        cleanup_fn: *const fn (*T) void,

        /// Initialize with a typed cleanup function
        pub fn init(cleanup_fn: *const fn (*T) void) Self {
            return .{ .cleanup_fn = cleanup_fn };
        }

        /// Invoke the cleanup function on a typed pointer
        pub fn invoke(self: Self, instance: *T) void {
            self.cleanup_fn(instance);
        }
    };
}

const builtin = @import("builtin");

/// What a test build counts on an agent's queue, and the hook it calls: the
/// queue's `probe`, whose type is `void` outside a test build, so it holds no
/// byte and costs no instruction there, as TaskSink's and the timer manager's
/// probes (task_sink.zig, native_timer.zig `Probe`). Its type is chosen in the
/// field itself and this struct is named nowhere else outside a test build, so
/// a release build analyzes nothing more than before it - the same loaded
/// bytes ([ruling flk441-1]; a conditional type made `struct {}` per build,
/// and that new type alone renumbered every generic instance's name in the
/// invariant messages). Its subject is how far a script ran after an
/// interrupt's abort was asked in it (engine.abortInterruptedScript): V8 delivers
/// a termination asked for inside an interrupt only at the NEXT interrupt check,
/// so the script runs on to that check - however near or far its tier puts it -
/// and a test pins that by the binding entries made in between, not by a time
/// (tests/devtools/cdp429_abort_interpreted_loop_test.zig, GH #429 and #441).
/// Written and read on the agent's thread only.
pub const TeardownProbe = struct {
    /// Binding entries (`enterAlgorithm`): every call from script into a
    /// platform object - an operation, an attribute, a constructor.
    binding_entries: u64 = 0,
    /// `binding_entries` when the adapter last asked an interrupt's abort
    /// (`abortAsked`); null once that abort ended, or before any.
    abort_asked_at: ?u64 = null,
    /// The binding entries the agent made between the last interrupt's abort
    /// being asked and its end (`abortEnded`) - the end of the script it was
    /// asked in, whether the termination reached that script first or the
    /// script returned and the abort was withdrawn. Null until one ended.
    entries_after_abort: ?u64 = null,
    /// How many trees that wait were looked at for one made inside the
    /// innermost callback (`runFreshTrees`).
    fresh_looks: u64 = 0,
    /// Called as each callback invocation begins (`enterCallback`), before its
    /// script runs: a test holds the agent's thread there.
    on_callback: ?CallbackHook = null,

    pub const CallbackHook = struct {
        context: ?*anyopaque,
        call: *const fn (context: ?*anyopaque) void,
    };

    /// The adapter asked the running script's abort inside an interrupt.
    pub fn abortAsked(self: *@This()) void {
        self.abort_asked_at = self.binding_entries;
    }

    /// The script the abort was asked in is over: the abort ended with it.
    pub fn abortEnded(self: *@This()) void {
        const asked_at = self.abort_asked_at orelse return;
        self.entries_after_abort = self.binding_entries - asked_at;
        self.abort_asked_at = null;
    }
};

comptime {
    // No byte of a queue outside a test build.
    if (!builtin.is_test) std.debug.assert(@sizeOf(@FieldType(DeferredTeardown, "probe")) == 0);
}
