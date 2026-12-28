//! `runtime.Instance.stateAs` reads one entry of an interface's ancestry: the one that is as far from the table's end as the State is deep.
//! That it is the entry that a scan of the table stops at is proven where each table is made (src/runtime/instance.zig, `faultOf`), and a
//! Debug build asked it again at every read: an eighth of all instructions of tests/html (GitHub #2043). Here it is asked once of every
//! interface that there is, with a scan as the oracle: for each State of its own chain, and for each State of all the others.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Kind = dom.node_steps.Kind;

/// Every interface that objects are made of.
const all = blk: {
    @setEvalBranchQuota(20_000_000);
    var out: []const type = &.{};
    for (@typeInfo(interfaces).@"struct".decl_names) |name| {
        const Interface = @field(interfaces, name);
        if (@TypeOf(Interface) != type or @typeInfo(Interface) != .@"struct") continue;
        // hasdecl: codegen writes the vtable and the State pub into every interface; a mixin has none
        if (@hasDecl(Interface, "vtable") and @hasDecl(Interface, "State")) out = out ++ [_]type{Interface};
    }
    break :blk out[0..out.len].*;
};

/// The entry that has `id`, looked for from the first one on.
fn scan(instance: *const runtime.Instance, id: runtime.TypeId) ?runtime.Ancestor {
    for (instance.vtable.ancestors.entries()) |entry| if (entry.id == id) return entry;
    return null;
}

/// An object of `Interface` whose State would be at `place`, where nobody looks.
fn objectOf(comptime Interface: type, place: *anyopaque) runtime.Instance {
    return .{ .vtable = &Interface.vtable, .state = place, .ctx = undefined };
}

/// Asks an object of `Interface` for each State of its own chain. How many there are.
fn ownStates(comptime Interface: type, place: *anyopaque) !usize {
    const instance = objectOf(Interface, place);
    comptime var State: type = Interface.State;
    comptime var count: usize = 0;
    inline while (true) {
        count += 1;
        const found = scan(&instance, runtime.typeId(State)) orelse return error.NotInItsTable;
        try testing.expect(instance.implements(State));
        const read = instance.stateAs(State) orelse return error.NoState;
        try testing.expectEqual(@intFromPtr(place) + found.offset, @intFromPtr(read));
        if (@FieldType(State, "base") == void) break;
        State = @FieldType(State, "base");
    }
    // The last of a chain may leave its base interface's State out: the object is one, and has no bytes of it.
    // hasdecl: runtime.FlattenedState declares it pub in every generated State that has no base
    if (@hasDecl(State, "absent_base")) if (State.absent_base) |Absent| {
        count += 1;
        const found = scan(&instance, runtime.typeId(Absent)) orelse return error.NotInItsTable;
        try testing.expectEqual(runtime.Ancestor.absent, found.offset);
        try testing.expect(instance.implements(Absent));
        try testing.expectEqual(@as(?*Absent, null), instance.stateAs(Absent));
    };
    try testing.expectEqual(count, instance.vtable.ancestors.len);
    return count;
}

test "one read of an ancestry finds what a scan of it does, for every interface and every State" {
    @setEvalBranchQuota(20_000_000);
    var place: [64]u8 align(64) = undefined;
    var states: usize = 0;
    inline for (all) |Interface| {
        errdefer std.debug.print("{s}\n", .{@typeName(Interface)});
        states += try ownStates(Interface, &place);
    }
    // Most have a chain, or little was asked.
    try testing.expect(all.len > 1000 and states > 2 * all.len);

    const objects, const kinds = comptime blk: {
        var objects: [all.len]*const runtime.VTable = undefined;
        var kinds: [all.len]Kind = undefined;
        for (all, &objects, &kinds) |Interface, *object, *kind| {
            object.* = &Interface.vtable;
            kind.* = .of(Interface.State);
        }
        const both = .{ objects, kinds };
        break :blk both;
    };
    var implemented: usize = 0;
    for (objects) |vtable| {
        const instance: runtime.Instance = .{ .vtable = vtable, .state = &place, .ctx = undefined };
        for (kinds) |kind| {
            errdefer std.debug.print("an object of {s}\n", .{vtable.name});
            const found = scan(&instance, kind.id) != null;
            try testing.expectEqual(found, kind.matches(&instance));
            implemented += @intFromBool(found);
        }
    }
    try testing.expectEqual(states, implemented);
}
