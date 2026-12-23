//! Generated from: html.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const WorkerLocationImpl = @import("impls").WorkerLocation;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const USVString = @import("typedefs").USVString;

pub const WorkerLocation = struct {
    pub const Meta = struct {
        pub const name = "WorkerLocation";
        pub const is_mixin = false;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{
            .{ .name = "Exposed", .value = .{ .identifier = "Worker" } },
        };

        /// Global contexts where this interface is exposed
        pub const exposed_in = .{ .Worker = true };

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("WorkerLocation", implemented, .{
            .{ "href", "get_href", null },
            .{ "origin", "get_origin", null },
            .{ "protocol", "get_protocol", null },
            .{ "host", "get_host", null },
            .{ "hostname", "get_hostname", null },
            .{ "port", "get_port", null },
            .{ "pathname", "get_pathname", null },
            .{ "search", "get_search", null },
            .{ "hash", "get_hash", null },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{
            .{ "toString", "get_href", 0 },
        });

        /// Methods defined/overridden by this interface
        pub const own_methods = .{
            "toString",
        };

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("WorkerLocation", implemented, .{
            .{ "href", "get_href", null },
            .{ "origin", "get_origin", null },
            .{ "protocol", "get_protocol", null },
            .{ "host", "get_host", null },
            .{ "hostname", "get_hostname", null },
            .{ "port", "get_port", null },
            .{ "pathname", "get_pathname", null },
            .{ "search", "get_search", null },
            .{ "hash", "get_hash", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("WorkerLocation", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*WorkerLocationImpl.InternalState = null,
        },
    );

    const delegates = .{
        .get_hash = if (implemented.get_hash) &get_hash else null,
        .get_host = if (implemented.get_host) &get_host else null,
        .get_hostname = if (implemented.get_hostname) &get_hostname else null,
        .get_href = if (implemented.get_href) &get_href else null,
        .get_origin = if (implemented.get_origin) &get_origin else null,
        .get_pathname = if (implemented.get_pathname) &get_pathname else null,
        .get_port = if (implemented.get_port) &get_port else null,
        .get_protocol = if (implemented.get_protocol) &get_protocol else null,
        .get_search = if (implemented.get_search) &get_search else null,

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
            if (comptime !takesConstructionArg(field_name)) @compileError("WorkerLocation has no construction argument '" ++ field_name ++ "'");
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
        if (comptime @hasDecl(WorkerLocationImpl, "init") and @hasDecl(WorkerLocationImpl, "initOwn")) @compileError("WorkerLocationImpl defines both init and initOwn");
        if (comptime @hasDecl(WorkerLocationImpl, "init")) return WorkerLocationImpl.init(allocator, StateType, vtable_ptr, ctx);
        const instance = try runtime.Instance.initFor(allocator, StateType, vtable_ptr, ctx, args);
        if (comptime @hasDecl(WorkerLocationImpl, "initOwn")) {
            errdefer {
                runtime.gc.releaseStorage(instance);
            }
            try WorkerLocationImpl.initOwn(instance, allocator, StateType, args);
        }
        return instance;
    }

    /// Whether an impl on the construction chain takes the construction
    /// argument `name`. A level that chains by hand passes nothing on.
    pub fn takesConstructionArg(comptime name: []const u8) bool {
        if (comptime @hasDecl(WorkerLocationImpl, "init")) return false;
        if (comptime @hasDecl(WorkerLocationImpl, "construction_args")) {
            inline for (WorkerLocationImpl.construction_args) |arg| {
                if (comptime std.mem.eql(u8, arg, name)) return true;
            }
        }
        return false;
    }

    /// The vtable's destructor: the destruction chain.
    pub fn deinit(instance: *runtime.Instance) void {
        deinitChain(instance);
    }

    /// The destruction chain: the impl's own part (`deinitOwn`), then the
    /// parent interface's - construction in reverse. An impl that still
    /// defines `deinit` chains by hand.
    pub inline fn deinitChain(instance: *runtime.Instance) void {
        if (comptime @hasDecl(WorkerLocationImpl, "deinit") and @hasDecl(WorkerLocationImpl, "deinitOwn")) @compileError("WorkerLocationImpl defines both deinit and deinitOwn");
        if (comptime @hasDecl(WorkerLocationImpl, "deinit")) return WorkerLocationImpl.deinit(instance);
        if (comptime @hasDecl(WorkerLocationImpl, "deinitOwn")) WorkerLocationImpl.deinitOwn(instance);
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "WorkerLocation")) {
            if (comptime @hasDecl(impls.WorkerLocation, "installHooks")) impls.WorkerLocation.installHooks();
        }
    }

    /// Extended attributes: [Stringifier]
    pub fn get_href(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_href")) try WorkerLocationImpl.get_href(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_href);
    }

    pub fn get_origin(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_origin")) try WorkerLocationImpl.get_origin(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_origin);
    }

    pub fn get_protocol(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_protocol")) try WorkerLocationImpl.get_protocol(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_protocol);
    }

    pub fn get_host(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_host")) try WorkerLocationImpl.get_host(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_host);
    }

    pub fn get_hostname(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_hostname")) try WorkerLocationImpl.get_hostname(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_hostname);
    }

    pub fn get_port(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_port")) try WorkerLocationImpl.get_port(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_port);
    }

    pub fn get_pathname(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_pathname")) try WorkerLocationImpl.get_pathname(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_pathname);
    }

    pub fn get_search(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_search")) try WorkerLocationImpl.get_search(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_search);
    }

    pub fn get_hash(instance: *runtime.Instance) anyerror!runtime.USVString {
        return if (comptime @hasDecl(WorkerLocationImpl, "get_hash")) try WorkerLocationImpl.get_hash(instance) else try @import("dom").direct_getter.value(runtime.USVString, instance, direct_hash);
    }

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_href = WorkerLocationImpl.direct_href;
    pub const direct_origin = WorkerLocationImpl.direct_origin;
    pub const direct_protocol = WorkerLocationImpl.direct_protocol;
    pub const direct_host = WorkerLocationImpl.direct_host;
    pub const direct_hostname = WorkerLocationImpl.direct_hostname;
    pub const direct_port = WorkerLocationImpl.direct_port;
    pub const direct_pathname = WorkerLocationImpl.direct_pathname;
    pub const direct_search = WorkerLocationImpl.direct_search;
    pub const direct_hash = WorkerLocationImpl.direct_hash;

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_href = true,
        .get_origin = true,
        .get_protocol = true,
        .get_host = true,
        .get_hostname = true,
        .get_port = true,
        .get_pathname = true,
        .get_search = true,
        .get_hash = true,
    };
};
