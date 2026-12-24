//! Generated from: pointerevents.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const MouseEventImpl = @import("impls").MouseEvent;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const UIEvent = @import("interfaces").UIEvent;
const Window = @import("interfaces").Window;
const UIEventInit = @import("dictionaries").UIEventInit;
const EventTarget = @import("interfaces").EventTarget;
const InputDeviceCapabilities = @import("interfaces").InputDeviceCapabilities;
const MouseEventInit = @import("dictionaries").MouseEventInit;
const DOMHighResTimeStamp = @import("typedefs").DOMHighResTimeStamp;
const EventInit = @import("dictionaries").EventInit;
const DOMString = @import("typedefs").DOMString;

pub const MouseEvent = struct {
    pub const Meta = struct {
        pub const name = "MouseEvent";
        pub const is_mixin = false;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = UIEvent.State;
        pub const ParentInterface = UIEvent;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{
            .{ .name = "Exposed", .value = .{ .identifier = "Window" } },
        };

        /// Global contexts where this interface is exposed
        pub const exposed_in = .{ .Window = true };

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("MouseEvent", implemented, .{
            .{ "screenX", "get_screenX", null },
            .{ "screenY", "get_screenY", null },
            .{ "clientX", "get_clientX", null },
            .{ "clientY", "get_clientY", null },
            .{ "layerX", "get_layerX", null },
            .{ "layerY", "get_layerY", null },
            .{ "ctrlKey", "get_ctrlKey", null },
            .{ "shiftKey", "get_shiftKey", null },
            .{ "altKey", "get_altKey", null },
            .{ "metaKey", "get_metaKey", null },
            .{ "button", "get_button", null },
            .{ "buttons", "get_buttons", null },
            .{ "relatedTarget", "get_relatedTarget", null },
            .{ "pageX", "get_pageX", null },
            .{ "pageY", "get_pageY", null },
            .{ "x", "get_x", null },
            .{ "y", "get_y", null },
            .{ "offsetX", "get_offsetX", null },
            .{ "offsetY", "get_offsetY", null },
            .{ "movementX", "get_movementX", null },
            .{ "movementY", "get_movementY", null },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{
            .{ "getModifierState", "call_getModifierState", 1 },
            .{ "initMouseEvent", "call_initMouseEvent", 1 },
        });

        /// Methods defined/overridden by this interface
        pub const own_methods = .{
            "getModifierState",
            "initMouseEvent",
        };

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{
            "composedPath",
            "stopPropagation",
            "stopImmediatePropagation",
            "preventDefault",
            "initEvent",
            "initUIEvent",
        };

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("MouseEvent", implemented, .{
            .{ "screenX", "get_screenX", null },
            .{ "screenY", "get_screenY", null },
            .{ "clientX", "get_clientX", null },
            .{ "clientY", "get_clientY", null },
            .{ "layerX", "get_layerX", null },
            .{ "layerY", "get_layerY", null },
            .{ "ctrlKey", "get_ctrlKey", null },
            .{ "shiftKey", "get_shiftKey", null },
            .{ "altKey", "get_altKey", null },
            .{ "metaKey", "get_metaKey", null },
            .{ "button", "get_button", null },
            .{ "buttons", "get_buttons", null },
            .{ "relatedTarget", "get_relatedTarget", null },
            .{ "pageX", "get_pageX", null },
            .{ "pageY", "get_pageY", null },
            .{ "x", "get_x", null },
            .{ "y", "get_y", null },
            .{ "offsetX", "get_offsetX", null },
            .{ "offsetY", "get_offsetY", null },
            .{ "movementX", "get_movementX", null },
            .{ "movementY", "get_movementY", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("MouseEvent", implemented, .{});

        pub const has_constructor = implemented.call_constructor;
    };

    /// The object the constructor steps make for one string argument (codegen
    /// direct_members.zig `constructors`).
    pub const direct_constructor = MouseEventImpl.direct_constructor;

    /// Its constructor's steps make an object and write it, no more: the binding runs them outside its
    /// bracket for a call whose arguments are plain (codegen direct_members.zig `plain_constructors`).
    pub const constructs_plainly = true;

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            screenX: i32 = undefined,
            screenY: i32 = undefined,
            clientX: i32 = undefined,
            clientY: i32 = undefined,
            layerX: i32 = undefined,
            layerY: i32 = undefined,
            ctrlKey: bool = undefined,
            shiftKey: bool = undefined,
            altKey: bool = undefined,
            metaKey: bool = undefined,
            button: i16 = undefined,
            buttons: u16 = undefined,
            pageX: f64 = undefined,
            pageY: f64 = undefined,
            x: f64 = undefined,
            y: f64 = undefined,
            offsetX: f64 = undefined,
            offsetY: f64 = undefined,
            movementX: f64 = undefined,
            movementY: f64 = undefined,
            _internal: ?*MouseEventImpl.InternalState = null,
        },
    );

    const delegates = .{
        .get_altKey = if (implemented.get_altKey) &get_altKey else null,
        .get_button = if (implemented.get_button) &get_button else null,
        .get_buttons = if (implemented.get_buttons) &get_buttons else null,
        .get_clientX = if (implemented.get_clientX) &get_clientX else null,
        .get_clientY = if (implemented.get_clientY) &get_clientY else null,
        .get_ctrlKey = if (implemented.get_ctrlKey) &get_ctrlKey else null,
        .get_layerX = if (implemented.get_layerX) &get_layerX else null,
        .get_layerY = if (implemented.get_layerY) &get_layerY else null,
        .get_metaKey = if (implemented.get_metaKey) &get_metaKey else null,
        .get_movementX = if (implemented.get_movementX) &get_movementX else null,
        .get_movementY = if (implemented.get_movementY) &get_movementY else null,
        .get_offsetX = if (implemented.get_offsetX) &get_offsetX else null,
        .get_offsetY = if (implemented.get_offsetY) &get_offsetY else null,
        .get_pageX = if (implemented.get_pageX) &get_pageX else null,
        .get_pageY = if (implemented.get_pageY) &get_pageY else null,
        .get_relatedTarget = if (implemented.get_relatedTarget) &get_relatedTarget else null,
        .get_screenX = if (implemented.get_screenX) &get_screenX else null,
        .get_screenY = if (implemented.get_screenY) &get_screenY else null,
        .get_shiftKey = if (implemented.get_shiftKey) &get_shiftKey else null,
        .get_x = if (implemented.get_x) &get_x else null,
        .get_y = if (implemented.get_y) &get_y else null,

        .call_getModifierState = if (implemented.call_getModifierState) &call_getModifierState else null,
        .call_initMouseEvent = if (implemented.call_initMouseEvent) &call_initMouseEvent else null,

        .deinit = &deinit,
    };
    pub const vtable = runtime.buildVTable(&delegates, Meta.name, State);

    /// Make a new instance: the construction chain, this interface's State
    /// and vtable.
    pub fn init(allocator: std.mem.Allocator, ctx: runtime.Context) !*runtime.Instance {
        return initChain(allocator, State, &vtable, ctx, .{});
    }

    /// Make a new instance with construction arguments: facts given at
    /// construction, as a C++ constructor's parameters. Each field of `args`
    /// must be taken by an impl on the chain (its `construction_args`).
    pub fn initWith(allocator: std.mem.Allocator, ctx: runtime.Context, args: anytype) !*runtime.Instance {
        inline for (@typeInfo(@TypeOf(args)).@"struct".field_names) |field_name| {
            if (comptime !takesConstructionArg(field_name)) @compileError("MouseEvent has no construction argument '" ++ field_name ++ "'");
        }
        return initChain(allocator, State, &vtable, ctx, args);
    }

    /// The construction chain for a descendant's State and vtable, for an
    /// impl that still chains by hand.
    pub fn initWithState(
        allocator: std.mem.Allocator,
        comptime StateType: type,
        vtable_ptr: *const runtime.VTable,
        ctx: runtime.Context,
    ) !*runtime.Instance {
        return initChain(allocator, StateType, vtable_ptr, ctx, .{});
    }

    /// The construction chain: the parent interface's, then the impl's own
    /// steps (`initOwn`), whose failure unwinds the parent's part and frees
    /// the slot. An impl that still defines `init` chains by hand.
    pub inline fn initChain(
        allocator: std.mem.Allocator,
        comptime StateType: type,
        vtable_ptr: *const runtime.VTable,
        ctx: runtime.Context,
        args: anytype,
    ) !*runtime.Instance {
        if (comptime @hasDecl(MouseEventImpl, "init") and @hasDecl(MouseEventImpl, "initOwn")) @compileError("MouseEventImpl defines both init and initOwn");
        if (comptime @hasDecl(MouseEventImpl, "init")) return MouseEventImpl.init(allocator, StateType, vtable_ptr, ctx);
        const instance = try Meta.ParentInterface.initChain(allocator, StateType, vtable_ptr, ctx, args);
        if (comptime @hasDecl(MouseEventImpl, "initOwn")) {
            errdefer {
                Meta.ParentInterface.deinitChain(instance);
                runtime.gc.releaseStorage(instance);
            }
            try MouseEventImpl.initOwn(instance, allocator, StateType, args);
        }
        return instance;
    }

    /// Whether an impl on the construction chain takes the construction
    /// argument `name`. A level that chains by hand passes nothing on.
    pub fn takesConstructionArg(comptime name: []const u8) bool {
        if (comptime @hasDecl(MouseEventImpl, "init")) return false;
        if (comptime @hasDecl(MouseEventImpl, "construction_args")) {
            inline for (MouseEventImpl.construction_args) |arg| {
                if (comptime std.mem.eql(u8, arg, name)) return true;
            }
        }
        return Meta.ParentInterface.takesConstructionArg(name);
    }

    /// The vtable's destructor: the destruction chain.
    pub fn deinit(instance: *runtime.Instance) void {
        deinitChain(instance);
    }

    /// The destruction chain: the impl's own part (`deinitOwn`), then the
    /// parent interface's - construction in reverse. An impl that still
    /// defines `deinit` chains by hand.
    pub inline fn deinitChain(instance: *runtime.Instance) void {
        if (comptime @hasDecl(MouseEventImpl, "deinit") and @hasDecl(MouseEventImpl, "deinitOwn")) @compileError("MouseEventImpl defines both deinit and deinitOwn");
        if (comptime @hasDecl(MouseEventImpl, "deinit")) return MouseEventImpl.deinit(instance);
        if (comptime @hasDecl(MouseEventImpl, "deinitOwn")) MouseEventImpl.deinitOwn(instance);
        Meta.ParentInterface.deinitChain(instance);
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "MouseEvent")) {
            if (comptime @hasDecl(impls.MouseEvent, "installHooks")) impls.MouseEvent.installHooks();
        }
    }

    pub const constructor_required_arguments: usize = 1;

    /// WebIDL constructor
    /// Note: Uses ctx.allocator internally for all allocations to ensure
    /// consistency with deinit which uses instance.ctx.allocator
    pub fn call_constructor(ctx: runtime.Context, @"type": runtime.DOMString, eventInitDict: webidl.Opt(MouseEventInit)) !*runtime.Instance {
        if (comptime !implemented.call_constructor) @compileError("MouseEventImpl declares no call_constructor: MouseEvent's constructor is not implemented");
        if (comptime @FieldType(std.meta.ArgsTuple(@TypeOf(MouseEventImpl.call_constructor)), "0") == *runtime.Instance) {
            // WebIDL 3.7.1 step 1.8: internally create a new object implementing
            // the interface. Until it is returned, the construction is its only
            // owner: a failed step frees it whole.
            const instance = try init(ctx.allocator, ctx);
            errdefer runtime.gc.releaseFailedConstruction(instance);
            // Step 1.9: perform the constructor steps with object as this.
            try MouseEventImpl.call_constructor(instance, @"type", eventInitDict);
            return instance;
        } else {
            // A factory: the impl makes the object, and frees it whole when a
            // step fails (tools/lint_constructors.zig).
            return try MouseEventImpl.call_constructor(ctx, @"type", eventInitDict);
        }
    }

    pub fn get_screenX(instance: *runtime.Instance) anyerror!i32 {
        return instance.getState(State).own.screenX;
    }

    pub inline fn direct_screenX(state: *const State) i32 {
        return state.own.screenX;
    }

    pub fn get_screenY(instance: *runtime.Instance) anyerror!i32 {
        return instance.getState(State).own.screenY;
    }

    pub inline fn direct_screenY(state: *const State) i32 {
        return state.own.screenY;
    }

    pub fn get_clientX(instance: *runtime.Instance) anyerror!i32 {
        return instance.getState(State).own.clientX;
    }

    pub inline fn direct_clientX(state: *const State) i32 {
        return state.own.clientX;
    }

    pub fn get_clientY(instance: *runtime.Instance) anyerror!i32 {
        return instance.getState(State).own.clientY;
    }

    pub inline fn direct_clientY(state: *const State) i32 {
        return state.own.clientY;
    }

    pub fn get_layerX(instance: *runtime.Instance) anyerror!i32 {
        if (comptime !implemented.get_layerX) @compileError("MouseEventImpl declares no get_layerX: MouseEvent.layerX is not implemented");
        return try MouseEventImpl.get_layerX(instance);
    }

    pub fn get_layerY(instance: *runtime.Instance) anyerror!i32 {
        if (comptime !implemented.get_layerY) @compileError("MouseEventImpl declares no get_layerY: MouseEvent.layerY is not implemented");
        return try MouseEventImpl.get_layerY(instance);
    }

    pub fn get_ctrlKey(instance: *runtime.Instance) anyerror!bool {
        return instance.getState(State).own.ctrlKey;
    }

    pub inline fn direct_ctrlKey(state: *const State) bool {
        return state.own.ctrlKey;
    }

    pub fn get_shiftKey(instance: *runtime.Instance) anyerror!bool {
        return instance.getState(State).own.shiftKey;
    }

    pub inline fn direct_shiftKey(state: *const State) bool {
        return state.own.shiftKey;
    }

    pub fn get_altKey(instance: *runtime.Instance) anyerror!bool {
        return instance.getState(State).own.altKey;
    }

    pub inline fn direct_altKey(state: *const State) bool {
        return state.own.altKey;
    }

    pub fn get_metaKey(instance: *runtime.Instance) anyerror!bool {
        return instance.getState(State).own.metaKey;
    }

    pub inline fn direct_metaKey(state: *const State) bool {
        return state.own.metaKey;
    }

    pub fn get_button(instance: *runtime.Instance) anyerror!i16 {
        return instance.getState(State).own.button;
    }

    pub inline fn direct_button(state: *const State) i16 {
        return state.own.button;
    }

    pub fn get_buttons(instance: *runtime.Instance) anyerror!u16 {
        return instance.getState(State).own.buttons;
    }

    pub inline fn direct_buttons(state: *const State) u16 {
        return state.own.buttons;
    }

    pub fn get_relatedTarget(instance: *runtime.Instance) anyerror!?*runtime.Instance {
        return if (comptime @hasDecl(MouseEventImpl, "get_relatedTarget")) try MouseEventImpl.get_relatedTarget(instance) else try @import("dom").direct_getter.value(?*runtime.Instance, instance, direct_relatedTarget);
    }

    pub fn get_pageX(instance: *runtime.Instance) anyerror!f64 {
        return instance.getState(State).own.pageX;
    }

    pub inline fn direct_pageX(state: *const State) f64 {
        return state.own.pageX;
    }

    pub fn get_pageY(instance: *runtime.Instance) anyerror!f64 {
        return instance.getState(State).own.pageY;
    }

    pub inline fn direct_pageY(state: *const State) f64 {
        return state.own.pageY;
    }

    pub fn get_x(instance: *runtime.Instance) anyerror!f64 {
        return instance.getState(State).own.x;
    }

    pub inline fn direct_x(state: *const State) f64 {
        return state.own.x;
    }

    pub fn get_y(instance: *runtime.Instance) anyerror!f64 {
        return instance.getState(State).own.y;
    }

    pub inline fn direct_y(state: *const State) f64 {
        return state.own.y;
    }

    pub fn get_offsetX(instance: *runtime.Instance) anyerror!f64 {
        if (comptime !implemented.get_offsetX) @compileError("MouseEventImpl declares no get_offsetX: MouseEvent.offsetX is not implemented");
        return try MouseEventImpl.get_offsetX(instance);
    }

    pub fn get_offsetY(instance: *runtime.Instance) anyerror!f64 {
        if (comptime !implemented.get_offsetY) @compileError("MouseEventImpl declares no get_offsetY: MouseEvent.offsetY is not implemented");
        return try MouseEventImpl.get_offsetY(instance);
    }

    pub fn get_movementX(instance: *runtime.Instance) anyerror!f64 {
        return instance.getState(State).own.movementX;
    }

    pub inline fn direct_movementX(state: *const State) f64 {
        return state.own.movementX;
    }

    pub fn get_movementY(instance: *runtime.Instance) anyerror!f64 {
        return instance.getState(State).own.movementY;
    }

    pub inline fn direct_movementY(state: *const State) f64 {
        return state.own.movementY;
    }

    pub fn call_getModifierState(instance: *runtime.Instance, keyArg: runtime.DOMString) anyerror!bool {
        if (comptime !implemented.call_getModifierState) @compileError("MouseEventImpl declares no call_getModifierState: MouseEvent.getModifierState is not implemented");

        return try MouseEventImpl.call_getModifierState(instance, keyArg);
    }

    pub fn call_initMouseEvent(instance: *runtime.Instance, typeArg: runtime.DOMString, bubblesArg: webidl.Opt(bool), cancelableArg: webidl.Opt(bool), viewArg: webidl.Opt(?*runtime.Instance), detailArg: webidl.Opt(i32), screenXArg: webidl.Opt(i32), screenYArg: webidl.Opt(i32), clientXArg: webidl.Opt(i32), clientYArg: webidl.Opt(i32), ctrlKeyArg: webidl.Opt(bool), altKeyArg: webidl.Opt(bool), shiftKeyArg: webidl.Opt(bool), metaKeyArg: webidl.Opt(bool), buttonArg: webidl.Opt(i16), relatedTargetArg: webidl.Opt(?*runtime.Instance)) anyerror!void {
        if (comptime !implemented.call_initMouseEvent) @compileError("MouseEventImpl declares no call_initMouseEvent: MouseEvent.initMouseEvent is not implemented");

        return try MouseEventImpl.call_initMouseEvent(instance, typeArg, bubblesArg, cancelableArg, viewArg, detailArg, screenXArg, screenYArg, clientXArg, clientYArg, ctrlKeyArg, altKeyArg, shiftKeyArg, metaKeyArg, buttonArg, relatedTargetArg);
    }

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_relatedTarget = MouseEventImpl.direct_relatedTarget;

    /// WebIDL interface types: the interface each interface-typed argument
    /// and attribute value converts to - a TypeError unless the value implements
    /// it (function, argument index - an attribute setter's value is 0 -,
    /// interface; a nullable, sequence or record value by its elements').
    pub const interface_arguments = .{
        .{ "call_initMouseEvent", 3, "Window" },
        .{ "call_initMouseEvent", 14, "EventTarget" },
    };

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_screenX = true,
        .get_screenY = true,
        .get_clientX = true,
        .get_clientY = true,
        .get_layerX = @hasDecl(MouseEventImpl, "get_layerX"),
        .get_layerY = @hasDecl(MouseEventImpl, "get_layerY"),
        .get_ctrlKey = true,
        .get_shiftKey = true,
        .get_altKey = true,
        .get_metaKey = true,
        .get_button = true,
        .get_buttons = true,
        .get_relatedTarget = true,
        .get_pageX = true,
        .get_pageY = true,
        .get_x = true,
        .get_y = true,
        .get_offsetX = @hasDecl(MouseEventImpl, "get_offsetX"),
        .get_offsetY = @hasDecl(MouseEventImpl, "get_offsetY"),
        .get_movementX = true,
        .get_movementY = true,
        .call_getModifierState = @hasDecl(MouseEventImpl, "call_getModifierState"),
        .call_initMouseEvent = @hasDecl(MouseEventImpl, "call_initMouseEvent"),
        .call_constructor = @hasDecl(MouseEventImpl, "call_constructor"),
    };
};
