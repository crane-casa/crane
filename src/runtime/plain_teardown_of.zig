//! `VTable.plain_teardown` at comptime (lane parse2, GitHub #680): how a node type whose teardown
//! has nothing to do but give back what every node of it holds is freed without running its
//! destruction chain.
//!
//! AN ALLOWLIST. A type is plain only when EVERY level of its State chain declares it, on its
//! impl's InternalState: `pub const plain_teardown: dom.plain_teardown.Level = ...` says what that
//! level's own teardown does. The default - a level that says nothing, one whose generated State
//! has fields but the objects its [SameObject] attributes answer, a hand-written State - is null,
//! and the type goes through its destruction chain as every other does. A level whose state is a
//! block of its own is named to `compose` (`Shape.blocks`), which knows from the declaration
//! whether a new object has one. A level that later owns something to free takes its declaration
//! away; a Debug build checks every plain free against the chain (dom.plain_teardown's audit).

const std = @import("std");
const Instance = @import("instance.zig").Instance;

/// What a composed teardown is told of the State it is for, beside its levels' declarations.
pub const Shape = struct {
    /// The State block.
    size: usize,
    alignment: usize,
    /// Per level, in the order the declarations are given (base first): whether the level's state
    /// is kept in the State block, so that the chain has a live bit for it (runtime.OwnState).
    kept: []const bool,
    /// Where in the State block the generated levels keep the objects their [SameObject]
    /// attributes answer (`own.cached_*`, `?*Instance`), once something read them: the chain ends
    /// each one's edge (dom.same_object_cache.end).
    objects: []const usize,
    /// Per level, as `kept`: where in the State block the level points at its state, for one whose
    /// state is a block of its own (`own._internal`); null for any other. Once there is such a
    /// block its level's teardown frees it.
    blocks: []const ?usize,
    /// Per level, as `kept`: where in the State block the level's state is, for one kept there; null for any other.
    states: []const ?usize,
};

/// The VTable's `plain_teardown` for an interface whose generated State is `State`: its levels'
/// declarations, joined BASE FIRST by the declarations' own type (`T.compose`,
/// dom.plain_teardown.Level): runtime names no DOM type. Null when a level declares none, or when
/// `compose` answers null.
pub fn plainTeardownOf(comptime State: type) ?*const anyopaque {
    comptime {
        const levels = levelsOf(State) orelse return null;
        const T = @TypeOf(levels[0].internal.plain_teardown);
        var values: [levels.len]T = undefined;
        var kept: [levels.len]bool = undefined;
        var blocks: [levels.len]?usize = undefined;
        var states: [levels.len]?usize = undefined;
        // `levels` is most derived first: the composition runs base first.
        var objects: []const usize = &.{};
        for (levels, 0..) |level, i| {
            if (@TypeOf(level.internal.plain_teardown) != T) @compileError("plain_teardown of two types in one State chain: " ++ @typeName(level.internal));
            values[levels.len - 1 - i] = level.internal.plain_teardown;
            kept[levels.len - 1 - i] = level.kept;
            blocks[levels.len - 1 - i] = level.block;
            states[levels.len - 1 - i] = level.state;
            objects = objects ++ level.objects;
        }
        const final_values = values;
        const final_kept = kept;
        const final_objects = objects[0..objects.len].*;
        const final_blocks = blocks;
        const final_states = states;
        const composed = T.compose(&final_values, .{
            .size = @sizeOf(State),
            .alignment = @alignOf(State),
            .kept = &final_kept,
            .objects = &final_objects,
            .blocks = &final_blocks,
            .states = &final_states,
        }) orelse return null;
        const Holder = struct {
            const plain = composed;
        };
        return @ptrCast(&Holder.plain);
    }
}

/// The InternalState types of `State`'s chain, most derived first, when every level declares
/// `plain_teardown` - the level it leaves out (`FlattenedState.absent_base`: a node's EventTarget)
/// among them; null when one does not. What a test reads a type's levels by.
pub fn declaringLevels(comptime State: type) ?[]const type {
    comptime {
        const levels = levelsOf(State) orelse return null;
        var types: [levels.len]type = undefined;
        for (levels, 0..) |level, i| types[i] = level.internal;
        const final = types;
        return &final;
    }
}

const Level = struct {
    /// The level's impl InternalState.
    internal: type,
    kept: bool,
    objects: []const usize,
    block: ?usize,
    state: ?usize,
};

fn levelsOf(comptime State: type) ?[]const Level {
    comptime {
        var found: []const Level = &.{};
        var Cur: type = State;
        var absent = false;
        // Where `Cur` starts in the State block.
        var at: usize = 0;
        while (true) {
            // hasdecl: a generated State level (runtime.FlattenedState declares internal_state pub; a hand-written State does not)
            if (@typeInfo(Cur) != .@"struct" or !@hasDecl(Cur, "internal_state")) return null;
            const Internal = Cur.internal_state orelse return null;
            // hasdecl: a level's impl InternalState (src/webidl/impls/*.zig, dom.character_data.Head) - the plain node types declare plain_teardown pub, every other one has none
            if (@typeInfo(Internal) != .@"struct" or !@hasDecl(Internal, "plain_teardown")) return null;
            const Own = @FieldType(Cur, "own");
            const own_at = at + @offsetOf(Cur, "own");
            const block: ?usize = switch (Cur.internal_kind) {
                // Kept by value in the State, or with nothing to keep.
                .embedded, .empty => null,
                .pointer => own_at + @offsetOf(Own, "_internal"),
                .none => return null,
            };
            // Fields the generated State keeps beside it: nobody declared what a mixin's hold, nor what
            // the level's own do but the objects of its [SameObject] attributes.
            if (@sizeOf(@FieldType(Cur, "mixins")) != 0) return null;
            const objects = objectsOf(Own, own_at) orelse return null;
            const kept = !absent and Cur.internal_kind == .embedded;
            found = found ++ [_]Level{.{ .internal = Internal, .kept = kept, .objects = objects, .block = block, .state = if (kept) at + @offsetOf(Cur, "_embedded") else null }};
            const Base = @FieldType(Cur, "base");
            if (Base != void) {
                at += @offsetOf(Cur, "base");
                Cur = Base;
                continue;
            }
            // The chain's root. The interface above it that it nests no State of is a level too:
            // its teardown is part of the chain.
            if (absent) break;
            Cur = Cur.absent_base orelse break;
            absent = true;
        }
        const final = found[0..found.len].*;
        return &final;
    }
}

/// Where the [SameObject] attributes' objects of a level's own fields, `Own` at `at`, are kept;
/// null when it has a field that is anything else, but the pointer to its impl's state.
fn objectsOf(comptime Own: type, comptime at: usize) ?[]const usize {
    comptime {
        var found: []const usize = &.{};
        const info = @typeInfo(Own).@"struct";
        for (info.field_names, info.field_types) |name, Field| {
            if (@sizeOf(Field) == 0 or std.mem.eql(u8, name, "_internal")) continue;
            // The slab generation of the object kept beside it, a live collection's.
            if (Field == u64 and std.mem.startsWith(u8, name, "cached_") and std.mem.endsWith(u8, name, "_generation")) continue;
            if (Field != ?*Instance or !std.mem.startsWith(u8, name, "cached_")) return null;
            found = found ++ [_]usize{at + @offsetOf(Own, name)};
        }
        const final = found[0..found.len].*;
        return &final;
    }
}
