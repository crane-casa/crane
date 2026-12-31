//! `VTable.ends_plainly` at comptime (GitHub #650): whether an object that is no node, dead, has nothing to end.
//!
//! Most objects a page drops hold nothing: an Event nothing was dispatched at has a type of a few bytes in its own State,
//! a time and some flags. Its destruction chain then finds that out word by word, through the interfaces' `deinit`s. The
//! answer here is the same words read once, and the one that lets the storage go frees it without the chain
//! (engines/v8 wrapper_cache.zig `endPlainly`; a node's is dom.plain_teardown's, by plain_teardown_of.zig).
//!
//! AN ALLOWLIST. A type has an answer only when EVERY level of its State chain gives one, on its impl's InternalState:
//!
//!     pub fn endsPlainly(state: anytype) bool
//!
//! with the level's own State - `state.own` the generated fields, `state._embedded` the impl's - which says true only when
//! that level's part of the chain would give nothing back and tell nobody anything. The default is null and the
//! destruction chain: for a level that says nothing, one with a mixin's fields (nobody answers for them), a hand-written
//! State, and a counted type, whose end is its counts'. A level whose state is in a block of its own, which has to be freed,
//! says yes for an object that never needed one.
//!
//! A level that never holds anything - a DOMRect's four numbers - says so by `HoldsNothing`, which reads it off the types.
//!
//! What a level holds of the engine's, one cell that nothing else names - a CustomEvent's detail - is no reason to say
//! false, when the level says how it is let go of:
//!
//!     pub fn letGo(state: anytype) void
//!
//! called once every level has said true, on the agent's thread and outside a collection. It runs no script and tells nobody
//! anything. Of the heap's it may give back what is the object's alone and named by nothing else, a URL's one block of text
//! (GitHub #829), and it leaves the State as one that never held anything: the Debug build's chain comes after it.
//!
//! A counted reference on a node may be the node's last. A level that holds one is given the agent's queue of dead trees too,
//!
//!     pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown) void
//!
//! which takes a last reference over, to end it with the others of the same run (`takeLastHold`; GitHub #947): an event's
//! target (dom.event_dispatch). Null is an end by itself, which gives the reference back. And one whose hold is counted in its
//! Browser's tables - a MutationRecord's of an attribute's name - is told whose State it is, `instance: *Instance`, after that.
//!
//! Such a block is written once more as it goes back, long after the object was used, and the one that ends a run of objects asks the
//! processor for it some objects ahead (`VTable.ends_ahead`), where the level says which it is:
//!
//!     pub fn askAhead(state: anytype) void
//!
//! A level that is given a field is asked about it by the compiler: an answer begins with the fields it was written for
//! (`knowsFields`). And a Debug build runs the chain beside every plain end, and fails when that gives a block back.

const std = @import("std");
const Instance = @import("instance.zig").Instance;
const DeferredTeardown = @import("gc_integration.zig").DeferredTeardown;
const DeadObjectStorage = @import("dead_storage.zig").DeadObjectStorage;

/// `T` has the fields `names` and no other: what an `endsPlainly` was written for. One added to `T` does not compile until
/// it is either asked about there or named as holding nothing.
pub fn knowsFields(comptime T: type, comptime names: []const []const u8) void {
    comptime {
        @setEvalBranchQuota(20_000);
        for (@typeInfo(T).@"struct".field_names) |field| {
            for (names) |name| {
                if (std.mem.eql(u8, field, name)) break;
            } else @compileError(@typeName(T) ++ "." ++ field ++ " is a field its endsPlainly does not know (runtime.VTable.ends_plainly): ask about it there, or name it as one that holds nothing");
        }
        for (names) |name| if (!@hasField(T, name)) @compileError(@typeName(T) ++ " has no field " ++ name ++ " any more: its endsPlainly names it");
    }
}

/// The `endsPlainly` of a level that never holds anything, for its InternalState to declare:
///
///     pub const endsPlainly = runtime.HoldsNothing(&.{}).endsPlainly;
///
/// Its generated fields, and what its impl keeps in the State, are values - numbers, booleans, enumerations, and structs of
/// them - or named in `borrowed`: a text or an object that is another's. A field that is neither does not compile. An object
/// that needed the block of its impl's own (`own._internal`) holds that, and says no.
pub fn HoldsNothing(comptime borrowed: []const []const u8) type {
    return struct {
        pub fn endsPlainly(state: anytype) bool {
            comptime {
                @setEvalBranchQuota(20_000);
                const State = @typeInfo(@TypeOf(state)).pointer.child;
                for (borrowed) |name| if (!@hasField(@FieldType(State, "own"), name)) @compileError(@typeName(State) ++ " has no generated field " ++ name ++ " any more: its HoldsNothing names it");
                for ([_]type{ @FieldType(State, "own"), @FieldType(State, "_embedded") }) |Part| {
                    if (@typeInfo(Part) != .@"struct") continue;
                    const fields = @typeInfo(Part).@"struct";
                    each: for (fields.field_names, fields.field_types) |name, Field| {
                        // The block of its own, asked for below.
                        if (std.mem.eql(u8, name, "_internal")) continue;
                        for (borrowed) |known| if (std.mem.eql(u8, name, known)) continue :each;
                        if (!isValue(Field)) @compileError(@typeName(Part) ++ "." ++ name ++ " is no value: the level holds something, and says what is to be asked of it in an endsPlainly of its own (runtime.VTable.ends_plainly)");
                    }
                }
            }
            if (comptime @hasField(@TypeOf(state.own), "_internal")) return state.own._internal == null;
            return true;
        }
    };
}

/// Whether a `T` is nothing but its bits: there is nobody to give it back to.
fn isValue(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .@"enum", .void => true,
        .optional => |optional| isValue(optional.child),
        .array => |array| isValue(array.child),
        .@"struct" => |fields| for (fields.field_types) |Field| {
            if (!isValue(Field)) break false;
        } else true,
        else => false,
    };
}

/// The VTable's `ends_plainly` for an interface whose generated State is `State`.
pub fn endsPlainlyOf(comptime State: type) ?*const fn (*Instance, ?*DeferredTeardown) bool {
    if (comptime !everyLevelAnswers(State)) return null;
    return &struct {
        fn ends(instance: *Instance, queue: ?*DeferredTeardown) bool {
            const state: *State = @ptrCast(@alignCast(instance.state));
            if (!levelsEnd(State, state)) return false;
            levelsLetGo(State, state, queue, instance);
            return true;
        }
    }.ends;
}

/// The VTable's `ends_row` for an interface whose generated State is `State`, null when its objects do not end so. What the
/// levels say stands in the loop itself, and the State's size with it: a TreeWalker that a page makes and drops takes 1,676
/// instructions with it for 1,774 with a call through a pointer for each, an Event 2,021 for 2,094, an XPathResult 4,290 for 4,448
/// (linux, release cranes, in a timer; GitHub #973).
pub fn endsRowOf(comptime State: type) ?*const fn ([]const *Instance, []const *const anyopaque, *DeadObjectStorage.Keeper, ?*DeferredTeardown) usize {
    if (comptime !everyLevelAnswers(State)) return null;
    return &struct {
        fn end(instances: []const *Instance, named: []const *const anyopaque, keeper: *DeadObjectStorage.Keeper, queue: ?*DeferredTeardown) usize {
            // (Its own, which nothing that the levels call can reach.)
            var own = keeper.*;
            defer keeper.* = own;
            for (instances, named, 0..) |instance, name, ended| {
                const state: *State = @ptrCast(@alignCast(instance.state));
                // (`Instance.engineWord`, which asks whether it is a node.)
                const word = (@as([*]align(1) const ?*anyopaque, @ptrCast(state)) - 1)[0];
                if (word != null and word != name) return ended;
                if (!levelsEnd(State, state)) return ended;
                levelsLetGo(State, state, queue, instance);
                if (comptime @import("builtin").mode == .debug) auditPlainEnd(instance);
                own.keepObjectOf(State, instance, state);
            }
            return instances.len;
        }
    }.end;
}

/// Debug builds: the destruction chain of `instance`, about to be freed without it, gives no block back. (A level that is given a
/// field to end is told so by the compiler: `knowsFields`.)
pub fn auditPlainEnd(instance: *Instance) void {
    const deinit = instance.vtable.deinit orelse return;
    const heap = @import("browser_scope.zig").BrowserScope.ofInstance(instance).existingHeapEngine() orelse return deinit(instance);
    // (Another thread of the Browser's looks at an end of its own: this one is not looked at.)
    if (!heap.watchFrees()) return;
    deinit(instance);
    const freed = heap.endFreeWatch();
    if (freed != 0) std.debug.panic("plain_end_of: a {s} was to be freed with no teardown, and its own gave back {d} block(s): a level of its State chain owns something its endsPlainly does not ask about", .{ instance.vtable.name, freed });
}

/// The VTable's `ends_ahead` for an interface whose generated State is `State`: null when its objects do not end so, or no level says
/// `askAhead`.
pub fn endsAheadOf(comptime State: type) ?*const fn (*const Instance) void {
    if (comptime !everyLevelAnswers(State) or !anyLevelAsksAhead(State)) return null;
    return &struct {
        fn ask(instance: *const Instance) void {
            const state: *const State = @ptrCast(@alignCast(instance.state));
            levelsAskAhead(State, state);
        }
    }.ask;
}

inline fn levelsAskAhead(comptime State: type, state: *const State) void {
    const Internal = State.internal_state.?;
    // hasdecl: a level's impl InternalState (URL's) - one that gives a block back at a plain end declares askAhead pub, every other one has none
    if (comptime @hasDecl(Internal, "askAhead")) Internal.askAhead(state);
    if (comptime @FieldType(State, "base") != void) levelsAskAhead(@FieldType(State, "base"), &state.base);
}

fn anyLevelAsksAhead(comptime State: type) bool {
    comptime {
        // hasdecl: as in levelsAskAhead
        if (@hasDecl(State.internal_state.?, "askAhead")) return true;
        return @FieldType(State, "base") != void and anyLevelAsksAhead(@FieldType(State, "base"));
    }
}

/// Base first, as the levels were made.
inline fn levelsEnd(comptime State: type, state: *const State) bool {
    if (comptime @FieldType(State, "base") != void) if (!levelsEnd(@FieldType(State, "base"), &state.base)) return false;
    return State.internal_state.?.endsPlainly(state);
}

/// The derived level's first, as the destruction chain goes.
inline fn levelsLetGo(comptime State: type, state: *State, queue: ?*DeferredTeardown, instance: *Instance) void {
    const Internal = State.internal_state.?;
    // hasdecl: a level's impl InternalState (CustomEvent's) - one that holds something of the engine's, or a node, declares letGo pub, every other one has none
    if (comptime @hasDecl(Internal, "letGo")) {
        // In line: a call of its own for each level was a quarter of what an event's two answers take.
        switch (comptime @typeInfo(@TypeOf(Internal.letGo)).@"fn".param_types.len) {
            1 => @call(.always_inline, Internal.letGo, .{state}),
            2 => @call(.always_inline, Internal.letGo, .{ state, queue }),
            else => @call(.always_inline, Internal.letGo, .{ state, queue, instance }),
        }
    }
    if (comptime @FieldType(State, "base") != void) levelsLetGo(@FieldType(State, "base"), &state.base, queue, instance);
}

fn everyLevelAnswers(comptime State: type) bool {
    comptime {
        if (@import("lifetime.zig").countedOf(State) != null) return false;
        var Cur: type = State;
        while (true) {
            // hasdecl: a generated State level (runtime.FlattenedState declares internal_state pub; a hand-written State does not)
            if (@typeInfo(Cur) != .@"struct" or !@hasDecl(Cur, "internal_state")) return false;
            const Internal = Cur.internal_state orelse return false;
            // hasdecl: a level's impl InternalState (dom.event_dispatch.EventState) - one whose objects may end plainly declares endsPlainly pub, every other one has none
            if (@typeInfo(Internal) != .@"struct" or !@hasDecl(Internal, "endsPlainly")) return false;
            switch (Cur.internal_kind) {
                // One with a block of its own says yes only for an object that never needed it (UIEvent's `_internal`).
                .embedded, .empty, .pointer => {},
                .none => return false,
            }
            if (@sizeOf(@FieldType(Cur, "mixins")) != 0 or Cur.absent_base != null) return false;
            const Base = @FieldType(Cur, "base");
            if (Base == void) return true;
            Cur = Base;
        }
    }
}
