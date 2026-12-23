//! Generated from: html.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const NavigatorIDImpl = @import("impls").NavigatorID;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const DOMString = @import("typedefs").DOMString;

pub const NavigatorID = struct {
    pub const Meta = struct {
        pub const name = "NavigatorID";
        pub const is_mixin = true;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{};

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("NavigatorID", implemented, .{
            .{ "appCodeName", "get_appCodeName", null },
            .{ "appName", "get_appName", null },
            .{ "appVersion", "get_appVersion", null },
            .{ "platform", "get_platform", null },
            .{ "product", "get_product", null },
            .{ "productSub", "get_productSub", null },
            .{ "userAgent", "get_userAgent", null },
            .{ "vendor", "get_vendor", null },
            .{ "vendorSub", "get_vendorSub", null },
            .{ "oscpu", "get_oscpu", null },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{
            .{ "taintEnabled", "call_taintEnabled", 0 },
        });

        /// Methods defined/overridden by this interface
        pub const own_methods = .{
            "taintEnabled",
        };

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("NavigatorID", implemented, .{
            .{ "appCodeName", "get_appCodeName", null },
            .{ "appName", "get_appName", null },
            .{ "appVersion", "get_appVersion", null },
            .{ "platform", "get_platform", null },
            .{ "product", "get_product", null },
            .{ "productSub", "get_productSub", null },
            .{ "userAgent", "get_userAgent", null },
            .{ "vendor", "get_vendor", null },
            .{ "vendorSub", "get_vendorSub", null },
            .{ "oscpu", "get_oscpu", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("NavigatorID", implemented, .{});

        pub const has_constructor = false;
        /// Member-level [Exposed] overrides; unlisted members inherit the interface.
        pub const exposed_members = .{
            .{ "productSub", .{"Window"} },
            .{ "vendor", .{"Window"} },
            .{ "vendorSub", .{"Window"} },
            .{ "oscpu", .{"Window"} },
            .{ "taintEnabled", .{"Window"} },
        };
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*NavigatorIDImpl.InternalState = null,
        },
    );

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "NavigatorID")) {
            if (comptime @hasDecl(impls.NavigatorID, "installHooks")) impls.NavigatorID.installHooks();
        }
    }

    pub fn get_appCodeName(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_appCodeName")) try NavigatorIDImpl.get_appCodeName(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_appCodeName);
    }

    pub fn get_appName(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_appName")) try NavigatorIDImpl.get_appName(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_appName);
    }

    pub fn get_appVersion(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_appVersion")) try NavigatorIDImpl.get_appVersion(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_appVersion);
    }

    pub fn get_platform(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_platform")) try NavigatorIDImpl.get_platform(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_platform);
    }

    pub fn get_product(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_product")) try NavigatorIDImpl.get_product(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_product);
    }

    /// Extended attributes: [Exposed=Window]
    pub fn get_productSub(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_productSub")) try NavigatorIDImpl.get_productSub(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_productSub);
    }

    pub fn get_userAgent(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_userAgent")) try NavigatorIDImpl.get_userAgent(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_userAgent);
    }

    /// Extended attributes: [Exposed=Window]
    pub fn get_vendor(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_vendor")) try NavigatorIDImpl.get_vendor(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_vendor);
    }

    /// Extended attributes: [Exposed=Window]
    pub fn get_vendorSub(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_vendorSub")) try NavigatorIDImpl.get_vendorSub(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_vendorSub);
    }

    /// Extended attributes: [Exposed=Window]
    pub fn get_oscpu(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(NavigatorIDImpl, "get_oscpu")) try NavigatorIDImpl.get_oscpu(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_oscpu);
    }

    /// Extended attributes: [Exposed=Window]
    pub fn call_taintEnabled(instance: *runtime.Instance) anyerror!bool {
        if (comptime !implemented.call_taintEnabled) @compileError("NavigatorIDImpl declares no call_taintEnabled: NavigatorID.taintEnabled is not implemented");
        return try NavigatorIDImpl.call_taintEnabled(instance);
    }

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_appCodeName = NavigatorIDImpl.direct_appCodeName;
    pub const direct_appName = NavigatorIDImpl.direct_appName;
    pub const direct_appVersion = NavigatorIDImpl.direct_appVersion;
    pub const direct_platform = NavigatorIDImpl.direct_platform;
    pub const direct_product = NavigatorIDImpl.direct_product;
    pub const direct_productSub = NavigatorIDImpl.direct_productSub;
    pub const direct_userAgent = NavigatorIDImpl.direct_userAgent;
    pub const direct_vendor = NavigatorIDImpl.direct_vendor;
    pub const direct_vendorSub = NavigatorIDImpl.direct_vendorSub;
    pub const direct_oscpu = NavigatorIDImpl.direct_oscpu;

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_appCodeName = true,
        .get_appName = true,
        .get_appVersion = true,
        .get_platform = true,
        .get_product = true,
        .get_productSub = true,
        .get_userAgent = true,
        .get_vendor = true,
        .get_vendorSub = true,
        .get_oscpu = true,
        .call_taintEnabled = false, // NavigatorIDImpl.call_taintEnabled is a NotImplemented stub
    };
};
