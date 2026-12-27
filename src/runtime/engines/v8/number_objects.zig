//! Objects whose state is a few numbers: the engine's own object has them (GitHub #1041).
//!
//! A DOMRect is four numbers, and so is a DOMPoint; a DOMMatrix that is 2D is six (GitHub #1060). A page that measures or draws makes
//! thousands, reads two or three numbers of each and drops it; and each had an Instance and a State beside the JavaScript object, a
//! record of its wrapper, an anchor that the collector asks, and an end of its own: 2,700 instructions for `new DOMRect(1, 2, 3, 4)`, a
//! thousand of them V8's. Here the numbers are in the internal fields of the object V8 makes: the values script gave, or a small integer
//! or a HeapNumber each. Such an object is born and dies in V8's young generation, and nobody hears of either.
//!
//! Which interfaces, codegen says (direct_members.zig `of_numbers`), and which numbers: the ones the constructor takes, or a list of its
//! own beside what else the State has, the same in every such object. A matrix is one while it is 2D, with 0 and 1 in the ten elements
//! that make it so: any other has an Instance.
//!
//! ## The object
//!
//! It has a field that says that it is one and of which interface (v8_wrapper.cpp `numberObjectKindOf`), and one for each number,
//! in the interface's order. V8's kept object of the template, which it copies, says nothing there, and script never has it.
//!
//! ## Who answers
//!
//! - An attribute that is one of the numbers is its field's value; one that is made of them, a rectangle's `right`, is its direct
//!   member's answer, of a State that has the numbers and lasts as long as the call (`answer`, and `fast` for the code V8
//!   optimizes). V8 checked the receiver by the getter's v8::Signature, and every interface that inherits one of these is one too,
//!   so the fields are there to be read.
//! - A setter that is given a Number writes it (`write`), and toJSON() makes its object of the numbers (`toJson`).
//! - An operation that is a function of them (codegen `number_operations`, `matrix.translate()`) is answered by that function, and what it
//!   makes is made of the numbers it returns: number_operations.zig, which also reads an argument that is such an object.
//! - Whatever else asks for the platform object itself - an argument of the interface, structuredClone(), an isolated world -
//!   gets one: an Instance is made with the numbers, and the object is its wrapper from then on, as if it had been made with
//!   it (`become`). Every way from an object to its instance is v8_wrapper.cpp `instanceOfObject`, which asks here.
//!
//! ## Which are made
//!
//! - By a direct member that answers with the numbers (dom.NewRect: `el.getBoundingClientRect()`), a copy of the realm's prepared object
//!   (`give`).
//! - By a constructor, for a call whose object V8 made with the map of the realm's prepared object, as of an object with no state
//!   (stateless_objects.zig), and whose arguments are Numbers, undefined or missing - or, where the numbers are no arguments, what the impl
//!   makes them of (`numbers_constructor`): nothing, a text, an Array of Numbers. A realm's first, a class's, another NewTarget's, an
//!   isolated world's, and one whose arguments are to be converted have an Instance from the start.
//!
//! No browser keeps such an object's state in the engine's: Blink's DOMRectReadOnly is a block of its C++ heap, whose end nobody
//! hears of either but which only a collection of that whole heap gives back; Gecko's and WebKit's are counted, with a wrapper
//! beside them.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const context_manager = @import("context_manager.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const isolate_templates = @import("isolate_templates.zig");
const plain_object_wrap = @import("plain_object_wrap.zig");
const protocol_agents = @import("protocol_agents.zig");
const string_caches = @import("string_caches.zig");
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

/// The most numbers an object has (codegen's `most_numbers`; v8_wrapper.cpp kMostNumbers).
pub const most = 6;

/// How many internal fields `Interface`'s template gives its objects: what says that they are numbers, and theirs.
pub fn fieldsOf(comptime Interface: type) comptime_int {
    return 1 + Interface.numbers.len;
}

/// `Interface`'s number among the interfaces with nothing beside their objects, those with no state first; 0 for one that is not here.
pub fn kindOf(comptime Interface: type) u16 {
    comptime {
        // hasdecl: as above
        if (!@hasDecl(Interface, "numbers")) return 0;
        for (kinds, 1..) |kind, place| if (kind == Interface) return stateless_objects.count + place;
        unreachable;
    }
}

/// What v8_wrapper.cpp is told of each: CraneNumberObjects and CraneNumberAttribute, field for field.
pub const Described = extern struct {
    /// How many numbers its objects are.
    count: u32,
    /// How many `attributes` there are: all that are a number of the object's, or the same in every one.
    attributes_count: u32,
    attributes: [*]const Attribute,

    pub const Attribute = extern struct {
        name: [*]const u8,
        length: u32,
        /// Which of the numbers it is; -1 for one that is `constant` in every object.
        place: i32,
        constant: f64,
        /// The constant is a boolean.
        is_boolean: bool,
    };

    fn of(comptime Interface: type) Described {
        comptime {
            var all: []const Attribute = &.{};
            for (Interface.numbers, 0..) |number, at| {
                all = all ++ .{Attribute{ .name = number[0], .length = number[0].len, .place = at, .constant = 0, .is_boolean = false }};
                if (number.len > 2) all = all ++ .{Attribute{ .name = number[2], .length = number[2].len, .place = at, .constant = 0, .is_boolean = false }};
            }
            for (Beside(Interface).rows) |one| {
                const flag = @TypeOf(one[1]) == bool;
                all = all ++ .{Attribute{ .name = one[0], .length = one[0].len, .place = -1, .constant = if (flag) @intFromBool(one[1]) else one[1], .is_boolean = flag }};
            }
            const kept = all[0..all.len].*;
            return .{ .count = Interface.numbers.len, .attributes_count = kept.len, .attributes = &kept };
        }
    }
};

const described: [kinds.len]Described = described: {
    @setEvalBranchQuota(400_000);
    var all: [kinds.len]Described = undefined;
    for (kinds, &all) |Interface, *one| one.* = .of(Interface);
    break :described all;
};

/// `isolate`, an agent's that begins, asks here.
pub fn install(isolate: *ffi.Isolate) void {
    ffi.v8_Isolate_SetNumberObjects(isolate, kinds.len, &described, &become);
}

/// What `Interface`'s State has beside the numbers.
fn Beside(comptime Interface: type) type {
    return struct {
        // hasdecl: codegen writes it pub into the interfaces of its list that have something beside (codegen/writer.zig writeNumbers)
        const rows = if (@hasDecl(Interface, "numbers_beside")) Interface.numbers_beside else .{};
    };
}

/// Which of `Interface`'s numbers the attribute `attribute` is, by either name.
fn placeOf(comptime Interface: type, comptime attribute: []const u8) ?u32 {
    comptime {
        for (Interface.numbers, 0..) |number, at| {
            if (std.mem.eql(u8, number[0], attribute)) return at;
            if (number.len > 2 and std.mem.eql(u8, number[2], attribute)) return at;
        }
        return null;
    }
}

/// Whether the attribute `attribute` is the same in every object of `Interface` that is numbers.
fn isBeside(comptime Interface: type, comptime attribute: []const u8) bool {
    comptime {
        for (Beside(Interface).rows) |one| if (std.mem.eql(u8, one[0], attribute)) return true;
        return false;
    }
}

/// Whether `field`, the first of an object of one of the interfaces, says that its state is in the others.
pub inline fn isOne(field: layout.Tagged) bool {
    return kindIn(field) != 0;
}

/// The number of the interface whose object has `field` as its first one, or 0: it does not say that its state is in the others.
pub inline fn kindIn(field: layout.Tagged) u16 {
    const said = layout.smiOf(field) orelse return 0;
    const kind = said - ffi.stateless_mark;
    return if (kind > stateless_objects.count and kind <= stateless_objects.count + kinds.len) @intCast(kind) else 0;
}

pub inline fn valueOf(number: layout.Tagged) f64 {
    return if (layout.smiOf(number)) |integer| @floatFromInt(integer) else ffi.v8_HeapNumber_Value(number);
}

/// The field `name` of `state`, wherever in its chain the interface that has the attribute is.
fn fieldIn(state: anytype, comptime name: []const u8) callconv(hot) *FieldIn(@TypeOf(state.*), name) {
    return if (comptime @hasField(@TypeOf(state.own), name)) &@field(state.own, name) else fieldIn(&state.base, name);
}

fn FieldIn(comptime State: type, comptime name: []const u8) type {
    const Own = @FieldType(State, "own");
    return if (@hasField(Own, name)) @FieldType(Own, name) else FieldIn(@FieldType(State, "base"), name);
}

/// What a State of `Interface`'s has beside the numbers, written there.
inline fn setBeside(comptime Interface: type, state: *Interface.State) void {
    inline for (Beside(Interface).rows) |one| fieldIn(state, one[0]).* = one[1];
}

/// Answer the getter's call `info`, of `Interface`'s attribute `attribute`, whose direct member `read` is, and whose receiver V8
/// checked. False for an object that has an instance.
pub inline fn answer(comptime Interface: type, comptime attribute: []const u8, comptime read: anytype, info: *const ffi.FunctionCallbackInfo) bool {
    if (!isOne(layout.receiverField(info, 0))) return false;
    if (comptime placeOf(Interface, attribute)) |at| {
        layout.returnReceiverField(info, 1 + at);
    } else {
        // Nothing is read of it but the numbers and what is beside them.
        var state: Interface.State = undefined;
        if (comptime !isBeside(Interface, attribute)) inline for (Interface.numbers, 1..) |number, at| {
            fieldIn(&state, number[0]).* = valueOf(layout.receiverField(info, at));
        };
        setBeside(Interface, &state);
        const is = read(&state);
        if (comptime @TypeOf(is) == bool) layout.returnBool(layout.isolateOf(info), info, is) else layout.returnNumber(info, is);
    }
    protocol_agents.countReadPath(layout.isolateOf(info), "direct_member_calls");
    return true;
}

/// `answer` for a fast call (direct_members.zig `Fast`), of its receiver at `object`.
pub inline fn fast(comptime Interface: type, comptime attribute: []const u8, comptime read: anytype, object: layout.Tagged) ?@typeInfo(@TypeOf(read)).@"fn".return_type.? {
    if (!isOne(layout.objectField(object, 0))) return null;
    if (comptime placeOf(Interface, attribute)) |at| return valueOf(layout.objectField(object, 1 + at));
    var state: Interface.State = undefined;
    if (comptime !isBeside(Interface, attribute)) inline for (Interface.numbers, 1..) |number, at| {
        fieldIn(&state, number[0]).* = valueOf(layout.objectField(object, at));
    };
    setBeside(Interface, &state);
    return read(&state);
}

/// Answer the call `info` of the setter of `Interface`'s attribute `attribute`, whose receiver V8 checked: its number is the one given.
/// False with nothing done for an object that has an instance, for a value that is to be converted, and for an attribute that is none of
/// the numbers: an object that it is written of has an instance.
pub inline fn write(comptime Interface: type, comptime attribute: []const u8, info: *const ffi.FunctionCallbackInfo) bool {
    const at = comptime placeOf(Interface, attribute) orelse {
        if (!isBeside(Interface, attribute)) @compileError(Interface.Meta.name ++ "." ++ attribute ++ " can be written, and is nothing that is known of its objects");
        return false;
    };
    if (!isOne(layout.receiverField(info, 0))) return false;
    if (layout.smiArgument(info, 0)) |integer| layout.setReceiverField(info, 1 + at, @intCast(integer)) else if (!ffi.v8_FunctionCallbackInfo_SetNumber(info, 1 + at, 0)) return false;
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
    inline for (Interface.numbers, 0..) |number, at| fieldIn(&state, number[0]).* = numbers[at];
    setBeside(Interface, &state);
    var values: [Interface.default_to_json.len]ffi.DictionaryValue = undefined;
    inline for (Interface.default_to_json, &values) |entry, *value| value.* = jsonValue(@field(Interface, "direct_" ++ entry[0])(&state));
    if (!ffi.v8_FunctionCallbackInfo_SetReturnShaped(info, shape, &values)) return false;
    protocol_agents.countReadPath(layout.isolateOf(info), "direct_member_calls");
    return true;
}

/// The vtable of the interface numbered `kind`, one of these.
pub inline fn vtableOf(kind: u16) *const runtime.VTable {
    return vtables[kind - stateless_objects.count - 1];
}

const vtables: [kinds.len]*const runtime.VTable = all: {
    var each: [kinds.len]*const runtime.VTable = undefined;
    for (kinds, &each) |Interface, *vtable| vtable.* = &Interface.vtable;
    break :all each;
};

/// Whether the interface numbered `kind` is `Interface`, or inherits it.
pub fn implements(comptime Interface: type, kind: u16) bool {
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
        if (entries.len == 0 or entries.len > @import("engine").DictionaryShape.max_own_members) break :shape null;
        var names: [entries.len][]const u8 = undefined;
        for (entries, &names) |entry, *name| {
            const Owner = entry[1];
            const Answer = @typeInfo(@TypeOf(@field(Owner, entry[2]))).@"fn".return_type.?;
            switch (@typeInfo(if (@typeInfo(Answer) == .error_union) @typeInfo(Answer).error_union.payload else Answer)) {
                .float, .int, .bool => {},
                else => break :shape null,
            }
            // hasdecl: codegen writes both tables pub, into the Meta of the interfaces alone that have such a member (writer.writeMetadata)
            if (@hasDecl(Owner.Meta, "secure_context_members") and isListed(Owner.Meta.secure_context_members, entry[0])) break :shape null;
            // hasdecl: as the line above
            if (@hasDecl(Owner.Meta, "exposed_members") and isListed(Owner.Meta.exposed_members, entry[0])) break :shape null;
            name.* = entry[0];
        }
        const all = names;
        const Kept = struct {
            const shape: ffi.DictionaryShape = .ofOwn(&all);
        };
        break :shape &Kept.shape;
    };
}

/// Whether `table`, of members that are not exposed wherever their interface is, has the one named `name`.
fn isListed(comptime table: anytype, comptime name: []const u8) bool {
    comptime {
        for (table) |row| if (std.mem.eql(u8, if (@typeInfo(@TypeOf(row)) == .@"struct") row[0] else row, name)) return true;
        return false;
    }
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
    const known = storage.constructors.find(&Interface.vtable, object) orelse unknown(Interface, isolate, info) orelse return false;
    // One more than it takes: ignored (WebIDL 3.7.1 step 1.6), but by the generic callback.
    const given = layout.argumentCount(info);
    if (comptime !takesItsNumbers(Interface)) {
        const numbers = numbersGiven(Interface, isolate, info, known.realm) orelse return false;
        inline for (numbers, 1..) |number, at| setReceiverNumber(info, at, number);
    } else if (given > Interface.numbers.len) {
        return false;
    } else inline for (Interface.numbers, 0..) |number, at| {
        // Its fields say nothing before the first one does: one that is written, and then an argument that is to be converted, are the
        // generic callback's object.
        if (at >= given) {
            layout.setReceiverField(info, 1 + at, number[1]);
        } else if (layout.smiArgument(info, at)) |integer| {
            layout.setReceiverField(info, 1 + at, @intCast(integer));
        } else if (layout.nullishArgument(isolate, info, at) == .undefined) {
            layout.setReceiverField(info, 1 + at, number[1]);
        } else if (!ffi.v8_FunctionCallbackInfo_SetNumber(info, 1 + at, at)) return false;
    }
    layout.setReceiverField(info, 0, comptime @intCast(ffi.stateless_mark + kindOf(Interface)));
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    dom_algorithm.payAtReturn(isolate);
    return true;
}

/// The constructor of `Interface` that the construct call `info` is of, for one that is not known by the object that V8 made: its realm has
/// made none of the interface yet, or a full collection moved the map. Learned now, not of the object that the generic callback would
/// make: that one has an instance for good, and so every call on it is the generic callback's - and a page that keeps one matrix or one
/// point keeps its first. Null for what is the generic callback's: a subclass's object, another NewTarget's, one of an isolated world.
noinline fn unknown(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) ?*const plain_object_wrap.Constructor {
    // V8 calls in the constructor's own context.
    const realm = context_manager.currentRealm(isolate) orelse return null;
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return null));
    if (!isKnownIn(Interface, isolate, realm, cache)) return null;
    plain_object_wrap.addConstructor(cache, &Interface.vtable, realm, info, isolate);
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    return storage.constructors.find(&Interface.vtable, layout.constructed(info) orelse return null);
}

/// Whether `realm`, whose cache `cache` is, can make objects of `Interface` by a copy, as the generic callback leaves it when it has made
/// one: what that takes is learned here of an instance that nobody ever sees. May collect.
noinline fn isKnownIn(comptime Interface: type, isolate: *ffi.Isolate, realm: runtime.Context, cache: *WrapperCache) bool {
    if (cache.plain_objects.knows(&Interface.vtable)) return true;
    if (!plain_object_wrap.learns(cache) or !realm.hasEngine()) return false;
    const unseen = Interface.init(realm.allocator, realm) catch return false;
    defer runtime.gc.releaseFailedConstruction(unseen);
    return plain_object_wrap.prepare(cache, unseen, isolate);
}

/// Whether `Interface`'s constructor takes the numbers that its objects are, one after another.
fn takesItsNumbers(comptime Interface: type) bool {
    // hasdecl: codegen writes it pub into the others of its list (codegen/writer.zig writeNumbers)
    return comptime !@hasDecl(Interface, "numbers_constructor");
}

/// The numbers that the object of the construct call `info` is, in `realm`, where the impl makes them at once of what is given and nobody
/// can tell in which order the generic callback would have read it.
noinline fn numbersGiven(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, realm: runtime.Context) ?[Interface.numbers.len]f64 {
    if (layout.argumentCount(info) == 0 or layout.nullishArgument(isolate, info, 0) == .undefined) return Interface.numbers_constructor(realm, .nothing);
    const object = layout.heapObjectArgument(info, 0) orelse return null;
    if (layout.isString(object)) {
        const text = string_caches.textArgument(isolate, info, 0) orelse return null;
        return Interface.numbers_constructor(realm, .{ .text = text.bytes() });
    }
    var numbers: [most]f64 = undefined;
    const count = ffi.v8_FunctionCallbackInfo_ArrayNumbers(info, 0, &numbers, numbers.len);
    return if (count < 0) null else Interface.numbers_constructor(realm, .{ .numbers = numbers[0..@intCast(count)] });
}

/// Field `field` of `this` of the call `info` has the Number `number`.
pub inline fn setReceiverNumber(info: *const ffi.FunctionCallbackInfo, comptime field: u32, number: f64) void {
    if (layout.smallInteger(number)) |integer| layout.setReceiverField(info, field, integer) else ffi.v8_FunctionCallbackInfo_SetReceiverNumber(info, field, number);
}

/// The return value of the call `info`, of a member of an object of `realm`, is a new object of `Interface` there, with `numbers`. False with
/// nothing done for a realm that makes none by a copy (`isKnownIn`).
pub inline fn give(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, realm: runtime.Context, numbers: *const [Interface.numbers.len]f64) bool {
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return false));
    const known = known: {
        // (Only an open table may be asked: a realm that has ended, or is detached, has none.)
        if (cache.plain_objects.isolate == isolate) if (cache.plain_objects.find(&Interface.vtable)) |known| break :known known;
        if (!isKnownIn(Interface, isolate, realm, cache) or cache.plain_objects.isolate != isolate) return false;
        break :known cache.plain_objects.find(&Interface.vtable) orelse return false;
    };
    ffi.v8_FunctionCallbackInfo_ReturnCopy(info, known.prepared);
    layout.setReturnedField(info, 0, comptime @intCast(ffi.stateless_mark + kindOf(Interface)));
    // (A HeapNumber's allocation may move the object: it is where the call's result is.)
    inline for (0..Interface.numbers.len) |at| if (layout.smallInteger(numbers[at])) |integer|
        layout.setReturnedField(info, 1 + at, integer)
    else
        ffi.v8_FunctionCallbackInfo_SetReturnedNumber(info, 1 + at, numbers[at]);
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
            const made = Interface.init(realm.allocator, realm) catch return null;
            const state = made.getState(Interface.State);
            inline for (Interface.numbers, 0..) |number, at| fieldIn(state, number[0]).* = numbers[at];
            setBeside(Interface, state);
            break :made made;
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
    // The generator of the snapshot has no interface in it to ask (external_references.zig).
    if (!@import("external_references.zig").names_only) checkKinds();
}

fn checkKinds() void {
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

// Tests: tests/html/node650_number_objects_test.zig, node650_matrices_test.zig.
