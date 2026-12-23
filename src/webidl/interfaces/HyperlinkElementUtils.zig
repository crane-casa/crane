//! Generated from: html.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const HyperlinkElementUtilsImpl = @import("impls").HyperlinkElementUtils;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const USVString = @import("typedefs").USVString;
const DOMString = @import("typedefs").DOMString;

pub const HyperlinkElementUtils = struct {
    pub const Meta = struct {
        pub const name = "HyperlinkElementUtils";
        pub const is_mixin = true;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{};

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("HyperlinkElementUtils", implemented, .{
            .{ "origin", "get_origin", null },
            .{ "protocol", "get_protocol", "set_protocol" },
            .{ "username", "get_username", "set_username" },
            .{ "password", "get_password", "set_password" },
            .{ "host", "get_host", "set_host" },
            .{ "hostname", "get_hostname", "set_hostname" },
            .{ "port", "get_port", "set_port" },
            .{ "pathname", "get_pathname", "set_pathname" },
            .{ "search", "get_search", "set_search" },
            .{ "hash", "get_hash", "set_hash" },
            .{ "hreflang", "get_hreflang", "set_hreflang" },
            .{ "type", "get_type", "set_type" },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{});

        /// Methods defined/overridden by this interface
        pub const own_methods = .{};

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("HyperlinkElementUtils", implemented, .{
            .{ "origin", "get_origin", null },
            .{ "protocol", "get_protocol", "set_protocol" },
            .{ "username", "get_username", "set_username" },
            .{ "password", "get_password", "set_password" },
            .{ "host", "get_host", "set_host" },
            .{ "hostname", "get_hostname", "set_hostname" },
            .{ "port", "get_port", "set_port" },
            .{ "pathname", "get_pathname", "set_pathname" },
            .{ "search", "get_search", "set_search" },
            .{ "hash", "get_hash", "set_hash" },
            .{ "hreflang", "get_hreflang", "set_hreflang" },
            .{ "type", "get_type", "set_type" },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("HyperlinkElementUtils", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*HyperlinkElementUtilsImpl.InternalState = null,
        },
    );

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "HyperlinkElementUtils")) {
            if (comptime @hasDecl(impls.HyperlinkElementUtils, "installHooks")) impls.HyperlinkElementUtils.installHooks();
        }
    }

    pub fn get_origin(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_origin")) try HyperlinkElementUtilsImpl.get_origin(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_origin);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_protocol(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_protocol")) try HyperlinkElementUtilsImpl.get_protocol(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_protocol);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_protocol(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_protocol) @compileError("HyperlinkElementUtilsImpl declares no set_protocol: HyperlinkElementUtils.protocol is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_protocol(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_username(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_username")) try HyperlinkElementUtilsImpl.get_username(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_username);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_username(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_username) @compileError("HyperlinkElementUtilsImpl declares no set_username: HyperlinkElementUtils.username is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_username(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_password(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_password")) try HyperlinkElementUtilsImpl.get_password(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_password);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_password(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_password) @compileError("HyperlinkElementUtilsImpl declares no set_password: HyperlinkElementUtils.password is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_password(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_host(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_host")) try HyperlinkElementUtilsImpl.get_host(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_host);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_host(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_host) @compileError("HyperlinkElementUtilsImpl declares no set_host: HyperlinkElementUtils.host is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_host(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_hostname(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_hostname")) try HyperlinkElementUtilsImpl.get_hostname(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_hostname);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_hostname(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_hostname) @compileError("HyperlinkElementUtilsImpl declares no set_hostname: HyperlinkElementUtils.hostname is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_hostname(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_port(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_port")) try HyperlinkElementUtilsImpl.get_port(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_port);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_port(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_port) @compileError("HyperlinkElementUtilsImpl declares no set_port: HyperlinkElementUtils.port is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_port(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_pathname(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_pathname")) try HyperlinkElementUtilsImpl.get_pathname(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_pathname);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_pathname(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_pathname) @compileError("HyperlinkElementUtilsImpl declares no set_pathname: HyperlinkElementUtils.pathname is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_pathname(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_search(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_search")) try HyperlinkElementUtilsImpl.get_search(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_search);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_search(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_search) @compileError("HyperlinkElementUtilsImpl declares no set_search: HyperlinkElementUtils.search is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_search(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_hash(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_hash")) try HyperlinkElementUtilsImpl.get_hash(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_hash);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_hash(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        if (comptime !implemented.set_hash) @compileError("HyperlinkElementUtilsImpl declares no set_hash: HyperlinkElementUtils.hash is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HyperlinkElementUtilsImpl.set_hash(instance, value);
    }

    const reflection = @import("dom").reflection;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_hreflang(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_hreflang")) return try HyperlinkElementUtilsImpl.get_hreflang(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "hreflang" });
    }

    pub const direct_hreflang = if (@hasDecl(HyperlinkElementUtilsImpl, "direct_hreflang")) HyperlinkElementUtilsImpl.direct_hreflang else if (@hasDecl(HyperlinkElementUtilsImpl, "get_hreflang")) {} else reflection.Direct(runtime.DOMString, .{ .name = "hreflang" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_hreflang(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HyperlinkElementUtilsImpl, "set_hreflang")) return try HyperlinkElementUtilsImpl.set_hreflang(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "hreflang" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_type(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HyperlinkElementUtilsImpl, "get_type")) return try HyperlinkElementUtilsImpl.get_type(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "type" });
    }

    pub const direct_type = if (@hasDecl(HyperlinkElementUtilsImpl, "direct_type")) HyperlinkElementUtilsImpl.direct_type else if (@hasDecl(HyperlinkElementUtilsImpl, "get_type")) {} else reflection.Direct(runtime.DOMString, .{ .name = "type" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_type(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HyperlinkElementUtilsImpl, "set_type")) return try HyperlinkElementUtilsImpl.set_type(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "type" }, value);
    }

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_origin = HyperlinkElementUtilsImpl.direct_origin;
    pub const direct_protocol = HyperlinkElementUtilsImpl.direct_protocol;
    pub const direct_username = HyperlinkElementUtilsImpl.direct_username;
    pub const direct_password = HyperlinkElementUtilsImpl.direct_password;
    pub const direct_host = HyperlinkElementUtilsImpl.direct_host;
    pub const direct_hostname = HyperlinkElementUtilsImpl.direct_hostname;
    pub const direct_port = HyperlinkElementUtilsImpl.direct_port;
    pub const direct_pathname = HyperlinkElementUtilsImpl.direct_pathname;
    pub const direct_search = HyperlinkElementUtilsImpl.direct_search;
    pub const direct_hash = HyperlinkElementUtilsImpl.direct_hash;

    /// The reflecting setters as direct members (codegen writer.zig
    /// writeReflectingSetters).
    pub const direct_set_hreflang = reflection.directSetter(runtime.DOMString, .{ .name = "hreflang" }, @hasDecl(HyperlinkElementUtilsImpl, "set_hreflang"));
    pub const direct_set_type = reflection.directSetter(runtime.DOMString, .{ .name = "type" }, @hasDecl(HyperlinkElementUtilsImpl, "set_type"));

    /// HTML [CEReactions]: the functions that run a custom element reactions
    /// bracket - the binding dispatches each in a catch scope, where
    /// engine.withPendingExceptionSetAside sets aside what the member leaves
    /// pending.
    pub const ce_reactions = .{
        "set_protocol",
        "set_username",
        "set_password",
        "set_host",
        "set_hostname",
        "set_port",
        "set_pathname",
        "set_search",
        "set_hash",
        "set_hreflang",
        "set_type",
    };

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_origin = true,
        .get_protocol = true,
        .set_protocol = @hasDecl(HyperlinkElementUtilsImpl, "set_protocol"),
        .get_username = true,
        .set_username = @hasDecl(HyperlinkElementUtilsImpl, "set_username"),
        .get_password = true,
        .set_password = @hasDecl(HyperlinkElementUtilsImpl, "set_password"),
        .get_host = true,
        .set_host = @hasDecl(HyperlinkElementUtilsImpl, "set_host"),
        .get_hostname = true,
        .set_hostname = @hasDecl(HyperlinkElementUtilsImpl, "set_hostname"),
        .get_port = true,
        .set_port = @hasDecl(HyperlinkElementUtilsImpl, "set_port"),
        .get_pathname = true,
        .set_pathname = @hasDecl(HyperlinkElementUtilsImpl, "set_pathname"),
        .get_search = true,
        .set_search = @hasDecl(HyperlinkElementUtilsImpl, "set_search"),
        .get_hash = true,
        .set_hash = @hasDecl(HyperlinkElementUtilsImpl, "set_hash"),
        .get_hreflang = true,
        .set_hreflang = true,
        .get_type = true,
        .set_type = true,
    };
};
