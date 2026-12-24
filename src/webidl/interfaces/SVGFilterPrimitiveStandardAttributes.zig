//! Generated from: filter-effects.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const SVGFilterPrimitiveStandardAttributesImpl = @import("impls").SVGFilterPrimitiveStandardAttributes;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const SVGAnimatedLength = @import("interfaces").SVGAnimatedLength;
const SVGAnimatedString = @import("interfaces").SVGAnimatedString;

pub const SVGFilterPrimitiveStandardAttributes = struct {
    pub const Meta = struct {
        pub const name = "SVGFilterPrimitiveStandardAttributes";
        pub const is_mixin = true;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{};

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("SVGFilterPrimitiveStandardAttributes", implemented, .{
            .{ "x", "get_x", null },
            .{ "y", "get_y", null },
            .{ "width", "get_width", null },
            .{ "height", "get_height", null },
            .{ "result", "get_result", null },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{});

        /// Methods defined/overridden by this interface
        pub const own_methods = .{};

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("SVGFilterPrimitiveStandardAttributes", implemented, .{
            .{ "x", "get_x", null },
            .{ "y", "get_y", null },
            .{ "width", "get_width", null },
            .{ "height", "get_height", null },
            .{ "result", "get_result", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("SVGFilterPrimitiveStandardAttributes", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            cached_x: ?*runtime.Instance = null,
            cached_x_generation: u64 = 0,
            cached_y: ?*runtime.Instance = null,
            cached_y_generation: u64 = 0,
            cached_width: ?*runtime.Instance = null,
            cached_width_generation: u64 = 0,
            cached_height: ?*runtime.Instance = null,
            cached_height_generation: u64 = 0,
            cached_result: ?*runtime.Instance = null,
            cached_result_generation: u64 = 0,
            _internal: ?*SVGFilterPrimitiveStandardAttributesImpl.InternalState = null,
        },
    );

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "SVGFilterPrimitiveStandardAttributes")) {
            if (comptime @hasDecl(impls.SVGFilterPrimitiveStandardAttributes, "installHooks")) impls.SVGFilterPrimitiveStandardAttributes.installHooks();
        }
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_x(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_x orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_x_generation)) cached else null;
    }

    pub fn get_x(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_x) @compileError("SVGFilterPrimitiveStandardAttributesImpl declares no get_x: SVGFilterPrimitiveStandardAttributes.x is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_x(state)) |cached| return cached;
        const value = try SVGFilterPrimitiveStandardAttributesImpl.get_x(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "x", .per_miss);
        state.own.cached_x = value;
        state.own.cached_x_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_y(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_y orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_y_generation)) cached else null;
    }

    pub fn get_y(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_y) @compileError("SVGFilterPrimitiveStandardAttributesImpl declares no get_y: SVGFilterPrimitiveStandardAttributes.y is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_y(state)) |cached| return cached;
        const value = try SVGFilterPrimitiveStandardAttributesImpl.get_y(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "y", .per_miss);
        state.own.cached_y = value;
        state.own.cached_y_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_width(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_width orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_width_generation)) cached else null;
    }

    pub fn get_width(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_width) @compileError("SVGFilterPrimitiveStandardAttributesImpl declares no get_width: SVGFilterPrimitiveStandardAttributes.width is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_width(state)) |cached| return cached;
        const value = try SVGFilterPrimitiveStandardAttributesImpl.get_width(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "width", .per_miss);
        state.own.cached_width = value;
        state.own.cached_width_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_height(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_height orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_height_generation)) cached else null;
    }

    pub fn get_height(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_height) @compileError("SVGFilterPrimitiveStandardAttributesImpl declares no get_height: SVGFilterPrimitiveStandardAttributes.height is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_height(state)) |cached| return cached;
        const value = try SVGFilterPrimitiveStandardAttributesImpl.get_height(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "height", .per_miss);
        state.own.cached_height = value;
        state.own.cached_height_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_result(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_result orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_result_generation)) cached else null;
    }

    pub fn get_result(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_result) @compileError("SVGFilterPrimitiveStandardAttributesImpl declares no get_result: SVGFilterPrimitiveStandardAttributes.result is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_result(state)) |cached| return cached;
        const value = try SVGFilterPrimitiveStandardAttributesImpl.get_result(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "result", .per_miss);
        state.own.cached_result = value;
        state.own.cached_result_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_x = @hasDecl(SVGFilterPrimitiveStandardAttributesImpl, "get_x"),
        .get_y = @hasDecl(SVGFilterPrimitiveStandardAttributesImpl, "get_y"),
        .get_width = @hasDecl(SVGFilterPrimitiveStandardAttributesImpl, "get_width"),
        .get_height = @hasDecl(SVGFilterPrimitiveStandardAttributesImpl, "get_height"),
        .get_result = @hasDecl(SVGFilterPrimitiveStandardAttributesImpl, "get_result"),
    };
};
