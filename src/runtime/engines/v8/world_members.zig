//! A direct member called from an isolated world (lane bind621, GitHub #621).
//!
//! An isolated world is where script that is not the page's reads the page: a content script, and the script an automation
//! framework runs beside every page it drives - a locator that walks the tree, reads each element's role and text and gives
//! nodes back. Its calls are the page's, and only its wrappers are not: each world has its own of every object, found in a
//! table where the main world's is a word of the object (world_records.zig). So a member that is answered from its object for
//! the page (direct_members.zig) is answered from it here too, and what differs is the ends of the call: the receiver, and an
//! argument that is a node, are named by the world's record and not by the node's own anchor, and a result that is an object is
//! that world's wrapper of it.
//!
//! The page's calls pay nothing for this: the one question they ask, whether the receiver is the main world's wrapper, is one
//! they asked before, and the other answer leaves the member's callback with a jump to the function here.
//!
//! THE WORLD OF A CALL is its receiver's, as it is for the page's calls (direct_members.zig, "Worlds"): objects of two worlds
//! never meet in script. The table that is asked is the one the receiver's own record is in - one world of one page's realm - so
//! a node of another realm (a frame's document) has no record there and is the generic callback's, as is one the world has not
//! seen yet.
//!
//! The browsers: Blink's bindings take the main world's short way in V8SetReturnValue and look any other world's wrapper up in
//! the DOMDataStore of the current world (platform/bindings/dom_data_store.h SetReturnValueFast, `wrapper_map_`): 311
//! instructions of a `node.firstChild` where the page's is 150. WebKit's JSDOMBinding asks `globalObject->world()`: the normal
//! world's wrapper is inline in the object, another's in the world's `wrappers()` map (JSDOMWrapperCache.h getCachedWrapper).
//! Gecko's Xray wrappers hold the page's own reflector and have no table.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const dom = @import("dom");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const direct_members = @import("direct_members.zig");
const held_objects = @import("held_objects.zig");
const list_arrays = @import("list_arrays.zig");
const named_members = @import("named_members.zig");
const protocol_agents = @import("protocol_agents.zig");
const string_caches = @import("string_caches.zig");
const world_node_wrap = @import("world_node_wrap.zig");
const wrapper_cache = @import("wrapper_cache.zig");
const binding_plumbing = @import("binding_plumbing.zig");

const NodeBase = dom.NodeBase;
const AskGeneric = direct_members.AskGeneric;
const checks = builtin.mode == .debug;

/// `direct_members.answer` for a receiver that is an isolated world's wrapper: the whole of the call.
pub fn Member(comptime Interface: type, comptime checked: direct_members.Receiver, comptime read: anytype, comptime rest: direct_members.Rest) type {
    return struct {
        pub noinline fn call(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
            answer(info) catch return rest(info);
        }

        fn answer(info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
            const isolate = layout.isolateOf(info);
            const link = direct_members.platformLinkOfReceiver(checked, isolate, info);
            const Of = @typeInfo(@TypeOf(read)).@"fn".param_types[0].?;
            const receiver = if (comptime Of == *const NodeBase) node: {
                const node = nodeOf(link) orelse return error.AskGeneric;
                // V8 has told that of a signed one.
                if (comptime checked != .signed) if (!node.instance().implements(Interface.State)) return error.AskGeneric;
                break :node node;
            } else direct_members.partOf(Of, try direct_members.stateOfLink(Interface, link));
            if (comptime direct_members.writesTexts(read)) {
                try direct_members.answerTexts(read, receiver, info);
                return protocol_agents.countReadPath(isolate, "direct_member_calls");
            }
            if (comptime direct_members.takesBytes(read)) {
                try direct_members.answerBytes(read, receiver, isolate, info);
                return protocol_agents.countReadPath(isolate, "direct_member_calls");
            }
            if (comptime direct_members.writesUtf8(read)) {
                try direct_members.answerUtf8(read, info);
                return protocol_agents.countReadPath(isolate, "direct_member_calls");
            }
            if (comptime direct_members.takesCharacters(read)) {
                try direct_members.answerCharacters(read, receiver, isolate, info);
                return protocol_agents.countReadPath(isolate, "direct_member_calls");
            }
            try answerBeside(read, receiver, link, isolate, info);
            protocol_agents.countReadPath(isolate, "direct_member_calls");
        }
    };
}

/// What `read`, whose object `receiver` is, answers to the call `info`, of a script of the world that the wrapper `link` is of.
fn answerBeside(comptime read: anytype, receiver: anytype, link: layout.PlatformLink, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) callconv(hot) AskGeneric!void {
    const parameters = @typeInfo(@TypeOf(read)).@"fn".param_types;
    const result: direct_members.Answered(read) = if (comptime parameters.len == 2 and parameters[1].? == ?*const NodeBase)
        read(receiver, try nodeArgument(isolate, info))
    else
        direct_members.ask(.auto, read, receiver, isolate, info);
    const value = try result;
    if (comptime objectOf(@TypeOf(value))) {
        const object = value orelse return layout.returnNull(isolate, info);
        if (!layout.returnNodeWrapper(info, wrapperBeside(link, instanceOf(object)) orelse return error.AskGeneric)) return error.AskGeneric;
    } else {
        const left = try direct_members.setResult(isolate, info, value);
        if (comptime checks) invariant.assert(left == .nothing, @src());
    }
}

/// `direct_members.answerOfKept` of an object that a node keeps for an isolated world (held_objects.zig): a text or a number is every
/// world's, and an object that it answers with is that world's wrapper of it.
pub fn answerOfKept(comptime read: anytype, held: held_objects.InWorld, info: *const ffi.FunctionCallbackInfo) callconv(hot) bool {
    const node: *const NodeBase = dom.node_base.ofState(held.of.state);
    if (comptime !direct_members.returnsWrapper(direct_members.Payload(read))) return direct_members.answerOfKept(read, node, info);
    const isolate = layout.isolateOf(info);
    answerBeside(read, node, held.link, isolate, info) catch return false;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return true;
}

/// The node that keeps the object an interceptor's holder is for an isolated world; null for any other holder.
pub noinline fn nodeOfKept(isolate: *ffi.Isolate, info: *const ffi.PropertyCallbackInfo) ?*const NodeBase {
    return nodeOf((layout.holderKeptInWorld(isolate, info) orelse return null).link);
}

/// `direct_members.answerKept` for a receiver that is an isolated world's wrapper: the whole of the call.
pub fn Kept(comptime Interface: type, comptime node_interface: bool, comptime kept: anytype, comptime rest: direct_members.Rest) type {
    return struct {
        pub noinline fn call(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
            answer(info) catch return rest(info);
        }

        fn answer(info: *const ffi.FunctionCallbackInfo) AskGeneric!void {
            const isolate = layout.isolateOf(info);
            const link = layout.signedReceiverPlatformLink(isolate, info);
            const owner: *const runtime.Instance = if (comptime node_interface)
                (nodeOf(link) orelse return error.AskGeneric).instance()
            else
                (try direct_members.stateOfLink(Interface, link)).instance;
            const child = if (comptime @typeInfo(@TypeOf(kept)).@"fn".param_types[0].? == *const NodeBase)
                kept(dom.node_base.ofState(owner.state))
            else
                kept(owner.stateAs(Interface.State) orelse return error.AskGeneric);
            const record = wrapper_cache.recordBeside(recordOf(link) orelse return error.AskGeneric, child orelse return error.AskGeneric) orelse return error.AskGeneric;
            // Both edges between this world's two wrappers are in place (Cell.same_object_owner).
            if (record.same_object_owner != owner) return error.AskGeneric;
            if (!layout.returnNodeWrapper(info, @ptrCast(&record.wrapper))) return error.AskGeneric;
            protocol_agents.countReadPath(isolate, "direct_member_calls");
        }
    };
}

/// `direct_members.answerIndexed` for a holder of an isolated world's.
pub noinline fn indexed(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime read: anytype, index: u32, info: *const ffi.PropertyCallbackInfo) direct_members.Indexed {
    const isolate = layout.isolateOfProperty(info);
    const list = holderOf(Interface, holder, isolate, info) catch return .ask_generic;
    const item = (direct_members.askIndexed(.auto, Definer, read, list.state, index) catch return .ask_generic) orelse return .no_such_index;
    if (!layout.returnPropertyWrapper(info, wrapperBeside(list.link, instanceOf(item)) orelse return .ask_generic)) return .ask_generic;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return .answered;
}

/// `list_arrays.Nodes.wrappers` for a holder of an isolated world's: where that world's wrappers of the items are.
pub noinline fn wrappersOf(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime read: anytype, info: *const ffi.PropertyCallbackInfo, from: u32, places: []*const anyopaque) u32 {
    const list = holderOf(Interface, holder, layout.isolateOfProperty(info), info) catch return 0;
    if (comptime direct_members.declares(Definer, "item_run")) {
        const nodes = list_arrays.run(Definer, list.state, from, places);
        // One that the world has not met gets its wrapper here when it is the first asked for, and is the only one of its run
        // (list_arrays.Nodes.wrappers).
        for (nodes, places[0..nodes.len], 0..) |node, *place, index| place.* = wrapperThere(list.link, node.instance()) orelse {
            if (index > 0) return @intCast(index);
            place.* = wrapperBeside(list.link, node.instance()) orelse return 0;
            return 1;
        };
        return @intCast(nodes.len);
    }
    for (places, from..) |*place, index| {
        const item = (direct_members.askIndexed(.auto, Definer, read, list.state, @intCast(index)) catch null) orelse return @intCast(index - from);
        place.* = wrapperThere(list.link, instanceOf(item)) orelse return @intCast(index - from);
    }
    return @intCast(places.len);
}

/// `wrapperBeside` of an object that has a wrapper there already.
fn wrapperThere(link: layout.PlatformLink, object: *const runtime.Instance) ?*const anyopaque {
    const wrapper = placeOf(wrapper_cache.recordBeside(recordOf(link) orelse return null, object) orelse return null) orelse return null;
    return if (layout.hasWrapper(wrapper)) wrapper else null;
}

/// `named_members.answer` for a holder of an isolated world's, of a name whose value is an object.
pub noinline fn named(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime read: anytype, comptime whole: named_members.Whole, name: *const ffi.Name, info: *const ffi.PropertyCallbackInfo) named_members.Named {
    const isolate = layout.isolateOfProperty(info);
    const of = holderOf(Interface, holder, isolate, info) catch return .ask_generic;
    const text = string_caches.propertyText(isolate, name) orelse return .ask_generic;
    const value = (read(direct_members.stateOfDefiner(Definer, of.state), text) catch return .ask_generic) orelse {
        protocol_agents.countReadPath(isolate, "direct_named_misses");
        return .no_such_name;
    };
    if (named_members.isHidden(whole, of.state, name, info)) return .no_such_name;
    if (!layout.returnPropertyWrapper(info, wrapperBeside(of.link, instanceOf(value)) orelse return .ask_generic)) return .ask_generic;
    protocol_agents.countReadPath(isolate, "direct_member_calls");
    return .answered;
}

/// What an interceptor's holder is in its world: a wrapper there, the holder itself or - of an object that a node keeps for the world -
/// the node's, and what the holder's direct members are given.
fn HolderOf(comptime Interface: type, comptime holder: direct_members.Holder) type {
    return struct { link: layout.PlatformLink, state: holder.Of(Interface) };
}

fn holderOf(comptime Interface: type, comptime holder: direct_members.Holder, isolate: *ffi.Isolate, info: *const ffi.PropertyCallbackInfo) callconv(hot) AskGeneric!HolderOf(Interface, holder) {
    if (comptime holder == .kept) {
        const held = layout.holderKeptInWorld(isolate, info) orelse return error.AskGeneric;
        return .{ .link = held.link, .state = nodeOf(held.link) orelse return error.AskGeneric };
    }
    const link = layout.holderPlatformLink(isolate, info);
    return .{ .link = link, .state = (try direct_members.stateOfLink(Interface, link)).state };
}

/// The node `link` names; null for a wrapper that was severed, which names nothing, and for one of another kind of object.
pub fn nodeOf(link: layout.PlatformLink) ?*const NodeBase {
    const instance = direct_members.instanceOfLink(link) catch return null;
    if (instance.vtable.counted == null) return null;
    const node = dom.node_base.ofState(instance.state);
    return if (node.ownerIsAddress()) node else null;
}

/// The call's first argument, of a type `Node?`: a node by its wrapper in any world, as the generic conversion takes it.
fn nodeArgument(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo) AskGeneric!?*const NodeBase {
    return switch (layout.nodeArgument(isolate, info, 0)) {
        .none => null,
        .slot => |slot| try direct_members.nodeOfSlot(slot),
        .other => switch (layout.wrappedArgument(isolate, info, 0)) {
            .object => |link| nodeOf(link) orelse error.AskGeneric,
            .none, .node => error.AskGeneric,
        },
    };
}

/// Whether a direct member's result of type `T` is an object.
fn objectOf(comptime T: type) bool {
    return switch (T) {
        ?*const NodeBase, ?*NodeBase, ?*const runtime.Instance, ?*runtime.Instance => true,
        else => false,
    };
}

inline fn instanceOf(object: anytype) *const runtime.Instance {
    return switch (@TypeOf(object)) {
        *const NodeBase, *NodeBase => object.instance(),
        else => object,
    };
}

/// The world's record that `link` is, or null for a wrapper no cache holds.
pub fn recordOf(link: layout.PlatformLink) callconv(hot) ?*const wrapper_cache.Cell {
    return @ptrCast(@alignCast(link.worldRecord() orelse return null));
}

/// Where the wrapper of `object` is in the world and the realm of the wrapper `link` is of; a node that has none there gets one
/// (world_node_wrap.zig). Null where that takes the long way, and for any other object with none. BORROWED for the call, which makes
/// nothing after.
fn wrapperBeside(link: layout.PlatformLink, object: *const runtime.Instance) ?*const anyopaque {
    const beside = recordOf(link) orelse return null;
    return placeOf(wrapper_cache.recordBeside(beside, object) orelse made: {
        if (object.vtable.counted == null) return null;
        const cache = beside.cache();
        break :made world_node_wrap.wrap(cache.isolate orelse return null, cache, @constCast(object)) orelse return null;
    });
}

/// A record that is boxed is held by a Global, not by the word itself.
fn placeOf(record: *const wrapper_cache.Cell) callconv(hot) ?*const anyopaque {
    return if (record.bits.boxed) null else @ptrCast(&record.wrapper);
}
