//! Generated from: svg-zoom-and-pan.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const SVGZoomAndPanImpl = @import("impls").SVGZoomAndPan;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");

pub const SVGZoomAndPan = struct {
    pub const Meta = struct {
        pub const name = "SVGZoomAndPan";
        pub const is_mixin = true;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{};

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("SVGZoomAndPan", implemented, .{
            .{ "zoomAndPan", "get_zoomAndPan", "set_zoomAndPan" },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{});

        /// Constants binding hints for V8Interface (JS name, getter fn name)
        pub const constants = .{
            .{ "SVG_ZOOMANDPAN_UNKNOWN", "get_SVG_ZOOMANDPAN_UNKNOWN" },
            .{ "SVG_ZOOMANDPAN_DISABLE", "get_SVG_ZOOMANDPAN_DISABLE" },
            .{ "SVG_ZOOMANDPAN_MAGNIFY", "get_SVG_ZOOMANDPAN_MAGNIFY" },
        };

        /// Methods defined/overridden by this interface
        pub const own_methods = .{};

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("SVGZoomAndPan", implemented, .{
            .{ "zoomAndPan", "get_zoomAndPan", "set_zoomAndPan" },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("SVGZoomAndPan", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*SVGZoomAndPanImpl.InternalState = null,
        },
    );

    // ========================================
    // Constants (static getters)
    // ========================================

    /// WebIDL constant: const unsigned short SVG_ZOOMANDPAN_UNKNOWN = 0;
    pub fn get_SVG_ZOOMANDPAN_UNKNOWN() u16 {
        return 0;
    }

    /// WebIDL constant: const unsigned short SVG_ZOOMANDPAN_DISABLE = 1;
    pub fn get_SVG_ZOOMANDPAN_DISABLE() u16 {
        return 1;
    }

    /// WebIDL constant: const unsigned short SVG_ZOOMANDPAN_MAGNIFY = 2;
    pub fn get_SVG_ZOOMANDPAN_MAGNIFY() u16 {
        return 2;
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "SVGZoomAndPan")) {
            if (comptime @hasDecl(impls.SVGZoomAndPan, "installHooks")) impls.SVGZoomAndPan.installHooks();
        }
    }

    pub fn get_zoomAndPan(instance: *runtime.Instance) anyerror!u16 {
        if (comptime !implemented.get_zoomAndPan) @compileError("SVGZoomAndPanImpl declares no get_zoomAndPan: SVGZoomAndPan.zoomAndPan is not implemented");
        return try SVGZoomAndPanImpl.get_zoomAndPan(instance);
    }

    pub fn set_zoomAndPan(instance: *runtime.Instance, value: u16) anyerror!void {
        if (comptime !implemented.set_zoomAndPan) @compileError("SVGZoomAndPanImpl declares no set_zoomAndPan: SVGZoomAndPan.zoomAndPan is not implemented");
        try SVGZoomAndPanImpl.set_zoomAndPan(instance, value);
    }

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_zoomAndPan = @hasDecl(SVGZoomAndPanImpl, "get_zoomAndPan"),
        .set_zoomAndPan = @hasDecl(SVGZoomAndPanImpl, "set_zoomAndPan"),
    };
};
