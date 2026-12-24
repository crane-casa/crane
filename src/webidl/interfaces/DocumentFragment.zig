//! Generated from: dom.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const DocumentFragmentImpl = @import("impls").DocumentFragment;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const Node = @import("interfaces").Node;
const NonElementParentNode = @import("mixins").NonElementParentNode;
const ParentNode = @import("mixins").ParentNode;
const Document = @import("interfaces").Document;
const ObservableEventListenerOptions = @import("dictionaries").ObservableEventListenerOptions;
const HTMLCollection = @import("interfaces").HTMLCollection;
const NodeList = @import("interfaces").NodeList;
const USVString = @import("typedefs").USVString;
const Observable = @import("interfaces").Observable;
const Event = @import("interfaces").Event;
const Element = @import("interfaces").Element;
const EventListenerOptionsOrBoolean = @import("typedefs").EventListenerOptionsOrBoolean;
const EventListener = @import("interfaces").EventListener;
const GetRootNodeOptions = @import("dictionaries").GetRootNodeOptions;
const DOMString = @import("typedefs").DOMString;
const AddEventListenerOptionsOrBoolean = @import("typedefs").AddEventListenerOptionsOrBoolean;

pub const DocumentFragment = struct {
    pub const Meta = struct {
        pub const name = "DocumentFragment";
        pub const is_mixin = false;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = Node.State;
        pub const ParentInterface = Node;
        pub const MixinTypes = &.{
            NonElementParentNode,
            ParentNode,
        };
        pub const extended_attributes = .{
            .{ .name = "Exposed", .value = .{ .identifier = "Window" } },
        };

        /// Global contexts where this interface is exposed
        pub const exposed_in = .{ .Window = true };

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("DocumentFragment", implemented, .{
            .{ "children", "get_children", null },
            .{ "firstElementChild", "get_firstElementChild", null },
            .{ "lastElementChild", "get_lastElementChild", null },
            .{ "childElementCount", "get_childElementCount", null },
        });

        /// [SameObject] attributes whose child the owner keeps (in its State, its rare
        /// data or its impl): the binding ties the child's wrapper to the owner's.
        pub const same_object_attributes = .{
            "children",
        };

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{
            .{ "getElementById", "call_getElementById", 1 },
            .{ "prepend", "call_prepend", 0 },
            .{ "append", "call_append", 0 },
            .{ "replaceChildren", "call_replaceChildren", 0 },
            .{ "moveBefore", "call_moveBefore", 2 },
            .{ "querySelector", "call_querySelector", 1 },
            .{ "querySelectorAll", "call_querySelectorAll", 1 },
        });

        /// Methods defined/overridden by this interface
        pub const own_methods = .{
            "getElementById",
            "prepend",
            "append",
            "replaceChildren",
            "moveBefore",
            "querySelector",
            "querySelectorAll",
        };

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{
            "addEventListener",
            "removeEventListener",
            "dispatchEvent",
            "when",
            "getRootNode",
            "hasChildNodes",
            "normalize",
            "cloneNode",
            "isEqualNode",
            "isSameNode",
            "compareDocumentPosition",
            "contains",
            "lookupPrefix",
            "lookupNamespaceURI",
            "isDefaultNamespace",
            "insertBefore",
            "appendChild",
            "replaceChild",
            "removeChild",
        };

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("DocumentFragment", implemented, .{
            .{ "children", "get_children", null },
            .{ "firstElementChild", "get_firstElementChild", null },
            .{ "lastElementChild", "get_lastElementChild", null },
            .{ "childElementCount", "get_childElementCount", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("DocumentFragment", implemented, .{});

        pub const has_constructor = implemented.call_constructor;

        /// Members marked with [Unscopable] extended attribute
        pub const unscopables = .{
            "prepend",
            "append",
            "replaceChildren",
        };
    };

    /// Its constructor's steps make an object and write it, no more: the binding runs them outside its
    /// bracket for a call whose arguments are plain (codegen direct_members.zig `plain_constructors`).
    pub const constructs_plainly = true;

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*DocumentFragmentImpl.InternalState = null,
        },
    );

    const delegates = .{
        .get_childElementCount = if (implemented.get_childElementCount) &get_childElementCount else null,
        .get_children = if (implemented.get_children) &get_children else null,
        .get_firstElementChild = if (implemented.get_firstElementChild) &get_firstElementChild else null,
        .get_lastElementChild = if (implemented.get_lastElementChild) &get_lastElementChild else null,

        .call_append = if (implemented.call_append) &call_append else null,
        .call_getElementById = if (implemented.call_getElementById) &call_getElementById else null,
        .call_moveBefore = if (implemented.call_moveBefore) &call_moveBefore else null,
        .call_prepend = if (implemented.call_prepend) &call_prepend else null,
        .call_querySelector = if (implemented.call_querySelector) &call_querySelector else null,
        .call_querySelectorAll = if (implemented.call_querySelectorAll) &call_querySelectorAll else null,
        .call_replaceChildren = if (implemented.call_replaceChildren) &call_replaceChildren else null,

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
            if (comptime !takesConstructionArg(field_name)) @compileError("DocumentFragment has no construction argument '" ++ field_name ++ "'");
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
        if (comptime @hasDecl(DocumentFragmentImpl, "init") and @hasDecl(DocumentFragmentImpl, "initOwn")) @compileError("DocumentFragmentImpl defines both init and initOwn");
        if (comptime @hasDecl(DocumentFragmentImpl, "init")) return DocumentFragmentImpl.init(allocator, StateType, vtable_ptr, ctx);
        const instance = try Meta.ParentInterface.initChain(allocator, StateType, vtable_ptr, ctx, args);
        if (comptime @hasDecl(DocumentFragmentImpl, "initOwn")) {
            errdefer {
                Meta.ParentInterface.deinitChain(instance);
                runtime.gc.releaseStorage(instance);
            }
            try DocumentFragmentImpl.initOwn(instance, allocator, StateType, args);
        }
        return instance;
    }

    /// Whether an impl on the construction chain takes the construction
    /// argument `name`. A level that chains by hand passes nothing on.
    pub fn takesConstructionArg(comptime name: []const u8) bool {
        if (comptime @hasDecl(DocumentFragmentImpl, "init")) return false;
        if (comptime @hasDecl(DocumentFragmentImpl, "construction_args")) {
            inline for (DocumentFragmentImpl.construction_args) |arg| {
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
        if (comptime @hasDecl(DocumentFragmentImpl, "deinit") and @hasDecl(DocumentFragmentImpl, "deinitOwn")) @compileError("DocumentFragmentImpl defines both deinit and deinitOwn");
        @import("dom").same_object_cache.endNode(instance, &.{.{ .field = .children, .attribute = "children" }});
        if (comptime @hasDecl(DocumentFragmentImpl, "deinit")) return DocumentFragmentImpl.deinit(instance);
        if (comptime @hasDecl(DocumentFragmentImpl, "deinitOwn")) DocumentFragmentImpl.deinitOwn(instance);
        Meta.ParentInterface.deinitChain(instance);
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "DocumentFragment")) {
            if (comptime @hasDecl(impls.DocumentFragment, "installHooks")) impls.DocumentFragment.installHooks();
        }
    }

    pub const constructor_required_arguments: usize = 0;

    /// WebIDL constructor
    /// Note: Uses ctx.allocator internally for all allocations to ensure
    /// consistency with deinit which uses instance.ctx.allocator
    pub fn call_constructor(ctx: runtime.Context) !*runtime.Instance {
        if (comptime !implemented.call_constructor) @compileError("DocumentFragmentImpl declares no call_constructor: DocumentFragment's constructor is not implemented");
        if (comptime @FieldType(std.meta.ArgsTuple(@TypeOf(DocumentFragmentImpl.call_constructor)), "0") == *runtime.Instance) {
            // WebIDL 3.7.1 step 1.8: internally create a new object implementing
            // the interface. Until it is returned, the construction is its only
            // owner: a failed step frees it whole.
            const instance = try init(ctx.allocator, ctx);
            errdefer runtime.gc.releaseFailedConstruction(instance);
            // Step 1.9: perform the constructor steps with object as this.
            try DocumentFragmentImpl.call_constructor(instance);
            return instance;
        } else {
            // A factory: the impl makes the object, and frees it whole when a
            // step fails (tools/lint_constructors.zig).
            return try DocumentFragmentImpl.call_constructor(ctx);
        }
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_children(node: *const @import("dom").NodeBase) ?*runtime.Instance {
        return @import("dom").same_object_cache.keptByNode(node, .children);
    }

    pub fn get_children(instance: *runtime.Instance) anyerror!*runtime.Instance {
        // [SameObject] - Return the instance the node's rare data keeps
        if (@import("dom").same_object_cache.nodeGet(instance, .children)) |cached| {
            return cached;
        }
        try @import("dom").same_object_cache.nodeReserve(instance, .children);
        const value = try mixins.ParentNode.get_children(instance);
        try @import("dom").same_object_cache.nodeMade(instance, .children, value, "children", .per_miss);
        return value;
    }

    pub const get_firstElementChild = mixins.ParentNode.get_firstElementChild;

    pub const get_lastElementChild = mixins.ParentNode.get_lastElementChild;

    pub const get_childElementCount = mixins.ParentNode.get_childElementCount;

    pub const call_getElementById = mixins.NonElementParentNode.call_getElementById;

    pub const call_querySelectorAll = mixins.ParentNode.call_querySelectorAll;

    pub const call_prepend = mixins.ParentNode.call_prepend;

    pub const call_replaceChildren = mixins.ParentNode.call_replaceChildren;

    pub const call_querySelector = mixins.ParentNode.call_querySelector;

    pub const call_moveBefore = mixins.ParentNode.call_moveBefore;

    pub const call_append = mixins.ParentNode.call_append;

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_firstElementChild = mixins.ParentNode.direct_firstElementChild;
    pub const direct_lastElementChild = mixins.ParentNode.direct_lastElementChild;
    pub const direct_childElementCount = mixins.ParentNode.direct_childElementCount;
    pub const direct_getElementById = mixins.NonElementParentNode.direct_getElementById;
    pub const direct_prepend = mixins.ParentNode.direct_prepend;
    pub const direct_append = mixins.ParentNode.direct_append;
    pub const direct_replaceChildren = mixins.ParentNode.direct_replaceChildren;
    pub const direct_querySelector = mixins.ParentNode.direct_querySelector;
    pub const direct_querySelectorAll = mixins.ParentNode.direct_querySelectorAll;

    /// WebIDL interface types: the interface each interface-typed argument
    /// and attribute value converts to - a TypeError unless the value implements
    /// it (function, argument index - an attribute setter's value is 0 -,
    /// interface; a nullable, sequence or record value by its elements').
    pub const interface_arguments = .{
        .{ "call_moveBefore", 0, "Node" },
        .{ "call_moveBefore", 1, "Node" },
    };

    /// WebIDL [NewObject] operations: a new platform object per call, which
    /// the binding frees itself when it cannot wrap it.
    pub const new_object_operations = .{
        "call_querySelectorAll",
    };

    /// HTML [CEReactions]: the functions that run a custom element reactions
    /// bracket - the binding dispatches each in a catch scope, where
    /// engine.withPendingExceptionSetAside sets aside what the member leaves
    /// pending.
    pub const ce_reactions = .{
        "call_prepend",
        "call_replaceChildren",
        "call_moveBefore",
        "call_append",
    };

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_children = mixins.ParentNode.implemented.get_children,
        .get_firstElementChild = mixins.ParentNode.implemented.get_firstElementChild,
        .get_lastElementChild = mixins.ParentNode.implemented.get_lastElementChild,
        .get_childElementCount = mixins.ParentNode.implemented.get_childElementCount,
        .call_getElementById = mixins.NonElementParentNode.implemented.call_getElementById,
        .call_querySelectorAll = mixins.ParentNode.implemented.call_querySelectorAll,
        .call_prepend = mixins.ParentNode.implemented.call_prepend,
        .call_replaceChildren = mixins.ParentNode.implemented.call_replaceChildren,
        .call_querySelector = mixins.ParentNode.implemented.call_querySelector,
        .call_moveBefore = mixins.ParentNode.implemented.call_moveBefore,
        .call_append = mixins.ParentNode.implemented.call_append,
        .call_constructor = @hasDecl(DocumentFragmentImpl, "call_constructor"),
    };

    /// [SameObject] attributes whose object has no native half and is kept
    /// by the engine for the node (codegen held_results.zig): the getter, the
    /// object's interface, the word of the node's rare data that keeps it,
    /// where the getter itself keeps the object it makes, and the number of
    /// the object's kind.
    pub const kept_objects = .{
        .{ "get_children", "HTMLCollection", "children_object", "children", 7 },
    };
};
