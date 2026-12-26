//! An event whose attributes are the members of its init dictionary (GitHub
//! #808): what it keeps, its constructor, its getters, its teardown and what
//! it names to the collector, all from one description - the dictionary
//! struct codegen writes (its field types, `member_defaults` and
//! `nullable_members`). Nothing is listed a second time, so no member can be
//! stored and not kept alive, or kept and not let go.
//!
//! Gecko does it so: CGEventClass (dom/bindings/Codegen.py) makes an event's
//! class from its interface - each member's storage, what is traced, what is
//! cycle collected - and refuses a type it has no rule for. Blink and WebKit
//! write each event by hand (SnapEvent's constructor, fields, getters and
//! Trace name its two members each); seventy of Crane's had been left empty.
//! Comptime and not codegen, because the generated struct says all of it and
//! an impl's functions stay the binding map (src/webidl/AGENTS.md).
//!
//! What keeps a member, by its type:
//! - a number, a boolean, an enumeration's value: its value;
//! - a string: a copy of the event's own;
//! - a node: a counted hold (dom.node_holds; GitHub #785), named to the
//!   collector;
//! - another platform object, and a value of `any`: a hold the collector
//!   traces from the event (engine.TracedValueHold), as CustomEvent's detail;
//! - a sequence, as the frozen array its attribute is, and a dictionary, as an
//!   object: made once, when the event is, and held as the last;
//! - a union: what keeps the type its value has.
//! No strong handle: a member that reaches its event is collected with it.
//!
//! An impl with such an event:
//!
//!   pub const InternalState = dom.dictionary_event.DictionaryEvent(SnapEvent, dictionaries.SnapEventInit);
//!   pub const initOwn = InternalState.initOwn;
//!   pub const deinitOwn = InternalState.deinitOwn;
//!
//! and one line in its constructor and in each getter. An event whose
//! attributes are made from its dictionary's members and are not those members
//! - DeviceMotionEvent's acceleration object from three numbers - gives, in the
//! dictionary's place, a struct of its own with the members its attributes
//! return, `base` first.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const event_construction = @import("event_construction.zig");
const instance_bridge = @import("instance_bridge.zig");
const node_holds = @import("node_holds.zig");
const same_object = @import("same_object.zig");

const Instance = runtime.Instance;

/// The state (runtime.OwnState, by value in the event) and the steps of the
/// event interface `Interface`, whose constructor takes `Dict`.
pub fn DictionaryEvent(comptime Interface: type, comptime Dict: type) type {
    return struct {
        const Self = @This();
        pub const embedded_in_state = true;
        /// The dictionary's own members, by name.
        pub const Member = std.meta.FieldEnum(Kept(Interface, Dict));

        kept: Kept(Interface, Dict) = .{},

        fn of(event: *const Instance) ?*Self {
            return runtime.OwnState(Interface.State, Self).get(event);
        }

        /// The interface's own construction step: nothing kept yet.
        pub fn initOwn(event: *Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
            runtime.OwnState(Interface.State, Self).createFor(Made, event).* = .{};
        }

        /// The interface's own destruction step: every member let go.
        pub fn deinitOwn(event: *Instance) void {
            const self = of(event) orelse return;
            // An event freed before script saw it is on its realm's list of owners with no wrapper.
            var traced = false;
            inline for (comptime std.meta.fieldNames(Kept(Interface, Dict))) |name| traced = traced or @field(self.kept, name).isTraced();
            if (traced) engine.forgetUnwrappedTracedOwner(event);
            inline for (comptime std.meta.fieldNames(Kept(Interface, Dict))) |name| @field(self.kept, name).release(event, name);
            runtime.OwnState(Interface.State, Self).remove(event);
        }

        /// VTable.trace_held_nodes: the collector keeps each member while the event is reached.
        pub fn traceHeldNodes(event: *Instance, tracer: *engine.Tracer) void {
            const self = of(event) orelse return;
            inline for (comptime std.meta.fieldNames(Kept(Interface, Dict))) |name| @field(self.kept, name).trace(tracer);
        }

        /// The constructor steps, `given` the constructor's dictionary argument: `Dict`, or a webidl.Opt of it.
        ///
        /// DOM 2.4 "constructing events": the inner event creation steps, then each member of the dictionary - of each it
        /// inherits from first - initializes the attribute of its name. A step that fails leaves the event to its caller,
        /// which frees it whole: `deinitOwn` lets go of the members taken before it.
        pub fn construct(event: *Instance, event_type: runtime.DOMString, given: anytype) !void {
            const dict: Dict = if (@TypeOf(given) == Dict) given else if (given.was_passed) given.value else emptyOf(Dict);
            try constructParent(Interface.Meta.ParentInterface, event, event_type, dict.base);
            try keep(event, dict);
        }

        /// The second half of `construct`, and the whole of it for an interface that is no event (`DictionaryObject`): each
        /// attribute is initialized to the dictionary's member of its name.
        pub fn keep(object: *Instance, given: anytype) !void {
            const dict: Dict = if (@TypeOf(given) == Dict) given else if (given.was_passed) given.value else emptyOf(Dict);
            const self = of(object) orelse return error.InvalidStateError;
            inline for (comptime std.meta.fieldNames(Kept(Interface, Dict))) |name| {
                if (valueOf(Dict, dict, name)) |value| try @field(self.kept, name).take(object, name, value);
            }
        }

        /// The value the attribute of `member`'s name was initialized to, the caller's to release as any getter's result:
        /// null for a nullable member given none, and for one that has no default and was not given.
        pub fn get(event: *Instance, comptime member: Member) anyerror!Attribute(member) {
            const self = of(event) orelse return error.InvalidStateError;
            const value = try @field(self.kept, @tagName(member)).read(event);
            if (comptime !isAlwaysSet(Dict, @tagName(member))) return value;
            // Null only for an event whose constructor never ran.
            return value orelse error.InvalidStateError;
        }

        /// What `get` returns: the member's type - a sequence's and a dictionary's is the script value made of it - and
        /// optional unless it always has a value.
        pub fn Attribute(comptime member: Member) type {
            const Value = @FieldType(Kept(Interface, Dict), @tagName(member)).Attribute;
            return if (isAlwaysSet(Dict, @tagName(member))) Value else ?Value;
        }
    };
}

/// The state and the steps of an interface that is no event and is made of a dictionary too, of which it returns the members
/// (GitHub #223): VideoColorSpace, RTCSessionDescription, the attributes RTCError adds to a DOMException. Its constructor calls
/// `keep`.
pub const DictionaryObject = DictionaryEvent;

/// The steps of an event's parent interfaces, `dict` being the dictionary its own inherits from: DOM's inner event creation
/// steps, UIEvent's, and those of a parent that is a dictionary event itself.
fn constructParent(comptime Parent: type, event: *Instance, event_type: runtime.DOMString, dict: anytype) !void {
    const Dict = @TypeOf(dict);
    if (comptime !@hasField(Dict, "base")) return event_construction.innerEventCreationSteps(event, event_type, event_construction.eventInitFrom(dict));
    if (comptime std.mem.eql(u8, Parent.Meta.name, "UIEvent")) {
        try event_construction.innerEventCreationSteps(event, event_type, event_construction.eventInitFrom(dict.base));
        return event_construction.initializeUIEvent(event, event_construction.uiEventInitFrom(dict));
    }
    // A dictionary that adds nothing (ExtendableEventInit) leaves its interface nothing to keep.
    if (comptime @typeInfo(Dict).@"struct".field_names.len == 1) return constructParent(Parent.Meta.ParentInterface, event, event_type, dict.base);
    // The parent's own state: its impl's InternalState is this type (runtime.OwnState holds it to that).
    return DictionaryEvent(Parent, Dict).construct(event, event_type, dict);
}

/// In a struct given in a dictionary's place: objects an operation answers with, each time in a new sequence
/// (TextFormatUpdateEvent's getTextFormats()). They are no nodes.
pub const Objects = struct { items: []const *Instance };

/// Objects a constructor makes for its event to keep: the constructor's, until the event keeps them by their wrappers.
/// `errdefer made.release();` frees what a failure leaves with no other owner.
pub fn MadeObjects(comptime most: usize) type {
    return struct {
        links: [most]?same_object.Link = @splat(null),

        pub fn add(self: *@This(), object: *Instance) *Instance {
            for (&self.links) |*link| if (link.* == null) {
                link.* = .to(object);
                return object;
            };
            invariant.fail(@src(), "a constructor makes at most as many objects as it says");
        }
        pub fn release(self: *const @This()) void {
            for (self.links) |made| if (made) |link| link.instance.releaseIfUnwrapped(link.generation);
        }
    };
}

// ============================================================================
// What the generated dictionary struct says
// ============================================================================

/// The struct with one keeper for each own member of `Dict`, by its name.
fn Kept(comptime Interface: type, comptime Dict: type) type {
    @setEvalBranchQuota(20_000);
    const info = @typeInfo(Dict).@"struct";
    var names: [info.field_names.len][:0]const u8 = undefined;
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]std.builtin.Type.Struct.FieldAttributes = undefined;
    var at: usize = 0;
    for (info.field_names, info.field_types) |name, Field| {
        // The inherited dictionary, whose members are its own interface's (`constructParent`).
        if (std.mem.eql(u8, name, "base")) continue;
        const Keeper = KeeperOf(Interface, Dict, name, Payload(Field));
        names[at] = name;
        types[at] = Keeper;
        attrs[at] = .{ .default_value_ptr = &Keeper.empty };
        at += 1;
    }
    return @Struct(.auto, null, names[0..at], types[0..at], attrs[0..at]);
}

fn KeeperOf(comptime Interface: type, comptime Dict: type, comptime name: []const u8, comptime Value: type) type {
    if (Value == runtime.DOMString or Value == runtime.USVString) return KeptString(Value);
    if (Value == *Instance) return KeptObject;
    if (Value == runtime.JSValue) return KeptValue;
    if (Value == Objects) return KeptObjects;
    return switch (@typeInfo(Value)) {
        .bool, .int, .float, .@"enum" => KeptNumber(Value),
        .pointer => |info| if (info.size == .slice) KeptConverted else @compileError(Interface.Meta.name ++ "." ++ name ++ ": no rule for a " ++ @typeName(Value)),
        // hasdecl: every dictionary struct codegen writes has the marker; another struct is a type with no rule.
        .@"struct" => if (@hasDecl(Value, "webidl_dictionary")) KeptConverted else @compileError(Interface.Meta.name ++ "." ++ name ++ ": no rule for a " ++ @typeName(Value)),
        .@"union" => KeptUnion(Interface, Dict, name, Value),
        else => @compileError(Interface.Meta.name ++ ": dom.dictionary_event has no rule for keeping the member \"" ++ name ++ "\" of " ++ @typeName(Dict) ++ ", a " ++ @typeName(Value) ++
            ": give the type one here, or keep the member in the interface's own state by its specification"),
    };
}

/// Whether `M` is a webidl.Opt: an optional member whose absence differs from its null.
fn isOpt(comptime M: type) bool {
    return @typeInfo(M) == .@"struct" and @hasField(M, "was_passed") and @hasField(M, "value");
}

/// Member type `M` without what says that it may be absent or null.
fn Payload(comptime M: type) type {
    if (isOpt(M)) return Payload(@FieldType(M, "value"));
    if (@typeInfo(M) == .optional) return Payload(@typeInfo(M).optional.child);
    return M;
}

/// The value of `dict`'s member `name`: the one it was given, else its IDL default, else null.
fn valueOf(comptime Dict: type, dict: Dict, comptime name: []const u8) ?Payload(@FieldType(Dict, name)) {
    const field = @field(dict, name);
    if (comptime isOpt(@TypeOf(field))) {
        // Given null is null, whatever the default.
        if (field.was_passed) return field.value;
        return comptime defaultOf(Dict, name);
    }
    if (comptime @typeInfo(@TypeOf(field)) == .optional) return field orelse comptime defaultOf(Dict, name);
    return field;
}

fn defaultEntry(comptime Dict: type, comptime name: []const u8) ?usize {
    @setEvalBranchQuota(20_000);
    if (!@hasDecl(Dict, "member_defaults")) return null;
    for (Dict.member_defaults, 0..) |entry, i| if (std.mem.eql(u8, entry[0], name)) return i;
    return null;
}

/// `Dict`'s `member_defaults` entry of `name` as a value of its type, or null: it has none, or its default is null.
fn defaultOf(comptime Dict: type, comptime name: []const u8) ?Payload(@FieldType(Dict, name)) {
    const Value = Payload(@FieldType(Dict, name));
    const entry = defaultEntry(Dict, name) orelse return null;
    const default = Dict.member_defaults[entry][1];
    if (@TypeOf(default) == @TypeOf(.null)) {
        if (default == .null) return if (Value == runtime.JSValue) runtime.JSValue.jsNull else null;
        if (default == .empty_sequence) return &.{};
        @compileError(@typeName(Dict) ++ "." ++ name ++ ": no rule for the default ." ++ @tagName(default));
    }
    if (@hasField(@TypeOf(default), "number")) return switch (@typeInfo(Value)) {
        .int => @intCast(default.number),
        .float => @floatFromInt(default.number),
        else => @compileError(@typeName(Dict) ++ "." ++ name ++ ": a number is no default of a " ++ @typeName(Value)),
    };
    if (@hasField(@TypeOf(default), "boolean")) return default.boolean;
    if (@hasField(@TypeOf(default), "string")) {
        if (Value == runtime.DOMString) return runtime.DOMString.initInterned(default.string);
        if (Value == runtime.USVString) return default.string;
        if (@typeInfo(Value) == .@"enum") for (Value.idl_values, 0..) |spelled, i| if (std.mem.eql(u8, spelled, default.string)) return @fromBackingInt(@intCast(i));
    }
    @compileError(@typeName(Dict) ++ "." ++ name ++ ": no rule for its default as a " ++ @typeName(Value));
}

/// Whether the attribute of member `name` has a value whatever the dictionary was given: a member that is required, or has a
/// default, and is not nullable.
fn isAlwaysSet(comptime Dict: type, comptime name: []const u8) bool {
    const Field = @FieldType(Dict, name);
    if (@hasDecl(Dict, "nullable_members")) for (Dict.nullable_members) |nullable| if (std.mem.eql(u8, nullable, name)) return false;
    return (!isOpt(Field) and @typeInfo(Field) != .optional) or defaultOf(Dict, name) != null;
}

/// `Dict` with no member given.
fn emptyOf(comptime Dict: type) Dict {
    return if (comptime @hasField(Dict, "base")) .{ .base = emptyOf(@FieldType(Dict, "base")) } else .{};
}

// ============================================================================
// The keepers: one for each kind of value. Each starts empty, takes at most
// one value, and gives a reader a value of the reader's own.
// ============================================================================

fn KeptNumber(comptime Value: type) type {
    return struct {
        value: ?Value = null,
        const Attribute = Value;
        const empty: @This() = .{};

        fn take(self: *@This(), _: *Instance, comptime _: []const u8, value: Value) !void {
            self.value = value;
        }
        fn read(self: *const @This(), _: *Instance) !?Value {
            return self.value;
        }
        fn release(_: *@This(), _: *Instance, comptime _: []const u8) void {}
        fn trace(_: *const @This(), _: *engine.Tracer) void {}
        fn isTraced(_: *const @This()) bool {
            return false;
        }
    };
}

/// A DOMString, or the bytes of a USVString or a ByteString. The argument's own go when the constructor returns.
fn KeptString(comptime Value: type) type {
    return struct {
        text: ?Value = null,
        const Attribute = Value;
        const empty: @This() = .{};

        fn copy(allocator: std.mem.Allocator, text: Value) !Value {
            if (Value == runtime.DOMString) return text.clone(allocator);
            return if (text.len == 0) "" else allocator.dupe(u8, text);
        }
        fn take(self: *@This(), event: *Instance, comptime _: []const u8, text: Value) !void {
            self.text = try copy(event.ctx.allocator, text);
        }
        fn read(self: *const @This(), event: *Instance) !?Value {
            const text = self.text orelse return null;
            // A DOMString is lent: the binding frees no interned one, and reads it before anything else runs (Event.type).
            return if (Value == runtime.DOMString) .initInterned(text.asSlice()) else try copy(event.ctx.allocator, text);
        }
        fn release(self: *@This(), event: *Instance, comptime _: []const u8) void {
            if (self.text) |*text| if (Value == runtime.DOMString) text.deinit(event.ctx.allocator) else if (text.len > 0) event.ctx.allocator.free(text.*);
            self.text = null;
        }
        fn trace(_: *const @This(), _: *engine.Tracer) void {}
        fn isTraced(_: *const @This()) bool {
            return false;
        }
    };
}

/// A platform object. A node is counted, wherever its tree goes while the event lives; any other object is kept by its
/// wrapper, which the event's trace reaches.
const KeptObject = union(enum) {
    none,
    node: node_holds.NodeMemberHold,
    other: struct { link: same_object.Link, hold: engine.TracedValueHold },
    const Attribute = *Instance;
    const empty: KeptObject = .none;

    fn slot(comptime name: []const u8) engine.TracedSlot {
        return .{ .name = name };
    }
    fn take(self: *KeptObject, event: *Instance, comptime name: []const u8, object: *Instance) !void {
        if (instance_bridge.getNodeBase(@ptrCast(object)) != null) {
            self.* = .{ .node = .{} };
            self.node.takeNoted(event, object, slot(name));
        } else {
            // The hold first: taking it can collect, and fail, and the event's trace and teardown read what is set.
            const hold = try engine.keepValueTracedFor(event, object.ctx, .{ .instance = object });
            self.* = .{ .other = .{ .link = .to(object), .hold = hold } };
        }
    }
    fn read(self: *const KeptObject, _: *Instance) !?*Instance {
        return switch (self.*) {
            .none => null,
            .node => |*hold| hold.get(),
            // The generation is the teardown net: while the event is reached, so is the object.
            .other => |kept| if (kept.link.isLive()) kept.link.instance else null,
        };
    }
    fn release(self: *KeptObject, event: *Instance, comptime name: []const u8) void {
        switch (self.*) {
            .none => {},
            .node => |*hold| hold.release(event, slot(name)),
            .other => |kept| kept.hold.release(),
        }
        self.* = .none;
    }
    fn trace(self: *const KeptObject, tracer: *engine.Tracer) void {
        switch (self.*) {
            .none => {},
            .node => |*hold| hold.trace(tracer),
            .other => |kept| kept.hold.trace(tracer),
        }
    }
    fn isTraced(self: *const KeptObject) bool {
        return self.* != .none;
    }
};

/// A value of `any`, as CustomEvent keeps its detail: a primitive by value, anything else by a traced hold.
const KeptValue = struct {
    hold: ?engine.TracedValueHold = null,
    const Attribute = runtime.JSValue;
    const empty: KeptValue = .{};

    fn take(self: *KeptValue, event: *Instance, comptime _: []const u8, value: runtime.JSValue) !void {
        const hold = try engine.keepValueTracedFor(event, event.ctx, value);
        self.hold = hold;
    }
    fn read(self: *const KeptValue, event: *Instance) !?runtime.JSValue {
        const hold = self.hold orelse return null;
        return (try engine.retainValue(event.ctx, hold.value())).take();
    }
    fn release(self: *KeptValue, _: *Instance, comptime _: []const u8) void {
        if (self.hold) |hold| hold.release();
        self.hold = null;
    }
    fn trace(self: *const KeptValue, tracer: *engine.Tracer) void {
        if (self.hold) |hold| hold.trace(tracer);
    }
    fn isTraced(self: *const KeptValue) bool {
        const hold = self.hold orelse return false;
        return hold == .traced;
    }
};

/// A sequence or a dictionary, as the script value its attribute returns: the same one each time.
const KeptConverted = struct {
    kept: KeptValue = .empty,
    const Attribute = runtime.JSValue;
    const empty: KeptConverted = .{};

    fn take(self: *KeptConverted, event: *Instance, comptime name: []const u8, value: anytype) !void {
        var arena: std.heap.ArenaAllocator = .init(event.ctx.allocator);
        defer arena.deinit();
        var conversion: Conversion = .{ .realm = event.ctx, .arena = arena.allocator() };
        defer conversion.end();
        // WebIDL 3.2.27: an attribute's sequence is a frozen array.
        if (@typeInfo(@TypeOf(value)) != .pointer) return self.kept.take(event, name, try conversion.scriptValue(value));
        try self.kept.take(event, name, try conversion.frozenArray(value));
    }
    fn read(self: *const KeptConverted, event: *Instance) !?runtime.JSValue {
        return self.kept.read(event);
    }
    fn release(self: *KeptConverted, event: *Instance, comptime name: []const u8) void {
        self.kept.release(event, name);
    }
    fn trace(self: *const KeptConverted, tracer: *engine.Tracer) void {
        self.kept.trace(tracer);
    }
    fn isTraced(self: *const KeptConverted) bool {
        return self.kept.isTraced();
    }
};

/// `Objects`: each by its wrapper, as `KeptObject` keeps one.
const KeptObjects = struct {
    holds: []engine.TracedValueHold = &.{},
    const Attribute = runtime.JSValue;
    const empty: KeptObjects = .{};

    fn take(self: *KeptObjects, event: *Instance, comptime _: []const u8, objects: Objects) !void {
        self.holds = try event.ctx.allocator.alloc(engine.TracedValueHold, objects.items.len);
        @memset(self.holds, .empty);
        for (objects.items, self.holds) |object, *hold| {
            const kept = try engine.keepValueTracedFor(event, object.ctx, .fromInstance(object));
            hold.* = kept;
        }
    }
    fn read(self: *const KeptObjects, event: *Instance) !?runtime.JSValue {
        const values = try event.ctx.allocator.alloc(runtime.JSValue, self.holds.len);
        defer event.ctx.allocator.free(values);
        for (self.holds, values) |hold, *value| value.* = hold.value();
        return (try engine.createSequenceOfValues(event.ctx, values)).take();
    }
    fn release(self: *KeptObjects, event: *Instance, comptime _: []const u8) void {
        for (self.holds) |hold| hold.release();
        event.ctx.allocator.free(self.holds);
        self.holds = &.{};
    }
    fn trace(self: *const KeptObjects, tracer: *engine.Tracer) void {
        for (self.holds) |hold| hold.trace(tracer);
    }
    fn isTraced(self: *const KeptObjects) bool {
        return self.holds.len != 0;
    }
};

/// A union: one keeper for each of its types, of which the value's has one.
fn KeptUnion(comptime Interface: type, comptime Dict: type, comptime name: []const u8, comptime Value: type) type {
    const info = @typeInfo(Value).@"union";
    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]std.builtin.Type.Struct.FieldAttributes = undefined;
    for (info.field_types, &types, &attrs) |Arm, *Keeper, *attr| {
        Keeper.* = KeeperOf(Interface, Dict, name, Arm);
        attr.* = .{ .default_value_ptr = &Keeper.empty };
    }
    const Arms = @Struct(.auto, null, info.field_names, &types, &attrs);
    return struct {
        const Self = @This();
        const Attribute = Value;
        const empty: Self = .{};
        given: ?std.meta.Tag(Value) = null,
        arms: Arms = .{},

        fn take(self: *Self, event: *Instance, comptime member: []const u8, value: Value) !void {
            switch (value) {
                inline else => |of_type, arm| {
                    try @field(self.arms, @tagName(arm)).take(event, member, of_type);
                    self.given = arm;
                },
            }
        }
        fn read(self: *const Self, event: *Instance) !?Value {
            switch (self.given orelse return null) {
                inline else => |arm| return @unionInit(Value, @tagName(arm), try @field(self.arms, @tagName(arm)).read(event) orelse return null),
            }
        }
        fn release(self: *Self, event: *Instance, comptime member: []const u8) void {
            inline for (info.field_names) |arm| @field(self.arms, arm).release(event, member);
            self.given = null;
        }
        fn trace(self: *const Self, tracer: *engine.Tracer) void {
            inline for (info.field_names) |arm| @field(self.arms, arm).trace(tracer);
        }
        fn isTraced(self: *const Self) bool {
            var traced = false;
            inline for (info.field_names) |arm| traced = traced or @field(self.arms, arm).isTraced();
            return traced;
        }
    };
}

/// WebIDL 3.2, IDL values as script values: BORROWED until `end`, which lets go of the objects made for them.
const Conversion = struct {
    realm: runtime.Context,
    arena: std.mem.Allocator,
    made: std.ArrayList(engine.Owned) = .empty,

    fn end(self: *Conversion) void {
        for (self.made.items) |owned| owned.release();
    }
    fn keep(self: *Conversion, owned: engine.Owned) !runtime.JSValue {
        self.made.append(self.arena, owned) catch |err| {
            owned.release();
            return err;
        };
        return owned.value;
    }
    /// `items` as a FrozenArray, and a list in it as one too: an attribute is of no other type of list.
    fn frozenArray(self: *Conversion, items: anytype) !runtime.JSValue {
        const Item = std.meta.Elem(@TypeOf(items));
        if (@typeInfo(Item) != .pointer or Item == *Instance or Item == runtime.USVString) return self.keep(try engine.createFrozenArray(self.realm, try self.elements(items)));
        const values = try self.arena.alloc(runtime.JSValue, items.len);
        for (items, values) |item, *value| value.* = try self.frozenArray(item);
        return self.keep(try engine.createFrozenArray(self.realm, values));
    }
    fn elements(self: *Conversion, items: anytype) ![]const runtime.JSValue {
        const values = try self.arena.alloc(runtime.JSValue, items.len);
        for (items, values) |item, *value| value.* = try self.scriptValue(item);
        return values;
    }
    fn scriptValue(self: *Conversion, value: anytype) !runtime.JSValue {
        const Value = @TypeOf(value);
        if (Value == runtime.JSValue) return value;
        if (Value == *Instance) return .fromInstance(value);
        if (Value == runtime.DOMString) return .fromStringRef(value.asSlice());
        if (Value == runtime.USVString) return .fromStringRef(value);
        switch (@typeInfo(Value)) {
            .bool => return .fromBoolean(value),
            .int => return .fromNumber(@floatFromInt(value)),
            .float => return .fromNumber(value),
            .@"enum" => return .fromStringRef(Value.idl_values[@backingInt(value)]),
            .@"union" => switch (value) {
                inline else => |of_type| return self.scriptValue(of_type),
            },
            .pointer => return self.keep(try engine.createSequenceOfValues(self.realm, try self.elements(value))),
            .@"struct" => return self.dictionary(value),
            else => @compileError("dom.dictionary_event has no rule for a " ++ @typeName(Value) ++ " in a sequence or a dictionary"),
        }
    }
    /// WebIDL 3.2.17: each member that is present, or has a default, in the order of their names.
    fn dictionary(self: *Conversion, dict: anytype) !runtime.JSValue {
        const Dict = @TypeOf(dict);
        const names = comptime memberNames(Dict);
        var members: [names.len]engine.DictionaryMember = undefined;
        var count: usize = 0;
        inline for (names) |name| if (valueOf(Dict, dict, name)) |value| {
            members[count] = .{ .name = name, .value = try self.scriptValue(value) };
            count += 1;
        };
        return self.keep(try engine.createDictionaryObject(self.realm, members[0..count]));
    }
};

/// `Dict`'s members in lexicographical order, which WebIDL 3.2.17 steps 3-4 write them in. A dictionary that inherits is no
/// member of any event yet.
fn memberNames(comptime Dict: type) []const []const u8 {
    if (@hasField(Dict, "base") or @hasDecl(Dict, "nullable_members")) @compileError(@typeName(Dict) ++ ": dom.dictionary_event writes no inherited and no nullable member to script");
    var names: [@typeInfo(Dict).@"struct".field_names.len][]const u8 = undefined;
    for (@typeInfo(Dict).@"struct".field_names, &names) |name, *to| to.* = name;
    // An insertion sort, at compile time: a dictionary has a few members.
    for (1..names.len) |end| {
        var at = end;
        while (at > 0 and std.mem.lessThan(u8, names[at], names[at - 1])) : (at -= 1) std.mem.swap([]const u8, &names[at], &names[at - 1]);
    }
    const sorted = names;
    return &sorted;
}
