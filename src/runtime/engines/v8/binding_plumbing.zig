//! The V8 binding's interface-independent plumbing: ordinary functions that
//! every interface's generated callbacks call with a small descriptor - the
//! interface's name as a slice, flags, and pointers to the few functions that
//! are the interface's own (lane compiletime1, 2026-11-04).
//!
//! `V8Interface(Interface)` (interface.zig) is instantiated for every one of
//! the ~1,260 interfaces, and each of its callbacks for every member, so
//! anything written inside it is analysed, compiled and emitted once per
//! interface or per member: constructorCallback alone was 15.5 s of Sema and
//! 15.3 s of codegen over its instances in one test binary (lane onebin2's
//! time report), and LLVM Emit Object - 58% of a test binary's compile -
//! scales with what is emitted. What a callback does that does not depend on
//! its interface's types now lives here, once; each generic instance is a
//! thin shim that keeps only its own argument conversion, the impl call and
//! the return conversion.
//!
//! The split is the one Blink's and Servo's generated bindings make:
//! - Blink's bind_gen (third_party/blink/renderer/bindings/scripts/bind_gen/
//!   interface.py: make_constructor_callback_def, make_check_receiver,
//!   make_check_argument_length, make_attribute_get_callback_def) emits per
//!   member only the receiver's unwrapping, the arguments' conversion
//!   (NativeValueTraits), the call and the return (bindings::V8SetReturnValue);
//!   everything shared is a runtime helper the generated code calls with the
//!   interface's and member's names (ExceptionState, V8ThrowException,
//!   ExceptionToRejectPromiseScope, CEReactionsScope).
//! - Servo (components/script_bindings/utils.rs, generic_call /
//!   generic_method / generic_getter / generic_setter) runs ONE function for
//!   every member: it unwraps `this` from the member's JSJitInfo (protoID,
//!   depth) and a CallPolicyInfo (lenient_this, the cross-origin check), then
//!   calls the member's own op, which CodegenRust.py generates to convert the
//!   arguments, call the impl and convert the result.
//!
//! Behaviour is the generic code's, step for step: the same exceptions with
//! the same messages, the same order of side effects, the same handle
//! ownership - every `defer` that releases a handle moved here with its
//! handle. Where the generic code chose at compile time (`comptime` on an
//! interface name or a type), the descriptor carries the answer, computed at
//! compile time by the shim.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const log = std.log.scoped(.v8_interface);
const debug = @import("debug.zig");
const v8 = @import("ffi.zig");
const conv = @import("conversions.zig");
const protocol_worlds = @import("protocol_worlds.zig");
const runtime = @import("runtime");
const exception_text = runtime.exception_text;
const webidl = @import("webidl");
const CatchScope = @import("catch_scope.zig").CatchScope;
const found_iterator = @import("found_iterator.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const interface = @import("interface.zig");
const realm_global = @import("realm_global.zig");
const template_registry = @import("template_registry.zig");
const protocol_agents = @import("protocol_agents.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;
const value_operations = @import("value_operations.zig");
const CallFrame = @import("call_frame.zig").CallFrame;
const dom = @import("dom");
const layout = @import("v8_layout.zig");
const plain_node_wrap = @import("plain_node_wrap.zig");
const engine = @import("engine");
const ElementConstruction = @import("protocol_callbacks.zig").ElementConstruction;

// ============================================================================
// Constructors (WebIDL 3.7.1 "interface object" [[Call]]/[[Construct]])
// ============================================================================

/// What an interface's constructor callback needs that is its own.
pub const Constructor = struct {
    interface_name: []const u8,
    /// Whether converting a constructor argument may make the engine keep
    /// the current context (`interface.typeRetainsContext` over the
    /// constructor's parameters - an allowlist whose default is "retains"):
    /// then the binding does not release it.
    params_retain_context: bool,
    /// [HTMLConstructor]: with the agent's host hook, the construction is
    /// HTML's (`constructHTMLElement`).
    html_constructor: bool,
    vtable: *const runtime.VTable,
    /// Its objects are no nodes and get nothing after their construction but
    /// their link: what this callback made says what the next one of the
    /// realm needs (plain_object_wrap.learnConstructor, `constructPlainly`).
    plain: bool,
    /// Its objects are nodes, and a call of it that gives it nothing, or a
    /// text, is a direct one once the realm has made one
    /// (plain_node_wrap.learnConstructor).
    makes_nodes_directly: bool,
    /// The Worker and MutationObserver constructors log their steps at debug.
    traces_construction: bool,
    /// Its objects are exceptions, and get a `stack` (`interface.instancesHaveAStack`).
    gets_a_stack: bool,
    /// The interface's own steps: convert the arguments in the call's
    /// `frame` and call its constructor in `ctx`, the realm the object is
    /// made in (`V8Interface.callConstructorWithArgs`).
    construct: *const fn (info: *const v8.FunctionCallbackInfo, allocator: std.mem.Allocator, ctx: runtime.Context, frame: *CallFrame) anyerror!*runtime.Instance,
    /// Its conditional [LegacyUnforgeable] members, installed on a new
    /// instance (`V8Interface.installConditionalUnforgeables`), or null.
    install_conditional_unforgeables: ?*const fn (isolate: *v8.Isolate, context: *v8.Context, object: *v8.Object) void,

    /// What an exception of the constructor names.
    fn member(self: *const Constructor) exception_text.Member {
        return .{ .kind = .constructor, .interface_name = self.interface_name, .member_name = "" };
    }

    fn throwIllegal(self: *const Constructor, isolate: *v8.Isolate, context: *v8.Context) void {
        refuseConstruction(isolate, context, self.interface_name, illegal_constructor);
    }
};

const illegal_constructor = "Illegal constructor";
/// What the interface object of a constructor says when it is called as a function (Web IDL 3.7.1: "If NewTarget is undefined, then throw a
/// TypeError").
pub const without_new = "It must be called with 'new'.";

/// "Failed to construct 'interface_name': `text`", a TypeError in the realm of `context`; with none, a plain one.
pub noinline fn refuseConstruction(isolate: *v8.Isolate, context: ?*v8.Context, interface_name: []const u8, text: []const u8) void {
    var buffer: [256]u8 = undefined;
    const says = exception_text.message(&buffer, .{ .kind = .constructor, .interface_name = interface_name, .member_name = "" }, text);
    if (context) |realm| conv.throwTypeErrorFromContext(isolate, realm, says) else conv.throwTypeError(isolate, says);
}

/// The [[Call]] and the [[Construct]] of an interface object without a constructor: a TypeError in its own realm.
pub fn notConstructible(info: *const v8.FunctionCallbackInfo, interface_name: []const u8) void {
    // Owned handle; the null branch has none to release.
    const function_ctx = info.getFunctionCreationContext();
    defer if (function_ctx) |context| v8.v8_Context_Dispose(context);
    refuseConstruction(info.getIsolate(), function_ctx, interface_name, illegal_constructor);
}

/// An interface object's [[Construct]] (and [[Call]], which throws): the
/// generic constructorCallback's steps, for the interface `self` describes.
pub fn construct(info: *const v8.FunctionCallbackInfo, self: *const Constructor) void {
    debug.print("[V8_CONSTRUCTOR] constructorCallback called for: {s}\n", .{self.interface_name});
    // A DOM algorithm on the agent's stack until it returns into script
    // (dom_algorithm.zig; refcount design 9, risk 4).
    const algorithm = dom_algorithm.enter(info.getIsolate());
    defer dom_algorithm.leaveToScript(algorithm);

    if (self.plain) if (constructPlainly(info, self, algorithm)) return;
    if (self.html_constructor) if (constructKnownElement(info, self, algorithm)) return;

    // Always-on stderr debug for Worker and MutationObserver constructor to trace issues
    if (self.traces_construction) {
        log.debug("[CTOR_CALLBACK] {s} constructorCallback ENTRY\n", .{self.interface_name});
    }

    const isolate = info.getIsolate();

    // CRITICAL: Check if this is a constructor call (called with 'new')
    // If called as a function (without 'new'), 'this' may be the global object
    // which has 0 internal fields, causing "Internal field out of bounds" crash.
    if (!info.isConstructCall()) {
        // Owned handle; the null branch has none to release.
        const function_ctx = info.getFunctionCreationContext();
        defer if (function_ctx) |context| v8.v8_Context_Dispose(context);
        return refuseConstruction(isolate, function_ctx, self.interface_name, without_new);
    }

    // Get V8 contexts:
    // - current_context: The caller's context (for argument parsing)
    // - constructor_context: The constructor's creation context (for object realm)
    //
    // Per WebIDL §3.7.2 [[Construct]]: "Let realm be F's relevant realm"
    // Objects created by constructors belong to the constructor's realm, not the caller's realm.
    const current_context = v8.v8_Isolate_GetCurrentContext(isolate) orelse {
        conv.throwError(isolate, "No current V8 context");
        return;
    };
    // Released unless converting a constructor argument makes the engine
    // keep the context (`new MutationObserver(callback)`) - the same
    // allowlist gate as MethodCallback's.
    defer if (!self.params_retain_context) v8.v8_Context_Dispose(current_context);

    // Implementation of GetFunctionRealm algorithm for constructor realm
    // This ensures we correctly handle cross-realm construction, bound functions, and proxies.
    // Using the constructor function's realm (F.[[Realm]]) per WebIDL spec.
    // The constructor is the callee: its realm is the current context V8
    // entered for the call (v8_FunctionCallbackInfo_GetFunctionCreationContext).
    // A construct call's target is the FunctionTemplateInfo, so the callee
    // function itself was never read here (V8 >= 14 keeps it private).
    // Owned in both branches, and released: `ctx_mgr.getOrCreateWithIsolate`
    // keeps its own copy of the handle when it creates an entry, so the
    // caller's is always the caller's. (Before it did, this leaked one
    // Global<Context> per constructor call - each one keeping its page's
    // whole native context alive.)
    const constructor_v8_context = info.getFunctionCreationContext();
    defer if (constructor_v8_context) |c| v8.v8_Context_Dispose(c);
    const constructor_context = constructor_v8_context orelse current_context;

    // Get or create isolate allocator (falls back to agent/Browser heap on cold init)
    const isolate_alloc = @import("isolate_allocator.zig");
    const allocator = isolate_alloc.getOrInitAgentAllocator(isolate) catch {
        conv.throwError(isolate, "Failed to get isolate allocator");
        return;
    };

    // Get or create runtime context from the CONSTRUCTOR'S context (not caller's)
    // This ensures the realm in ctx matches the constructor's realm
    const ctx_mgr = @import("context_manager.zig");
    const ctx = ctx_mgr.getOrCreateWithIsolate(constructor_context, isolate, allocator) catch {
        conv.throwError(isolate, "Failed to get runtime context");
        return;
    };
    // A constructor of an isolated world (protocol_worlds.zig): the object it
    // makes is the page's - its relevant realm the world realm's main realm,
    // as Blink's isolated world shares the frame's ExecutionContext - and the
    // receiver is its wrapper in the WORLD, kept by the world realm's cache.
    // Two loads decide it for a Browser that has made no world.
    const in_world = protocol_worlds.realmMayHaveWorlds(ctx) and protocol_worlds.worldOf(ctx) != 0;
    const instance_realm = if (in_world) protocol_worlds.mainRealmOf(ctx) else ctx;

    // Get 'this' object (the newly created instance). Owned, like
    // every getThis(), until the wrapper cache takes it: from a
    // successful `cache.set` below the cache owns this box - it keeps it
    // as its record's Global (a realm's global) or disposes it once its
    // own reference holds the receiver (every other object: its record's
    // traced reference, a node's slot) - so disposing it then is a double
    // free. Every other exit releases it here: a conversion that
    // threw, an impl that failed, an instance that already had a
    // wrapper, no cache, a failed set. Those exits used to keep it,
    // one Global<Object> per failed `new X()` of any interface (Codex
    // row 14 Q16; tests/v8/constructor_error_receiver_test.zig).
    const this_obj = info.getThis();
    var receiver_taken = false;
    defer if (!receiver_taken) v8.v8_Object_Dispose(this_obj);

    // HTML 3.2.3 "HTML element constructors" [html_constructor]: with
    // the agent's host hook, the construction is HTML's - the element
    // a custom element class's super() gets, new or upgrading.
    if (self.html_constructor) {
        // Custom elements are the main world's: an isolated world has no
        // custom element registry, so an HTML element constructor there is
        // an illegal constructor - Blink's V8HTMLConstructor::HtmlConstructor
        // throws it for a non-main world (third_party/blink/renderer/
        // bindings/core/v8/v8_html_constructor.cc; customElements is null in
        // a Chrome extension's content script).
        if (in_world) {
            self.throwIllegal(isolate, constructor_context);
            return;
        }
        if (protocol_agents.htmlConstructorHookOf(isolate)) |hook| {
            // It binds or releases the receiver itself.
            receiver_taken = true;
            constructHTMLElement(self, info, hook, this_obj, isolate, current_context, constructor_context, ctx);
            return;
        }
    }

    // WebIDL 3.8 "internally create a new object implementing the interface"
    // steps 3.2-3.3: the receiver has NewTarget's `prototype`, or - that being
    // no object - gets the interface prototype object of
    // GetFunctionRealm(NewTarget).
    if (!interface.settleReceiverPrototype(info, this_obj, isolate, current_context, self.interface_name)) return;

    // Call the interface's constructor with arguments parsed at comptime
    // Note: Arguments are parsed from current_context (caller's values), but
    // the runtime ctx uses constructor_context (constructor's realm)
    if (self.traces_construction) {
        log.debug("[CTOR_CALLBACK] {s} calling callConstructorWithArgs\n", .{self.interface_name});
    }
    var frame: CallFrame = .borrowing(info, current_context, constructor_context);
    // The steps may bind the receiver to their instance themselves
    // (`Construction.bindOf`).
    var construction: Construction = .{
        .info = info,
        .constructor = self,
        .isolate = isolate,
        .receiver = this_obj,
        .receiver_taken = &receiver_taken,
        .constructor_context = constructor_context,
        .realm = ctx,
        .instance_realm = instance_realm,
        .in_world = in_world,
        .queue = algorithm.queue,
        .frame = if (algorithm.storage) |storage| storage.call_roots.frames else 0,
    };
    const outer = if (algorithm.storage) |storage| storage.construction else null;
    if (algorithm.storage) |storage| storage.construction = &construction;
    const made = self.construct(info, allocator, instance_realm, &frame);
    if (algorithm.storage) |storage| storage.construction = outer;
    const instance = made catch |err| {
        // ExceptionPending means an exception was already rethrown during conversion
        // (e.g., from toString() throwing) - don't throw a second error
        if (self.traces_construction) {
            log.debug("[CTOR_CALLBACK] {s} callConstructorWithArgs FAILED: {s}\n", .{ self.interface_name, @errorName(err) });
        }
        if (err == conv.ConversionError.ExceptionPending) {
            return;
        }
        return throwFailure(info, self, isolate, current_context, err);
    };
    construction.end(instance, current_context);
}

/// The constructor failed with `err`: the exception WebIDL has for it, in the constructor's realm.
fn throwFailure(info: *const v8.FunctionCallbackInfo, self: *const Constructor, isolate: *v8.Isolate, current_context: *v8.Context, err: anyerror) void {
    // Use throwWebIDLError which properly creates DOMException for WebIDL errors
    // Owned: this returns a fresh Global<Context> per call, which nothing was
    // disposing - 2 leaked handles per DOM object created. Dispose the OWNED
    // one only; the `orelse` fallback is borrowed and freeing it would be a
    // double free.
    const function_ctx_owned = info.getFunctionCreationContext();
    defer if (function_ctx_owned) |c| v8.v8_Context_Dispose(c);
    conv.throwWebIDLErrorFromContextFor(isolate, function_ctx_owned orelse current_context, @errorName(err), self.member());
}

/// `construct` where the object V8 made is one the interface's constructor makes in a realm of the page's
/// (plain_object_wrap.zig, "A constructor's object"): its map says which. Its prototype is the interface prototype object
/// of that realm then, so there is none to settle (WebIDL 3.8 "internally create a new object implementing the interface",
/// steps 3.2-3.3), NewTarget is the interface object itself, and the call is the main world's. The arguments, the
/// constructor's own steps and the link are left. False, with nothing done, for any other call.
fn constructPlainly(info: *const v8.FunctionCallbackInfo, self: *const Constructor, algorithm: dom_algorithm.Frame) bool {
    const isolate = layout.isolateOf(info);
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
    const found = storage.constructors.find(self.vtable, layout.constructed(info) orelse return false) orelse return false;
    const realm = found.realm;
    const allocator = @import("isolate_allocator.zig").getOrInitAgentAllocator(isolate) catch return false;
    // V8 calls in the constructor's own context. The realm's handle of it, BORROWED, unless converting an argument may keep
    // the one it is given (`params_retain_context`): that conversion gets one of its own.
    const own: *v8.Context = @ptrCast(@alignCast(realm.engine_ctx orelse return false));
    var frame: CallFrame = .borrowing(info, own, own);
    if (self.params_retain_context) {
        frame.current = null;
        frame.owns_current = true;
        frame.retain_current = true;
    }
    defer frame.release();
    var receiver_taken = false;
    var construction: Construction = .{
        .info = info,
        .constructor = self,
        .isolate = isolate,
        // Made for the generic steps alone, when they are asked.
        .receiver = null,
        .receiver_taken = &receiver_taken,
        .constructor_context = own,
        .realm = realm,
        .instance_realm = realm,
        .in_world = false,
        .queue = algorithm.queue,
        .frame = storage.call_roots.frames,
        .plain = true,
    };
    defer if (construction.receiver) |receiver| if (!receiver_taken) v8.v8_Object_Dispose(receiver);
    const outer = storage.construction;
    storage.construction = &construction;
    const made = self.construct(info, allocator, realm, &frame);
    storage.construction = outer;
    const instance = made catch |err| {
        // ExceptionPending: the conversion rethrew one (a toString() that threw).
        if (err != conv.ConversionError.ExceptionPending) throwFailure(info, self, isolate, own, err);
        return true;
    };
    construction.end(instance, own);
    return true;
}

/// A construct call whose constructor steps are running: the receiver V8 made
/// for it (WebIDL 3.7.2 [[Construct]]'s O), and the instance that is to be it.
pub const Construction = struct {
    info: *const v8.FunctionCallbackInfo,
    constructor: *const Constructor,
    isolate: *v8.Isolate,
    /// The caller's Global until the wrapper cache takes it
    /// (`receiver_taken`), and the handle the cache answers from then on. Null
    /// while a plain construction has asked for none (`handle`).
    receiver: ?*v8.Object,
    receiver_taken: *bool,
    constructor_context: *v8.Context,
    /// The realm whose cache keeps the wrapper: the constructor's, an isolated
    /// world's included (`in_world`).
    realm: runtime.Context,
    /// The realm the instance is made in.
    instance_realm: runtime.Context,
    in_world: bool,
    queue: ?*runtime.gc.DeferredTeardown,
    /// The agent's binding frames, this call's the innermost
    /// (isolate_templates.CallRoots.frames): the steps run in it, and a call
    /// their script makes is a frame above.
    frame: u32,
    /// The receiver is an object the realm's prepared one says all about
    /// (`constructPlainly`).
    plain: bool = false,
    /// Whose wrapper the receiver is.
    bound: ?*runtime.Instance = null,

    /// `instance`, made by the constructor steps of the innermost construct
    /// call on the isolate's stack, is what the call returns: its receiver
    /// becomes the instance's wrapper now, not once the steps have returned
    /// (engine.bindConstructed). Nothing when `instance` is not that call's:
    /// an algorithm made it with no construct call, or with another
    /// interface's (a TransformStream's steps make its two streams). Whether
    /// the receiver is its wrapper now.
    pub fn bindOf(instance: *runtime.Instance) anyerror!bool {
        const isolate = v8.v8_Isolate_GetCurrent() orelse return false;
        const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
        const self = storage.construction orelse return false;
        if (self.bound != null or self.frame != storage.call_roots.frames) return false;
        if (instance.ctx != self.instance_realm) return false;
        if (!std.mem.eql(u8, instance.vtable.name, self.constructor.interface_name)) return false;
        try self.bind(instance);
        return true;
    }

    /// The constructor steps made `instance`: the receiver is its wrapper from
    /// here, if they did not bind it themselves, and the call returns it (V8
    /// does that by itself for a constructor).
    fn end(self: *Construction, instance: *runtime.Instance, current_context: *v8.Context) void {
        if (self.bound) |bound| {
            // The receiver is its wrapper already.
            invariant.assert(bound == instance, @src());
        } else if (!(self.bindPlainly(instance) catch |err| return self.failed(instance, current_context, err))) {
            // An instance its own construction already wrapped (a traced edge
            // made its wrapper): that wrapper, given NewTarget's prototype, is
            // the result - binding the receiver instead would replace it, and
            // every edge drawn on it with it (WrapperCache.set refuses). The
            // receiver is then bound to nothing, and released.
            if (interface.adoptExistingWrapperIn(self.info, self.handle(), instance, self.constructor_context, self.realm)) return;
            self.bind(instance) catch |err| return self.failed(instance, current_context, err);
        }
        if (self.constructor.gets_a_stack) @import("exception_stacks.zig").keep(self.info, instance);
    }

    /// A receiver that cannot be bound - no API object, which V8 never makes
    /// for an interface's constructor - or that the cache cannot take
    /// (OutOfMemory) reaches nothing: the construction fails, the instance,
    /// which nothing else ever wrapped, is freed, and the error is thrown.
    /// Returning `this` anyway left an instance nothing owned (Codex row 15
    /// Q22).
    fn failed(self: *Construction, instance: *runtime.Instance, current_context: *v8.Context, err: anyerror) void {
        instance.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(instance));
        throwFailure(self.info, self.constructor, self.isolate, current_context, err);
    }

    /// A handle of the receiver, the caller's as `receiver` says.
    fn handle(self: *Construction) *v8.Object {
        if (self.receiver == null) self.receiver = self.info.getThis();
        return self.receiver.?;
    }

    /// `bind` by what the realm's prepared object says, with no handle and
    /// nothing looked up (plain_object_wrap.takeReceiver). False, with nothing
    /// done, for what the generic steps link: a construction that is not
    /// plain, a realm that ended or moved its map while the conversions and the
    /// steps ran script, an object they wrapped or drew an edge from.
    fn bindPlainly(self: *Construction, instance: *runtime.Instance) error{OutOfMemory}!bool {
        if (!self.plain) return false;
        const plain_object_wrap = @import("plain_object_wrap.zig");
        const storage = isolate_templates.getTemplateStorage(self.isolate) orelse return false;
        const known = storage.constructors.find(self.constructor.vtable, @import("v8_layout.zig").constructed(self.info).?) orelse return false;
        if (known.realm != self.realm or known.cache.constructedWaits(instance)) return false;
        try plain_object_wrap.takeReceiver(self.isolate, self.info, known, instance);
        self.bound = instance;
        return true;
    }

    /// The receiver as `instance`'s wrapper, from which the wrapper cache owns
    /// the instance. On an error the receiver reaches nothing, and `instance`
    /// is still its maker's to free.
    fn bind(self: *Construction, instance: *runtime.Instance) anyerror!void {
        if (try self.bindPlainly(instance)) return;
        // The link: `this` reaches the instance through its anchor
        // (platform_anchor.zig; a node's is made when the cache takes it).
        const receiver = self.handle();
        const linked = if (self.in_world) interface.setInstanceInWorld(self.isolate, receiver, instance) else interface.setInstance(self.isolate, receiver, instance);
        if (!linked) return error.TypeError;
        if (self.constructor.install_conditional_unforgeables) |install| install(self.isolate, self.constructor_context, receiver);
        self.bound = instance;
        const cache: *WrapperCache = @ptrCast(@alignCast(self.realm.getV8WrapperCacheStorage() orelse return));
        // The instance was created by this call (WebIDL 3.7.2: the constructor
        // steps make a new object) and is first wrapped here - one a traced
        // edge wrapped while it was made never comes here: inside a callback
        // it is stamped with the agent's callback clock, so that its finalizer
        // may run at a binding's return into that callback's script
        // (finalizer_safe_point.zig, "Inside a callback"). The clock is past
        // the beginning of every callback on the stack and before that of any
        // to come, one the steps still invoke included.
        const stamp: u32 = if (self.queue) |queue| queue.freshStamp() else 0;
        // The receiver's box goes once the cache holds the wrapper - a node's
        // moves into its slot, any other platform object's into the cache's
        // record: what is read from here is the handle the cache answers,
        // which V8's own receiver keeps alive for the rest of this call. A set
        // that fails stored nothing.
        self.receiver = cache.setConstructed(instance, receiver, self.isolate, stamp) catch |err| {
            self.bound = null;
            unbindReceiver(receiver);
            // [wrap_tracking]: setInstance marked it wrapped; the receiver it
            // bound reaches it no more (lane flakes4, queue 85).
            cache.discardedBind(instance);
            return err;
        };
        self.receiver_taken.* = true;
        if (self.in_world) return;
        if (instance.vtable.kept_answer != null) if (@import("context_manager.zig").getEntry(self.constructor_context)) |entry| {
            @import("kept_answers.zig").keep(entry, self.isolate, self.constructor_context, instance, self.receiver.?);
        };
        if (self.constructor.plain) @import("plain_object_wrap.zig").learnConstructor(cache, instance, self.info, self.isolate);
        if (self.constructor.makes_nodes_directly) @import("plain_node_wrap.zig").learnConstructor(cache, instance, self.info, self.isolate);
    }
};

/// HTML 3.2.3 "HTML element constructors", the overridden constructor
/// steps of an [HTMLConstructor] interface, across the seam
/// (engine.HostHooks.htmlConstructor): steps 10-11 (the receiver's
/// prototype), step 1 here, the host's 2-8 (`resolve`) and 9, 12, 13 and
/// 15 (`finish`), back to back, and 14 and 16 here. Takes `this_obj`, V8's
/// receiver for NewTarget: it is bound to the element, or released - never
/// left registered for an element whose existing wrapper is the result.
///
/// Order - the adapter's, as the protocol leaves it: V8 adapter follows
/// Chrome's order (prototype read before the definition checks); the user,
/// 2026-11-21; Firefox = spec, Safari ships no customized built-ins. V8
/// performs Get(NewTarget, "prototype") when it makes an API function's
/// receiver (builtins-api.cc HandleApiCallHelper: ApiNatives::
/// InstantiateObject -> JSFunction::GetDerivedMap), before step 1, so a
/// throwing or side-effecting getter is seen before the TypeErrors of
/// steps 1-8, 12 and 13 (the spec has it after them: custom-elements/
/// HTMLElement-constructor-customized-builtins.html, Chrome 157 0/2,
/// Firefox 160 2/2). Blink's V8HTMLConstructor::HtmlConstructor
/// (third_party/blink/renderer/bindings/core/v8/v8_html_constructor.cc)
/// runs under the same V8 construct path and has the same order. The
/// class form that reads it in spec order - a derived class whose
/// [[Construct]] makes no receiver - is lane blk7's handoff
/// (tmp/plans/lane-blk7-handoff.md, "for the JSC/other adapters").
fn constructHTMLElement(
    self: *const Constructor,
    info: *const v8.FunctionCallbackInfo,
    hook: protocol_agents.HTMLConstructorHook,
    this_obj: *v8.Object,
    isolate: *v8.Isolate,
    current_context: *v8.Context,
    function_context: *v8.Context,
    realm: runtime.Context,
) void {
    var receiver_taken = false;
    defer if (!receiver_taken) v8.v8_Object_Dispose(this_obj);

    // The active function object: this interface's interface object.
    // A construct call's FunctionCallbackInfo names its target as the
    // FunctionTemplateInfo rather than the function (V8's
    // GetTargetFunctionTemplateInfo reads either), and V8 >= 14 gives no
    // read of it; the interface object is the template's instantiation in
    // the current context - the callee's, which V8 entered for the call.
    const active: ?*v8.Function = activeInterfaceObject(self, current_context);
    defer if (active) |f| v8.v8_Function_Dispose(f);

    // A construct call always has NewTarget.
    const new_target = info.getNewTarget() orelse {
        self.throwIllegal(isolate, function_context);
        return;
    };
    defer v8.v8_Value_Dispose(new_target);

    // 1. If NewTarget is equal to the active function object, then
    //    throw a TypeError.
    if (active) |function| {
        if (v8.v8_Value_StrictEquals(new_target, @ptrCast(function))) {
            self.throwIllegal(isolate, function_context);
            return;
        }
    }

    // 10-11. Let prototype be ? Get(NewTarget, "prototype"); if it is
    //        not an Object, the interface prototype object of
    //        GetFunctionRealm(NewTarget) whose interface is the active
    //        function's. V8 read it, once, when it made the receiver -
    //        before the host's steps (the hook's single-call contract).
    if (!interface.settleReceiverPrototype(info, this_obj, isolate, current_context, self.interface_name)) return;

    // 2-8: the host's `resolve`, then - with NewTarget's prototype read
    // already (steps 10-11 above) and no author script between them - 9,
    // or 12, 13 and 15: its `finish`. NewTarget BORROWED for the call.
    const resolution = hook.hooks.resolve(hook.host, realm, .{ .handle = .{ .ptr = @ptrCast(new_target) } }, self.interface_name) catch |err| {
        if (err == error.ExceptionPending) return;
        // TypeError (steps 5, 7.1 and 8.2): of the active function's
        // realm.
        conv.throwWebIDLErrorFromContextFor(isolate, function_context, @errorName(err), self.member());
        return;
    };
    const constructed = hook.hooks.finish(hook.host, realm, resolution, self.interface_name) catch |err| {
        if (err == error.ExceptionPending) return;
        // TypeError (step 13): of the active function's realm.
        conv.throwWebIDLErrorFromContextFor(isolate, function_context, @errorName(err), self.member());
        return;
    };
    switch (constructed) {
        // 9. A new element: wrapped in the receiver, whose prototype is
        //    NewTarget's (9.1). The construction's result is the
        //    receiver, as for any constructor - unless the element's
        //    creation already wrapped it (an edge traced to it made
        //    its wrapper): that wrapper is then the element's, and
        //    takes the receiver's prototype as an upgrade's does
        //    (steps 14 and 16 below). Binding the receiver would
        //    replace it, and every edge drawn on it with it (a
        //    template's content, PR-M1); WrapperCache.set refuses.
        .created => |element| {
            if (interface.adoptExistingWrapper(info, this_obj, element, function_context)) return;
            receiver_taken = bindConstructedElement(self, this_obj, element, isolate) catch |err| {
                // Not cached: the new element is this construction's
                // to free (nothing else ever wrapped it), and the
                // construction throws (Codex row 15 Q22).
                element.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(element));
                conv.throwWebIDLErrorFromContextFor(isolate, function_context, @errorName(err), self.member());
                return;
            };
        },
        .upgrading => |element| {
            // 14. Perform ? element.[[SetPrototypeOf]](prototype). An
            //     ordinary object's answers false rather than throwing
            //     (non-extensible): a normal completion, so nothing is
            //     thrown.
            // 16. Return element: its wrapper is the construction's
            //     result (V8 takes an API constructor's object return
            //     value). The receiver is discarded, bound to nothing.
            if (interface.adoptExistingWrapper(info, this_obj, element, function_context)) return;
            // Never wrapped: the receiver becomes its wrapper, with
            // the prototype already set (step 14) - and is the result
            // (step 16).
            receiver_taken = bindConstructedElement(self, this_obj, element, isolate) catch |err| {
                // Not cached: the upgrading element stays the
                // construction stack's; the construction throws.
                conv.throwWebIDLErrorFromContextFor(isolate, function_context, @errorName(err), self.member());
                return;
            };
        },
    }
}

/// HTML 3.2.3 "HTML element constructors" for the construct call that a custom
/// element's class makes with super(), when `engine.constructElement` runs the
/// class (GitHub #951): NewTarget is that class, and the active function object
/// is the interface object that its maker makes elements of, in the realm it is
/// constructed in. All else the steps look up, the one who constructs knows
/// (engine.ElementMaker), and the class's `prototype`, which V8 gave the
/// receiver (steps 10-11), is an object for good (engine.constructsPlainly).
/// False, with nothing done, for any other call.
fn constructKnownElement(info: *const v8.FunctionCallbackInfo, self: *const Constructor, algorithm: dom_algorithm.Frame) bool {
    const storage = algorithm.storage orelse return false;
    if (storage.element_construction) |known| if (constructElementOf(known, info, self)) return true;
    return constructAnotherElement(info, self, storage);
}

fn constructElementOf(known: *ElementConstruction, info: *const v8.FunctionCallbackInfo, self: *const Constructor) bool {
    // (A call without `new` has no NewTarget: V8's is undefined.)
    if (known.maker.interface != self.vtable or layout.constructed(info) == null or !layout.newTargetIs(info, known.function)) return false;
    // Step 1: NewTarget is no interface object, for a script wrote it.
    if (!layout.runsInContext(info, known.context)) return false;
    const isolate = layout.isolateOf(info);
    const table = plain_node_wrap.openedTable(isolate, known.realm, self.vtable) orelse return false;
    const element = switch (known.maker.make(known.maker) orelse return false) {
        // 9. A new element: the receiver is its wrapper, and the call's result.
        .created => |element| made: {
            const node = dom.node_base.ofState(element.state);
            if (!plain_node_wrap.takeReceiver(table, isolate, info, node, element)) invariant.fail(@src(), "something waits for the wrapper of an element that was just made");
            break :made element;
        },
        // 14 and 16. The element that is upgraded: the wrapper it has takes the
        // receiver's prototype, or the receiver is its first.
        .upgrading => |element| upgraded: {
            const node = dom.node_base.ofState(element.state);
            if (!node.wrapper.isEmpty()) {
                v8.v8_NodeWrapper_ReturnWithReceiversPrototype(info, @ptrCast(&node.wrapper));
            } else if (!plain_node_wrap.takeReceiver(table, isolate, info, node, element)) {
                // Something waits for its wrapper: the realm's cache sees to it.
                const receiver = info.getThis();
                const taken = bindConstructedElement(self, receiver, element, isolate) catch |err| {
                    v8.v8_Object_Dispose(receiver);
                    conv.throwWebIDLErrorFromContext(isolate, known.context, @errorName(err));
                    return true;
                };
                if (!taken) v8.v8_Object_Dispose(receiver);
            }
            break :upgraded element;
        },
    };
    known.given = element;
    known.generation = runtime.SlabAllocator.generationOf(element);
    protocol_agents.countReadPath(isolate, "known_element_constructions");
    return true;
}

/// The same for a construct call that a script's own `new` leads to (GitHub #963), or its `Reflect.construct`: the one who constructs is the
/// page, and what the steps look up the host knows from the last element of the class (engine.HTMLConstructorHooks.another). No handle is
/// made: NewTarget is compared where the call's frame has it.
fn constructAnotherElement(info: *const v8.FunctionCallbackInfo, self: *const Constructor, storage: *isolate_templates.IsolateTemplates) bool {
    if (layout.constructed(info) == null) return false;
    const record: *protocol_agents.AgentRecord = @ptrCast(@alignCast(storage.agent_record orelse return false));
    const another = (record.hooks.htmlConstructor orelse return false).another orelse return false;
    // V8 calls in the interface object's own realm, and the page's: an isolated world has no custom elements (`construct`).
    const entry = context_manager.callRealm(info) orelse return false;
    const realm = &entry.runtime_ctx;
    if (realm.world != engine.main_world) return false;
    const isolate = layout.isolateOf(info);
    const table = plain_node_wrap.openedTable(isolate, realm, self.vtable) orelse return false;
    var word: usize = undefined;
    const new_target: runtime.JSValue = .{ .handle = .{ .ptr = @ptrCast(layout.newTargetHandle(info, &word)) } };
    const element = another(record.host, realm, new_target, self.vtable) orelse return false;
    // 9. A new element: the receiver is its wrapper, and the call's result.
    if (!plain_node_wrap.takeReceiver(table, isolate, info, dom.node_base.ofState(element.state), element)) invariant.fail(@src(), "something waits for the wrapper of an element that was just made");
    protocol_agents.countReadPath(isolate, "known_element_constructions");
    return true;
}

/// This interface's interface object in `context`: its FunctionTemplate's
/// instantiation there (one per context, so identity holds). OWNED.
fn activeInterfaceObject(self: *const Constructor, context: *v8.Context) ?*v8.Function {
    const template = template_registry.getTemplate(self.interface_name) orelse return null;
    return v8.v8_FunctionTemplate_GetFunction(template, context);
}

/// The wrapper cache of `element`'s relevant realm.
fn elementWrapperCache(element: *runtime.Instance) ?*WrapperCache {
    const storage = element.ctx.getV8WrapperCacheStorage() orelse return null;
    return @ptrCast(@alignCast(storage));
}

/// Bind `element` to `receiver` - the object V8 made for NewTarget - as
/// the constructor path binds its instance: the link (an element's, its
/// NodeAnchor, is made as the cache takes the receiver), and the wrapper
/// cache's entry. Whether the cache took the receiver's handle.
fn bindConstructedElement(self: *const Constructor, receiver: *v8.Object, element: *runtime.Instance, isolate: *v8.Isolate) anyerror!bool {
    if (!interface.setInstance(isolate, receiver, element)) return false;
    if (self.install_conditional_unforgeables) |install| {
        const context: *v8.Context = @ptrCast(@alignCast(element.ctx.engine_ctx orelse return false));
        install(isolate, context, receiver);
    }
    const cache = elementWrapperCache(element) orelse return false;
    // The element's receiver moves into its slot (its box goes): the
    // caller reads `receiver` no more.
    _ = cache.set(element, receiver, isolate) catch |err| {
        // Not cached (OutOfMemory): the receiver must not reach the
        // element, which nothing owns through it (Codex row 15 Q22).
        log.warn("a constructed {s}'s wrapper was not cached: {s}", .{ self.interface_name, @errorName(err) });
        unbindReceiver(receiver);
        // [wrap_tracking]: setInstance marked it wrapped; the receiver it
        // bound reaches it no more (lane flakes4, queue 85).
        cache.discardedBind(element);
        return err;
    };
    return true;
}

/// Sever the link `setInstance` made on `receiver`, so a receiver the
/// wrapper cache did not take reaches no instance.
fn unbindReceiver(receiver: *v8.Object) void {
    @import("platform_anchor.zig").sever(receiver);
}

// ============================================================================
// Operations (WebIDL 3.7.6 "create an operation function")
// ============================================================================

/// What an operation's callback needs that is its own.
pub const Operation = struct {
    interface_name: []const u8,
    /// The operation's name as WebIDL spells it (the Zig name without its
    /// `call_` prefix), for the argument-count TypeError.
    operation_name: []const u8,
    /// Its return type is a promise: an exception rejects it (WebIDL 3.7.6;
    /// `rejectOnThrow`).
    returns_promise: bool,
    /// [CEReactions] on any function its dispatch can run
    /// (`interface.dispatchRunsCEReactions`): dispatched in a binding catch
    /// scope (catch_scope.zig).
    ce_reactions: bool,
    /// The binding runs WebIDL's security check on `this` (Location's
    /// members, and the promise-returning members whose SecurityError
    /// rejects; `V8Interface.bindingChecksReceiver`).
    checks_receiver: bool,
    /// An overloaded operation's dispatch (`V8Interface.forwardToOverload`
    /// over its set): true when it handled the call. Null for one overload.
    /// The @@iterator method that chose an overload is kept in `found`, for
    /// the call's conversion of that argument.
    forward_overload: ?*const fn (info: *const v8.FunctionCallbackInfo, found: *found_iterator.Found) bool,
    /// Whether converting an argument may make the engine keep the current
    /// context (`interface.typeRetainsContext`, an allowlist whose default
    /// is "retains"): then the binding does not release it.
    params_retain_context: bool,
    /// The interface is a [Global] one (Window): `this` resolves to a realm's
    /// Window.
    global_interface: bool,
    /// The operation's fewest required arguments (its `length`; 0: no check).
    required_arguments: usize,
    /// Whether `instance` implements the interface (`conv.implements`).
    implements: *const fn (instance: *const runtime.Instance) bool,
    /// The operation's own steps: its arguments converted, the impl called
    /// and its result converted (`V8Interface.callMethodWithArgs`). The
    /// result's handle, or null for undefined; `result_owned` says whether it
    /// is the binding's to release once set.
    invoke: *const fn (
        instance: *runtime.Instance,
        info: *const v8.FunctionCallbackInfo,
        allocator: std.mem.Allocator,
        isolate: *v8.Isolate,
        frame: *CallFrame,
        result_owned: *bool,
    ) anyerror!?*v8.Value,
    /// HTML's access report check for a CrossOriginProperties(Window)
    /// member (Chromium's make_report_coop_access): the property name the
    /// realm's report_window_access is told before the member's steps
    /// (protocol_realms.reportWindowAccess), or null for every other member.
    window_access: ?[]const u8 = null,

    /// What an exception of the operation names.
    fn member(self: *const Operation) exception_text.Member {
        return .{ .kind = .operation, .interface_name = self.interface_name, .member_name = self.operation_name };
    }
};

/// An operation function's steps (the generic MethodCallback's callback,
/// scoped and body), for the operation `self` describes.
pub fn operation(info: *const v8.FunctionCallbackInfo, self: *const Operation) void {
    // One isolate read for the call: each is a call across the FFI.
    const isolate = info.getIsolate();
    // A DOM algorithm on the agent's stack until it returns
    // into script (dom_algorithm.zig; refcount design 9, risk 4).
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    var call: OperationCall = .{ .info = info, .operation = self, .isolate = isolate };
    if (self.returns_promise) return rejectOnThrow(info, &call, OperationCall.scoped);
    call.scoped();
}

/// One call of an operation, as the data a catching run hands back to it.
const OperationCall = struct {
    info: *const v8.FunctionCallbackInfo,
    operation: *const Operation,
    isolate: *v8.Isolate,

    /// A [CEReactions] operation is dispatched in a binding catch
    /// scope (engine.withPendingExceptionSetAside).
    fn scoped(call: *OperationCall) void {
        if (!call.operation.ce_reactions) return operationBody(call.info, call.operation, call.isolate);
        var scope: CatchScope = undefined;
        scope.begin(call.isolate);
        defer scope.end();
        operationBody(call.info, call.operation, call.isolate);
    }
};

/// WebIDL 3.7.6, for an operation whose return type is a promise: its steps -
/// the brand check, argument conversion and the operation itself - run with
/// an exception handler, and an exception becomes a promise rejected with it.
/// `fetch(url, {referrerPolicy: "foo"})` threw where it must reject, and so
/// did every promise-returning API's failed conversion.
fn rejectOnThrow(info: *const v8.FunctionCallbackInfo, data: anytype, comptime steps: fn (@TypeOf(data)) void) void {
    const Thunk = struct {
        fn run(raw: ?*anyopaque) callconv(.c) void {
            steps(@ptrCast(@alignCast(raw.?)));
        }
    };
    const isolate = info.getIsolate();
    var thrown: ?*v8.Value = null;
    if (!v8.v8_RunCatching(isolate, Thunk.run, @ptrCast(data), &thrown)) return;
    const reason = thrown orelse return;
    defer v8.v8_Value_Dispose(reason);
    const context = v8.v8_Isolate_GetCurrentContext(isolate) orelse return;
    defer v8.v8_Context_Dispose(context);
    const resolver = v8.v8_PromiseResolver_New(context) orelse return;
    defer v8.v8_PromiseResolver_Dispose(resolver);
    _ = v8.v8_PromiseResolver_Reject(resolver, context, reason);
    const promise = v8.v8_PromiseResolver_GetPromise(resolver) orelse return;
    defer v8.v8_Promise_Dispose(promise);
    info.setReturnValue(@ptrCast(promise));
}

fn operationBody(info: *const v8.FunctionCallbackInfo, self: *const Operation, isolate: *v8.Isolate) void {
    // WebIDL operation 2.1.2.2 / HTML 7.2.1.1. Location's
    // Proxy needs an explicit check; promise-returning members
    // keep this inside rejectOnThrow. Cross-origin replace is
    // allowed by the same table that configures V8's checks.
    if (self.checks_receiver) {
        if (!@import("cross_origin.zig").receiverIsAccessible(info)) {
            if (v8.v8_Isolate_GetCurrentContext(isolate)) |current| {
                // Owned: a fresh Global<Context>, used only to pick the realm.
                defer v8.v8_Context_Dispose(current);
                conv.throwWebIDLErrorFromContextFor(isolate, current, "SecurityError", self.member());
            }
            return;
        }
    }
    // An overloaded operation is installed as its FIRST
    // overload; pick the one the arguments mean.
    var found: found_iterator.Found = .{};
    defer if (self.forward_overload != null) found.end(isolate);
    if (self.forward_overload) |forward| {
        if (forward(info, &found)) return;
    }

    // The call's contexts, made when a step asks for one (perf3 phase 1b):
    // the CURRENT context, where arguments convert (input comes from the
    // caller's realm), for a conversion that needs it; the function's
    // creation context - the METHOD's realm, where an error is thrown and an
    // object result is made (other.SomeInterface.prototype.method.call(obj)
    // must answer with `other`'s prototypes: WPT default-toJSON-cross-realm)
    // - for an error or such a result. An operation whose arguments are
    // Strings, Numbers, booleans or platform objects and whose result is a
    // string, a number, a boolean or null makes neither: two Globals per
    // call before.
    //
    // The current context is the conversion's to keep when converting one of
    // the arguments may make the engine keep it (a callback interface's
    // wrapper kept a context handle of its own until lane bind1; an unknown
    // type still may). `typeRetainsContext` is an
    // ALLOWLIST of provably inert types and answers "retains" for anything it
    // does not recognise. That direction matters: written as a blocklist,
    // this exact check released a context `setTimeout` still needed and
    // produced 10 crashes out of 12 files. See
    // tests/v8/retention_predicate_test.zig.
    var frame = CallFrame.init(info, self.params_retain_context);
    defer frame.release();

    // Get allocator
    const isolate_alloc = @import("isolate_allocator.zig");
    const allocator = isolate_alloc.getOrInitAgentAllocator(isolate) catch {
        conv.throwError(isolate, "Failed to get isolate allocator");
        return;
    };

    const instance = operationReceiver(self, info, isolate) orelse {
        // Throw TypeError from method's realm (function's creation context)
        // Per WebIDL spec: "Throw a TypeError using the function's realm."
        throwInFunctionRealm(&frame, .type_error, "Illegal invocation");
        return;
    };

    // WebIDL "create an operation function" step 2.4: "If O does
    // not implement the interface target, throw a TypeError."
    // Nothing above asks that of every receiver: the implicit-this
    // path hands back the realm's GLOBAL for a null `this` whatever
    // the interface (idlharness calls every operation as
    // `op.apply(null, args)`), and a wrapper names its instance
    // with no type beside it (its anchor's tag is the wrapper's kind,
    // not its interface: platform_anchor.zig). The impl
    // would then read another interface's
    // state as its own: `XMLHttpRequest.open` on the Window died on
    // `_internal.?`. The state ancestry is the brand check; an
    // instance whose vtable carries none implements nothing
    // (`conv.implements`: only a test's hand-made vtable lacks
    // one).
    if (!self.implements(instance)) {
        throwInFunctionRealm(&frame, .type_error, "Illegal invocation");
        return;
    }

    operationSteps(info, self, isolate, instance, &frame, allocator);
}

/// An operation's steps once its receiver is known to implement the
/// interface (WebIDL "create an operation function" step 2.4 passed): the
/// argument count (step 3), HTML's access report, the arguments' conversion
/// and the operation's own steps (`invoke`), the result set. Shared by the
/// generic body (`operationBody`) and the lean path (`leanOperation`).
fn operationSteps(
    info: *const v8.FunctionCallbackInfo,
    self: *const Operation,
    isolate: *v8.Isolate,
    instance: *runtime.Instance,
    frame: *CallFrame,
    allocator: std.mem.Allocator,
) void {
    // Step 3: too few arguments is a TypeError, in the
    // operation's realm, before any is converted.
    if (throwIfTooFewArguments(self, info, frame)) return;

    // HTML 7.1.3.3: the access is checked for a report before the steps.
    if (self.window_access) |property| @import("protocol_realms.zig").reportWindowAccess(instance, property);

    // Call the method with appropriate arguments
    // CROSS-REALM SUPPORT: the frame gives the method's realm for a result
    // object made there
    var result_owned = false;
    const result = self.invoke(instance, info, allocator, isolate, frame, &result_owned) catch |err| {
        // ExceptionPending means an exception was already rethrown during conversion
        if (err == conv.ConversionError.ExceptionPending) {
            return;
        }
        // Throw proper DOMException for WebIDL errors, its message the
        // impl's text for this operation (runtime.exception_text)
        if (frame.functionContext()) |realm| {
            interface.throwMemberErrorFor(isolate, realm, err, self.member());
        } else {
            conv.throwError(isolate, @errorName(err));
        }
        return;
    };

    // Convert and set return value. setReturnValue copies, so a
    // handle the conversion made or the impl handed over is
    // released here - kept, a promise or an object pinned its
    // whole page. A result set straight into the return slot
    // (`setDirectResult`) comes back as null.
    if (result) |v8_result| {
        info.setReturnValue(v8_result);
        if (result_owned) v8.v8_Global_Dispose(v8_result);
    }
    // If result is null, V8 will return undefined (correct for void methods)
}

/// The instance an operation's `this` is, or null when it is none - the
/// caller throws "Illegal invocation".
fn operationReceiver(self: *const Operation, info: *const v8.FunctionCallbackInfo, isolate: *v8.Isolate) ?*runtime.Instance {
    // A non-[Global] interface's receiver, read from `info` with no handle
    // (`receiverOf`, as the attribute getter reads it): a Global<Object>
    // per call before (perf3 phase 1b). A freed instance's poisoned pointer
    // is none, as `interface.getInstance` answered. Whether it implements
    // this interface is the caller's check (operationBody step 2.4).
    // A Window found there - `this` is a WindowProxy, whose field 0 names
    // the Window it reaches NOW - and any [Global] interface's receiver go
    // through THE Window-receiver rule (realm_global.receiverRealm): an
    // EventTarget member used contextually in a realm whose WindowProxy went
    // on acts on that realm's own Window (design 2.3, the ruling).
    if (!self.global_interface) {
        const receiver = receiverOf(info, isolate);
        if (receiver.instance) |found| {
            if (!isPoisoned(@intFromPtr(found))) {
                const instance: *runtime.Instance = @ptrCast(@alignCast(found));
                // A node is never a Window: no name compare for it (lane
                // qperf1, GitHub #551: 2% of a node method's call).
                if (receiver.is_node or !isWindowInstance(instance)) return instance;
            }
        }
    }
    // The current realm's own global, from its context (step 1 of the rule
    // below, with no handle: context_manager.currentGlobalObject, lane bind621).
    if (@import("context_manager.zig").currentGlobalObject(info)) |global| return global;
    const this_obj = info.getThis();
    defer v8.v8_Object_Dispose(this_obj);
    if (!self.global_interface) {
        // Non-[Global] interface: `this`'s instance, whose interface the
        // caller checks (operationBody step 2.4, the state ancestry).
        if (interface.getInstance(runtime.Instance, this_obj)) |inst| {
            if (!isWindowInstance(inst)) return inst;
        }
    }
    // A [Global] interface's receiver, a Window `this`, or a `this` with no
    // instance - the global V8 made a missing receiver in sloppy mode
    // (WebIDL 3.8: the operation's own global) - by the rule.
    return @ptrCast(@alignCast(windowOf(isolate, this_obj)));
}

/// WebIDL "create an operation function" step 3, the overload
/// resolution algorithm, for the argument count alone: an operation's
/// effective overload set has an entry for each number of arguments
/// it can be called with, and none below the fewest it requires, so
/// the algorithm throws a TypeError there - before any argument is
/// converted. (A missing required DOMString used to convert as "", so
/// `localStorage.getItem()` returned null instead of throwing.)
/// True when it threw.
fn throwIfTooFewArguments(self: *const Operation, info: *const v8.FunctionCallbackInfo, frame: *CallFrame) bool {
    const required = self.required_arguments;
    if (required == 0) return false;
    const given: usize = @intCast(@max(info.length(), 0));
    if (given >= required) return false;
    var buffer: [256]u8 = undefined;
    const message = std.fmt.bufPrint(&buffer, "Failed to execute '{s}' on '{s}': {d} argument{s} required, but only {d} present.", .{ self.operation_name, self.interface_name, required, if (required == 1) "" else "s", given }) catch "Not enough arguments";
    throwInFunctionRealm(frame, .type_error, message);
    return true;
}

// ============================================================================
// [Global] receivers
// ============================================================================

/// THE Window-receiver rule every Window member callback goes through -
/// accessors, operations, the indexed interceptor
/// (context_manager.windowIndexedPropertyGetter) and the lazy interface
/// objects (global_constructor_handler): realm_global.receiverRealm, whose
/// comment carries the rule, the probe and the KNOWN DEVIATION. `receiver`
/// is This() (BORROWED). The answer is the receiver realm's global object: a
/// Window, or a worker's or worklet's global scope for their own [Global]
/// members. Null: none - "Illegal invocation".
pub fn windowOf(isolate: *v8.Isolate, receiver: *v8.Object) ?*anyopaque {
    return @ptrCast(realm_global.globalOfReceiver(isolate, receiver, .member));
}

/// Whether `instance` is a Window - a realm's global platform object, which
/// script only ever reaches through a WindowProxy.
fn isWindowInstance(instance: *const runtime.Instance) bool {
    return std.mem.eql(u8, instance.vtable.name, "Window");
}

// ============================================================================
// Attribute getters (WebIDL 3.7.6 "the attribute getter")
// ============================================================================

/// The realm a getter's thrown error is made in. WebIDL: "throw a TypeError
/// using the function's realm" - the getter's creation context, or the
/// current one when V8 knows none. Only the throwing paths use it, and each
/// is a fresh Global<Context> the caller owns, so it is taken on the first
/// throw, not on every call: taken eagerly, the two were made and disposed per
/// `list.length` - a third of the binding's cost in a profile of
/// NodeList-static-length-getter-tampered-1.html (2026-10-01). Released on
/// every exit (the per-element context leak this once was: 1.00 per
/// createElement, one per `document` / `el.id` read).
pub const ErrorRealm = struct {
    info: *const v8.FunctionCallbackInfo,
    isolate: *v8.Isolate,
    /// The attribute that is read, for an exception to name.
    getter: *const Getter,
    owned: ?*v8.Context = null,

    pub fn get(self: *ErrorRealm) ?*v8.Context {
        if (self.owned == null) {
            self.owned = self.info.getFunctionCreationContext() orelse
                v8.v8_Isolate_GetCurrentContext(self.isolate);
        }
        return self.owned;
    }

    pub fn throwTypeError(self: *ErrorRealm, message: []const u8) void {
        if (self.get()) |realm| {
            conv.throwTypeErrorFromContext(self.isolate, realm, message);
        } else {
            conv.throwError(self.isolate, message);
        }
    }

    pub fn release(self: *ErrorRealm) void {
        if (self.owned) |c| v8.v8_Context_Dispose(c);
        self.owned = null;
    }
};

/// What an attribute's getter callback needs that is its own.
pub const Getter = struct {
    interface_name: []const u8,
    /// The impl function's name (`get_<attribute>`), for the debug trace.
    getter_name: []const u8,
    kind: Kind,
    /// WebIDL attribute getter 1.1.2.2 / HTML 7.2.1.1: Location's Proxy
    /// checks its platform target (`V8Interface.acceptsAnyReceiver`).
    checks_receiver: bool,
    /// Window's `window`, `self` and `frames`: answered on the getter's own
    /// global without its Window, before anything else (`answerWindowGetter`).
    answers_window: bool,
    /// A handle for `this` is used: a [Global] interface compares it with
    /// globals, and a [SameObject] attribute draws an edge from it.
    needs_this_handle: bool,
    /// [LegacyLenientThis]: a `this` that is no instance reads undefined.
    lenient_this: bool,
    /// The interface is a [Global] one (Window).
    global_interface: bool,
    /// Window's self, window and frames return `this`, the global proxy.
    returns_global_this: bool,
    /// Whether `instance` implements the interface (`conv.implements`).
    implements: *const fn (instance: *const runtime.Instance) bool,
    /// The attribute's own steps for an instance: call the impl's getter,
    /// convert its result and set it (`finishGetter`), or throw what it
    /// failed with (`getterFailed`).
    read: ?*const fn (info: *const v8.FunctionCallbackInfo, instance: *runtime.Instance, this_handle: ?*v8.Object, error_realm: *ErrorRealm) void,
    /// A constant's getter (no instance): sets its value.
    read_constant: ?*const fn (info: *const v8.FunctionCallbackInfo) void,
    /// HTML's access report check for a CrossOriginProperties(Window)
    /// member (Chromium's make_report_coop_access): the property name the
    /// realm's report_window_access is told before the member's steps
    /// (protocol_realms.reportWindowAccess), or null for every other member.
    window_access: ?[]const u8 = null,

    pub const Kind = enum {
        /// A constant: the getter takes no instance.
        constant,
        instance,
    };

    /// What an exception of the getter names.
    fn member(self: *const Getter) exception_text.Member {
        return .{ .kind = .getter, .interface_name = self.interface_name, .member_name = self.getter_name["get_".len..] };
    }
};

/// The getter function of an attribute whose type is a promise (WebIDL 3.7.6,
/// "attribute getter"): its steps - the security check, the receiver check
/// and the getter steps - run in a "try", and "if an exception E was thrown:
/// if attribute's type is a promise type, then return ! Call(%Promise.reject%,
/// %Promise%, «E»)" (`rejectOnThrow`, as an operation returning a promise
/// does). So `Object.getOwnPropertyDescriptor(ReadableStreamDefaultReader.
/// prototype, "closed").get.call({})` returns a rejected promise; Chrome,
/// Firefox and Safari all do (streams/idlharness.any.html and the other
/// idlharness files at wpt.fyi 2358bd4835). The attribute's callback picks
/// this function at comptime (interface.zig `PropertyGetterCallback`), so
/// `attributeGetter`, which every other getter runs, is unchanged. The DOM
/// algorithm brackets the whole call, the rejected promise's creation
/// included, as `operation`'s does; `attributeGetter`'s own bracket nests in
/// it (DeferredTeardown.enterAlgorithm counts depth, and only the outermost
/// exit runs what is owed).
pub fn promiseAttributeGetter(info: *const v8.FunctionCallbackInfo, self: *const Getter) void {
    const algorithm = dom_algorithm.enter(info.getIsolate());
    defer dom_algorithm.leaveToScript(algorithm);
    var call: GetterCall = .{ .info = info, .getter = self };
    rejectOnThrow(info, &call, GetterCall.steps);
}

/// One read of a promise-typed attribute, as the data a catching run hands
/// back to it.
const GetterCall = struct {
    info: *const v8.FunctionCallbackInfo,
    getter: *const Getter,

    fn steps(call: *GetterCall) void {
        attributeGetter(call.info, call.getter);
    }
};

/// An attribute getter function's steps (the generic
/// PropertyGetterCallback's callback), for the attribute `self` describes.
pub fn attributeGetter(info: *const v8.FunctionCallbackInfo, self: *const Getter) void {
    // Use compile-time debug logging to avoid runtime overhead
    // This is called on every property access, so must be zero-cost when disabled
    debug.print("[PropertyGetterCallback] Called for {s}.{s}\n", .{ self.interface_name, self.getter_name });
    // Window's window, self and frames on the getter's own global - nearly
    // every read of them - need no Window, no bracket and no handle (see
    // answerWindowGetter); any other receiver takes the steps below.
    if (self.answers_window and answerWindowGetter(info, self.window_access)) return;
    // One isolate read for the call: each is a call across the FFI.
    const isolate_inner = info.getIsolate();
    // A DOM algorithm on the agent's stack until it returns
    // into script (dom_algorithm.zig; refcount design 9, risk 4).
    const algorithm = dom_algorithm.enter(isolate_inner);
    defer dom_algorithm.leaveToScript(algorithm);

    var error_realm: ErrorRealm = .{ .info = info, .isolate = isolate_inner, .getter = self };
    defer error_realm.release();

    // WebIDL attribute getter 1.1.2.2 / HTML 7.2.1.1: a
    // Proxy's borrowed getter must check its platform target.
    if (self.checks_receiver) {
        if (!@import("cross_origin.zig").receiverIsAccessible(info)) {
            if (error_realm.get()) |realm| conv.throwWebIDLErrorFromContextFor(isolate_inner, realm, "SecurityError", self.member());
            return;
        }
    }

    switch (self.kind) {
        // Static getter (constants)
        .constant => {
            self.read_constant.?(info);
            return;
        },
        .instance => {},
    }

    // Instance getter - extract instance from 'this' and call.
    //
    // A handle for `this` only where one is used: a [Global]
    // interface compares it with globals and asks its
    // creation context, and a [SameObject] attribute draws an
    // edge from it. Every other getter reads the receiver's
    // instance from `info` (receiverOf), which
    // makes no handle: the Global, made and disposed per read,
    // was most of `list.length` in NodeList-static-length-
    // getter-tampered-[123].html (~6e7 reads each).
    //
    // Nor does a [Global] interface's where `this` is the current realm's own
    // global, read from its context (context_manager.currentGlobalObject, step 1
    // of the Window-receiver rule; lane bind621): nearly every read.
    const own_global: ?*runtime.Instance = if (self.global_interface) @import("context_manager.zig").currentGlobalObject(info) else null;
    const this_handle: ?*v8.Object = if (self.needs_this_handle and own_global == null) info.getThis() else null;
    defer if (this_handle) |held| v8.v8_Object_Dispose(held);

    // Check if this is a [LegacyLenientThis] attribute
    // Per WebIDL §4.3.10: these attributes do NOT throw TypeError on invalid this
    // Instead, getters return undefined
    const is_lenient_this = self.lenient_this;

    // For [Global] interfaces (like Window): THE Window-receiver rule
    // (windowOf, realm_global.receiverRealm). A null or undefined `this` is
    // the method's own global by then (V8 makes a missing receiver the
    // function's global proxy), another realm's WindowProxy acts on its
    // Window, and anything else throws a TypeError from the method's realm.
    const resolved_instance: ?*anyopaque = blk: {
        if (self.global_interface) {
            // THE Window-receiver rule (windowOf): the method's own global
            // (a missing receiver V8 made it), a realm's WindowProxy, or V8's
            // detached copy of one; anything else - Object.create(Window.
            // prototype), a plain object - is no Window, and throws below.
            if (own_global) |global| break :blk global;
            if (windowOf(isolate_inner, this_handle.?)) |window| break :blk window;
            // Fall through to throw TypeError
        } else {
            // Non-[Global] interface: use normal this handling
            //
            // We MUST verify that `this` is actually an instance of this interface
            // BEFORE using the internal field pointer. This is critical because in
            // sloppy mode, `getter.call(null)` coerces null to the global object (Window),
            // which HAS internal fields but is NOT an instance of this interface.
            // Without this check, we'd pass the Window's internal pointer to the getter,
            // causing InvalidStateError instead of the correct TypeError.
            //
            // Per WebIDL spec:
            // - For regular attributes: throw TypeError if `this` is not a valid instance
            // - For [LegacyLenientThis]: return undefined if `this` is not a valid instance

            // The brand check is the instance's state ancestry (`self.implements`
            // below): per instance, so it holds across realms, where each realm
            // has its own prototype objects, and whatever an object's prototype
            // says. Per WebIDL 3.7.6: "If O is not a platform object that
            // implements the interface, throw a TypeError". `this`'s instance is
            // read from `info` with no handle (`receiverOf`); a wrapper keeps
            // no WrapperTypeInfo beside it (lane v8up A0).
            if (receiverOf(info, isolate_inner).instance) |instance_ptr| break :blk instance_ptr;
            // [LegacyLenientThis] - return undefined instead of throwing
            if (is_lenient_this) {
                conv.setReturnUndefined(info);
                return;
            }
        }

        // [LegacyLenientThis] on a [Global] interface (Window's
        // onmouseenter, onmouseleave): `this` is no Window -
        // return undefined (WebIDL 3.7.6 step 1.2.1).
        if (is_lenient_this) {
            conv.setReturnUndefined(info);
            return;
        }

        // Throw TypeError from getter's realm (function's creation context)
        // Per WebIDL spec: "Throw a TypeError using the function's realm."
        error_realm.throwTypeError("Illegal invocation");

        return;
    };

    // Shouldn't happen - we either have a valid instance or returned above
    if (resolved_instance == null) {
        error_realm.throwTypeError("Illegal invocation");
        return;
    }

    // Safety check: detect use-after-free by checking for poison patterns
    // Common allocator poison values: 0xaaaa... (freed), 0xdead... (deleted)
    const ptr_as_int = @intFromPtr(resolved_instance.?);
    if (isPoisoned(ptr_as_int)) {
        // Instance was freed - return undefined to prevent crash
        conv.setReturnUndefined(info);
        return;
    }

    const instance: *runtime.Instance = @ptrCast(@alignCast(resolved_instance.?));

    if (!self.implements(instance)) {
        if (self.lenient_this) {
            conv.setReturnUndefined(info);
        } else {
            error_realm.throwTypeError("Illegal invocation");
        }
        return;
    }

    // Additional safety check: validate instance.ctx is not corrupted
    // This catches cases where the Instance struct was freed but V8 still holds a reference
    const ctx_as_int = @intFromPtr(instance.ctx);
    if (isPoisoned(ctx_as_int) or ctx_as_int == 0) {
        // Instance was freed - return undefined to prevent crash
        conv.setReturnUndefined(info);
        return;
    }

    // Deep validation: check if the allocator inside ContextData is valid
    // The ctx pointer may be valid, but the ContextData contents may be freed
    const allocator_vtable_int = @intFromPtr(instance.ctx.allocator.vtable);
    if (isPoisoned(allocator_vtable_int) or allocator_vtable_int == 0) {
        // ContextData was freed - return undefined to prevent crash
        conv.setReturnUndefined(info);
        return;
    }

    // SPECIAL HANDLING: Window.self and Window.window must return the V8 global object
    // Per HTML spec, these properties return the WindowProxy which IS the global object.
    // testharness.js relies on this: (function(global_scope){...})(self)
    // If we return a wrapped Window instance instead of the actual global, the
    // exposed functions won't be accessible as global variables.
    // HTML 7.1.3.3: the access is checked for a report before the steps
    // (DOMWindow::ReportCoopAccess in Chromium's generated getter).
    if (self.window_access) |property| @import("protocol_realms.zig").reportWindowAccess(instance, property);

    if (self.returns_global_this) {
        // Return info.This() - the actual receiver object
        // For a property access on the global, this is the global proxy
        // that JS uses for variable resolution
        // Owned, like every getThis(): the return value
        // is a copy, so the handle goes when this returns.
        // Kept, it leaked one handle to the global per
        // `window`/`self` read - and a handle to the
        // global pins its whole page.
        const global_this = info.getThis();
        defer v8.v8_Object_Dispose(global_this);
        info.setReturnValue(@ptrCast(global_this));
        return;
    }

    self.read.?(info, instance, this_handle, &error_realm);
}

const poison_pattern_aa: usize = 0xaaaaaaaaaaaaaaaa;
const poison_pattern_dead: usize = 0xdeaddeaddeaddead;

/// An address an allocator's poison fills in: freed (0xaaaa...) or deleted
/// (0xdead...) memory.
fn isPoisoned(address: usize) bool {
    return address == poison_pattern_aa or address == poison_pattern_dead or
        (address & 0xFFFF000000000000) == 0xaaaa000000000000;
}

/// A getter's failure: thrown in the getter's realm (`error_realm`).
pub fn getterFailed(info: *const v8.FunctionCallbackInfo, err: anyerror, error_realm: *ErrorRealm) void {
    const isolate_inner = info.getIsolate();
    // The error is the getter's realm's - a SecurityError
    // too (throwMemberError says why): the cross-origin
    // checks are V8's [cross_origin_objects]. Without them,
    // a SecurityError is made in the CALLER's (entered)
    // realm, as the impls' own checks needed. Each context
    // is a fresh Global, owned, used only to pick the realm.
    const entered_ctx = if (comptime engine_capabilities.cross_origin_objects == .unsupported)
        v8.v8_Isolate_GetEnteredOrMicrotaskContext(isolate_inner)
    else
        null;
    defer if (entered_ctx) |ctx| v8.v8_Context_Dispose(ctx);
    const getter_context = error_realm.get();
    const error_context = if (err == error.SecurityError)
        entered_ctx orelse getter_context
    else
        getter_context;
    if (error_context) |ctx| {
        conv.throwWebIDLErrorFromContextFor(isolate_inner, ctx, @errorName(err), error_realm.getter.member());
    } else {
        conv.throwError(isolate_inner, @errorName(err));
    }
}

const engine_capabilities = @import("protocol.zig").capabilities;

/// A [SameObject] attribute's edge from its owner's wrapper to the child's
/// (`linkSameObject`), drawn once the child's value is made, unless the
/// child's wrapper is tied to this owner already.
pub const SameObjectEdge = struct {
    /// The getter's call: `this`, the owner's wrapper, is read from it only
    /// when an edge has to be drawn or checked.
    info: *const v8.FunctionCallbackInfo,
    /// The owner, the platform object the getter read.
    owner: *runtime.Instance,
    prop_name: []const u8,
};

/// A getter's result: converted and set as the callback's return value, and
/// what the binding owns of it released - the steps every attribute whose
/// result is a `PayloadType` shares (`byte_string`: a [ByteString]
/// attribute). Instantiated per result type, not per attribute. `result`'s
/// string, when it is one the impl allocated, is freed with
/// `cleanup_allocator` - captured before the getter ran, as a collection the
/// conversion triggers may free the instance's context.
/// A JSValue result's V8 value for its getter (`finishGetter`), converted in
/// the current context. A value the impl kept (a stored or traced JSValue)
/// never reaches another world's script as that world's object
/// (protocol_worlds.acrossWorlds; Blink's WorldSafeV8Reference) - and a
/// FrozenArray attribute's array reaches it as one frozen array per world
/// (protocol_worlds.frozenArrayAcrossWorlds; Blink's FrozenArray, a JS array
/// per world). THE FAST PATH: a non-handle result, or an object of a Browser
/// with no isolated world - one branch, two loads, no lookup. A handle the
/// impl returned is the binding's, as every result's: converted, the
/// impl's goes now, the converted one is released as the result is.
///
/// A value the binding could not make - a platform object whose wrapper its
/// cache could not record, here or in this world - is the getter's error
/// (OutOfMemory), never undefined or null in its place (lane traceerr1,
/// ruling traceerr1-4); the handle the impl returned goes with it.
fn jsValueGetterResult(comptime frozen_array: bool, isolate: *v8.Isolate, value: runtime.JSValue, gate_realm: ?runtime.Context) conv.ConversionError!*v8.Value {
    const current_context = v8.v8_Isolate_GetCurrentContext(isolate) orelse return v8.v8_Undefined(isolate) orelse invariant.fail(@src(), "an isolate always has undefined");
    // Owned: v8_Isolate_GetCurrentContext allocates a Global per call.
    defer v8.v8_Context_Dispose(current_context);
    // Any other conversion failure answers undefined, as before.
    const v8_converted = conv.toV8Value(runtime.JSValue, isolate, current_context, value) catch |err| {
        if (conv.isValueNotMade(err)) return error.OutOfMemory;
        return v8.v8_Undefined(isolate) orelse invariant.fail(@src(), "an isolate always has undefined");
    };
    if (value == .handle) {
        if (gate_realm) |realm| if (protocol_worlds.realmMayHaveWorlds(realm)) {
            const across = if (comptime frozen_array)
                protocol_worlds.frozenArrayAcrossWorlds(isolate, v8_converted, current_context)
            else
                protocol_worlds.acrossWorlds(isolate, v8_converted, current_context);
            const converted = across catch |err| {
                v8.v8_Global_Dispose(v8_converted);
                return err;
            };
            if (converted) |made| {
                v8.v8_Global_Dispose(v8_converted);
                return made;
            }
        };
    }
    return v8_converted;
}

/// A fresh result whose wrap failed (lane leak2, queue 107; [ruling
/// leak2-5]): `instance` was made for this call by a member DECLARED to
/// return a new object - an operation marked [NewObject] (codegen's
/// `new_object_operations`), an attribute in codegen's fresh-results list
/// (`Meta.fresh_result_attributes`) - and the binding, its one recipient,
/// could not hand it to script: recording its wrapper ran out of memory
/// (ruling traceerr1-4), and the member throws. Nothing else would free it.
///
/// Freshness is declared, never inferred from the wrap state: a child its
/// owner keeps and script has not read yet is as unwrapped as a fresh
/// result. Even a declared one is left when something else may own it:
/// - a pending-activity keep taken before its wrap (an IndexedDB request's,
///   AbortSignal.timeout's): its keeper ends it, and the wrapper to come is
///   that keep's. The count is its own realm cache's, the canonical one
///   (WrapperCache.pendingActivityCount);
/// - no realm cache to ask, or one tearing down: nothing is known, so it
///   is kept;
/// - the rest is gc.releaseFreshResult's: a node, or an instance an engine
///   object reaches (what an owner keeps by a traced edge was wrapped to
///   draw it), is left.
/// What goes, goes as a successful wrap's result script dropped at once
/// would at the next collection (gc.releaseFreshResult says why that is
/// the bound).
pub fn releaseFailedFreshResult(instance: *runtime.Instance) void {
    const storage = instance.ctx.getV8WrapperCacheStorage() orelse return;
    const cache: *WrapperCache = @ptrCast(@alignCast(storage));
    if (cache.is_tearing_down) return;
    if (cache.pendingActivityCount(instance, runtime.SlabAllocator.generationOf(instance)) != 0) return;
    runtime.gc.releaseFreshResult(instance);
}

fn setNullResult(info: *const v8.FunctionCallbackInfo) void {
    protocol_agents.countReadPath(v8.v8_layout.isolateOf(info), "null_results");
    conv.setReturnNull(info);
}

pub fn finishGetter(
    comptime PayloadType: type,
    comptime byte_string: bool,
    info: *const v8.FunctionCallbackInfo,
    result: PayloadType,
    cleanup_allocator: std.mem.Allocator,
    same_object: ?SameObjectEdge,
    /// The realm of the object whose attribute this is: its Browser's
    /// isolated-world flag gates the conversion across worlds (two loads).
    gate_realm: ?runtime.Context,
    /// The attribute's IDL type is a FrozenArray<T> (codegen's
    /// `Meta.frozen_array_attributes`): another world reads it as a frozen
    /// array of its own (`jsValueGetterResult`).
    comptime frozen_array: bool,
    /// The attribute is in codegen's fresh-results list
    /// (`Meta.fresh_result_attributes`): its getter makes a new object per
    /// read, which a failed wrap leaves the binding's to free
    /// (`releaseFailedFreshResult`).
    comptime fresh: bool,
) void {
    defer freeGetterResult(PayloadType, result, cleanup_allocator);

    // A number or boolean goes straight into the return
    // slot: no Global to make and release per read (200,000
    // v8_Number_New for 200,000 `list.length` reads). The
    // value is the one the conversions below give: a WebIDL
    // integer type up to 32 bits as that integer, a 64-bit
    // one or a float as the double it converts to, a
    // boolean as itself (WebIDL 3.2.x, "converted to an
    // ECMAScript value").
    if (comptime interface.primitiveGetterResult(PayloadType)) {
        interface.setPrimitiveReturn(info, PayloadType, result);
        return;
    }

    // A string, an enumeration value or a null result goes straight into the
    // return slot as well: made in V8's callback scope, no Global to make and
    // release per read (perf3 phase 1b: `el.id` made one Global per read,
    // and its release took two process-wide locks). The values are the ones
    // the conversions below give (WebIDL 3.2.10/3.2.12 "converted to an
    // ECMAScript value": the String of the same code units; 3.2.24 an
    // enumeration value's String; null). A [SameObject] getter keeps the
    // path below: its edge needs the value.
    if (comptime !byte_string and directGetterResult(PayloadType)) {
        if (same_object == null) {
            setDirectResult(info, PayloadType, result);
            return;
        }
    }

    // No object, no list, no function: null, whatever the type is of, with no handle made of it and released again (a third of a read of
    // `el.onclick` and of `el.assignedSlot`). A null is nobody's child, so a [SameObject] one has no edge.
    if (comptime @typeInfo(PayloadType) == .optional) if (result == null) return setNullResult(info);

    // The isolate only here: a number, boolean or direct result above sets
    // its return value through `info` (one FFI call fewer per read).
    const isolate_inner = info.getIsolate();
    const v8_value = getterResultValue(PayloadType, byte_string, isolate_inner, result, gate_realm, frozen_array, fresh) orelse return;

    // [SameObject]: the owner hands out one child for its
    // whole life, and caches it as a bare pointer (the
    // generated `cached_<name>`). Nothing in script need
    // hold the child, so tie its wrapper to the owner's -
    // Blink traces the same edge - or a collection frees it
    // under the cache.
    if (same_object) |edge| linkSameObject(isolate_inner, edge, v8_value);

    info.setReturnValue(v8_value);
    releaseGetterResultValue(PayloadType, v8_value, result, cleanup_allocator);
}

/// Free what a getter's `result` holds that the impl allocated for it - a
/// string - once its V8 value is made (`finishGetter`, and the [Default]
/// toJSON steps, which read each attribute through its getter).
pub fn freeGetterResult(comptime PayloadType: type, result: PayloadType, cleanup_allocator: std.mem.Allocator) void {
    // For string types that allocate memory, free after V8 conversion.
    // IMPORTANT: Impls MUST use instance.ctx.allocator for returned strings,
    // not internal.allocator, so this cleanup uses the correct allocator.
    // Static strings (empty string "") have len=0 and won't be freed.
    // NOTE: We use cleanup_allocator captured before the getter call to avoid
    // use-after-free if V8 operations during conversion trigger GC.
    //
    // IMPORTANT: Getters that return internal references (not newly allocated)
    // MUST be updated to dupe the string first, or the cleanup will double-free.
    // NOTE: JSValue is NOT cleaned up here because getters typically return
    // internal state references (e.g., MessageEvent.data). Operations that
    // allocate new JSValue data (like structuredClone) are cleaned up in
    // callMethodWithArgs instead.
    // Check for both direct string types and optional string types (?DOMString, etc.)
    const is_optional_type = comptime @typeInfo(PayloadType) == .optional;
    const inner_type = comptime if (is_optional_type) @typeInfo(PayloadType).optional.child else PayloadType;
    const needs_cleanup = comptime (inner_type == runtime.USVString or inner_type == []const u8 or inner_type == runtime.DOMString);

    if (needs_cleanup) {
        // Re-validate allocator before cleanup - it could have been invalidated
        const cleanup_vtable_int = @intFromPtr(cleanup_allocator.vtable);
        const is_poisoned = (isPoisoned(cleanup_vtable_int) or cleanup_vtable_int == 0);
        if (!is_poisoned) {
            // Handle optional types - unwrap first using comptime branching
            if (comptime is_optional_type) {
                if (result) |val| {
                    if (inner_type == runtime.DOMString) {
                        var mutable = val;
                        mutable.deinit(cleanup_allocator);
                    } else if (inner_type == runtime.USVString or inner_type == []const u8) {
                        if (val.len > 0) {
                            cleanup_allocator.free(val);
                        }
                    }
                }
            } else {
                if (inner_type == runtime.DOMString) {
                    var mutable = result;
                    mutable.deinit(cleanup_allocator);
                } else if (inner_type == runtime.USVString or inner_type == []const u8) {
                    if (result.len > 0) {
                        cleanup_allocator.free(result);
                    }
                }
            }
        }
        // else: Allocator was freed during V8 operations - skip cleanup
        // This leaks memory but prevents crash. The memory will be
        // reclaimed when the context/isolate is disposed.
    }
}

/// A getter's `result` converted to the V8 value its attribute reads as, in
/// the current context - the conversion every attribute whose result is a
/// `PayloadType` shares (`finishGetter` once its fast paths are passed, and
/// the [Default] toJSON steps). Null when the conversion threw: the exception
/// is pending and nothing was made. What the caller owns of the value is
/// `releaseGetterResultValue`'s to release once it is set. `fresh`: the
/// attribute is a fresh-results one (`finishGetter`), so a platform object
/// whose wrap failed is the binding's to free (`releaseFailedFreshResult`).
pub fn getterResultValue(
    comptime PayloadType: type,
    comptime byte_string: bool,
    isolate_inner: *v8.Isolate,
    result: PayloadType,
    gate_realm: ?runtime.Context,
    comptime frozen_array: bool,
    comptime fresh: bool,
) ?*v8.Value {
    // Codegen lists only attributes whose getter returns a platform object
    // (fresh_results.zig checks it).
    comptime {
        if (fresh and !(PayloadType == *runtime.Instance or isRuntimeInstancePtr(PayloadType) or
            PayloadType == ?*runtime.Instance or isOptionalRuntimeInstancePtr(PayloadType)))
            @compileError("a fresh-results attribute's getter returns a platform object, not " ++ @typeName(PayloadType));
    }
    // Convert to V8 using comptime type dispatch
    const v8_value: *v8.Value = comptime_convert: {
        if (comptime byte_string) {
            break :comptime_convert conv.byteStringToV8(PayloadType, isolate_inner, result) catch
                (v8.v8_Undefined(isolate_inner) orelse invariant.fail(@src(), "an isolate always has undefined"));
        }
        // WebIDL primitive types
        // Handle all unsigned integer types (u8, u16, u32)
        if (PayloadType == u32 or PayloadType == runtime.UnsignedLong) {
            break :comptime_convert @ptrCast(conv.toV8UnsignedLong(isolate_inner, result));
        } else if (PayloadType == u16) {
            // WebIDL unsigned short (u16) - convert to u32 for V8
            break :comptime_convert @ptrCast(conv.toV8UnsignedLong(isolate_inner, @as(u32, result)));
        } else if (PayloadType == u8) {
            // WebIDL octet (u8) - convert to u32 for V8
            break :comptime_convert @ptrCast(conv.toV8UnsignedLong(isolate_inner, @as(u32, result)));
        } else if (PayloadType == i32 or PayloadType == runtime.Long) {
            break :comptime_convert @ptrCast(conv.toV8Long(isolate_inner, result));
        } else if (PayloadType == i16) {
            // WebIDL short (i16) - convert to i32 for V8
            break :comptime_convert @ptrCast(conv.toV8Long(isolate_inner, @as(i32, result)));
        } else if (PayloadType == i8) {
            // WebIDL byte (i8) - convert to i32 for V8
            break :comptime_convert @ptrCast(conv.toV8Long(isolate_inner, @as(i32, result)));
        } else if (PayloadType == u64 or PayloadType == runtime.UnsignedLongLong) {
            const val: f64 = @floatFromInt(result);
            break :comptime_convert @ptrCast(v8.v8_Number_New(isolate_inner, val));
        } else if (PayloadType == ?u64) {
            // Optional u64 - null or number
            if (result) |num| {
                const val: f64 = @floatFromInt(num);
                break :comptime_convert @ptrCast(v8.v8_Number_New(isolate_inner, val));
            } else {
                break :comptime_convert v8.v8_Null(isolate_inner) orelse invariant.fail(@src(), "an isolate always has null");
            }
        } else if (PayloadType == i64 or PayloadType == runtime.LongLong) {
            const val: f64 = @floatFromInt(result);
            break :comptime_convert @ptrCast(v8.v8_Number_New(isolate_inner, val));
        } else if (PayloadType == ?i64) {
            // Optional i64 - null or number
            if (result) |num| {
                const val: f64 = @floatFromInt(num);
                break :comptime_convert @ptrCast(v8.v8_Number_New(isolate_inner, val));
            } else {
                break :comptime_convert v8.v8_Null(isolate_inner) orelse invariant.fail(@src(), "an isolate always has null");
            }
        } else if (PayloadType == f64 or PayloadType == runtime.Double) {
            break :comptime_convert @ptrCast(v8.v8_Number_New(isolate_inner, result));
        } else if (PayloadType == f32 or PayloadType == runtime.Float) {
            break :comptime_convert @ptrCast(v8.v8_Number_New(isolate_inner, @floatCast(result)));
        } else if (PayloadType == bool or PayloadType == runtime.Boolean) {
            break :comptime_convert v8.v8_Boolean_New(isolate_inner, result) orelse invariant.fail(@src(), "an isolate always has true and false");
        } else if (PayloadType == runtime.DOMString) {
            break :comptime_convert @ptrCast(conv.toV8String(isolate_inner, result));
        } else if (PayloadType == ?runtime.DOMString) {
            // Optional DOMString - null or convert to string
            if (result) |str| {
                break :comptime_convert @ptrCast(conv.toV8String(isolate_inner, str));
            } else {
                break :comptime_convert v8.v8_Null(isolate_inner) orelse invariant.fail(@src(), "an isolate always has null");
            }
        } else if (PayloadType == runtime.USVString or PayloadType == []const u8) {
            // USVString is []const u8 - convert to V8 string
            if (conv.newStringFromWtf8(isolate_inner, result)) |str| {
                break :comptime_convert str;
            } else {
                break :comptime_convert v8.v8_Undefined(isolate_inner) orelse invariant.fail(@src(), "an isolate always has undefined");
            }
        } else if (@typeInfo(PayloadType) == .@"enum") {
            // WebIDL enum - convert to string using @tagName
            // This is a runtime conversion so we use a helper function
            break :comptime_convert @ptrCast(conv.enumToV8String(PayloadType, isolate_inner, result));
        } else if (PayloadType == *runtime.Instance or comptime isRuntimeInstancePtr(PayloadType)) {
            // Instance pointer - wrap with correct V8 prototype
            // This handles both *runtime.Instance directly and typedefs like WindowProxy
            // A wrap its cache could not record is the getter's exception,
            // never undefined handed to script (lane traceerr1, ruling
            // traceerr1-4). A fresh result is then the binding's to free
            // (lane leak2).
            if (existingNodeWrapper(result)) |wrapper| break :comptime_convert wrapper;
            break :comptime_convert @ptrCast(conv.instanceToV8Checked(isolate_inner, result) catch |err| {
                if (comptime fresh) releaseFailedFreshResult(result);
                conv.throwWebIDLError(isolate_inner, @errorName(err));
                return null;
            });
        } else if (PayloadType == ?*runtime.Instance or comptime isOptionalRuntimeInstancePtr(PayloadType)) {
            // Optional Instance pointer - null or wrap
            if (result) |inst| {
                // As the non-optional case (lanes traceerr1, leak2).
                if (existingNodeWrapper(inst)) |wrapper| break :comptime_convert wrapper;
                break :comptime_convert @ptrCast(conv.instanceToV8Checked(isolate_inner, inst) catch |err| {
                    if (comptime fresh) releaseFailedFreshResult(inst);
                    conv.throwWebIDLError(isolate_inner, @errorName(err));
                    return null;
                });
            } else {
                break :comptime_convert v8.v8_Null(isolate_inner) orelse invariant.fail(@src(), "an isolate always has null");
            }
        } else if (PayloadType == *const anyopaque) {
            // SAFETY: Cannot blindly cast *const anyopaque to V8 Value.
            // These are often Zig-side objects (like *runtime.Instance for
            // Promise returns) that need proper wrapping, not raw casting.
            // For now, return undefined to prevent crashes.
            // TODO: Implement proper Promise creation for [NewObject] methods
            break :comptime_convert v8.v8_Undefined(isolate_inner) orelse invariant.fail(@src(), "an isolate always has undefined");
        } else if (PayloadType == runtime.JSValue) {
            break :comptime_convert jsValueGetterResult(frozen_array, isolate_inner, result, gate_realm) catch |err| {
                if (err != conv.ConversionError.ExceptionPending) conv.throwWebIDLError(isolate_inner, @errorName(err));
                return null;
            };
        } else if (PayloadType == ?runtime.JSValue) {
            // A nullable any, object or FrozenArray: null, or the value as
            // a JSValue result is (`jsValueGetterResult`).
            const value = result orelse break :comptime_convert (v8.v8_Null(isolate_inner) orelse invariant.fail(@src(), "an isolate always has null"));
            break :comptime_convert jsValueGetterResult(frozen_array, isolate_inner, value, gate_realm) catch |err| {
                if (err != conv.ConversionError.ExceptionPending) conv.throwWebIDLError(isolate_inner, @errorName(err));
                return null;
            };
        } else if (comptime isOptionalCallbackType(PayloadType)) {
            // An optional callback function type (EventHandler is
            // ?EventHandlerNonNull): the value is BORROWED - the
            // holder's own Global (an event handler map's), which is
            // what setReturnValue reads. Null is JavaScript null.
            if (result) |function_value| {
                break :comptime_convert switch (function_value.function) {
                    .handle => |h| @ptrCast(@alignCast(h.ptr)),
                    else => v8.v8_Null(isolate_inner) orelse invariant.fail(@src(), "an isolate always has null"),
                };
            } else {
                break :comptime_convert v8.v8_Null(isolate_inner) orelse invariant.fail(@src(), "an isolate always has null");
            }
        } else {
            // For complex types (unions, optionals, etc.), use conv.toV8Value
            // which handles all types including optional unions like MessageEventSource
            const current_context = v8.v8_Isolate_GetCurrentContext(isolate_inner) orelse {
                break :comptime_convert v8.v8_Undefined(isolate_inner) orelse invariant.fail(@src(), "an isolate always has undefined");
            };
            // Owned: v8_Isolate_GetCurrentContext allocates a Global per call.
            defer v8.v8_Context_Dispose(current_context);
            const v8_converted = conv.toV8Value(PayloadType, isolate_inner, current_context, result) catch {
                break :comptime_convert v8.v8_Undefined(isolate_inner) orelse invariant.fail(@src(), "an isolate always has undefined");
            };
            break :comptime_convert v8_converted;
        }
    };
    return v8_value;
}

/// Release what the binding owns of `v8_value`, a getter's `result` as
/// `getterResultValue` made it, once it is set (as the return value, or as a
/// [Default] toJSON property).
pub fn releaseGetterResultValue(comptime PayloadType: type, v8_value: *v8.Value, result: PayloadType, cleanup_allocator: std.mem.Allocator) void {
    // setReturnValue reads the handle into a Local. A value the
    // conversion above made is ours: every number, boolean,
    // string and enum read leaked a Global - 200,000
    // `v8_Number_New`s for 200,000 `list.length` reads. So is
    // every JSValue result but an instance's wrapper: a handle
    // the impl returns is the binding's (engine.Owned.take),
    // and the other arms are made here.
    if (comptime interface.getterValueIsOwned(PayloadType)) {
        v8.v8_Global_Dispose(v8_value);
    } else if (comptime PayloadType == runtime.JSValue) {
        if (result != .instance) v8.v8_Global_Dispose(v8_value);
        // A string the impl made for the result is the
        // binding's too, as an operation's is
        // (callMethodWithArgs): xhr.response's text
        // leaked on every read. A string the impl keeps
        // goes out as a reference (`owned` false), which
        // this leaves alone.
        interface.freeOwnedString(cleanup_allocator, result);
    } else if (comptime PayloadType == ?runtime.JSValue) {
        if (result == null or result.? != .instance) v8.v8_Global_Dispose(v8_value);
        if (result) |value| interface.freeOwnedString(cleanup_allocator, value);
    } else if (comptime isUnionResult(PayloadType)) {
        // A union (CSSNumberish, LineAndPositionSetting, every
        // union attribute since lane bind1 batch B): its active
        // member's conversion, and so that member's ownership
        // as a result of its own type (conv.unionReturnIsOwned)
        // - a number or string made here, a JSValue the impl
        // handed over, are released; a wrapper is the cache's.
        // An owned string member is the binding's to free, as a
        // DOMString result's is.
        if (conv.unionReturnIsOwned(PayloadType, result)) v8.v8_Global_Dispose(v8_value);
        conv.freeReturnedUnion(PayloadType, cleanup_allocator, result);
    } else if (comptime @typeInfo(PayloadType) == .optional and isUnionResult(@typeInfo(PayloadType).optional.child)) {
        // A nullable union: null as below, a member as above.
        if (result) |member| {
            if (conv.unionReturnIsOwned(@typeInfo(PayloadType).optional.child, member)) v8.v8_Global_Dispose(v8_value);
            conv.freeReturnedUnion(@typeInfo(PayloadType).optional.child, cleanup_allocator, member);
        } else v8.v8_Global_Dispose(v8_value);
    } else if (comptime @typeInfo(PayloadType) == .optional) {
        // Any other optional: a null result's value is made
        // here, fresh - `v8.v8_Null(isolate_inner)` in the
        // instance and callback branches, `toV8Null` in
        // conv.toV8Value's optional branch, and the
        // wrapper's v8_Null news a Global per call - so it
        // is ours. A non-null one stays: it may be a
        // wrapper the cache owns or a stored callback. Kept,
        // every `event.target` read before dispatch, every
        // `messageEvent.source` of a WebSocket message,
        // leaked a Null Global.
        if (result == null) v8.v8_Global_Dispose(v8_value);
    }
}

/// Whether a getter result of type `T` is set straight into the return slot
/// by `setDirectResult` (perf3 phase 1b): a string, a nullable string, an
/// enumeration value. An allowlist; everything else converts as before.
pub fn directGetterResult(comptime T: type) bool {
    if (T == runtime.DOMString or T == ?runtime.DOMString) return true;
    if (T == []const u8 or T == ?[]const u8) return true;
    return @typeInfo(T) == .@"enum";
}

/// Whether an operation's result of type `T` (its error union unwrapped) is
/// set straight into the return slot (perf3 phase 1b): the getter's
/// allowlist, plus the numbers and booleans `convertReturnValue` makes a
/// Number or Boolean of - the same values (WebIDL 3.2.x: an integer type
/// converts to the Number of its value, a float to its double, a boolean to
/// itself), with no Global.
pub fn directOperationResult(comptime T: type) bool {
    if (directGetterResult(T)) return true;
    const numbers = [_]type{ bool, i16, i32, i64, u16, u32, u64, f32, f64 };
    inline for (numbers) |N| {
        if (T == N) return true;
    }
    return false;
}

/// Set `value` (a `directOperationResult` type) as the call's return value,
/// with no handle: a number or a boolean as setPrimitiveReturn writes it, null
/// as the root, a string by `setReturnWtf8`, an enumeration value as the
/// String of its IDL value.
pub fn setDirectResult(info: *const v8.FunctionCallbackInfo, comptime T: type, value: T) void {
    if (comptime @typeInfo(T) == .optional) {
        if (value) |present| {
            setDirectResult(info, @typeInfo(T).optional.child, present);
        } else {
            conv.setReturnNull(info);
        }
    } else if (comptime T == runtime.DOMString) {
        setReturnWtf8(info, value.asSlice());
    } else if (comptime T == []const u8) {
        setReturnWtf8(info, value);
    } else if (comptime @typeInfo(T) == .@"enum") {
        setReturnWtf8(info, conv.idlEnumValue(T, value));
    } else if (comptime interface.primitiveGetterResult(T) or T == i16 or T == u16) {
        interface.setPrimitiveReturn(info, T, value);
    } else {
        @compileError("setDirectResult: not a direct result type: " ++ @typeName(T));
    }
}

/// Set the String of the code units the WTF-8 `bytes` encode as the call's
/// return value (WebIDL 3.2.10: "the String value that represents the same
/// sequence of code units"). ASCII is made with NewFromOneByte (a copy, no
/// decode), well-formed UTF-8 by v8_wrapper.cpp's stringOfUtf8, both in V8's callback scope;
/// bytes with a surrogate code point keep `conv.newStringFromWtf8`'s two-byte
/// path and its Global, the one the result had before (rare: a lone
/// surrogate in a DOM string).
pub fn setReturnWtf8(info: *const v8.FunctionCallbackInfo, bytes: []const u8) void {
    returnText(info.getIsolate(), info, bytes);
}

/// `setReturnWtf8`, in the caller's own code as far as a text the agent keeps a String of (string_caches.zig).
pub fn returnText(isolate: *v8.Isolate, info: *const v8.FunctionCallbackInfo, bytes: []const u8) callconv(hot) void {
    if (!string_caches.returnKept(isolate, info, bytes)) returnOtherText(info, bytes);
}

/// `characters`, one byte each, as the call's result: a text where they are ASCII.
pub fn returnCharacters(isolate: *v8.Isolate, info: *const v8.FunctionCallbackInfo, characters: []const u8) void {
    if (allAscii(characters)) return returnText(isolate, info, characters);
    v8.FunctionCallbackInfo.v8_FunctionCallbackInfo_SetReturnString(info, characters.ptr, @intCast(characters.len), true);
}

/// The empty text, a longer one, or one the agent keeps no String of: a String is made, and kept for the next call that answers
/// with the text (`string_caches.keepResult`).
noinline fn returnOtherText(info: *const v8.FunctionCallbackInfo, bytes: []const u8) void {
    if (bytes.len == 0) return v8.v8_layout.returnEmptyString(info.getIsolate(), info);
    if (string_caches.returnLong(v8.v8_layout.isolateOf(info), info, bytes)) return;
    if (bytes.len > std.math.maxInt(c_int)) return conv.setReturnUndefined(info);
    makeReturnString(info, bytes);
    string_caches.keepResult(info, bytes);
}

fn makeReturnString(info: *const v8.FunctionCallbackInfo, bytes: []const u8) void {
    if (allAscii(bytes)) {
        v8.FunctionCallbackInfo.v8_FunctionCallbackInfo_SetReturnString(info, bytes.ptr, @intCast(bytes.len), true);
        return;
    }
    if (value_operations.hasSurrogateCodePoint(bytes)) {
        const isolate = info.getIsolate();
        const made = conv.newStringFromWtf8(isolate, bytes) orelse {
            conv.setReturnUndefined(info);
            return;
        };
        info.setReturnValue(made);
        v8.v8_Global_Dispose(made);
        return;
    }
    v8.FunctionCallbackInfo.v8_FunctionCallbackInfo_SetReturnString(info, bytes.ptr, @intCast(bytes.len), false);
}

/// `returnText` of an interceptor's call: the value of the named property is the text `bytes`, WTF-8.
pub inline fn returnPropertyText(isolate: *v8.Isolate, info: *const v8.PropertyCallbackInfo, bytes: []const u8) void {
    if (!string_caches.returnKeptProperty(isolate, info, bytes)) returnOtherPropertyText(isolate, info, bytes);
}

/// As `returnOtherText`.
noinline fn returnOtherPropertyText(isolate: *v8.Isolate, info: *const v8.PropertyCallbackInfo, bytes: []const u8) void {
    if (bytes.len == 0) return v8.v8_layout.returnEmptyPropertyString(isolate, info);
    if (string_caches.returnLongProperty(isolate, info, bytes)) return;
    if (bytes.len > std.math.maxInt(c_int)) return info.setUndefined();
    const ascii = allAscii(bytes);
    if (!ascii and value_operations.hasSurrogateCodePoint(bytes)) {
        const made = conv.newStringFromWtf8(isolate, bytes) orelse return info.setUndefined();
        info.setReturnValue(made);
        v8.v8_Global_Dispose(made);
    } else {
        v8.v8_PropertyCallbackInfo_SetReturnString(info, bytes.ptr, @intCast(bytes.len), ascii);
    }
    string_caches.keepPropertyResult(isolate, info, bytes);
}

/// Whether every byte of `bytes` is ASCII (below 0x80). A tag name, an id or a value of a style has fewer than sixteen:
/// the first and the last of them are read in one word each, over the same bytes where there are not so many. A longer
/// text is looked at sixty-four at a time, and its last sixteen by themselves.
pub fn allAscii(bytes: []const u8) bool {
    const n = bytes.len;
    if (n < 16) {
        const readInt = std.mem.readInt;
        if (n >= 8) return (readInt(u64, bytes[0..8], .little) | readInt(u64, bytes[n - 8 ..][0..8], .little)) & 0x8080_8080_8080_8080 == 0;
        if (n >= 4) return (readInt(u32, bytes[0..4], .little) | readInt(u32, bytes[n - 4 ..][0..4], .little)) & 0x8080_8080 == 0;
        return n == 0 or (bytes[0] | bytes[n / 2] | bytes[n - 1]) & 0x80 == 0;
    }
    const Lanes = @Vector(16, u8);
    // A machine tells in one step whether a lane is not below this one, and in several what all of them are together.
    const high: Lanes = @splat(0x80);
    var rest = bytes;
    while (rest.len > 64) : (rest = rest[64..]) {
        const one: Lanes = rest[0..16].*;
        const two: Lanes = rest[16..32].*;
        const three: Lanes = rest[32..48].*;
        const four: Lanes = rest[48..64].*;
        if (@reduce(.Or, (one | two | three | four) >= high)) return false;
    }
    while (rest.len > 16) : (rest = rest[16..]) if (@reduce(.Or, @as(Lanes, rest[0..16].*) >= high)) return false;
    return !@reduce(.Or, @as(Lanes, bytes[n - 16 ..][0..16].*) >= high);
}

test allAscii {
    var bytes: [160]u8 = @splat(0x7f);
    for (0..bytes.len + 1) |n| {
        try std.testing.expect(allAscii(bytes[0..n]));
        // What stands behind it has no say.
        if (n < bytes.len) {
            bytes[n] = 0x80;
            try std.testing.expect(allAscii(bytes[0..n]));
            bytes[n] = 0x7f;
        }
        for (0..n) |i| {
            bytes[i] = 0x80;
            try std.testing.expect(!allAscii(bytes[0..n]));
            bytes[i] = 0x7f;
        }
    }
}

/// Tie the wrapper of a [SameObject] child to its owner's wrapper - the
/// edge Blink traces - under a key made once per attribute for the isolate
/// (GitHub #673). A platform object has one wrapper per world whatever realm
/// reads it, so the owner's wrapper names one child's; the rare child of an
/// ended realm, wrapped in each live realm that reads it, is kept per realm
/// in the edge's value (v8_wrapper.cpp drawOwnerEdge).
///
/// And the edge back (v8_Object_LinkSameObject draws both). A [SameObject]
/// child - classList, dataset, attributes, style - reads and writes through
/// its owner, and script can keep the child and drop the owner; the owner
/// must then live as long as the child (Blink traces the child to its
/// element; WebKit forwards the child's refcount to it). A JS-heap edge, not
/// a Global, so the pair still collects as a unit. Without it,
/// `el.attributes` kept past `el` read a freed element.
///
/// Each edge is drawn once per wrapper pair: a read that finds it in place
/// writes nothing, and the attribute's keys are made at the isolate's first
/// link of it (GitHub #620: every read formatted both keys, looked them up
/// and set both properties again, about 5,000 instructions of a
/// `controller.signal` read).
///
/// `owner_instance` is the owner's platform object: the record of the child's
/// wrapper remembers it once both edges are in place, so that the next read by
/// that owner draws and checks nothing (`linkSameObject`).
pub fn recordSameObjectEdge(isolate: *v8.Isolate, owner: *v8.Object, owner_instance: *const runtime.Instance, prop_name: []const u8, child: *v8.Value) void {
    v8.v8_Object_LinkSameObject(isolate, owner, owner_instance, prop_name.ptr, prop_name.len, child);
}

/// A [SameObject] attribute's read ties the child it made, `child`, to the
/// owner it read (`edge`): nothing when the child's wrapper is tied to that
/// owner already - its record names it (v8_Value_SameObjectLinkedTo;
/// CraneWrapperCell::same_object_owner in v8_wrapper.cpp says why a match can
/// only name the linked owner) - else `recordSameObjectEdge`, through a
/// handle for `this` made for it alone. Lane lean1, GitHub #621: after GitHub
/// #620 the edges were drawn once per wrapper pair, but every read still
/// checked both directions (two GetPrivate lookups), read the realm's id and
/// hashed the keys, and made `this` a Global - about 1,500 instructions of a
/// `controller.signal` or `el.classList` read on Linux. A node child (a
/// MutationRecord's target) has no record to remember an owner, and
/// a child several owners share (IDBIndex.objectStore) remembers the last:
/// those reads run the full check, as before. The Debug read-path counter
/// `same_object_links` counts each check run.
pub fn linkSameObject(isolate: *v8.Isolate, edge: SameObjectEdge, child: *v8.Value) void {
    if (v8.v8_Value_SameObjectLinkedTo(isolate, child, edge.owner)) return;
    protocol_agents.countReadPath(isolate, "same_object_links");
    const owner = edge.info.getThis();
    defer v8.v8_Object_Dispose(owner);
    recordSameObjectEdge(isolate, owner, edge.owner, edge.prop_name, child);
}

/// HTML: "The window, frames, and self getter steps are to return this's
/// relevant realm.[[GlobalEnv]].[[GlobalThisValue]]" - the WindowProxy,
/// which the getter's own realm answers without its Window: when `this` is
/// that realm's global, its global this value is the context's global
/// proxy. A removed frame's realm ends
/// (engine.WindowRealmEnd.navigable_destroyed) with its global still
/// attached but its Window freed, so looking the Window up made `w.window`
/// throw where `w.self` answered (self-et-al.window.js). Answers false for
/// any other `this`, which the generic path brand-checks.
///
/// Nearly every read of the three is this case, so it runs first in
/// attributeGetter, before the DOM-algorithm bracket and the error realm: it
/// runs no DOM algorithm and throws nothing, and it makes no handle - the
/// check and the return value are v8_FunctionCallbackInfo_ReturnThisIfCurrentGlobal's,
/// on Locals, which answers the context's id. It used to make three Globals
/// per read (the current context, its global, `this`), with the bracket and
/// the error realm around them; once `self` and `frames` were accessors too
/// (HTML's [Replaceable] attributes, lane maj5), `self === window` took twice
/// as long (perf_bench window.self-read 2.0x) - Blink's generated getters
/// make no persistent handle either. HTML 7.1.3.3's access report check is
/// unchanged: for the Window the method's realm was registered with (never
/// field 0 of its global, which a reused WindowProxy points at the next
/// realm's Window), only while the Browser monitors access
/// (reportWindowAccess's own first test: Chromium's DOMWindow::ReportCoopAccess
/// early return), and inside the bracket, as before.
pub fn answerWindowGetter(info: *const v8.FunctionCallbackInfo, window_access: ?[]const u8) bool {
    const context_id = v8.FunctionCallbackInfo.v8_FunctionCallbackInfo_ReturnThisIfCurrentGlobal(info);
    if (context_id == 0) return false;
    const property = window_access orelse return true;
    const isolate = info.getIsolate();
    const window = @import("context_manager.zig").getWindowForContextId(isolate, context_id) orelse return true;
    const protocol_realms = @import("protocol_realms.zig");
    if (!protocol_realms.windowAccessMonitored(window)) return true;
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    protocol_realms.reportWindowAccess(window, property);
    return true;
}

// ============================================================================
// Type predicates the shared steps branch on (none depends on an interface)
// ============================================================================

pub fn isRuntimeInstancePtr(comptime T: type) bool {
    const type_info = @typeInfo(T);
    if (type_info != .pointer) return false;
    // Check if it's a pointer to runtime.Instance by comparing child type
    return type_info.pointer.child == runtime.Instance;
}

pub fn isOptionalRuntimeInstancePtr(comptime T: type) bool {
    const type_info = @typeInfo(T);
    if (type_info != .optional) return false;
    const child_info = @typeInfo(type_info.optional.child);
    if (child_info != .pointer) return false;
    return child_info.pointer.child == runtime.Instance;
}

/// A tagged union result other than DOMString and JSValue (whose own arms
/// the binding knows).
pub fn isUnionResult(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .@"union" or info.@"union".tag_type == null) return false;
    return T != runtime.DOMString and T != runtime.JSValue;
}

pub fn isOptionalCallbackType(comptime T: type) bool {
    const type_info = @typeInfo(T);
    return type_info == .optional and type_info.optional.child == runtime.BorrowedCallbackFunction;
}

// ============================================================================
// Attribute setters (WebIDL 3.7.6 "the attribute setter")
// ============================================================================

/// What an attribute's setter callback needs that is its own.
pub const Setter = struct {
    interface_name: []const u8,
    /// The attribute's name, for what an exception says; "" for the attributes
    /// of the CSS properties, which one function sets.
    name: [:0]const u8,
    /// [CEReactions]: dispatched in a binding catch scope.
    ce_reactions: bool,
    /// Whether converting the value may make the engine keep the current
    /// context (`interface.typeRetainsContext`): then it is not released.
    value_retains_context: bool,
    /// WebIDL attribute setter 4.5.2: Location's setters (but href's) check
    /// their platform target before the value converts.
    checks_receiver: bool,
    /// [LegacyNullToEmptyString]: a null value converts as "".
    null_to_empty: bool,
    /// The conversion copies out of the value's handle
    /// (`interface.argHandleIsCopied`): released whatever happens.
    value_is_copied: bool,
    /// An `any` value, BORROWED by the setter (`interface.setterValueIsBorrowed`):
    /// never handed over to its conversion.
    value_is_borrowed: bool,
    /// A callback value, whose Global is the value itself
    /// (`v8_Global_DisposeCallbackValue`).
    value_is_callback: bool,
    /// [LegacyLenientThis]: a `this` that is no instance does nothing.
    lenient_this: bool,
    /// The interface is a [Global] one (Window).
    global_interface: bool,
    /// Whether `instance` implements the interface (`conv.implements`).
    implements: *const fn (instance: *const runtime.Instance) bool,
    /// The attribute's own steps for an instance: convert the value, call the
    /// impl's setter. What either failed with is thrown by the caller, once for
    /// all attributes (`setterFailed`). The value is read from
    /// `info` when its type converts without a handle, else taken from
    /// `value` (its Global, made then); the contexts come from `frame`. It
    /// sets `value_handed_over` when the conversion took the value's handle.
    write: *const fn (
        info: *const v8.FunctionCallbackInfo,
        instance: *runtime.Instance,
        frame: *CallFrame,
        value: *SetterValue,
        value_handed_over: *bool,
    ) anyerror!void,
    /// HTML's access report check for a CrossOriginProperties(Window)
    /// member (Chromium's make_report_coop_access): the property name the
    /// realm's report_window_access is told before the member's steps
    /// (protocol_realms.reportWindowAccess), or null for every other member.
    window_access: ?[]const u8 = null,

    /// What an exception of the setter names.
    fn member(self: *const Setter) ?exception_text.Member {
        return if (self.name.len == 0) null else .{ .kind = .setter, .interface_name = self.interface_name, .member_name = self.name };
    }
};

/// Throw what an attribute's setter failed with, `err`, in the setter's realm.
/// One that script threw is pending already, and stays as it is.
noinline fn setterFailed(frame: *CallFrame, self: *const Setter, err: anyerror) void {
    if (err == error.ExceptionPending) return;
    const realm = frame.functionContext() orelse return conv.throwError(frame.isolate, @errorName(err));
    interface.throwMemberErrorFor(frame.isolate, realm, err, self.member());
}

/// A setter's value, info[0], as a Global made only when its conversion
/// needs one (perf3 phase 1b): undefined when the argument is missing (WebIDL:
/// a missing argument is undefined), the empty string for a null under
/// [LegacyNullToEmptyString] (`interface.nullToEmptyString`). The setter
/// releases what was made (setterBody's defer).
pub const SetterValue = struct {
    info: *const v8.FunctionCallbackInfo,
    isolate: *v8.Isolate,
    null_to_empty: bool,
    handle: ?*v8.Value = null,

    pub fn get(self: *SetterValue) *v8.Value {
        if (self.handle) |made| return made;
        const raw = if (self.info.length() > 0) self.info.get(0) else v8.v8_Undefined(self.isolate) orelse invariant.fail(@src(), "an isolate always has undefined");
        const made = if (self.null_to_empty) interface.nullToEmptyString(self.isolate, raw) else raw;
        self.handle = made;
        return made;
    }
};

/// What `throwInFunctionRealm` throws.
pub const ThrownError = enum { type_error, webidl };

/// Throw a TypeError (`type_error`) or the WebIDL error named `message`
/// (`webidl`) in the function's realm - "throw a TypeError using the
/// function's realm" - from the call's frame; with no context at all, a plain
/// error, as the binding threw when V8 had none.
pub fn throwInFunctionRealm(frame: *CallFrame, kind: ThrownError, message: []const u8) void {
    const realm = frame.functionContext() orelse {
        conv.throwError(frame.isolate, message);
        return;
    };
    switch (kind) {
        .type_error => conv.throwTypeErrorFromContext(frame.isolate, realm, message),
        .webidl => conv.throwWebIDLErrorFromContext(frame.isolate, realm, message),
    }
}

/// A receiver's instance, and whether it is a node's.
const Receiver = struct { instance: ?*anyopaque, is_node: bool = false };

/// `this`'s instance, for a member of any interface but a [Global] one: what
/// the call's own words say (v8_layout.receiverWrapped) - a node's, by its
/// anchor's slot, or another platform object's, by its anchor's link - for
/// `this` a wrapper itself, which nearly every receiver is; else the C++ API's
/// read (`thisInstance`), which looks through a legacy platform object's proxy
/// and knows a realm's global. Null when `this` reaches none: a plain object, a
/// prototype, a wrapper whose object is gone. An isolated world's wrapper of a
/// node is bound as a platform object (platform_anchor.bindInWorld), so it is
/// one of the second kind and `is_node` is false of it.
///
/// Whether the instance implements the member's interface is the caller's
/// brand check, the instance's state ancestry (`conv.implements`): per WebIDL a
/// `this` that is not a platform object implementing the interface is a
/// TypeError, and an ancestry check per instance holds across realms. A
/// wrapper's tag says only what kind of wrapper it is (design 3.3).
///
/// It was one of two calls into v8_wrapper.cpp, 153 instructions of a node
/// member's own (lane bind621, GitHub #621).
pub inline fn receiverOf(info: *const v8.FunctionCallbackInfo, isolate: *v8.Isolate) Receiver {
    switch (v8.v8_layout.receiverWrapped(isolate, info)) {
        .node => |named| if (named) |slot| {
            if (node_wrappers.instanceOfSlot(@ptrCast(slot))) |instance| return .{ .instance = instance, .is_node = true };
        },
        .object => |link| if (link.instance()) |instance| return .{ .instance = instance },
        .none => {},
    }
    return .{ .instance = thisInstance(info, isolate) };
}

/// `this`'s instance as v8_wrapper.cpp reads it (platform_anchor.zig
/// `instanceOf`'s rule), with no handle (perf3 phase 1b).
noinline fn thisInstance(info: *const v8.FunctionCallbackInfo, isolate: *v8.Isolate) ?*anyopaque {
    protocol_agents.countReadPath(isolate, "receiver_api_reads");
    return v8.FunctionCallbackInfo.v8_FunctionCallbackInfo_ThisInstance(info);
}

/// An attribute setter function's steps (the generic makeSetterCallback's
/// callback and body), for the attribute `self` describes.
pub fn attributeSetter(info: *const v8.FunctionCallbackInfo, self: *const Setter) void {
    // A DOM algorithm on the agent's stack until it returns
    // into script (dom_algorithm.zig; refcount design 9, risk 4).
    const isolate = info.getIsolate();
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    if (!self.ce_reactions) return setterBody(info, self);
    // A [CEReactions] setter is dispatched in a binding catch scope.
    var scope: CatchScope = undefined;
    scope.begin(isolate);
    defer scope.end();
    setterBody(info, self);
}

fn setterBody(info: *const v8.FunctionCallbackInfo, self: *const Setter) void {
    const isolate_inner = info.getIsolate();
    // The call's contexts, made when a step asks for one (perf3 phase 1b):
    // the current context for a conversion that needs it, the setter's own
    // realm ("Throw a TypeError using the function's realm") for an error.
    // A setter that converts its value without either - a String into a
    // DOMString, a Number, a boolean - makes neither: two Globals per
    // assignment before. Each is released when the setter returns, but the
    // current context once the value's conversion may keep it
    // (`value_retains_context`, the allowlist every other binding path
    // consults; before, a setter never released it, so each
    // `el.onclick = f` pinned its page).
    var frame = CallFrame.init(info, self.value_retains_context);
    defer frame.release();

    // WebIDL attribute setter 4.5.2 precedes conversion.
    // CrossOriginProperties exempts href's setter.
    if (self.checks_receiver) {
        if (!@import("cross_origin.zig").receiverIsAccessible(info)) {
            throwInFunctionRealm(&frame, .webidl, "SecurityError");
            return;
        }
    }

    // The value, info[0] - undefined when missing (WebIDL: a missing
    // argument is undefined) - as a Global made only when its conversion
    // needs one (`SetterValue`). That handle is owned (`info.get`
    // allocates a Global, as does `v8_Undefined`), and released here
    // unless it was handed to a conversion that may keep it - the rule
    // `convertArgReleasing` applies to an operation's arguments,
    // `argHandleIsCopied`. A setter released nothing, so every
    // assignment leaked one handle, and one that held an object
    // of another realm kept that realm alive.
    //
    // An `any` value is BORROWED by the setter
    // (`setterValueIsBorrowed`): never handed over, so the defer
    // releases it once the setter has returned or failed - and
    // when its conversion fails, which made nothing that refers
    // to it. Every other kept type is handed over to its
    // conversion (the attribute's `write`).
    //
    // A callback value's Global is the value itself, borrowed
    // for the setter: a take moved its function out, and the
    // emptied box goes without the general dispose's lookups
    // (v8_Global_DisposeCallbackValue), as an argument's does.
    var value: SetterValue = .{ .info = info, .isolate = isolate_inner, .null_to_empty = self.null_to_empty };
    var value_handed_over = false;
    defer if (value.handle) |made| {
        if (self.value_is_copied or !value_handed_over) {
            v8.v8_Value_Dispose(made);
        }
    };

    // Check if this is a [LegacyLenientThis] attribute
    const is_lenient_this = self.lenient_this;

    // For [Global] interfaces (like Window), we need special handling:
    // Per WebIDL §3.8, if this is null/undefined, use the method's global object.
    // See PropertyGetterCallback for detailed explanation.
    const resolved_instance: ?*anyopaque = blk: {
        if (self.global_interface) {
            // The current realm's own global, from its context, as in the
            // getter; else a handle for `this`, for THE Window-receiver rule
            // (windowOf): the only setters that still make one;
            // `receiverOf` serves every other.
            if (@import("context_manager.zig").currentGlobalObject(info)) |global| break :blk global;
            const this_obj = info.getThis();
            defer v8.v8_Object_Dispose(this_obj);
            if (windowOf(isolate_inner, this_obj)) |window| break :blk window;
            // No Window: throw below.
        } else {
            // Non-[Global] interface: use normal this handling
            //
            // We MUST verify that `this` is actually an instance of this interface
            // BEFORE using the internal field pointer. This is critical because in
            // sloppy mode, `setter.call(null)` coerces null to the global object (Window),
            // which HAS internal fields but is NOT an instance of this interface.
            // Without this check, we'd pass the Window's internal pointer to the setter,
            // causing InvalidStateError instead of the correct TypeError.
            //
            // Per WebIDL spec:
            // - For regular attributes: throw TypeError if `this` is not a valid instance
            // - For [LegacyLenientThis]: silently return if `this` is not a valid instance

            // The brand check is the instance's state ancestry (`self.implements`
            // below), per instance, so it holds across realms. `this`'s instance
            // is read from `info` with no handle (`receiverOf`): a
            // Global<Object> per assignment before (perf3 phase 1b).
            if (receiverOf(info, isolate_inner).instance) |instance_ptr| break :blk instance_ptr;
            // [LegacyLenientThis] - silently return instead of throwing
            if (is_lenient_this) {
                conv.setReturnUndefined(info);
                return;
            }
        }

        // [LegacyLenientThis] on a [Global] interface: `this` is
        // no Window - return (WebIDL 3.7.6 setter step 1.3.1).
        if (is_lenient_this) {
            conv.setReturnUndefined(info);
            return;
        }

        // Throw TypeError from setter's realm (function's creation context)
        // Per WebIDL spec: "Throw a TypeError using the function's realm."
        throwInFunctionRealm(&frame, .type_error, "Illegal invocation");
        return;
    };

    if (resolved_instance == null) {
        throwInFunctionRealm(&frame, .type_error, "Illegal invocation");
        return;
    }

    // Safety check: detect use-after-free by checking for poison patterns
    const ptr_as_int = @intFromPtr(resolved_instance.?);
    if (isPoisoned(ptr_as_int)) {
        conv.throwError(isolate_inner, "Cannot set property on freed object");
        return;
    }

    const instance: *runtime.Instance = @ptrCast(@alignCast(resolved_instance.?));

    if (!self.implements(instance)) {
        if (!is_lenient_this) {
            throwInFunctionRealm(&frame, .type_error, "Illegal invocation");
        }
        return;
    }

    // HTML 7.1.3.3: the access is checked for a report before the steps.
    if (self.window_access) |property| @import("protocol_realms.zig").reportWindowAccess(instance, property);

    self.write(info, instance, &frame, &value, &value_handed_over) catch |err| return setterFailed(&frame, self, err);
    conv.setReturnUndefined(info);
}

// ============================================================================
// Operation results
// ============================================================================

/// What an operation returning `ReturnType` gives back once its error union
/// is unwrapped.
pub fn OperationPayload(comptime ReturnType: type) type {
    const type_info = @typeInfo(ReturnType);
    return if (type_info == .error_union) type_info.error_union.payload else ReturnType;
}

/// An operation's result (`zig_result`, what its impl returned): converted
/// to the value the call returns, in `return_context` (the method's realm),
/// and what the binding owns of the impl's result freed - the steps every
/// operation whose result is a `ReturnType` shares (`byte_string`: a
/// [ByteString] result). Instantiated per result type, not per operation
/// (V8Interface.callMethodWithArgs, whose argument conversions and impl call
/// are the operation's own).
pub fn finishOperation(
    comptime ReturnType: type,
    comptime byte_string: bool,
    info: *const v8.FunctionCallbackInfo,
    instance: *runtime.Instance,
    zig_result: OperationPayload(ReturnType),
    allocator: std.mem.Allocator,
    isolate: *v8.Isolate,
    frame: *CallFrame,
    result_owned: *bool,
    /// The operation is [NewObject] (codegen's `new_object_operations`): a
    /// platform object it returns whose wrap fails is the binding's to free
    /// (`releaseFailedFreshResult`).
    comptime fresh: bool,
    /// What the browser made as its result (codegen's `made_results`), for a
    /// call from another world. No comptime parameter: the operations of one
    /// result type share this function.
    made: protocol_worlds.Made,
) !?*v8.Value {
    // Determine the payload type (unwrap error union if needed) for cleanup
    // Determine the payload type (unwrap error union and optional if needed) for cleanup
    const PayloadType = comptime blk: {
        var T = ReturnType;
        const type_info = @typeInfo(T);
        if (type_info == .error_union) {
            T = type_info.error_union.payload;
        }
        break :blk T;
    };

    // Get the innermost type for cleanup (unwrap optional)
    const InnerType = comptime blk: {
        const type_info = @typeInfo(PayloadType);
        if (type_info == .optional) {
            break :blk type_info.optional.child;
        } else {
            break :blk PayloadType;
        }
    };

    // Check if InnerType is an array/slice type (for sequence cleanup)
    const is_sequence = comptime blk: {
        const type_info = @typeInfo(InnerType);
        break :blk type_info == .pointer and type_info.pointer.size == .slice;
    };

    // Get the element type if it's a sequence
    const ElementType = comptime blk: {
        if (is_sequence) {
            const ptr_info = @typeInfo(InnerType).pointer;
            break :blk ptr_info.child;
        } else {
            break :blk void;
        }
    };

    // For string types that allocate memory, free after V8 conversion.
    // IMPORTANT: Impls MUST use instance.ctx.allocator for returned strings,
    // not internal.allocator, so this cleanup uses the correct allocator.
    // Static strings (empty string "") have len=0 and won't be freed.
    // Handles both optional and non-optional string types.
    // Also handles sequences (arrays) of strings.
    // Also handles JSValue with owned strings.
    const needs_string_cleanup = comptime (InnerType == runtime.USVString or
        InnerType == []const u8 or
        InnerType == runtime.DOMString or
        InnerType == runtime.JSValue);
    const needs_sequence_cleanup = comptime (is_sequence and
        (ElementType == []const u8 or ElementType == runtime.USVString));
    const is_optional = comptime (@typeInfo(PayloadType) == .optional);

    defer if (needs_string_cleanup) {
        if (InnerType == runtime.DOMString) {
            if (is_optional) {
                if (zig_result) |value| {
                    var mutable = value;
                    mutable.deinit(instance.ctx.allocator);
                }
            } else {
                var mutable = zig_result;
                mutable.deinit(instance.ctx.allocator);
            }
        } else if (InnerType == runtime.USVString or InnerType == []const u8) {
            if (is_optional) {
                if (zig_result) |value| {
                    if (value.len > 0) {
                        instance.ctx.allocator.free(value);
                    }
                }
            } else {
                if (zig_result.len > 0) {
                    instance.ctx.allocator.free(zig_result);
                }
            }
        } else if (InnerType == runtime.JSValue) {
            // Free owned string data in JSValue after V8 conversion
            if (is_optional) {
                if (zig_result) |value| {
                    switch (value) {
                        .string => |s| {
                            if (s.owned and s.data.len > 0) {
                                instance.ctx.allocator.free(s.data);
                            }
                        },
                        else => {},
                    }
                }
            } else {
                switch (zig_result) {
                    .string => |s| {
                        if (s.owned and s.data.len > 0) {
                            instance.ctx.allocator.free(s.data);
                        }
                    },
                    else => {},
                }
            }
        }
    };

    // A union result's owned string member is the binding's too, as a
    // DOMString result's is (conv.freeReturnedUnion), freed once its String
    // is made.
    defer if (comptime isUnionResult(InnerType)) {
        if (comptime is_optional) {
            if (zig_result) |value| conv.freeReturnedUnion(InnerType, instance.ctx.allocator, value);
        } else {
            conv.freeReturnedUnion(InnerType, instance.ctx.allocator, zig_result);
        }
    };

    // Cleanup for sequences (arrays) - free the array itself
    // Note: Individual strings in the array are NOT freed here because
    // they should reference internal data, not be separately allocated
    defer if (needs_sequence_cleanup) {
        if (zig_result.len > 0) {
            instance.ctx.allocator.free(zig_result);
        }
    };

    // A string, a number, a boolean, an enumeration value or null goes
    // straight into the return slot, made in V8's callback scope with no
    // Global (perf3 phase 1b; `directOperationResult`): the values
    // convertReturnValue makes of them, and they need no realm.
    if (comptime !byte_string and directOperationResult(PayloadType)) {
        result_owned.* = false;
        setDirectResult(info, PayloadType, zig_result);
        return null;
    }
    // The same of a null of any other type.
    if (comptime is_optional) if (zig_result == null) {
        result_owned.* = false;
        setNullResult(info);
        return null;
    };

    // Convert return value to V8
    // CROSS-REALM SUPPORT: the method's realm (the frame's function context)
    // for object creation - asked of the frame only by the results made in
    // it (a union's or a dictionary's object): a void, a wrapper or a handle
    // makes no context (perf3 phase 1b: every void operation made one).
    return try convertReturnValue(ReturnType, byte_string, zig_result, allocator, isolate, frame, result_owned, instance.ctx, fresh, made);
}

/// Convert Zig return value to V8 Value
pub fn convertReturnValue(
    comptime ReturnType: type,
    comptime byte_string: bool,
    result: anytype,
    allocator: std.mem.Allocator,
    isolate: *v8.Isolate,
    frame: *CallFrame,
    owned: *bool,
    /// The realm of the object whose operation this is: its Browser's
    /// isolated-world flag gates the conversion across worlds (two loads).
    gate_realm: ?runtime.Context,
    /// The operation is [NewObject] (`finishOperation`).
    comptime fresh: bool,
    /// What the browser made as its result (`finishOperation`).
    made: protocol_worlds.Made,
) !?*v8.Value {
    // `allocator` is only passed on, to the recursive calls below.

    // `owned` answers whether the handle returned is the binding's to
    // release once the caller has set it as the call's result
    // (setReturnValue copies). True where this conversion made the
    // handle, and for every handle a JSValue result carries - what an
    // impl returns is the binding's. A wrapper is the cache's, and a
    // union's or dictionary's parts are not told apart here, so they
    // stay false - a leak at worst, never a handle freed under its
    // holder.
    owned.* = false;

    const type_info = @typeInfo(ReturnType);

    // Handle error union - unwrap it
    if (type_info == .error_union) {
        const PayloadType = type_info.error_union.payload;
        return convertReturnValue(PayloadType, byte_string, result, allocator, isolate, frame, owned, gate_realm, fresh, made);
    }

    // Handle void return
    if (ReturnType == void) {
        return null;
    }

    if (comptime byte_string) {
        owned.* = true;
        return try conv.byteStringToV8(ReturnType, isolate, result);
    }

    // Handle optional types
    if (type_info == .optional) {
        if (result) |value| {
            const ChildType = type_info.optional.child;
            return convertReturnValue(ChildType, false, value, allocator, isolate, frame, owned, gate_realm, fresh, made);
        } else {
            owned.* = true;
            return @ptrCast(v8.v8_Null(isolate));
        }
    }

    // A platform object is its wrapper in its relevant realm
    // (`conv.instanceToV8`), whichever realm the operation's function
    // belongs to: wrapped in `v8_context` - the CALLEE's realm - an
    // object a method borrowed from another realm returned got a
    // second wrapper there, with that realm's prototype
    // (tests/v8/cross_realm_wrapper_test.zig). The wrapper is the
    // wrapper cache's; only the undefined of an object that cannot be
    // wrapped is this call's. A wrap its cache could not record is the
    // operation's OutOfMemory, never undefined (lane traceerr1, ruling
    // traceerr1-4).
    // A [NewObject] operation's result whose wrap failed is then the
    // binding's to free (lane leak2; `releaseFailedFreshResult`).
    if (ReturnType == *runtime.Instance) {
        // A node's wrapper it has already: the cache's, as below.
        if (existingNodeWrapper(result)) |wrapper| return wrapper;
        const wrapper = conv.instanceToV8Checked(isolate, result) catch |err| {
            if (comptime fresh) releaseFailedFreshResult(result);
            return err;
        };
        owned.* = layout.isUndefined(isolate, wrapper);
        return wrapper;
    }

    // Handle primitive types
    if (ReturnType == bool) {
        owned.* = true;
        return @ptrCast(v8.v8_Boolean_New(isolate, result));
    }

    if (ReturnType == i16 or ReturnType == i32 or ReturnType == i64 or ReturnType == u16 or ReturnType == u32 or ReturnType == u64) {
        owned.* = true;
        return @ptrCast(v8.v8_Number_New(isolate, @floatFromInt(result)));
    }

    if (ReturnType == f64 or ReturnType == f32) {
        owned.* = true;
        return @ptrCast(v8.v8_Number_New(isolate, result));
    }

    // Handle DOMString
    if (ReturnType == runtime.DOMString) {
        const slice = result.asSlice();
        // WTF-8: its lone surrogates kept (conv.newStringFromWtf8).
        const v8_str = conv.newStringFromWtf8(isolate, slice) orelse {
            return v8.v8_Undefined(isolate);
        };
        owned.* = true;
        return @ptrCast(v8_str);
    }

    // Handle []const u8 (string slices)
    if (ReturnType == []const u8) {
        const v8_str = conv.newStringFromWtf8(isolate, result) orelse {
            return v8.v8_Undefined(isolate);
        };
        owned.* = true;
        return @ptrCast(v8_str);
    }

    // Handle runtime.JSValue - engine-agnostic value wrapper
    if (ReturnType == runtime.JSValue) {
        // What an impl returns is the binding's (engine.Owned.take): a
        // handle - the impl's to hand over, a value it keeps going back
        // as a hold of its own (retainValue) - and every value made
        // here are released once set. Only an instance's wrapper is
        // not: it is the wrapper cache's.
        owned.* = result != .instance;
        return switch (result) {
            .undefined => v8.v8_Undefined(isolate),
            .null => @ptrCast(v8.v8_Null(isolate)),
            .boolean => |b| @ptrCast(v8.v8_Boolean_New(isolate, b)),
            .number => |n| @ptrCast(v8.v8_Number_New(isolate, n)),
            .string => |s| blk: {
                if (s.data.len == 0) {
                    break :blk @ptrCast(v8.v8_String_Empty(isolate) orelse return v8.v8_Undefined(isolate));
                }
                break :blk @ptrCast(conv.newStringFromWtf8(isolate, s.data) orelse return v8.v8_Undefined(isolate));
            },
            // A Global<Value>*, set as the result as it is - unless it is
            // an object of another isolated world than the operation's
            // (protocol_worlds.acrossWorlds; Blink's WorldSafeV8Reference):
            // then its value in this world, the impl's handle released (the
            // binding's, `owned`), and for an array or an object that the
            // browser made (`made`) one of this world's, with each part as it
            // is there. THE FAST PATH: a Browser with no world - one branch,
            // two loads, no lookup.
            .handle => |h| blk: {
                if (gate_realm) |realm| if (protocol_worlds.realmMayHaveWorlds(realm)) {
                    if (frame.currentContext()) |current| {
                        // A platform object whose wrapper in this world
                        // could not be recorded fails the operation, the
                        // impl's handle released with it (lane traceerr1,
                        // ruling traceerr1-4).
                        const across = protocol_worlds.resultAcrossWorlds(isolate, @ptrCast(@alignCast(h.ptr)), current, made) catch |err| {
                            v8.v8_Global_Dispose(@ptrCast(@alignCast(h.ptr)));
                            return err;
                        };
                        if (across) |converted| {
                            v8.v8_Global_Dispose(@ptrCast(@alignCast(h.ptr)));
                            break :blk converted;
                        }
                    }
                };
                break :blk @ptrCast(h.ptr);
            },
            // Its wrapper in its relevant realm, as above.
            .instance => |i| blk: {
                const wrapper = conv.instanceToV8Checked(isolate, @ptrCast(@alignCast(i))) catch |err| {
                    if (comptime fresh) releaseFailedFreshResult(@ptrCast(@alignCast(i)));
                    return err;
                };
                owned.* = layout.isUndefined(isolate, wrapper);
                break :blk wrapper;
            },
        };
    }

    // An ArrayBufferView result is the binding's, as a JSValue
    // result's handle is (ArrayBufferView.jsHandle): an impl that
    // returns a view it was given or keeps returns it over a hold of
    // its own (`withJsHandle`), since the arguments are released
    // before this runs. Released once set.
    if (ReturnType == webidl.ArrayBufferView) {
        owned.* = true;
        const js = result.jsHandle() orelse return v8.v8_Undefined(isolate);
        return @ptrCast(@alignCast(js));
    }

    // A WebIDL enumeration value is the String of its value (WebIDL
    // 3.2.24) - "" included: canPlayType's "" answer. The conversion
    // and ownership the attribute getter path uses (enumToV8String
    // makes the string; released once set). Without this case an
    // enum fell to the fallback below and reached script as undefined.
    if (type_info == .@"enum") {
        owned.* = true;
        return conv.enumToV8String(ReturnType, isolate, result);
    }

    // A union (FormData.get's (File or USVString), getReader's
    // reader): its active member's conversion, and so that member's
    // ownership (`conv.unionValueIsOwned`) - a String made for a
    // string member is released once set, a wrapper is the cache's.
    // `owned` was left false for every union, so FormData.get kept
    // the String of every string entry it returned.
    if (type_info == .@"union") {
        const v8_context = frame.functionContext() orelse {
            owned.* = true;
            return v8.v8_Undefined(isolate);
        };
        const converted = conv.toV8Value(ReturnType, isolate, v8_context, result) catch {
            owned.* = true;
            return v8.v8_Undefined(isolate);
        };
        // Each member as a result of its own type (conv.unionReturnIsOwned):
        // a JSValue the impl handed over is the binding's, as a JSValue
        // result is; its owned strings are freed by finishOperation.
        owned.* = conv.unionReturnIsOwned(ReturnType, result);
        return converted;
    }

    // Handle Promise(T) types - extract the handle and return the V8 Promise
    if (@typeInfo(ReturnType) == .@"struct") {
        if (@hasDecl(ReturnType, "ResultType") and @hasField(ReturnType, "handle")) {
            // This is a Promise(T) type - extract the V8 Promise handle -
            // unless it is another isolated world's promise: then the
            // world's own promise for it (protocol_worlds.acrossWorlds,
            // ScriptPromiseProperty per world), a new handle the binding
            // releases. THE FAST PATH as for a JSValue result: two loads.
            if (gate_realm) |realm| if (protocol_worlds.realmMayHaveWorlds(realm)) {
                if (frame.currentContext()) |current| {
                    // A promise is mirrored, never wrapped: acrossWorlds'
                    // OutOfMemory (a platform object's) cannot come here.
                    if (try protocol_worlds.resultAcrossWorlds(isolate, @ptrCast(@alignCast(result.handle)), current, made)) |converted| {
                        owned.* = true;
                        return converted;
                    }
                }
            };
            return @ptrCast(result.handle);
        }
        // A dictionary (URLPatternResult, NavigationResult): its object
        // is made for this call (WebIDL 3.2.18), and released once
        // set - kept, it leaked a Global per call. A JavaScript value
        // the impl handed over in it is the binding's too, as a
        // JSValue result is: released once the object holds it
        // (conv.releaseReturnedDictionaryHandles).
        owned.* = comptime conv.dictionaryValueIsOwned(ReturnType);
        defer conv.releaseReturnedDictionaryHandles(ReturnType, result);
        const v8_context = frame.functionContext() orelse {
            owned.* = true;
            return v8.v8_Undefined(isolate);
        };
        return conv.toV8Value(ReturnType, isolate, v8_context, result) catch {
            owned.* = true;
            return v8.v8_Undefined(isolate);
        };
    }

    // Handle *const anyopaque - SAFETY: Cannot blindly cast to V8 Value
    // These are often Zig-side objects (like *runtime.Instance for
    // Promise returns) that need proper wrapping, not raw casting.
    if (ReturnType == *const anyopaque) {
        // Return undefined to prevent crashes from misaligned pointers
        // TODO: Implement proper Promise creation for [NewObject] methods
        return v8.v8_Undefined(isolate);
    }

    // For other types, return undefined as fallback
    // TODO: Expand type conversion coverage
    return v8.v8_Undefined(isolate);
}

// ============================================================================
// Installation
// ============================================================================

/// `callback` as its template is made from it: with `template` for its v8::Signature when it is `kind.signed`.
fn templateFunction(callback: v8.FunctionCallback, kind: v8.FunctionKind, template: ?*v8.FunctionTemplate, fast: ?*const anyopaque) v8.TemplateFunction {
    return .{
        .callback = callback,
        .accepts_any_receiver = kind.accepts_any_receiver,
        .fast_answer = kind.fast_answer,
        .receiver = if (kind.signed) template.? else null,
        .fast = fast,
    };
}

/// Register attribute `name` on `tmpl`: an accessor property of `getter`, whose fast call is `fast` if it has one, and of `setter` if the
/// attribute has one. Never inlined: what V8 is told of the two is written here, and is no constant of the program (v8.FunctionKind).
pub noinline fn registerAttribute(
    tmpl: *v8.ObjectTemplate,
    name: *v8.String,
    template: ?*v8.FunctionTemplate,
    getter: v8.FunctionCallback,
    getter_kind: v8.FunctionKind,
    fast: ?*const anyopaque,
    setter: ?v8.FunctionCallback,
    setter_kind: v8.FunctionKind,
    attributes: c_int,
) void {
    const get = templateFunction(getter, getter_kind, template, fast);
    const set = templateFunction(setter orelse getter, setter_kind, template, null);
    v8.v8_ObjectTemplate_SetMemberAccessor(tmpl, name, &get, if (setter != null) &set else null, attributes);
}

/// Register operation `method_name` on `proto_tmpl`: a FunctionTemplate of
/// `callback`, of length `arity`, no prototype, `attributes`.
///
/// `template` is what V8 checks `this` against before it calls, where the
/// function is `kind.signed`, its v8::Signature: a direct member's interface's
/// own (interface.zig `signs_receivers`), which every realm's objects of the
/// interface are made from. Every other operation's callback validates `this`
/// by its instance's state ancestry (`operationReceiver`).
/// `kind.accepts_any_receiver` is false for V8's security check of a
/// cross-origin `this` (V8Interface.engineChecksReceiver).
/// Never inlined, for `registerAttribute`'s reason.
pub noinline fn registerMethod(
    isolate: *v8.Isolate,
    proto_tmpl: *v8.ObjectTemplate,
    template: *v8.FunctionTemplate,
    callback: v8.FunctionCallback,
    kind: v8.FunctionKind,
    fast: ?*const anyopaque,
    method_name: []const u8,
    arity: c_int,
    attributes: c_int,
) void {
    const function = templateFunction(callback, kind, template, fast);
    const method_tmpl = v8.v8_FunctionTemplate_NewMember(isolate, &function) orelse {
        std.debug.panic("Failed to create function template for method", .{});
    };
    // ObjectTemplate::Set below keeps the method template itself.
    defer v8.v8_FunctionTemplate_Dispose(method_tmpl);

    // Set method length (arity) - number of required parameters
    v8.v8_FunctionTemplate_SetLength(method_tmpl, arity);

    // Remove prototype property from method functions.
    // Per WebIDL spec, methods are not constructible and should not have
    // the legacy "arguments"/"caller" properties.
    // This ensures Reflect.ownKeys(method) returns ["length", "name"].
    v8.v8_FunctionTemplate_RemovePrototype(method_tmpl);

    // Add FunctionTemplate to prototype (not the function itself)
    // ObjectTemplate::Set accepts Templates or primitives
    // Set with DontEnum attribute to make methods non-enumerable (spec-compliant)
    const name_str = v8.v8_String_NewFromUtf8(
        isolate,
        method_name.ptr,
        @intCast(method_name.len),
    ) orelse {
        std.debug.panic("Failed to create string for method name", .{});
    };
    defer v8.v8_String_Dispose(name_str);
    // Per WebIDL spec §3.7.6, method properties should be:
    // { writable: true, enumerable: true, configurable: true } -
    // an unforgeable one's neither writable nor configurable.
    v8.v8_ObjectTemplate_SetWithAttributes(
        proto_tmpl,
        @ptrCast(name_str),
        @ptrCast(method_tmpl),
        attributes,
    );
}

// ============================================================================
// The lean member path (lane lean1, GitHub #621)
// ============================================================================
//
// A simple member of a node interface - an attribute whose result is a
// number, a boolean, an enumeration value, a string or a platform object, an
// operation with no [CEReactions], no overloads and no variadic argument,
// none of them [Global], Location's, promise-typed or [LegacyLenientThis]
// (interface.zig chooses at comptime: `leanAttribute`, `leanOperation`) -
// called on a node's own wrapper that implements its interface. Its steps are
// the generic callback's, in the generic callback's order: the brand check
// (WebIDL 3.7.6 attribute getter step 1.2, operation step 2.4), the DOM
// algorithm's bracket (dom_algorithm.zig: the exception text, the call roots'
// frame and the deferred-teardown depth - lane wedge1's holder rule keeps a
// callback's hand-offs until this frame returns, as for any binding call),
// the member's own steps, the result. What it drops is how the generic
// callback reached them: four or five calls across the FFI for the isolate,
// the adapter's storage and the receiver (now none: v8_layout.zig reads the
// call's own words, lane bind621), a runtime descriptor read field
// by field, and the poison checks of a pointer read from an internal field -
// a node's instance comes from its anchor's slot, which teardown severs
// before the node is freed, so one poison check remains, on the instance the
// brand check reads ([ruling lean1-5]), and a Debug build asserts the rest.
//
// Anything else - a receiver that is no node's own wrapper (an isolated
// world's, a legacy platform object's proxy, a plain object, a severed
// anchor), one that fails the brand check - runs the generic callback, from
// its first step: nothing observable has happened by then. So every
// guarantee the generic callback gives such a call it still gives, and its
// errors - the brand check's TypeError, an impl's DOMException - are made by
// the same code in the same realm.
//
// Blink's generated getter is the same shape - ToWrappableUnsafe (one inline
// Object::Unwrap under the interface's tag range), the impl, V8SetReturnValue
// (bind_gen/interface.py make_attribute_get_callback_def); Gecko's is a
// JSJitGetterOp handed the unwrapped `self` after a protoID-at-depth check
// (dom/bindings/BindingUtils.cpp GenericGetter); WebKit's
// IDLAttribute::get<..., CastedThisErrorBehavior::Assert> after the engine's
// classInfo check (JSDOMAttribute.h). None of the three has Crane's bracket:
// Crane frees collected wrappers' objects at the binding exit that brings
// the depth back to zero (refcount design 9), so a member run without it
// would make any nested binding exit inside it an outermost one.

const context_manager = @import("context_manager.zig");
const isolate_templates = @import("isolate_templates.zig");
const node_wrappers = @import("node_wrappers.zig");
const string_caches = @import("string_caches.zig");

/// The lean path's receiver: `this`'s instance when it is a node's own
/// wrapper and the node implements the interface (`implements`, the state
/// ancestry at the interface's depth); null for any other receiver, which the
/// generic callback then reads.
pub inline fn leanNodeReceiver(
    info: *const v8.FunctionCallbackInfo,
    isolate: *v8.Isolate,
    implements: *const fn (instance: *const runtime.Instance) bool,
) ?*runtime.Instance {
    const slot = v8.v8_layout.receiverNodeSlot(isolate, info) orelse return null;
    const instance = node_wrappers.instanceOfSlot(@ptrCast(slot)) orelse return null;
    // [ruling lean1-5]: the instance the brand check reads is checked for an
    // allocator's poison in every build - the net for the day a severed
    // anchor stops being the rule - and the rest in Debug.
    if (isPoisoned(@intFromPtr(instance))) return null;
    if (!implements(instance)) return null;
    if (comptime @import("builtin").mode == .debug) {
        invariant.assert(@intFromPtr(instance.ctx) != 0 and !isPoisoned(@intFromPtr(instance.ctx)), @src());
        invariant.assert(!isPoisoned(@intFromPtr(instance.ctx.allocator.vtable)), @src());
    }
    protocol_agents.countReadPath(isolate, "lean_member_calls");
    return instance;
}

/// A node's wrapper read from its slot, when `instance` is a node that has
/// one and its Browser has made no isolated world: what
/// `conv.instanceToV8Checked` answers for it (template_registry.
/// wrapInstanceAsV8Object's node branch, after the world check and the
/// Window test a node never meets), without the relevant realm's context
/// lookup on the way (lane lean1, GitHub #621: about 100 instructions of an
/// `el.firstChild` read). BORROWED, as that answer is: the slot's own handle.
/// Null for anything else - a non-node, a node with no wrapper yet, any
/// object of a Browser with a world - which the conversion reads.
inline fn existingNodeWrapper(instance: *runtime.Instance) ?*v8.Value {
    if (protocol_worlds.mayConvertInWorld(instance)) return null;
    return @ptrCast(node_wrappers.wrapperOfInstance(instance) orelse return null);
}

// A held object's members (held_objects.zig): the member's own steps, by the
// descriptor its interface's `held` view has for it, with `of` - the platform
// object that `this` is of - in the receiver's place. The brand check is made
// (held_objects.receiver), so what is left is what a lean member runs: the DOM
// algorithm's bracket, the steps, the result or the exception.

pub fn heldGetter(info: *const v8.FunctionCallbackInfo, self: *const Getter, of: *runtime.Instance) void {
    const isolate = info.getIsolate();
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    var error_realm: ErrorRealm = .{ .info = info, .isolate = isolate, .getter = self };
    defer error_realm.release();
    self.read.?(info, of, null, &error_realm);
}

pub fn heldOperation(info: *const v8.FunctionCallbackInfo, self: *const Operation, of: *runtime.Instance) void {
    const isolate = info.getIsolate();
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    if (!self.ce_reactions) return receivedOperation(info, self, isolate, of);
    // A [CEReactions] member is dispatched in a binding catch scope.
    var scope: CatchScope = undefined;
    scope.begin(isolate);
    defer scope.end();
    receivedOperation(info, self, isolate, of);
}

/// A static operation or attribute, which has no `this` of its own to check (WebIDL 3.7.6): the same steps, on an object of
/// its realm that no script can reach (context_manager.staticReceiver). Each call made that object, a slot and a block of the
/// heap's, and freed it after, looked for its realm in a table by a handle of the context, and held that handle beside.
pub fn staticOperation(info: *const v8.FunctionCallbackInfo, self: *const Operation) void {
    const isolate = info.getIsolate();
    const receiver = context_manager.staticReceiver(isolate, info) orelse return conv.throwError(isolate, "Failed to get runtime context");
    if (!self.returns_promise) return staticSteps(info, self, receiver);
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    const Call = struct {
        info: *const v8.FunctionCallbackInfo,
        operation: *const Operation,
        of: *runtime.Instance,

        fn steps(call: *@This()) void {
            staticSteps(call.info, call.operation, call.of);
        }
    };
    var call: Call = .{ .info = info, .operation = self, .of = receiver };
    rejectOnThrow(info, &call, Call.steps);
}

/// Its steps: an overloaded one is installed as its first overload, and is the one that the arguments mean (`operationBody`).
fn staticSteps(info: *const v8.FunctionCallbackInfo, self: *const Operation, of: *runtime.Instance) void {
    var found: found_iterator.Found = .{};
    defer if (self.forward_overload != null) found.end(info.getIsolate());
    if (self.forward_overload) |forward| if (forward(info, &found)) return;
    heldOperation(info, self, of);
}

/// The value is converted before the setter's steps run, whatever they do
/// (WebIDL attribute setter steps 4.6 and 4.7).
pub fn heldSetter(info: *const v8.FunctionCallbackInfo, self: *const Setter, of: *runtime.Instance) void {
    const isolate = info.getIsolate();
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    if (!self.ce_reactions) return heldSetterBody(info, self, isolate, of);
    var scope: CatchScope = undefined;
    scope.begin(isolate);
    defer scope.end();
    heldSetterBody(info, self, isolate, of);
}

fn heldSetterBody(info: *const v8.FunctionCallbackInfo, self: *const Setter, isolate: *v8.Isolate, of: *runtime.Instance) void {
    var frame = CallFrame.init(info, self.value_retains_context);
    defer frame.release();
    var value: SetterValue = .{ .info = info, .isolate = isolate, .null_to_empty = self.null_to_empty };
    var value_handed_over = false;
    defer if (value.handle) |made| {
        if (self.value_is_copied or !value_handed_over) v8.v8_Value_Dispose(made);
    };
    self.write(info, of, &frame, &value, &value_handed_over) catch |err| return setterFailed(&frame, self, err);
    conv.setReturnUndefined(info);
}

/// The call's return value is `instance`, an object a direct member answered with that has no wrapper yet
/// (direct_members.zig): the last step of the generic callback, in its bracket and by its conversion - the wrapper made
/// in the object's relevant realm, whoever's function was called. The member's own reads are over, and nothing after this
/// reads a node: a finalizer the bracket's end runs meets no pointer of the call. No collection frees the object before its
/// wrapper names it (dom_algorithm.zig). False, with nothing done, when there is no memory for the wrapper: the generic
/// callback, run then from its first step, throws what it throws.
pub noinline fn returnNewWrapper(info: *const v8.FunctionCallbackInfo, instance: *runtime.Instance) bool {
    const isolate = info.getIsolate();
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    const wrapper = conv.instanceToV8Checked(isolate, instance) catch return false;
    info.setReturnValue(wrapper);
    // The cache's, but the undefined of an object that cannot be wrapped (`convertReturnValue`).
    if (layout.isUndefined(isolate, wrapper)) v8.v8_Global_Dispose(wrapper);
    return true;
}

/// What a lean attribute getter needs that is its own: the generic callback's
/// descriptor (its fallback and its brand check) and its impl's getter.
pub fn LeanGetter(comptime PayloadType: type) type {
    return struct {
        generic: *const Getter,
        get: *const fn (instance: *runtime.Instance) anyerror!PayloadType,
        /// A [SameObject] attribute's name - its edge's key - or null.
        same_object: ?[]const u8 = null,
    };
}

/// Whether an attribute whose getter's result is `T` can take the lean path:
/// a number or boolean, a string or enumeration value (`directGetterResult`),
/// or a platform object, nullable or not. An allowlist; every other result
/// type takes the generic callback.
pub fn leanGetterResult(comptime T: type) bool {
    if (interface.primitiveGetterResult(T)) return true;
    if (directGetterResult(T)) return true;
    if (T == *runtime.Instance or isRuntimeInstancePtr(T)) return true;
    if (T == ?*runtime.Instance or isOptionalRuntimeInstancePtr(T)) return true;
    return false;
}

/// A lean attribute getter (`LeanGetter`): instantiated per result type, the
/// member's own part a function pointer, as the generic callback's is.
pub fn leanAttributeGetter(comptime PayloadType: type, info: *const v8.FunctionCallbackInfo, self: *const LeanGetter(PayloadType)) void {
    const isolate = info.getIsolate();
    const instance = leanNodeReceiver(info, isolate, self.generic.implements) orelse return attributeGetter(info, self.generic);
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    // Captured before the getter runs, as the generic read does: a
    // collection the conversion triggers may free the instance's context.
    const cleanup_allocator = instance.ctx.allocator;
    const result = self.get(instance) catch |err| {
        var error_realm: ErrorRealm = .{ .info = info, .isolate = isolate, .getter = self.generic };
        defer error_realm.release();
        getterFailed(info, err, &error_realm);
        return;
    };
    finishGetter(
        PayloadType,
        false,
        info,
        result,
        cleanup_allocator,
        if (self.same_object) |name| .{ .info = info, .owner = instance, .prop_name = name } else null,
        instance.ctx,
        false,
        false,
    );
}

/// A lean operation (`Operation`, the generic callback's descriptor, whose
/// `invoke` converts the arguments and calls the impl).
pub fn leanOperation(info: *const v8.FunctionCallbackInfo, self: *const Operation) void {
    const isolate = info.getIsolate();
    const instance = leanNodeReceiver(info, isolate, self.implements) orelse return operation(info, self);
    const algorithm = dom_algorithm.enter(isolate);
    defer dom_algorithm.leaveToScript(algorithm);
    receivedOperation(info, self, isolate, instance);
}

/// An operation's steps for a receiver that passed the brand check, in the DOM
/// algorithm's bracket.
inline fn receivedOperation(info: *const v8.FunctionCallbackInfo, self: *const Operation, isolate: *v8.Isolate, instance: *runtime.Instance) void {
    var frame: CallFrame = .{ .info = info, .isolate = isolate, .retain_current = self.params_retain_context };
    defer frame.release();
    const allocator = @import("isolate_allocator.zig").getOrInitAgentAllocator(isolate) catch {
        conv.throwError(isolate, "Failed to get isolate allocator");
        return;
    };
    operationSteps(info, self, isolate, instance, &frame, allocator);
}
