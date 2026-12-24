//! Objects with no state: platform objects that are V8's own object and nothing else (GitHub #1013).
//!
//! The constructor steps of a DOMParser, an XMLSerializer, an XPathEvaluator, a TextEncoder and a FileReaderSync are to do
//! nothing, and each of their members is a function of its arguments and of the realm the object is of. A page makes one for
//! each use, `new XMLSerializer().serializeToString(node)`, and none can be told from another but by what script puts on it,
//! which is the JavaScript object's own. So the object that V8 makes for the construct call is all there is to one: no
//! instance, no record, no anchor, nothing at a collection. One instance in each realm stands for all of them where a member
//! is called on one, made when the first is (`of`).
//!
//! Which interfaces, codegen says (direct_members.zig `stateless`).
//!
//! ## What tells such an object
//!
//! Its one internal field, where its constructor wrote of which interface it is (v8_wrapper.cpp `statelessNumberOf`). V8 keeps
//! an object of each template to make copies of, and the realm its prepared one: their field says nothing, and script never
//! has them.
//!
//! ## Who finds the instance
//!
//! The receiver of a member, and nothing else (v8_FunctionCallbackInfo_ThisInstance, `receiver`). As a value it is an object
//! with no instance, which the engine's `convertToPlatformObject` says of it, as of a held object (held_objects.zig): what
//! keeps a script's value - `detail`, `reason`, a chunk - keeps this object, and what tells two objects apart tells these. No
//! member of any interface takes one of them as such, so an argument is an object like another. Its interface's name is
//! `interfaceOf`, for who says of which it is.
//!
//! ## Which constructions
//!
//! Those whose object V8 made with the map of the realm's prepared object (plain_object_wrap.zig `Constructor`): the realm's
//! own constructor, called as itself, in the main world. A realm's first, a subclass's, another NewTarget's and an isolated
//! world's have an instance and a wrapper as any platform object does: the members ask for the one that is there.
//!
//! The browsers make a native object for each (Blink a ScriptWrappable on its C++ heap, Gecko and WebKit a counted one).

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const engine = @import("engine");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const context_manager = @import("context_manager.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const isolate_templates = @import("isolate_templates.zig");
const protocol_agents = @import("protocol_agents.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;

/// The interfaces, from what codegen wrote.
const kinds: []const type = kinds: {
    @setEvalBranchQuota(400_000);
    var all: []const type = &.{};
    for (@typeInfo(interfaces).@"struct".decl_names) |decl| {
        const Interface = @field(interfaces, decl);
        if (@TypeOf(Interface) != type or @typeInfo(Interface) != .@"struct") continue;
        // hasdecl: codegen writes the mark pub, into the generated interfaces of its list alone (codegen/writer.zig writeStateless)
        if (@hasDecl(Interface, "stateless")) all = all ++ .{Interface};
    }
    break :kinds all;
};

/// How many there are: `ffi.v8_Isolate_SetStatelessInstances` is told.
pub const count: u16 = kinds.len;

/// `Interface`'s number among them, from 1 on; 0 for one that is not there.
pub fn numberOf(comptime Interface: type) u16 {
    comptime {
        // hasdecl: as above
        if (!@hasDecl(Interface, "stateless")) return 0;
        for (kinds, 1..) |kind, number| if (kind == Interface) return number;
        unreachable;
    }
}

/// A realm's instances, one a kind: a field of its WrapperCache, used on its agent's thread.
pub const Instances = struct {
    /// Never wrapped: an object of the interface that has a wrapper has an instance of its own. OWNED.
    made: [kinds.len]?*runtime.Instance = @splat(null),

    /// The realm's cache ends: no script of the realm's runs any more, and no member asks.
    pub fn end(self: *Instances) void {
        for (&self.made) |*place| if (place.*) |instance| {
            place.* = null;
            runtime.gc.releaseFailedConstruction(instance);
        };
    }
};

/// The instance that stands for `realm`'s objects of the interface numbered `number`, made now if none was. Null without
/// memory, and once the realm's cache ends.
fn of(realm: runtime.Context, cache: *WrapperCache, number: u16) ?*runtime.Instance {
    const place = &cache.stateless.made[number - 1];
    if (place.*) |instance| return instance;
    if (cache.is_tearing_down) return null;
    place.* = make(realm, number);
    return place.*;
}

/// A new instance of the interface numbered `number`: its constructor steps, which do nothing. The caller's; null without memory.
fn make(realm: runtime.Context, number: u16) ?*runtime.Instance {
    return switch (number) {
        inline 1...kinds.len => |one| kinds[one - 1].call_constructor(realm) catch null,
        else => invariant.fail(@src(), "the number of no interface"),
    };
}

/// The name of the interface of `value`, an object with no state; null for any other.
pub fn interfaceOf(isolate: *ffi.Isolate, value: *ffi.Object) ?[]const u8 {
    return switch (ffi.v8_Object_StatelessNumber(isolate, value)) {
        inline 1...kinds.len => |number| kinds[number - 1].Meta.name,
        else => null,
    };
}

/// `value`, an object that the realm of the context `creation` was asked to make, about to reach script of another world
/// (protocol_worlds.acrossWorlds): a new object of its interface there. There is nothing of `value` that this one could show
/// the other world: what script put on it is its own world's. OWNED; null for an object of any other interface.
pub fn inWorld(isolate: *ffi.Isolate, value: *ffi.Object, creation: *ffi.Context, world: engine.WorldId) error{OutOfMemory}!?*ffi.Value {
    const number = ffi.v8_Object_StatelessNumber(isolate, value);
    if (number == 0) return null;
    const realm = context_manager.get(creation) orelse return null;
    const instance = make(realm, number) orelse return error.OutOfMemory;
    const wrapper = @import("conversions.zig").instanceToV8InWorld(isolate, instance, world) catch |err| {
        runtime.gc.releaseFailedConstruction(instance);
        return err;
    };
    // An undefined is the conversion's own: that world has no realm there.
    if (ffi.v8_Value_IsUndefined(wrapper)) {
        runtime.gc.releaseFailedConstruction(instance);
        return wrapper;
    }
    return ffi.v8_Global_Clone(wrapper) orelse return error.OutOfMemory;
}

/// v8_wrapper.cpp's question (v8_FunctionCallbackInfo_ThisInstance), of an object that `entry`'s realm was asked to make: BORROWED.
fn instanceFor(isolate: *ffi.Isolate, entry: *anyopaque, number: u16) callconv(.c) ?*anyopaque {
    const realm = context_manager.hosted(isolate, entry) orelse return null;
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return null));
    return of(realm, cache, number);
}

/// `isolate`, an agent's that begins, asks here.
pub fn install(isolate: *ffi.Isolate) void {
    ffi.v8_Isolate_SetStatelessInstances(isolate, count, &instanceFor);
}

/// Answer the construct call `info` is of `Interface`'s constructor: V8 made the object, and it is whole. False with nothing
/// done for the ones that are the generic callback's.
pub inline fn construct(comptime Interface: type, info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const object = layout.constructed(info) orelse return false;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
    if (storage.constructors.find(&Interface.vtable, object) == null) return false;
    // What a binding's return owes, the generic callback pays.
    if (dom_algorithm.owesAtReturn(isolate)) return false;
    ffi.v8_FunctionCallbackInfo_GiveStateless(info, comptime numberOf(Interface));
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// The instance for a direct member of `Interface` whose receiver has no anchor: V8 checked that it was made from the interface's
/// template. Null for the generic callback's, which asks where the object was made.
pub inline fn receiver(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) ?*const runtime.Instance {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const known = storage.constructors.find(&Interface.vtable, layout.receiverObject(info)) orelse return null;
    return of(known.realm, known.cache, comptime numberOf(Interface));
}

comptime {
    for (kinds) |Interface| {
        // One in a realm's place would be every object's: whatever a member wrote there, all of them would show.
        if (@FieldType(Interface.State, "base") != void) @compileError(Interface.Meta.name ++ " inherits, and codegen lists it as one whose objects have no state");
    }
}
