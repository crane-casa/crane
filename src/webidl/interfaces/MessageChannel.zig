//! Generated from: html.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const MessageChannelImpl = @import("impls").MessageChannel;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const MessagePort = @import("interfaces").MessagePort;

pub const MessageChannel = struct {
    pub const Meta = struct {
        pub const name = "MessageChannel";
        pub const is_mixin = false;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{
            .{ .name = "Exposed", .value = .{ .identifier_list = &.{ "Window", "Worker" } } },
        };

        /// Global contexts where this interface is exposed
        pub const exposed_in = .{
            .Window = true,
            .Worker = true,
        };

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("MessageChannel", implemented, .{
            .{ "port1", "get_port1", null },
            .{ "port2", "get_port2", null },
        });

        /// [SameObject] attributes whose child the owner keeps (in its State, its rare
        /// data or its impl): the binding ties the child's wrapper to the owner's.
        pub const same_object_attributes = .{
            "port1",
            "port2",
        };

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{});

        /// Methods defined/overridden by this interface
        pub const own_methods = .{};

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("MessageChannel", implemented, .{
            .{ "port1", "get_port1", null },
            .{ "port2", "get_port2", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("MessageChannel", implemented, .{});

        pub const has_constructor = implemented.call_constructor;
    };

    /// Its constructor's steps make an object and write it, no more: the binding runs them outside its
    /// bracket for a call whose arguments are plain (codegen direct_members.zig `plain_constructors`).
    pub const constructs_plainly = true;

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*MessageChannelImpl.InternalState = null,
        },
    );

    const delegates = .{
        .get_port1 = if (implemented.get_port1) &get_port1 else null,
        .get_port2 = if (implemented.get_port2) &get_port2 else null,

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
            if (comptime !takesConstructionArg(field_name)) @compileError("MessageChannel has no construction argument '" ++ field_name ++ "'");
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
        if (comptime @hasDecl(MessageChannelImpl, "init") and @hasDecl(MessageChannelImpl, "initOwn")) @compileError("MessageChannelImpl defines both init and initOwn");
        if (comptime @hasDecl(MessageChannelImpl, "init")) return MessageChannelImpl.init(allocator, StateType, vtable_ptr, ctx);
        const instance = try runtime.Instance.initFor(allocator, StateType, vtable_ptr, ctx, args);
        if (comptime @hasDecl(MessageChannelImpl, "initOwn")) {
            errdefer {
                runtime.gc.releaseStorage(instance);
            }
            try MessageChannelImpl.initOwn(instance, allocator, StateType, args);
        }
        return instance;
    }

    /// Whether an impl on the construction chain takes the construction
    /// argument `name`. A level that chains by hand passes nothing on.
    pub fn takesConstructionArg(comptime name: []const u8) bool {
        if (comptime @hasDecl(MessageChannelImpl, "init")) return false;
        if (comptime @hasDecl(MessageChannelImpl, "construction_args")) {
            inline for (MessageChannelImpl.construction_args) |arg| {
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
        if (comptime @hasDecl(MessageChannelImpl, "deinit") and @hasDecl(MessageChannelImpl, "deinitOwn")) @compileError("MessageChannelImpl defines both deinit and deinitOwn");
        if (comptime @hasDecl(MessageChannelImpl, "deinit")) return MessageChannelImpl.deinit(instance);
        if (comptime @hasDecl(MessageChannelImpl, "deinitOwn")) MessageChannelImpl.deinitOwn(instance);
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "MessageChannel")) {
            if (comptime @hasDecl(impls.MessageChannel, "installHooks")) impls.MessageChannel.installHooks();
        }
    }

    pub const constructor_required_arguments: usize = 0;

    /// WebIDL constructor
    /// Note: Uses ctx.allocator internally for all allocations to ensure
    /// consistency with deinit which uses instance.ctx.allocator
    pub fn call_constructor(ctx: runtime.Context) !*runtime.Instance {
        if (comptime !implemented.call_constructor) @compileError("MessageChannelImpl declares no call_constructor: MessageChannel's constructor is not implemented");
        if (comptime @FieldType(std.meta.ArgsTuple(@TypeOf(MessageChannelImpl.call_constructor)), "0") == *runtime.Instance) {
            // WebIDL 3.7.1 step 1.8: internally create a new object implementing
            // the interface. Until it is returned, the construction is its only
            // owner: a failed step frees it whole.
            const instance = try init(ctx.allocator, ctx);
            errdefer runtime.gc.releaseFailedConstruction(instance);
            // Step 1.9: perform the constructor steps with object as this.
            try MessageChannelImpl.call_constructor(instance);
            return instance;
        } else {
            // A factory: the impl makes the object, and frees it whole when a
            // step fails (tools/lint_constructors.zig).
            return try MessageChannelImpl.call_constructor(ctx);
        }
    }

    pub const kept_port1 = if (@hasDecl(MessageChannelImpl, "kept_port1")) MessageChannelImpl.kept_port1 else {};

    pub const first_port1 = if (@hasDecl(MessageChannelImpl, "first_port1")) MessageChannelImpl.first_port1 else void;

    pub fn get_port1(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_port1) @compileError("MessageChannelImpl declares no get_port1: MessageChannel.port1 is not implemented");
        return try MessageChannelImpl.get_port1(instance);
    }

    pub const kept_port2 = if (@hasDecl(MessageChannelImpl, "kept_port2")) MessageChannelImpl.kept_port2 else {};

    pub const first_port2 = if (@hasDecl(MessageChannelImpl, "first_port2")) MessageChannelImpl.first_port2 else void;

    pub fn get_port2(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_port2) @compileError("MessageChannelImpl declares no get_port2: MessageChannel.port2 is not implemented");
        return try MessageChannelImpl.get_port2(instance);
    }

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_port1 = @hasDecl(MessageChannelImpl, "get_port1"),
        .get_port2 = @hasDecl(MessageChannelImpl, "get_port2"),
        .call_constructor = @hasDecl(MessageChannelImpl, "call_constructor"),
    };
};
