//! Generated from: html.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const ValidityStateImpl = @import("impls").ValidityState;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");

pub const ValidityState = struct {
    pub const Meta = struct {
        pub const name = "ValidityState";
        pub const is_mixin = false;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = null;
        pub const MixinTypes = &.{};
        pub const extended_attributes = .{
            .{ .name = "Exposed", .value = .{ .identifier = "Window" } },
        };

        /// Global contexts where this interface is exposed
        pub const exposed_in = .{ .Window = true };

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("ValidityState", implemented, .{
            .{ "valueMissing", "get_valueMissing", null },
            .{ "typeMismatch", "get_typeMismatch", null },
            .{ "patternMismatch", "get_patternMismatch", null },
            .{ "tooLong", "get_tooLong", null },
            .{ "tooShort", "get_tooShort", null },
            .{ "rangeUnderflow", "get_rangeUnderflow", null },
            .{ "rangeOverflow", "get_rangeOverflow", null },
            .{ "stepMismatch", "get_stepMismatch", null },
            .{ "badInput", "get_badInput", null },
            .{ "customError", "get_customError", null },
            .{ "valid", "get_valid", null },
        });

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{});

        /// Methods defined/overridden by this interface
        pub const own_methods = .{};

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{};

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("ValidityState", implemented, .{
            .{ "valueMissing", "get_valueMissing", null },
            .{ "typeMismatch", "get_typeMismatch", null },
            .{ "patternMismatch", "get_patternMismatch", null },
            .{ "tooLong", "get_tooLong", null },
            .{ "tooShort", "get_tooShort", null },
            .{ "rangeUnderflow", "get_rangeUnderflow", null },
            .{ "rangeOverflow", "get_rangeOverflow", null },
            .{ "stepMismatch", "get_stepMismatch", null },
            .{ "badInput", "get_badInput", null },
            .{ "customError", "get_customError", null },
            .{ "valid", "get_valid", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("ValidityState", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*ValidityStateImpl.InternalState = null,
        },
    );

    const delegates = .{
        .get_badInput = if (implemented.get_badInput) &get_badInput else null,
        .get_customError = if (implemented.get_customError) &get_customError else null,
        .get_patternMismatch = if (implemented.get_patternMismatch) &get_patternMismatch else null,
        .get_rangeOverflow = if (implemented.get_rangeOverflow) &get_rangeOverflow else null,
        .get_rangeUnderflow = if (implemented.get_rangeUnderflow) &get_rangeUnderflow else null,
        .get_stepMismatch = if (implemented.get_stepMismatch) &get_stepMismatch else null,
        .get_tooLong = if (implemented.get_tooLong) &get_tooLong else null,
        .get_tooShort = if (implemented.get_tooShort) &get_tooShort else null,
        .get_typeMismatch = if (implemented.get_typeMismatch) &get_typeMismatch else null,
        .get_valid = if (implemented.get_valid) &get_valid else null,
        .get_valueMissing = if (implemented.get_valueMissing) &get_valueMissing else null,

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
            if (comptime !takesConstructionArg(field_name)) @compileError("ValidityState has no construction argument '" ++ field_name ++ "'");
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
        if (comptime @hasDecl(ValidityStateImpl, "init") and @hasDecl(ValidityStateImpl, "initOwn")) @compileError("ValidityStateImpl defines both init and initOwn");
        if (comptime @hasDecl(ValidityStateImpl, "init")) return ValidityStateImpl.init(allocator, StateType, vtable_ptr, ctx);
        const instance = try runtime.Instance.initFor(allocator, StateType, vtable_ptr, ctx, args);
        if (comptime @hasDecl(ValidityStateImpl, "initOwn")) {
            errdefer {
                runtime.gc.releaseStorage(instance);
            }
            try ValidityStateImpl.initOwn(instance, allocator, StateType, args);
        }
        return instance;
    }

    /// Whether an impl on the construction chain takes the construction
    /// argument `name`. A level that chains by hand passes nothing on.
    pub fn takesConstructionArg(comptime name: []const u8) bool {
        if (comptime @hasDecl(ValidityStateImpl, "init")) return false;
        if (comptime @hasDecl(ValidityStateImpl, "construction_args")) {
            inline for (ValidityStateImpl.construction_args) |arg| {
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
        if (comptime @hasDecl(ValidityStateImpl, "deinit") and @hasDecl(ValidityStateImpl, "deinitOwn")) @compileError("ValidityStateImpl defines both deinit and deinitOwn");
        if (comptime @hasDecl(ValidityStateImpl, "deinit")) return ValidityStateImpl.deinit(instance);
        if (comptime @hasDecl(ValidityStateImpl, "deinitOwn")) ValidityStateImpl.deinitOwn(instance);
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "ValidityState")) {
            if (comptime @hasDecl(impls.ValidityState, "installHooks")) impls.ValidityState.installHooks();
        }
    }

    pub fn get_valueMissing(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_valueMissing")) try ValidityStateImpl.get_valueMissing(instance) else try @import("dom").direct_getter.value(bool, instance, direct_valueMissing);
    }

    pub fn get_typeMismatch(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_typeMismatch")) try ValidityStateImpl.get_typeMismatch(instance) else try @import("dom").direct_getter.value(bool, instance, direct_typeMismatch);
    }

    pub fn get_patternMismatch(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_patternMismatch")) try ValidityStateImpl.get_patternMismatch(instance) else try @import("dom").direct_getter.value(bool, instance, direct_patternMismatch);
    }

    pub fn get_tooLong(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_tooLong")) try ValidityStateImpl.get_tooLong(instance) else try @import("dom").direct_getter.value(bool, instance, direct_tooLong);
    }

    pub fn get_tooShort(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_tooShort")) try ValidityStateImpl.get_tooShort(instance) else try @import("dom").direct_getter.value(bool, instance, direct_tooShort);
    }

    pub fn get_rangeUnderflow(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_rangeUnderflow")) try ValidityStateImpl.get_rangeUnderflow(instance) else try @import("dom").direct_getter.value(bool, instance, direct_rangeUnderflow);
    }

    pub fn get_rangeOverflow(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_rangeOverflow")) try ValidityStateImpl.get_rangeOverflow(instance) else try @import("dom").direct_getter.value(bool, instance, direct_rangeOverflow);
    }

    pub fn get_stepMismatch(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_stepMismatch")) try ValidityStateImpl.get_stepMismatch(instance) else try @import("dom").direct_getter.value(bool, instance, direct_stepMismatch);
    }

    pub fn get_badInput(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_badInput")) try ValidityStateImpl.get_badInput(instance) else try @import("dom").direct_getter.value(bool, instance, direct_badInput);
    }

    pub fn get_customError(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_customError")) try ValidityStateImpl.get_customError(instance) else try @import("dom").direct_getter.value(bool, instance, direct_customError);
    }

    pub fn get_valid(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(ValidityStateImpl, "get_valid")) try ValidityStateImpl.get_valid(instance) else try @import("dom").direct_getter.value(bool, instance, direct_valid);
    }

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_valueMissing = ValidityStateImpl.direct_valueMissing;
    pub const direct_typeMismatch = ValidityStateImpl.direct_typeMismatch;
    pub const direct_patternMismatch = ValidityStateImpl.direct_patternMismatch;
    pub const direct_tooLong = ValidityStateImpl.direct_tooLong;
    pub const direct_tooShort = ValidityStateImpl.direct_tooShort;
    pub const direct_rangeUnderflow = ValidityStateImpl.direct_rangeUnderflow;
    pub const direct_rangeOverflow = ValidityStateImpl.direct_rangeOverflow;
    pub const direct_stepMismatch = ValidityStateImpl.direct_stepMismatch;
    pub const direct_badInput = ValidityStateImpl.direct_badInput;
    pub const direct_customError = ValidityStateImpl.direct_customError;
    pub const direct_valid = ValidityStateImpl.direct_valid;

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_valueMissing = true,
        .get_typeMismatch = true,
        .get_patternMismatch = true,
        .get_tooLong = true,
        .get_tooShort = true,
        .get_rangeUnderflow = true,
        .get_rangeOverflow = true,
        .get_stepMismatch = true,
        .get_badInput = true,
        .get_customError = true,
        .get_valid = true,
    };
};
