//! The keep pending work has on the platform object it will touch (moved here
//! from dom.streams_js, whose reactions, pipes and tees made it: lane str652;
//! `InternalPromise` holds with it too).
//!
//! This module keeps no state of its own.

const engine = @import("engine");
const Instance = @import("instance.zig").Instance;
const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;

/// A counted keep on a platform object (engine.keepPlatformObjectAlive) for
/// work still pending that will touch it - a reaction, a pipe, a tee, an
/// async iterator, a network source: its wrapper is held whatever script
/// holds, so the collector leaves it and everything it traces alone. Exactly
/// one `give` per `take` (a counted keep: one owner's extra release would end
/// another's). Blink keeps pending work's objects through traced members of
/// the reactions themselves (pipe_to_engine.cc); a hold is the root form of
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
pub const ObjectHold = struct {
    instance: *Instance,
    generation: u64,

    pub fn take(object: *Instance) error{OutOfMemory}!ObjectHold {
        engine.keepPlatformObjectAliveChecked(object) catch return error.OutOfMemory;
        return .{ .instance = object, .generation = SlabAllocator.generationOf(object) };
    }

    /// A hold on each of `objects`, or none: those taken before a failure are
    /// given back.
    pub fn takeAll(comptime n: usize, objects: [n]*Instance) error{OutOfMemory}![n]ObjectHold {
        var holds: [n]ObjectHold = undefined;
        for (objects, 0..) |object, i| {
            holds[i] = take(object) catch |err| {
                for (holds[0..i]) |hold| hold.give();
                return err;
            };
        }
        return holds;
    }

    /// Still the object `take` held: its realm has not ended and freed it.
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
        if (!self.alive()) return;
        if (self.instance.ctx.engineGone()) return;
        engine.releasePlatformObject(self.instance);
    }
};
