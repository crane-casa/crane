//! Objects whose state is a few numbers: the engine's own object has them (GitHub #1041).
//!
//! A DOMRect is four numbers, and so is a DOMPoint. A page that measures or draws makes thousands, reads two or three numbers of
//! each and drops it; and each had an Instance and a State beside the JavaScript object, a record of its wrapper, an anchor that the
//! collector asks, and an end of its own: 2,700 instructions for `new DOMRect(1, 2, 3, 4)`, a thousand of them V8's. Here the
//! numbers are in the internal fields of the object V8 makes: the values script gave, or a small integer or a HeapNumber each.
//! Such an object is born and dies in V8's young generation, and nobody hears of either.
//!
//! Which interfaces, codegen says (direct_members.zig `of_numbers`), and which numbers: the ones the constructor takes.
//!
//! ## The object
//!
//! It has a field that says that it is one and of which interface (v8_wrapper.cpp `numberObjectKindOf`), and one for each number,
//! in the order the constructor takes them. V8's kept object of the template, which it copies, says nothing there, and script never
//! has it.
//!
//! ## Who answers
//!
//! - An attribute that is one of the numbers is its field's value; one that is made of them, a rectangle's `right`, is its direct
//!   member's answer, of a State that has the numbers and lasts as long as the call (`answer`, and `fast` for the code V8
//!   optimizes). V8 checked the receiver by the getter's v8::Signature, and every interface that inherits one of these is one too,
//!   so the fields are there to be read.
//! - A setter that is given a Number writes it (`write`), and toJSON() makes its object of the numbers (`toJson`).
//! - Whatever else asks for the platform object itself - an argument of the interface, structuredClone(), an isolated world -
//!   gets one: an Instance is made with the numbers, and the object is its wrapper from then on, as if it had been made with
//!   it (`become`). Every way from an object to its instance is v8_wrapper.cpp `instanceOfObject`, which asks here.
//!
//! ## Which are made
//!
//! - By a direct member that answers with the numbers (dom.NewRect: `el.getBoundingClientRect()`), a copy of the realm's prepared object
//!   (`give`).
//! - By a constructor, for a call whose object V8 made with the map of the realm's prepared object, as of an object with no state
//!   (stateless_objects.zig), and whose arguments are Numbers, undefined or missing. A realm's first, a class's, another NewTarget's, an isolated world's, and
//!   one whose arguments are to be converted have an Instance from the start.
//!
//! No browser keeps such an object's state in the engine's: Blink's DOMRectReadOnly is a block of its C++ heap, whose end nobody
//! hears of either but which only a collection of that whole heap gives back; Gecko's and WebKit's are counted, with a wrapper
//! beside them.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const context_manager = @import("context_manager.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const isolate_templates = @import("isolate_templates.zig");
const protocol_agents = @import("protocol_agents.zig");
const stateless_objects = @import("stateless_objects.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;

/// The interfaces, from what codegen wrote.
const kinds: []const type = kinds: {
    @setEvalBranchQuota(400_000);
    var all: []const type = &.{};
    for (@typeInfo(interfaces).@"struct".decl_names) |decl| {
        const Interface = @field(interfaces, decl);
        if (@TypeOf(Interface) != type or @typeInfo(Interface) != .@"struct") continue;
        // hasdecl: codegen writes the numbers pub, into the generated interfaces of its list alone (codegen/writer.zig writeNumbers)
        if (@hasDecl(Interface, "numbers")) all = all ++ .{Interface};
    }
    break :kinds all;
};

/// The most numbers an object has (codegen's `most_numbers`; v8_wrapper.cpp kNumberObjectFields is one more).
const most = 4;

/// How many internal fields the template of one of the interfaces gives its objects.
pub const fields = 1 + most;

/// `Interface`'s number among the interfaces with nothing beside their objects, those with no state first; 0 for one that is not here.
pub fn kindOf(comptime Interface: type) u16 {
    comptime {
        // hasdecl: as above
        if (!@hasDecl(Interface, "numbers")) return 0;
        for (kinds, 1..) |kind, place| if (kind == Interface) return stateless_objects.count + place;
        unreachable;
    }
}

/// `isolate`, an agent's that begins, asks here.
pub fn install(isolate: *ffi.Isolate) void {
    ffi.v8_Isolate_SetNumberObjects(isolate, kinds.len, &become);
}

/// Which of `Interface`'s numbers the attribute `attribute` is.
fn placeOf(comptime Interface: type, comptime attribute: []const u8) ?u32 {
    comptime {
        for (Interface.numbers, 0..) |number, at| if (std.mem.eql(u8, number[0], attribute)) return at;
        return null;
    }
}

/// Whether `field`, the first of an object of one of the interfaces, says that its state is in the others.
inline fn isOne(field: layout.Tagged) bool {
    const said = layout.smiOf(field) orelse return false;
    return said > ffi.stateless_mark + stateless_objects.count and said <= ffi.stateless_mark + stateless_objects.count + kinds.len;
}

inline fn valueOf(number: layout.Tagged) f64 {
    return if (layout.smiOf(number)) |integer| @floatFromInt(integer) else ffi.v8_HeapNumber_Value(number);
}

/// The number `name` in `state`, wherever in its chain the interface that has the attribute is.
inline fn numberIn(state: anytype, comptime name: []const u8) *f64 {
    return if (comptime @hasField(@TypeOf(state.own), name)) &@field(state.own, name) else numberIn(&state.base, name);
}

/// Answer the getter's call `info`, of `Interface`'s attribute `attribute`, whose direct member `read` is, and whose receiver V8
/// checked. False for an object that has an instance.
pub inline fn answer(comptime Interface: type, comptime attribute: []const u8, comptime read: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    if (!isOne(layout.receiverField(info, 0))) return false;
    if (comptime placeOf(Interface, attribute)) |at| {
        layout.returnReceiverField(info, 1 + at);
    } else {
        // Nothing is read of it but the numbers.
        var state: Interface.State = undefined;
        inline for (Interface.numbers, 1..) |number, at| numberIn(&state, number[0]).* = valueOf(layout.receiverField(info, at));
        layout.returnNumber(info, read(&state));
    }
    protocol_agents.countReadPath(layout.isolateOf(info), "direct_member_calls");
    return true;
}

/// `answer` for a fast call (direct_members.zig `Fast`), of its receiver at `object`.
pub inline fn fast(comptime Interface: type, comptime read: anytype, object: layout.Tagged) ?f64 {
    if (!isOne(layout.objectField(object, 0))) return null;
    var state: Interface.State = undefined;
    inline for (Interface.numbers, 1..) |number, at| numberIn(&state, number[0]).* = valueOf(layout.objectField(object, at));
    return read(&state);
}

/// Answer the call `info` of the setter of `Interface`'s attribute `attribute`, whose receiver V8 checked: its number is the one given.
/// False with nothing done for an object that has an instance, and for a value that is to be converted.
pub inline fn write(comptime Interface: type, comptime attribute: []const u8, info: *const ffi.FunctionCallbackInfo) bool {
    const at = comptime placeOf(Interface, attribute) orelse @compileError(Interface.Meta.name ++ "." ++ attribute ++ " can be written, and is none of the numbers that its objects are");
    if (!isOne(layout.receiverField(info, 0))) return false;
    if (layout.smiArgument(info, 0)) |integer| layout.setReceiverField(info, 1 + at, integer) else if (!ffi.v8_FunctionCallbackInfo_SetNumber(info, 1 + at)) return false;
    protocol_agents.countReadPath(layout.isolateOf(info), "direct_member_calls");
    return true;
}

/// The default toJSON() steps (WebIDL 3.7.7.1.1) for an object of `Interface` or of one that inherits it, when `this` of the call `info` is
/// one with no instance: a new object with a property for each attribute, in their order. False with nothing done for any other.
pub noinline fn toJson(comptime Interface: type, info: *const ffi.FunctionCallbackInfo) bool {
    const shape = comptime jsonShapeOf(Interface) orelse @compileError(Interface.Meta.name ++ "'s toJSON() has something else than numbers");
    var numbers: [most]f64 = undefined;
    if (!implements(Interface, ffi.v8_FunctionCallbackInfo_ReceiverNumbers(info, &numbers))) return false;
    var state: Interface.State = undefined;
    inline for (Interface.numbers, 0..) |number, at| numberIn(&state, number[0]).* = numbers[at];
    var values: [Interface.default_to_json.len]ffi.DictionaryValue = undefined;
    inline for (Interface.default_to_json, &values) |entry, *value| value.* = jsonValue(@field(Interface, "direct_" ++ entry[0])(&state));
    if (!ffi.v8_FunctionCallbackInfo_SetReturnShaped(info, shape, &values)) return false;
    protocol_agents.countReadPath(layout.isolateOf(info), "direct_member_calls");
    return true;
}

/// Whether the interface numbered `kind` is `Interface`, or inherits it.
fn implements(comptime Interface: type, kind: u16) bool {
    return switch (kind) {
        inline stateless_objects.count + 1...stateless_objects.count + kinds.len => |one| comptime inherits: {
            var State: type = kinds[one - stateless_objects.count - 1].State;
            while (State != void) : (State = @FieldType(State, "base")) if (State == Interface.State) break :inherits true;
            break :inherits false;
        },
        else => false,
    };
}

/// The names in the object that the default toJSON() of `Interface` makes, when each value is a number or a boolean, for an attribute that
/// is exposed wherever the interface is: null for any other, whose steps go one after another.
pub fn jsonShapeOf(comptime Interface: type) ?*const ffi.DictionaryShape {
    return comptime shape: {
        const entries = Interface.default_to_json;
        if (entries.len == 0 or entries.len > @import("engine").DictionaryShape.max_members) break :shape null;
        var names: [entries.len][]const u8 = undefined;
        for (entries, &names) |entry, *name| {
            const Owner = entry[1];
            const Answer = @typeInfo(@TypeOf(@field(Owner, entry[2]))).@"fn".return_type.?;
            switch (@typeInfo(if (@typeInfo(Answer) == .error_union) @typeInfo(Answer).error_union.payload else Answer)) {
                .float, .int, .bool => {},
                else => break :shape null,
            }
            // hasdecl: codegen writes both tables pub, into the Meta of the interfaces alone that have such a member (writer.writeMetadata)
            if (@hasDecl(Owner.Meta, "secure_context_members") or @hasDecl(Owner.Meta, "exposed_members")) break :shape null;
            name.* = entry[0];
        }
        const all = names;
        const Kept = struct {
            const shape: ffi.DictionaryShape = .of(&all);
        };
        break :shape &Kept.shape;
    };
}

/// A number or a boolean as a member of such an object.
pub fn jsonValue(value: anytype) ffi.DictionaryValue {
    return switch (@typeInfo(@TypeOf(value))) {
        .bool => .{ .kind = 2, .boolean = @intFromBool(value) },
        .int => .{ .kind = 3, .number = @floatFromInt(value) },
        else => .{ .kind = 3, .number = value },
    };
}

/// Answer the construct call `info` is of `Interface`'s constructor: V8 made the object, and it is given its numbers. False with
/// nothing done for the ones that are the generic callback's.
pub inline fn construct(comptime Interface: type, info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const object = layout.constructed(info) orelse return false;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
    if (storage.constructors.find(&Interface.vtable, object) == null) return false;
    // What a binding's return owes, the generic callback pays.
    if (dom_algorithm.owesAtReturn(isolate)) return false;
    // One more than it takes: ignored (WebIDL 3.7.1 step 1.6), but by the generic callback.
    const given = layout.argumentCount(info);
    if (given > Interface.numbers.len) return false;
    if (!giveIntegers(Interface, isolate, info, given) and !giveNumbers(Interface, info)) return false;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// The arguments, all small integers or left out, into the object's fields.
inline fn giveIntegers(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, given: c_int) bool {
    var integers: [Interface.numbers.len]i32 = undefined;
    inline for (Interface.numbers, 0..) |number, at| integers[at] = if (at >= given) number[1] else layout.smiArgument(info, at) orelse
        if (layout.nullishArgument(isolate, info, at) == .undefined) number[1] else return false;
    layout.setReceiverField(info, 0, ffi.stateless_mark + comptime kindOf(Interface));
    inline for (integers, 1..) |integer, at| layout.setReceiverField(info, at, integer);
    return true;
}

/// The arguments, some of them HeapNumbers; false with nothing done where one is no Number.
noinline fn giveNumbers(comptime Interface: type, info: *const ffi.FunctionCallbackInfo) bool {
    const unless_given = comptime defaults: {
        var all: [Interface.numbers.len]i32 = undefined;
        for (Interface.numbers, 0..) |number, at| all[at] = number[1];
        break :defaults all;
    };
    return ffi.v8_FunctionCallbackInfo_GiveNumbers(info, comptime kindOf(Interface), &unless_given, unless_given.len);
}

/// The return value of the call `info`, of a member of an object of `realm`, is a new object of `Interface` there, with `numbers`. False with
/// nothing done while the realm has no prepared object of the interface, which the first one that the generic callback makes leaves.
pub inline fn give(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, realm: runtime.Context, numbers: *const [Interface.numbers.len]f64) bool {
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return false));
    // (A realm that has ended, or is detached, has no open table.)
    if (cache.plain_objects.isolate != isolate) return false;
    const known = cache.plain_objects.find(&Interface.vtable) orelse return false;
    ffi.v8_FunctionCallbackInfo_ReturnNumbers(info, known.prepared, comptime kindOf(Interface), numbers, numbers.len);
    return true;
}

/// v8_wrapper.cpp's question (`instanceOfNumbers`): the instance that `object`, OWNED, is the wrapper of from here, with the numbers
/// that were its state, in the realm that `entry` is of, which made it. BORROWED; null, and the object is what it was, for a realm that
/// has ended and without memory.
fn become(isolate: *ffi.Isolate, entry: *anyopaque, kind: u16, object: *ffi.Object, numbers: *const [most]f64) callconv(.c) ?*anyopaque {
    const instance = bound(isolate, entry, kind, object, numbers) orelse {
        ffi.v8_Object_Dispose(object);
        return null;
    };
    protocol_agents.countReadPath(isolate, "number_objects_bound");
    return instance;
}

fn bound(isolate: *ffi.Isolate, entry: *anyopaque, kind: u16, object: *ffi.Object, numbers: *const [most]f64) ?*runtime.Instance {
    const realm = context_manager.hosted(isolate, entry) orelse return null;
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return null));
    if (cache.is_tearing_down) return null;
    const instance = switch (kind - stateless_objects.count) {
        inline 1...kinds.len => |place| made: {
            const Interface = kinds[place - 1];
            var arguments: std.meta.ArgsTuple(@TypeOf(Interface.call_constructor)) = undefined;
            arguments[0] = realm;
            inline for (1..arguments.len) |at| arguments[at] = .passed(numbers[at - 1]);
            break :made @call(.auto, Interface.call_constructor, arguments) catch return null;
        },
        else => invariant.fail(@src(), "the number of no interface"),
    };
    if (@import("interface.zig").setInstance(isolate, object, instance)) {
        if (cache.set(instance, object, isolate)) |_| return instance else |_| {
            @import("platform_anchor.zig").sever(object);
            cache.discardedBind(instance);
        }
    }
    runtime.gc.releaseFailedConstruction(instance);
    return null;
}

comptime {
    @setEvalBranchQuota(400_000);
    for (kinds) |Interface| {
        if (Interface.numbers.len > most) @compileError(Interface.Meta.name ++ " has more numbers than an object has fields for");
        if (runtime.lifetime.tracedFieldsOf(Interface.State) != 0) @compileError(Interface.Meta.name ++ "'s wrappers have fields of their own already");
    }
    for (@typeInfo(interfaces).@"struct".decl_names) |decl| {
        const Interface = @field(interfaces, decl);
        // hasdecl: as above, and each generated interface's own State
        if (@TypeOf(Interface) != type or @typeInfo(Interface) != .@"struct" or !@hasDecl(Interface, "State") or !@hasDecl(Interface, "Meta") or @hasDecl(Interface, "numbers")) continue;
        for (kinds) |kind| if (@typeInfo(Interface.State) == .@"struct" and @hasField(Interface.State, "base") and @FieldType(Interface.State, "base") == kind.State)
            @compileError(Interface.Meta.name ++ " inherits " ++ kind.Meta.name ++ ", whose getters read fields that its objects have not");
    }
}

// Tests: tests/html/node650_number_objects_test.zig.
