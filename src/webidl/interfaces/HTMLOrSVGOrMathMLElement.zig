//! Generated from: html.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const HTMLOrSVGOrMathMLElementImpl = @import("impls").HTMLOrSVGOrMathMLElement;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const DOMStringMap = @import("interfaces").DOMStringMap;
const DOMString = @import("typedefs").DOMString;
const FocusOptions = @import("dictionaries").FocusOptions;

pub const HTMLOrSVGOrMathMLElement = struct {
    pub const Meta = struct {
        pub const name = "HTMLOrSVGOrMathMLElement";
        pub const is_mixin = true;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{};

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("HTMLOrSVGOrMathMLElement", implemented, .{
            .{ "dataset", "get_dataset", null },
            .{ "nonce", "get_nonce", "set_nonce" },
            .{ "autofocus", "get_autofocus", "set_autofocus" },
            .{ "tabIndex", "get_tabIndex", "set_tabIndex" },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{
            .{ "focus", "call_focus", 0 },
            .{ "blur", "call_blur", 0 },
        });

        /// Methods defined/overridden by this interface
        pub const own_methods = .{
            "focus",
            "blur",
        };

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("HTMLOrSVGOrMathMLElement", implemented, .{
            .{ "dataset", "get_dataset", null },
            .{ "nonce", "get_nonce", "set_nonce" },
            .{ "autofocus", "get_autofocus", "set_autofocus" },
            .{ "tabIndex", "get_tabIndex", "set_tabIndex" },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("HTMLOrSVGOrMathMLElement", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            cached_dataset: ?*runtime.Instance = null,
            cached_dataset_generation: u64 = 0,
            _internal: ?*HTMLOrSVGOrMathMLElementImpl.InternalState = null,
        },
    );

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "HTMLOrSVGOrMathMLElement")) {
            if (comptime @hasDecl(impls.HTMLOrSVGOrMathMLElement, "installHooks")) impls.HTMLOrSVGOrMathMLElement.installHooks();
        }
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_dataset(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_dataset orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_dataset_generation)) cached else null;
    }

    pub fn get_dataset(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_dataset) @compileError("HTMLOrSVGOrMathMLElementImpl declares no get_dataset: HTMLOrSVGOrMathMLElement.dataset is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_dataset(state)) |cached| return cached;
        const value = try HTMLOrSVGOrMathMLElementImpl.get_dataset(instance);
        try @import("dom").same_object_cache.made(instance, value, "dataset", .per_miss);
        state.own.cached_dataset = value;
        state.own.cached_dataset_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    pub fn get_nonce(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime !implemented.get_nonce) @compileError("HTMLOrSVGOrMathMLElementImpl declares no get_nonce: HTMLOrSVGOrMathMLElement.nonce is not implemented");
        return try HTMLOrSVGOrMathMLElementImpl.get_nonce(instance);
    }

    pub fn set_nonce(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_nonce) @compileError("HTMLOrSVGOrMathMLElementImpl declares no set_nonce: HTMLOrSVGOrMathMLElement.nonce is not implemented");
        try HTMLOrSVGOrMathMLElementImpl.set_nonce(instance, value);
    }

    const reflection = @import("dom").reflection;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_autofocus(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLOrSVGOrMathMLElementImpl, "get_autofocus")) return try HTMLOrSVGOrMathMLElementImpl.get_autofocus(instance);
        return try reflection.get(bool, instance, .{ .name = "autofocus" });
    }

    pub const direct_autofocus = if (@hasDecl(HTMLOrSVGOrMathMLElementImpl, "direct_autofocus")) HTMLOrSVGOrMathMLElementImpl.direct_autofocus else if (@hasDecl(HTMLOrSVGOrMathMLElementImpl, "get_autofocus")) {} else reflection.Direct(bool, .{ .name = "autofocus" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_autofocus(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLOrSVGOrMathMLElementImpl, "set_autofocus")) return try HTMLOrSVGOrMathMLElementImpl.set_autofocus(instance, value);
        try reflection.set(bool, instance, .{ .name = "autofocus" }, value);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn get_tabIndex(instance: *runtime.Instance) anyerror!i32 {
        return if (comptime @hasDecl(HTMLOrSVGOrMathMLElementImpl, "get_tabIndex")) try HTMLOrSVGOrMathMLElementImpl.get_tabIndex(instance) else try @import("dom").direct_getter.value(i32, instance, direct_tabIndex);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn set_tabIndex(instance: *runtime.Instance, value: i32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLOrSVGOrMathMLElementImpl, "set_tabIndex")) return try HTMLOrSVGOrMathMLElementImpl.set_tabIndex(instance, value);
        try reflection.set(i32, instance, .{ .name = "tabindex" }, value);
    }

    pub fn call_focus(instance: *runtime.Instance, options: webidl.Opt(FocusOptions)) anyerror!void {
        if (comptime !implemented.call_focus) @compileError("HTMLOrSVGOrMathMLElementImpl declares no call_focus: HTMLOrSVGOrMathMLElement.focus is not implemented");

        return try HTMLOrSVGOrMathMLElementImpl.call_focus(instance, options);
    }

    pub fn call_blur(instance: *runtime.Instance) anyerror!void {
        if (comptime !implemented.call_blur) @compileError("HTMLOrSVGOrMathMLElementImpl declares no call_blur: HTMLOrSVGOrMathMLElement.blur is not implemented");
        return try HTMLOrSVGOrMathMLElementImpl.call_blur(instance);
    }

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_tabIndex = HTMLOrSVGOrMathMLElementImpl.direct_tabIndex;

    /// The reflecting setters as direct members (codegen writer.zig
    /// writeReflectingSetters).
    pub const direct_set_autofocus = reflection.directSetter(bool, .{ .name = "autofocus" }, @hasDecl(HTMLOrSVGOrMathMLElementImpl, "set_autofocus"));
    pub const direct_set_tabIndex = reflection.directSetter(i32, .{ .name = "tabindex" }, @hasDecl(HTMLOrSVGOrMathMLElementImpl, "set_tabIndex"));

    /// HTML [CEReactions]: the functions that run a custom element reactions
    /// bracket - the binding dispatches each in a catch scope, where
    /// engine.withPendingExceptionSetAside sets aside what the member leaves
    /// pending.
    pub const ce_reactions = .{
        "set_autofocus",
        "set_tabIndex",
    };

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_dataset = @hasDecl(HTMLOrSVGOrMathMLElementImpl, "get_dataset"),
        .get_nonce = @hasDecl(HTMLOrSVGOrMathMLElementImpl, "get_nonce"),
        .set_nonce = @hasDecl(HTMLOrSVGOrMathMLElementImpl, "set_nonce"),
        .get_autofocus = true,
        .set_autofocus = true,
        .get_tabIndex = true,
        .set_tabIndex = true,
        .call_focus = @hasDecl(HTMLOrSVGOrMathMLElementImpl, "call_focus"),
        .call_blur = @hasDecl(HTMLOrSVGOrMathMLElementImpl, "call_blur"),
    };
};
