//! What script asks of a whole list at once: an Array of its items, and where an object is in it (lane sel667, GitHub #864).
//!
//! `[...list]`, `Array.from(list)` and `f(...list)` are ECMA-262's iteration: %Array.prototype.values% makes an iterator, and
//! each of its steps reads the list's `length` and then one item. `Array.prototype.indexOf.call(list, object)` reads one item after
//! another. V8 has a callback for each that answers it in one call, beside the indexed interceptor's others
//! (IndexedPropertyHandlerConfiguration, `iterable_to_list` and `index_of`).
//!
//! V8 asks for the Array only where no page can tell the difference: the realm's array iterators step as they were made to, the
//! list has no property of its own, and its prototype's @@iterator and `length` are the interface's (v8 src/codegen/
//! code-stub-assembler.cc BranchIfFastIterableToListInterceptor, src/runtime/runtime-object.cc CheckFastIterableToListPrototype). It
//! does not ask the names an object answers to, so an interface whose named properties hide its members (WebIDL
//! [LegacyOverrideBuiltIns]) gives neither callback: `form.length` is the control named "length". Everything else is iterated.
//!
//! The Array is of the realm the call was made in, whose context V8 calls with, and its items are the list's in the list's world.
//! Neither callback runs script, so the list is the same from the first item to the last.
//!
//! A list whose getter answers for the whole of it (codegen direct_members.zig `Entry.whole`) gives its nodes in runs, and says where a
//! node is; another is asked for one item after the other. A list of texts whose getter is a direct member - an element's classes - gives
//! them all at once.
//!
//! The browsers: Blink gives both callbacks to NodeList alone, [V8EnableIterableToList] and [V8EnableIndexOf], and asks
//! `item(i)` for each item (bind_gen/interface.py make_indexed_property_iterable_to_list_callback). Gecko's proxies hand any list with
//! indexed properties to SpiderMonkey in one call too, for `Array.prototype.slice` (dom/bindings/Codegen.py
//! CGDOMJSProxyHandler_getElements). Crane gives the first to every list that is iterated this way, `[...el.children]` and
//! `[...el.classList]` too, and the second to every list of nodes.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const direct_members = @import("direct_members.zig");
const world_members = @import("world_members.zig");
const protocol_agents = @import("protocol_agents.zig");
const webidl_conversions = @import("webidl_conversions.zig");

const NodeBase = dom.NodeBase;

/// `index_of`'s "no": V8's kMaxUInt32.
const not_found = std.math.maxInt(u32);

/// `iterable_to_list` of a list whose items only its indexed getter gives: V8 reads each through it. With `held`, `Interface` is the view
/// of lists that have no instance (held_objects.zig), whose members are functions of the node they are of.
pub fn Items(comptime Interface: type, comptime held: bool) type {
    return struct {
        pub const index_of: ?ffi.IndexedPropertyIndexOfCallback = null;

        pub fn iterableToList(info: *const ffi.PropertyCallbackInfo) callconv(.c) void {
            const of: ?*anyopaque = if (comptime held) ffi.v8_PropertyCallbackInfo_HolderHeldInstance(info) else info.holderInstance();
            ffi.v8_PropertyCallbackInfo_ReturnList(info, lengthOf(Interface, @ptrCast(@alignCast(of))), null);
        }
    };
}

/// `iterable_to_list` of a list of texts, whose indexed getter `read` answers, a direct member of `Definer`'s: they are made Strings in the
/// Array, all at once. No object is one of them.
pub fn Texts(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime read: anytype) type {
    return struct {
        pub const index_of: ?ffi.IndexedPropertyIndexOfCallback = null;

        /// More than an element has classes, but for one whose list V8 reads through the getter.
        const most = 64;

        pub fn iterableToList(info: *const ffi.PropertyCallbackInfo) callconv(.c) void {
            const isolate = layout.isolateOfProperty(info);
            var items: [most]ffi.ListItem = undefined;
            if (textsOf(isolate, info, &items)) |given| {
                if (ffi.v8_PropertyCallbackInfo_SetReturnList(info, given.ptr, given.len)) return protocol_agents.countReadPath(isolate, "direct_member_calls");
            }
            ffi.v8_PropertyCallbackInfo_ReturnList(info, lengthOf(Interface, listOf(holder, info)), null);
        }

        /// The list's texts, BORROWED from what it is of; null for one that has more, or a text with half a surrogate pair, or whose getter
        /// is the generic callback's.
        fn textsOf(isolate: *ffi.Isolate, info: *const ffi.PropertyCallbackInfo, items: *[most]ffi.ListItem) ?[]const ffi.ListItem {
            const list = direct_members.holderState(Interface, holder, isolate, info, false) catch return null;
            for (items, 0..) |*item, index| {
                const text = (direct_members.askIndexed(.auto, Definer, read, list, @intCast(index)) catch return null) orelse return items[0..index];
                item.* = webidl_conversions.textItem(text) orelse return null;
            }
            return null;
        }
    };
}

/// Both callbacks of a list of nodes, whose indexed getter is `getter` and is answered by `read`, a direct member of `Definer`'s. A `kept`
/// list has no instance (held_objects.zig): its members, and `read`, are functions of the node it is of.
pub fn Nodes(comptime Interface: type, comptime holder: direct_members.Holder, comptime Definer: type, comptime read: anytype, comptime getter: anytype) type {
    return struct {
        pub const index_of: ?ffi.IndexedPropertyIndexOfCallback = &indexOf;

        /// Whether the getter answers for the whole list.
        const whole = direct_members.declares(Definer, "item_run");

        pub fn iterableToList(info: *const ffi.PropertyCallbackInfo) callconv(.c) void {
            protocol_agents.countReadPath(layout.isolateOfProperty(info), "direct_member_calls");
            ffi.v8_PropertyCallbackInfo_ReturnList(info, lengthOf(Interface, listOf(holder, info)), &wrappers);
        }

        /// Where the wrappers are of the items from `from` on: at most `room` of them, and none from the first on that has no
        /// wrapper in the list's world yet, which its getter makes.
        ///
        /// Nothing here makes anything while it has read the place of a wrapper, so none goes before V8 holds it. A node that script
        /// never saw gets its wrapper here when it is the first asked for, and is the only one of its run.
        fn wrappers(info: *const ffi.PropertyCallbackInfo, from: u32, places: [*]*const anyopaque, room: u32) callconv(.c) u32 {
            const isolate = layout.isolateOfProperty(info);
            const list = direct_members.holderState(Interface, holder, isolate, info, true) catch |why| switch (why) {
                error.AskGeneric => return 0,
                // A kept list is the page's.
                error.Elsewhere => return if (comptime holder == .kept) 0 else world_members.wrappersOf(Interface, Definer, read, info, from, places[0..room]),
            };
            if (comptime whole) {
                // The nodes, and then in the place of each where its wrapper is.
                const nodes = run(Definer, list, from, places[0..room]);
                for (nodes, places, 0..) |node, *place, index| {
                    const made = !layout.hasWrapper(&node.wrapper);
                    if (made and (index > 0 or !direct_members.giveWrapper(isolate, node))) return @intCast(index);
                    place.* = &node.wrapper;
                    if (made) return 1;
                }
                return @intCast(nodes.len);
            }
            for (places[0..room], from..) |*place, index| {
                const item = (direct_members.askIndexed(.auto, Definer, read, list, @intCast(index)) catch null) orelse return @intCast(index - from);
                if (!layout.hasWrapper(&item.wrapper)) return @intCast(index - from);
                place.* = &item.wrapper;
            }
            return room;
        }

        /// `index_of`: the first index in `[start, end)` whose item is `value`, and in `length`, which comes as what script read,
        /// how many items there are: V8 looks past them itself. The list and a wrapper of the same node are of one world, so the item
        /// is `value` when it is its node.
        fn indexOf(value: *const ffi.Value, start: u32, end: u32, length: *u32, info: *const ffi.PropertyCallbackInfo) callconv(.c) u32 {
            const isolate = layout.isolateOfProperty(info);
            const instance = listOf(holder, info) orelse {
                length.* = 0;
                return not_found;
            };
            length.* = Interface.get_length(instance) catch 0;
            const wanted = nodeOf(isolate, value) orelse return not_found;
            protocol_agents.countReadPath(isolate, "direct_member_calls");
            const list = if (comptime holder == .kept) @as(*const NodeBase, dom.node_base.ofState(instance.state)) else @as(*const Interface.State, instance.stateAs(Interface.State) orelse return not_found);
            if (comptime whole) if (Definer.direct_item_place(direct_members.stateOfDefiner(Definer, list), wanted, start)) |found| {
                const place = found orelse return not_found;
                return if (place < end) place else not_found;
            } else |_| {};
            for (start..@max(start, @min(end, length.*))) |index| {
                const item = direct_members.askIndexed(.auto, Definer, read, list, @intCast(index)) catch
                    dom.instance_bridge.getNodeBase((getter(instance, @intCast(index)) catch return not_found) orelse return not_found);
                if ((item orelse return not_found) == wanted) return @intCast(index);
            }
            return not_found;
        }
    };
}

/// The nodes of `list`, whose getter answers for the whole of it, from `from` on, written where `places` are: a pointer each.
pub fn run(comptime Definer: type, list: anytype, from: u32, places: []*const anyopaque) []const *const NodeBase {
    const nodes: []*const NodeBase = @ptrCast(places);
    return nodes[0..Definer.direct_item_run(direct_members.stateOfDefiner(Definer, list), from, nodes)];
}

/// The list `info`'s holder is the wrapper of, or the node that a `kept` one is of; null for one its realm's end took it from.
fn listOf(comptime holder: direct_members.Holder, info: *const ffi.PropertyCallbackInfo) ?*runtime.Instance {
    const of: ?*anyopaque = if (comptime holder == .kept) ffi.v8_PropertyCallbackInfo_HolderHeldInstance(info) else info.holderInstance();
    return @ptrCast(@alignCast(of));
}

/// How many items `list` has, or -1 for V8 to read `length` as script does: that read throws what script is to catch.
fn lengthOf(comptime Interface: type, list: ?*runtime.Instance) i64 {
    return Interface.get_length(list orelse return -1) catch -1;
}

/// The node `value` is a wrapper of, in whichever world.
fn nodeOf(isolate: *ffi.Isolate, value: *const ffi.Value) ?*const NodeBase {
    return switch (layout.wrappedLocal(isolate, value)) {
        .none => null,
        .node => |slot| direct_members.nodeOfSlot(slot orelse return null) catch null,
        .object => |link| world_members.nodeOf(link),
    };
}
