//! The keep pending work has on the platform object it will touch (moved here
//! from dom.streams_js, whose reactions, pipes and tees made it: lane str652;
//! `InternalPromise` holds with it too).
//!
//! This module keeps no state of its own.

const engine = @import("engine");
const Instance = @import("instance.zig").Instance;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;
const lifetime = @import("lifetime.zig");

/// A counted keep on a platform object (engine.keepPlatformObjectAlive) for
/// work on its way that will touch it - a queued microtask's steps, a chunk a
/// pipe or a tee has taken, a network source: its wrapper is held whatever
/// script holds, so the collector leaves it and everything it traces alone.
/// Exactly one `give` per `take` (a counted keep: one owner's extra release
/// would end another's). Work that waits for a promise needs none: the promise
/// keeps its object (engine.reactToPromiseFor), as the members Blink's
/// reactions trace (pipe_to_engine.cc) keep theirs. A hold is the root form of
/// that, given back when the work ends.
///
/// A hold keeps its object from the collector, not from its realm's end
/// (lesson "a traced edge keeps an object from the collector, not from its
/// realm's end" holds for holds too): work in one realm on another realm's
/// stream asks `alive` before it touches it, and `give` never reaches a freed
/// one.
///
/// `take` fails, holding nothing, when the engine could not record the keep
/// (engine.keepPlatformObjectAliveChecked: an object with no wrapper yet is
/// kept in a table of its realm's; lane traceerr1). The work does not start
/// then: one that ran on an object nothing kept would touch it after a
/// collection freed it, and its `give` would end another owner's keep.
///
/// The object may be a part of another (lifetime.rootOf), with no wrapper: then
/// the wrapper that is held is its root's, which keeps the part as long as the
/// root has it - a pipe's reader goes with its pipe, while a step may still wait.
/// So the hold knows both, each with its generation.
pub const ObjectHold = struct {
    /// What the work is on.
    instance: *Instance,
    generation: u64,
    /// Whose wrapper is held: `instance`'s root.
    root: *Instance,
    root_generation: u64,

    pub fn take(object: *Instance) error{OutOfMemory}!ObjectHold {
        const root = lifetime.rootOf(object);
        engine.keepPlatformObjectAliveChecked(root) catch return error.OutOfMemory;
        const root_generation = SlabAllocator.generationOf(root);
        return .{ .instance = object, .generation = if (root == object) root_generation else SlabAllocator.generationOf(object), .root = root, .root_generation = root_generation };
    }

    /// Still the object `take` held: its realm has not ended and freed it, nor
    /// its root let go of it.
    pub fn alive(self: ObjectHold) bool {
        return SlabAllocator.generationOf(self.instance) == self.generation;
    }

    /// A keep has no end left to give once the collector took its realm: the
    /// realm was detached, nothing reached it, and its wrappers went with it
    /// - work a destroyed document never finished, whose reaction is dropped
    /// only at that realm's end (lane leak2: once a stalled read, write,
    /// pipe, tee or transform no longer rooted its realm, every such hold
    /// came back here after the collection). Releasing then would end
    /// another owner's keep, or none - same_object.Pin's rule (lane
    /// hleakoac1).
    ///
    /// Why the realm's end is the only way this hold's wrapper can be gone
    /// (so `engineGone` answers what engine.hasWrapper did, for a held
    /// object): THE EDGE IS THIS HOLD'S OWN KEEP. `take` counted a keep on
    /// the object's wrapper record (engine.keepPlatformObjectAliveChecked),
    /// and until this `give` ends it that keep holds the wrapper: while the
    /// realm is attached the wrapper cache holds a kept wrapper strongly (a
    /// root), and once the realm is detached WrapperCache.detach / syncEntry
    /// keep every kept wrapper from the realm's global object - an edge the
    /// global dies with, and the global dies only when the collector takes
    /// the realm, which protocol_realms.realmCollected records in that
    /// collection's first pass (`engine_gone`), before any reaction is
    /// dropped (their second pass, or the realm's end task). A realm that
    /// ends instead (its document destroyed in place) drains its reactions
    /// before its cache lets its wrappers go (context_manager
    /// removeContextByKey), so a give there finds its keep. Two loads, where
    /// a wrapper lookup on every reaction's end was a cost of its own (lane
    /// leak2's cost pair: streams.enqueue-read instructions).
    /// tests/html/leak2_streams_value_cycles_test.zig "a pull reaction
    /// whose stream script dropped ends ..." pins the attached half;
    /// leak2_detached_streams_realm_test.zig the collected one.
    pub fn give(self: ObjectHold) void {
        if (SlabAllocator.generationOf(self.root) != self.root_generation) return;
        if (self.root.ctx.engineGone()) return;
        engine.releasePlatformObject(self.root);
    }
};
