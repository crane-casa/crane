//! Core runtime types for WebIDL interface instances
//!
//! This module defines the fundamental types for the WebIDL-to-Zig runtime:
//! - Instance: Type-erased handle (24 bytes) pointing to VTable, state, and context
//! - VTable: Function pointer table for polymorphic dispatch
//! - Method: Enumeration of all possible WebIDL operations
//! - MethodMap: Type-safe mapping from Method to function pointers

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;

const brand_log = std.log.scoped(.state_brand);
const Context = @import("context.zig").Context;

/// Type-erased instance handle (24 bytes)
///
/// Every WebIDL interface instance is represented by this uniform handle:
/// - vtable: Points to the interface's method dispatch table
/// - state: Points to the interface's type-specific state (FullState)
/// - ctx: Runtime context (pointer to JS execution environment)
///
/// This enables polymorphism - a NodeList can hold mixed Node/Element/Text
/// instances and dispatch methods correctly through their vtables.
pub const Instance = struct {
    vtable: *const VTable,
    state: *anyopaque, // KEEP: Polymorphic state - use getState(T) for type safety
    ctx: Context,

    /// The engine adapter's one word of an object that is no node: what finds
    /// its wrapper with a load where a table keyed by the object's address was
    /// probed (lane bind621, GitHub #663). It is the word before the State, in
    /// the State's block (`SlabAllocator.headOf`), null when the object is made
    /// and when its storage goes back. Blink keeps the main world's wrapper in
    /// the object (ScriptWrappable::wrapper_), WebKit too
    /// (JSC::Weak ScriptWrappable::m_wrapper), Gecko in its nsWrapperCache. A
    /// node's is in its NodeBase (dom node_base.zig). Only the adapter reads
    /// or writes it, on the object's own thread.
    pub fn engineWord(self: *const Instance) callconv(hot) *?*anyopaque {
        invariant.assert(self.vtable.counted == null, @src());
        return @ptrFromInt(@intFromPtr(self.state) - @sizeOf(usize));
    }

    /// Get the state as a typed pointer (unsafe - caller must ensure correct type)
    /// Access this instance's state as `T`.
    ///
    /// Routes through the vtable's ancestry table, so when an ancestor's impl runs
    /// against a DERIVED instance - EventTarget's listener code on an Element - it
    /// reads the ancestor's state at its real byte offset instead of assuming 0.
    /// That assumption is what `@ptrCast` alone encoded, and auto layout does not
    /// guarantee it (tests/dom/state_layout_test.zig).
    ///
    /// Three cases, deliberately distinguished:
    ///
    ///   found        - offset-corrected access. The fix.
    ///   empty table  - a hand-written vtable with no generated ancestry (test mocks,
    ///                  the static-call vehicle). Falls back to the old cast so those
    ///                  keep working; there is nothing better to do without a table.
    ///   not found    - a genuine brand violation: T is not in this instance's chain
    ///                  at all. Logged, then falls back, because today these already
    ///                  silently return garbage and promoting them to a panic would
    ///                  turn latent bugs into crashes across 1,562 call sites. Fix
    ///                  the reported sites, THEN tighten this to unreachable.
    pub fn getState(self: *const Instance, comptime T: type) callconv(hot) *T {
        if (self.vtable.ancestors.len != 0) {
            if (self.stateAs(T)) |typed| return typed;
            brand_log.debug(
                "brand violation: {s} has no {s} in its state ancestry - " ++
                    "falling back to an unchecked cast, which reads the wrong bytes",
                .{ self.vtable.name, @typeName(T) },
            );
        }
        return @ptrCast(@alignCast(self.state));
    }

    /// Offset-corrected, brand-checked replacement for `getState`.
    ///
    /// `getState` is a bare cast: it assumes `T` begins at byte 0 of this instance's
    /// state. That holds only when `T` IS the instance's own state type, or when every
    /// `base` in the chain happens to sit at offset 0 - which auto layout does not
    /// promise. `stateAs` finds `T` in the vtable's ancestry and adds its real offset.
    ///
    /// Returns null when `T` is not in this instance's chain at all. That is the brand
    /// check: today such a call silently returns garbage typed as `*T`.
    ///
    /// Null is also returned when the ancestry table is empty, i.e. before codegen has
    /// emitted one for this interface. Callers must treat null as "cannot answer", never
    /// fall back to the pun.
    ///
    /// One entry is read, not the table scanned (lane perf2, batch 2): `T`'s place in
    /// ANY instance's ancestry is fixed by `T` alone. The table lists the instance's own
    /// state, then each `base` down to the root, so the entries after `T`'s are exactly
    /// `T`'s own base chain - `T` sits `depthOf(T)` entries from the end, a comptime
    /// number. That entry's id is the brand check, as it was for the scan. That the two
    /// agree, for a State that is in the table and for one that is not, is proven where
    /// each table is made (`ancestorsOf`, `faultOf`), so no read asks it again: a Debug
    /// build did at every one, an eighth of all that tests/html did (GitHub #2043). It
    /// serves every `getState`/`stateAs` site - every impl's `_internal` read and
    /// runtime.OwnState.
    pub fn stateAs(self: *const Instance, comptime T: type) callconv(hot) ?*T {
        const depth = comptime depthOf(T);
        const ancestors = self.vtable.ancestors.entries();
        if (ancestors.len <= depth) return null;
        const a = ancestors[ancestors.len - 1 - depth];
        if (a.id != typeId(T)) return null;
        // An interface this instance implements with no State of its
        // own (`Ancestor.absent`). Only a State that says a derived
        // State may leave it out can be one (`ancestorsOf` refuses any
        // other), so no other `T` pays the test.
        if (comptime mayBeAbsent(T)) {
            if (a.offset == Ancestor.absent) return null;
        }
        const bytes: [*]u8 = @ptrCast(self.state);
        return @ptrCast(@alignCast(bytes + a.offset));
    }

    /// Whether this instance implements the interface whose generated State
    /// is `T`: `T` is in its ancestry - the WebIDL brand check. True also
    /// where the instance keeps no State of `T`'s (an absent base: a node
    /// implements EventTarget and nests no EventTarget State), which is the
    /// one case `stateAs(T) != null` answers differently: ask this to know
    /// what an object IS, `stateAs` to read its state.
    pub fn implements(self: *const Instance, comptime T: type) callconv(hot) bool {
        const depth = comptime depthOf(T);
        const ancestors = self.vtable.ancestors.entries();
        if (ancestors.len <= depth) return false;
        return ancestors[ancestors.len - 1 - depth].id == typeId(T);
    }

    /// Initialize a new instance with consolidated lifecycle management
    ///
    /// This function consolidates all instance allocation logic:
    /// - Allocates the Instance handle from its Browser's slab (24 bytes, fast)
    /// - Allocates state from its Browser's arena (variable size)
    /// - Sets up vtable and state pointers
    ///
    /// Its Browser is its realm's (`ctx.browserScope()`, docs/instances.md):
    /// an object belongs to the Browser whose realm made it, and that
    /// Browser's end frees it. A realm no Browser made uses the standalone
    /// scope (runtime.initializeRuntime); with neither, making an object is a
    /// programming error.
    ///
    /// ## Parameters
    /// - `allocator`: Unused (kept for API compatibility, will be removed in future)
    /// - `StateType`: Comptime type of the state struct
    /// - `vtable`: Pointer to the interface's VTable
    ///
    /// ## Returns
    /// Initialized Instance pointer ready for use
    ///
    /// ## Errors
    /// - `error.OutOfMemory`: If slab or arena allocation fails
    ///
    /// ## Example
    /// ```zig
    /// const instance = try Instance.init(allocator, ElementState, &element_vtable, ctx);
    /// defer Instance.deinit(instance);
    /// ```
    pub fn init(
        allocator: std.mem.Allocator,
        comptime StateType: type,
        vtable: *const VTable,
        ctx: Context,
    ) !*Instance {
        _ = allocator; // Unused - the realm's Browser's slab and arena hold every object

        const scope = ctx.browserScope() orelse
            @panic("a platform object made in a realm no Browser owns, with no standalone runtime (runtime.initializeRuntime)");

        // The block is sized by `StateType` here and returned by the vtable's
        // `state_size` (gc.releaseStorage): they must agree, or the arena's
        // free list is poisoned (docs/lessons/architecture-instance-init-
        // sizes-the-state-by-the-caller-s.md) - and since lane perf2 batch 5
        // a State holds its levels' InternalStates by value, so a parent's
        // State under a child's vtable would cut a node in half.
        invariant.assert(vtable.state_size == 0 or vtable.state_size == @sizeOf(StateType), @src());

        // Steps 1-2: the Instance handle (24 bytes, in a slot of the
        // Browser's slab; a reissued slot starts with no lifecycle flags)
        // and the state (variable size, based on StateType), from the
        // Browser's heap in one call (SlabAllocator.allocWithState: one
        // lock, not two - lane hard1). The state comes back ZEROED - every
        // pointer field null, every number 0 - which the state needs: Zig
        // does not apply struct defaults (= null) through an allocator, and
        // an optional pointer holding garbage crashes when unwrapped
        // (Blink's C++ constructors initialize every field instead). The
        // heap zeroes the request once; this used to zero it again (lane
        // perf2, batch 3).
        // A dead one of the realm's may have left it (dead_objects.zig).
        const instance = if (comptime @import("plain_end_of.zig").endsPlainlyOf(StateType) != null) made: {
            if (vtable.keeps_storage != 0) if (ctx.dead_objects) |dead| if (dead.take(vtable, StateType)) |again| break :made again;
            break :made try scope.slab.allocWithState(vtable, StateType);
        } else try scope.slab.allocWithState(vtable, StateType);

        // Step 3: Link the context to the instance (the state is linked).
        instance.ctx = ctx;

        return instance;
    }

    /// `init` for an object made with the construction arguments `args` (an interface's `initWith`): a node that is made as
    /// another was, or in one go with others, is written into the storage of a dead one where its maker has some - the
    /// argument that names the maker says where (`deadStorage`, dom.node_copy.Birth).
    pub fn initFor(allocator: std.mem.Allocator, comptime StateType: type, vtable: *const VTable, ctx: Context, args: anytype) callconv(hot) !*Instance {
        inline for (@typeInfo(@TypeOf(args)).@"struct".field_names) |name| {
            const Argument = @FieldType(@TypeOf(args), name);
            // hasdecl: a construction argument is any type an impl on the chain takes; one that names a maker with storage says so
            if (comptime @typeInfo(Argument) == .@"struct" and @hasDecl(Argument, "deadStorage")) {
                if (@field(args, name).deadStorage(vtable, StateType)) |instance| {
                    instance.ctx = ctx;
                    return instance;
                }
            }
        }
        return init(allocator, StateType, vtable, ctx);
    }

    /// Clean up instance resources with consolidated lifecycle management
    ///
    /// This function consolidates all instance cleanup logic:
    /// - Calls VTable's deinit_fn if present (for custom cleanup)
    /// - Returns the state block to its Browser's arena
    /// - Returns the Instance handle to its Browser's slab
    ///
    /// Its Browser is found from the instance's address (`BrowserScope.ofInstance`),
    /// never from its context, which a teardown may already have ended.
    ///
    /// ## Parameters
    /// - `instance`: The instance to deinitialize
    ///
    /// ## Example
    /// ```zig
    /// const instance = try Instance.init(allocator, ElementState, &element_vtable, ctx);
    /// defer Instance.deinit(instance);
    /// ```
    pub fn deinit(instance: *Instance) void {
        // Step 1: Call VTable's deinit function if present (for custom cleanup)
        if (instance.vtable.deinit) |deinit_fn| {
            deinit_fn(instance);
        }

        // Steps 2-3: the state block, then the handle (gc.releaseStorage).
        @import("gc_integration.zig").releaseStorage(instance);
    }

    /// Hand back an object the engine made for script and exposed only if
    /// script asked for it - an event fired at a target, say - once the
    /// hand-over is done. `generation` is `SlabAllocator.generationOf` read
    /// when the object was made.
    ///
    /// A wrapper V8 collected during the hand-over has already freed it, and
    /// its slot has moved on. A wrapper still in the cache owns it, and V8
    /// frees it when that dies. Only an object nothing ever wrapped is still
    /// the caller's - and nothing else will ever free it - so it is freed here.
    pub fn releaseIfUnwrapped(instance: *Instance, generation: u64) void {
        if (@import("slab_allocator.zig").SlabAllocator.generationOf(instance) != generation) return;
        if (!instance.ctx.hasEngine()) {
            // No engine realm was ever behind it (a DOM unit test's
            // context): nothing is known about who else holds it - leave it.
            if (!instance.ctx.engineGone()) return;
            // Its realm's engine has gone - the collector took the realm, or
            // it ended (ContextData.engine_gone). No wrapper will ever be
            // made for the object, so nothing but this call can free one
            // that never had a wrapper. Left, as every object of a realm
            // with no engine was, the events fired at a node of a collected
            // realm stayed until the process ended (12 allocations a time,
            // tests/html/tl1_collected_realm_window_test.zig). An allowlist:
            // - not a node: a node's life is its tree's and its counts';
            // - never wrapped, by the engine's wrap tracking
            //   (instance_lifecycle.provablyUnwrapped; an engine that does
            //   not track answers "it may be", and the object is left). One
            //   that was wrapped has a cache entry, live or collected, and
            //   its realm's end frees it by that.
            // In Blink an Event is not a context's object at all - it is
            // freed when nothing reaches it, whatever became of the context
            // it was made for (core/dom/events/event.h has no
            // ExecutionContext member; read at chromium main, 2026-11-15).
            if (instance.vtable.counted != null) return;
            const lifecycle = @import("instance_lifecycle.zig");
            if (!lifecycle.provablyUnwrapped(@import("engine").capabilities.wrap_tracking != .unsupported, instance)) return;
            return deinit(instance);
        }
        // Wrapped in its relevant realm (R28): the wrapper owns it.
        if (@import("engine").hasWrapper(instance)) return;
        // THE DEBUG GUARD (lane wedge1, GitHub #604, [ruling wedge1-2]): it
        // HAD a wrapper, which the collector took during the hand-over while
        // its teardown waits for the finalizer - it is no unwrapped object.
        // Freeing it here frees it under every holder that kept it through
        // that wrapper's edges (a formdata event's FormData). A Debug build
        // fails here; the hand-over should have kept the wrapper (a native
        // frame's root: engine.enterNativeFrame).
        if (builtin.mode == .debug and @import("instance_lifecycle.zig").isWrapperCollected(instance)) {
            std.debug.panic("#604: a {s} freed natively after the collector took its wrapper, with its teardown owed - its hand-over did not keep the wrapper", .{instance.vtable.name});
        }
        deinit(instance);
    }
};

/// A runtime-comparable identity for a comptime type.
///
/// `type` cannot cross the runtime boundary, so each state type gets a unique address:
/// one static per instantiation of `TypeIdHolder`. Pointer comparison is exact, unlike
/// comparing `@typeName` strings.
///
/// The static is a `var`. Zig gives distinct variables distinct addresses, but not
/// equal constants: as `const marker: u8 = 0` every holder was the same value, and a
/// ReleaseSafe build merged them into ONE symbol (`nm`: 1 TypeIdHolder marker against
/// Debug's 1,068), so every `stateAs` brand check matched its first ancestor - an
/// XMLHttpRequest passed as a Window and its ProgressEvent as an ErrorEvent
/// (crane/td-event-handler-brand.html crashed the ReleaseSafe runner).
pub const TypeId = *const anyopaque;

fn TypeIdHolder(comptime T: type) type {
    return struct {
        // process-wide: a unique address per type, never written - a type's identity, not state.
        var marker: u8 = 0;
        comptime {
            _ = T;
        }
    };
}

pub fn typeId(comptime T: type) TypeId {
    return @ptrCast(&TypeIdHolder(T).marker);
}

/// One level of an interface's ancestry: an ancestor's state type, and where that
/// ancestor's state begins inside THIS interface's state.
pub const Ancestor = struct {
    id: TypeId,
    offset: usize,

    /// The offset of an ancestor the interface implements WITHOUT nesting
    /// its State (a generated State's `absent_base`: a node's EventTarget):
    /// the instance is one - `Instance.implements` - and has no bytes of
    /// that State - `Instance.stateAs` answers null.
    pub const absent: usize = std.math.maxInt(usize);
};

/// One level of an ancestry while `ancestorsOf` makes it: what stands in the table, and how deep the level's own State is - what `depthOf`
/// says of it, whatever table it is in.
pub const Level = struct { entry: Ancestor, depth: usize };

/// What is wrong with an ancestry of `levels`, innermost first; null when nothing is.
///
/// With nothing wrong, a scan of the table for a State and the one read that `stateAs` makes find the same. The read looks at the place that
/// is as far from the table's end as the State is deep. If the State is in the table, it is there (its depth is its place) and nowhere else
/// (it is in it once), so the scan stops at that same entry. If it is not, another State's id is at that place, or the table ends before.
pub fn faultOf(levels: []const Level) ?[]const u8 {
    if (levels.len == 0) return "it has no State, not its own";
    for (levels, 0..) |level, i| {
        if (level.depth != levels.len - 1 - i) return "a State is not at its place, as many entries from the end as it has States below it";
        for (levels[0..i]) |before| if (before.entry.id == level.entry.id) return "a State is in it twice";
    }
    return null;
}

/// An interface's state ancestry, innermost first. `ancestorsOf` makes one, and nobody else can: the entries are behind a pointer to a type
/// that has no values, so a table that is written out by hand does not compile. That every table is a proven one (`faultOf`) is what
/// `stateAs`, `implements` and dom.node_steps' `Kind` go by: they read one entry.
pub const Ancestry = struct {
    proven: *align(@alignOf(Ancestor)) const Proven,
    len: usize,

    const Proven = opaque {};
    const nothing: [0]Ancestor = .{};

    /// A vtable's that has no State, and answers for none: one that a test writes by hand.
    pub const none: Ancestry = .{ .proven = @ptrCast(&nothing), .len = 0 };

    // inline: every function that asks an object for its state reads the table, and a call in it, which LLVM would copy (`hot`), makes another function
    // of it to the counted profile: a quarter of the counts were lost by it. Copied here, it is the field that it stands for.
    pub inline fn entries(self: Ancestry) []const Ancestor {
        return @as([*]const Ancestor, @ptrCast(self.proven))[0..self.len];
    }
};

/// Whether a derived State may leave `State` out (`Ancestor.absent`): the
/// generated State says so (`may_be_absent`, from its impl's InternalState;
/// runtime.FlattenedState). False for a hand-written State.
fn mayBeAbsent(comptime State: type) bool {
    return @typeInfo(State) == .@"struct" and @hasDecl(State, "may_be_absent") and State.may_be_absent;
}

/// How many levels lie below `State` in its own ancestry: its `base`, that one's
/// `base`, ... down to the root. `State` sits this many entries from the END of every
/// ancestry it appears in (`Instance.stateAs`).
pub fn depthOf(comptime State: type) usize {
    return comptime depth: {
        // (The call alone may be the one that is too many: `ancestorsOf`.)
        @setEvalBranchQuota(100_000);
        break :depth ancestorsOf(State).len - 1;
    };
}

/// Walk `State` and every `base` beneath it, accumulating byte offsets.
///
/// Entry 0 is the type itself at offset 0; each further entry adds the
/// `@offsetOf(.., "base")` of the level above. This is what retires the
/// derived-to-base pun: `getState` assumed every one of these offsets was 0, which
/// auto layout does not guarantee (see tests/dom/state_layout_test.zig).
///
/// A level that implements its base interface without nesting that
/// interface's State (`absent_base`, runtime.FlattenedState) is followed by
/// that State as an entry with no bytes (`Ancestor.absent`): the ancestry
/// stays the interface's whole inheritance chain, which is what the brand
/// check reads, and every State keeps its place from the end. Such a State
/// must be the root of its own chain and allow it (`mayBeAbsent`), so
/// `stateAs` tests for it only where it reads such a State.
///
/// The build ends here if a table is one in which that read would not find what
/// a scan finds (`faultOf`).
pub fn ancestorsOf(comptime State: type) Ancestry {
    comptime {
        // Whoever asks first for a State's table pays for those of all States below it, out of the one allowance that its own caller began with: which caller that is goes by
        // the order in which the compiler meets them.
        @setEvalBranchQuota(100_000);
        var list: []const Level = &.{};
        var Cur: type = State;
        var off: usize = 0;
        while (true) {
            // (The State's own depth is by this very table: as many as come after it.)
            list = list ++ [_]Level{.{ .entry = .{ .id = typeId(Cur), .offset = off }, .depth = if (Cur == State) undefined else depthOf(Cur) }};
            if (!@hasField(Cur, "base")) break;
            const Base = @FieldType(Cur, "base");
            if (Base == void) {
                if (!@hasDecl(Cur, "absent_base")) break;
                const Absent = Cur.absent_base orelse break;
                if (@hasField(Absent, "base") and @FieldType(Absent, "base") != void)
                    @compileError(@typeName(Absent) ++ " is not nested by " ++ @typeName(Cur) ++ " and has a base State of its own: only a chain's root State can be left out");
                if (!mayBeAbsent(Absent))
                    @compileError(@typeName(Absent) ++ " is not nested by " ++ @typeName(Cur) ++ ", and its impl does not allow it: its InternalState must declare `pub const may_be_absent = true` (every reader of that State then expects `stateAs` to answer null for such an instance)");
                list = list ++ [_]Level{.{ .entry = .{ .id = typeId(Absent), .offset = Ancestor.absent }, .depth = depthOf(Absent) }};
                break;
            }
            off += @offsetOf(Cur, "base");
            Cur = Base;
        }
        var levels = list[0..list.len].*;
        levels[0].depth = levels.len - 1;
        if (faultOf(&levels)) |what| @compileError("the ancestry of " ++ @typeName(State) ++ ": " ++ what);
        var made: [levels.len]Ancestor = undefined;
        for (&made, levels) |*entry, level| entry.* = level.entry;
        const table = made;
        return .{ .proven = @ptrCast(&table), .len = table.len };
    }
}

/// An attribute of an interface that answers one and the same value for as long as its object lives (`VTable.kept_answer`).
pub const KeptAnswer = struct {
    /// Its name in the interface.
    attribute: []const u8,
    /// The answer of `instance`, BORROWED from it; null where it has none yet.
    of: *const fn (instance: *Instance) ?@import("engine").JSValue,
};

/// VTable with function pointers for method dispatch
///
/// Each WebIDL interface has its own VTable populated at comptime.
/// The VTable contains:
/// - deinit: Cleanup function called by GC (points to interface's deinit function)
/// - fns: Map from Method enum to function pointers
pub const VTable = struct {
    /// The interface's WebIDL name, e.g. "Performance", "HTMLDivElement".
    ///
    /// Carried here so an instance can name its own interface in O(1). The V8
    /// binding layer previously recovered this by comparing the vtable address
    /// against a hand-maintained chain of `if (vt == &interfaces.X.vtable)`
    /// branches, which covered 139 of 1,263 interfaces and silently answered
    /// "Element" for the other 1,124 - so `window.performance` was an Element
    /// with no `now()`. A name the interface already knows should not be
    /// re-derived by a lookup table that can fall out of date.
    name: []const u8,

    /// `interfaceKey(name)`, made at compile time by `buildVTable`: what an
    /// engine's adapter keeps for each interface - the template its objects
    /// are made from, what its wrapper cache must know - is found by it, with
    /// no string hashed or compared (lane node650: two look-ups by name for
    /// every wrapper made). 0 - the default, a hand-written vtable's - has no
    /// key: its name is looked up.
    interface_key: u32 = 0,

    /// This interface's state ancestry, innermost first. Empty until codegen emits
    /// it, which is why `stateAs` reports "unknown" rather than guessing.
    ancestors: Ancestry = .none,

    /// Size and alignment of this interface's state.
    ///
    /// `Instance.deinit` holds a `*Instance` and nothing else, so without these it
    /// cannot return the state to the right free list and every discarded node's
    /// state is retained to process exit - the whole of Phase 6's measured 21.4 MB
    /// over 10,000 elements.
    ///
    /// Defaulted to zero so a hand-written vtable still compiles; zero means "do
    /// not recycle", which is the safe reading. `buildVTable` fills them in from
    /// the State type it already receives, so no codegen change is needed.
    state_size: usize = 0,
    state_align: usize = 0,

    /// Whether this type's wrapper owns a counted reference (refcount design
    /// 2.1): `&runtime.lifetime.node` for a node type, null - the default, and
    /// today's path: the wrapper owns the instance outright, and the
    /// collector frees it through `gc.onObjectFreed` - for every other type.
    /// `buildVTable` fills it at comptime (`lifetime.countedOf`); the adapter
    /// reaches it only through `runtime.lifetime`.
    counted: ?*const @import("lifetime.zig").Counted = null,

    /// The nodes an instance of this type holds for script, named to the
    /// engine's collector while it marks (the wrapper redesign's P6,
    /// tmp/redesign/wrapper-redesign-design.md 3.3 and 4.4 "Holders"):
    /// Blink's holders trace their `Member<Node>`s, WebKit's
    /// `visitNodesInGCThread`. Null - the default - for a type that holds
    /// none. `buildVTable` fills it at comptime from a
    /// `pub fn traceHeldNodes(instance, tracer)` on any level's InternalState
    /// (`lifetime.heldNodesOf`). Runs INSIDE the collection's atomic pause:
    /// read-only, no allocation, no engine operation but the walk's
    /// (dom.wrapper_tracing). The adapter calls it from a holder wrapper's
    /// anchor, and the walk for a node that holds nodes.
    trace_held_nodes: ?*const fn (*Instance, *@import("engine").Tracer) void = null,

    /// The object an instance of this type goes with (`lifetime.rootOf`), for a
    /// type some of whose instances are a part of another object: a stream's
    /// controller, the reader a pipe took for itself. Null - the default - for a
    /// type whose instances are nobody's part. `buildVTable` fills it at comptime
    /// from a `pub fn rootOf(instance)` on an InternalState
    /// (`lifetime.rootFinderOf`).
    root_of: ?*const fn (*Instance) *Instance = null,

    /// The attribute whose answer an object of this type has from its construction to its end, one and the same (ImageData's `data`): the
    /// engine may keep it with the object's wrapper and read it there. Null - the default - for a type that has none. `buildVTable` fills it
    /// at comptime from a `pub const kept_answer: runtime.KeptAnswer` on any level's InternalState (`lifetime.keptAnswerOf`; GitHub #2015).
    kept_answer: ?*const KeptAnswer = null,

    /// How many of its traced edges a wrapper of this type has a place for
    /// (engine.TracedSlot.field, `lifetime.tracedFieldsOf`).
    traced_fields: u8 = 0,

    /// This type's DOM steps - insertion, removing, children changed,
    /// post-connection, moving and cloning (dom.node_steps.Steps) - composed
    /// at comptime, base first, from every level of its State chain whose
    /// impl's InternalState declares `pub const node_steps` (`nodeStepsOf`,
    /// as `trace_held_nodes` is found); null - the default - for a type that
    /// declares none: a div, a span, a Text. The DOM's insert and remove
    /// algorithms read it once per node, the dispatch of Blink's virtual
    /// Node::InsertedInto and WebKit's Node::insertionSteps (GitHub #653,
    /// #676; lane ins653). Opaque here: runtime names no DOM type, and
    /// dom.node_steps casts it.
    node_steps: ?*const anyopaque = null,

    /// How a node of this type is freed without its destruction chain, when
    /// the node's own words allow it (dom.plain_teardown.Plain): composed at
    /// comptime from what every level of its State chain declares, and null -
    /// the default - when one level declares nothing (`plainTeardownOf`: an
    /// allowlist; GitHub #680, lane parse2). Opaque here, as `node_steps` is.
    plain_teardown: ?*const anyopaque = null,

    /// Whether an instance of this type - no node - has nothing to end, for
    /// the one that lets its storage go: then its destruction chain would
    /// give nothing back and tell nobody anything, and it is freed without
    /// it (engines/v8 wrapper_cache.zig `endPlainly`). Composed at comptime
    /// from what every level of its State chain answers, and null - the
    /// default - when one level answers nothing (`endsPlainlyOf`: an
    /// allowlist; GitHub #650). With true, a hold of an engine value or of a
    /// node the instance had is let go of already (a level's `letGo`), so the
    /// caller frees it; with false, nothing was done. It runs no script and
    /// frees nothing: a tree that it leaves with no hold waits in the agent's
    /// queue. On the agent's thread, outside a collection. `queue` is the
    /// agent's where the caller ends what is left with it (gc.DeferredTeardown.
    /// takeLastHold), and null where a hold is given back there and then.
    ends_plainly: ?*const fn (*Instance, queue: ?*@import("gc_integration.zig").DeferredTeardown) bool = null,

    /// `ends_plainly` for a row of objects of this interface, which leave their
    /// storage with their realm as they end (`Keeper`): how many ended, from
    /// the first one on, up to one that has something to end or whose word names
    /// something of the engine's other than its place in `named`, what the
    /// engine knew each by. Null - the default - for an interface whose dead leave no
    /// storage with their realm (`endsRowOf`, `keeps_storage`).
    ends_row: ?*const fn ([]const *Instance, named: []const *const anyopaque, *@import("dead_storage.zig").DeadObjectStorage.Keeper, queue: ?*@import("gc_integration.zig").DeferredTeardown) usize = null,

    /// Whether an object of this interface is its wrapper's alone: no list, no
    /// cache and no observer keeps one weakly and asks it whether its wrapper is
    /// gone (instance_lifecycle.isCleanedUpOrCollected; dead_objects.lone). The
    /// adapter then leaves a dead one untouched until its end (engines/v8
    /// wrapper_cache.zig `Cell.Bits.lone`). False - the default, and the safe
    /// answer - for one whose slot says at once that its wrapper is gone.
    lone: bool = false,

    /// Asks the processor for what `ends_plainly` will write beside the State
    /// of an object whose turn is some objects away: a block of its own that a
    /// level gives back (`endsAheadOf`, a URL's text; GitHub #829). Null - the
    /// default - where no level says that it has one. It only reads the State,
    /// of an object that stands.
    ends_ahead: ?*const fn (*const Instance) void = null,

    /// Whether the storage of a dead object of this interface stays with its
    /// realm for the next one, and where: its place, from 1 on, among the
    /// interfaces that do (dead_objects.zig, GitHub #650); 0 - the default -
    /// for the heap.
    keeps_storage: u8 = 0,

    /// Cleanup function (called by GC finalizer)
    /// Points directly to the interface's deinit function
    /// Signature: fn(instance: *Instance) void
    deinit: ?*const fn (*Instance) void,

    /// Type-erased pointer to the delegates struct
    /// The actual type is known at compile time by each interface
    /// Access methods using getMethod() with the delegates type
    methods_ptr: *const anyopaque, // KEEP: Polymorphic method table - type known at interface level

    /// Get a method function pointer by name using compile-time reflection
    /// Usage: vtable.getMethod(DelegatesType, "methodName")
    pub inline fn getMethod(
        self: *const VTable,
        comptime DelegatesType: type,
        comptime method_name: []const u8,
    ) ?*const anyopaque {
        const delegates_ptr: *const DelegatesType = @ptrCast(@alignCast(self.methods_ptr));

        // Check if the method exists at compile time
        if (!@hasField(DelegatesType, method_name)) {
            return null;
        }

        const method_fn = @field(delegates_ptr.*, method_name);
        return @ptrCast(method_fn);
    }
};

/// Method enumeration - all possible WebIDL operations
///
/// This enum covers all operations across all WebIDL interfaces.
/// Not every interface implements every method - the VTable's MethodMap
/// will contain null for unimplemented methods.
///
/// Naming convention:
/// - Getters: get_{attributeName}
/// - Setters: set_{attributeName}
/// - Methods: call_{methodName}
/// - Constructors: construct
pub const Method = enum {
    // === EventTarget operations ===
    call_addEventListener,
    call_removeEventListener,
    call_dispatchEvent,
    call_when,

    // === Event getters (readonly attributes) ===
    get_type,
    get_target,
    get_srcElement,
    get_currentTarget,
    get_eventPhase,
    get_bubbles,
    get_cancelable,
    get_defaultPrevented,
    get_composed,
    get_isTrusted,
    get_timeStamp,

    // === Event getters/setters (read-write attributes) ===
    get_cancelBubble,
    set_cancelBubble,
    get_returnValue,
    set_returnValue,

    // === Event operations ===
    call_stopImmediatePropagation,
    call_initEvent,
    call_composedPath,
    call_stopPropagation,
    call_preventDefault,

    // === Node getters (readonly attributes) ===
    get_nodeType,
    get_nodeName,
    get_baseURI,
    get_isConnected,
    get_ownerDocument,
    get_parentNode,
    get_parentElement,
    get_childNodes,
    get_firstChild,
    get_lastChild,
    get_previousSibling,
    get_nextSibling,

    // === Node getters/setters (read-write attributes) ===
    get_nodeValue,
    set_nodeValue,
    get_textContent,
    set_textContent,

    // === Node methods ===
    call_getRootNode,
    call_hasChildNodes,
    call_normalize,
    call_cloneNode,
    call_isEqualNode,
    call_isSameNode,
    call_compareDocumentPosition,
    call_contains,
    call_lookupPrefix,
    call_lookupNamespaceURI,
    call_isDefaultNamespace,
    call_insertBefore,
    call_appendChild,
    call_replaceChild,
    call_removeChild,

    // === Element getters ===
    get_namespaceURI,
    get_prefix,
    get_localName,
    get_tagName,
    get_id,
    get_className,
    get_classList,
    get_slot,
    get_attributes,

    // === Element setters ===
    set_id,
    set_className,
    set_slot,

    // === Element methods ===
    call_hasAttributes,
    call_getAttributeNames,
    call_getAttribute,
    call_getAttributeNS,
    call_setAttribute,
    call_setAttributeNS,
    call_removeAttribute,
    call_removeAttributeNS,
    call_toggleAttribute,
    call_hasAttribute,
    call_hasAttributeNS,
    call_getAttributeNode,
    call_getAttributeNodeNS,
    call_setAttributeNode,
    call_setAttributeNodeNS,
    call_removeAttributeNode,
    call_attachShadow,
    call_closest,
    call_matches,
    call_webkitMatchesSelector,
    call_getElementsByTagName,
    call_getElementsByTagNameNS,
    call_getElementsByClassName,
    call_insertAdjacentElement,
    call_insertAdjacentText,

    // === HTMLElement getters/setters ===
    get_title,
    set_title,
    get_lang,
    set_lang,
    get_dir,
    set_dir,
    get_hidden,
    set_hidden,
    get_inert,
    set_inert,
    call_click,
    call_focus,
    call_blur,

    // === Document methods ===
    call_createElement,
    call_createElementNS,
    call_createTextNode,
    call_createComment,
    call_createDocumentFragment,
    call_getElementById,
    call_querySelector,
    call_querySelectorAll,

    // === Constructor ===
    construct,

    // Placeholder for future methods
    // Add more as WebIDL interfaces are generated
};

/// Method function pointer map
///
/// Maps Method enum values to type-erased function pointers.
/// Uses std.EnumArray for O(1) lookup by Method enum.
///
/// Example usage:
///   var map = MethodMap.initFill(null);
///   map.set(.call_appendChild, @ptrCast(&Node.call_appendChild));
///   const fn_ptr = map.get(.call_appendChild);
pub const MethodMap = std.EnumArray(Method, ?*const anyopaque);

// Compile-time verification
comptime {
    // Verify Instance is exactly 24 bytes (2 pointers on 64-bit)
    const instance_size = @sizeOf(Instance);
    if (instance_size != 24) {
        @compileError(std.fmt.comptimePrint(
            "Instance must be exactly 24 bytes, got {d} bytes",
            .{instance_size},
        ));
    }

    // Verify Instance fields are correctly sized
    const vtable_size = @sizeOf(*const VTable);
    const state_size = @sizeOf(*anyopaque);
    if (vtable_size != 8 or state_size != 8) {
        @compileError("Pointer sizes unexpected - expected 8 bytes each on 64-bit");
    }
}

// Instance's tests: tests/runtime/ (browser_scope_allocators_test.zig,
// instance_initialization_test.zig, slab_generation_test.zig).
