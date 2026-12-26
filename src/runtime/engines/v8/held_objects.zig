//! Held objects: platform objects with no native half (GitHub #598).
//!
//! `getComputedStyle(element)` answers a new object whose every member reads
//! the element's style: all it keeps is the element. Made as every platform
//! object is - an Instance, its State, a wrapper, the wrapper's record and
//! its anchor, and a finalizer to end them - it cost 3,600 of the 5,300
//! instructions of a call, and a collection 3,000 more (Blink makes two
//! objects, on its one heap: a CSSComputedStyleDeclaration and a wrapper).
//! Here it is one JavaScript object of 24 bytes whose internal field holds
//! the element's own wrapper. V8 keeps the element for it, and a young
//! collection takes it with no callback.
//!
//! Which operations answer so, and the promise their impls keep, is codegen's
//! held_results.zig; `runtime.HeldResult` is what one answers. Counted before
//! it was built (a prototype beside our V8, 2026-12-22): 383 instructions a
//! call, against 718 for an object that points at a cell on the C++ heap,
//! which also waits for a full collection.
//!
//! ## What script sees
//!
//! Nothing new. The object's prototype is its interface's prototype object
//! itself (v8_wrapper.cpp v8_FunctionTemplate_PrepareHeir), so every member,
//! `instanceof` and the constructor are the ones of any other object of the
//! interface; only the layout differs, and the interceptors are its own. Its
//! template is an heir of the interface's, which is what V8 asks of a receiver
//! before it calls a member with a v8::Signature, or calls its function
//! straight from optimized code (interface.zig `signs_receivers`).
//!
//! ## How a member finds what it reads
//!
//! The interface's accessors and operations serve every kind of object. Those
//! of the interfaces with a `held` or a `kept` view ask first whether `this`
//! is such an object (`receiver`): its map's type and size, no CppHeap
//! pointer, a node's own wrapper in its first field, and of a kept one the
//! number of its kind in the second - nine loads (v8_layout_reads.heldOf). If
//! it is, and of a kind of the member's own interface, the view's function runs
//! with the node's instance in the receiver's place, through the same argument
//! conversion, exceptions and result as any member; if not, the member runs as
//! it always did. A member with a direct one asks that first, here as there
//! (direct_members.zig `answerOfKept`, `writeOfKept`). An object of no kind the
//! binding knows, and a held object passed to a member of another interface or
//! as an argument, is no platform object there: the TypeError WebIDL asks for
//! (v8_wrapper.cpp instanceOfObject).
//!
//! ## Kept objects
//!
//! The value of a [SameObject] attribute can be such an object too, when it
//! keeps nothing but the node it is read from: `element.style`, whose
//! declarations are its element's inline block (GitHub #764), and
//! `element.classList`, `relList`, `part`, `attributes` and `dataset`, which say
//! what the element's attributes are at each use, `childNodes` and `children`,
//! and the lists that one kind of element has, `rows`, `cells`, `tBodies` and
//! `labels`, which say what its tree is (GitHub #945, #963). Each was an
//! instance, a State, a wrapper with its record and anchor, two edges in
//! private properties to tie it to the element's wrapper, and a memo of them:
//! 14,200 instructions of the 20,700 of `createElement('i').style`. A kept
//! object is a held one with a second field, so its size tells it from the
//! others, and the node keeps it as it keeps a listener's callback: by a cell
//! of the agent's hold slab (engine.TracedHold), in one word of its rare data,
//! which the wrappers' walk traces from the node.
//!
//! - Who keeps whom. The object's first field keeps the node's wrapper, and by
//!   that the node: `const style = element.style` works on when nothing else
//!   has the element. The node's hold keeps the object while the walk reaches
//!   the node: what script put on it is there at the next read.
//! - The hold is droppable, as a node's wrapper slot is: an object with
//!   nothing of script's on it that nothing reaches goes in a young
//!   collection, and the next read makes another, which no script can tell. V8
//!   gives the dying object and no cell, so the second field has its cell's
//!   number (v8_wrapper.cpp resetKeptObject).
//! - What it is an object of. An interface can have such objects of several
//!   attributes - a DOMTokenList is of `class`, of `rel` or of `part` - and a
//!   member finds the element alone, so the second field has the number of the
//!   object's kind too, an interface with an attribute of its element's (codegen's
//!   held_results.numberOf). Each kind has a template, whose interceptors read
//!   that attribute; an accessor or an operation, which the interface has once,
//!   asks the number (interface.zig `kept_views`).
//! - Which readers have it: the page's. An isolated world's `element.style`,
//!   and that of an element whose realm has ended before it was read, is the
//!   object with an instance that the attribute's own getter makes.
//! - A legacy platform object (WebIDL 3.9) has the interceptors of its
//!   interface, of the element: `dataset` its names, `attributes` its indices
//!   and names. An expando on a dataset is an attribute, and no own property.
//!
//! Blink keeps an InlineCSSStyleDeclaration, a DOMTokenList, a DatasetDOMStringMap
//! and a NamedNodeMap in the element's rare data, and the wrapper of each on the
//! object (core/dom/node_rare_data.h; ScriptWrappable); Gecko keeps them in the
//! element's slots (nsDOMCSSAttributeDeclaration, nsDOMTokenList,
//! nsDOMStringMap, nsDOMAttributeMap; dom/base/FragmentOrElement.h); WebKit in
//! ElementRareData, with wrappers whose opaque root is the element's (dom/
//! ElementRareData.h). All three make a native object; none can tell script
//! anything this form cannot.
//!
//! ## What is not held
//!
//! An object that keeps more than the one it is of (HeldResult.instance), and
//! one of a realm that has left its agent's map: each is an instance as
//! before, from the member's own function. Script cannot tell which it has.
//!
//! ## What makes one
//!
//! A copy of the realm's prepared object, as every wrapper is
//! (v8_wrapper.cpp preparedObject; GitHub #650), here of a second template the
//! interface has in this isolate - and a third, for kept ones - registered
//! under a name no interface has. The realm (WrapperCache.held) keeps a weak
//! handle on it, as plain_node_wrap.zig's table does for the nodes: open while
//! the realm is in its agent's map.
//!
//! ## Isolated worlds
//!
//! A world makes its own, in its own realm, from its realm's prepared object -
//! an agent's automation reads computed styles from one all day. The field
//! holds the node's own wrapper there too, the main world's, which nothing in
//! a world can reach (made for it if the node has none): the members read one
//! kind of object. An object that crosses to another world - an event's
//! detail - is given there as a new one of the same node, and a kept one as
//! that world's own object of the attribute (`inWorld`), as an object with an
//! instance is given as that world's wrapper of it.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const engine = @import("engine");
const ffi = @import("ffi.zig");
const interfaces = @import("interfaces");
const layout = @import("v8_layout.zig");
const context_manager = @import("context_manager.zig");
const node_wrappers = @import("node_wrappers.zig");
const protocol_agents = @import("protocol_agents.zig");
const protocol_worlds = @import("protocol_worlds.zig");
const template_registry = @import("template_registry.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;

const NodeBase = dom.NodeBase;
const rare_data = dom.node_rare_data;

/// One kind of held object, of the interface named `interface`: the ones that an
/// operation answers (codegen's `held_results`), whose number is 0, or the ones
/// that nodes keep for an attribute (`kept_objects`), of the number that codegen
/// gives them.
const Kind = struct { interface: []const u8, number: u8 };

/// Every kind, from what codegen wrote.
const kinds: []const Kind = kinds: {
    @setEvalBranchQuota(400_000);
    var all: []const Kind = &.{};
    for (@typeInfo(interfaces).@"struct".decl_names) |decl| {
        const Interface = @field(interfaces, decl);
        if (@TypeOf(Interface) != type or @typeInfo(Interface) != .@"struct") continue;
        // hasdecl: codegen writes both tables pub, into the generated
        // interfaces alone (codegen/writer.zig writeHeldResults,
        // writeKeptObjects).
        if (@hasDecl(Interface, "held_results")) for (Interface.held_results) |row| {
            if (placeIn(all, 0) == null) all = all ++ .{Kind{ .interface = row[2], .number = 0 }};
            // One that an operation answers has one field, and nothing says of which interface it is.
            if (!std.mem.eql(u8, all[placeIn(all, 0).?].interface, row[2])) @compileError("operations answer held objects of two interfaces: give them numbers, as the kept ones have");
        };
        // hasdecl: as above.
        if (@hasDecl(Interface, "kept_objects")) for (Interface.kept_objects) |row| {
            if (placeIn(all, row[4]) == null) all = all ++ .{Kind{ .interface = row[1], .number = row[4] }};
        };
    }
    for (all) |kind| std.debug.assert(kind.number < 1 << ffi.kept_kind_bits);
    break :kinds all;
};

fn placeIn(comptime list: []const Kind, comptime number: u8) ?usize {
    for (list, 0..) |kind, i| if (kind.number == number) return i;
    return null;
}

/// Where the kind numbered `number` is among a realm's prepared objects.
fn placeOf(comptime number: u8) comptime_int {
    return comptime placeIn(kinds, number).?;
}

/// A realm's prepared held objects, one place a kind: a field of the realm's
/// WrapperCache, used on its agent's thread.
pub const Prepared = struct {
    /// The realm's agent's isolate while the places may be asked: from the
    /// first object the realm makes until `close`.
    isolate: ?*ffi.Isolate = null,
    /// Each a weak handle (v8_Context_PreparedObject). OWNED.
    objects: [kinds.len]?*ffi.Object = @splat(null),

    /// The realm leaves its agent's map or is detached, or its cache ends:
    /// every object from here has an instance.
    pub fn close(self: *Prepared) void {
        for (self.objects) |object| if (object) |prepared| ffi.v8_Object_Dispose(prepared);
        self.* = .{};
    }
};

/// The platform object a held object is of, and the number of the object's kind.
pub const Receiver = struct { of: *runtime.Instance, kind: u8 };

/// What `this` is, when it is a held object, of whichever interface; null for
/// every other receiver, and for one whose node's wrapper was severed (its agent
/// has ended).
pub inline fn receiver(info: *const ffi.FunctionCallbackInfo) ?Receiver {
    return receiverOf(layout.receiverHeld(layout.isolateOf(info), info) orelse return null);
}

/// `receiver` for a member whose v8::Signature V8 checked `this` for.
pub inline fn signedReceiver(info: *const ffi.FunctionCallbackInfo) ?Receiver {
    return receiverOf(layout.signedReceiverHeld(layout.isolateOf(info), info) orelse return null);
}

inline fn receiverOf(held: layout.Held) ?Receiver {
    return .{ .of = (nodeOf(held.slot) orelse return null).instance(), .kind = held.kind };
}

/// The node whose wrapper slot `slot` is. As every node a wrapper names is
/// read (direct_members.nodeOfSlot): the one word a use after free would show
/// in, first.
inline fn nodeOf(slot: *layout.NodeSlot) ?*NodeBase {
    const node: *NodeBase = dom.refcount.nodeOfWrapperSlot(@ptrCast(slot));
    return if (node.ownerIsAddress()) node else null;
}

/// Answer the call `info` of an operation whose result is a held object of
/// `Interface`, of its argument `argument` (typed by the interface `Of`), when
/// that is all there is to do:
/// - the argument is a node's own wrapper, of an interface its type decides:
///   nothing is left to convert, and the main world is calling;
/// - no other of the `arguments` says anything - missing, undefined or null -
///   so the object is of the argument alone (codegen's held_results.zig);
/// - the function is of the node's own realm and `this` is its global, as in
///   every contextual call and `document.defaultView`'s;
/// - the realm has made one before.
/// No script runs and nothing native is made, so no DOM algorithm is entered
/// and no exception can be. False, with nothing done, for every other call:
/// the binding's own steps answer it.
pub inline fn returnedAtOnce(comptime Interface: type, comptime Of: type, info: *const ffi.FunctionCallbackInfo, comptime argument: c_int, comptime arguments: c_int) bool {
    const types = comptime NodeBase.typesImplementing(Of.Meta.name);
    if (comptime types == null) return false;
    const isolate = layout.isolateOf(info);
    const node = switch (layout.nodeArgument(isolate, info, argument)) {
        .slot => |slot| nodeOf(slot) orelse return false,
        .none, .other => return false,
    };
    if (types.? & (@as(u16, 1) << @intCast(node.node_type)) == 0) return false;
    comptime var index: c_int = 0;
    inline while (index < arguments) : (index += 1) {
        if (index != argument and layout.nullishArgument(isolate, info, index) == .other) return false;
    }
    const realm = node.instance().ctx;
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return false));
    if (cache.held.isolate != isolate) return false;
    comptime std.debug.assert(std.mem.eql(u8, kinds[placeOf(0)].interface, Interface.Meta.name));
    const prepared = cache.held.objects[placeOf(0)] orelse return false;
    if (!ffi.v8_FunctionCallbackInfo_ReturnHeldInRealm(info, @ptrCast(@alignCast(realm.engine_ctx orelse return false)), prepared, argument)) return false;
    protocol_agents.countReadPath(isolate, "held_at_once");
    return true;
}

/// Whether `value` is a platform object that has no instance, for a caller that has a handle: a held object, or one of an
/// interface whose objects have no state (stateless_objects.zig).
pub fn isPlatformObject(isolate: *ffi.Isolate, value: *ffi.Value) bool {
    return ffi.v8_Value_IsObject(value) and
        (ffi.v8_Object_HeldInstance(isolate, @ptrCast(value)) != null or ffi.v8_Object_StatelessNumber(isolate, @ptrCast(value)) != 0);
}

/// The prepared held object of `Interface` for the call `info` of an operation
/// of `realm` that answers one of its argument `argument`: its realm's, or -
/// called by an isolated world - its world's realm's. BORROWED from the
/// realm's table. Null when the call is to answer an instance (the head
/// comment says when) - or without memory.
pub inline fn preparedFor(comptime Interface: type, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime argument: c_int, realm: runtime.Context) ?*ffi.Object {
    return preparedOf(Interface, 0, isolate, callingRealm(isolate, info, argument, realm) orelse return null);
}

/// The realm of `realm`'s world that runs the call `info`: `realm` itself in a
/// Browser that made no world - and when argument `argument` is a node's own
/// wrapper, which the main world alone has.
inline fn callingRealm(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime argument: c_int, realm: runtime.Context) ?runtime.Context {
    if (!protocol_worlds.realmMayHaveWorlds(realm) or isOwnWrapper(isolate, info, argument)) return realm;
    return protocol_worlds.wrapperRealm(realm, protocol_worlds.convertingWorld(isolate));
}

/// Whether argument `index` is a node's own wrapper.
inline fn isOwnWrapper(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, comptime index: c_int) bool {
    return switch (layout.wrappedArgument(isolate, info, index)) {
        .node => |slot| slot != null,
        .none, .object => false,
    };
}

/// The prepared object in `realm` of the kind numbered `number`, `Interface`'s.
inline fn preparedOf(comptime Interface: type, comptime number: u8, isolate: *ffi.Isolate, realm: runtime.Context) ?*ffi.Object {
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return null));
    if (cache.held.isolate == isolate) if (cache.held.objects[placeOf(number)]) |prepared| return prepared;
    return prepare(Interface, number, isolate, realm, cache);
}

/// The first object of this kind in `realm`: its template made, the interface
/// object built - the prototype carries everything WebIDL puts on it - and
/// V8's first instance kept for the next ones to be copies of.
noinline fn prepare(comptime Interface: type, comptime number: u8, isolate: *ffi.Isolate, realm: runtime.Context, cache: *WrapperCache) ?*ffi.Object {
    @branchHint(.cold);
    if (!cache.in_realm_map or cache.detached_holder != null) return null;
    const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx orelse return null));
    const entry = context_manager.getEntry(context) orelse return null;
    const own = (template_registry.registeredOrMade(Interface.Meta.name, isolate) catch return null) orelse return null;
    template_registry.ensureInterfaceObjectBuilt(entry, own.index, Interface.Meta.name, isolate, context);
    const name = comptime templateName(kinds[placeOf(number)]);
    const held = template_registry.getRegisteredForIsolate(name, isolate) orelse made: {
        template_registry.makeRoom(isolate, &.{name}) catch return null;
        template_registry.register(name, @import("interface.zig").V8Interface(Interface).createHeldTemplate(isolate, own.template, number), isolate);
        break :made template_registry.getRegisteredForIsolate(name, isolate) orelse return null;
    };
    if (!ffi.v8_FunctionTemplate_PrepareHeir(held.template, own.template, context, held.index)) return null;
    const prepared = ffi.v8_Context_PreparedObject(context, held.index) orelse return null;
    cache.held.isolate = isolate;
    cache.held.objects[placeOf(number)] = prepared;
    return prepared;
}

/// The name a kind's template is registered under: no interface's.
fn templateName(comptime kind: Kind) []const u8 {
    return kind.interface ++ if (kind.number == 0) " (held)" else std.fmt.comptimePrint(" (kept {d})", .{kind.number});
}

/// The call's return value is a new held object of `prepared`'s kind, of its
/// argument `argument`. False - and nothing is returned - when that is no
/// node's own wrapper but a world's: `make` answers it.
pub inline fn returned(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, prepared: *ffi.Object, comptime argument: c_int) bool {
    if (!isOwnWrapper(isolate, info, argument)) return false;
    ffi.v8_FunctionCallbackInfo_ReturnHeld(info, prepared, argument);
    return true;
}

/// A new held object of `prepared`'s kind, of the node `of`, by a handle.
/// OWNED; null without memory.
pub noinline fn make(isolate: *ffi.Isolate, prepared: *ffi.Object, of: *runtime.Instance) ?*ffi.Object {
    @branchHint(.cold);
    const wrapper = node_wrappers.wrapperOfInstance(of) orelse made: {
        // One the page never reached: a world's script made it.
        const wrapper = @import("conversions.zig").instanceToV8InWorld(isolate, of, engine.main_world) catch return null;
        if (!ffi.v8_Value_IsUndefined(wrapper)) break :made @as(*ffi.Object, @ptrCast(wrapper));
        // The conversion's own: no wrapper there.
        ffi.v8_Global_Dispose(wrapper);
        return null;
    };
    // BORROWED: the node's slot, which keeps nothing. Nothing may allocate on V8's heap between here and the call, which
    // reads it first (GitHub #1632).
    return ffi.v8_Object_NewHeld(isolate, prepared, wrapper);
}

/// One row of an interface's `kept_objects` (codegen's held_results.zig).
pub const KeptAttribute = struct {
    /// The interface whose attribute it is, and the attribute's getter.
    Owner: type,
    getter: []const u8,
    /// The object's interface.
    Interface: type,
    /// The word of the node's rare data that has the object's hold.
    field: rare_data.Field,
    /// Where the getter keeps the object it makes itself, with an instance: in
    /// this word, or - null - in the State of the interface, which says where.
    own: ?Own,
    /// The number of the object's kind.
    number: u8,

    /// Whether the attribute of `node` is null now, whatever object it had before (`input.labels`).
    inline fn isNone(comptime self: KeptAttribute, node: *const NodeBase) bool {
        const asked = "kept_none_" ++ self.getter["get_".len..];
        // hasdecl: codegen writes it into the generated interface of an attribute that can be null (held_results.zig `Kept.may_be_null`).
        return if (comptime @hasDecl(self.Owner, asked)) @field(self.Owner, asked)(node) else false;
    }

    /// The word: of an object that is told by its generation (rare_data.Kept), or
    /// of a list that holds its node and clears the word as it ends.
    pub const Own = union(enum) { kept: rare_data.Kept, list: rare_data.Field };

    pub fn ownNamed(comptime name: []const u8) ?Own {
        if (name.len == 0) return null;
        if (@hasField(rare_data.Kept, name)) return .{ .kept = @field(rare_data.Kept, name) };
        return .{ .list = @field(rare_data.Field, name) };
    }

    /// The object that the getter has made itself, if it has.
    inline fn ownObject(comptime self: KeptAttribute, node: *const NodeBase, instance: *const runtime.Instance) ?*runtime.Instance {
        if (comptime self.own) |own| return switch (comptime own) {
            .kept => |kept| rare_data.keptGet(node.rare, kept),
            .list => |field| dom.same_object_cache.keptByNode(node, field),
        };
        return @field(self.Owner, "kept_" ++ self.getter["get_".len..])(instance.stateAs(self.Owner.State).?);
    }
};

/// Answer the call `info` of a kept attribute's getter (the head comment,
/// "Kept objects"): `this` is the page's own wrapper of a node that has the
/// attribute, and the node's object is returned - made now, when it has none.
/// False, with nothing done, for every other receiver, while the attribute is
/// null, and when the realm makes no such object: the getter's own steps answer.
pub inline fn returnedKept(comptime attribute: KeptAttribute, info: *const ffi.FunctionCallbackInfo) bool {
    const isolate = layout.isolateOf(info);
    const node = nodeOf(layout.receiverNodeSlot(isolate, info) orelse return false) orelse return false;
    const instance = node.instance();
    if (!instance.implements(attribute.Owner.State) or attribute.isNone(node)) return false;
    if (rare_data.get(node.rare, attribute.field)) |hold| if (layout.returnNodeWrapper(info, hold)) {
        protocol_agents.countReadPath(isolate, "kept_reads");
        return true;
    };
    return keep(attribute, isolate, info, node, instance);
}

/// The node's first object of `attribute` - or its next, the one before taken
/// by the collector with nothing on it. False without memory, where the realm
/// keeps no held objects, and for a node whose object with an instance the page
/// has already: it stays the same object.
noinline fn keep(comptime attribute: KeptAttribute, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, node: *NodeBase, instance: *runtime.Instance) bool {
    const prepared = preparedOf(attribute.Interface, attribute.number, isolate, instance.ctx) orelse return false;
    if (attribute.ownObject(node, instance)) |own| if (@import("wrapper_cache.zig").mainRecordOf(own) != null) return false;
    const before = rare_data.get(node.rare, attribute.field);
    // The word first, so nothing can fail once the hold is made.
    if (before == null) rare_data.reserveIn(instance, &node.rare, attribute.field) catch return false;
    const hold = ffi.v8_FunctionCallbackInfo_ReturnKept(info, prepared, before, attribute.number) orelse return false;
    if (before == null) {
        rare_data.putReserved(&node.rare, attribute.field, hold);
        dom.wrapper_tracing.keepsObject(node);
    }
    protocol_agents.countReadPath(isolate, "kept_objects_made");
    return true;
}

/// `value`, an object of another world, as `context`'s: when it is a held
/// object, a new one of its kind there, of the same node - and a kept one, that
/// world's own object of the attribute (the head comment, "Isolated worlds").
/// OWNED; null for any other object, and where that realm keeps no held
/// objects. OutOfMemory as protocol_worlds.acrossWorlds's.
pub fn inWorld(isolate: *ffi.Isolate, value: *ffi.Object, context: *ffi.Context, world: engine.WorldId) error{OutOfMemory}!?*ffi.Object {
    const of: *runtime.Instance = @ptrCast(@alignCast(ffi.v8_Object_HeldInstance(isolate, value) orelse return null));
    inline for (kinds) |kind| if (isOf(isolate, kind, value)) {
        if (comptime kind.number != 0) return ownObjectIn(kind.number, isolate, of, world);
        const realm = context_manager.get(context) orelse return null;
        return make(isolate, preparedOf(@field(interfaces, kind.interface), 0, isolate, realm) orelse return null, of);
    };
    return null;
}

/// The name of the interface of `value`, a platform object that has no
/// instance (`isPlatformObject`); null for every other.
pub fn interfaceOf(isolate: *ffi.Isolate, value: *ffi.Object) ?[]const u8 {
    if (ffi.v8_Object_HeldInstance(isolate, value) == null) return @import("stateless_objects.zig").interfaceOf(isolate, value);
    inline for (kinds) |kind| if (isOf(isolate, kind, value)) return kind.interface;
    return null;
}

fn isOf(isolate: *ffi.Isolate, comptime kind: Kind, value: *ffi.Object) bool {
    const registered = template_registry.getRegisteredForIsolate(comptime templateName(kind), isolate) orelse return false;
    return ffi.v8_FunctionTemplate_HasInstance(registered.template, value);
}

/// `world`'s object of the attribute whose kept object, of the kind numbered
/// `number`, the page has of the node `of`: what the attribute's own getter
/// answers, in that world's wrapper. OWNED.
fn ownObjectIn(comptime number: u8, isolate: *ffi.Isolate, of: *runtime.Instance, world: engine.WorldId) error{OutOfMemory}!?*ffi.Object {
    @setEvalBranchQuota(400_000);
    inline for (comptime @typeInfo(interfaces).@"struct".decl_names) |decl| {
        const Owner = @field(interfaces, decl);
        // hasdecl: a generated interface's table is pub (`kinds`).
        if (comptime @TypeOf(Owner) != type or @typeInfo(Owner) != .@"struct" or !@hasDecl(Owner, "kept_objects")) continue;
        inline for (Owner.kept_objects) |row| if (comptime row[4] == number) if (of.implements(Owner.State)) {
            const answer = @field(Owner, row[0])(of) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
            // An attribute that is null now has no object to give, though the page has one of when it was not.
            const object = if (comptime @typeInfo(@TypeOf(answer)) == .optional) answer orelse return null else answer;
            const wrapper = try @import("conversions.zig").instanceToV8InWorld(isolate, object, world);
            // An undefined is the conversion's own (no wrapper there): owned.
            if (ffi.v8_Value_IsUndefined(wrapper)) return @ptrCast(wrapper);
            return @ptrCast(ffi.v8_Global_Clone(wrapper) orelse return error.OutOfMemory);
        };
    }
    return null;
}
