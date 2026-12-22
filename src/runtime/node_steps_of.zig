//! `VTable.node_steps` at comptime (lane ins653, GitHub #653/#676, [ruling ins653-2]): a node
//! type's DOM steps, composed from every level of its State chain.

/// The VTable's `node_steps` for an interface whose generated State is `State`: the value of
/// `pub const node_steps` on every level's impl InternalState that declares it, found through the
/// generated State's `internal_state` (runtime.FlattenedState) - so nothing names an impl - and
/// joined BASE FIRST by the
/// declaration's own type (`T.compose`, dom.node_steps.Steps): runtime names no DOM type. Null
/// when no level declares any - the default, pinned by tests/runtime/ins653_node_steps_of_test.zig.
/// One level's declaration is used as it is; two or more are composed.
pub fn nodeStepsOf(comptime State: type) ?*const anyopaque {
    comptime {
        const levels = declaringLevels(State);
        if (levels.len == 0) return null;
        const Steps = @TypeOf(levels[0].node_steps);
        var values: [levels.len]Steps = undefined;
        // `levels` is most derived first: the composition runs base first.
        for (levels, 0..) |Level, i| {
            if (@TypeOf(Level.node_steps) != Steps) @compileError("node_steps of two types in one State chain: " ++ @typeName(Level));
            values[levels.len - 1 - i] = Level.node_steps;
        }
        const final = values;
        const Holder = struct {
            const steps: Steps = if (final.len == 1) final[0] else Steps.compose(&final);
        };
        return @ptrCast(&Holder.steps);
    }
}

/// The InternalState types of `State`'s chain that declare `node_steps`, most derived first,
/// each once.
pub fn declaringLevels(comptime State: type) []const type {
    comptime {
        var found: []const type = &.{};
        var Level: type = State;
        while (true) {
            if (@typeInfo(Level) != .@"struct") break;
            // The level's impl InternalState, whatever its kind (FlattenedState.internal_state):
            // by pointer, by value, or with no fields at all (an `.empty` level keeps no field
            // that names it).
            // hasdecl: a generated State level (runtime.FlattenedState declares internal_state; a hand-written State does not)
            if (@hasDecl(Level, "internal_state")) {
                if (Level.internal_state) |T| {
                    // hasdecl: a level's impl InternalState (src/webidl/impls/*.zig, dom.smil.document_animations.AnimationState) - the node types with DOM steps declare node_steps, every other one has none
                    if (@typeInfo(T) == .@"struct" and @hasDecl(T, "node_steps") and !contains(found, T)) found = found ++ &[_]type{T};
                }
            }
            if (!@hasField(Level, "base")) break;
            const Base = @FieldType(Level, "base");
            if (Base == void) break;
            Level = Base;
        }
        const final = found[0..found.len].*;
        return &final;
    }
}

fn contains(comptime list: []const type, comptime T: type) bool {
    for (list) |U| {
        if (U == T) return true;
    }
    return false;
}
