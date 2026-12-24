//! Generated from: SVG.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const SVGAnimatedPointsImpl = @import("impls").SVGAnimatedPoints;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const SVGPointList = @import("interfaces").SVGPointList;

pub const SVGAnimatedPoints = struct {
    pub const Meta = struct {
        pub const name = "SVGAnimatedPoints";
        pub const is_mixin = true;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{};

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("SVGAnimatedPoints", implemented, .{
            .{ "points", "get_points", null },
            .{ "animatedPoints", "get_animatedPoints", null },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{});

        /// Methods defined/overridden by this interface
        pub const own_methods = .{};

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("SVGAnimatedPoints", implemented, .{
            .{ "points", "get_points", null },
            .{ "animatedPoints", "get_animatedPoints", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("SVGAnimatedPoints", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            cached_points: ?*runtime.Instance = null,
            cached_points_generation: u64 = 0,
            cached_animatedPoints: ?*runtime.Instance = null,
            cached_animatedPoints_generation: u64 = 0,
            _internal: ?*SVGAnimatedPointsImpl.InternalState = null,
        },
    );

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "SVGAnimatedPoints")) {
            if (comptime @hasDecl(impls.SVGAnimatedPoints, "installHooks")) impls.SVGAnimatedPoints.installHooks();
        }
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_points(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_points orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_points_generation)) cached else null;
    }

    pub fn get_points(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_points) @compileError("SVGAnimatedPointsImpl declares no get_points: SVGAnimatedPoints.points is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_points(state)) |cached| return cached;
        const value = try SVGAnimatedPointsImpl.get_points(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "points", .per_miss);
        state.own.cached_points = value;
        state.own.cached_points_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_animatedPoints(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_animatedPoints orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_animatedPoints_generation)) cached else null;
    }

    pub fn get_animatedPoints(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_animatedPoints) @compileError("SVGAnimatedPointsImpl declares no get_animatedPoints: SVGAnimatedPoints.animatedPoints is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_animatedPoints(state)) |cached| return cached;
        const value = try SVGAnimatedPointsImpl.get_animatedPoints(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "animatedPoints", .per_miss);
        state.own.cached_animatedPoints = value;
        state.own.cached_animatedPoints_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_points = @hasDecl(SVGAnimatedPointsImpl, "get_points"),
        .get_animatedPoints = @hasDecl(SVGAnimatedPointsImpl, "get_animatedPoints"),
    };
};
