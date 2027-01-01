//! Crane's JavaScript engine protocol: module `engine`.
//!
//! The operations every engine adapter provides, declared once here with the
//! signatures that ARE the contract (AGENTS.md, "The engine boundary").
//! Consumers `@import("engine")` and call `engine.op(...)`:
//!
//!     const engine = @import("engine");
//!     const promise = try engine.createResolvedPromise(realm, value);
//!     return promise.take(); // OWNED: the binding takes it
//!
//! Dispatch is static. build.zig binds `engine_impl` to the adapter
//! `-Dengine=` selects, whose root declares `pub const protocol` - the V8
//! module's src/runtime/engines/v8/protocol.zig, or the JavaScriptCore or
//! QuickJS protocol root - and each operation below is an inline function
//! whose body calls that namespace's function of the same name, so a call
//! site compiles to a direct call into the adapter: no table, no optional
//! unwrap, no `ctx.getEngine()`.
//!
//! The contract is checked at compile time, whenever this module is used (the
//! `comptime` block at the end). Every public inline function here is an
//! operation, and the adapter must declare a function of the same name with
//! exactly the same parameter and return types - every operation, including
//! those gated on a capability the engine lacks (its adapter answers them
//! NotSupported; the gate keeps them from being called). A missing or
//! mis-typed one is a compile error in this file that names the operation,
//! whether or not anything calls it. In a test build the adapter's functions
//! are also compiled whole, so a stub that does not type-check fails there.
//!
//! Capabilities are tri-state and comptime-known: `.native` (the engine does
//! it), `.emulated` (the adapter builds it on the engine's public API, with the
//! deviations listed at its constant) or `.unsupported` (the host takes the
//! declared fallback). Hosts branch only on `.unsupported`:
//!
//!     if (engine.capabilities.promise_rejection_tracking != .unsupported) {
//!         handled = engine.promiseIsHandled(promise);
//!     }
//!
//! On an engine where it is `.unsupported` that branch is compiled out, and
//! calling a gated operation outside such a branch is a compile error naming
//! the capability. A gated operation names its capability once: in its body.
//!
//! Ownership is in the types. A `JSValue` PARAMETER is BORROWED for the call;
//! a result the caller must release is `Owned`; `realm: Context` is BORROWED.
//! Slices an operation returns are allocated with the allocator it was given.
//! Every operation that reads a value takes the realm to read it in: an
//! adapter never depends on whichever agent happens to be entered. Engine
//! failures are never swallowed: an operation that can fail says so.
//!
//! Status: phase 3 step A - every operation of the design
//! (tmp/plans/engine-protocol-design.md section 4) is declared and checked;
//! adapters answer the ones not yet built with NotSupported, marked
//! `TODO(protocol): implement` in the adapter. The runtime Engine table that
//! came before it (engine_interface.zig, reached through ctx.getEngine()) is
//! gone; the types it shared with the protocol are engine_types.zig's.

const std = @import("std");
const runtime = @import("runtime");
const impl = @import("engine_impl").protocol;

// ============================================================================
// Types (design section 2)
// ============================================================================

/// A realm's identity - HTML's realm, ECMAScript's Realm Record - as the
/// runtime records it. Stable until the realm is torn down; a retired realm
/// has no engine realm behind it. BORROWED wherever an operation takes one.
///
/// Work queued on the realm's own agent (a task, a timer, an async request)
/// may keep a Context across turns: a torn-down realm's Context stays a
/// valid, inert record until its agent ends, and `hasEngine()` turns false
/// at retirement, or earlier when the collector takes a detached realm (its
/// end is then a queued task); `engineGone()` is true from that moment and
/// tells such a realm from a context made with no engine. Keeping one is not
/// a root - it keeps nothing alive. Such
/// work checks `hasEngine()` before every step that enters the realm, and
/// passes operations only a Context that answers true; a retired one may
/// only be compared. Work that could outlive the realm's agent keeps no
/// Context.
pub const Context = runtime.Context;

/// An ECMAScript agent: a V8 isolate, a JavaScriptCore context group. Opaque;
/// a realm records its own (`Context.agent`).
pub const Agent = runtime.Agent;
/// An agent's queue of trees to free (AgentOptions.deferred_teardown).
pub const DeferredTeardown = runtime.gc.DeferredTeardown;

/// The IDL-level value. As a parameter, always BORROWED for the call.
pub const JSValue = runtime.JSValue;

/// A platform object: the host's side of a wrapper.
///
/// An Instance lives no longer than its realm: when the realm is torn down,
/// its wrapper cache frees every Instance it alone wraps (a node still in a
/// tree excepted) and severs the wrapper, whatever still points at it - a
/// traceChild edge or an Owned value roots the wrapper, not the Instance.
/// So a pointer to an Instance kept across turns is valid only while its
/// realm `hasEngine()`: whoever keeps one keeps that realm's Context beside
/// it and checks it before every dereference - never through the Instance's
/// own `ctx`, which goes with it. (Blink keeps a reachable object alive past
/// its context's end; Crane does not yet.)
pub const Instance = runtime.Instance;
/// What a tab emulates that a page can tell by the names on its objects.
pub const Emulates = runtime.Emulates;

/// Steps an operation runs inside a realm; `data` is the pointer the caller
/// passed alongside them.
pub const RealmSteps = runtime.RealmSteps;

/// What an operation fails with.
///
/// - `TypeError`: the spec says "throw a TypeError" and nothing has been
///   thrown yet - the caller throws it (a binding does, from its error).
/// - `ExceptionPending`: script threw, or the engine threw on the spec's
///   behalf; the exception is pending in the engine - return without
///   throwing another.
/// - `DataCloneError`: HTML serialization "throw a DataCloneError" where
///   nothing has been thrown yet.
/// - `NotSupported`: this engine does not provide the operation.
/// - `ExceptionReported`: script threw, the exception was reported through
///   the operation's Reporter, and nothing is pending.
/// - `OperationFailed`: the engine failed (no context, out of handles).
/// - `MutedScriptError`: a script run with rethrow errors whose errors are
///   muted threw; the engine cleared the exception and nothing is pending -
///   the host throws a "NetworkError" DOMException (HTML "run a classic
///   script" step 8.2; runClassicScriptRethrowingErrors).
/// - `ScriptAborted`: the host aborted the script the operation ran - HTML
///   8.1.4.5 "abort a running script", asked through `abortRunningScript`,
///   `abortInterruptedScript` or `killAgent`, or by the agent's memory limit
///   [memory_limit] - or the agent is killed and runs no script again, so
///   the operation ran none ("every later entry into the agent's script
///   fails as an aborted one does", `killAgent`). Nothing script can catch
///   was thrown, nothing was reported, and nothing is to be: return without
///   throwing or reporting anything, as for ExceptionPending, and treat it
///   as the abort the host asked for, never as a failure (no warning). The
///   script may have run in part; its caller does not run it again. An
///   error of its own because the caller cannot ask afterwards: the engine
///   withdraws the abort as the aborted call ends, before it returns (V8: a
///   TryCatch at call depth zero clears the termination, and the interrupt's
///   abort ends at the call's clean up). Gecko's design: CallSetup marks a
///   call that failed with nothing pending NS_ERROR_UNCATCHABLE_EXCEPTION,
///   apart from a thrown call's NS_ERROR_UNEXPECTED
///   (dom/bindings/BindingUtils.cpp ErrorResult::NoteJSContextException,
///   dom/bindings/CallbackObject.cpp CallSetup::~CallSetup; firefox
///   2161b67e58b2). Blink's callers ask isolate->IsExecutionTerminating()
///   inside the call's TryCatch (js_based_event_listener.cc
///   JSBasedEventListener::Invoke; chromium 28518395e752), and WebKit's
///   reportException returns for vm.isTerminationException(exception)
///   (bindings/js/JSDOMExceptionHandling.cpp; WebKit dccd23c08a85): both
///   ask the engine from inside the call, where a protocol caller is not.
///   (GitHub #612.)
pub const Error = error{
    OperationFailed,
    ExceptionReported,
    OutOfMemory,
    TypeError,
    ExceptionPending,
    DataCloneError,
    NotSupported,
    MutedScriptError,
    ScriptAborted,
};

/// A value the caller owns: every operation whose result must be released
/// returns one. Exactly one of `release` and `take` ends it.
pub const Owned = struct {
    value: JSValue,

    /// Give the value back to the engine.
    pub fn release(self: Owned) void {
        releaseValue(self);
    }

    /// Hand the value, and the duty to release it, to something documented
    /// to take ownership - the binding, for an impl's result: the binding
    /// releases every value an impl returns once it is the call's result.
    pub fn take(self: Owned) JSValue {
        return self.value;
    }

    /// The value BORROWED, while this Owned is held: to pass to an operation
    /// or a function that takes a JSValue. Never an impl's result - the
    /// binding releases what an impl returns, so a value the object keeps
    /// goes back as a hold of the binding's own:
    /// `(try retainValue(realm, kept.value)).take()`.
    pub fn borrow(self: Owned) JSValue {
        return switch (self.value) {
            .string => |text| .{ .string = .{ .data = text.data, .owned = false } },
            else => self.value,
        };
    }
};

/// ECMAScript's Completion Record, from an operation that runs script: the
/// value it returned, or the value it threw. OWNED either way.
pub const Completion = union(enum) {
    normal: Owned,
    throw: Owned,
};

/// HTML "extract error information" (8.1.4.6 "report an exception", step 2):
/// what an ErrorEvent carries. BORROWED for the call it is handed to: a
/// reporter that keeps any of it copies it first.
pub const ErrorInfo = struct {
    message: []const u8,
    /// The script's URL, or "" when it has none.
    filename: []const u8,
    /// 1-based; 0 when unknown.
    lineno: u32,
    /// 1-based, as ErrorEvent.colno counts; 0 when unknown.
    colno: u32,
    /// The thrown value (undefined when there was none). BORROWED.
    error_value: JSValue,
    /// The realm whose global object the exception is reported for, when the
    /// engine knows it.
    realm: ?Context,
    /// The exception is the script's PARSE ERROR: HTML "create a classic
    /// script" found its source text unparsable and set the script's parse
    /// error and error to rethrow - not an exception its evaluation threw (a
    /// top-level `throw`, even of a SyntaxError, is false). Set by the
    /// classic-script operations (runClassicScript, evaluateClassicScript*).
    /// Its consumer is "run a worker" onComplete step 1: a worker whose
    /// script has an error to rethrow fires a plain `error` event at its
    /// Worker and runs nothing, rather than reporting the exception. A window
    /// ignores it ("run a classic script" reports both alike). An engine that
    /// cannot tell leaves it false (docs/engine-protocol.md: JavaScriptCore
    /// and QuickJS, for now).
    parse_error: bool = false,
    /// The script that threw is a classic script whose muted errors flag is
    /// set: "report an exception" steps 3-4 (runtime.ErrorInfo.muted). The
    /// fields above stay the exception's own; the host's "report an
    /// exception" keeps them from the page. An engine that cannot tell which
    /// script threw sets it for all that a muted script's own run throws
    /// (ClassicScriptOptions.muted_errors): the safe answer.
    muted: bool = false,
    /// The engine's own record of the throw, which the host's report hands to
    /// `inspectorExceptionThrown`. Null where the information is of a value
    /// and not of a throw (`extractErrorInformation`), and from an engine
    /// that keeps none.
    thrown_at: ?*const ThrowSite = null,
};

/// Where an exception was thrown, as the engine keeps it (`ErrorInfo.thrown_at`).
pub const ThrowSite = runtime.ThrowSite;

/// A script's position: where `runningScriptLocation` finds the running
/// script.
pub const ScriptLocation = struct {
    /// The script's URL: the `//# sourceURL=` it names itself with, if any
    /// (eval and Function code have no other), else the URL it was compiled
    /// with; "" for none. OWNED by the allocator the operation was given.
    url: []u8,
    /// 1-based; 0 when unknown.
    line: u32,
    /// 1-based, as ErrorEvent.colno counts; 0 when unknown.
    column: u32,

    pub fn deinit(self: ScriptLocation, allocator: std.mem.Allocator) void {
        allocator.free(self.url);
    }
};

/// HTML "report an exception", as the host supplies it to an operation that
/// runs script with "rethrow errors" false. The engine calls `report` at the
/// point the operation's own algorithm reports: WebIDL "invoke a callback
/// function", after "clean up after running script"; HTML "run a classic
/// script" (8.1.4.4 step 8.3), evaluateClassicScript* and compileEventHandler,
/// before it.
pub const Reporter = struct {
    report: *const fn (host: ?*anyopaque, info: *const ErrorInfo) void,
    host: ?*anyopaque = null,
};

/// WebIDL's exception behavior for invoking script.
pub const ExceptionBehavior = union(enum) {
    /// An abrupt completion comes back as `Completion.throw`: the caller
    /// throws it on (`throwValue`) or handles it.
    rethrow,
    /// An abrupt completion is reported, and the invocation completes
    /// normally with undefined.
    report: Reporter,
};

/// The `this` value a callback is invoked with.
pub const CallbackThis = runtime.CallbackThis;

/// WebIDL: a callback function type's value (3.2.19) - "a reference to the
/// function object, and a callback context": the incumbent realm when the
/// value was converted (null when there was none), or a script function's own
/// realm, where nothing can tell the two apart (`keepCallbackFunction`).
/// OWNED: a hold of its holder's own, released exactly once - `release` gives
/// the function back.
pub const CallbackFunction = struct {
    function: Owned,
    context: ?Context,
    /// For one call (invokeCallbackFunctionAs), optional: the realm the
    /// caller takes the function to be of - a timer's handler to be of its
    /// timer's. A hint, as CallbackInterface.realm is: the engine confirms it
    /// before anything runs, or finds the realm itself.
    realm: ?Context = null,
    /// For one call, with `realm`: CallbackInterface.timing_recorded.
    timing_recorded: bool = false,
    /// For one call of a callback whose return type is `any`: the caller does
    /// not look at what the function returns, so the engine may keep nothing
    /// of it and answer undefined.
    return_unread: bool = false,
    /// For one call of a callback whose return type is `any`: the caller looks
    /// at what the function returns only to see whether it is exactly true or
    /// exactly false - an event handler's is (HTML "the event handler
    /// processing algorithm" step 5) - so the engine may keep nothing of any
    /// other value and answer undefined for it. The look is at the value's
    /// identity: it converts nothing and runs no script. A callback of any
    /// other return type - onbeforeunload's returns text - is converted to it
    /// whatever this says.
    return_boolean: bool = false,
    /// For one call, with `realm`: CallbackInterface.script_function - the
    /// function is a script's own, made in `realm`. Not a hint. An engine that
    /// makes nothing of it calls the function as it calls any.
    script_function: bool = false,
    /// For one call: CallbackInterface.this_rooted - the caller keeps the
    /// wrapper of a platform object `this`, which an observer's callback is
    /// handed as its last argument too. An engine that makes nothing of it
    /// keeps the wrapper itself, as for any.
    this_rooted: bool = false,
    /// `this_rooted`, for every platform object among the call's arguments
    /// (CallbackInterface.arguments_rooted).
    arguments_rooted: bool = false,

    pub fn release(self: CallbackFunction) void {
        self.function.release();
    }
};

/// A callback function type's value as the binding hands it to an impl:
/// BORROWED for the call; `keep` (keepCallbackFunction) gives a
/// CallbackFunction of the caller's own (runtime/engine_types.zig).
pub const BorrowedCallbackFunction = runtime.BorrowedCallbackFunction;

/// A callback interface type's value as the binding hands it to an impl:
/// BORROWED for the call; `keep` (keepCallbackInterface) gives a
/// CallbackInterface of the caller's own.
pub const BorrowedCallbackInterface = runtime.BorrowedCallbackInterface;

/// WebIDL: a callback interface type's value (3.2.16) - the object, and a
/// callback context as for CallbackFunction. OWNED: `release` gives the
/// object back.
pub const CallbackInterface = struct {
    object: Owned,
    context: ?Context,
    /// For one call (callUserObjectOperationAs), optional: the realm the
    /// caller found for the object this call - its function realm
    /// (`functionRealm`), as DOM inner invoke finds the listener's global
    /// ([ruling evt657-10]). A hint, never trusted: the engine uses it only
    /// when it is the object's associated realm (V8: its creation context,
    /// which a bound function's or a proxy's function realm need not be),
    /// confirmed before anything runs, and decides a refused or ended hint
    /// the way it decides with none. Null: the engine finds the realm itself.
    realm: ?Context = null,
    /// For one call, with `realm`: the caller ran Long Animation Frames'
    /// "record timing info for event listener" for this call in `realm`, so
    /// "record timing info for user callback" in the same realm - nested in
    /// it, a no-op (create script entry point step 7) - is left out. Honoured
    /// only when the hint was confirmed: an entry point of another realm is
    /// still recorded.
    timing_recorded: bool = false,
    /// From `keepCallbackInterface`: the object is a function whose code is a
    /// script's, made in `context` (an engine that cannot tell says false).
    ///
    /// For one call, with `realm`: the caller knows the object to be a
    /// function whose code is a script's, made in `realm` (`isScriptFunction`
    /// and `functionRealm` said so once, and neither can change for a
    /// function: lane evt657 round 4). Not a hint: the engine confirms
    /// neither again. While such a function runs it is its own incumbent, so
    /// the callback context has nothing to say in a call made from script.
    script_function: bool = false,
    /// For one call, with `realm`: the caller knows the object to be an
    /// ordinary object of a script's, made in `realm`, that is called through
    /// its operation (`isScriptObject` and `functionRealm` said so once, and
    /// neither can change for it: lane evt657 round 12). Not a hint, as
    /// `script_function` is none. The operation is read of the object at every
    /// call, whatever this says (WebIDL 3.12 step 10).
    script_object: bool = false,
    /// For one call whose `this` is a platform object: the caller keeps the
    /// object's wrapper, through every collection, for as long as it goes on
    /// using the object after the call - DOM dispatch, whose path is a root
    /// of the agent's collector (dom.event_dispatch.ActiveDispatch). The
    /// engine then passes the wrapper the object has, and keeps none itself
    /// for the algorithm that made the call (V8: dom_algorithm.keepHandedOff).
    this_rooted: bool = false,
    /// `this_rooted`, for every platform object among the call's arguments:
    /// the caller keeps the main-world wrapper each has. DOM dispatch's event,
    /// when script dispatched it: an argument of that script's own call, which
    /// the engine keeps in the calling frame until dispatchEvent() returns
    /// (lane evt657 round 9). A callback of an isolated world is handed that
    /// world's wrappers, which this says nothing of.
    arguments_rooted: bool = false,

    pub fn release(self: CallbackInterface) void {
        self.object.release();
    }
};

/// Where a script's source text starts in the resource it came from - an
/// inline script's text in its document: the 1-based line and column of its
/// first character, as the HTML parser counts them (the position after the
/// element's start tag - Blink's and WebKit's TextPosition, which their
/// ScriptSourceCode keeps beside the text). Positions the engine reports in
/// the script - what it throws, `runningScriptLocation` inside it - count
/// from here: every line is offset by `line - 1`, and the first line's
/// columns by `column - 1`. The default is a resource of its own. V8:
/// ScriptOrigin's resource_line_offset and resource_column_offset.
/// JavaScriptCore: JSEvaluateScript's startingLineNumber - a line, no column,
/// so the first line's columns are the script's own. QuickJS: JS_Eval takes
/// no offset, and the script runs at a resource of its own.
pub const SourcePosition = struct {
    line: u32 = 1,
    column: u32 = 1,
};

/// A classic script's source: UTF-8 text, or a string value whose every code
/// unit is kept (a timer's string handler), or UTF-8 text that starts inside
/// a larger resource.
pub const ScriptSource = union(enum) {
    utf8: []const u8,
    /// BORROWED.
    string: JSValue,
    /// An inline script's text (`utf8`), which starts at `start` in its
    /// document: what it reports, it reports in the document's lines.
    embedded: struct { utf8: []const u8, start: SourcePosition },
    /// A text that another thread has parsed (`scriptStreamBegin`): `utf8` is
    /// exactly what was pushed. The script is made from that parse where it
    /// has ended, and from `utf8` here where it was rejected or has not. The
    /// stream stays its owner's, who releases it after the call.
    parsed: struct { utf8: []const u8, stream: *ScriptStream },
};

/// HTML "getting the current value of the event handler", step 3: an event
/// handler content attribute's body, and the scopes it is compiled in.
pub const EventHandlerSource = struct {
    /// The attribute's value.
    body: []const u8,
    /// The handler's name ("onclick"): the function's name.
    name: []const u8,
    /// The document's URL: the script's URL - the resource name the
    /// function is compiled with, so what it throws and a violation inside it
    /// report it. The function still has no [[ScriptOrModule]]: an import()
    /// in it names no referrer.
    url: []const u8,
    /// Where the body is ("the location where the script body originated"),
    /// 1-based; 0 when unknown. The function is compiled at this position,
    /// as `SourcePosition` says: the body's first line is `lineno`, and its
    /// first line's columns are offset by `colno - 1`.
    lineno: u32,
    colno: u32 = 0,
    /// The function's parameter list (step 3.6).
    parameters: enum {
        /// `event` - every handler but the two below.
        event,
        /// `evt` - an SVG element's handlers.
        evt,
        /// `event, source, lineno, colno, error` - a Window's onerror.
        onerror,
    },
    /// The scopes (step 3.9), innermost last: the element's node document (or
    /// the Window's associated Document), its form owner, the element. Null
    /// where the handler has none.
    document: ?*Instance,
    form_owner: ?*Instance,
    element: ?*Instance,
};

/// The state the adapter keeps between "prepare to run script" and "clean up
/// after running script". The adapter's own type; hosts only pass it back.
pub const ScriptScope = impl.ScriptScope;

/// The engine's inline per-node storage for the node's one wrapper per agent
/// (tmp/redesign/wrapper-redesign-design.md section 3.3): NodeBase's
/// `wrapper` field. The host owns the bytes; the adapter owns what is in
/// them, and reaches them only through runtime.lifetime's `slotOf` hook -
/// never by naming the field. Its layout is the adapter's comptime choice,
/// 8 bytes on every adapter (NodeBase is laid out once for all of them).
///
/// - The value starts `.empty` (a NodeBase field's default).
/// - `slot.isEmpty()` is the host's one question, "is this node wrapped";
///   nothing else of it is the host's to read or write.
/// - A slot is never copied or moved while non-empty: an engine handle may
///   be its own address (V8's TracedReference, `kCanCopyWithMemcpy = false`,
///   third_party/blink/renderer/platform/bindings/trace_wrapper_v8_reference.h).
///
/// Blink's inline `ScriptWrappable::wrapper_`, WebKit's `ScriptWrappable::
/// m_wrapper` (a `JSC::Weak`): the main world's wrapper on the object itself.
pub const NodeWrapperSlot = impl.NodeWrapperSlot;

/// The engine's marker while it consults the host about node wrappers (the
/// wrapper redesign's P5, tmp/redesign/wrapper-redesign-design.md 3.3 and
/// 4.4): the adapter's type, which the host only passes back - to
/// `traceNodeWrapper` and `traceVisitOnce` - from inside runtime.lifetime's
/// `traceTree` hook, for the length of that call. Never stored, never
/// copied. V8: the cppgc visitor of the collection's atomic pause and the
/// agent's per-collection visited set; WebKit: `JSC::AbstractSlotVisitor`.
/// An engine with `capabilities.wrapper_tracing == .unsupported` never calls
/// the hook, so it never makes one. Where
/// `capabilities.external_memory_at_collection` is native the adapter also
/// passes one to runtime.lifetime's `dyingWith` hook, at the end of the same
/// collection's marking: only `traceVisitOnce` may be called with that one
/// (nothing is marked any more).
pub const Tracer = impl.Tracer;

/// WebIDL "a new promise": the promise and what resolves or rejects it. OWNED
/// (`releasePromiseCapability`). Its promise is read through
/// `capabilityPromise` (`promiseValue`): BORROWED, valid until the release -
/// retain it to keep it past that. A copy of the struct shares the adapter's
/// state, so every copy reads the same promise, before and after
/// `keepPromiseCapabilityTraced` (lane leak2, ruling leak2-3: a `promise`
/// field copied into each copy would dangle once the capability's handles
/// are replaced by a traced one).
pub const PromiseCapability = struct {
    /// The adapter's resolving state.
    state: *anyopaque,

    /// `capabilityPromise(self)`.
    pub fn promiseValue(self: *const PromiseCapability) ?JSValue {
        return capabilityPromise(self);
    }
};

/// "A new promise" that the specification keeps in a list of its own and
/// settles once - a stream's read that waits - as ONE hold: its owner traces
/// it (`traceHeldPromise`), and nothing of the engine's or of the host's names
/// the promise besides. No root: it lives as long as script has the promise or
/// `owner` lives, and it roots no realm.
///
/// OWNED: ended by exactly one of `resolveHeldPromiseWithDictionary`,
/// `rejectHeldPromise` and `dropHeldPromise`, on the agent's thread; an owner
/// that outlives its agent drops it afterwards all the same. From its making
/// until then `owner`'s VTable.trace_held_nodes hook traces it, with nothing
/// between that could collect: a hold no trace reached is emptied by the next
/// full collection EVEN while script has the promise, and its settle then does
/// nothing.
///
/// Blink keeps two collected objects for one, a request and a
/// ScriptPromiseResolver with a TraceWrapperV8Reference
/// (core/streams/readable_stream_default_reader.cc); Gecko a request and a
/// Promise in the runtime's table of holders (dom/streams/
/// ReadableStreamDefaultReader.cpp, HoldJSObjectsWithKey); WebKit a
/// DeferredPromise in a set of its global object (bindings/js/
/// JSDOMGuardedObject.cpp). V8: a cell of the agent's hold slab, 16 bytes.
pub const HeldPromise = struct {
    /// The adapter's.
    state: *anyopaque,

    /// What making one gives: the hold, and the promise to hand out, OWNED.
    pub const Made = struct {
        held: HeldPromise,
        promise: Owned,
    };
};

/// WebIDL "react to" a promise: steps for fulfillment and for rejection. The
/// value each is given is BORROWED for the call.
///
/// For each `reactToPromise` that succeeded, exactly ONE of `fulfilled`,
/// `rejected` and `dropped` runs, once - so the host frees its `data` at the
/// end of its steps and in `dropped`, and nowhere else.
///
/// `fulfilled` and `rejected` run as HTML's HostEnqueuePromiseJob runs a
/// promise job: between "prepare to run script" and "clean up after running
/// script" with the realm the reaction was made in, so the JavaScript
/// execution context stack is not empty while they run and nothing they
/// call performs a microtask checkpoint of its own (an error listener's
/// clean up, say) - the checkpoint running them goes on afterwards.
pub const PromiseReactionSteps = struct {
    fulfilled: ?*const fn (data: ?*anyopaque, value: JSValue) void = null,
    rejected: ?*const fn (data: ?*anyopaque, reason: JSValue) void = null,
    /// The reaction ended without running a step of these: the promise
    /// settled the way no step is given for, or the engine dropped the
    /// reaction while the promise was pending - its realm ended (before the
    /// realm's objects are torn down), the engine collected the promise with
    /// the reaction, or the agent ended. Frees `data`. Never runs script, and
    /// never runs while the engine collects (4.12, "Teardown and the
    /// collector"), so it may release engine values. `reactToPromise` on a
    /// realm that has ended fails, and `data` stays the caller's.
    dropped: ?*const fn (data: ?*anyopaque) void = null,
};

/// WebIDL's steps behind an asynchronous iterator object (3.7.10): the
/// engine keeps the object's ongoing promise and is finished, and calls these.
pub const AsyncIteratorSteps = struct {
    /// "get the next iteration result": a promise (or a value, resolving
    /// one) for an iterator result object - `{ value, done: false }` for the
    /// next value, `done: true` for end of iteration. OWNED.
    next: *const fn (data: ?*anyopaque) Error!Owned,
    /// "asynchronous iterator return", when the declaration has one: a
    /// promise. `value` BORROWED; the result OWNED.
    @"return": ?*const fn (data: ?*anyopaque, value: JSValue) Error!Owned = null,
    /// The iterator object was collected: free `data`. Called after the
    /// collection, never while the engine collects (see 4.12, "Teardown and
    /// the collector"), so it may release engine values. Or when the realm
    /// ends, whichever is first; after the realm ends, next() and return()
    /// reject with a TypeError and never call the steps.
    finalize: ?*const fn (data: ?*anyopaque) void = null,
};

/// An ECMAScript Module Record. OWNED (`releaseModuleRecord`).
pub const ModuleRecord = opaque {};

/// An `import()` in flight: the host owns it from `loadImportedModule` until
/// `finishDynamicImport` - or `discardDynamicImport`, when the import's
/// document is destroyed and its promise never settles. Exactly one of the
/// two ends it.
pub const ImportRequest = opaque {};

/// A ModuleRequest Record: a specifier and its `type` import attribute.
pub const ModuleRequest = struct {
    specifier: []const u8,
    type_attribute: ?[]const u8,
};

/// ParseModule's result: a record, or the SyntaxError (OWNED).
pub const ParseResult = union(enum) {
    record: *ModuleRecord,
    parse_error: Owned,
};

/// Evaluate()'s result: completed, rejected with a value, or pending on a
/// promise (top-level await). OWNED values.
pub const ModuleEvaluation = union(enum) {
    completed,
    rejected: Owned,
    pending: Owned,
};

/// HostLoadImportedModule's answer, for Link: the record `request` of
/// `referrer` resolves to, or null (Link fails).
pub const ResolveModule = *const fn (data: ?*anyopaque, referrer: *ModuleRecord, request: ModuleRequest) ?*ModuleRecord;

/// FinishLoadingImportedModule's result for an `import()`.
pub const DynamicImportOutcome = union(enum) {
    module: *ModuleRecord,
    /// The failure to reject with. BORROWED.
    failure: JSValue,
};

/// An Iterator Record (async iteration, ReadableStream.from). OWNED
/// (`releaseIteratorRecord`).
pub const IteratorRecord = opaque {};

/// GetIterator's kind.
pub const IteratorKind = enum { sync, async };

/// IteratorComplete and IteratorValue of an iterator result object.
pub const IteratorResult = struct {
    done: bool,
    value: Owned,
};

/// The steps `iterate` runs for each item; `item` BORROWED for the call.
pub const IterateSteps = *const fn (data: ?*anyopaque, item: JSValue) Error!void;

/// ECMAScript Type(V).
pub const ValueType = enum { undefined, null, boolean, string, symbol, number, bigint, object };

/// A property's attributes, for DefinePropertyOrThrow.
pub const PropertyAttributes = struct {
    writable: bool,
    enumerable: bool,
    configurable: bool,
};

/// WebIDL "create a simple exception" of type T.
pub const SimpleExceptionKind = enum { EvalError, RangeError, ReferenceError, SyntaxError, TypeError, URIError };

/// A TypedArray's element type, or DataView.
pub const ViewType = runtime.arraybuffer_view.ViewType;
pub const ArrayBufferViewDescription = runtime.ArrayBufferViewDescription;

pub const StringConversion = runtime.StringConversion;
pub const StringRecordEntry = runtime.StringRecordEntry;
pub const DictionaryMember = runtime.DictionaryMember;

/// The members a dictionary the specification makes itself always has - a
/// read's `{ done, value }` - by name, in the order they become properties
/// (createDictionaryObject's). A constant of the host's, handed over by its
/// address: an engine finds what it keeps for the names by that address, and
/// reads no name again.
pub const DictionaryShape = extern struct {
    names: [*]const Name,
    count: usize,

    /// One member's name, UTF-8.
    pub const Name = extern struct {
        ptr: [*]const u8,
        len: usize,

        pub fn slice(self: Name) []const u8 {
            return self.ptr[0..self.len];
        }
    };

    /// The most members a shape has.
    pub const max_members = 8;
    /// ... and one of the binding's own, whose values it has by itself: a
    /// matrix's toJSON() names 24.
    pub const max_own_members = 24;

    /// The shape of a dictionary with `members`, all present.
    pub fn of(comptime members: []const []const u8) DictionaryShape {
        if (members.len > max_members) @compileError("a dictionary shape has 1 to 8 members");
        return ofOwn(members);
    }

    /// The binding's own, which no call of the protocol's is given.
    pub fn ofOwn(comptime members: []const []const u8) DictionaryShape {
        comptime {
            if (members.len == 0 or members.len > max_own_members) @compileError("a dictionary shape has 1 to 24 members");
            var names: [members.len]Name = undefined;
            for (members, 0..) |member, i| {
                if (member.len == 0 or member.len > 255 or std.ascii.isDigit(member[0])) @compileError("no shape has a member named '" ++ member ++ "'");
                for (members[0..i]) |before| if (std.mem.eql(u8, before, member)) @compileError("two members are named '" ++ member ++ "'");
                names[i] = .{ .ptr = member.ptr, .len = member.len };
            }
            const all = names;
            return .{ .names = &all, .count = all.len };
        }
    }
};
pub const SerializedWithTransfer = runtime.SerializedWithTransfer;
pub const SerializedForStorage = runtime.SerializedForStorage;
pub const SharedMemory = runtime.SharedMemory;
/// HTML 2.7.1 serializable objects: the engine-neutral records a
/// [Serializable] interface's serialization steps fill and its
/// deserialization steps read, and the pair of steps a generated interface
/// publishes as `serializable_steps` (src/runtime/serialization_record.zig).
pub const SerializationRecord = runtime.SerializationRecord;
pub const DeserializationRecord = runtime.DeserializationRecord;
pub const SerializableSteps = runtime.SerializableSteps;
pub const SerializedAttachments = runtime.SerializedAttachments;
pub const TransferableState = runtime.TransferableState;
pub const TransferableCheck = runtime.TransferableCheck;
pub const WindowOperations = runtime.WindowOperations;
pub const WorkerRealmOptions = runtime.WorkerRealmOptions;
pub const WorkerRealm = runtime.WorkerRealm;
pub const WorkletRealmOptions = runtime.WorkletRealmOptions;
/// A tab, as an operation that is of one names it (`setSystemTimeZone`).
pub const TabScope = runtime.TabScope;
pub const WorkletRealm = runtime.WorkletRealm;
pub const BuiltinFunction = runtime.BuiltinFunction;

/// The process-wide engine: its heap snapshot, when it restores realms from
/// one.
pub const EngineOptions = struct {
    /// The snapshot blob agents are created from (`AgentOptions.from_snapshot`).
    /// BORROWED until `deinitializeEngine`.
    snapshot: ?[]const u8 = null,
    /// The process has the pages of one browsing context group alone, or the
    /// workers of one site (a page's own process, or one of its site's
    /// workers), which end with it. So an agent that goes on past its memory
    /// limit, for it does not hear that it is over, takes the process along as
    /// soon as it has had the room for one more piece
    /// (`HostHooks.scriptExceededMemoryLimit`): else for as long as the engine
    /// has any, for the sake of the pages beside it.
    agents_end_together: bool = false,
    /// The process is one of many, and may be in a container that allows all of
    /// them so many threads and no more: how many the engine may have at the
    /// most for its own work, the agents' not counted. Where the system gives
    /// it none it goes on without, and asks again. Null: as many as it takes by
    /// itself.
    most_threads: ?u32 = null,
    /// The engine itself may start with the first agent that needs it
    /// (`AgentOptions.waits`), for a process whose pages may run no script
    /// (GitHub #1981). What is wrong with the options is said here all the same.
    /// An adapter that does not wait starts here always.
    waits: bool = false,
};

/// How hard the host wants memory back (notifyMemoryPressure).
pub const MemoryPressure = enum {
    /// Nobody wants any: nothing of the agent runs until its host says so, and that may be never (a worker of a page in
    /// the back/forward cache). What it was promised and has no use for is there for others. Nothing is collected.
    rests,
    /// Collect what is cheap to find, when convenient.
    moderate,
    /// Collect everything that can be collected, before returning: the
    /// system is short of memory (a browser's critical memory pressure) -
    /// or, from Crane's Browser today, a page was let go. The engine first
    /// ends the compiles it runs in the background, waiting for the running
    /// ones, so that no compile of a page that went keeps that page through
    /// the collection (on V8: v8_wrapper.cpp endConcurrentCompiles, GitHub
    /// #546).
    critical,
};

/// HTML "obtain an agent".
pub const AgentOptions = struct {
    /// Optional host wake target, BORROWED here; an adapter that uses it takes
    /// one thread-safe reference until the agent begins teardown. Posts only
    /// wake the loop; the agent thread executes work via runEngineTasks.
    engine_task_sink: ?*runtime.TaskSink = null,
    /// [[CanBlock]] - honoured where `can_block_control`.
    can_block: bool,
    /// Create the agent's realms from the engine's snapshot - honoured where
    /// `restores_snapshots`.
    from_snapshot: bool,
    /// BORROWED for the agent's life.
    hooks: *const HostHooks,
    /// Passed to every hook, BORROWED for the agent's life; handed back by
    /// `agentHost`. Its type is only its creator's - a Browser's or worker
    /// host's AgentHost, a test's own struct - so nothing but the code that
    /// made the agent (and the hooks it installed with it) reads it.
    host: ?*anyopaque = null,
    /// The embedder's state for the agent (`HostState`: html's AgentHost,
    /// for every agent a Browser or worker host makes), BORROWED for the
    /// agent's life and handed back by `hostStateOf` - what the DOM and
    /// html read when they reach the agent from a realm or a node. Null (a
    /// test's own agent, whatever its `host`): they find no state, as for an
    /// agent with no host. html sets it and `host` together, to the same
    /// AgentHost (dom.agent_hosts.agentOptions).
    host_state: ?*HostState = null,
    /// What the engine allocates for the agent itself (its caches, what
    /// destroyAgent frees), BORROWED for the agent's life: a Browser's or
    /// worker's heap general allocator. Required - no default - so no agent
    /// is made with an allocator its owner did not choose; a test passes its
    /// own (lane alloc2, queue 169: the default was libc's, a path out of the
    /// hardened heap).
    allocator: std.mem.Allocator,
    /// The host's queue of native objects whose last owner went away
    /// (runtime.gc.DeferredTeardown), BORROWED past the agent's end: the
    /// trees whose counts reached zero (refcount step 7, dom.refcount_teardown).
    /// The host's event loop frees it a slice at a time between tasks, the end
    /// of a realm and the agent's end drain it, `requestGarbageCollection` and
    /// a `.critical` `notifyMemoryPressure` drain it after collecting (inside
    /// a DOM algorithm, at the outermost binding exit). The
    /// adapter counts every binding entry and every native-to-script callback
    /// invocation on its `algorithm_depth`: nothing is freed while it is not
    /// zero, and what is owed meanwhile runs when the outermost binding exit
    /// brings it back to zero - never at a callback's return
    /// (docs/engine-protocol.md, "Deferred teardown"). The queue also carries
    /// what the adapter owes for the wrappers its collector found dead: their
    /// finalizers run at that same outermost exit (and between tasks), and
    /// at a binding's return into a callback's own script only for an object
    /// a script-called constructor made since the innermost callback
    /// invocation began - the adapter keeps the agent's callback clock on
    /// the queue for it (`DeferredTeardown.Callbacks`). The agent's end closes
    /// it. Null (only a test's own agent): an adapter that frees no node from
    /// a collection makes the agent's OWN queue, drained at a requested
    /// collection, at each realm's end and at the agent's end - no event loop
    /// slices it - and freed with the agent (V8 since the wrapper redesign's
    /// P2); an adapter that does not count yet (JavaScriptCore, QuickJS)
    /// frees at the event loop's slices only.
    deferred_teardown: ?*runtime.gc.DeferredTeardown = null,
    /// The agent's clock: the time ECMAScript's Date reads - Date.now(),
    /// `new Date()`, `Date()` - honoured where `host_clock`. A host gives one
    /// when its Browser's clock is not the process's (the testing platform's
    /// virtual clock, platform.BrowserClock). Null, the default: the engine's
    /// own clock, exactly as without this option.
    clock: ?AgentClock = null,
    /// The seed of the agent's non-cryptographic randomness - Math.random -
    /// honoured where `seeded_random`: a host that replays a run gives one
    /// (a Browser's seeded stream, platform.fillBrowserRandom). Per agent,
    /// never per process: an engine's process-wide seed (V8's --random-seed)
    /// would give every agent the same sequence. Null, the default: the
    /// engine's own entropy, exactly as without this option.
    random_seed: ?u64 = null,
    /// Native memory the host's objects of this agent keep alive beside the
    /// engine's heap (runtime.gc.ExternalMemory: a Browser's DOM, given to
    /// its window agent), BORROWED for the agent's life and claimed for the
    /// agent's thread - honoured where `external_memory`. The engine
    /// collects when its own heap grows, and a wrapper of a few dozen bytes
    /// keeps a native tree alive: told how the host's figure changed, at the
    /// adapter's safe points - the binding exit back into script that brings
    /// the agent's DOM-algorithm depth to zero, and each microtask
    /// checkpoint - in steps of `ExternalMemory.report_step`, it collects
    /// when that memory grows too (V8: Isolate::
    /// AdjustAmountOfExternalAllocatedMemory, as Blink reported its DOM
    /// before its unified heap). The agent's end takes back what it
    /// reported. Where `external_memory_at_collection`, the engine is told
    /// the figure less what its collection made dead, before it computes its
    /// next threshold. Null, the default: the engine sees only its own heap.
    external_memory: ?*runtime.gc.ExternalMemory = null,
    /// The agent's memory limit in bytes - the ceiling of its engine heap's
    /// long-lived objects (V8: ResourceConstraints::
    /// set_max_old_generation_size_in_bytes, the per-isolate form of Node's
    /// Worker resourceLimits.maxOldGenerationSizeMb) - honoured where
    /// `memory_limit`. Script that reaches it is killed and the host told
    /// (`HostHooks.scriptExceededMemoryLimit`). Null, the default: the
    /// engine's own ceiling, which it sizes from the machine's memory - the
    /// agent is still killed, not the process, when it reaches that one.
    /// Where the engine keeps every agent's heap in one reservation of the
    /// process (V8's pointer-compression cage), the limit is a ceiling the
    /// agent grows to only as the process's budget for that reservation
    /// grants it: an agent the budget cannot hold is killed the same way,
    /// below its limit, and one it cannot start fails `createAgent` with
    /// OutOfMemory (GH #422).
    memory_limit: ?usize = null,
    /// The agent begins without the engine's half of it - V8: its isolate, and
    /// with the first one of a process its platform - which is made where
    /// something asks for it: the first of its realms that gets its own half
    /// (`WindowRealmOptions.waits`), a script's parse, a client's inspector
    /// (GitHub #1981). Whoever asks need not know. Everything that is the
    /// host's works before: its realms that wait, its queue of teardowns, the
    /// checkpoints of its event loop, of which there is nothing to do, a kill or
    /// an interrupt from another thread, its end. What a start needs of the
    /// process's budget (`memory_limit`) is promised to it here, or
    /// `createAgent` fails as ever; where the engine still cannot be made then,
    /// for the machine has no memory, the agent is killed, and the host told, as
    /// at its limit (`HostHooks.scriptExceededMemoryLimit`).
    ///
    /// False: made here, and an error where it cannot be. For a process that is
    /// to be copied (`holdThreads`), whose copies are to begin with it, and for
    /// a worker, which is there to run a script. An adapter that does not wait
    /// makes it here always.
    ///
    /// Chrome makes its isolate as a page's process starts and Firefox its
    /// runtime with the process; Safari its VM where something first asks for
    /// one (commonVM).
    waits: bool = false,
};

/// A host's wall clock for an agent (AgentOptions.clock): nanoseconds since
/// the Unix epoch. C-shaped, so an adapter can call it from the engine's own
/// clock callback; `context` is BORROWED until destroyAgent returns. Called
/// on the agent's thread, while it runs script.
pub const AgentClock = extern struct {
    context: ?*anyopaque,
    wall_now: *const fn (context: ?*anyopaque) callconv(.c) i64,
};

/// What `HostHooks.importMetaResolve` answers, OWNED (the allocator it was given).
pub const MetaResolution = union(enum) {
    /// The URL, serialized.
    url: []u8,
    /// The message of the TypeError.
    refused: []u8,
};

/// The host's side of the ECMAScript host hooks, installed per agent. A hook
/// whose capability the engine lacks is never called.
pub const HostHooks = struct {
    /// HTML's cross-origin isolated capability of the relevant settings.
    /// Absent means false: shared memory cannot be serialized or received.
    crossOriginIsolatedCapability: ?*const fn (host: ?*anyopaque, realm: Context) bool = null,
    /// HostLoadImportedModule for `import()` [module_scripts]: the host owns
    /// `request` until `finishDynamicImport` or `discardDynamicImport`.
    loadImportedModule: ?*const fn (host: ?*anyopaque, realm: Context, referrer: ImportReferrer, specifier: []const u8, type_attribute: ?[]const u8, request: *ImportRequest) void = null,
    /// HostGetImportMetaProperties [module_scripts]: `import.meta.url` of the
    /// module the host defined as `module_host_defined`. "" when the host no
    /// longer has that script (its document's module map let it go): the
    /// engine then answers the URL ParseModule was given - the script's base
    /// URL - which its record keeps while its module lives.
    importMetaUrl: ?*const fn (host: ?*anyopaque, module_host_defined: *anyopaque) []const u8 = null,
    /// HTML HostGetImportMetaProperties(moduleRecord) steps 4-6
    /// [module_scripts]: import.meta.resolve. The engine makes the builtin
    /// function "resolve" (length 1, not a constructor) beside `url`, and
    /// its steps, given specifier, are "1. Set specifier to ?
    /// ToString(specifier). 2. Let url be the result of resolving a module
    /// specifier given moduleScript and specifier. 3. Return the
    /// serialization of url." Resolving reads only moduleScript's settings
    /// object - `realm`'s - and its base URL, which import.meta.url
    /// serializes: the engine passes those. The result is OWNED
    /// (`allocator`): the URL, or the message of the TypeError "resolve a
    /// module specifier" throws, which the engine makes and throws. Null - the
    /// host has no memory, or no settings object for the realm - is a
    /// TypeError in the engine's words. An engine that does not call this
    /// makes no `resolve` on import.meta.
    importMetaResolve: ?*const fn (host: ?*anyopaque, realm: Context, base_url: []const u8, specifier: []const u8, allocator: std.mem.Allocator) ?MetaResolution = null,
    /// HostPromiseRejectionTracker [promise_rejection_tracking]. `promise`
    /// OWNED. `reason` OWNED: on "reject" the rejection value - the promise's
    /// [[PromiseResult]] from then on, which the host keeps beside the promise
    /// because no operation reads [[PromiseResult]] (JavaScriptCore has none);
    /// null on "handle". `muted`: the running script is a classic script whose
    /// errors are muted, and HTML's step 2 returns: the host fires no event for
    /// this one and tells the agent's inspector alone, as Blink does
    /// (RejectedPromises::Message::Report); an engine calls this for one only
    /// where the realm is registered with an inspector.
    promiseRejectionTracker: ?*const fn (host: ?*anyopaque, realm: Context, promise: Owned, operation: RejectionOperation, reason: ?Owned, muted: bool) void = null,
    /// HTML HostEnqueuePromiseJob step 2.4: a
    /// promise job itself ended with an exception - a capability's reject
    /// function threw, which only a species constructor's own can - and the
    /// host reports it for `realm`'s global object. (What a job's HANDLER
    /// throws never comes here: it rejects the derived promise.) `realm` is
    /// the job's; a job with no realm of its own (whatwg/html #10526) runs
    /// in the engine's choice of one, and is reported for that. `info` is
    /// BORROWED for the call, inside the checkpoint that ran the job: a job
    /// queued after it runs after the host returns. An engine that cannot
    /// tell the place of a thrown value that is no Error gives none ("" and
    /// 0). Not installed: such an exception is dropped.
    reportPromiseJobException: ?*const fn (host: ?*anyopaque, realm: Context, info: *const ErrorInfo) void = null,
    /// HTML "perform a microtask checkpoint" step 5: notify about rejected
    /// promises. After each checkpoint of each of the agent's queues - its
    /// own and, [window_agent_microtask_queues], each window agent's.
    afterMicrotaskCheckpoint: ?*const fn (host: ?*anyopaque, agent: *Agent) void = null,
    /// HostEnsureCanCompileStrings(realm, parameterStrings, bodyString,
    /// codeString, compilationType, parameterArgs, bodyArg)
    /// [code_generation_checks] (HTML 8.1.6.2): whether eval or a Function
    /// constructor in `realm` may compile `compilation.code_string`.
    /// `.blocked`: the engine throws an EvalError in `realm` and compiles
    /// nothing. A verdict, never a replacement source: CSP 4.4.1 step 2.4.3
    /// throws when the default policy changes the string, so an allowed
    /// compilation compiles codeString as it is. The host may run script (a
    /// Trusted Types default policy) and leaves no exception pending (step
    /// 2.4.2: a throw there is the EvalError the verdict carries). Called
    /// for every compilation from a string in a realm of an agent that has
    /// the hook - before any policy exists as much as after - so it costs
    /// every eval and Function call one host call.
    ensureCanCompileStrings: ?*const fn (host: ?*anyopaque, realm: Context, compilation: *const StringCompilation) StringCompilationVerdict = null,
    /// HostGetCodeForEval(argument) [code_generation_checks] (HTML 8.1.6.3):
    /// the code of an eval argument that is an object - a TrustedScript's
    /// data - OWNED (`allocator`), or null for "no-code": eval then returns
    /// the argument unchanged, compiling and checking nothing. `argument`
    /// BORROWED for the call. Runs no script.
    getCodeForEval: ?*const fn (host: ?*anyopaque, realm: Context, argument: JSValue, allocator: std.mem.Allocator) ?[]u8 = null,
    /// HostEnsureCanCompileWasmBytes(realm) [code_generation_checks]
    /// (WebAssembly JS API; CSP 4.5.1): whether WebAssembly bytes may be
    /// compiled in `realm`. False: the engine throws a
    /// WebAssembly.CompileError (a compile that returns a promise rejects
    /// with one).
    ensureCanCompileWasmBytes: ?*const fn (host: ?*anyopaque, realm: Context) bool = null,
    /// The ECMAScript agent cluster of `realm`'s agent, as HTML allocates
    /// them (8.1.2 "obtain a similar-origin window agent", "obtain a
    /// worker/worklet agent"): an opaque key, equal for two realms exactly
    /// when their agents are in one agent cluster, and never 0. Called on
    /// `realm`'s own thread, while serializing a value bound to its agent
    /// cluster - a WebAssembly.Module's [[AgentCluster]] (WebAssembly Web API
    /// section 3, serialization step 3) - and while deserializing one, whose
    /// step 3 throws a "DataCloneError" DOMException when targetRealm's
    /// agent cluster is another. Runs no script. Not installed (or for an
    /// agent the host keeps no clusters for): no realm of the agent names an
    /// agent cluster, and nothing is checked.
    agentClusterOf: ?*const fn (host: ?*anyopaque, realm: Context) u64 = null,
    /// The partition of `realm`'s scripts: an engine that keeps what a text compiled to, for the next script of the same text
    /// (`ScriptHostDefined`), hands it to a script of another realm only where the two realms' partitions are the same bytes.
    /// So a page cannot learn what another site's page has run from how long its own copy takes to compile. Asked before each
    /// compile - a script's, a module's, an event handler's - on the agent's thread, and BORROWED until the host runs again.
    /// Runs no script. Null, and "": no partition that the host can name, and the realm shares with nobody, nor do its scripts
    /// among themselves; not installed: so it is for every realm of the agent.
    ///
    /// A host's answer is the origin and the top-level site together. No standard says it, since no standard has such a cache.
    /// Gecko's key is the partitioned principal, which is both (dom/script/SharedScriptCache.cpp ScriptHashKey::KeyEquals, in a
    /// process of one site); Blink has no key and keeps V8's cache apart by its processes, one for a site, whichever site is at
    /// the top; JavaScriptCore's has the host name of the script's own URL (parser/SourceCodeKey.h), and nothing of the page,
    /// in a process that a page shares with its frames of other sites. Crane has all of a Browser's tabs in one agent, so it
    /// needs a key, and Gecko's says the most.
    scriptPartition: ?*const fn (host: ?*anyopaque, realm: Context) ?[]const u8 = null,
    /// HTML 3.2.3 "HTML element constructors" [html_constructor]: the
    /// overridden constructor steps of an [HTMLConstructor] interface (its
    /// generated `Meta.html_constructor`), split across the seam - two host
    /// calls, the engine's steps around them:
    ///
    /// - The engine: step 1 (NewTarget equal to the active function object
    ///   is a TypeError), and a call without `new` is a TypeError (step 5
    ///   would make it one).
    /// - `HTMLConstructorHooks.resolve`, the host: steps 2-8 - the registry,
    ///   the definition whose constructor is NewTarget, the active function
    ///   object's check, isValue.
    /// - `HTMLConstructorHooks.finish`, the host: step 9 (a new element,
    ///   steps 9.1-9.9) or steps 12, 13 and 15 (the construction stack's last
    ///   entry, replaced by the already constructed marker), as
    ///   `HTMLConstructed` says.
    /// - The engine: the element's wrapper gets the prototype (step 9.1's,
    ///   and step 14's [[SetPrototypeOf]]) and is the construction's result
    ///   (steps 9.10 and 16).
    ///
    /// THE ADAPTER OWNS the construction's receiver and steps 10-11 -
    /// Get(NewTarget, "prototype") with the GetFunctionRealm fallback, where
    /// author script may run (a getter, a Proxy's get trap) - and WHEN it
    /// does them is the adapter's documented choice (the user, 2026-11-21:
    /// "I want to make this the responsibility of the js engine protocol"):
    /// in the spec's order, between `resolve` and `finish` (after every
    /// check of steps 1-8; for a definition whose construction stack is
    /// empty, step 9.1's "internally create a new object implementing the
    /// interface" reads the same prototype at the same point), or before
    /// `resolve`, where the engine makes a receiver with NewTarget's prototype
    /// before any constructor steps run. Whichever it is, no author script
    /// runs between `resolve` and `finish` but those steps' own.
    ///
    /// - V8 (engines/v8/binding_plumbing.zig constructHTMLElement): before
    ///   `resolve`, Chrome's order - V8 reads NewTarget.prototype when it
    ///   makes an API function's receiver (builtins-api.cc
    ///   HandleApiCallHelper: ApiNatives::InstantiateObject -> JSFunction::
    ///   GetDerivedMap), and `resolve` and `finish` run back to back after.
    ///   custom-elements/HTMLElement-constructor-customized-builtins.html is
    ///   Chrome's 0/2 (Firefox 160, in spec order, 2/2; Safari 27.2 ships no
    ///   customized built-ins).
    /// - JavaScriptCore's C API hands a JSObjectCallAsConstructorCallback no
    ///   new.target (`html_constructor` is unsupported there); a JS shim that
    ///   passes new.target to the construct steps - a derived class, whose
    ///   [[Construct]] makes no receiver - would give it the spec's order
    ///   (lane blk7's handoff: tmp/plans/lane-blk7-handoff.md).
    ///
    /// Not installed: an [HTMLConstructor] interface constructs as its own
    /// constructor does (HTMLElement makes a plain element), with NewTarget's
    /// prototype.
    htmlConstructor: ?HTMLConstructorHooks = null,
    /// WebAssembly Web API 2, "compile a potential WebAssembly response"
    /// [webassembly_streaming], split across the seam as browsers split it
    /// (Blink's WasmResponseExtensions, SpiderMonkey's ConsumeStreamCallback,
    /// JSC's GlobalObjectMethodTable::compileStreaming): the engine does step
    /// 1, step 2's reaction to `source` - a rejection rejects returnValue
    /// without this hook - and steps 2.9.1-2.9.2, asynchronously compiling
    /// the bytes and resolving returnValue (instantiateStreaming then
    /// instantiates the module). The host does steps 2.1-2.8 - the Response,
    /// its Content-Type, CORS-same-origin and ok status checks, and consuming
    /// its body - and hands the body's bytes over through
    /// `appendWebAssemblyResponseBytes`, then `finishWebAssemblyResponse`, or
    /// rejects returnValue with `abortWebAssemblyResponse`.
    ///
    /// Called when `source` fulfills: on the agent's thread, inside a
    /// microtask. `realm`: the current realm of the compileStreaming or
    /// instantiateStreaming call. `source`: unwrappedSource, BORROWED for the
    /// call - any value; one that is not a Response is the host's TypeError.
    /// `compilation`: OWNED by the host from this call until it ends it with
    /// exactly one finishWebAssemblyResponse or abortWebAssemblyResponse - at
    /// the latest when `realm` ends: a promise reaction in `realm` that holds
    /// it ends with the realm (its `dropped` end is where an abort with no
    /// reason belongs). What the host has not ended when `realm` ends is
    /// ended by the engine without settling, and the host's later end only
    /// frees it; what it has not ended when the agent ends is freed by the
    /// engine, and the host must not touch it after.
    ///
    /// Not installed: the engine does not define the two functions.
    compilePotentialWebAssemblyResponse: ?*const fn (host: ?*anyopaque, realm: Context, source: JSValue, compilation: *WebAssemblyResponseCompilation) void = null,
    /// Long Animation Frames 4.1: "record timing info for user callback"
    /// given F and relevant settings, inserted into WebIDL "invoke a callback
    /// function" once it has both - and, the integrator's ruling R2 (11:12 AM
    /// ET 2026-11-28), into "call a user object's operation" too, as Blink's
    /// CallbackInvokeHelper::CallInternal fires probe::InvokeCallback for
    /// callback functions and callback interfaces alike
    /// (third_party/blink/renderer/bindings/core/v8/callback_invoke_helper.cc).
    /// Every invoke*/construct*/callUserObjectOperation* operation calls it
    /// for a callback it is about to run, after the callback's realm is
    /// known to be runnable and before the call: `relevant_realm` is F's (or
    /// O's) associated realm - relevant settings' realm; `identifier` the
    /// callback type's identifier as the caller gave it ("" for none);
    /// `callback` BORROWED for the call - the function that is about to run
    /// (for a callback interface, X: O, or the operation O's property gave).
    /// Runs no script; called on the agent's thread with no microtask
    /// checkpoint possible. Not called for a callback that is not run (not
    /// callable, a realm whose Document is not fully active). Not installed:
    /// nothing is called.
    recordTimingInfoForUserCallback: ?*const fn (host: ?*anyopaque, relevant_realm: Context, identifier: []const u8, callback: JSValue) void = null,
    /// Long Animation Frames 4.1: "record timing info for promise resolver"
    /// given p and "resolve-promise" or "reject-promise", prepended to WebIDL
    /// "resolve a promise" and "reject a promise" - `resolvePromise` and
    /// `rejectPromise` call it first, for a promise not yet collected.
    /// `realm` is p's relevant realm. Runs no script. Not installed: nothing
    /// is called. WebIDL "a promise resolved with" / "a promise rejected
    /// with" (`createResolvedPromise`, `createRejectedPromise`) is not
    /// "resolve a promise" and calls no hook, as Blink's ScriptPromise::
    /// CastUndefined and RejectWith* never reach WillHandlePromise.
    recordTimingInfoForPromiseResolver: ?*const fn (host: ?*anyopaque, realm: Context, kind: PromiseResolverKind) void = null,
    /// HTML 8.1.4.5 "Killing scripts" [memory_limit]: `agent`'s script
    /// reached the agent's memory limit (AgentOptions.memory_limit, or the
    /// engine's own ceiling, or what the process's budget for the engine's
    /// one heap reservation could grant it - GH #422), and the engine has
    /// aborted it without an
    /// exception - for good: from now on every script, callback and
    /// microtask the host asks the agent to run is aborted before its first
    /// statement, and the agent's end drops its microtask queues unrun. The
    /// agent is dead; its host ends it (a Browser crashes: every document of
    /// the agent goes, as a renderer process's crash takes the tabs it ran;
    /// a worker host kills the worker). Called once per agent.
    ///
    /// RECORD AND POST ONLY. It is called on the agent's thread from inside
    /// the engine's collection that found the limit, or as the script goes on
    /// after the piece that took its heap past it: it must not run
    /// script, enter or leave a realm, call any operation of the protocol,
    /// allocate on the engine's heap, or wait for anything another thread
    /// may hold. Setting a flag, waking a loop and posting a task are all it
    /// may do, but for one: where the process is the agent's alone, it may end
    /// that, all at once. Not installed: the agent is killed all the same, and
    /// its host finds out only from its script ending abruptly.
    scriptExceededMemoryLimit: ?*const fn (host: ?*anyopaque, agent: *Agent) void = null,
};

/// Which WebIDL algorithm settles a promise (HostHooks.
/// recordTimingInfoForPromiseResolver): Long Animation Frames'
/// ScriptInvokerType "resolve-promise" and "reject-promise".
pub const PromiseResolverKind = enum { resolve, reject };

/// One "compile a potential WebAssembly response" (WebAssembly Web API 2) in
/// progress, from HostHooks.compilePotentialWebAssemblyResponse to the
/// host's finishWebAssemblyResponse or abortWebAssemblyResponse.
pub const WebAssemblyResponseCompilation = opaque {};

/// HostHooks.htmlConstructor: the host's two parts of HTML 3.2.3 "HTML
/// element constructors", in the order HostHooks.htmlConstructor gives.
pub const HTMLConstructorHooks = struct {
    /// Steps 2-8. `realm`: the current realm - the active function object's;
    /// its global's associated Document is step 4's and step 9.2's.
    /// `new_target`: NewTarget, BORROWED for the call - compared by identity
    /// (`sameValue`) with the active custom element constructor map's keys
    /// and the definitions' constructors. `interface`: the active function
    /// object's interface identifier ("HTMLElement", "HTMLParagraphElement"),
    /// static. Runs no script and leaves nothing pending.
    ///
    /// Errors: `error.TypeError` (steps 5, 7.1 and 8.2) - the engine throws a
    /// TypeError of `realm`; any other error the engine throws as the binding
    /// throws a member's.
    resolve: *const fn (host: ?*anyopaque, realm: Context, new_target: JSValue, interface: []const u8) Error!HTMLConstructorResolution,
    /// Step 9, or steps 12, 13 and 15, for what `resolve` answered in the
    /// same construction - in the same `realm`, with the same `interface`;
    /// the engine's steps 10-11 come before it (between the two calls, or
    /// before `resolve`: HostHooks.htmlConstructor). Runs no script and
    /// leaves nothing pending. Errors: `error.TypeError` (step 13), and as `resolve`'s.
    finish: *const fn (host: ?*anyopaque, realm: Context, resolution: HTMLConstructorResolution, interface: []const u8) Error!HTMLConstructed,
    /// Steps 2-9 at once, for a call whose every answer the host has already:
    /// `new_target`, BORROWED for the call, is a class that `constructsPlainly`
    /// in its realm - so step 1 finds nothing, and steps 10-11 found what the
    /// class's `prototype` always is - and `realm`'s document has made an
    /// element of its definition before, an autonomous custom element's, with
    /// no construction of the class under way. The new element, held as
    /// `HTMLConstructed.created` is. Null, with nothing done, for any other
    /// call: `resolve` and `finish` are asked. Runs no script, leaves nothing
    /// pending and starts no collection. Not installed: they always are.
    another: ?*const fn (host: ?*anyopaque, realm: Context, new_target: JSValue, interface: *const runtime.VTable) ?*Instance = null,
};

/// What HTMLConstructorHooks.resolve decided (steps 2-8), handed back to
/// `finish` in the same construction: the host's own records, opaque to the
/// engine - the registry (step 2-4's) and the definition (step 5's). The
/// engine keeps the resolution only between those two calls; between them
/// author script may run (steps 10-11, in an adapter that does them there),
/// but nothing it does frees either
/// record before the construction ends - a registry lives while its
/// document or an entry of the active custom element constructor map holds
/// it, its definitions while it does, and a collected platform object is
/// freed from the event loop, never inside script.
pub const HTMLConstructorResolution = struct {
    registry: *anyopaque,
    definition: *anyopaque,
};

/// What HTMLConstructorHooks.finish hands the engine: the element the
/// [HTMLConstructor] construction results in.
pub const HTMLConstructed = union(enum) {
    /// Step 9, the definition's construction stack empty: step 9.1's new
    /// object implementing the hooks' `interface`, steps 9.2-9.9 done. OWNED,
    /// handed to the engine: it wraps it with the prototype of steps 10-11
    /// (step 9.1's "internally create a new object implementing the
    /// interface" given NewTarget), and from then the wrapper holds it, as any
    /// constructor's result; if the wrapping fails the engine destroys it.
    created: *Instance,
    /// Steps 12, 13 and 15: the construction stack's last entry - the
    /// element being upgraded - BORROWED (the stack and its tree hold it),
    /// its entry already replaced by the already-constructed marker. The
    /// engine does step 14, [[SetPrototypeOf]] to the prototype of steps
    /// 10-11, on its wrapper (the one it has, else a new one), and step 16:
    /// that wrapper is the construction's result.
    upgrading: *Instance,
};

/// HostEnsureCanCompileStrings's compilationType (Dynamic Code Brand Checks;
/// HTML 8.1.6.2) as an engine reports it. Direct and indirect eval are one
/// value: no engine API tells them apart, and neither CSP 4.4.1 nor Trusted
/// Types reads the difference. "TIMER" is not here: a timer's string
/// handler is compiled by the host, which runs that check itself.
pub const StringCompilationType = enum {
    /// PerformEval: CSP's compilationSink "eval".
    eval,
    /// CreateDynamicFunction (the Function, AsyncFunction,
    /// GeneratorFunction and AsyncGeneratorFunction constructors):
    /// compilationSink "Function".
    function,
};

/// What HostEnsureCanCompileStrings is given, as far as the host reads it.
pub const StringCompilation = struct {
    compilation_type: StringCompilationType,
    /// codeString, UTF-8, BORROWED for the call. For eval, the argument
    /// string (or the code `getCodeForEval` gave for an object). For a
    /// constructor, CreateDynamicFunction's sourceString: "<prefix>
    /// anonymous(" + P + "\n) {" + LF + body + LF + "}".
    code_string: []const u8,
    /// Whether bodyArg and every one of parameterArgs are code-like -
    /// TrustedScript objects (CSP 4.4.1 steps 2.2-2.3, isTrusted). An engine
    /// that cannot see the arguments says false.
    arguments_are_code_like: bool,
};

/// HostEnsureCanCompileStrings's answer.
pub const StringCompilationVerdict = enum { allowed, blocked };

/// What the host defines of a script or a module for the import()s in it - the part of its [[HostDefined]] that
/// HostLoadImportedModule reads of a referencing script: the base URL and the fetch options. Bytes that the engine keeps with
/// the script, as long as anything the script made can run, and reads nothing in. Two scripts of one agent with the same text,
/// URL, position, muted-errors flag and bytes may be one compiled script, whichever documents of one partition they are of
/// (`HostHooks.scriptPartition`; GitHub #1973): so they say what an import() asks, and never who asks, such as an address.
/// Blink's are its ReferrerScriptInfo's fields.
pub const ScriptHostDefined = []const u8;

/// HostLoadImportedModule's referrer: what the host defined of the script or
/// module whose `import()` this is, or none.
pub const ImportReferrer = union(enum) {
    /// A classic script's `host_defined` (runClassicScript,
    /// evaluateClassicScript*) or a module's `referrer` (parseModule), BORROWED for the call: the host resolves against the
    /// base URL it names.
    script: ScriptHostDefined,
    /// [[ScriptOrModule]] is null (an event handler, eval, a timer's string
    /// handler): the host uses the current settings object's API base URL.
    realm,
};

/// HostPromiseRejectionTracker's operation.
pub const RejectionOperation = enum { reject, handle };

/// The global `this` of a new Window realm.
pub const GlobalThis = union(enum) {
    /// A new WindowProxy.
    new_window_proxy,
    /// The WindowProxy of a realm this one replaces (a navigation that makes
    /// a new Window) [reuse_window_proxy].
    window_proxy_of: Context,
};

/// The host's answers about the origin of a Window realm that has ended
/// (WindowRealmOptions.ended_origin).
pub const EndedOrigin = struct {
    /// The origin of `realm`'s settings object as bytes of the host's own
    /// form: everything "same origin-domain" compares. Asked once, as the
    /// realm ends, its Window and document still whole; runs no script.
    /// OWNED by the engine, in `allocator`, until it has copied them. Null:
    /// the origin is not known, and the realm's functions are refused.
    record: *const fn (host: ?*anyopaque, realm: Context, allocator: std.mem.Allocator) ?[]u8,
    /// IsPlatformObjectSameOrigin for a current realm that has ended, whose
    /// `record` was `origin` (BORROWED for the call). `host` and `object` are
    /// `is_platform_object_same_origin`'s.
    is_platform_object_same_origin: *const fn (host: ?*anyopaque, origin: []const u8, object: *Instance) bool,
};

/// HTML "create a new realm" with a Window global.
pub const WindowRealmOptions = struct {
    /// The agent to create the realm in. BORROWED; it outlives the realm.
    agent: *Agent,
    /// For the realm's runtime state.
    allocator: std.mem.Allocator,
    /// Restore the realm from the engine's snapshot - honoured where
    /// `restores_snapshots`; a restore that fails falls back to afresh.
    from_snapshot: bool,
    /// The host's timers, shared by every realm of the agent.
    timer: ?runtime.TimerInterface,
    /// The host's event loop, recorded in the realm record for host
    /// algorithms that queue tasks (streams, Blob); shared by every realm of
    /// the agent. The engine stores it and never runs it.
    event_loop: ?runtime.EventLoop = null,
    /// The realm's origin, serialized; null for an opaque one.
    origin: ?[]const u8 = null,
    global_this: GlobalThis = .new_window_proxy,
    /// The engine's half of the realm may wait until something asks for it: a
    /// script, a handler, a client, another realm that reaches for the Window
    /// (GitHub #1981). The realm is returned with its Window, and whoever has it
    /// need not know: every operation makes what it needs, and `hasEngine` is
    /// true. The operations that end something - an object, an edge, the realm -
    /// make nothing. `create_global_object` is called at once then, with
    /// undefined for the global this value, and the engine binds the Window to
    /// its global as it makes that. An engine may make the realm at once.
    waits: bool = false,
    /// A realm that waited has the engine's half now, and nothing has run in it:
    /// told once, before whoever asked goes on. Where the host makes it known to
    /// an inspector, as Blink does from the making of each context
    /// (LocalWindowProxy::Initialize, MainThreadDebugger::ContextCreated).
    engine_made: ?*const fn (realm: Context, host: ?*anyopaque) void = null,
    /// The realm of the navigable's parent - an iframe's container document's
    /// window - or null for a top-level one. A realm with a parent does not
    /// share engine-level access with it: every access from another realm to
    /// its WindowProxy or a Location asks `is_platform_object_same_origin`
    /// [cross_origin_objects]. It ends when the parent ends if it has not
    /// already. Like every Window realm (`createWindowRealm`), it is entered
    /// only for the calls that run in it.
    ///
    /// For `auxiliary = true` it names the realm's CREATOR - the realm whose
    /// script made it (window.open's entry realm, or a popup's previous realm
    /// when the popup navigates) - read during creation only: the realm takes
    /// its window operations from it, and is made as a frame's is. It is no
    /// child of it. BORROWED for the call.
    parent: ?Context = null,
    /// The realm is an auxiliary navigable's: a popup's - window.open's new
    /// top-level traversable, or one a link's or a form's target made. HTML's
    /// top-level traversables belong to the user agent, not to the window
    /// that opened them (7.3.1.2), and window.opener is a reference to the
    /// opener browsing context that goes when that context goes - nothing
    /// about the opener's lifetime ends a popup (Blink: a popup's frame is the
    /// main frame of its own Page, OpenedFrameTracker clears the opener on
    /// detach). So an auxiliary realm is a top-level realm with no parent
    /// edge (`parent` is its creator only).
    ///
    /// CONTRACT, for every adapter with [reuse_window_proxy] (the integrator,
    /// 2026-11-14, from lane rep1 batch 2): A realm's end never ends an
    /// auxiliary realm: a popup's realm ends only when its own navigable is
    /// destroyed or its Browser ends (destroyWindowRealm, called by the host
    /// for that realm). A frame's realm (false, the default) is destroyed
    /// with its parent's document.
    auxiliary: bool = false,
    /// The Browser the realm belongs to (runtime.BrowserScope,
    /// docs/instances.md): the engine records it as the realm's
    /// `ContextData.browser_scope` as soon as the realm exists - before
    /// `create_global_object` - so every platform object of the realm, its
    /// Window first, comes from that Browser's slab and arena. A frame
    /// passes its parent's. BORROWED: the Browser outlives its realms. Null
    /// for a realm no Browser made (a unit test's): its objects come from the
    /// standalone scope (runtime.initializeRuntime). The realm's testing
    /// APIs follow it too: a namespace codegen marks `testing_only`
    /// (TestUtils) is installed only where ContextData.exposesTestUtils()
    /// says so, before the realm's script runs (GitHub #601) - in every
    /// realm the adapter makes, a worker's (its host records its Browser
    /// scope in `on_realm`) and an isolated world's included.
    browser_scope: ?*runtime.BrowserScope = null,
    /// HTML "create a new realm", the customization for the global object:
    /// the host makes the realm's Window. `global_this` is BORROWED until
    /// destroyWindowRealm: the host's Window may keep it as the global it is
    /// bound to, and must not release it. On null the engine undoes the realm
    /// and fails.
    create_global_object: *const fn (realm: Context, global_this: JSValue, host: ?*anyopaque) ?*Instance,
    /// HTML IsPlatformObjectSameOrigin, for the WindowProxy and Location
    /// cross-origin checks [cross_origin_objects]: whether the current
    /// settings object's origin is same origin-domain with the origin of
    /// `object`'s relevant settings object. `current` is the current realm.
    /// `object` is the realm's Window or a Location, BORROWED for the call.
    /// Asked on every access from another realm, never cached: a document's
    /// domain changes at any time. Null: every realm reaches this one's
    /// WindowProxy and Location as a same-origin one would.
    is_platform_object_same_origin: ?*const fn (host: ?*anyopaque, current: Context, object: *Instance) bool = null,
    /// The same question for a current realm that has ended
    /// [cross_origin_objects]: script may hold a function of a page that was
    /// navigated away, and the origin of its settings object outlives the
    /// page. The engine keeps the `record` for as long as script can hold
    /// one. Null: a realm that ended is refused wherever
    /// `is_platform_object_same_origin` would be asked.
    ended_origin: ?*const EndedOrigin = null,
    /// HTML 7.1.3.3 "check if an access between two browsing contexts should
    /// be reported" [window_access_reporting], where Chromium runs it
    /// (DOMWindow::ReportCoopAccess, from the bindings of Window's
    /// [CrossOrigin] members - make_report_coop_access - its anonymous
    /// indexed and named getters and its opener setter): script in realm
    /// `accessor`, the incumbent realm, used `property` of `window`, this
    /// realm's Window - the name of a CrossOriginProperties(Window) member,
    /// or "indexed", "named" or "opener". Asked on each such use from
    /// another realm, same origin or not, before the member's steps run. The
    /// host only queues reports: it must not run script or throw. `window`
    /// is BORROWED for the call and `property` is static. Not asked while
    /// the realm's Browser (`browser_scope`) has not started its access
    /// monitoring (runtime.BrowserScope.window_access_monitored: Chromium's
    /// early return on a window with no CoopAccessMonitor); a realm of no
    /// Browser is always asked. Null: no access is reported.
    report_window_access: ?*const fn (host: ?*anyopaque, accessor: Context, window: *Instance, property: []const u8) void = null,
    host: ?*anyopaque = null,
    /// Whether the realm's environment settings object is a secure context
    /// (HTML 8.1.3.5), as the host decides it for the document the realm is
    /// made for (html.secure_context.ofDocument). The realm records it
    /// (ContextData.secure_context); with false it exposes no [SecureContext]
    /// interface object or member (WebIDL 3.3.13). True, the default, keeps
    /// every construct exposed, as before.
    secure_context: bool = true,
    /// What the tab that the realm is made for emulates, now. The realm
    /// records it (ContextData.emulates); its objects have the members that
    /// codegen keeps off every other page's (`emulated_properties`; GitHub
    /// #145): with touch the touch events' handlers (Touch Events, "expose
    /// legacy touch event APIs"), on a phone `orientation` and its handler.
    emulates: runtime.Emulates = .{},
    /// HTML "create a new realm" step 5: whether the agent cluster of the
    /// agent the realm is made in has a cross-origin isolation mode other
    /// than "none" ("logical" or "concrete") - a Window's: its browsing
    /// context group's mode ("obtain a similar-origin window agent" step 6.2).
    /// False: once the global object exists, the engine performs
    /// ! global.[[Delete]]("SharedArrayBuffer") - which succeeds (step 5.3's
    /// assertion) - so script reaches the constructor only through
    /// `new WebAssembly.Memory({ shared:true, initial:0, maximum:0 }).buffer.constructor`.
    /// True: the global keeps it. No default: every caller decides (a
    /// default would keep the constructor wherever a caller forgot).
    agent_cluster_cross_origin_isolated: bool,
    /// [window_agent_microtask_queues] The key of the similar-origin window
    /// agent the realm is made in - HTML "obtain a similar-origin window
    /// agent": its agent cluster in its browsing context group, keyed by site
    /// (or by origin when origin-keyed) - as html.agent_clusters computes it
    /// before the realm exists. HTML gives each window agent its own event
    /// loop and so its own microtask queue: Window realms of one engine agent
    /// made with the same nonzero key share one queue, and realms with
    /// different keys never do, so a checkpoint that a termination ends
    /// discards only its own window agent's jobs (Blink: one
    /// v8::MicrotaskQueue per WindowAgent, passed to every context of its
    /// windows - LocalWindowProxy::CreateContext). 0: the queue of `parent`
    /// (a frame's parent, a popup's creator) when given, else the engine
    /// agent's own - what the host passes when it cannot tell (an opaque
    /// origin, which may share its creator's), never splitting realms that
    /// may reach each other synchronously, and what unit tests get. The
    /// realm records the key it ends up with (ContextData.agent_cluster).
    /// Ignored where the capability is unsupported.
    agent_cluster: u64 = 0,
};

/// An agent's heap, for the diagnostics tier.
pub const HeapStatistics = struct {
    used: usize,
    total: usize,
    external: usize,
    realm_count: usize,
    detached_realm_count: usize,
};

/// One of the adapter's own counters, for the diagnostics tier. `name` is
/// static.
pub const Counter = struct {
    name: []const u8,
    value: i64,
};

// ============================================================================
// Capabilities (design section 3)
// ============================================================================

/// How an engine has a capability.
pub const Support = enum {
    /// The engine does it.
    native,
    /// The adapter builds it on the engine's public API; its deviations are
    /// listed at the adapter's constant.
    emulated,
    /// The host takes the declared fallback.
    unsupported,
};

/// What an engine can do that another cannot - each a declared deviation,
/// never a silent one.
pub const Capabilities = struct {
    /// ECMAScript modules. Unsupported: `<script type=module>` fires `error`
    /// and `import()` rejects with a TypeError.
    module_scripts: Support,
    /// HostPromiseRejectionTracker and [[PromiseIsHandled]]. Unsupported: no
    /// `unhandledrejection` / `rejectionhandled` events.
    promise_rejection_tracking: Support,
    /// A WindowProxy distinct from the global, kept across navigations.
    /// Unsupported: a navigation that makes a new Window gives
    /// `contentWindow` a new identity.
    reuse_window_proxy: Support,
    /// Microtask checkpoints at HTML's points. Unsupported: they happen when
    /// the engine's outermost call returns, and report-before-checkpoint
    /// ordering is not guaranteed.
    microtask_checkpoint_control: Support,
    /// ECMAScript GetFunctionRealm. Unsupported: a callback's realm is the one
    /// recorded when it was converted.
    exact_function_realm: Support,
    /// Realms restored from a heap snapshot. Unsupported: every realm is
    /// created afresh.
    restores_snapshots: Support,
    /// An agent's [[CanBlock]] set by the host. Unsupported: the engine's
    /// default.
    can_block_control: Support,
    /// Diagnostics for tools, never for spec code. Unsupported: the
    /// diagnostics tier reports nothing.
    heap_statistics: Support,
    heap_snapshots: Support,
    diagnostic_counters: Support,
    /// HTML "abort a running script" from another thread
    /// (`abortRunningScript`). Unsupported: a script that never returns holds
    /// its agent's thread until something outside the process ends it.
    script_abort: Support,
    /// A host on another thread reaches the agent's running script between
    /// two of its steps (`requestInterrupt`). Unsupported: what the host
    /// asks waits for the script to return.
    script_interrupt: Support,
    /// The engine says what it does of its own while a client records a trace
    /// (`startTrace`): its collections, and where the agent's scripts are from
    /// moment to moment. Unsupported: a trace has neither.
    agent_tracing: Support,
    /// The host ends an agent for good from any thread (`killAgent`): the
    /// script running now is terminated and none of the agent's runs again,
    /// as a browser terminates a renderer process at shutdown. Unsupported:
    /// the host stops at its next task boundary instead, and a script that
    /// never returns holds the agent's thread.
    agent_kill: Support,
    /// One microtask queue per similar-origin window agent
    /// (`WindowRealmOptions.agent_cluster`): HTML gives each window agent an
    /// event loop of its own, and so a microtask queue of its own, while the
    /// engine runs every Window realm of a Browser in one agent. Unsupported:
    /// every realm of an engine agent shares one queue - a checkpoint that a
    /// termination ends discards every window agent's queued jobs, and a
    /// realm's "clean up after running script" runs them all.
    window_agent_microtask_queues: Support,
    /// HostEnsureCanCompileStrings, HostGetCodeForEval and
    /// HostEnsureCanCompileWasmBytes reach the host (HostHooks).
    /// Unsupported: eval, the Function constructors and WebAssembly
    /// compilation are never checked - CSP script-src without 'unsafe-eval'
    /// or 'wasm-unsafe-eval', and Trusted Types' eval sink, are not
    /// enforced. A security-relevant difference, declared.
    code_generation_checks: Support,
    /// HTML 3.2.3 "HTML element constructors": an [HTMLConstructor]
    /// interface's construction reaches the host (HostHooks.htmlConstructor)
    /// with NewTarget. Unsupported: the interfaces construct as their own
    /// constructors do - a custom element class cannot construct, nor an
    /// element upgrade run its constructor (JavaScriptCore's public C API
    /// hands a JSObjectCallAsConstructorCallback no NewTarget).
    html_constructor: Support,
    /// HTML 7.2.1 "cross-origin objects": the engine runs the WindowProxy's
    /// and Location's cross-origin internal methods - IsPlatformObjectSameOrigin
    /// through WindowRealmOptions.is_platform_object_same_origin on every
    /// access from another realm, CrossOriginGet / CrossOriginSet /
    /// CrossOriginGetOwnPropertyHelper / CrossOriginOwnPropertyKeys, the
    /// cached cross-origin functions, and WebIDL's "perform a security check"
    /// for a cross-origin `this`. Unsupported: the engine runs no such check;
    /// the host keeps its own in the members that need one (Window's
    /// `document`), and every other property of another realm's WindowProxy
    /// or Location is reached as a same-origin one would be. A
    /// security-relevant difference, declared.
    cross_origin_objects: Support,
    /// HTML 7.1.3.3 access reports: the engine calls
    /// WindowRealmOptions.report_window_access when script in another realm
    /// uses one of a Window's cross-origin accessible members, its indexed
    /// or named getter, or its opener setter (Chromium's
    /// DOMWindow::ReportCoopAccess). Unsupported: no access is reported -
    /// Cross-Origin-Opener-Policy-Report-Only makes no access reports and no
    /// "coop-access-violation" report reaches a ReportingObserver.
    window_access_reporting: Support,
    /// WebAssembly Web API section 2, "Streaming Module Compilation and
    /// Instantiation": the engine defines `WebAssembly.compileStreaming` and
    /// `WebAssembly.instantiateStreaming` in the realms of an agent with
    /// `HostHooks.compilePotentialWebAssemblyResponse`, and hands that hook
    /// each Response a call's source fulfills with. Unsupported: the two
    /// functions are absent (JavaScriptCore's public C API has no streaming
    /// hook - WebKit's compileStreaming is the private GlobalObjectMethodTable
    /// - and QuickJS has no WebAssembly).
    webassembly_streaming: Support,
    /// The adapter marks every instance it binds an engine object to - a
    /// wrapper, a constructed `this`, a realm's global object - with
    /// runtime.instance_lifecycle.markWrapped, on every path that binds one,
    /// before any step of the bind can fail; and it marks the binding gone
    /// (instance_lifecycle.markWrapperGone) only when it finalizes the LAST
    /// engine object bound to an instance the host keeps - collected, no
    /// other realm's wrapper, not a realm's global. So an instance without a
    /// live mark is unreachable from script in every realm, now, and the host
    /// frees what only script could still have reached: at a realm's end, the
    /// slab slot of a node its tree tore down (Node.deinitNodeByType) and a
    /// child an owner frees whole (runtime.gc.releaseOwned). Unsupported: a
    /// missing mark proves nothing (instance_lifecycle.provablyUnwrapped's
    /// default) - a realm's end keeps those slots.
    wrap_tracking: Support,
    /// AgentOptions.clock: the agent's Date reads the host's clock.
    /// Unsupported: Date reads the engine's own clock, so a Browser with a
    /// virtual clock has virtual timers and HR-Time but a real Date
    /// (JavaScriptCore's public C API has no clock hook; QuickJS reads
    /// gettimeofday).
    host_clock: Support,
    /// AgentOptions.random_seed: Math.random is seeded per agent.
    /// Unsupported: the engine's own entropy, so a seeded Browser replays its
    /// timers but not Math.random (JavaScriptCore's forceWeakRandomSeed is a
    /// private, process-wide option, as V8's --random-seed is; emulation is
    /// possible by replacing Math.random per global through the public
    /// JSObjectMakeFunctionWithCallback).
    seeded_random: Support,
    /// REPL mode (`evaluateReplScript`): console input evaluated as Chrome
    /// DevTools' console evaluates it - top-level `await`, and a `let` or
    /// `class` declared again replacing the earlier one. Unsupported: the
    /// console takes its declared fallback, the classic-script evaluation
    /// (`evaluateClassicScript`) of each input on its own - no top-level
    /// await, a re-declaration is a SyntaxError, and input is never asked for
    /// more - and says so (JavaScriptCore's public C API has no REPL mode;
    /// QuickJS's JS_EVAL_FLAG_ASYNC is not wired).
    repl_mode: Support,
    /// AgentOptions.external_memory: the engine's collector counts the
    /// host's native memory the agent's objects keep alive, so a script that
    /// drops wrappers of large native trees gets collections it would not
    /// get from its own heap's growth. Unsupported: the option is ignored -
    /// the engine collects on its own heap's growth alone, so dropped trees
    /// wait for a collection that growth brings (JavaScriptCore's
    /// JSReportExtraMemoryCost is not public API; QuickJS counts only its
    /// own allocations).
    external_memory: Support,
    /// AgentOptions.external_memory, told in time for the engine's next
    /// threshold (lane dm1's design, tmp/plans/dom-memory-figure-design.md
    /// 3.2 B and 3.8): an engine sets the threshold of its next collection
    /// from what it believes is alive when a collection ends, and what that
    /// collection made dead of the host's memory is still counted in the
    /// figure then - its trees are released and freed after the collection.
    /// Native: the adapter asks runtime.lifetime's dying hook (`dyingWith`)
    /// in its full collection, at the first point where the dead wrappers
    /// are known, and takes the answer off its engine's count before the
    /// engine computes its next threshold (V8: one
    /// ExternalMemoryAccounter::Decrease at the end of marking, which starts
    /// no collection). Emulated: the engine sums what the wrappers it
    /// visits keep, and the dead are what it did not visit (JavaScriptCore:
    /// a full collection zeroes its extra-memory sum and
    /// SlotVisitor::reportExtraMemoryVisited adds per visited wrapper).
    /// Unsupported: the engine hears of a death at the agent's next safe
    /// point, when the dead wrapper's reference is released and the counts
    /// decide its tree dead (dom.refcount_teardown.settle) - after the
    /// threshold was computed with the dead in it. Meaningless without
    /// `external_memory`.
    external_memory_at_collection: Support,
    /// Node wrapper reachability (tmp/redesign/wrapper-redesign-design.md
    /// 3.2-3.3): a wrapper of a node is kept while any wrapper of its
    /// host-including tree is, or of a node whose node document's tree it
    /// is. Native: the engine's collector calls runtime.lifetime's
    /// `traceTree` hook while it marks, and the walk alone keeps trees - V8
    /// since the redesign's P7. Emulated: the adapter keeps the rule with
    /// edges it draws when the host says a tree changed (joinOpaqueRoot /
    /// leaveOpaqueRoot / keepOpaqueRoot), which the host calls only for an
    /// emulated engine (public-API JavaScriptCore, design 5.2). Unsupported:
    /// only a wrapper script reaches is kept, so an expando on a node script
    /// reaches only through its tree can be lost (no node is wrapped there
    /// today).
    wrapper_tracing: Support,
    /// The JavaScript domains of the Chrome DevTools Protocol through the
    /// engine's own inspector (section 4.2b; the user's ruling D3,
    /// 2026-11-21: V8's inspector, scoped through the engine protocol): an
    /// engine-neutral contract that speaks CDP JSON at its edge - Runtime,
    /// Debugger, Profiler and HeapProfiler requests in, their responses and
    /// events out - with Crane types for sessions and contexts. Native: V8's
    /// v8_inspector, as Chrome's (Blink hands every method
    /// V8InspectorSession::canDispatchMethod accepts to V8). Compiled only
    /// with -Dcdp (build_options.cdp): without it, unsupported on every
    /// engine. Unsupported: no JavaScript domains - Playwright and Puppeteer
    /// cannot drive the engine (JavaScriptCore's public C API has no
    /// inspector; its adapter would bridge to WebKit's Web Inspector protocol
    /// inside itself once one is public). The console's REPL mode keeps its
    /// own capability (`repl_mode`) and works without this one.
    inspector_protocol: Support,
    /// A memory limit on each agent's script (HTML 8.1.4.5 "Killing
    /// scripts": a user agent may impose memory limits, and abort a script
    /// that exceeds one without an exception): `AgentOptions.memory_limit`
    /// is the agent's heap ceiling, and an agent whose script reaches its
    /// ceiling is killed - its script aborted for good - and the host told
    /// through `HostHooks.scriptExceededMemoryLimit`, instead of the engine
    /// ending the process. Native: V8's NearHeapLimitCallback with
    /// Isolate::TerminateExecution, as Node ends a worker whose isolate
    /// reaches its resourceLimits (GH #418); every agent's ceiling is a
    /// grant from the process's budget for V8's one pointer-compression
    /// cage, so agents together never exhaust it (cage_budget.zig, GH
    /// #422). Unsupported: the option is
    /// ignored and the hook is never called - an agent that exhausts the
    /// engine's heap ends as the engine ends it (JavaScriptCore's public C
    /// API sets no heap limit and reports none; QuickJS's JS_SetMemoryLimit
    /// is not wired).
    memory_limit: Support,
    /// The host says which time zone script takes for the system's, for each
    /// tab and each worker (`setSystemTimeZone`). Unsupported: every realm has
    /// the machine's, and a client that asks for another is refused
    /// (JavaScriptCore's is one for the process, and private: WTF
    /// setTimeZoneOverride; QuickJS asks the C library).
    system_time_zone: Support,
    /// The host says which locale script has where it names none, for each tab and
    /// each worker (`setDefaultLocale`). Unsupported: every realm has the machine's,
    /// and a client that asks for another is refused (JavaScriptCore's is one for the
    /// process, and private: WTF overrideUserPreferredLanguages; QuickJS has no Intl).
    default_locale: Support,
    /// Where the words of a text end in Thai, Lao, Khmer and Burmese, which have no spaces between
    /// them (`wordsIn`; GitHub #2239). Unsupported: a line of such a text ends between any two
    /// letters (JavaScriptCore has ICU to itself; an iOS host asks CFStringTokenizer: TODO with its
    /// adapter. QuickJS has none).
    words_of_languages: Support,
};

/// The capabilities of the engine this build selected.
pub const capabilities: Capabilities = impl.capabilities;

/// The engine this build selected, for messages ("V8", "JavaScriptCore").
pub const name: []const u8 = impl.name;

/// The log scope the adapter logs under, for hosts that filter its output.
pub const log_scope = impl.log_scope;

const Capability = std.meta.FieldEnum(Capabilities);

/// A gated operation reached where the engine lacks its capability: a compile
/// error that says so, and how to write the call.
fn gate(comptime capability: Capability, comptime operation: []const u8) void {
    if (@field(capabilities, @tagName(capability)) == .unsupported) @compileError("engine." ++ operation ++
        " needs engine.capabilities." ++ @tagName(capability) ++ ", which " ++ name ++
        " does not have: call it inside `if (engine.capabilities." ++ @tagName(capability) ++
        " != .unsupported)`, which compiles the call out on this engine");
}

// ============================================================================
// 4.1 Engine and agents
// ============================================================================

/// The engine's part of a process start that must come before the process
/// makes any thread: per-process state that only threads created after it
/// inherit. A host calls it first in its `main`, on the main thread, before
/// it - or anything it starts, a test runner included - creates a thread;
/// later calls do nothing. It never starts the engine (`initializeEngine`
/// does, later, on any thread).
///
/// V8: the memory protection key its thread isolation tags trusted memory
/// with (x86-64 Linux with PKU). The key is allocated on the calling thread,
/// and only threads created after that inherit access to it; a thread that
/// already existed faults on its first read of that memory. A process that
/// never calls this runs V8 without thread isolation - no key, no fault on
/// any thread - as Node does. Chromium makes the same call first in its
/// content main (gin::GetThreadIsolationData().InitializeBeforeThreadCreation()).
pub inline fn initializeBeforeThreadCreation() void {
    impl.initializeBeforeThreadCreation();
}

/// Whether the engine's own threads stand still: none is made and none takes work, and
/// what the engine has for them waits (GitHub #691). For a process that is to be copied as
/// it stands: a copy has the one thread that made it, so the engine has none before, and in the
/// copy its threads begin with what waits (`agentCopied`). Before `initializeEngine`, and after
/// `initializeBeforeThreadCreation`.
pub inline fn holdThreads() void {
    impl.holdThreads();
}

/// This process is the copy of one that called `holdThreads`, and `agent`'s thread its only
/// one: the engine's threads may be made from here on, and what the agent draws at random, a
/// page's Math.random() with it, has a seed of this copy's own. False: it has not. The agent had
/// drawn before it was copied, and every other copy goes along the same row of numbers: this one
/// may run no page. On the agent's thread, before its next script.
pub inline fn agentCopied(agent: *Agent) bool {
    return impl.agentCopied(agent);
}

/// The engine's own version string, as the engine reports it (V8:
/// v8::V8::GetVersion, e.g. "13.1.203.24"): what a host reports as its
/// JavaScript engine's version - CDP's Browser.getVersion jsVersion and
/// /json/version's V8-Version (Chrome: content/browser/devtools/protocol/
/// browser_handler.cc GetVersion and devtools_http_handler.cc, both
/// V8_VERSION_STRING, the same string). Static: BORROWED for the process's
/// life. Any thread, before or after `initializeEngine`. NotSupported: an
/// engine whose public API names no version (JavaScriptCore's C API).
pub inline fn engineVersion() error{NotSupported}![]const u8 {
    return impl.engineVersion();
}

/// Initialize the process-wide engine: platform, flags, snapshot blob. Once,
/// before any agent.
pub inline fn initializeEngine(options: EngineOptions) Error!void {
    return impl.initializeEngine(options);
}

/// Tear the process-wide engine down, after every agent is destroyed.
pub inline fn deinitializeEngine() void {
    impl.deinitializeEngine();
}

/// HTML "obtain an agent": a new ECMAScript agent. OWNED: `destroyAgent`.
pub inline fn createAgent(options: AgentOptions) Error!*Agent {
    return impl.createAgent(options);
}

/// Destroy an agent `createAgent` made, after its realms.
pub inline fn destroyAgent(agent: *Agent) void {
    impl.destroyAgent(agent);
}

/// The host's agent will run no more script: its node wrappers end now -
/// every node wrapper's counted reference (the wrapper owns one: refcount
/// design 2.1) is let go and the node's NodeWrapperSlot emptied, its wrapper
/// severed - so that the host's last drain of the agent's deferred teardown
/// queue frees the trees only wrappers held, and no node the host frees
/// after is still pointed at by the engine. No node is wrapped from here on.
/// Called after the agent's last realm ended and before that drain
/// (Browser.deinit); idempotent, and `destroyAgent` does the same for an
/// agent whose host did not. The wrapper redesign
/// (tmp/redesign/wrapper-redesign-design.md 4.9, P2). An engine that keeps
/// no node wrapper in an agent (JavaScriptCore, QuickJS, the test adapter)
/// does nothing.
pub inline fn releaseNodeWrappers(agent: *Agent) void {
    impl.releaseNodeWrappers(agent);
}

/// Whether `agent` was restored from the engine's snapshot (createAgent with
/// `from_snapshot`, and the restore succeeded) - only then can its Window
/// realms be restored from it (WindowRealmOptions.from_snapshot). False on an
/// engine without `restores_snapshots`. An engine concern, no spec term: a
/// restore the adapter refused - V8 keeps one read-only heap per process,
/// and an agent asked for the snapshot while isolates made without it live
/// is made without it - is answered here, so the host makes its realms afresh
/// instead of asking for a restore that cannot happen.
pub inline fn agentRestoredFromSnapshot(agent: *Agent) bool {
    return impl.agentRestoredFromSnapshot(agent);
}

/// The `host` pointer `agent` was created with (AgentOptions.host): the
/// embedder's own pointer handed back, no engine handle. Null when none was
/// given, once the agent is destroyed, or for an agent the adapter did not
/// make.
pub inline fn agentHost(agent: *Agent) ?*anyopaque {
    return impl.agentHost(agent);
}

/// The embedder's state for an agent (AgentOptions.host_state): html's
/// AgentHost, which only the DOM's agent_hosts turns a `*HostState` back into
/// (dom.agent_hosts.ofAgent). A type the protocol names, so that code reaching an
/// agent from a realm or a node never casts `agentHost`, whose type is only
/// its creator's (lesson architecture-a-host-pointer-an-agent-was-given-is-
/// only-its-creators-type.md: a test's agent with a struct of its own as its
/// host was read as reaction queues).
pub const HostState = opaque {};

/// The `host_state` `agent` was created with (AgentOptions.host_state),
/// BORROWED: the embedder's own pointer handed back, no engine handle. Null
/// when none was given (a test's own agent), once the agent is destroyed,
/// or for an agent the adapter did not make.
pub inline fn hostStateOf(agent: *Agent) ?*HostState {
    return impl.hostStateOf(agent);
}

/// The deferred teardown queue `agent` was created with
/// (AgentOptions.deferred_teardown): the host's own queue handed back, no
/// engine handle, BORROWED - valid while the agent lives (the host owns it
/// and outlives the agent). It is where the DOM queues a tree whose counts
/// reached zero (refcount step 7, dom.refcount_teardown). For an agent made
/// without one, the adapter's own queue for it, OWNED by the adapter
/// (AgentOptions.deferred_teardown says when it drains) - never the host
/// pointer. Null once the agent is destroyed, for an agent the adapter did
/// not make, and from an adapter that frees nothing from a collection
/// (JavaScriptCore, QuickJS, the test adapter). The sibling of `agentHost`: a host pointer
/// an agent was given is only its creator's type, so the DOM never casts
/// `agentHost` to find the queue.
pub inline fn deferredTeardownOf(agent: *Agent) ?*DeferredTeardown {
    return impl.deferredTeardownOf(agent);
}

/// Whether the agent's execution context stack is non-empty.
pub inline fn hasRunningScript(agent: *Agent) bool {
    return impl.hasRunningScript(agent);
}

/// Whether the engine has tasks of its own posted for the agent (async
/// WebAssembly compilation, FinalizationRegistry cleanup).
pub inline fn hasPendingEngineWork(agent: *Agent) bool {
    return impl.hasPendingEngineWork(agent);
}

/// Run the engine's own posted tasks for the agent; whether any ran.
pub inline fn runEngineTasks(agent: *Agent) bool {
    runtime.native_holds.assertNone(agent, "runEngineTasks");
    return impl.runEngineTasks(agent);
}

/// Delay in nanoseconds until the next queued engine task is due; zero if due,
/// null when no task is queued. Call on the agent thread. A task posted from
/// another thread wakes AgentOptions.engine_task_sink so the host recomputes
/// its wait bound. This does not create an artificial polling deadline.
pub inline fn nextEngineTaskDelay(agent: *Agent) ?u64 {
    return impl.nextEngineTaskDelay(agent);
}

/// Collect `agent`'s garbage now, as completely as the engine can - for
/// TestUtils.gc() only (never in a shipping configuration). What the
/// collection found dead is finalized, and the teardowns queued
/// (AgentOptions.deferred_teardown) run, before it returns - unless a DOM
/// algorithm is on the agent's stack (asked from script: TestUtils.gc() is
/// itself a binding entry, and a getter a binding's conversion runs may call
/// it), when both run at the outermost binding exit, before script resumes:
/// a frame below may hold an object the collection found dead.
pub inline fn requestGarbageCollection(agent: *Agent) void {
    impl.requestGarbageCollection(agent);
}

/// `agent`, the one whose script runs, collects at the `place`th place from here
/// on where its adapter asks the engine for memory - everything, or with `full`
/// false the young objects alone - and with 0 at none. For TestUtils.collectAt()
/// only: what a native step holds by a handle that keeps nothing, or has stored
/// where the collector does not look yet, is lost to a collection between two of
/// its lines, and no test meets one there by chance (GitHub #1662). How many
/// places were left to the one named before: 0 when that one has come - and
/// always, with nothing done, where the build names no places: only one that
/// tests Crane does (V8: collects.h).
pub inline fn collectAtPlace(agent: *Agent, place: u32, full: bool) u32 {
    return impl.collectAtPlace(agent, place, full);
}

/// The host wants `agent`'s memory back: it has just let go of what a page
/// held (a navigation's old realm, a removed frame's), which is garbage now,
/// or it is short of memory. The engine collects as `level` asks. No spec
/// observes it; every engine answers, doing what it can. At `.critical` what
/// the collections found dead is finalized and the teardowns they queued
/// (AgentOptions.deferred_teardown) run before it returns - inside a DOM
/// algorithm at the outermost binding exit, as `requestGarbageCollection`'s.
pub inline fn notifyMemoryPressure(agent: *Agent, level: MemoryPressure) void {
    impl.notifyMemoryPressure(agent, level);
}

/// The process rests (src/browser/memory_release.zig): the memory of freed array buffers that the engine keeps for the next ones goes back to the OS, beside what
/// the C library's allocator gives back then. Any thread, at any time, before the engine has started and after its end too: nothing then.
pub inline fn releaseFreedBuffers() void {
    impl.releaseFreedBuffers();
}

/// Why a time zone was not set (`setSystemTimeZone`), and nothing changed.
pub const SystemTimeZoneError = error{
    /// The engine's data has no zone of that name.
    InvalidTimeZone,
    OutOfMemory,
};

/// ECMA-262 SystemTimeZoneIdentifier(): what the realms of `tab` answer from
/// their next call on - its Windows', its frames', their isolated worlds',
/// ShadowRealms' and worklets', those that are made later too. It is Date's
/// local time, what Intl.DateTimeFormat takes with no `timeZone`, and Temporal's.
/// With no `tab`, what every realm of `agent` answers: a worker's, once it has its
/// realm.
///
/// `identifier` is an IANA name or an offset as the engine's data writes them;
/// null gives the machine's zone back. An object that was made with a zone, as a
/// DateTimeFormat is, keeps it. A tab's zone ends with the tab. Several tabs of
/// one agent each have their own, and other agents hear of none: script has the
/// zone of the tab whose realm the host, or the event loop, last called into, so
/// a function of another tab's realm that it calls by itself answers in the
/// caller's.
///
/// On the agent's thread. An agent with no such tab pays nothing for it.
pub inline fn setSystemTimeZone(agent: *Agent, tab: ?*TabScope, identifier: ?[]const u8) SystemTimeZoneError!void {
    comptime gate(.system_time_zone, "setSystemTimeZone");
    return impl.setSystemTimeZone(agent, tab, identifier);
}

/// Why a locale was not set (`setDefaultLocale`), and nothing changed.
pub const DefaultLocaleError = error{
    /// It has not the structure of a locale's name.
    InvalidLocale,
    OutOfMemory,
};

/// ECMA-402 DefaultLocale(): what the realms of `tab` have from their next call on
/// where script names no locale - `Intl` without one, `toLocaleString()` and its kin,
/// `localeCompare()`, `toLocaleLowerCase()`. Whose it is, when it holds and how it
/// ends is as `setSystemTimeZone` says of the zone; the two are apart.
///
/// `identifier` is a name as BCP 47 ("de-DE") or as ICU writes it ("de_DE"); null
/// gives the machine's back. A name of the right structure that the engine has no data
/// for is taken: script is answered with it, from the data of the root. An object that
/// was made with a locale, as a NumberFormat is, keeps it. V8's Date has one text that
/// stays in the machine's: the time zone's name in `toString()`.
///
/// Two tabs of one agent that have two locales are slow where their scripts take
/// turns: V8 drops the code that it optimized for the one.
pub inline fn setDefaultLocale(agent: *Agent, tab: ?*TabScope, identifier: ?[]const u8) DefaultLocaleError!void {
    comptime gate(.default_locale, "setDefaultLocale");
    return impl.setDefaultLocale(agent, tab, identifier);
}

/// HTML 8.1.4.5 "abort a running script": the script running in `agent`
/// ceases - every ScriptEvaluation and module Evaluate on its stack, without
/// `catch` or `finally` - and its execution context stack empties. A user
/// agent's resource limit (a CPU quota, a total execution time) is what calls
/// it; HTML lets the limit "abort the script without an exception".
///
/// Callable from ANY thread: a time limit has to come from outside the agent's
/// thread while that thread is in script. When no script is running, the next
/// one to start in the agent is aborted at once. Every host step that was
/// running script sees it end abruptly (an error path, never a value: the
/// operation that ran the script answers error.ScriptAborted); the
/// agent runs no script again until `resumeScripts`, or until the abort has
/// unwound past the outermost script on its own.
pub inline fn abortRunningScript(agent: *Agent) void {
    comptime gate(.script_abort, "abortRunningScript");
    impl.abortRunningScript(agent);
}

/// End an `abortRunningScript` that is still in force, so that `agent` can run
/// script again - the host decided to go on (to let a harness report what ran,
/// for one). On the agent's own thread. A no-op when no abort is in force.
pub inline fn resumeScripts(agent: *Agent) void {
    comptime gate(.script_abort, "resumeScripts");
    impl.resumeScripts(agent);
}

/// How often a callback or a microtask checkpoint of `agent` did not run to
/// its end because of its host: an abort ended it (`abortRunningScript`,
/// `abortInterruptedScript`, `killAgent`, its memory limit), or it was not
/// begun, the agent being killed, the scripts of its tab switched off, or a
/// page that goes having had its time for that. What
/// script itself ends early, by a throw, does not count. On the agent's own
/// thread.
///
/// It is for steps that act on what script has done by the time that it
/// returns: they read the number before and after, and when it is another one,
/// something that they called has stopped in the middle. IndexedDB commits a
/// transaction at the end of an event only when everything that the event
/// called was run (dom.fire_event.dispatchTrustedWithThrows; GitHub #1581).
/// A callback's own answer says it as well (`error.ScriptAborted`), but nobody
/// hears of the promise reactions behind it, which a checkpoint that an abort
/// ends drops. Only a change means something: one abort counts for the
/// callback that it ended and for the checkpoint which that ran in, and the
/// number wraps. An engine that cannot be aborted answers 0.
pub inline fn scriptsCutShort(agent: *Agent) u32 {
    return impl.scriptsCutShort(agent);
}

/// End `agent` for good, as a browser ends a content process at shutdown,
/// never waiting for the page's script. In Gecko this operation is the
/// first step: the parent has the child's hang-monitor thread call
/// JS_RequestInterruptCallback, whose callback cancels content script from
/// then on (dom/ipc/ContentParent.cpp SignalImpendingShutdownToContentJS,
/// dom/ipc/ProcessHangMonitor.cpp HangMonitorChild::InterruptCallback;
/// dom.abort_script_on_child_shutdown, true by default; firefox
/// 4be2d223d1d8). Blink's browser process terminates the renderer process
/// instead (content/browser/child_process_launcher.cc ~ChildProcessLauncher
/// -> ForceNormalProcessTerminationSync, RESULT_CODE_NORMAL_EXIT; chromium
/// 354778f756b8), and WebKit's WebContent process exits from its IPC
/// connection's queue "in case the main thread is unresponsive"
/// (Source/WebKit/WebProcess/WebProcess.cpp initializeConnection, callExit;
/// WebKit 3da0d77f2e06). An agent is a thread's, not a process's, and a
/// thread cannot be ended from outside without skipping its teardown, so
/// Crane takes Gecko's design: the script ends from any thread, for good,
/// and the agent's own thread then ends it. The script running in `agent`
/// now is aborted (HTML 8.1.4.5, without an exception) - a microtask
/// checkpoint with it - and no script, callback, microtask or engine task
/// of the agent runs again: `resumeScripts` never undoes it, and every
/// later entry into the agent's script fails as an aborted one does
/// (error.ScriptAborted). The same end as an agent
/// whose script reached its memory limit [memory_limit], without
/// `HostHooks.scriptExceededMemoryLimit`: the host asked. The agent itself
/// stays until `destroyAgent`, which still runs none of its script.
///
/// Callable from ANY thread, while the caller keeps `agent` alive (the
/// host's own lock, as for `requestInterrupt`); idempotent.
pub inline fn killAgent(agent: *Agent) void {
    comptime gate(.agent_kill, "killAgent");
    impl.killAgent(agent);
}

/// What `requestInterrupt` runs, on the agent's thread: `agent` is the one
/// asked of, `data` the caller's.
pub const InterruptCallback = *const fn (agent: *Agent, data: ?*anyopaque) callconv(.c) void;

/// Run `callback(agent, data)` on `agent`'s thread at the next interrupt
/// check of the script running there - a loop's back edge, a function's
/// entry - or, when none runs, as script next runs in the agent. Once per
/// request; a request is never run once the agent is destroyed. Callable
/// from ANY thread, while the caller keeps `agent` alive (the host's own
/// lock, as WorkerLink.agent_lock keeps its worker's).
///
/// The callback runs between two steps of the script, inside it: it must
/// not run script, and it must not wait for anything another thread holds
/// while it waits on this one. It may read `entryRealm` and
/// `hasRunningScript`, call `abortInterruptedScript`, request another
/// interrupt, and hand the inspector a command that runs no script
/// (`inspectorDispatch`; one that pauses the script does so as the callback
/// has returned); nothing else of the protocol. An engine may run it in a call of the host's as well, with
/// no script there: `hasRunningScript` says so. It is how a host
/// outside the agent's thread reaches script that will not return - CDP's
/// Target.closeTarget, Page.navigate and Runtime.terminateExecution on a
/// tab whose script never ends (GH #130) - as Blink's InspectorTaskRunner
/// reaches a busy main thread with v8::Isolate::RequestInterrupt
/// (third_party/blink/renderer/core/inspector/inspector_task_runner.cc;
/// Chromium, BSD-3: the design, not the code).
pub inline fn requestInterrupt(agent: *Agent, callback: InterruptCallback, data: ?*anyopaque) void {
    comptime gate(.script_interrupt, "requestInterrupt");
    impl.requestInterrupt(agent, callback, data);
}

/// `requestInterrupt` in `after_ms`, on the process's own clock: for what a
/// script that runs on and on is to be interrupted for, and one that is over
/// by then is not. One waits for each agent at a time: a request that comes
/// meanwhile takes its place, and is asked for when it would have been.
/// Callable from ANY thread, as `requestInterrupt`.
pub inline fn requestInterruptLater(agent: *Agent, callback: InterruptCallback, data: ?*anyopaque, after_ms: u32) void {
    comptime gate(.script_interrupt, "requestInterruptLater");
    impl.requestInterruptLater(agent, callback, data, after_ms);
}

/// Run `run(data)` on `agent`'s thread inside a script that the debugger has
/// paused (InspectorClient.runMessageLoopOnPause): a message of a client's,
/// which may run a script of its own. An interrupt (`requestInterrupt`) comes
/// to that script as to any other, where an engine holds interrupts back for
/// as long as the debugger has one paused, and an `abortInterruptedScript` in
/// it is over with `run`: the paused script goes on from where it stands.
/// `interruptedInMicrotask` is false in it, whatever was paused.
pub inline fn runInPause(agent: *Agent, run: *const fn (data: ?*anyopaque) callconv(.c) void, data: ?*anyopaque) void {
    comptime gate(.script_interrupt, "runInPause");
    impl.runInPause(agent, run, data);
}

/// From inside an interrupt callback (`requestInterrupt`) only: whether
/// the script the interrupt is running in is a microtask - the agent is
/// inside a microtask checkpoint of one of its queues, whose abort discards
/// the rest of that queue (V8 MicrotaskQueue::RunMicrotasks deletes its ring
/// when execution terminates): the window agent's jobs
/// [window_agent_microtask_queues], every realm's of the agent without it.
pub inline fn interruptedInMicrotask(agent: *Agent) bool {
    comptime gate(.script_interrupt, "interruptedInMicrotask");
    return impl.interruptedInMicrotask(agent);
}

/// From inside an interrupt callback (`requestInterrupt`) only: abort the
/// script the interrupt is running in - and nothing after it. The abort
/// lasts until the outermost call it interrupted returns - for a microtask,
/// until the checkpoint running it ends, or the outermost call around a
/// checkpoint nested in script - and an abort that has not reached the
/// script by then (it returned before its next interrupt check) is
/// withdrawn, so it never ends the agent's next script, which may be
/// another tab's. V8's inspector ends Runtime.terminateExecution the same
/// way (src/inspector/v8-debugger.cc V8Debugger::terminateExecution and
/// reportTermination: CancelTerminateExecution at the first call-completed
/// or microtasks-completed callback after it; BSD-3, the design, not the
/// code). The host's own microtasks (`queueMicrotask`) a checkpoint it ends
/// discarded are queued again, in their order, in the queue they were in,
/// for its next checkpoint: they are the agent's bookkeeping, not the
/// aborted script's. Another window agent's queue
/// [window_agent_microtask_queues] is neither run nor discarded by it.
/// `abortRunningScript` stays the abort that lasts until `resumeScripts`.
pub inline fn abortInterruptedScript(agent: *Agent) void {
    comptime gate(.script_interrupt, "abortInterruptedScript");
    impl.abortInterruptedScript(agent);
}

/// What the engine says of its own work [agent_tracing] (`startTrace`). Each is called in the middle of that work: it
/// calls nothing of the protocol, and it waits for nothing that another thread holds while it waits for the agent's.
pub const TraceHooks = struct {
    context: *anyopaque,
    /// On the agent's thread: a collection that its scripts wait for begins, and is over. `before` and `after`: how many
    /// bytes of the heap are in use.
    collection_begins: *const fn (context: *anyopaque) void,
    collection_over: *const fn (context: *anyopaque, is_young: bool, before: u64, after: u64) void,
    /// On whichever thread makes them, one after the other: the samples of the agent's scripts, in the members that a
    /// "Profile" (`begins`: when it began) and a "ProfileChunk" of the Trace Event Format have as their `data`, a JSON
    /// object. Its clock is the monotonic one, in microseconds. `profile`: which, of the process.
    samples: *const fn (context: *anyopaque, profile: u64, begins: bool, data: []const u8) void,
};

/// What a trace has of the engine.
pub const TraceWants = struct { collections: bool, samples: bool };

/// On the agent's thread: from here on the engine says to `hooks` what `wants` has [agent_tracing]. BORROWED until
/// `stopTrace`. One at a time. The samples begin with the next step of a script. False: it says nothing,
/// for it runs no script any more.
pub inline fn startTrace(agent: *Agent, hooks: *const TraceHooks, wants: TraceWants) bool {
    comptime gate(.agent_tracing, "startTrace");
    return impl.startTrace(agent, hooks, wants);
}

/// On the agent's thread: the samples are to end. They have, and the last of them has been said, when an interrupt runs
/// that is asked for behind this (`requestInterrupt`): between two steps of the script that runs, or by a task of the engine's.
pub inline fn stopSamples(agent: *Agent) void {
    comptime gate(.agent_tracing, "stopSamples");
    impl.stopSamples(agent);
}

/// On the agent's thread, and not from a hook: nothing more is said to the hooks, on any thread.
pub inline fn stopTrace(agent: *Agent) void {
    comptime gate(.agent_tracing, "stopTrace");
    impl.stopTrace(agent);
}

/// On the agent's thread, with no script running: the thread is about to wait for work, or has some again. What samples its
/// scripts tells the one from the other [agent_tracing]; elsewhere it is nothing.
pub inline fn setIdle(agent: *Agent, is_idle: bool) void {
    if (comptime capabilities.agent_tracing != .unsupported) impl.setIdle(agent, is_idle);
}

// ============================================================================
// 4.2 Realms
// ============================================================================

/// HTML "create a new realm" with a Window global. OWNED: `destroyWindowRealm`.
///
/// Every Window realm - the host's page, a host tab's, a frame's, a popup's -
/// is entered only for the calls that run in it, and for its making: no
/// realm is the agent's entered realm for its life, so outside script no
/// realm is entered (`entryRealm` and `currentRealm` are null) and an
/// agent's top-level realms end in any order - a page the back/forward cache
/// keeps and the page that replaced it included. Blink enters a context for
/// each task and callback (ScriptState::Scope) and none for longer. The
/// agent's thread keeps its engine current for the agent's life
/// (`createAgent`), never through a realm.
pub inline fn createWindowRealm(options: *const WindowRealmOptions) Error!Context {
    return impl.createWindowRealm(options);
}

/// How a Window realm ends - Blink's LocalWindowProxy lifecycle states.
pub const WindowRealmEnd = enum {
    /// Its page is gone, or a navigation gave its navigable a new Window
    /// (Blink kGlobalObjectIsDetached): the WindowProxy is detached from the
    /// global object, and script that still holds it reaches nothing. A
    /// frame's realm a navigation replaced - its WindowProxy went on to the
    /// new realm - does not end at once: HTML unloads and destroys its
    /// document, and its Window lives on for as long as script reaches
    /// anything of the realm (its document, a node, a function). Its script
    /// activity and tasks stop, the engine keeps no root into it, and it ends
    /// once the collector takes it or with its page, whichever is first - as
    /// `navigable_destroyed` does.
    global_detached,
    /// HTML "destroy a child navigable": its navigable is gone - an iframe
    /// was removed - but script may still hold its WindowProxy (Blink
    /// kFrameIsDetached, which leaves the global attached). The global stays
    /// attached, severed from the Window the host frees: its own properties
    /// (`self`, `frames`, `globalThis`) and `window` keep answering, and a
    /// member that needs the Window throws a TypeError. (The spec keeps the
    /// Window alive for as long as a WindowProxy for it is held; that is not
    /// modelled yet.)
    navigable_destroyed,
    /// `global_detached` for the realm of a page that is closed, by a client, by
    /// the embedder, or because its own window.close() asked for it.
    page_closed,
    /// `global_detached` for the realm of a page whose Browser ends.
    browser_ended,
};

/// Destroy a Window realm (Blink's DisposeContext order), as `how` says -
/// and the realms of its frames first, the same way. After it the Context may
/// only be compared.
///
/// CONTRACT: no realm ends while a script of its agent stands
/// (`hasRunningScript`; GitHub #1842). A function runs to its end whatever
/// happens to its realm, and whoever called it goes on behind it with the
/// realm's Window, its wrappers and its context, which go with the realm. For
/// one that is given up there script activity stops at once and what waits to
/// run in it is dropped, as at an end; the rest of its end comes where no script
/// stands: behind the checkpoint of the task (`performMicrotaskCheckpoint`), and
/// at the latest before its agent's end. Not for a page that is closed or whose
/// Browser ends: who does that frees what is the page's beside its realm, so it
/// asks first and waits for the end of the task (Browser.closeTab), and is
/// stopped by the name in `how` if it did not.
pub inline fn destroyWindowRealm(realm: Context, how: WindowRealmEnd) void {
    impl.destroyWindowRealm(realm, how);
}

/// HTML "destroy a child navigable", for the realm of the navigable that was
/// destroyed: what `destroyWindowRealm(realm, .navigable_destroyed)` does to
/// a frame's realm that is still attached - its script activity stops, the
/// engine keeps no root into it, and it ends once the collector takes it or
/// with its page - and NOTHING to a realm that is detached already or has
/// ended. Idempotent, unlike `destroyWindowRealm`, whose call on a detached
/// realm is its owner's end and ends it at once.
///
/// A navigable is destroyed twice over: its container is removed and then
/// its container's document is destroyed by a navigation, or a navigation
/// destroys a document and the collector later frees the <iframe> elements
/// in it - whose teardown used to end their navigables' realms, so a Window
/// that script still held through its WindowProxy was freed at whatever
/// point the collector chose (lane flk4: event-listeners.window.js failed 1
/// run in 11 with "Illegal invocation"). HTML keeps a Window for as long as
/// a WindowProxy for it is held, and Chrome 157, Firefox 159 and Safari 27
/// answer through it after collections (tmp/probes/flk4-navwin,
/// crane/flk4-navigated-frame-window-survives-gc.html).
pub inline fn detachWindowRealm(realm: Context) void {
    impl.detachWindowRealm(realm);
}

/// `window`'s associated Document changed (Window.setDocument): set at its
/// realm's start, or the initial about:blank replaced by a navigation that
/// reused the Window (HTML "create and initialize a Document object"). An
/// engine that keeps the value Window's `document` attribute answers on its
/// realm's global - V8 reads a cached accessor's value without its getter,
/// as Blink's [CachedAccessor=kWindowDocument] and Gecko's [StoreInSlot] do
/// (lane docfast1, GitHub #556) - points it at the new Document in each of
/// the Window's realms: its own and its isolated worlds'. OutOfMemory: the
/// Document's wrapper could not be made in one of them, which then reads the
/// Document it read before.
pub inline fn windowDocumentChanged(window: *Instance) Error!void {
    return impl.windowDocumentChanged(window);
}

/// The tab of `window` emulates `emulates` now, and `window` is one that no
/// script of a page has reached yet (GitHub #1898): the objects of its realms
/// have the members that go with it (WindowRealmOptions.emulates), as if they
/// were made now. A page that opens a tab gets its Window before the tab's
/// client has said what it emulates there. Members are added, and none is
/// taken away. A Window that a page has reached is not asked about: what a
/// script has seen of it stays, and the next document's realm has the members.
/// The caller sees to that (its tab is held, so that window.open() has not
/// returned), for an engine does not know who has reached a Window.
pub inline fn windowEmulationChanged(window: *Instance, emulates: runtime.Emulates) Error!void {
    return impl.windowEmulationChanged(window, emulates);
}

/// `name` became, or stopped being, one of `document`'s supported property
/// names (HTML 3.1.7, the document's named elements). An engine that holds a
/// named property shadowing one of the Document's built-ins
/// ([LegacyOverrideBuiltIns] on a name its prototype chain has) as an own
/// property of the document's wrappers - V8 does, as Blink does
/// (LocalWindowProxy::NamedItemAdded and NamedItemRemoved), so that no read
/// of a document runs a masking interceptor (lane docfast1, GitHub #559) -
/// adds or removes it on each wrapper; for any other name, nothing.
/// OutOfMemory: a wrapper's property could not be changed.
pub inline fn documentNamedPropertyChanged(document: *Instance, property_name: []const u8) Error!void {
    return impl.documentNamedPropertyChanged(document, property_name);
}

/// A worker's realm, in `agent`. OWNED: `destroyWorkerRealm`.
pub inline fn createWorkerRealm(agent: *Agent, options: *const WorkerRealmOptions) Error!WorkerRealm {
    return impl.createWorkerRealm(agent, options);
}

/// Destroy a worker realm; `retire(data)` runs once it is retired.
pub inline fn destroyWorkerRealm(realm: Context, retire: ?RealmSteps, data: ?*anyopaque) void {
    impl.destroyWorkerRealm(realm, retire, data);
}

/// HTML 11.3.1.2 "create a worklet global scope" step 3: a new realm in
/// `agent` - the agent of `options.owner`, the worklet's outside settings'
/// realm, on its thread (see WorkletRealmOptions) - whose global object is a
/// new object of the worklet global scope type `options.global` names, with
/// every interface [Exposed] to that worklet installed on it and no `self`
/// (HTML 11.1.2). OWNED: `destroyWorkletRealm`.
pub inline fn createWorkletRealm(agent: *Agent, options: *const WorkletRealmOptions) Error!WorkletRealm {
    return impl.createWorkletRealm(agent, options);
}

/// The engine half of HTML 11.3.1.2 "terminate a worklet global scope" step 5:
/// the realm ends - its global scope, its wrapper cache and every platform
/// object in it go, and the realm reads as ended (`engine_ctx` null) - while
/// its agent, its owner and the agent's other realms go on. The host has
/// discarded the realm's tasks and released what it held of the realm first.
/// After it the Context may only be compared.
pub inline fn destroyWorkletRealm(realm: Context) void {
    impl.destroyWorkletRealm(realm);
}

/// ECMAScript's current realm: the realm of the running execution context -
/// while a binding runs, the realm of the running function object. Null when
/// no script is running, or the running context is not a realm the engine
/// hosts.
pub inline fn currentRealm() ?Context {
    return impl.currentRealm();
}

/// HTML's entry realm: the realm of the entry execution context.
pub inline fn entryRealm() ?Context {
    return impl.entryRealm();
}

/// HTML's incumbent realm (the incumbent settings object's).
pub inline fn incumbentRealm() ?Context {
    return impl.incumbentRealm();
}

/// ECMAScript GetFunctionRealm(`value`). BORROWED.
pub inline fn functionRealm(value: JSValue) ?Context {
    comptime gate(.exact_function_realm, "functionRealm");
    return impl.functionRealm(value);
}

/// Whether `value` is a function whose code is a script's: an ECMAScript
/// function object script made, whose [[Realm]] is `functionRealm(value)`
/// for as long as it lives. False for every other callable - a bound
/// function, a Proxy, a built-in function, a platform object's operation
/// (another window's postMessage) - whose code is not script, so that a
/// caller who keeps "yes" keeps it only for a function that runs in its own
/// realm and is its own incumbent (lane evt657 round 4, GitHub #657).
/// BORROWED; runs no script.
pub inline fn isScriptFunction(value: JSValue) bool {
    comptime gate(.exact_function_realm, "isScriptFunction");
    return impl.isScriptFunction(value);
}

/// Whether `value` is an ordinary object of a script's that is not callable: a
/// callback interface value whose operation is read of it at each call, and
/// whose realm - the one it was made in - is `functionRealm(value)` for as long
/// as it lives. False for everything callable, for a Proxy, whose realm is its
/// target's until it is revoked, and for a platform object and a realm's
/// global object, which a navigation gives another realm. An engine that
/// cannot tell says false. BORROWED; runs no script.
pub inline fn isScriptObject(value: JSValue) bool {
    comptime gate(.exact_function_realm, "isScriptObject");
    return impl.isScriptObject(value);
}

/// Bind a Window's timers and animation frames on `realm`'s global (and on
/// its frames' as they are created); the host keeps their state.
/// `operations` BORROWED until the realm is destroyed.
pub inline fn installWindowOperations(realm: Context, operations: *const WindowOperations) Error!void {
    return impl.installWindowOperations(realm, operations);
}

/// ECMAScript CreateBuiltinFunction, defined on `realm`'s global object.
/// `function` BORROWED until the realm is destroyed.
pub inline fn defineBuiltinFunction(realm: Context, function_name: []const u8, length: u32, function: *const BuiltinFunction) Error!void {
    return impl.defineBuiltinFunction(realm, function_name, length, function);
}

/// ECMAScript CreateBuiltinFunction(steps, length, name, « », realm) for a
/// function `realm`'s global object is associated with - Streams 7.2.2 and
/// 7.3.2, a global object's byte length and count queuing strategy size
/// functions: made on the first call for `key`, then kept by the global
/// object for the realm's life (an edge from it, never a root), so every
/// call for `key` answers the same function. Not a constructor; no
/// "prototype" property; `function_name` and `length` are its "name" and
/// "length". `function` BORROWED for the realm's life (a static). OWNED: a
/// hold of the function. An engine that cannot make one answers
/// error.NotSupported.
pub inline fn globalBuiltinFunction(realm: Context, key: []const u8, function_name: []const u8, length: u32, function: *const BuiltinFunction) Error!Owned {
    return impl.globalBuiltinFunction(realm, key, function_name, length, function);
}

// ============================================================================
// 4.2a Isolated worlds (CDP part 1, tmp/plans/cdp-part1-design.md 3.5)
// ============================================================================
//
// Several JavaScript worlds over one DOM - Blink's DOMWrapperWorld model
// (third_party/blink/renderer/platform/bindings/dom_wrapper_world.h,
// dom_data_store.h, script_state.h; core/frame/window_proxy_manager.h,
// local_window_proxy.cc; BSD-3, reproduced, not copied). A WORLD REALM is a
// realm per (Window realm, world): its own global object, WindowProxy,
// intrinsics, interface objects and prototypes, over the SAME Window and the
// same DOM - Blink's ScriptState per (frame, world). The main world is world
// 0: every Window realm createWindowRealm makes is its main-world realm.
//
// - A platform object's relevant realm (`instance.ctx`) is always a
//   main-world realm: an object made by code in a world belongs to the page
//   (`document.createElement` from a world makes an element of the page).
// - A platform object has one wrapper PER WORLD: a conversion chooses the
//   wrapper by the world of the realm converting it - the world realm of
//   the object's relevant realm for that world, made on first need. In the
//   main world nothing changes.
// - A world realm ends before its main realm does. When its main realm is
//   detached (a navigation, a frame's removal) it is too: its script's timers
//   and callbacks end, and what script holds of it - an element that a page
//   kept of a removed frame - goes on. Blink's WindowProxyManager disposes
//   every world's context with the frame's, and the collector takes it. A
//   WindowProxy is kept per (navigable, world) across a navigation, as the
//   main world's is.
// - The world's options (a name, universal access - Playwright's utility
//   world, Blink's isolated world security origin) are the world's, per
//   agent: the first realm made for a world id records them, and they last
//   until the world has no realm left.
//
// No capability: an engine that cannot make world realms answers
// createWorldRealm with error.NotSupported, and the host has no worlds
// (no Playwright or Puppeteer utility world).

/// A world's id: 0 is the main world; the host allocates the others.
pub const WorldId = u32;

/// The main world: every realm createWindowRealm makes.
pub const main_world: WorldId = 0;

/// `createWorldRealm`'s options.
pub const WorldRealmOptions = struct {
    /// The world (never `main_world`).
    world: WorldId,
    /// The world's name (CDP's `worldName`; the inspector's context name).
    /// BORROWED for the call: the engine keeps a copy, recorded with the
    /// world the first time a realm of it is made.
    name: []const u8 = "",
    /// The world may reach every origin's objects: the cross-origin checks
    /// (HTML IsPlatformObjectSameOrigin) pass for script of this world -
    /// Blink's isolated world security origin with universal access, which
    /// CDP's Page.createIsolatedWorld {grantUniveralAccess} sets. Recorded
    /// with the world, as `name` is.
    universal_access: bool = false,
    /// The world's own Content Security Policy (a serialized policy), or
    /// null: Blink's IsolatedWorldCSP. Null - every DevTools world - and the
    /// page's policy governs the world's script, as Blink's
    /// GetContentSecurityPolicyForWorld answers the main world's for an
    /// isolated world with none; a string, and the world's script is
    /// checked against it INSTEAD of the page's (Blink's
    /// ContentSecurityPolicy::ShouldBypassMainWorld: an extension's content
    /// script world) - "" checks nothing. A world policy's violations are
    /// reported to no one but a console (Blink's isolated-world CSP
    /// delegate). BORROWED for the call; recorded with the world.
    content_security_policy: ?[]const u8 = null,
};

/// What a world realm is (`worldInfoOf`).
pub const WorldInfo = struct {
    world: WorldId,
    /// BORROWED until the realm ends.
    name: []const u8,
    universal_access: bool,
    /// The world's own policy (WorldRealmOptions.content_security_policy),
    /// BORROWED until the realm ends; null: the page's governs it.
    content_security_policy: ?[]const u8 = null,
    /// The main-world realm whose Window the world realm's global wraps.
    main: Context,
};

/// The host's view of an agent's world realms coming and going
/// (`installWorldObserver`) - for a host that registers each realm with a
/// debugger (CDP: Runtime.executionContextCreated with auxData {frameId,
/// isDefault: false, type: "isolated", name}). Called on the agent's
/// thread, with no script running in the realm; neither may run script.
pub const WorldObserver = struct {
    /// `world_realm` was made - by `createWorldRealm`, or on first need, when
    /// code of the world reached another Window realm's objects. BORROWED. (Not
    /// one that was made for an object of a realm that is detached: its document
    /// is gone, and there is nothing to run in it.)
    created: *const fn (host: ?*anyopaque, world_realm: Context) void,
    /// `world_realm` is detached with its main realm, or is about to end: once
    /// for each that `created` told. BORROWED; it may only be compared after the
    /// call.
    destroyed: *const fn (host: ?*anyopaque, world_realm: Context) void,
};

/// The world realm of `main`'s Window for `options.world` - made from the
/// engine's snapshot like any Window realm (HTML "create a new realm" with
/// the existing Window as its global object's platform object, and a new
/// WindowProxy, or the one the world had for `main`'s navigable before a
/// navigation), or the one already made. Its settings object, event loop,
/// Browser, origin and document are `main`'s. It is not entered for its
/// life; it is entered for each call that runs in it. OWNED by `main`: it
/// ends with `main` (`destroyWindowRealm`), and once `main` is detached
/// (`detachWindowRealm`) when script reaches nothing of it any more. Fails
/// when `main` is no live Window realm or is detached, or with
/// error.NotSupported on an engine without worlds.
pub inline fn createWorldRealm(main: Context, options: *const WorldRealmOptions) Error!Context {
    return impl.createWorldRealm(main, options);
}

/// The world realm of `main` for `world` if it was made; null otherwise.
/// `main` itself for `main_world`.
pub inline fn worldRealmFor(main: Context, world: WorldId) ?Context {
    return impl.worldRealmFor(main, world);
}

/// The world `realm` belongs to: `main_world` for every realm that is no
/// world realm.
pub inline fn worldOf(realm: Context) WorldId {
    return impl.worldOf(realm);
}

/// The main-world realm of a world realm; `realm` itself for any other.
pub inline fn mainRealmOf(realm: Context) Context {
    return impl.mainRealmOf(realm);
}

/// What `realm` is as a world realm; null for any other realm.
pub inline fn worldInfoOf(realm: Context) ?WorldInfo {
    return impl.worldInfoOf(realm);
}

/// The world realms of `main` that were made and have not ended, in the
/// order they were made: the first `out.len` of them copied into `out`. Those
/// of a detached `main` are among them for as long as they are there.
/// Answers how many there are.
pub inline fn worldRealmsOf(main: Context, out: []Context) usize {
    return impl.worldRealmsOf(main, out);
}

/// Install (or, with null, remove) `agent`'s world observer. `observer` and
/// `host` BORROWED until removed or the agent ends.
pub inline fn installWorldObserver(agent: *Agent, observer: ?*const WorldObserver, host: ?*anyopaque) void {
    impl.installWorldObserver(agent, observer, host);
}

// ============================================================================
// 4.2b Inspector protocol [inspector_protocol] (CDP part 1, design 3.4)
// ============================================================================
//
// The user's ruling D3 (2026-11-21): the Chrome DevTools Protocol's
// JavaScript domains - Runtime, Debugger, Profiler, HeapProfiler - are the
// engine's own inspector, "scoped through our js engine protocol": CDP JSON
// in and out at this edge, Crane's types for sessions and contexts, no
// engine type crosses. The method-level obligation of an adapter (V8 meets it
// with v8_inspector, Chrome's own; a JavaScriptCore adapter would bridge to
// WebKit's Web Inspector protocol inside itself):
// - every method `inspectorCanDispatch` accepts is answered on the session's
//   channel with CDP's response for it, and the domains' events are sent
//   there while enabled - Runtime.executionContextCreated/Destroyed/Cleared
//   for the contexts the HOST registers (never on its own at a realm's
//   making: a realm is made before its document commits, and CDP clients drop
//   a context reported before executionContextsCleared), consoleAPICalled for
//   `inspectorConsoleMessage`, exceptionThrown/Revoked for
//   `inspectorExceptionThrown`/`Revoked`, bindingCalled for Runtime.addBinding's
//   functions (installed in every registered context of the session's group
//   whose name matches executionContextName);
// - remote object ids are the session's own; `inspectorWrap` and
//   `inspectorUnwrap` make and read them, so DOM.describeNode and
//   DOM.resolveNode (the host's domain) round-trip a node through them;
// - Runtime.runIfWaitingForDebugger reaches the host's client
//   (`InspectorClient.runIfWaitingForDebugger`); a pause reaches its
//   message-loop hooks (with none installed the engine resumes at once:
//   holding a pause is CDP part 2);
// - CSP: the inspector's own evaluations are not the page's string
//   compilations - the host's code generation hook is not asked for them.
// The inspector is the agent's - one per agent - and the console's REPL mode
// (`evaluateReplScript`, its own capability) uses it too; that use survives a
// build without this capability.

/// A session of the agent's inspector: one CDP client's view of one group's
/// contexts. OWNED: `inspectorDisconnect`.
pub const InspectorSession = opaque {};

/// A host's group of contexts: what a session sees and what
/// `inspectorResetGroup` clears - CDP's tab, by its id (Blink: a local root
/// frame's group). The host's numbering, nonzero; the adapter maps it to the
/// engine's own group ids.
pub const InspectorGroup = u64;

/// Where a session's messages go: each a complete CDP message - a response or
/// an event - as UTF-8 JSON, BORROWED for the call. Called on the agent's
/// thread from inside the engine (a dispatch, a script that logs, a microtask
/// checkpoint): the host queues the message and calls no engine operation of
/// this session from it. A tab's agent that is killed (`killAgent`,
/// [memory_limit]) sends none any more: a command it was running then stays
/// unanswered. A worker's answers until its end.
pub const InspectorChannel = struct {
    context: ?*anyopaque,
    send: *const fn (context: ?*anyopaque, message: []const u8) void,
};

/// A realm the host makes known to the agent's inspector
/// (`inspectorContextCreated`): Runtime.ExecutionContextDescription.
pub const InspectorContext = struct {
    realm: Context,
    group: InspectorGroup,
    /// `name`: "" for a main-world realm, the world's name for an isolated
    /// world (Runtime.addBinding's executionContextName matches it). BORROWED.
    name: []const u8 = "",
    /// `origin`. BORROWED.
    origin: []const u8 = "",
    /// `auxData`: a JSON object's text - CDP's {"isDefault", "type",
    /// "frameId"}. BORROWED.
    aux_data: []const u8 = "",
    /// The group's default context: Runtime.evaluate with no contextId runs
    /// there.
    is_default: bool = false,
    /// What the host has told the group's sessions of the realm already
    /// (`inspectorReserveContext`), before it had a context: it is known by that,
    /// and none of them is told again.
    known_as: ?InspectorContextName = null,
};

/// What names one context of an agent's inspector: its ExecutionContextId, and the
/// two halves of its uniqueId, which reads `<first>.<second>`.
pub const InspectorContextName = struct { id: i64, unique: [2]i64 };

/// The host's side of the agent's inspector (`installInspectorClient`).
pub const InspectorClient = struct {
    host: ?*anyopaque = null,
    /// Runtime.runIfWaitingForDebugger reached the inspector for a session of
    /// `group`: the host releases what it holds (CDP's
    /// Target.setAutoAttach {waitForDebuggerOnStart}).
    runIfWaitingForDebugger: ?*const fn (host: ?*anyopaque, group: InspectorGroup) void = null,
    /// The debugger paused script of `group`: the host runs its message loop
    /// - dispatching its sessions' messages - until `quitMessageLoopOnPause`.
    /// Null: the engine resumes at once.
    runMessageLoopOnPause: ?*const fn (host: ?*anyopaque, group: InspectorGroup) void = null,
    quitMessageLoopOnPause: ?*const fn (host: ?*anyopaque) void = null,
    /// A client's script is about to run in `realm` as if the user had just acted on its
    /// page (Runtime.evaluate and Runtime.callFunctionOn with `userGesture`; V8's
    /// V8InspectorClient::beginUserGesture). On the agent's thread.
    beginUserGesture: ?*const fn (host: ?*anyopaque, realm: Context) void = null,
    /// The RemoteObject `subtype` the host gives a platform object (V8's
    /// V8InspectorClient::valueSubtype; Blink's ThreadDebuggerCommonImpl):
    /// "node", "array", "error", "blob" or "trustedtype" - STATIC text - or
    /// null for none (the engine's own answer). `instance` BORROWED. Called
    /// on the agent's thread whenever the inspector describes an object.
    /// CDP clients make an element handle only for subtype "node".
    valueSubtype: ?*const fn (host: ?*anyopaque, instance: *Instance) ?[]const u8 = null,
    /// The same of a platform object that has no instance (`keptInterface`),
    /// by its interface's name.
    interfaceSubtype: ?*const fn (host: ?*anyopaque, interface: []const u8) ?[]const u8 = null,
    /// The RemoteObject `description` of a platform object valueSubtype
    /// named (descriptionForValueSubtype: a node's "div#id.class",
    /// "#document"), written into `buffer`; the bytes written, or null for
    /// the engine's own. `instance` BORROWED.
    descriptionForValueSubtype: ?*const fn (host: ?*anyopaque, instance: *Instance, buffer: []u8) ?[]const u8 = null,
};

/// Where an exception the host reports was thrown (`inspectorExceptionThrown`).
/// BORROWED; lines and columns 1-based, 0 when unknown.
pub const InspectorExceptionDetails = struct {
    /// Runtime.exceptionThrown's exceptionDetails.text when there is an
    /// exception value: Blink's default_message, "Uncaught" ("Uncaught (in
    /// promise)" for a rejection).
    message: []const u8,
    /// Blink's detailedMessage (the error event's console message), which
    /// the inspector shows when there is no exception value; null: `message`
    /// (core/inspector/main_thread_debugger.cc ExceptionThrown passes the
    /// two).
    detailed_message: ?[]const u8 = null,
    url: []const u8 = "",
    /// The realm's own address, the report's URL where neither `url`, `stack`
    /// nor the exception names a script: what the browser itself rejects, as
    /// Blink's SourceLocation::FromMessage takes the execution context's Url().
    page_url: []const u8 = "",
    line: u32 = 0,
    column: u32 = 0,
    /// Where it happened, captured then (`inspectorCaptureStack`): the
    /// report's stack trace, and its URL, line, column and script when
    /// `url` is empty - an unhandled rejection reported after the call that
    /// rejected returned, as Blink's PromiseRejectHandler captures its
    /// SourceLocation. An Error exception's own stack still wins. BORROWED.
    stack: ?*const InspectorStack = null,
    /// The engine's own record of the throw (`ErrorInfo.thrown_at`): the
    /// script that threw, without which a client is not shown the value -
    /// it may be one of another origin - and the stack of a value that has
    /// none itself. BORROWED.
    thrown_at: ?*const ThrowSite = null,
};

/// A JavaScript stack as the agent's inspector captured it
/// (`inspectorCaptureStack`); OWNED by whoever captured it until
/// `inspectorReleaseStack`.
pub const InspectorStack = opaque {};

/// An exception that waits for its report (`inspectorKeepException`).
pub const InspectorException = opaque {};

/// What a remote object id names (`inspectorUnwrap`): the value, OWNED, and
/// the realm it is of.
pub const InspectorUnwrapped = struct {
    value: Owned,
    realm: Context,
};

/// What a remote object id names (`inspectorUnwrapWithGroup`): the value,
/// OWNED, the realm it is of, and the session object group it belonged to
/// (OWNED by the caller's allocator when non-null).
pub const InspectorUnwrappedWithGroup = struct {
    value: Owned,
    realm: Context,
    object_group: ?[]u8,

    pub fn deinit(self: InspectorUnwrappedWithGroup, allocator: std.mem.Allocator) void {
        self.value.release();
        if (self.object_group) |grp| allocator.free(grp);
    }
};

/// Effective callable and source location of an event listener callback
/// (`inspectorFunctionLocation`): matches Blink
/// `JSBasedEventListener::GetEffectiveFunction` (unwrapping bound functions
/// and `{ handleEvent }` listener objects) and `v8::Function::GetScriptLocation`
/// (0-based line and column).
pub const InspectorFunctionLocation = struct {
    effective_function: Owned,
    script_id: i32,
    line_number: i32,
    column_number: i32,

    pub fn deinit(self: InspectorFunctionLocation) void {
        self.effective_function.release();
    }
};

/// Install (or, with null, remove) `agent`'s inspector client. `client`
/// BORROWED until removed or the agent ends.
pub inline fn installInspectorClient(agent: *Agent, client: ?*const InspectorClient) void {
    comptime gate(.inspector_protocol, "installInspectorClient");
    impl.installInspectorClient(agent, client);
}

/// A session of `agent`'s inspector in `group`, its messages to `channel`
/// (BORROWED until disconnected). OWNED: `inspectorDisconnect`.
pub inline fn inspectorConnect(agent: *Agent, group: InspectorGroup, channel: InspectorChannel) Error!*InspectorSession {
    comptime gate(.inspector_protocol, "inspectorConnect");
    return impl.inspectorConnect(agent, group, channel);
}

/// A session of `agent`'s inspector in `group` that takes up where an ended
/// one left off: `state` (BORROWED) is that session's `inspectorSessionState`,
/// and each of its domains enabled then is enabled again - Runtime tells
/// executionContextsCleared and makes the group's realms known, Debugger
/// sets its breakpoints again - as Chrome's renderer restores a DevTools
/// session's agents from its saved state when the session is attached to a
/// new renderer (a crashed tab's reload, GH #420: content/browser/devtools/
/// devtools_session.cc AttachToAgent's session_state_cookie_; V8's
/// V8InspectorSessionImpl from a saved state). OWNED: `inspectorDisconnect`.
pub inline fn inspectorConnectWithState(agent: *Agent, group: InspectorGroup, channel: InspectorChannel, state: []const u8) Error!*InspectorSession {
    comptime gate(.inspector_protocol, "inspectorConnectWithState");
    return impl.inspectorConnectWithState(agent, group, channel, state);
}

/// What `session` would take up again in another agent
/// (`inspectorConnectWithState`): its domains' state - what is enabled,
/// breakpoints, settings - as the engine keeps it (V8: V8InspectorSession::
/// state(), CBOR, and beside it the breakpoints by URL, which V8 leaves to its
/// embedder; GitHub #900). OWNED by `allocator`. Runs no script: callable
/// while the agent ends, its script stopped for good (GH #420: a crashed
/// renderer's session).
pub inline fn inspectorSessionState(session: *InspectorSession, allocator: std.mem.Allocator) Error![]u8 {
    comptime gate(.inspector_protocol, "inspectorSessionState");
    return impl.inspectorSessionState(session, allocator);
}

/// End a session: nothing more reaches its channel; its remote objects go.
pub inline fn inspectorDisconnect(session: *InspectorSession) void {
    comptime gate(.inspector_protocol, "inspectorDisconnect");
    impl.inspectorDisconnect(session);
}

/// One CDP request (UTF-8 JSON, BORROWED) for the session - a method
/// `inspectorCanDispatch` accepts. Its response comes on the channel, now or
/// later (an awaited promise: at a later microtask checkpoint). The microtasks
/// that the script it runs queues are part of it: they have run when the
/// response is made, and its `timeout` ends them too. (Called while script is
/// on the stack - the debugger is paused in one - they wait behind that
/// script's.)
pub inline fn inspectorDispatch(session: *InspectorSession, message: []const u8) void {
    comptime gate(.inspector_protocol, "inspectorDispatch");
    impl.inspectorDispatch(session, message);
}

/// Whether `method` ("Runtime.evaluate") is one the inspector answers.
pub inline fn inspectorCanDispatch(method: []const u8) bool {
    comptime gate(.inspector_protocol, "inspectorCanDispatch");
    return impl.inspectorCanDispatch(method);
}

/// Make a realm known to the inspector in its group (a realm known in
/// another group moves): every session of the group with Runtime enabled gets
/// Runtime.executionContextCreated. Answers its ExecutionContextId. The realm
/// is forgotten at its end, or by `inspectorContextDestroyed` /
/// `inspectorResetGroup`.
pub inline fn inspectorContextCreated(context: *const InspectorContext) Error!i64 {
    comptime gate(.inspector_protocol, "inspectorContextCreated");
    return impl.inspectorContextCreated(context);
}

/// The name that a context will have which `agent`'s inspector does not know yet,
/// for a host that tells its clients of a context before it is made
/// (`InspectorContext.known_as`). No other context gets it, whether that one is ever
/// made or not, and it is the context's from then on, whenever it is made.
pub inline fn inspectorReserveContext(agent: *Agent) Error!InspectorContextName {
    comptime gate(.inspector_protocol, "inspectorReserveContext");
    return impl.inspectorReserveContext(agent);
}

/// Forget a registered realm: Runtime.executionContextDestroyed.
pub inline fn inspectorContextDestroyed(realm: Context) void {
    comptime gate(.inspector_protocol, "inspectorContextDestroyed");
    impl.inspectorContextDestroyed(realm);
}

/// Forget every realm of `group`: Runtime.executionContextsCleared (a
/// top-level cross-document commit, before its new realms are registered).
pub inline fn inspectorResetGroup(agent: *Agent, group: InspectorGroup) void {
    comptime gate(.inspector_protocol, "inspectorResetGroup");
    impl.inspectorResetGroup(agent, group);
}

/// A registered realm's ExecutionContextId; null when it is not registered.
pub inline fn inspectorContextId(realm: Context) ?i64 {
    comptime gate(.inspector_protocol, "inspectorContextId");
    return impl.inspectorContextId(realm);
}

/// The registered realm of ExecutionContextId `id`, if any.
pub inline fn inspectorRealmOfContextId(agent: *Agent, id: i64) ?Context {
    comptime gate(.inspector_protocol, "inspectorRealmOfContextId");
    return impl.inspectorRealmOfContextId(agent, id);
}

/// `value` (BORROWED; a platform object as its wrapper in `realm`'s world) as
/// a Runtime.RemoteObject of the session, in `object_group`: its JSON text,
/// OWNED by `allocator`. `realm` must be registered in the session's group.
pub inline fn inspectorWrap(session: *InspectorSession, realm: Context, value: JSValue, object_group: []const u8, allocator: std.mem.Allocator) Error![]u8 {
    comptime gate(.inspector_protocol, "inspectorWrap");
    return impl.inspectorWrap(session, realm, value, object_group, allocator);
}

/// The value a remote object id of the session names, and its realm; null
/// when it names nothing (released, or another session's).
pub inline fn inspectorUnwrap(session: *InspectorSession, object_id: []const u8) Error!?InspectorUnwrapped {
    comptime gate(.inspector_protocol, "inspectorUnwrap");
    return impl.inspectorUnwrap(session, object_id);
}

/// Like `inspectorUnwrap`, also returning the object group `object_id`
/// belonged to (empty/null when the remote object had no group).
pub inline fn inspectorUnwrapWithGroup(session: *InspectorSession, object_id: []const u8, allocator: std.mem.Allocator) Error!?InspectorUnwrappedWithGroup {
    comptime gate(.inspector_protocol, "inspectorUnwrapWithGroup");
    return impl.inspectorUnwrapWithGroup(session, object_id, allocator);
}

/// Resolve an event listener callback (`callback`, BORROWED) in `realm` to its
/// effective callable (unwrapping bound functions and reading `.handleEvent` on
/// listener objects without running microtasks or propagating exceptions) and
/// its script location (0-based line/column). Null when not callable.
pub inline fn inspectorFunctionLocation(realm: Context, callback: JSValue) Error!?InspectorFunctionLocation {
    comptime gate(.inspector_protocol, "inspectorFunctionLocation");
    return impl.inspectorFunctionLocation(realm, callback);
}

/// The Console Standard's Logger step reached the inspector: console
/// `method` ("log", "warn", "table", ...) called with `args` (BORROWED) in
/// `realm`. Every session of the realm's group with Runtime enabled gets
/// Runtime.consoleAPICalled (and later ones, at Runtime.enable, the stored
/// message), its arguments wrapped and its stack captured by the inspector.
/// Nothing - one lookup - for an agent with no inspector.
pub inline fn inspectorConsoleMessage(realm: Context, method: []const u8, args: []const JSValue) void {
    comptime gate(.inspector_protocol, "inspectorConsoleMessage");
    impl.inspectorConsoleMessage(realm, method, args);
}

/// HTML "report an exception" / an unhandled rejection reached the
/// inspector: Runtime.exceptionThrown to the realm's group, with the stack
/// of `exception` (BORROWED) or the current one. Answers the exception's id
/// (for `inspectorExceptionRevoked`), 0 when nothing was reported - no
/// inspector, or the realm unregistered.
pub inline fn inspectorExceptionThrown(realm: Context, exception: JSValue, details: *const InspectorExceptionDetails) u32 {
    comptime gate(.inspector_protocol, "inspectorExceptionThrown");
    return impl.inspectorExceptionThrown(realm, exception, details);
}

/// What `inspectorExceptionThrown` would report, kept until it is known whether anybody is told of it: a worker's exception that its `Worker` object may
/// still handle, on another thread. Everything BORROWED there is the engine's own here. OWNED - release with `inspectorReleaseException`, on the agent's
/// thread and before the realm ends. Null when there is nobody to tell: no inspector, or the realm unregistered.
pub inline fn inspectorKeepException(realm: Context, exception: JSValue, details: *const InspectorExceptionDetails) ?*InspectorException {
    comptime gate(.inspector_protocol, "inspectorKeepException");
    return impl.inspectorKeepException(realm, exception, details);
}

/// `inspectorExceptionThrown` of what `inspectorKeepException` kept.
pub inline fn inspectorTellException(kept: *const InspectorException) u32 {
    comptime gate(.inspector_protocol, "inspectorTellException");
    return impl.inspectorTellException(kept);
}

/// Free what `inspectorKeepException` kept.
pub inline fn inspectorReleaseException(kept: *InspectorException) void {
    comptime gate(.inspector_protocol, "inspectorReleaseException");
    impl.inspectorReleaseException(kept);
}

/// The running script's stack, as the inspector of `realm`'s agent would
/// report it, kept for a report made later (`InspectorExceptionDetails.
/// stack`): HostPromiseRejectionTracker's "reject" runs inside the call
/// that rejected, after which nothing of it is on the stack. OWNED - release
/// with `inspectorReleaseStack`. Null when the agent has no inspector (or no
/// script runs).
pub inline fn inspectorCaptureStack(realm: Context) ?*InspectorStack {
    comptime gate(.inspector_protocol, "inspectorCaptureStack");
    return impl.inspectorCaptureStack(realm);
}

/// Free a stack `inspectorCaptureStack` captured.
pub inline fn inspectorReleaseStack(stack: *InspectorStack) void {
    comptime gate(.inspector_protocol, "inspectorReleaseStack");
    impl.inspectorReleaseStack(stack);
}

/// A rejection reported by `inspectorExceptionThrown` got a handler:
/// Runtime.exceptionRevoked.
pub inline fn inspectorExceptionRevoked(realm: Context, exception_id: u32, message: []const u8) void {
    comptime gate(.inspector_protocol, "inspectorExceptionRevoked");
    impl.inspectorExceptionRevoked(realm, exception_id, message);
}

/// The running script's stack as CDP's Runtime.StackTrace JSON (at most
/// `max_frames`, 0: all), OWNED by `allocator`; null when no script runs or
/// the agent has no inspector (Network initiators, console messages a host
/// builds itself).
pub inline fn inspectorStackTrace(agent: *Agent, max_frames: u32, allocator: std.mem.Allocator) Error!?[]u8 {
    comptime gate(.inspector_protocol, "inspectorStackTrace");
    return impl.inspectorStackTrace(agent, max_frames, allocator);
}

// ============================================================================
// 4.3 Running script (HTML 8.1.4)
// ============================================================================

/// HTML "run a classic script": what it throws is reported, then script is
/// cleaned up after. `host_defined` is what an `import()` from the script
/// names as its referrer, BORROWED for the call; null for none.
///
/// A script the host's abort ended (HTML 8.1.4.5: "abort the script without
/// an exception") is not reported: ScriptAborted, as is every classic-script
/// operation's, a killed agent's refusal included (GitHub #612). V8 and
/// Blink report no termination either (Isolate::ReportPendingMessages;
/// v8_initializer.cc MessageHandlerInMainThread).
pub inline fn runClassicScript(realm: Context, source: ScriptSource, url: []const u8, host_defined: ?ScriptHostDefined, reporter: Reporter) Error!void {
    runtime.native_holds.assertNone(realm.agent, "runClassicScript");
    return impl.runClassicScript(realm, source, url, host_defined, reporter);
}

/// The classic script's host record and muted-errors flag (HTML 8.1.4.1).
/// The first is borrowed as for runClassicScript; the flag is copied into
/// the script and applies to later calls into its functions too.
pub const ClassicScriptOptions = struct {
    host_defined: ?ScriptHostDefined = null,
    muted_errors: bool = false,
    /// HTML "run a classic script" step 3 - Long Animation Frames "record
    /// classic script execution start time" - which comes after "create a
    /// classic script" (ParseScript) and before "prepare to run script" and
    /// ScriptEvaluation: the operation creates and runs the script in one
    /// call, so it calls these steps between the two, once, with `data` -
    /// whether the script parsed or not (step 6 rethrows a parse error after
    /// step 3). Run on the agent's thread; they run no script. Blink records
    /// the same moment in V8ScriptRunner::RunCompiledScript (probe::
    /// ExecuteScript, after compilation). Null: none.
    evaluation_starting: ?EvaluationStarting = null,
};

/// `ClassicScriptOptions.evaluation_starting`: the host's steps and their
/// data, BORROWED for the operation's call.
pub const EvaluationStarting = struct {
    steps: RealmSteps,
    data: ?*anyopaque = null,
};

/// HTML "run a classic script", preserving the script's muted-errors flag
/// for HostPromiseRejectionTracker. The reporter handles runtime errors as
/// for runClassicScript; the existing convenience operation defaults false.
pub inline fn runClassicScriptWithOptions(realm: Context, source: ScriptSource, url: []const u8, options: ClassicScriptOptions, reporter: Reporter) Error!void {
    runtime.native_holds.assertNone(realm.agent, "runClassicScriptWithOptions");
    return impl.runClassicScriptWithOptions(realm, source, url, options, reporter);
}

/// HTML "run a classic script" with rethrow errors true - what
/// importScripts() runs each script with ("import scripts into worker global
/// scope" step 6.2), from inside a call from script. Nothing is reported;
/// "clean up after running script" runs before it returns either way. Step 8:
/// - muted errors false (8.1): "Rethrow evaluationStatus.[[Value]]" - the
///   call fails with ExceptionPending, and the ORIGINAL exception is pending,
///   a parse error included, with the location it was thrown at: when the
///   calling script leaves it uncaught, it is reported in the script that
///   threw it, not at the call (V8: TryCatch::ReThrow, as Blink's
///   V8ScriptRunner does; Isolate::ThrowException would locate it anew);
/// - muted errors true (8.2): "Throw a "NetworkError" DOMException" - the
///   engine clears the exception and the call fails with MutedScriptError;
///   the host throws the NetworkError.
/// `host_defined` is as runClassicScript's.
pub inline fn runClassicScriptRethrowingErrors(realm: Context, source: ScriptSource, url: []const u8, host_defined: ?ScriptHostDefined, muted_errors: bool) Error!void {
    runtime.native_holds.assertNone(realm.agent, "runClassicScriptRethrowingErrors");
    return impl.runClassicScriptRethrowingErrors(realm, source, url, host_defined, muted_errors);
}

/// A classic script's completion value - for host scripts (the harness,
/// WebDriver, the REPL) and HTML "evaluate a javascript: URL". What it throws
/// is reported, and the call fails with ExceptionReported. OWNED.
pub inline fn evaluateClassicScript(realm: Context, source: ScriptSource, url: []const u8, host_defined: ?ScriptHostDefined, reporter: Reporter) Error!Owned {
    runtime.native_holds.assertNone(realm.agent, "evaluateClassicScript");
    return impl.evaluateClassicScript(realm, source, url, host_defined, reporter);
}

/// As evaluateClassicScript, the completion value then ECMAScript
/// ToString'd: OWNED, allocated with `allocator`. What the script or ToString
/// throws is reported, and the call fails.
pub inline fn evaluateClassicScriptToString(realm: Context, source: ScriptSource, url: []const u8, host_defined: ?ScriptHostDefined, allocator: std.mem.Allocator, reporter: Reporter) Error![]u8 {
    runtime.native_holds.assertNone(realm.agent, "evaluateClassicScriptToString");
    return impl.evaluateClassicScriptToString(realm, source, url, host_defined, allocator, reporter);
}

/// What `evaluateReplScript` did with console input.
pub const ReplInput = enum {
    /// The input is being evaluated: exactly one of the steps runs.
    evaluating,
    /// The input ends before its syntax does - an unterminated block,
    /// argument list or template literal: nothing ran, no step runs, and
    /// `data` stays the caller's. A console reads another line and offers the
    /// whole input again, as Chrome DevTools and Node's REPL do. The ANSWER
    /// is engine-neutral; how it is detected is each adapter's (V8: the
    /// SyntaxError's message, "Unexpected end of input" or "Unterminated
    /// template literal" - Chrome DevTools' own test).
    incomplete,
};

/// [repl_mode] Evaluate `source` (UTF-8) as console input in `realm`'s global
/// scope, in REPL mode - what Chrome DevTools' console does (the DevTools
/// protocol's Runtime.evaluate `replMode`: "enables `let` re-declaration and
/// top-level `await`"; V8 calls such a script a REPL script). The input runs
/// as script in the realm, as a console's does - its declarations become the
/// realm's global bindings - and nothing else of the console is put on the
/// realm's global object.
///
/// A REPL script completes asynchronously - it may await - so its outcome
/// reaches the host as a promise reaction does (`PromiseReactionSteps`):
/// - `fulfilled`, with the input's completion value (BORROWED for the call;
///   `retainValue` keeps it). A completion value that is itself a promise or
///   a thenable is handed over as it is, never adopted: `Promise.resolve(1)`
///   completes with the promise, as the console shows it;
/// - `rejected`, with what the input threw, or the rejection of a promise it
///   awaited (BORROWED) - an uncaught exception, for the console to print;
/// - `dropped`: it never completed - its realm ended first, the engine
///   collected what it awaited, or the agent ended. Frees `data`.
/// Exactly one runs, once, unless the call fails or answers `.incomplete`.
/// One may run before this returns (a SyntaxError); the others run as
/// promise jobs, at a microtask checkpoint of the realm's agent - so the
/// host runs the event loop (Browser.spinEventLoopUntil) until one has.
/// What the input throws is the host's to show; nothing reports it (no
/// `error` event), as nothing does for Chrome's console.
pub inline fn evaluateReplScript(realm: Context, source: []const u8, steps: *const PromiseReactionSteps, data: ?*anyopaque) Error!ReplInput {
    comptime gate(.repl_mode, "evaluateReplScript");
    runtime.native_holds.assertNone(realm.agent, "evaluateReplScript");
    return impl.evaluateReplScript(realm, source, steps, data);
}

/// HTML "getting the current value of the event handler", step 3: the
/// handler's function. Null after reporting a SyntaxError.
pub inline fn compileEventHandler(realm: Context, source: *const EventHandlerSource, reporter: Reporter) Error!?Owned {
    return impl.compileEventHandler(realm, source, reporter);
}

/// HTML "prepare to run script" (8.1.4.3). OWNED: `cleanUpAfterRunningScript`.
pub inline fn prepareToRunScript(realm: Context) Error!ScriptScope {
    runtime.native_holds.assertNone(realm.agent, "prepareToRunScript");
    return impl.prepareToRunScript(realm);
}

/// HTML "clean up after running script": a microtask checkpoint when the
/// JavaScript execution context stack is then empty - the checkpoint of the
/// realm's own event loop: with [window_agent_microtask_queues], its window
/// agent's queue alone (Blink: V8ScriptRunner's MicrotasksScope on the
/// context's queue); another window agent's jobs wait for its own.
pub inline fn cleanUpAfterRunningScript(scope: ScriptScope) void {
    impl.cleanUpAfterRunningScript(scope);
}

/// Run `steps` synchronously with `realm` as the current realm. No task
/// boundary, no checkpoint.
pub inline fn runInRealm(realm: Context, steps: RealmSteps, data: ?*anyopaque) Error!void {
    return impl.runInRealm(realm, steps, data);
}

/// `runInRealm` for the host's own steps that a script may hear of: they fire
/// events, and unload, end or replace what the realm shows. They name the realm in all
/// that they ask the engine for. In a realm that waits (WindowRealmOptions.waits)
/// nobody listens and no value is a script's, so the steps run with nothing entered,
/// and the realm goes on waiting, unless one of them does need it: a handler that
/// stands in the markup.
pub fn runStepsOf(realm: Context, steps: RealmSteps, data: ?*anyopaque) Error!void {
    if (realm.waitsForEngine()) return steps(data);
    return runInRealm(realm, steps, data);
}

/// HTML "queue a global task", the task's run side: run `steps` as a task of
/// `realm`, then do what ends a task there (a worker's turn end).
pub inline fn runTaskInRealm(realm: Context, steps: RealmSteps, data: ?*anyopaque) Error!void {
    return impl.runTaskInRealm(realm, steps, data);
}

/// HTML "perform a microtask checkpoint" for `agent`'s event loop at its own
/// points (a task's end, the parser's): every microtask queue of the agent -
/// its own, then [window_agent_microtask_queues] each window agent's, in the
/// order they were made, as Blink's task end runs the isolate's default
/// queue and then every agent's (MainThreadSchedulerImpl::
/// PerformMicrotaskCheckpoint). A queue is not run while a termination is
/// in force (its jobs wait for the next checkpoint). Where the engine lacks
/// `microtask_checkpoint_control` it drains on its own, and this does nothing.
pub inline fn performMicrotaskCheckpoint(agent: *Agent) Error!void {
    runtime.native_holds.assertNone(agent, "performMicrotaskCheckpoint");
    return impl.performMicrotaskCheckpoint(agent);
}

/// HTML: `agent`'s event loop's "performing a microtask checkpoint" - true
/// while a microtask of any of the agent's queues runs, from the first of a
/// checkpoint to its last, so that the event loop's currently running task is
/// that microtask and not the task the checkpoint follows ("perform a
/// microtask checkpoint" steps 2 and 3.2). On the agent's thread, at any
/// time. An engine that drains its queue itself and does not say when -
/// JavaScriptCore, QuickJS - answers false, as does the test adapter.
/// tests/v8/evt657_r5_performing_checkpoint_test.zig pins the contract.
pub inline fn performingMicrotaskCheckpoint(agent: *Agent) bool {
    return impl.performingMicrotaskCheckpoint(agent);
}

/// HTML "queue a microtask": `steps(data)` at `agent`'s next checkpoint -
/// the surrounding agent's event loop's microtask queue: with
/// [window_agent_microtask_queues], the window agent's of the realm current
/// when it is queued (the realm whose script or native step queues it), so it
/// runs in order with that realm's promise jobs, else the agent's own. Not
/// the agent's own queue always: the runtime.EventLoop interface's
/// microtasks (the streams' async promise steps, an image element's update)
/// come here from their realm's script, and in the agent's own queue they
/// would run out of order with that realm's promise jobs. Steps that are a
/// window agent's whatever realm is current go through `queueAgentMicrotask`.
/// `data` BORROWED until then; a microtask still queued when
/// the agent is torn down is dropped. The steps run with no realm entered:
/// what needs one enters it (runInRealm). There is no dropped end: a
/// microtask that never runs never tells the host, so `data` that must be
/// freed goes through `queueRealmMicrotask` instead.
pub inline fn queueMicrotask(agent: *Agent, steps: RealmSteps, data: ?*anyopaque) Error!void {
    return impl.queueMicrotask(agent, steps, data);
}

/// HTML "queue a microtask" on the surrounding agent's event loop, the agent
/// being `realm`'s: `steps(data)` at that event loop's next checkpoint - with
/// [window_agent_microtask_queues], `realm`'s window agent's queue, whichever
/// realm is current when it is queued; else the agent's own, as
/// `queueMicrotask`. For steps that are the AGENT's, not the realm's - a
/// mutation observer's notify, a custom element backup queue's processing, a
/// timer's nesting reset: like `queueMicrotask` there is no dropped end, and
/// `realm`'s end does not drop them. The steps run with no realm entered.
/// Blink queues these on the relevant object's agent's event loop
/// (MutationObserverAgentData and CustomElementReactionStack are each a
/// Supplement<Agent>; scheduler::EventLoop::EnqueueMicrotask). JSC, QuickJS
/// and the test adapter answer NotSupported, as for `queueMicrotask`.
pub inline fn queueAgentMicrotask(realm: Context, steps: RealmSteps, data: ?*anyopaque) Error!void {
    return impl.queueAgentMicrotask(realm, steps, data);
}

/// HTML "report an exception" step 2, "extract error information" from a
/// thrown `value`: the strings allocated with `allocator`, `error_value`
/// BORROWED from `value`.
pub inline fn extractErrorInformation(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error!ErrorInfo {
    return impl.extractErrorInformation(realm, value, allocator);
}

/// CSP 2.4.1 step 2: "if the user agent is currently executing script, and
/// can extract a source file's URL, line number, and column number" - where
/// `agent`'s running script is: the topmost frame of the agent's execution
/// context stack that belongs to a script, and the call being made there.
/// Runs no script. Null when no script is running, or when the engine
/// cannot say (JavaScriptCore and QuickJS: always). Blink's
/// SourceLocation::Capture.
pub inline fn runningScriptLocation(agent: *Agent, allocator: std.mem.Allocator) Error!?ScriptLocation {
    return impl.runningScriptLocation(agent, allocator);
}

/// Where a function was defined (`functionDefinitionLocation`).
pub const FunctionDefinitionLocation = struct {
    /// The URL the script the function was defined in was compiled with
    /// (its resource name: for an external classic script the URL it was
    /// requested from, before any redirect - LoAF's "exposed source URL" -
    /// for an inline one its document's URL); "" for none. OWNED by the
    /// allocator the operation was given.
    url: []u8,
    /// The script's muted errors: a classic script whose response was
    /// CORS-cross-origin. When true, nothing below is given (LoAF "apply
    /// source location" step 5).
    muted_errors: bool,
    /// The function's name - its own "name", as defined, not one a caller
    /// inferred (V8 Function::GetName, as Blink); "" for an anonymous one
    /// and when muted. OWNED like `url`.
    name: []u8,
    /// The 0-based position in the script's source where the function is
    /// defined; -1 when muted.
    char_position: i64,
    /// The 1-based line and column of that position; -1 when muted or
    /// unknown.
    line: i64,
    column: i64,

    pub fn deinit(self: FunctionDefinitionLocation, allocator: std.mem.Allocator) void {
        allocator.free(self.url);
        allocator.free(self.name);
    }
};

/// Long Animation Frames 3.2.2 "apply source location" steps 1-2 and 5-9:
/// "the script where `callback` was defined", and its name and position
/// there. `function` (BORROWED; read in `realm`) is followed through a bound
/// function to its [[BoundTargetFunction]], as Blink's
/// CaptureScriptSourceLocation follows v8::Function::GetBoundFunction
/// (third_party/blink/renderer/core/frame/animation_frame_timing_monitor.cc).
/// Null when it is not a function, or when it was defined in no script (a
/// built-in function, a host's) - and where the engine cannot say
/// (JavaScriptCore and QuickJS: always). Runs no script.
pub inline fn functionDefinitionLocation(realm: Context, function: JSValue, allocator: std.mem.Allocator) Error!?FunctionDefinitionLocation {
    return impl.functionDefinitionLocation(realm, function, allocator);
}

/// A JavaScript module's [[HostDefined]].
pub const ModuleHostDefined = struct {
    /// The host's module script, handed back for import.meta (HostHooks.importMetaUrl) as long as the record is the host's.
    module: *anyopaque,
    /// What an `import()` in the module names as its referrer, BORROWED for the call.
    referrer: ScriptHostDefined,
};

/// ECMAScript ParseModule. `start` is where `source` starts in its resource
/// (an inline module script's text in its document; `.{}` for a module of
/// its own), as `SourcePosition` says.
pub inline fn parseModule(realm: Context, source: []const u8, start: SourcePosition, url: []const u8, host_defined: ?ModuleHostDefined) Error!ParseResult {
    comptime gate(.module_scripts, "parseModule");
    return impl.parseModule(realm, source, start, url, host_defined);
}

/// `parseModule` of a resource whose text, `source`, another thread has parsed
/// as a module's (`scriptStreamBegin`): it is exactly what was pushed. The
/// record is made from that parse where it has ended, and from `source` where
/// it was rejected or has not. The stream stays its owner's, who releases it
/// after the call.
pub inline fn parseStreamedModule(realm: Context, source: []const u8, stream: *ScriptStream, url: []const u8, host_defined: ?ModuleHostDefined) Error!ParseResult {
    comptime gate(.module_scripts, "parseStreamedModule");
    return impl.parseStreamedModule(realm, source, stream, url, host_defined);
}

/// HTML "create a JSON module script": ParseJSONModule.
pub inline fn parseJSONModule(realm: Context, source: []const u8, url: []const u8, host_defined: ?*anyopaque) Error!ParseResult {
    comptime gate(.module_scripts, "parseJSONModule");
    return impl.parseJSONModule(realm, source, url, host_defined);
}

/// ECMA-262 CreateDefaultExportSyntheticModule(defaultExport): a Synthetic
/// Module Record whose only export, "default", is `value` (BORROWED) once
/// it is evaluated - what HTML "create a CSS module script" step 6 makes of
/// the constructed CSSStyleSheet. `url` names the module (its resource
/// name); `host_defined` is the host's module script, as ModuleHostDefined.module. The record is
/// OWNED (releaseModuleRecord).
pub inline fn createDefaultExportSyntheticModule(realm: Context, value: JSValue, url: []const u8, host_defined: ?*anyopaque) Error!*ModuleRecord {
    comptime gate(.module_scripts, "createDefaultExportSyntheticModule");
    return impl.createDefaultExportSyntheticModule(realm, value, url, host_defined);
}

/// A Module Record's [[RequestedModules]], allocated with `allocator`.
pub inline fn moduleRequests(record: *ModuleRecord, allocator: std.mem.Allocator) Error![]ModuleRequest {
    comptime gate(.module_scripts, "moduleRequests");
    return impl.moduleRequests(record, allocator);
}

/// Link(): each request resolved through `resolve`. The link error (OWNED),
/// or null.
pub inline fn linkModule(realm: Context, record: *ModuleRecord, resolve: ResolveModule, data: ?*anyopaque) Error!?Owned {
    comptime gate(.module_scripts, "linkModule");
    return impl.linkModule(realm, record, resolve, data);
}

/// Evaluate(). An evaluation the host's abort ended (HTML 8.1.4.5) is
/// ScriptAborted - never `.rejected`, which the host reports (HTML "run a
/// module script" step 8): the abort ends the script "without an exception"
/// (GitHub #612).
pub inline fn evaluateModule(realm: Context, record: *ModuleRecord) Error!ModuleEvaluation {
    comptime gate(.module_scripts, "evaluateModule");
    runtime.native_holds.assertNone(realm.agent, "evaluateModule");
    return impl.evaluateModule(realm, record);
}

/// FinishLoadingImportedModule for an `import()`; ends the host's ownership
/// of `request`.
pub inline fn finishDynamicImport(request: *ImportRequest, outcome: DynamicImportOutcome) void {
    comptime gate(.module_scripts, "finishDynamicImport");
    impl.finishDynamicImport(request, outcome);
}

/// Ends the host's ownership of `request` WITHOUT settling its promise: the
/// engine lets go of what it kept for the import (the realm and the promise
/// capability) and runs no script. For an import whose document is
/// destroyed: HTML "destroy a document" aborts it - step 2 of "abort a
/// document" cancels its fetches, "discarding any tasks queued for them" -
/// and removes its tasks (step 5), so FinishLoadingImportedModule never
/// runs and the promise stays pending. Blink's design: its
/// ScriptPromiseResolver is detached at ContextDestroyed and never settles
/// (DynamicImportTreeClient::NotifyModuleTreeLoadFinished returns once the
/// context is gone).
pub inline fn discardDynamicImport(request: *ImportRequest) void {
    comptime gate(.module_scripts, "discardDynamicImport");
    impl.discardDynamicImport(request);
}

pub inline fn releaseModuleRecord(record: *ModuleRecord) void {
    comptime gate(.module_scripts, "releaseModuleRecord");
    impl.releaseModuleRecord(record);
}

// ============================================================================
// 4.4 Invoking callbacks (WebIDL 3.x)
// ============================================================================

/// WebIDL "invoke a callback function". `realm` is where the callback is read
/// - a realm of its agent; the call runs in the function's associated realm
/// (prepare to run script there), with the callback's context as the
/// incumbent (prepare to run a callback), then cleans up. `callback` is
/// BORROWED.
///
/// A callback whose associated realm's global is a Window whose associated
/// Document is not fully active - a realm destroyWindowRealm detached: a
/// navigation replaced its document, or its navigable was destroyed - is not
/// run: OperationFailed, with nothing called, thrown or reported. DOM inner
/// invoke step 8 skips such a listener; Blink (IsCallbackFunctionRunnable) and
/// Gecko (CallbackObject::CallSetup) refuse every such callback.
///
/// A call the host's abort ended (HTML 8.1.4.5: abortRunningScript,
/// abortInterruptedScript, killAgent, the memory limit) - in the call, in
/// its return value's conversion, or before it, a killed agent refusing it -
/// is ScriptAborted: nothing thrown, nothing reported under "report", and
/// the caller treats it as the abort it is, never as a failure (Error;
/// GitHub #612). The typed invocations below answer the same.
///
/// `identifier` is the callback type's identifier ("FrameRequestCallback",
/// "TimerHandler:setTimeout", ...) - what Long Animation Frames reports as
/// the invoker (HostHooks.recordTimingInfoForUserCallback), static for the
/// call; "" for none. The typed operations take theirs from
/// `ReturnOptions.identifier`.
pub inline fn invokeCallbackFunction(realm: Context, identifier: []const u8, callback: *const CallbackFunction, this_arg: CallbackThis, args: []const JSValue, behavior: ExceptionBehavior) Error!Completion {
    runtime.native_holds.assertNone(realm.agent, "invokeCallbackFunction");
    return impl.invokeCallbackFunction(realm, identifier, callback, this_arg, args, behavior);
}

/// WebIDL "construct a callback function" (3.12): Construct(F, args) for a
/// callback function type value used as a constructor - HTML's custom
/// element constructors ("create an element" step 5.1.4, "upgrade an
/// element" step 8). `realm` and the incumbent as for invokeCallbackFunction:
/// the construction runs in F's associated realm (prepare to run script
/// there) with the callback's context as the incumbent (prepare to run a
/// callback), then cleans up. `callback` and `args` are BORROWED.
///
/// The result is a Completion, OWNED either way: `.normal`, the constructed
/// object (its conversion to the callback's return type is the caller's, as
/// for invokeCallbackFunction); `.throw`, what Construct threw - or, for step
/// 3 ("If IsConstructor(F) is false, throw a TypeError"), a new TypeError of
/// `realm`, made before any script is prepared. There is no exception
/// behavior: construction always hands a throw back, for the caller to
/// rethrow (`throwValue`) or report.
///
/// A constructed platform object comes back as its wrapper, a `.handle`:
/// `convertToPlatformObject` reads its instance. An *Instance result does not
/// root a wrapper. An impl that holds an element's wrapper only through the
/// Owned keeps that Owned (or another hold of its own) until its caller has
/// the value: between the impl's return and the binding wrapping the result,
/// a [CEReactions] end can run script, and so a collection.
/// `keepPlatformObjectAlive` is counted per owner (pending activity), so a
/// second, independent keep is safe: each owner releases only its own.
///
/// A callback of a Window whose associated Document is not fully active is
/// not run, as for invokeCallbackFunction: OperationFailed; one the host's
/// abort ended, or its killed agent refused, is ScriptAborted, as there.
/// `identifier` as for invokeCallbackFunction.
pub inline fn constructCallbackFunction(realm: Context, identifier: []const u8, callback: *const CallbackFunction, args: []const JSValue) Error!Completion {
    runtime.native_holds.assertNone(realm.agent, "constructCallbackFunction");
    return impl.constructCallbackFunction(realm, identifier, callback, args);
}

/// WebIDL "call a user object's operation": a callback interface value
/// called as a function, or through its `operation`. `realm` and the
/// incumbent as for invokeCallbackFunction; `callback` is BORROWED. A
/// callback of a Window whose associated Document is not fully active is not
/// run, as for invokeCallbackFunction: OperationFailed; a call the host's
/// abort ended - its Get of the operation included - or its killed agent
/// refused is ScriptAborted, as there. `identifier` is the callback
/// interface's identifier ("NodeFilter", ...), as for
/// invokeCallbackFunction.
pub inline fn callUserObjectOperation(realm: Context, identifier: []const u8, callback: *const CallbackInterface, operation: []const u8, this_arg: CallbackThis, args: []const JSValue, behavior: ExceptionBehavior) Error!Completion {
    runtime.native_holds.assertNone(realm.agent, "callUserObjectOperation");
    return impl.callUserObjectOperation(realm, identifier, callback, operation, this_arg, args, behavior);
}

/// Extra WebIDL return/conversion metadata that a Zig type `R` cannot carry on
/// its own: the generated interface type when `R` is `*runtime.Instance` (or
/// optional/sequence of it), whether a floating-point return is restricted
/// (`double`/`float` vs `unrestricted`), or whether a `[]const u8` return is a
/// `ByteString` rather than a `USVString`.
pub const ReturnOptions = struct {
    interface: ?type = null,
    restricted_float: bool = false,
    byte_string: bool = false,
    /// The callback type's identifier, for HostHooks.
    /// recordTimingInfoForUserCallback (Long Animation Frames' invoker name;
    /// Blink's class_like_name_, generated per callback type); "" for none.
    identifier: []const u8 = "",
};

/// A converted IDL value from a callback invocation or construction, kept
/// together with the owned JavaScript value that roots any borrowed references
/// inside `value` (an `*Instance` wrapper, a dictionary's `any` handles, etc.)
/// until the caller releases it with `release(allocator)` / `releaseReturned`.
pub fn Held(comptime R: type) type {
    return struct {
        value: R,
        js: Owned,

        pub fn release(self: @This(), allocator: std.mem.Allocator) void {
            releaseReturned(R, allocator, self);
        }
    };
}

/// Outcome of a typed callback invocation or construction:
/// either a normal converted value (`Held(R)`, OWNED) or a thrown exception
/// (`Owned`, OWNED).
pub fn Returned(comptime R: type) type {
    return union(enum) {
        normal: Held(R),
        throw: Owned,
    };
}

/// WebIDL "invoke a callback function" (3.12) with typed WebIDL arguments
/// (step 10, tuple of IDL values, `webidl.Opt(T)` missing/trailing truncation,
/// or trailing `[]const JSValue` variadic tail) and typed return conversion to
/// `R` (step 13, inside the callback's prepared realm and incumbent scope
/// before step 14 clean-up). `callback` is BORROWED; the returned `Returned(R)`
/// is OWNED.
pub inline fn invokeCallbackFunctionAs(
    comptime R: type,
    comptime return_options: ReturnOptions,
    realm: Context,
    callback: *const CallbackFunction,
    this_arg: CallbackThis,
    args: anytype,
    behavior: ExceptionBehavior,
    allocator: std.mem.Allocator,
) Error!Returned(R) {
    runtime.native_holds.assertNone(realm.agent, "invokeCallbackFunctionAs");
    return impl.invokeCallbackFunctionAs(R, return_options, realm, callback, this_arg, args, behavior, allocator);
}

/// How a Promise-returning callback function converts a normal JS return value V:
/// - `.webidl`: literal WebIDL 3.2.24 — always a new `%Promise%` in F's
///   associated realm resolved with V (`NewPromiseCapability` + `Resolve(V)`,
///   +2 microtask ticks when V is already a `%Promise%`). Required by WHATWG
///   Streams (`streams/transform-streams/{cancel,errors,general}.any.js`:
///   232/232 PASS when both `startPromise` and `cancel()` follow WebIDL 3.2.24).
/// - `.promise_resolve`: ECMAScript `PromiseResolve(%Promise%, V)` — passes a
///   same-realm `%Promise%` through unchanged (`delta = 0` microtask ticks,
///   `thenGets = 0`), while non-promises, thenables, subclasses and cross-realm
///   promises still wrap in a new `%Promise%` of F's realm. Used where golden
///   rule 2 (Chrome 157 + Firefox 159/161 2-of-3 majority) requires 0 extra
///   ticks (`navigation-api/ordering-and-transition/*-intercept-reject.html`
///   wpt.fyi `cc74d2669f`, `ViewTransition`, `LockManager`).
pub const PromiseResolution = enum { webidl, promise_resolve };

/// WebIDL "invoke a callback function" (3.12) for a callback whose return type
/// is `Promise<T>`: step 10 typed arguments; step 13 converts a normal result
/// per `resolution` in F's associated realm; step 14.7-14.9 converts an abrupt
/// completion (from the call or from `Get(V, "constructor")` under
/// `.promise_resolve`) into a promise rejected with the thrown value in F's
/// associated realm. Never returns a JS throw; the returned `Owned` is OWNED.
/// `identifier` is the callback type's, for HostHooks.
/// recordTimingInfoForUserCallback (as `ReturnOptions.identifier` is for the
/// typed invocations); "" for none.
pub inline fn invokeCallbackFunctionToPromise(
    comptime resolution: PromiseResolution,
    comptime identifier: []const u8,
    realm: Context,
    callback: *const CallbackFunction,
    this_arg: CallbackThis,
    args: anytype,
) Error!Owned {
    runtime.native_holds.assertNone(realm.agent, "invokeCallbackFunctionToPromise");
    return impl.invokeCallbackFunctionToPromise(resolution, identifier, realm, callback, this_arg, args);
}

/// `invokeCallbackFunctionToPromise(.webidl, ...)` for a caller that only
/// waits for the promise, and shows it to nobody.
///
/// Null: the promise is one resolved with a value that is no object -
/// undefined, for a callback that is not callable (3.12 step 4) - and was
/// NEVER MADE. Resolving with such a value runs no script and settles at once
/// (ECMA-262 27.2.1.3.2 step 8), so what the caller would react to is a
/// promise already fulfilled, in the callback's realm, that nothing else ever
/// sees: it runs its steps in a microtask of its own, as that reaction would.
///
/// Otherwise the promise, OWNED: resolved with the object the callback
/// returned - whose `then` is read once, in this call, as
/// invokeCallbackFunctionToPromise reads it - or rejected with what it threw.
/// Made in the callback's associated realm, which only the engine still knows
/// after the call (WebIDL 3.2.24).
///
/// An error is neither: nothing was called (OperationFailed, a refused realm),
/// or the host's abort ended the call (ScriptAborted). The callback has run
/// once at most, whatever the answer. `callback`, `this_arg` and `args` are
/// BORROWED, and read before any script runs, never after: the callback may
/// end the holder of all three.
pub inline fn invokeCallbackFunctionToResult(
    comptime identifier: []const u8,
    realm: Context,
    callback: *const CallbackFunction,
    this_arg: CallbackThis,
    args: anytype,
) Error!?Owned {
    runtime.native_holds.assertNone(realm.agent, "invokeCallbackFunctionToResult");
    return impl.invokeCallbackFunctionToResult(identifier, realm, callback, this_arg, args);
}

/// WebIDL "construct a callback function" (3.12) with typed arguments (step 9)
/// and typed return conversion to `R` (step 12, inside the callback's prepared
/// realm and incumbent scope before step 13 clean-up). Always returns `.throw`
/// on abrupt completion or non-constructor (step 3); `Held(R).js` keeps a
/// constructed platform object's wrapper alive across GC until released.
pub inline fn constructCallbackFunctionAs(
    comptime R: type,
    comptime return_options: ReturnOptions,
    realm: Context,
    callback: *const CallbackFunction,
    args: anytype,
    allocator: std.mem.Allocator,
) Error!Returned(R) {
    runtime.native_holds.assertNone(realm.agent, "constructCallbackFunctionAs");
    return impl.constructCallbackFunctionAs(R, return_options, realm, callback, args, allocator);
}

/// What `constructElement`'s caller answers in place of HostHooks.
/// htmlConstructor's two steps: it knows what they would look up. In the
/// caller's frame, for as long as the class runs.
pub const ElementMaker = struct {
    /// HTML 3.2.3 "HTML element constructors" for a construct call whose
    /// NewTarget is the class being constructed and whose active function
    /// object is `interface`'s interface object in the realm it is constructed
    /// in, steps 10-11 done: step 9, or steps 12, 13 and 15, as
    /// HTMLConstructorHooks.finish has them - steps 2-8 are what the caller
    /// knows. Asked for each such call: a class may construct itself again.
    /// Runs no script, leaves nothing pending and starts no collection. Null,
    /// with nothing done: the hooks are asked.
    make: *const fn (maker: *ElementMaker) ?HTMLConstructed,
    interface: *const runtime.VTable,
};

/// Who keeps the wrapper of an element that `constructElement` answers with
/// as `made`: nothing of it is the caller's to release.
pub const ElementKeeper = enum {
    /// The binding call whose steps the caller runs, until it returns - with
    /// nothing of the engine's between it and the caller but the call itself.
    binding_call,
    /// The innermost binding call or native frame on the agent's stack
    /// (`enterNativeFrame`), until it returns (`keepForCall`).
    frame,
    /// Nobody: the caller holds the element.
    caller,
};

pub const ConstructedElement = union(enum) {
    /// The constructor returned the wrapper of the element that the maker
    /// gave last.
    made: *Instance,
    /// Any other end, as `constructCallbackFunctionAs` has it.
    returned: Returned(*Instance),
};

/// Whether `constructor` is a class - or a function that behaves as one - that
/// a script wrote in `realm`: `constructElement` asks nothing more of it. Its
/// realm is `realm` and its code a script's, for good, and its `prototype` is
/// an object that no script can replace, so nothing that constructs it can
/// find another (HTML 3.2.3 steps 10-11). Runs no script. An engine that makes
/// nothing of it says false.
pub inline fn constructsPlainly(realm: Context, constructor: JSValue) bool {
    return impl.constructsPlainly(realm, constructor);
}

/// DOM "create an element" step 5.1.2 and HTML "upgrade an element" step
/// 10.4, "construct C, with no arguments" [html_constructor]: WebIDL
/// "construct a callback function" (3.12), its result converted by
/// `return_options`, of a class that `constructsPlainly` in `realm`, whose
/// call of super() `maker` answers. Everything `constructCallbackFunctionAs`
/// does is done, and where an engine cannot tell that nothing more is to be -
/// a call that is the outermost script on its agent's stack, a realm that
/// runs no script, a host that records user callbacks - it is what runs.
/// `constructor` is BORROWED, and read before any script runs.
pub inline fn constructElement(
    comptime return_options: ReturnOptions,
    realm: Context,
    constructor: *const CallbackFunction,
    maker: *ElementMaker,
    keeper: ElementKeeper,
    allocator: std.mem.Allocator,
) Error!ConstructedElement {
    runtime.native_holds.assertNone(realm.agent, "constructElement");
    return impl.constructElement(return_options, realm, constructor, maker, keeper, allocator);
}

/// WebIDL "call a user object's operation" (3.11) with typed arguments
/// (step 11) and typed return conversion to `R` (step 14, inside the
/// callback's prepared realm and incumbent scope before step 15 clean-up).
///
/// `callback` is BORROWED for the call, and the engine reads its value before
/// any script runs and never after - so a caller may lend it from a list the
/// callback's own script can change (an event listener that removes itself:
/// EventTarget's callListener holds no copy; lane evt657, GitHub #665).
pub inline fn callUserObjectOperationAs(
    comptime R: type,
    comptime return_options: ReturnOptions,
    realm: Context,
    callback: *const CallbackInterface,
    operation: []const u8,
    this_arg: CallbackThis,
    args: anytype,
    behavior: ExceptionBehavior,
    allocator: std.mem.Allocator,
) Error!Returned(R) {
    runtime.native_holds.assertNone(realm.agent, "callUserObjectOperationAs");
    return impl.callUserObjectOperationAs(R, return_options, realm, callback, operation, this_arg, args, behavior, allocator);
}

/// An IDL value `convertFromJS` made. OWNED, with every handle and allocation
/// in it: `release` gives them back. A caller that keeps one of a dictionary's
/// members takes it out of `value` and sets the member null.
pub fn Converted(comptime T: type) type {
    return struct {
        value: T,

        /// `allocator` is the one the value was converted with.
        pub fn release(self: @This(), allocator: std.mem.Allocator) void {
            impl.releaseReturned(T, allocator, .{ .value = self.value, .js = .{ .value = JSValue.jsUndefined } });
        }
    };
}

/// WebIDL 3.2, `value` converted to the IDL type `T` in `realm`, for an
/// algorithm that converts one in its prose ("the result of converting
/// underlyingSource to an IDL value of type UnderlyingSource") - the
/// conversion the binding makes of an argument of that type. A dictionary's
/// members are read each once, in the dictionary's order, and the first Get or
/// conversion that fails ends it (3.2.18). What script threw, from the place
/// it was thrown at, and the TypeError a conversion ends with are pending when
/// it returns ExceptionPending: a binding lets them propagate, and
/// `completionOf` catches them.
///
/// `T` is a type whose value keeps nothing of `value`'s own handle: a
/// dictionary, a string, a sequence, a union of those. A callback function
/// member's callback context is recorded by its `keep`, as an argument's is.
pub inline fn convertFromJS(comptime T: type, realm: Context, value: JSValue, allocator: std.mem.Allocator) Error!Converted(T) {
    runtime.native_holds.assertNone(realm.agent, "convertFromJS");
    return .{ .value = try impl.convertFromJS(T, realm, value, allocator) };
}

/// Release what a `Held(R)` owns: the converted value's allocations/handles
/// (allocated with `allocator`) and the underlying `js` handle.
pub inline fn releaseReturned(comptime R: type, allocator: std.mem.Allocator, held: Held(R)) void {
    impl.releaseReturned(R, allocator, held);
}

/// ECMAScript IsCallable(`value`).
pub inline fn isCallable(realm: Context, value: JSValue) bool {
    return impl.isCallable(realm, value);
}

/// ECMAScript IsConstructor(`value`) (7.2.4): whether `value` is an object
/// with a [[Construct]] internal method - false for a non-object. A Proxy
/// has one when its target does, revoked or not.
pub inline fn isConstructor(realm: Context, value: JSValue) bool {
    return impl.isConstructor(realm, value);
}

/// Keep a callback function value past the call it was converted for: a
/// CallbackFunction of the caller's own (OWNED: released exactly once) whose
/// callback context is the incumbent realm now - the conversion's, since a
/// borrowed value lives only for its call (WebIDL 3.2.19 step 2) - or, for a
/// function whose code is a script's (`isScriptFunction`), its own realm: such
/// a function is its own incumbent for the whole of its call, so an engine
/// need not ask who the incumbent is (V8: protocol_callbacks.zig
/// callbackContext says why nothing can tell).
///
/// Keep at most once, and only during the call: an adapter may MOVE the
/// binding's hold into the result (V8 does where the binding made one), after
/// which `callback` refers to nothing and a second keep gives an undefined
/// function. The binding still releases its own (then empty) hold when the call
/// returns.
pub inline fn keepCallbackFunction(callback: BorrowedCallbackFunction) CallbackFunction {
    return impl.keepCallbackFunction(callback);
}

/// Keep a callback interface value past its call: a CallbackInterface of the
/// caller's own (OWNED), with its callback context (WebIDL 3.2.16 step 2), as
/// keepCallbackFunction. At most once, during the call.
pub inline fn keepCallbackInterface(callback: BorrowedCallbackInterface) CallbackInterface {
    return impl.keepCallbackInterface(callback);
}

/// An owner's hold of a JavaScript value it keeps for script and TRACES at
/// collection time (refcount step 8, decision D7): an EventTarget's
/// listeners' callbacks and event handlers' functions, an observer's
/// callback. NO ROOT in a full collection: the value lives while the
/// collector, marking, reaches the hold through its owner - the owner type's
/// VTable.trace_held_nodes hook calls `traceHeld` for each, from a wrapper's
/// anchor (any world's) or from the walk for a node - and the collector
/// takes it when nothing does, after which the hold reads empty. A root in a
/// young-generation collection, so a scavenge never takes it. Blink:
/// TraceWrapperV8Reference in its V8EventListener and callback objects,
/// traced from the EventTarget (EventTarget::Trace -> EventListenerMap ->
/// RegisteredEventListener); WebKit: JSEventListener's `JSC::Weak` function
/// marked from the target's wrapper (visitJSEventListeners).
///
/// OWNED: `release` exactly once, never while the collector runs - on the
/// agent's thread while the agent lives; an owner that outlives its agent
/// releases its holds afterwards all the same (the hold reads empty from
/// the agent's end on, and that release reaches no engine). `value` is
/// BORROWED for as long as the hold lives - for reading only (comparing it,
/// retaining it with `retainValue`, invoking it, returning it from a
/// getter): never released, weakened or kept. V8: a TracedReference<Value>
/// in a cell of the agent's hold slab, stamped where it is traced and
/// written empty, in the collection's own pause, when nothing traced it -
/// V8 reports that death to nobody (docs/engine-protocol.md, "Platform
/// objects"; v8_wrapper.cpp, "the agent's hold slab"). JavaScriptCore and
/// QuickJS trace no values: their hold is a strong one, kept until released
/// - the holds stay strong, as before refcount step 8.
pub const TracedHold = struct {
    handle: ?*anyopaque = null,

    /// The value - undefined once the collector took it, or for a hold of no
    /// value. BORROWED.
    pub fn value(self: TracedHold) JSValue {
        return impl.tracedHoldValue(self);
    }

    /// Whether the hold reads no value: the collector took it, or it never
    /// had one.
    pub fn isEmpty(self: TracedHold) bool {
        return impl.tracedHoldIsEmpty(self);
    }

    /// End the hold.
    pub fn release(self: TracedHold) void {
        impl.releaseTracedHold(self);
    }
};

/// A callback value kept as a TracedHold, with its callback context (WebIDL
/// 3.2.16, 3.2.19) - what `keepCallbackInterfaceTraced` and
/// `keepCallbackFunctionTraced` give. OWNED: `release` exactly once.
pub const TracedCallback = struct {
    hold: TracedHold,
    context: ?Context,

    pub fn release(self: TracedCallback) void {
        self.hold.release();
    }

    /// The callback as the invocation operations take it - BORROWED from the
    /// hold, valid while it lives: never released.
    pub fn asInterface(self: TracedCallback) CallbackInterface {
        return .{ .object = .{ .value = self.hold.value() }, .context = self.context };
    }

    /// As `asInterface`, for a callback function.
    pub fn asFunction(self: TracedCallback) CallbackFunction {
        return .{ .function = .{ .value = self.hold.value() }, .context = self.context };
    }
};

/// What `keepCallbackInterfaceTraced` gives: the hold, and what the engine saw
/// of the value while it made it. An owner stores the hold, and a bit for the
/// rest where it calls the value often enough to keep one - so a hold is not
/// a word larger for each owner that never asks (an idle MutationObserver's
/// whole State is one 48-byte block: node650).
pub const KeptCallbackInterface = struct {
    callback: TracedCallback,
    /// As CallbackInterface's: the value is a script function made in the
    /// hold's `context`.
    script_function: bool = false,
};

/// Keep a callback interface value past its call as a TracedHold its owner
/// traces (refcount step 8), with its callback context as keepCallbackFunction.
/// The binding's own hold is left to the binding; no realm tag - a traced
/// value roots nothing, so a detached realm needs no weakening of it. During
/// the call.
pub inline fn keepCallbackInterfaceTraced(callback: BorrowedCallbackInterface) KeptCallbackInterface {
    return impl.keepCallbackInterfaceTraced(callback);
}

/// As `keepCallbackInterfaceTraced`, for a callback function value.
pub inline fn keepCallbackFunctionTraced(callback: BorrowedCallbackFunction) TracedCallback {
    return impl.keepCallbackFunctionTraced(callback);
}

/// An owner's traced hold of an arbitrary JavaScript value (lane rc9):
/// a primitive with no engine resource (undefined, null, a boolean, a number)
/// is kept by value and needs no tracing; heap values (objects, strings,
/// symbols, bigints, platform wrappers) are kept as a `TracedHold` traced from
/// the owner's `VTable.trace_held_nodes` hook via `trace`. OWNED: `release`
/// exactly once.
///
/// Two words: the four kinds kept by value are this type's own, not a JSValue,
/// whose largest form is a string's (lane node650: it was 40 bytes, in every
/// event's state that keeps a value).
pub const TracedValueHold = union(enum) {
    undefined,
    null,
    boolean: bool,
    number: f64,
    traced: TracedHold,

    pub const empty: TracedValueHold = .undefined;

    /// `kept` by value, or null when only an engine handle can keep it. For
    /// the adapters' `keepValueTraced`.
    pub fn byValue(kept: JSValue) ?TracedValueHold {
        return switch (kept) {
            .undefined => .undefined,
            .null => .null,
            .boolean => |b| .{ .boolean = b },
            .number => |n| .{ .number = n },
            .string, .handle, .instance => null,
        };
    }

    /// The held value, or undefined once the collector took an untraced hold.
    /// BORROWED.
    pub fn value(self: TracedValueHold) JSValue {
        return switch (self) {
            .undefined => JSValue.jsUndefined,
            .null => JSValue.jsNull,
            .boolean => |b| JSValue.fromBoolean(b),
            .number => |n| JSValue.fromNumber(n),
            .traced => |h| h.value(),
        };
    }

    /// Whether the hold carries no live value (a value kept by value is never
    /// cleared by the collector).
    pub fn isEmpty(self: TracedValueHold) bool {
        return switch (self) {
            .undefined, .null, .boolean, .number => false,
            .traced => |h| h.isEmpty(),
        };
    }

    /// End the hold.
    pub fn release(self: TracedValueHold) void {
        switch (self) {
            .undefined, .null, .boolean, .number => {},
            .traced => |h| h.release(),
        }
    }

    /// Trace the held value from its owner's `VTable.trace_held_nodes` hook.
    pub fn trace(self: TracedValueHold, tracer: *Tracer) void {
        switch (self) {
            .undefined, .null, .boolean, .number => {},
            .traced => |h| traceHeld(tracer, h),
        }
    }
};

/// Keep a plain JavaScript value as a `TracedValueHold` its owner traces at
/// collection time (lane rc9). Inline primitives (.undefined, .null, .boolean,
/// .number) allocate no engine handle; heap values (.handle, .instance,
/// .string) are kept in a `TracedHold` (V8: a TracedReference in the agent's
/// hold slab, no root in a full collection, a root in a young one). A platform
/// object is wrapped in its relevant realm first.
pub inline fn keepValueTraced(realm: Context, value: JSValue) Error!TracedValueHold {
    return impl.keepValueTraced(realm, value);
}

/// Keep `value` as a `TracedValueHold` owned by `owner`: if the hold carries
/// an engine handle (`.traced`) and `owner` has no wrapper yet, registers
/// `owner` via `noteUnwrappedTracedOwner` so the value survives full
/// collections until `owner` is wrapped. A registration that fails (out of
/// memory) fails the keep, and the hold made for it is released: a hold
/// nothing traces would read empty after the next full collection.
pub fn keepValueTracedFor(owner: *Instance, realm: Context, value: JSValue) Error!TracedValueHold {
    const hold = try keepValueTraced(realm, value);
    if (hold == .traced) noteUnwrappedTracedOwner(owner) catch |err| {
        hold.release();
        return err;
    };
    return hold;
}

/// Note that `owner` currently holds one or more `TracedHold` values while it
/// has NO wrapper yet (lane rc9: e.g. a Zig-made event before dispatch, a
/// constructor before the binding caches `this`, or a deserialized object).
/// Full collections trace `owner` via its `VTable.trace_held_nodes` hook while
/// unwrapped; the instant `owner` receives a wrapper in any world, the
/// registration ends and the wrapper's anchor takes over tracing so cycles
/// collect cleanly. No-op if `owner` already has a wrapper, or on an engine
/// without wrapper tracing. error.OutOfMemory when the registration could not
/// be recorded: `owner`'s holds are then traced by nothing until it is
/// wrapped, and the caller must not rely on them (`keepValueTracedFor`
/// releases the hold it made).
pub inline fn noteUnwrappedTracedOwner(owner: *Instance) Error!void {
    return impl.noteUnwrappedTracedOwner(owner);
}

/// End any pending unwrapped-owner trace registration for `owner` when `owner`
/// is torn down without ever having been wrapped. Safe to call even if `owner`
/// was already wrapped or never registered.
pub inline fn forgetUnwrappedTracedOwner(owner: *Instance) void {
    impl.forgetUnwrappedTracedOwner(owner);
}

/// An owner's WEAK hold of a JavaScript value (lane rejprom1, ruling
/// rejprom1-1): it never keeps the value alive - HTML's "outstanding
/// rejected promises weak set" (8.1.4.7), which "must not create strong
/// references to any of its members". The collector takes the value when
/// nothing else reaches it, and the hold reads empty from then on; nothing
/// runs when it does - the owner reads emptiness when it needs it. A value
/// the collector never takes (.undefined, .null, a boolean, a number) is kept
/// by value and never reads empty. Blink: RejectedPromises::Message's promise
/// and exception handles made weak (MakePromiseWeak, rejected_promises.cc);
/// WebKit: JSC::Weak, in a JSC::WeakGCMap (RejectedPromiseTracker.h).
///
/// OWNED: `release` exactly once, on the agent's thread while the agent
/// lives, never inside a collection. Read with `weakHoldValue` (a STRONG
/// Owned of the value, or null once it was collected) and `weakHoldIs`
/// (identity, made without a strong handle). V8: a heap cell holding a
/// v8::Global made weak with no callback - a phantom handle, which V8 resets
/// in the collection that finds its value dead - counted on its agent's
/// record. JavaScriptCore: a JSManagedValue with no owner (the public
/// Objective-C API: weak, nil once collected). The JavaScriptCore, QuickJS
/// and test adapters answer NotSupported today: the one host that holds
/// values weakly (html.rejected_promises) runs only on an engine with
/// `promise_rejection_tracking`, which none of them has.
pub const WeakHold = union(enum) {
    /// A value the collector never takes, kept by value.
    inline_value: JSValue,
    /// The engine's weak handle.
    weak: *anyopaque,

    /// Whether the collector took the value.
    pub fn isEmpty(self: WeakHold) bool {
        return weakHoldIsEmpty(self);
    }

    /// End the hold.
    pub fn release(self: WeakHold) void {
        releaseWeakHold(self);
    }
};

/// Keep `value` as a `WeakHold`. A platform object is held as its wrapper in
/// its relevant realm, and reads empty once that wrapper is collected.
/// error.TypeError for a host string (`.string`): it has no engine identity
/// to hold weakly. OWNED.
pub inline fn keepValueWeak(realm: Context, value: JSValue) Error!WeakHold {
    return impl.keepValueWeak(realm, value);
}

/// The value `hold` keeps, as a STRONG hold the caller releases - null once
/// the collector took it. OWNED.
pub inline fn weakHoldValue(realm: Context, hold: WeakHold) Error!?Owned {
    return impl.weakHoldValue(realm, hold);
}

/// SameValue(the value `hold` keeps, `value`): false once the collector took
/// it. Makes no strong hold of the held value.
pub inline fn weakHoldIs(realm: Context, hold: WeakHold, value: JSValue) bool {
    return impl.weakHoldIs(realm, hold, value);
}

/// Whether the collector took the value `hold` kept.
pub inline fn weakHoldIsEmpty(hold: WeakHold) bool {
    return impl.weakHoldIsEmpty(hold);
}

/// End `hold` (OWNED: exactly once; see `WeakHold`).
pub inline fn releaseWeakHold(hold: WeakHold) void {
    impl.releaseWeakHold(hold);
}

// ============================================================================
// 4.5 ECMAScript values
// ============================================================================

/// Get(O, P).
pub inline fn getProperty(realm: Context, object: JSValue, property: []const u8) Error!Owned {
    return impl.getProperty(realm, object, property);
}

/// Set(O, P, V, true).
pub inline fn setProperty(realm: Context, object: JSValue, property: []const u8, value: JSValue) Error!void {
    return impl.setProperty(realm, object, property, value);
}

/// DefinePropertyOrThrow(O, P, { [[Value]]: V, ...attributes }).
pub inline fn defineOwnProperty(realm: Context, object: JSValue, property: []const u8, value: JSValue, attributes: PropertyAttributes) Error!void {
    return impl.defineOwnProperty(realm, object, property, value, attributes);
}

/// HasProperty(O, P).
pub inline fn hasProperty(realm: Context, object: JSValue, property: []const u8) Error!bool {
    return impl.hasProperty(realm, object, property);
}

/// ECMAScript HasOwnProperty(O, P) (7.3.12): whether O.[[GetOwnProperty]](P)
/// is not undefined. What that throws (a Proxy's getOwnPropertyDescriptor
/// trap) is left pending: ExceptionPending, never a silent false. TypeError
/// when `object` is not an Object.
pub inline fn hasOwnProperty(realm: Context, object: JSValue, property: []const u8) Error!bool {
    return impl.hasOwnProperty(realm, object, property);
}

/// ECMAScript EnumerableOwnProperties(O, key) (7.3.24): O's own enumerable
/// String-keyed property names, in [[OwnPropertyKeys]] order (integer
/// indices first, as Strings). A Symbol key is skipped before its
/// [[GetOwnProperty]]; every String key is asked [[GetOwnProperty]] once, and
/// no property is Got. What script throws (a Proxy's ownKeys or
/// getOwnPropertyDescriptor trap) is left pending: ExceptionPending.
/// TypeError when `object` is not an Object. OWNED by `allocator`: the
/// slice and each name (UTF-8; a lone surrogate as WTF-8).
/// Web Animations "process a keyframe-like object" step 4 reads its input's
/// names this way: a custom property (`--x`) is found only by enumerating.
pub inline fn enumerableOwnPropertyKeys(realm: Context, object: JSValue, allocator: std.mem.Allocator) Error![][]u8 {
    return impl.enumerableOwnPropertyKeys(realm, object, allocator);
}

/// ECMAScript EnumerateObjectProperties(O) (14.7.5.9), what `for (key in O)`
/// visits: the enumerable String-keyed names of O and of its prototypes, O's
/// own first, each once, and one that a property nearer to O hides not at all.
/// No property is Got. What script throws (a Proxy's trap) is left pending:
/// ExceptionPending. TypeError when `object` is not an Object. OWNED by
/// `allocator`: the slice and each name.
/// WebDriver's clone of an object reads the members of a browser's objects so,
/// which are their prototypes' (GitHub #2168).
pub inline fn forInPropertyKeys(realm: Context, object: JSValue, allocator: std.mem.Allocator) Error![][]u8 {
    return impl.forInPropertyKeys(realm, object, allocator);
}

/// Type(V).
pub inline fn typeOf(realm: Context, value: JSValue) ValueType {
    return impl.typeOf(realm, value);
}

/// ECMAScript thisTimeValue(value) (21.4.4), without the TypeError: a Date's
/// [[DateValue]] - NaN for an invalid date - or null when `value` has no
/// [[DateValue]] internal slot. Never runs script.
pub inline fn thisTimeValue(realm: Context, value: JSValue) ?f64 {
    return impl.thisTimeValue(realm, value);
}

/// Whether `value` is an Array exotic object (ECMAScript 10.4.2) - NOT
/// IsArray, which looks through a Proxy: a Proxy of an array is no Array
/// exotic object (IndexedDB "convert a value to a key"). Never runs script.
pub inline fn isArrayExoticObject(realm: Context, value: JSValue) bool {
    return impl.isArrayExoticObject(realm, value);
}

/// Which kind of ECMAScript object `value` is, by the internal slots that
/// mark it - WebDriver BiDi "serialize as a remote value" step 6's
/// conditions, in their order, the first that holds:
/// - `array`: IsArray(value) (ECMAScript 7.2.2), which looks through a
///   Proxy to its target; a revoked Proxy, where IsArray throws, is `proxy`
///   (w3c/webdriver-bidi#1238),
/// - `reg_exp`: [[RegExpMatcher]] (not IsRegExp, which Gets @@match),
/// - `date`: [[DateValue]], `map`: [[MapData]], `set`: [[SetData]],
///   `weak_map`: [[WeakMapData]], `weak_set`: [[WeakSetData]],
/// - `generator`: [[GeneratorState]] or [[AsyncGeneratorState]],
/// - `error`: [[ErrorData]], a DOMException's too (whatwg/webidl#1421),
/// - `proxy`: [[ProxyHandler]] and [[ProxyTarget]] - a Proxy script made;
///   an engine's own representation of a platform object (V8's legacy
///   platform object proxies) is a platform object, `other`,
/// - `promise`: IsPromise ([[PromiseState]]),
/// - `typed_array`: [[TypedArrayName]],
/// - `array_buffer`: [[ArrayBufferData]], a SharedArrayBuffer's too,
/// - `platform_object`: a platform object the engine alone keeps, with no
///   instance for `convertToPlatformObject` to answer (an element's class
///   list, codegen's held_results.zig): `keptInterface` says of which
///   interface.
/// `other` for an object with none of them (any other platform object, a
/// function, an ordinary object) and for a value that is no object. Never
/// runs script.
pub inline fn objectKind(realm: Context, value: JSValue) ObjectKind {
    return impl.objectKind(realm, value);
}

/// The name of the interface that `value`, a platform object with no instance
/// (codegen's held_results.zig), implements: "DOMTokenList" of an element's
/// class list. STATIC. For a host that tells objects apart by their interface
/// and finds no instance (`convertToPlatformObject`). The object's own brand
/// answers, whichever realm made it: null for every other value, a Proxy of
/// such an object and an object with its prototype among them. Never runs
/// script.
pub inline fn keptInterface(realm: Context, value: JSValue) ?[]const u8 {
    return impl.keptInterface(realm, value);
}

/// `objectKind`'s answer, in BiDi's condition order.
pub const ObjectKind = enum(u8) { other, array, reg_exp, date, map, set, weak_map, weak_set, generator, @"error", proxy, promise, typed_array, array_buffer, platform_object };

/// A new Array of `realm` holding a Map's [[MapData]] as key, value, key,
/// value, ... or a Set's [[SetData]] values, in insertion order, deleted
/// entries skipped - what CreateMapIterator(value, key+value) and
/// CreateSetIterator(value, value) step through, read without running
/// script: neither the page's %MapIteratorPrototype%.next nor an @@iterator
/// it replaced is called (WebDriver BiDi "serialize as a remote value", the
/// [[MapData]] and [[SetData]] branches). OWNED. error.TypeError for a value
/// that is neither (objectKind answers which).
pub inline fn collectionEntries(realm: Context, value: JSValue) Error!Owned {
    return impl.collectionEntries(realm, value);
}

/// A new Date of `realm` whose [[DateValue]] is TimeClip(`time_value`)
/// (ECMAScript 21.4.2.1, Date(value) given a number). OWNED.
pub inline fn createDate(realm: Context, time_value: f64) Error!Owned {
    return impl.createDate(realm, time_value);
}

/// SameValue(x, y).
pub inline fn sameValue(realm: Context, a: JSValue, b: JSValue) bool {
    return impl.sameValue(realm, a, b);
}

/// Whether `a` and `b` are the same object - SameValue for two objects, which
/// are the same value only as one (ECMA-262 SameValueNonNumber): what "whose
/// callback is callback" asks of an event listener list, whose callbacks and
/// argument are objects by their conversion (WebIDL 3.2.16). Two loads each and
/// a compare: no realm, no handle. Both BORROWED, and both objects - a number,
/// a string or a BigInt is one value in many places, `sameValue`'s to compare.
pub inline fn sameObject(a: JSValue, b: JSValue) bool {
    return impl.sameObject(a, b);
}

/// An object's identity hash: the same for the object's whole life, whether
/// or not a collection moves it, so that a host table keyed by an object's
/// identity finds it in one probe - what the engines key their own Map and
/// WeakMap by (V8: Object::GetIdentityHash; JavaScriptCore and QuickJS: their
/// non-moving cell's address). Two objects may share a hash: a table confirms
/// with `sameValue` or `weakHoldIs`. error.TypeError for a value that is not
/// an object. Lane rejprom1 (ruling rejprom1-2): the outstanding rejected
/// promises weak set, keyed by promise as WebKit's JSC::WeakGCMap and Gecko's
/// promise-ID table are. The hash is no realm's: `realm` says whose agent, and
/// one that has ended will do for a handle while that agent is the thread's.
pub inline fn identityHash(realm: Context, value: JSValue) Error!u32 {
    return impl.identityHash(realm, value);
}

/// ECMAScript ToBoolean(`value`) (7.1.2): false for undefined, null, false,
/// +0, -0, NaN, 0n and the empty string - and an [[IsHTMLDDA]] object
/// (`document.all`) - and true for anything else, every other object
/// included. Never runs script.
pub inline fn toBoolean(realm: Context, value: JSValue) bool {
    return impl.toBoolean(realm, value);
}

/// Hold `value` past the call. OWNED. Undefined, null, a boolean or a
/// number holds no engine resource: it is held by value, with nothing entered
/// (any realm will do), and releasing it does nothing. A platform object is
/// held as its wrapper, made in `realm` if it has none yet - pass its relevant
/// realm.
pub inline fn retainValue(realm: Context, value: JSValue) Error!Owned {
    return impl.retainValue(realm, value);
}

/// From here `instance`, which the host has just made and no script has seen, is its
/// wrapper's, as one that a script has: an edge or a keep keeps it, and what nobody keeps
/// goes. It stays at least until `release`. (Never a node: a node's life is its counts'.)
/// In a realm that waits for the engine (WindowRealmOptions.waits) it is the realm's: that
/// gives it a wrapper with its context, or frees it at its end.
pub fn ownByWrapper(instance: *Instance) Error!OwnedByWrapper {
    if (instance.ctx.waitsForEngine() and try impl.ownByWaitingRealm(instance)) return .{ .wrapper = null };
    return .{ .wrapper = try retainValue(instance.ctx, .{ .instance = instance }) };
}

/// OWNED: exactly one `release`.
pub const OwnedByWrapper = struct {
    wrapper: ?Owned,

    pub fn release(self: OwnedByWrapper) void {
        if (self.wrapper) |held| held.release();
    }
};

/// Give an owned value back to the engine. A value that holds no engine
/// resource is left alone, so any Owned may be released.
pub inline fn releaseValue(value: Owned) void {
    impl.releaseValue(value);
}

/// ThrowCompletion(`value`) into the running script; the caller then returns
/// ExceptionPending.
pub inline fn throwValue(realm: Context, value: JSValue) Error!void {
    return impl.throwValue(realm, value);
}

/// ECMAScript Completion(...): run `steps` in `realm`; if they leave an
/// exception pending, catch it and return the thrown value OWNED, with nothing
/// pending; null on a normal completion. A step's TypeError or DataCloneError
/// ("the spec throws one here", nothing thrown yet) is a throw completion of a
/// new one; any other error is the engine failing and propagates. For spec
/// steps that consume an abrupt completion rather than propagate it - the
/// Streams size algorithm's result conversion, say.
pub inline fn completionOf(realm: Context, steps: *const fn (data: ?*anyopaque) Error!void, data: ?*anyopaque) Error!?Owned {
    return impl.completionOf(realm, steps, data);
}

/// Run `steps` with the exception the running operation has left pending set
/// aside, then make it pending again - the agent's, so no realm and no
/// exception value crosses the seam. For HTML 4.13.6 [CEReactions], whose
/// steps are "2. Run the originally-specified steps for this construct,
/// catching any exceptions. ... 4. Invoke custom element reactions in queue.
/// 5. If an exception exception was thrown by the original steps, rethrow
/// exception.": the bracket's `end`, when the popped element queue is not
/// empty, invokes the queue's reactions as `steps`. An empty queue makes no
/// engine call. `agent` is the one `begin` captured (agent lifetime): any
/// realm - the receiver's, the member function's, even the calling script's
/// when a frame's own script removes its frame - can end while the member
/// runs. (WebKit: CustomElementQueue::processQueue saves, clears and
/// restores the VM's exception; Blink: CEReactionsScope holds it in a
/// v8::TryCatch.)
///
/// - Nothing pending: `steps` runs.
/// - An exception pending that the engine can set aside: it is set aside,
///   `steps` runs, and the same value is made pending again, as the
///   operation left it - the caller sees the original value.
/// - `steps` must leave nothing pending (each reaction reports its own
///   exception); if they do anyway, the engine clears it first.
/// - `error.NotSupported`, and `steps` does NOT run: an exception is pending
///   that the engine cannot set aside. On V8 that is one left pending outside
///   a binding catch scope: the binding dispatches every [CEReactions] member
///   (its generated interface's `ce_reactions` table) in one, so a member
///   called by script is always covered, but a [CEReactions] member reached
///   from Zig code is not. The exception stays pending, and the caller must
///   run no script before it returns: invoking a callback would clear it
///   (V8's next call does). So `end` then moves the popped queue's elements,
///   in order, onto the agent's backup element queue and, unless processing
///   the backup element queue is set, sets it and queues the microtask that
///   invokes the backup queue's reactions (HTML "enqueue an element on the
///   appropriate element queue" step 1) - they run once the exception has
///   propagated.
/// - `error.ExceptionPending`, and `steps` does not run: the agent is
///   terminating - `end` does the same as for NotSupported.
/// - A termination that begins while `steps` run is no error: they ran. It
///   stays in force for the caller's script to unwind, and what was set aside
///   is not made pending again (the termination ends the script it belonged
///   to). An error always means the steps did not run - a [CEReactions] end
///   told otherwise pops its scope a second time (GH #468).
pub inline fn withPendingExceptionSetAside(agent: *Agent, steps: *const fn (data: ?*anyopaque) void, data: ?*anyopaque) Error!void {
    return impl.withPendingExceptionSetAside(agent, steps, data);
}

/// Infra "parse JSON bytes to a JavaScript value".
pub inline fn parseJsonToValue(realm: Context, bytes: []const u8) Error!Owned {
    return impl.parseJsonToValue(realm, bytes);
}

/// ECMAScript JSON.parse "in the context of a new global object" (WebCrypto
/// "parse a JWK" step 4): `bytes` UTF-8 decoded (a leading BOM dropped, as
/// Infra's "parse JSON bytes" does) and parsed by a NEW global's intrinsic
/// JSON.parse, so the result's objects and arrays inherit that global's
/// Object.prototype and Array.prototype - nothing `realm`'s script did to its
/// own prototypes (`Object.prototype.kty = "oct"`) shows through them. OWNED.
/// The new global lives as long as the result refers to it; the operation
/// keeps nothing of it.
///
/// A SyntaxError is thrown in `realm` - the CALLER's SyntaxError, with the
/// new global's message - and left pending: ExceptionPending. NotSupported
/// where an adapter cannot make a new global (QuickJS, the test adapter).
pub inline fn parseJsonInNewGlobal(realm: Context, bytes: []const u8) Error!Owned {
    return impl.parseJsonInNewGlobal(realm, bytes);
}

/// Infra "serialize a JavaScript value to JSON bytes": ? Call(%JSON.stringify%,
/// undefined, « value ») - the intrinsic, whatever script did to the global
/// JSON - UTF-8 encoded. TypeError when it returns undefined (`value` has no
/// JSON representation: undefined, a function, a Symbol), with nothing
/// thrown; what the serializer throws (a cycle, a BigInt, a getter or toJSON)
/// is left pending: ExceptionPending. OWNED (`allocator`).
pub inline fn serializeJsonToBytes(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error![]u8 {
    return impl.serializeJsonToBytes(realm, value, allocator);
}

/// HTML 4.10.5.3.6: the compiled pattern regular expression and "check if an
/// input value matches". Steps: RegExpCreate(pattern, "v"); if it throws,
/// error.InvalidPattern (the attribute imposes no constraint); otherwise
/// RegExpCreate("^(?:" + pattern + ")$", "v") and RegExpBuiltinExec(regexp,
/// value) != null. `pattern` and `value` are WTF-8: a lone surrogate is kept.
/// Built-in intrinsics only: no page-overridable RegExp or RegExp.prototype
/// member is called, nothing the page can reach is retained, and no script
/// runs. Callable from native code with no script on the stack, and no
/// microtask checkpoint. An adapter may keep compiled patterns per agent
/// (V8: one utility context and a bounded cache, as Blink's ScriptRegexp
/// context), released when the agent ends. JSC/QuickJS/test adapters:
/// error.NotSupported until implemented.
pub inline fn matchesPatternAttribute(realm: Context, pattern: []const u8, value: []const u8) error{ InvalidPattern, NotSupported, OutOfMemory }!bool {
    return impl.matchesPatternAttribute(realm, pattern, value);
}

/// ECMAScript RegExpCreate(pattern, flags) with flags "v", or "vi" when
/// `ignore_case`, for its completion only: a throw (a SyntaxError: `pattern`
/// is not a valid UnicodeSets-mode pattern) is error.InvalidPattern; the
/// object is not returned. URLPattern's "compile a component", step 6.
/// `pattern` is WTF-8: a lone surrogate is kept. Built-in intrinsics only (the
/// intrinsic %RegExp%, never the page's global `RegExp`), nothing the page
/// can reach is made or retained, no script runs, and the call is no
/// microtask checkpoint: callable from native code with no script on the
/// stack, and it leaves nothing pending. Only `realm`'s agent is used, so a
/// realm retired since (a detached frame's) still answers. An adapter may
/// keep the compiled regexp per agent for regExpBuiltinExecCaptures (V8: the
/// utility context and bounded cache of matchesPatternAttribute), released
/// when the agent ends. NotSupported where the adapter cannot compile one
/// (JavaScriptCore with no engine linked, QuickJS, the test adapter).
pub inline fn regExpCreateCheck(realm: Context, pattern: []const u8, ignore_case: bool) error{ InvalidPattern, NotSupported, OutOfMemory }!void {
    return impl.regExpCreateCheck(realm, pattern, ignore_case);
}

/// ECMAScript RegExpBuiltinExec(R, `input`) for R = RegExpCreate(`pattern`,
/// "v" or "vi" as regExpCreateCheck), with R's lastIndex 0 (it has neither
/// "g" nor "y", so the match is attempted from the start and not anchored
/// there unless `pattern` anchors itself): null for no match; otherwise the
/// result's elements 0..n - the matched substring, then each capture group
/// in order - OWNED (`allocator`: the slice and each string), null for a
/// group that did not participate (undefined), distinct from "". WTF-8 in
/// and out: lone surrogates are kept both ways. error.InvalidPattern when
/// RegExpCreate throws. Built-in intrinsics only: no page-overridable
/// RegExp or RegExp.prototype member (`exec`, `lastIndex`, Symbol.match) is
/// reached, and the page's legacy RegExp statics (RegExp.$1, lastMatch) do
/// not see `input`. No script, no microtask checkpoint, nothing pending;
/// only `realm`'s agent is used, as for regExpCreateCheck. An adapter may
/// stop a match past a backtrack limit (V8: Blink's ScriptRegexp limit,
/// 1,000,000 backtracks) and answer it as no match, so a page's pattern
/// cannot hold its agent; it is not an error. NotSupported where
/// regExpCreateCheck is.
pub inline fn regExpBuiltinExecCaptures(realm: Context, pattern: []const u8, ignore_case: bool, input: []const u8, allocator: std.mem.Allocator) error{ InvalidPattern, NotSupported, OutOfMemory }!?[]?[]u8 {
    return impl.regExpBuiltinExecCaptures(realm, pattern, ignore_case, input, allocator);
}

/// ECMAScript ParseText(`source_text`, Script), for its answer only: true
/// when it is a Parse Node, false when it is a list of errors (an early error
/// included). Fetch's opaque-response-safelist check, step 15 ("determine if
/// response is JavaScript and not JSON" step 11; whatwg/fetch#1755, GitHub
/// #569, [ruling orb1-1]). `source_text` is UTF-8 (WTF-8). Nothing is
/// evaluated, nothing the page can reach is made or retained, no script runs,
/// and the call is no microtask checkpoint: callable from native code with no
/// script on the stack - the agent's event loop's network step - and it
/// leaves nothing pending, not even a SyntaxError the page could see. Only
/// `agent` is used; no realm of it need exist. V8: compiled unbound in the
/// agent's utility context (the regexp operations'), the script discarded.
/// NotSupported where the adapter cannot parse (JavaScriptCore with no engine
/// linked, QuickJS, the test adapter) - fetch then answers as its fallback
/// says.
pub inline fn parseTextAsScript(agent: *Agent, source_text: []const u8) error{ NotSupported, OutOfMemory }!bool {
    return impl.parseTextAsScript(agent, source_text);
}

/// A streaming ParseText(sourceText, Script): `parseTextAsScript` on a text
/// that arrives in pieces - Fetch's check, step 15, over a body still
/// arriving ([rulings orb1-17, orb1-18]). The whole-body parse never answers
/// a body that never ends (web-platform-tests/wpt#66863); this one answers a
/// list of errors as soon as the parser reaches one, and a Parse Node at the
/// text's end. OWNED by the caller from `scriptStreamBegin` until
/// `scriptStreamRelease`.
///
/// And the parse of a script that is going to run (`ScriptSource.parsed`, and
/// `parseStreamedModule`): the agent's thread then only finishes it, however large it is. V8: 5 M
/// instructions for 42 scripts of 5.9 MB, against 653 M compiled here.
///
/// Threading: every operation on the agent's thread. The parse itself runs
/// on a thread of the adapter's own (V8: ScriptStreamingTask::Run on a
/// platform thread, which waits for text inside V8's parked region, so a
/// parse waiting for text never holds up a collection), and at most four run
/// in the process: a fifth `scriptStreamBegin` is Busy until one has stopped,
/// which tells nobody but its own agent's owner of it. The end of a
/// parse, whatever it is, wakes the agent's loop from that thread
/// (AgentOptions.engine_task_sink), as a task of the engine's does: who waits
/// for it is told (`ScriptStreamEnded`), or asks `scriptStreamState` at each
/// turn. No stream outlives its agent: the agent's end ends every parse
/// still running and waits for it, a bounded wait; a stream its owner holds
/// past that is a shell, rejected, that only `scriptStreamRelease` frees.
pub const ScriptStream = opaque {};

/// What a text is parsed as: ParseText's goal symbol.
pub const ScriptStreamKind = enum { script, module };

pub const ScriptStreamState = enum(u8) {
    /// It waits for text, or is still parsing what it has.
    parsing,
    /// The parser stopped before the text's end: a list of errors, which the
    /// whole text has too (the parser reads only what it needs). Final.
    rejected,
    /// The parser read the end: `scriptStreamFinish` answers.
    ended,
};

/// Who is told that a parse has stopped, read to its text's end or not
/// (`scriptStreamState` says which).
pub const ScriptStreamEnded = struct {
    context: *anyopaque,
    /// Once, on the agent's thread, from `runEngineTasks`: never from inside
    /// an operation of the stream, never after its release. The agent's loop
    /// is woken for it (AgentOptions.engine_task_sink), and has pending work
    /// until then. The steps may begin and release streams, this one too.
    steps: *const fn (context: *anyopaque) void,
};

/// Start a streaming parse of a classic Script, or of a Module, for `agent`,
/// and tell `ended` when it has stopped; null for an owner that asks (`scriptStreamState`).
/// Busy: the process runs as many as it allows (four) - ask again later.
/// NotSupported where the adapter has none (JavaScriptCore with no engine
/// linked, QuickJS, the test adapter): the caller parses the whole text with
/// `parseTextAsScript`, or where it runs.
pub inline fn scriptStreamBegin(agent: *Agent, kind: ScriptStreamKind, ended: ?ScriptStreamEnded) error{ NotSupported, Busy, OutOfMemory }!*ScriptStream {
    return impl.scriptStreamBegin(agent, kind, ended);
}

/// More text: UTF-8 in whole code points, copied. Never blocks. A stream that
/// tells its owner is refused the text (OutOfMemory) with which the copies of
/// the process's parses would pass 16 MB together: the script is compiled
/// where it runs.
pub inline fn scriptStreamPush(stream: *ScriptStream, utf8: []const u8) error{OutOfMemory}!void {
    return impl.scriptStreamPush(stream, utf8);
}

/// The text's end: the parser reads it after what was pushed. Idempotent.
pub inline fn scriptStreamEnd(stream: *ScriptStream) void {
    impl.scriptStreamEnd(stream);
}

/// Where the parse is. Never blocks.
pub inline fn scriptStreamState(stream: *ScriptStream) ScriptStreamState {
    return impl.scriptStreamState(stream);
}

/// Once `.ended`: whether `source_text` - exactly the text pushed - is a
/// Script (a Parse Node). Nothing is evaluated, nothing the page can reach is
/// made, as with `parseTextAsScript`.
pub inline fn scriptStreamFinish(agent: *Agent, stream: *ScriptStream, source_text: []const u8) error{OutOfMemory}!bool {
    return impl.scriptStreamFinish(agent, stream, source_text);
}

/// Done with `stream`, in any state; never blocks. A parse still running is
/// ended (the text's end, at once) and the agent keeps it until it stops:
/// its thread is joined and its slot freed on the agent's turn
/// (`runEngineTasks`), or by the agent's end.
pub inline fn scriptStreamRelease(agent: *Agent, stream: *ScriptStream) void {
    impl.scriptStreamRelease(agent, stream);
}

// ============================================================================
// 4.6 WebIDL: ECMAScript to IDL
// ============================================================================

/// WebIDL "convert to DOMString". OWNED (`allocator`).
pub inline fn convertToDOMString(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error![]u8 {
    return impl.convertToDOMString(realm, value, allocator);
}

/// WebIDL "convert to USVString". OWNED (`allocator`).
pub inline fn convertToUSVString(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error![]u8 {
    return impl.convertToUSVString(realm, value, allocator);
}

/// WebIDL "convert to unrestricted double": ToNumber.
pub inline fn convertToUnrestrictedDouble(realm: Context, value: JSValue) Error!f64 {
    return impl.convertToUnrestrictedDouble(realm, value);
}

/// The platform object `value` is, or null.
pub inline fn convertToPlatformObject(realm: Context, value: JSValue) ?*Instance {
    return impl.convertToPlatformObject(realm, value);
}

/// WebIDL sequence<T> for an interface type T. OWNED slice.
pub inline fn convertToSequenceOfPlatformObjects(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error![]*Instance {
    return impl.convertToSequenceOfPlatformObjects(realm, value, allocator);
}

/// WebIDL sequence<object>. OWNED slice of OWNED values.
pub inline fn convertToSequenceOfObjects(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error![]Owned {
    return impl.convertToSequenceOfObjects(realm, value, allocator);
}

/// WebIDL sequence<DOMString>; null when `value` has no @@iterator. OWNED.
pub inline fn convertToSequenceOfDOMStrings(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error!?[][]u8 {
    return impl.convertToSequenceOfDOMStrings(realm, value, allocator);
}

/// WebIDL record<K, V> of strings. OWNED.
pub inline fn convertToRecordOfStrings(realm: Context, value: JSValue, keys: StringConversion, values: StringConversion, allocator: std.mem.Allocator) Error![]StringRecordEntry {
    return impl.convertToRecordOfStrings(realm, value, keys, values, allocator);
}

/// WebIDL "get a copy of the bytes held by the buffer source", for a value
/// converted to BufferSource - (ArrayBufferView or ArrayBuffer), NOT
/// [AllowShared]: null when `value` is not a buffer source, a
/// SharedArrayBuffer included; a view over a SharedArrayBuffer is a
/// TypeError. A detached buffer's copy is empty. OWNED. For
/// AllowSharedBufferSource use getCopyOfAllowSharedBufferSourceBytes.
pub inline fn getCopyOfBufferSourceBytes(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error!?[]u8 {
    return impl.getCopyOfBufferSourceBytes(realm, value, allocator);
}

/// WebIDL "get a copy of the bytes held by the buffer source", for a value
/// converted to AllowSharedBufferSource - (ArrayBuffer or SharedArrayBuffer or
/// [AllowShared] ArrayBufferView): an ArrayBuffer, a SharedArrayBuffer (never
/// detached), or the window of a view over either. Null when `value` is none
/// of those; a detached ArrayBuffer's copy is empty. OWNED.
pub inline fn getCopyOfAllowSharedBufferSourceBytes(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error!?[]u8 {
    return impl.getCopyOfAllowSharedBufferSourceBytes(realm, value, allocator);
}

/// The bytes held by a buffer source over a NON-shared buffer - an
/// ArrayBuffer's, or a view's own window of its ArrayBuffer - read in place,
/// where "get a copy of the bytes held by the buffer source" would copy them.
/// BORROWED: valid only until script next runs or the buffer is detached, so
/// the caller reads them before anything that can run script, and only where
/// the copy could not be observed. Empty when detached. Null when `value` is
/// none of those - a SharedArrayBuffer or a view over one included: another
/// agent can write shared memory while it is read, which is why the spec
/// copies (fall back to getCopyOfAllowSharedBufferSourceBytes). Blink reads
/// a non-shared buffer in place the same way (DOMArrayPiece).
pub inline fn borrowBufferSourceBytes(realm: Context, value: JSValue) ?[]const u8 {
    return impl.borrowBufferSourceBytes(realm, value);
}

/// WebIDL "write" `bytes` into a buffer source, from its beginning: an
/// ArrayBuffer, a SharedArrayBuffer, or a view over either, which has its own
/// window. False, and nothing is written, where there is room for fewer (a
/// detached buffer has room for none), and for any other value.
pub inline fn writeIntoBufferSource(realm: Context, value: JSValue, bytes: []const u8) bool {
    return impl.writeIntoBufferSource(realm, value, bytes);
}

/// The bytes that an AllowSharedBufferSource has, in place, for a specification's steps that read a file into them or write them to one: an
/// ArrayBuffer's, a SharedArrayBuffer's, or the window of a view over either. BORROWED: valid only until script next runs on this thread or the
/// buffer is detached. Another agent may write shared memory meanwhile, so what is read twice may differ. Empty when detached. Null when
/// `value` is none of those.
pub inline fn borrowAllowSharedBufferSourceBytes(realm: Context, value: JSValue) ?[]u8 {
    return impl.borrowAllowSharedBufferSourceBytes(realm, value);
}

/// WebIDL sequence<any>. OWNED slice of OWNED values.
pub inline fn convertToSequence(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error![]Owned {
    return impl.convertToSequence(realm, value, allocator);
}

/// WebIDL bigint: ToBigInt - a number is a TypeError, a boolean 0n or 1n, an
/// object what its primitive value converts to. What script threw is left
/// pending (ExceptionPending). OWNED.
pub inline fn convertToBigInt(realm: Context, value: JSValue) Error!Owned {
    return impl.convertToBigInt(realm, value);
}

/// A sequence of string pairs, each of exactly two (URLSearchParams, Headers
/// init); null when `value` is not iterable. OWNED.
pub inline fn convertToSequenceOfStringPairs(realm: Context, value: JSValue, conversion: StringConversion, allocator: std.mem.Allocator) Error!?[]StringRecordEntry {
    return impl.convertToSequenceOfStringPairs(realm, value, conversion, allocator);
}

/// WebIDL "create a sequence from an iterable", item by item: false when
/// `value` has no @@iterator.
pub inline fn iterate(realm: Context, value: JSValue, each: IterateSteps, data: ?*anyopaque) Error!bool {
    return impl.iterate(realm, value, each, data);
}

/// GetIterator(`value`, kind). OWNED: `releaseIteratorRecord`.
pub inline fn getIterator(realm: Context, value: JSValue, kind: IteratorKind) Error!*IteratorRecord {
    return impl.getIterator(realm, value, kind);
}

/// IteratorNext: the result object. OWNED.
pub inline fn iteratorNext(realm: Context, record: *IteratorRecord) Error!Owned {
    return impl.iteratorNext(realm, record);
}

/// The iterator's `return` called with `value`: its result, or null when it
/// has none.
pub inline fn iteratorReturn(realm: Context, record: *IteratorRecord, value: JSValue) Error!?Owned {
    return impl.iteratorReturn(realm, record, value);
}

/// IteratorComplete and IteratorValue of `result`.
pub inline fn iteratorResult(realm: Context, result: JSValue) Error!IteratorResult {
    return impl.iteratorResult(realm, result);
}

pub inline fn releaseIteratorRecord(record: *IteratorRecord) void {
    impl.releaseIteratorRecord(record);
}

/// From this call `owner` keeps `record`'s [[Iterator]] and [[NextMethod]]
/// as its members, traced - never a root - so an iterator whose `next`
/// reaches back to `owner` (ReadableStream.from's controller, whose stream
/// the iterator's closure keeps) is collected with it. Gecko traces the
/// record of ReadableStream.from (ReadableStreamFromAlgorithms'
/// mIteratorRecord, cycle collected); Blink does not ship from() (lane
/// leak2, ruling leak2-2). Still OWNED (`releaseIteratorRecord`). `owner`'s
/// VTable.trace_held_nodes hook calls `traceIteratorRecord` for it while it
/// keeps it. An operation on a record the collector emptied - its owner
/// stopped tracing it - fails with error.OperationFailed. error.OutOfMemory
/// or error.NotSupported: nothing changed, the record keeps its strong
/// handles. `owner` has a wrapper (or `noteUnwrappedTracedOwner`).
pub inline fn keepIteratorRecordTraced(owner: *Instance, record: *IteratorRecord) Error!void {
    return impl.keepIteratorRecordTraced(owner, record);
}

/// Inside a VTable.trace_held_nodes hook only: as `tracePromiseCapability`,
/// for a record kept traced.
pub inline fn traceIteratorRecord(tracer: *Tracer, record: *const IteratorRecord) void {
    impl.traceIteratorRecord(tracer, record);
}

// ============================================================================
// 4.7 WebIDL: IDL to ECMAScript
// ============================================================================

/// A sequence<any> as a new Array of `realm`. OWNED.
pub inline fn createSequenceOfValues(realm: Context, values: []const JSValue) Error!Owned {
    return impl.createSequenceOfValues(realm, values);
}

/// A sequence of platform objects as a new Array of `realm`. OWNED.
pub inline fn createSequenceOfPlatformObjects(realm: Context, instances: []const *Instance) Error!Owned {
    return impl.createSequenceOfPlatformObjects(realm, instances);
}

/// An IDL dictionary value as a new ordinary object of `realm`. OWNED.
pub inline fn createDictionaryObject(realm: Context, members: []const DictionaryMember) Error!Owned {
    return impl.createDictionaryObject(realm, members);
}

/// HTML Location object with its exotic internal methods [cross_origin_objects].
/// ordinary_target is BORROWED; the returned identity is OWNED and used from
/// the object's creation onward. Access decisions are made at each operation.
pub inline fn createLocationObject(realm: Context, ordinary_target: JSValue) Error!Owned {
    comptime gate(.cross_origin_objects, "createLocationObject");
    return impl.createLocationObject(realm, ordinary_target);
}

/// What an observable array's indexed values are - its `T` (WebIDL
/// ObservableArray<T>): the conversion each value goes through before the
/// owner's set-an-indexed-value steps see it.
pub const ObservableArrayElement = union(enum) {
    /// ObservableArray<any>: no conversion, no owner steps.
    any,
    /// ObservableArray<I> for an interface I: a platform object `brand`
    /// accepts (an object implementing I); anything else is a TypeError.
    platform_object: *const fn (instance: *Instance) bool,
};

/// The owner's algorithms for an ObservableArray<I> (WebIDL "the algorithm
/// steps for setting an indexed value" and "for deleting an indexed
/// value"), given the owner, the index and the converted value, run in
/// WebIDL's order: a replaced value's delete steps, then the new value's set
/// steps. An error a set step returns throws in the realm - a DOMException
/// of its name (error.NotAllowedError is a NotAllowedError) - and stores
/// nothing. `changed` runs after every change of the backing list, given
/// its values now (BORROWED for the call) - what a host that keeps its own
/// view of the list reads - and how many of them, from the first on, the
/// change left as they were: all but the last for a value that was appended,
/// none for the attribute's setter.
pub const ObservableArrayHooks = struct {
    set_indexed_value: ?*const fn (owner: *Instance, index: usize, value: *Instance) anyerror!void = null,
    delete_indexed_value: ?*const fn (owner: *Instance, index: usize, value: *Instance) void = null,
    changed: ?*const fn (owner: *Instance, values: []const *Instance, first: usize) void = null,
    /// The array is gone: the collector found that nothing it traces has it.
    /// Told once, INSIDE the collection, of an owner that is there: the owner
    /// forgets the array's name and does no more - no engine operation, no
    /// memory asked for, no object read but the owner. An agent's end, which
    /// takes the owners with it, tells nobody.
    collected: ?*const fn (owner: *Instance) void = null,
};

/// An observable array exotic object that an engine made
/// (`createObservableArray`), by name: the engine's own state of it. BORROWED:
/// a name keeps nothing alive. The array lives for as long as something that
/// the collector traces has it - its owner, by `traceValueChecked` - and who
/// keeps the name is told of its end (`ObservableArrayHooks.collected`).
pub const ObservableArray = opaque {};

pub const ObservableArrayOptions = struct {
    element: ObservableArrayElement = .any,
    hooks: ?*const ObservableArrayHooks = null,
    /// The platform object whose attribute the array is - the hooks'
    /// `owner`. A link, not a hold: once the owner is freed (its slab
    /// generation moved) no hook runs.
    owner: ?*Instance = null,
};

/// WebIDL "create an observable array exotic object" with an empty backing
/// list, its values converted per `options.element` and given to the
/// owner's hooks. The backing list is the array's own, as WebIDL's
/// [[ProxyHandler]].[[BackingList]] is: an edge from the array the collector
/// traces, never a root, so its values live exactly as long as the array.
/// ENGINE-OWNED: never released by the caller.
pub inline fn createObservableArray(realm: Context, options: ObservableArrayOptions) Error!*ObservableArray {
    return impl.createObservableArray(realm, options);
}

/// `array` as script has it, its Proxy. OWNED: a hold of the caller's own, for
/// the engine need keep none of the Proxy itself. An error for one that is gone,
/// which nobody should ask for (`ObservableArray`). A getter's direct member
/// answers with the array, and the binding gives script its Proxy.
pub inline fn observableArrayValue(array: *ObservableArray) Error!Owned {
    return impl.observableArrayValue(array);
}

/// The backing list of an ObservableArray<I> `array`, as its platform objects,
/// in order, appended to `out`. BORROWED: valid until script next runs.
pub inline fn observableArrayItems(array: *ObservableArray, allocator: std.mem.Allocator, out: *std.ArrayList(*Instance)) Error!void {
    return impl.observableArrayItems(array, allocator, out);
}

/// WebIDL's setter steps for an attribute of observable array type (4.5.10.10),
/// `value` (BORROWED) the one the page gave, in the current realm: the setter's.
/// First all of it is converted to sequence<T> - its iterator, then each item, in
/// the text's order (error.TypeError for a value that is not iterable, an
/// exception pending for what a page's code or an item threw) - and until then
/// the array is as it was. Then `replaceObservableArrayItems`' steps. An engine
/// does the two in one: it may read a plain Array's items straight into the
/// backing list.
pub inline fn assignObservableArray(array: *ObservableArray, value: JSValue) Error!void {
    return impl.assignObservableArray(array, value);
}

/// WebIDL's setter steps for an attribute of observable array type, after
/// the conversion of the value to sequence<T> (`values`, BORROWED), for the
/// host: "set the length of the backing list to 0" - each value deleted, last
/// first - then "set the indexed value" for each new value in order. A set
/// step's error stops there and throws, as in WebIDL.
pub inline fn replaceObservableArrayItems(array: *ObservableArray, values: []const JSValue) Error!void {
    return impl.replaceObservableArrayItems(array, values);
}

/// WebIDL "create a frozen array". OWNED.
pub inline fn createFrozenArray(realm: Context, values: []const JSValue) Error!Owned {
    return impl.createFrozenArray(realm, values);
}

/// A WebIDL asynchronous iterator object over `steps`. OWNED.
///
/// `keeps`, the platform object the steps work on (WebIDL's "target", or what
/// they made of it), lives as long as the iterator object does: a link between
/// two collected objects, as Blink's IterationSource traces its reader. A
/// strong handle in `data` instead would be a root, and a loop that waits for
/// what never comes would keep all of it for the realm's life.
pub inline fn createAsyncIterator(realm: Context, steps: *const AsyncIteratorSteps, data: ?*anyopaque, keeps: ?*Instance) Error!Owned {
    return impl.createAsyncIterator(realm, steps, data, keeps);
}

// ============================================================================
// 4.8 Exceptions
// ============================================================================

/// WebIDL "create a simple exception": `realm`'s intrinsic %kind% constructed
/// with `message`. OWNED.
pub inline fn createSimpleException(realm: Context, kind: SimpleExceptionKind, message: []const u8) Error!Owned {
    return impl.createSimpleException(realm, kind, message);
}

/// WebIDL "create a DOMException". OWNED.
pub inline fn createDOMException(realm: Context, exception_name: []const u8, message: []const u8) Error!Owned {
    return impl.createDOMException(realm, exception_name, message);
}

/// `createDOMException`'s object with no hold of it: for whoever keeps it by an
/// edge or a traced hold of its own at once (AbortSignal, its reason). It has
/// its wrapper, with the `stack` there is now, which is as weak as any other:
/// the caller keeps it before it does anything that allocates in the engine.
/// (GitHub #928: the strong handle in between was made to be let go of.)
pub inline fn newDOMException(realm: Context, exception_name: []const u8, message: []const u8) Error!*Instance {
    return impl.newDOMException(realm, exception_name, message);
}

// ============================================================================
// 4.9 Promises
// ============================================================================

/// WebIDL "a new promise" in `realm`. OWNED: `releasePromiseCapability`.
pub inline fn createPromise(realm: Context) Error!PromiseCapability {
    return impl.createPromise(realm);
}

/// The host has the answer to `capability`'s promise on its way: a task that
/// settles it is queued (runtime.global_tasks.queueAnswer), or a thread works
/// that will queue one. It counts when the realm's navigable is destroyed
/// (`detachWindowRealm`), which leaves no strong handle into the realm: a
/// promise that somebody waits for - it has a reaction - stays strong until
/// its capability is released, so that the answer finds it whatever the
/// collector did meanwhile. One that nobody waits for keeps nothing. A promise
/// of which this is not said may never settle, as a navigation API method's
/// does not on a document that a navigation left, and keeps no realm
/// (GitHub #156). JavaScriptCore and QuickJS: nothing.
pub inline fn promiseAnswerComes(capability: *PromiseCapability) void {
    impl.promiseAnswerComes(capability);
}

/// WebIDL "resolve" with `value` (BORROWED; a platform object resolves with
/// its wrapper in the promise's realm).
pub inline fn resolvePromise(capability: *PromiseCapability, value: JSValue) Error!void {
    return impl.resolvePromise(capability, value);
}

/// WebIDL "reject" with `reason` (BORROWED).
pub inline fn rejectPromise(capability: *PromiseCapability, reason: JSValue) Error!void {
    return impl.rejectPromise(capability, reason);
}

pub inline fn releasePromiseCapability(capability: *PromiseCapability) void {
    impl.releasePromiseCapability(capability);
}

/// The capability's promise, BORROWED from its state - valid until
/// `releasePromiseCapability` - or null once the collector took it: a
/// capability kept traced (`keepPromiseCapabilityTraced`) that no owner
/// traced in a full collection, or a detached realm's collected one.
/// Nothing can observe such a promise, and settling it does nothing. An
/// engine with no promises answers null (lane leak2, ruling leak2-3).
pub inline fn capabilityPromise(capability: *const PromiseCapability) ?JSValue {
    return impl.capabilityPromise(capability);
}

/// From this call `owner` keeps `capability` as its member: its promise and
/// resolving state live as long as `owner` does - traced from it, never a
/// root - so a pending promise whose reactions reach `owner` (a reader's
/// `read().then(() => reader)` on a stream that never enqueues) is collected
/// with it once script holds neither. Blink: ScriptPromiseResolverBase::Trace
/// visits resolver_, a TraceWrapperV8Reference<v8::Promise::Resolver>
/// (third_party/blink/renderer/bindings/core/v8/script_promise_resolver.cc),
/// and the resolver is a Member of its owner (lane leak2, ruling leak2-2).
///
/// Still OWNED: `releasePromiseCapability` exactly once. From here on
/// `owner`'s VTable.trace_held_nodes hook calls `tracePromiseCapability` for
/// it, for as long as it keeps it; a capability that leaves `owner`'s
/// traced set before it settles is made strong first
/// (`keepPromiseCapabilityStrong`), because a traced hold no trace reached
/// is emptied by the next full collection EVEN while script holds the
/// promise - and its settle would then do nothing. `resolvePromise` and
/// `rejectPromise` work as before; on a capability the collector took
/// (nothing reached the promise, so nothing can observe it) they do nothing,
/// as on a detached realm's collected one. `owner` has a wrapper (or is
/// registered with `noteUnwrappedTracedOwner`).
///
/// error.OutOfMemory or error.NotSupported: nothing changed - the capability
/// keeps its strong, realm-tagged handles, as every capability did before;
/// the caller goes on (a root while the realm is attached, never a dangling
/// read). V8: the resolver and the promise are one JSPromise, so one hold
/// cell of the agent's hold slab replaces both Globals. JavaScriptCore,
/// QuickJS and the test adapter: NotSupported.
pub inline fn keepPromiseCapabilityTraced(owner: *Instance, capability: *PromiseCapability) Error!void {
    return impl.keepPromiseCapabilityTraced(owner, capability);
}

/// Inside a VTable.trace_held_nodes hook only (as `traceHeld`): the
/// collector keeps `capability`'s promise - and with it its resolving state
/// - as reachable as the owner being traced. Read-only, allocates nothing,
/// runs no script. Nothing for a capability not kept traced, or on an engine
/// with no wrapper tracing.
pub inline fn tracePromiseCapability(tracer: *Tracer, capability: *const PromiseCapability) void {
    impl.tracePromiseCapability(tracer, capability);
}

/// The reverse of `keepPromiseCapabilityTraced`, for the window between a
/// capability leaving its owner's traced set and its settle (lesson
/// architecture-a-rescue-that-roots-a-tree-covers-windows-a-trace-must-name):
/// a writable stream's pending abort, which leaves the stream's slot before its
/// reaction settles it. From here on the capability holds
/// its promise strongly (realm-tagged) until it is released; no JavaScript
/// heap allocation happens in this call, so no collection can come between
/// the owner's last trace and it. Nothing for a capability that is not kept
/// traced. error.OutOfMemory: it stays traced, and a collection before its
/// settle may leave the settle nothing to do - an OUT-OF-MEMORY-ONLY outcome:
/// the promise then never settles (ruling traceerr1-2's policy: Crane's own
/// bookkeeping fails as an error, the step goes on without it).
pub inline fn keepPromiseCapabilityStrong(capability: *PromiseCapability) Error!void {
    return impl.keepPromiseCapabilityStrong(capability);
}

/// "A new promise" in `owner`'s realm, kept by a hold `owner` traces from this
/// call on (HeldPromise). An owner with no wrapper yet is registered first
/// (`noteUnwrappedTracedOwner`). JavaScriptCore, QuickJS and the test adapter:
/// NotSupported, as `createPromise`.
pub inline fn createHeldPromise(owner: *Instance) Error!HeldPromise.Made {
    return impl.createHeldPromise(owner);
}

/// Inside a VTable.trace_held_nodes hook only (as `traceHeld`): the promise
/// lives as long as the owner being traced. Read-only, allocates nothing, runs
/// no script.
pub inline fn traceHeldPromise(tracer: *Tracer, held: HeldPromise) void {
    impl.traceHeldPromise(tracer, held);
}

/// WebIDL "resolve" with a dictionary value, a new ordinary object of `realm`,
/// the promise's own: `shape`'s members with `values`, BORROWED, one for each.
/// Ends the hold whatever it answers. The promise is the engine's from before
/// anything is allocated, so the owner may have let go of it. Runs script: the
/// object's `then` is looked up. Nothing is done for a promise the collector
/// took, which nobody can observe.
pub inline fn resolveHeldPromiseWithDictionary(realm: Context, held: HeldPromise, shape: *const DictionaryShape, values: []const JSValue) Error!void {
    return impl.resolveHeldPromiseWithDictionary(realm, held, shape, values);
}

/// WebIDL "reject" with `reason` (BORROWED). Ends the hold whatever it answers.
pub inline fn rejectHeldPromise(realm: Context, held: HeldPromise, reason: JSValue) Error!void {
    return impl.rejectHeldPromise(realm, held, reason);
}

/// Ends the hold of a promise nothing will settle.
pub inline fn dropHeldPromise(held: HeldPromise) void {
    impl.dropHeldPromise(held);
}

/// WebIDL "a new promise", then "resolve" it with a dictionary value, in one:
/// what a method returns that answers its read before it returns. `realm`'s,
/// OWNED; `values` as for `resolveHeldPromiseWithDictionary`.
pub inline fn createPromiseResolvedWithDictionary(realm: Context, shape: *const DictionaryShape, values: []const JSValue) Error!Owned {
    return impl.createPromiseResolvedWithDictionary(realm, shape, values);
}

/// WebIDL "a promise resolved with" `value`, made in `realm`. OWNED.
pub inline fn createResolvedPromise(realm: Context, value: JSValue) Error!Owned {
    return impl.createResolvedPromise(realm, value);
}

/// WebIDL "a promise rejected with" `reason`, made in `realm`. OWNED.
pub inline fn createRejectedPromise(realm: Context, reason: JSValue) Error!Owned {
    return impl.createRejectedPromise(realm, reason);
}

/// ECMAScript PromiseResolve(C, x) with C = `realm`'s %Promise% and x =
/// `value` (BORROWED; a platform object is its wrapper): x itself when
/// IsPromise(x) and Get(x, "constructor") is %Promise% - the same promise,
/// so reactions to it take no extra microtask ticks - else a new promise of
/// `realm` resolved with x (a thenable is adopted). `.throw` when
/// Get(x, "constructor") throws. Both OWNED. For the places the browsers
/// keep a promise script returned rather than wrap it in a new one.
pub inline fn promiseResolve(realm: Context, value: JSValue) Error!Completion {
    return impl.promiseResolve(realm, value);
}

/// WebIDL "react to" `promise`: `steps` upon fulfillment and upon rejection.
pub inline fn reactToPromise(realm: Context, promise: JSValue, steps: *const PromiseReactionSteps, data: ?*anyopaque) Error!void {
    return impl.reactToPromise(realm, promise, steps, data);
}

/// WebIDL "react to" `promise` with one step, upon fulfillment, that returns
/// undefined: the promise that gives - fulfilled with undefined once `promise`
/// is, rejected with its reason once it rejects. OWNED. Nothing but `promise`
/// keeps what settles it.
pub inline fn createPromiseOfUndefined(realm: Context, promise: JSValue) Error!Owned {
    return impl.createPromiseOfUndefined(realm, promise);
}

/// `reactToPromise` with steps that run on `object`. The reaction keeps it, by
/// a link the collector follows from the promise, and is no root: `object`
/// lives for as long as the promise can still settle and until the step is
/// over, and a promise nobody can reach takes it along - one that only `object`
/// itself leads to among them, as the promise a source's pull() returned from
/// its own members. Once `object`'s own realm has ended, which frees it whoever
/// keeps it, `steps.dropped` runs in the place of a step. `data` may be
/// `object` itself; then there is nothing for `dropped` to free, and none need
/// be given.
///
/// Blink's reactions trace what they run on the same way (a ThenCallable's
/// Trace, core/streams/readable_stream_default_controller.cc); Gecko's hold it
/// for the cycle collector (NS_IMPL_CYCLE_COLLECTION of a native handler).
pub inline fn reactToPromiseFor(realm: Context, promise: JSValue, steps: *const PromiseReactionSteps, data: ?*anyopaque, object: *Instance) Error!void {
    return impl.reactToPromiseFor(realm, promise, steps, data, object);
}

/// HTML "queue a microtask" (8.1.7.2) whose steps belong to `realm`: on
/// success, exactly ONE of `steps.fulfilled` and `steps.dropped` runs, once,
/// and owns `data` (`steps.rejected` is never called; the value given to
/// `fulfilled` is undefined). Use this, not `queueMicrotask`, for a microtask
/// that hands the engine host data: `queueMicrotask` has no dropped end, and
/// its data leaks when its microtask never runs.
/// - Run: `fulfilled` at the next microtask checkpoint of `realm`'s agent, in
///   FIFO order with every other microtask of that agent (`queueMicrotask`'s
///   included) - of its window agent, with [window_agent_microtask_queues] -
///   on the agent's thread. No checkpoint runs inside this call -
///   none between queuing and returning, whatever the engine's automatic
///   checkpoint policy - so the caller finishes its own steps first.
/// - Realm end: queued when `realm` ends, `dropped` runs during the realm's
///   end, before the realm's objects are torn down, on the thread ending it
///   (the agent's). A checkpoint after that runs nothing of it.
/// - Agent end: an agent's realms end before it does (`destroyAgent`), so a
///   microtask still queued is dropped as at its realm's end.
/// - Queue discarded (a terminated checkpoint - V8 deletes the rest of its
///   queue): `dropped` runs when the interrupt's abort that terminated it
///   ends, or else at the realm's end - never during the checkpoint, never
///   after the realm's end.
/// `dropped` never runs script. On error (an ended realm, no memory) neither
/// step runs and `data` stays the caller's. V8 implements it as a native
/// microtask of the realm's queue - its own CallbackTask, or a part of the
/// one the host microtask queued just before it has (protocol_agents.zig
/// MicrotaskQueueState) - whose record is on the realm's finalizer list
/// (enqueueRealmMicrotask; GitHub #658): Gecko's MicroTaskRunnable shape. A
/// realm with no finalizer list takes a reaction to an already-fulfilled
/// promise instead (protocol.zig).
/// tests/v8/realm_microtask_test.zig pins the contract.
pub inline fn queueRealmMicrotask(realm: Context, steps: *const PromiseReactionSteps, data: ?*anyopaque) Error!void {
    return impl.queueRealmMicrotask(realm, steps, data);
}

/// What runs now hands `values` - two at most: objects, numbers, undefined - on
/// to the jobs that come of it: Prioritized Task Scheduling's "current
/// continuation state" of the agent's event loop (4.1.2 "set the continuation
/// state value"). A promise's reaction, an `await` among them, and a microtask
/// of script's run with the state that was current when they were made
/// (HostMakeJobCallback and HostCallJobCallback, 4.1.5 and 4.1.6), however long
/// after; so what a task schedules knows the task that it comes of. The state
/// is `realm`'s: `values` are kept for as long as such a job waits, in an object
/// of it that neither script nor a DevTools client can reach.
///
/// Until it is set again: whoever sets it for a task's steps sets none - no
/// `values`, which cannot fail - when they are over, however they ended
/// (dom.scheduling_state.Scope, the one that does). An engine that hands
/// nothing on keeps none. Blink: ScriptState::
/// SetContinuationPreservedEmbedderData, whose value holds the
/// SchedulerTaskContext; Gecko: the scheduling state's slot in the host defined
/// data of a job (CycleCollectedJSContext::getHostDefinedData).
pub inline fn setContinuationState(realm: Context, values: []const JSValue) Error!void {
    return impl.setContinuationState(realm, values);
}

/// The value at `place` of the ones that `setContinuationState` was given for
/// what runs now. OWNED. Null for undefined, for no state, and for one that is
/// another realm's.
pub inline fn continuationStateValue(realm: Context, place: u32) ?Owned {
    return impl.continuationStateValue(realm, place);
}

/// Whether what runs now in `agent` has such a state, whoever's: false between
/// two tasks.
pub inline fn hasContinuationState(agent: *Agent) bool {
    return impl.hasContinuationState(agent);
}

/// What the host knows of a function microtask when it is compiled
/// (`queueFunctionMicrotask`).
pub const FunctionMicrotask = struct {
    /// The callback function type's identifier (ReturnOptions.identifier).
    identifier: []const u8,
    /// "Report an exception" for what the function throws: called with the
    /// realm it was queued in, as `Reporter.report` with its `host`.
    report: *const fn (host: ?*anyopaque, info: *const ErrorInfo) void,
};

/// HTML queueMicrotask(callback), whole: "queue a microtask to invoke
/// callback with « » and "report"", where the engine can queue the function
/// itself - no host record, no incumbent kept: `callback` is a script function
/// of `realm`, which is its own incumbent settings object while it runs. True:
/// queued, and the engine has taken what it needs of `callback` (BORROWED,
/// as for `keep`). False: nothing was done - a bound function, a built-in's, a
/// proxy, another realm's function, or a realm the engine has no lean path for
/// - and the host queues it through `queueRealmMicrotask`. The two are one
/// queue, and a function microtask ends as that operation's do: run, or
/// dropped at the realm's end, at the end of the abort that discarded its
/// queue, or at the agent's; nothing of the host's is dropped with it.
/// WebKit's queueMicrotask() likewise hands its engine the function itself
/// (JSDOMWindow::queueMicrotask: a JSC::QueuedTask InvokeFunctionJob). JSC,
/// QuickJS and the test adapter answer false.
/// tests/v8/evt657_r5_function_microtask_test.zig pins the contract.
pub inline fn queueFunctionMicrotask(realm: Context, comptime host: FunctionMicrotask, callback: BorrowedCallbackFunction) Error!bool {
    return impl.queueFunctionMicrotask(realm, host, callback);
}

/// WebIDL "mark as handled". A value that is not a promise is left alone.
pub inline fn markPromiseAsHandled(realm: Context, promise: JSValue) void {
    impl.markPromiseAsHandled(realm, promise);
}

/// [[PromiseIsHandled]] of `promise` - what HTML's "notify about rejected
/// promises" reads. False for a value that is not a promise.
pub inline fn promiseIsHandled(realm: Context, promise: JSValue) bool {
    comptime gate(.promise_rejection_tracking, "promiseIsHandled");
    return impl.promiseIsHandled(realm, promise);
}

// ============================================================================
// 4.10 Buffers (ECMAScript 25.1, Streams 8.3)
// ============================================================================

/// A new ArrayBuffer of `realm` holding a copy of `bytes`. OWNED.
pub inline fn createArrayBuffer(realm: Context, bytes: []const u8) Error!Owned {
    return impl.createArrayBuffer(realm, bytes);
}

/// AllocateArrayBuffer(%ArrayBuffer%, byte_length): zeroed. OWNED.
pub inline fn allocateArrayBuffer(realm: Context, byte_length: usize) Error!Owned {
    return impl.allocateArrayBuffer(realm, byte_length);
}

/// A new view of `view_type` over `buffer`; `length` in elements (bytes for a
/// DataView). The caller checks the bounds first, as Streams does. OWNED.
pub inline fn createArrayBufferView(realm: Context, view_type: ViewType, buffer: JSValue, byte_offset: usize, length: usize) Error!Owned {
    return impl.createArrayBufferView(realm, view_type, buffer, byte_offset, length);
}

/// The ArrayBufferView `value` is, or null.
pub inline fn describeArrayBufferView(realm: Context, value: JSValue) ?ArrayBufferViewDescription {
    return impl.describeArrayBufferView(realm, value);
}

/// WebIDL "write" `bytes` into `view` from `starting_offset`.
pub inline fn writeIntoArrayBufferView(realm: Context, view: JSValue, bytes: []const u8, starting_offset: usize) Error!void {
    return impl.writeIntoArrayBufferView(realm, view, bytes, starting_offset);
}

/// An ArrayBuffer's bytes, BORROWED until script next runs or the buffer is
/// detached; null when detached or not an ArrayBuffer.
pub inline fn borrowArrayBufferBytes(realm: Context, buffer: JSValue) ?[]u8 {
    return impl.borrowArrayBufferBytes(realm, buffer);
}

/// IsDetachedBuffer(`buffer`).
pub inline fn isDetachedBuffer(realm: Context, buffer: JSValue) bool {
    return impl.isDetachedBuffer(realm, buffer);
}

/// Streams CanTransferArrayBuffer(`buffer`).
pub inline fn canTransferArrayBuffer(realm: Context, buffer: JSValue) bool {
    return impl.canTransferArrayBuffer(realm, buffer);
}

/// Streams TransferArrayBuffer(`buffer`): `buffer` detached, a new one over
/// its data block. OWNED.
pub inline fn transferArrayBuffer(realm: Context, buffer: JSValue) Error!Owned {
    return impl.transferArrayBuffer(realm, buffer);
}

/// `view`.[[ViewedArrayBuffer]]. OWNED.
pub inline fn getViewedArrayBuffer(realm: Context, view: JSValue) Error!Owned {
    return impl.getViewedArrayBuffer(realm, view);
}

// ============================================================================
// 4.11 Structured serialization (HTML 2.7)
// ============================================================================
//
// Platform objects (StructuredSerializeInternal steps 19-20 and 26.3,
// StructuredDeserialize steps 22-24): one whose PRIMARY interface is
// [Serializable] and has steps - its generated interface's
// `serializable_steps`, found by the interface's identifier - is written as
// that identifier, the record its serialization steps fill
// (SerializationRecord: forStorage true only through
// structuredSerializeForStorage) and its sub-serializations, serialized with
// the same memory as the rest of the value; it is read back as a new
// instance of that interface in the target realm, set up by its
// deserialization steps. Any other platform object throws a
// "DataCloneError" DOMException. Platform-object records are bytes, without
// pointers into realms, agents or threads, except where a serialization
// carries a SerializedAttachments sidecar (structuredSerializeWithTransfer,
// structuredSerializeForStorageWithAttachments): there a record may name one
// of the sidecar's engine-neutral handles by index - a file-backed Blob's
// retained file.BlobData, so its file is not read to clone it - and reading
// it back needs that sidecar (StructuredDeserializeOptions.attachments).
// The plain structuredSerializeForStorage has no sidecar, so its records are
// inline: a file-backed Blob's bytes are read into the record, and a read
// that fails is its serialization steps' DataCloneError - the form for a
// record that must hold its own bytes. Every other storage serialization -
// IndexedDB's "clone a value", session history and navigation API state,
// Notification data - carries the sidecar (lane blobsync1), and so does
// every serialization not for storage (structuredClone(), postMessage, User
// Timing's detail, a clone across worlds: lane stateser1), as the browsers
// keep a file-backed Blob as a handle in their serialized values. Shared
// memory travels separately in the owning sidecar and is disallowed for
// storage; receiving it requires cross-origin isolation and a matching
// agent cluster.

/// StructuredSerializeForStorage of any value: an inline primitive is
/// serialized as it is (HTML StructuredSerializeInternal step 4), and so is
/// a bare platform object (its wrapper); a platform object that is not
/// [Serializable] throws DataCloneError. OWNED bytes (`allocator`). Every
/// record is inline - a file-backed Blob's file is read now. A value whose
/// files are read later, or that stays in the process, takes the sidecar
/// form, `structuredSerializeForStorageWithAttachments`.
pub inline fn structuredSerializeForStorage(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error![]u8 {
    return impl.structuredSerializeForStorage(realm, value, allocator);
}

/// StructuredSerializeForStorage (forStorage true: SharedArrayBuffer, a
/// shared view and a WebAssembly.Module throw DataCloneError here and now)
/// whose [Serializable] platform objects may put a handle in the result's
/// sidecar instead of their bytes: a file-backed Blob or File puts its
/// retained file.BlobData there, and its file is not read. For IndexedDB's
/// "clone a value" (IDB 5.11 step 3), run synchronously by add(), put() and
/// IDBCursor.update(); the record's storage (IDB 6.1 step 4) reads the
/// handles' bytes later and keeps them beside these bytes
/// (dom/indexeddb_values.zig). Also the form of every storage serialization whose
/// value stays in the process - session history and navigation API state,
/// Notification data (lane blobsync1). User Timing's detail and a clone
/// across worlds are not for storage: `structuredSerializeWithTransfer`
/// with no transfer list (lane stateser1).
/// Values as the binding hands them over: inline primitives, a bare
/// platform object, handles.
///
/// OWNED result: `bytes` in `allocator`, and `attachments` - one reference,
/// null when nothing was attached (the sidecar is made on the first handle) -
/// both let go by `SerializedForStorage.deinit`, or moved by the caller.
/// The records name the sidecar's handles by index, so its bytes deserialize
/// only with it (`structuredDeserializeWithOptions`, `.attachments`). An
/// adapter whose engine has no serializer builds this from Crane's walker
/// calling the same [Serializable] steps with the same sidecar; until then
/// NotSupported (JavaScriptCore, QuickJS).
pub inline fn structuredSerializeForStorageWithAttachments(realm: Context, value: JSValue, allocator: std.mem.Allocator) Error!SerializedForStorage {
    return impl.structuredSerializeForStorageWithAttachments(realm, value, allocator);
}

/// StructuredDeserialize of what StructuredSerializeForStorage made, into
/// `realm` (targetRealm): its platform objects are made there. OWNED.
pub inline fn structuredDeserialize(realm: Context, bytes: []const u8) Error!Owned {
    return impl.structuredDeserialize(realm, bytes);
}

/// StructuredSerializeWithTransfer: StructuredSerializeInternal with
/// forStorage false, so a [Serializable] platform object's steps see
/// forStorage false. Step 2.4 puts each of the transfer list's platform
/// objects in `memory` before the value is serialized, so where the value
/// refers to one it is written as a reference to its data holder - the
/// result's `platform_objects`, by index. OWNED (`allocator`).
pub inline fn structuredSerializeWithTransfer(realm: Context, value: JSValue, transfer_list: []const JSValue, check: TransferableCheck, check_data: ?*anyopaque, allocator: std.mem.Allocator) Error!SerializedWithTransfer {
    return impl.structuredSerializeWithTransfer(realm, value, transfer_list, check, check_data, allocator);
}

/// What StructuredDeserialize gives in `realm` of what StructuredSerialize makes of `value` there, one after the other with nothing between and no transfer list
/// (HTML 2.7.10 structuredClone), where the engine can make it of the value itself: plain data through and through - objects and arrays of the realm's own with
/// nothing but data in them, texts, numbers, dates, and platform objects whose record needs nothing of the engine's. OWNED. Null for any other value, with nothing
/// done that script can see and nothing thrown: it goes through its record. No script runs. An adapter may answer null for all.
pub inline fn clonePlainData(realm: Context, value: JSValue) Error!?Owned {
    return impl.clonePlainData(realm, value);
}

/// StructuredDeserializeWithTransfer into `realm` (targetRealm): its
/// platform objects are made there. `transferred`: the transferred platform
/// objects as their transfer-receiving steps made them in `realm` (step 3),
/// in transfer-list order - SerializedWithTransfer.platform_objects' order -
/// BORROWED for the call. Where the value referred to a transferred object,
/// the deserialized value refers to its counterpart here (step 3.5 puts it in
/// `memory`); a reference past `transferred` is a DataCloneError. OWNED.
pub inline fn structuredDeserializeWithTransfer(realm: Context, serialized: []const u8, array_buffers: []const []const u8, transferred: []const *Instance) Error!Owned {
    return impl.structuredDeserializeWithTransfer(realm, serialized, array_buffers, transferred);
}

/// StructuredDeserializeWithTransfer's receiving data holders, all BORROWED
/// for the call. Shared memory is never copied into the serialized byte stream.
/// `attachments`: the sidecar the serialization made, BORROWED - a
/// deserialization step that keeps one of its handles takes a reference of
/// its own; a record that names a handle the sidecar lacks (or with no
/// sidecar) is a DataCloneError.
pub const StructuredDeserializeOptions = struct {
    array_buffers: []const []const u8 = &.{},
    transferred: []const *Instance = &.{},
    shared_memory: ?*SharedMemory = null,
    attachments: ?*const SerializedAttachments = null,
};

/// HTML StructuredDeserialize with shared backing memory. The target must have
/// cross-origin isolated capability and belong to the source's agent cluster.
/// OWNED result. JSC/QuickJS return NotSupported until linked.
pub inline fn structuredDeserializeWithOptions(realm: Context, serialized: []const u8, options: StructuredDeserializeOptions) Error!Owned {
    return impl.structuredDeserializeWithOptions(realm, serialized, options);
}

/// Take one more thread-safe owner of serialized shared backing memory.
/// Unsupported adapters cannot produce one and panic if given one.
pub inline fn retainSharedMemory(memory: *SharedMemory) void {
    impl.retainSharedMemory(memory);
}

/// Release one owner; the last owner frees the backing-store sidecar.
/// May run after all agents are gone, on any thread.
pub inline fn releaseSharedMemory(memory: *SharedMemory) void {
    impl.releaseSharedMemory(memory);
}

// ============================================================================
// 4.11a WebAssembly Web API 2, "compile a potential WebAssembly response"
// [webassembly_streaming]
// ============================================================================
//
// The host's side of a compilation HostHooks.compilePotentialWebAssemblyResponse
// handed it: the body's bytes, then the end. Each call is on the agent's
// thread. A compilation the engine already ended at its realm's end takes
// the bytes and the end without effect (the end frees it).

/// Step 2.9.1's stableBytes, a part at a time: `bytes` (BORROWED, copied)
/// follow the parts appended before. The engine may start compiling them as
/// they arrive; the result is the one the whole would give.
pub inline fn appendWebAssemblyResponseBytes(compilation: *WebAssemblyResponseCompilation, bytes: []const u8) Error!void {
    comptime gate(.webassembly_streaming, "appendWebAssemblyResponseBytes");
    return impl.appendWebAssemblyResponseBytes(compilation, bytes);
}

/// The bytes are all there: steps 2.9.1-2.9.2 - asynchronously compile them
/// (an invalid module rejects returnValue with a CompileError), resolve
/// returnValue with the module, and for instantiateStreaming instantiate
/// it. `url` (BORROWED): the response's URL, the module's associated URL
/// (WebAssembly Web API section 4: a WebAssembly location in a stack trace
/// reads `${url}:wasm-function[${funcIndex}]:${pcOffset}`); empty for none.
/// Ends `compilation`.
pub inline fn finishWebAssemblyResponse(compilation: *WebAssemblyResponseCompilation, url: []const u8) void {
    comptime gate(.webassembly_streaming, "finishWebAssemblyResponse");
    impl.finishWebAssemblyResponse(compilation, url);
}

/// Reject returnValue with `reason` (BORROWED): a step 2.1-2.7 TypeError, or
/// step 2.9's bodyPromise rejection. Null ends the compilation without
/// settling returnValue - its realm is ending. Ends `compilation`.
pub inline fn abortWebAssemblyResponse(compilation: *WebAssemblyResponseCompilation, reason: ?JSValue) void {
    comptime gate(.webassembly_streaming, "abortWebAssemblyResponse");
    impl.abortWebAssemblyResponse(compilation, reason);
}

// ============================================================================
// 4.12 Platform objects (engine concerns, no spec)
// ============================================================================
//
// Teardown and the collector. An instance's teardown - its vtable deinit, and
// everything it releases - never runs while the engine is collecting. When the
// collector takes a platform object's wrapper, the adapter makes the instance
// unreachable through the binding at once (a later wrap makes a new wrapper)
// and defers its teardown to a point where engine calls are allowed: a deinit
// may release Owned values, end holds and traced edges, and call any
// operation an ordinary step may. V8: the first pass of its weak callbacks
// only unlinks the wrapper cache's entry; the instance is torn down in the
// second pass (SetSecondPassCallback, v8-weak-callback-info.h: "No v8 other
// api calls may be called in the first callback"), as Blink's
// ScriptWrappable did (firstWeakCallback reset the wrapper,
// secondWeakCallback freed the object). An engine whose finalizers run
// inside its collector (JavaScriptCore's JSObjectFinalizeCallback, QuickJS's
// class finalizer) queues the teardown the same way. Nor does a teardown run
// for an instance wrapped again in between: the new wrapper owns it.
//
// Where those points are. V8 runs the second pass from a task it posts to
// the platform (the host's event loop pumps it), at the end of a forced
// collection - and in the prologue of the NEXT collection, before any
// marking (Heap::CollectGarbage: "Ensure that all pending phantom callbacks
// are invoked"). Any engine call that allocates on the JavaScript heap can
// start that collection: engine.traceChild, a wrap, a string. So a teardown
// can run inside any such call, not only at a turn of the host's event
// loop, and native code that keeps a pointer to a platform object nothing
// keeps alive - an entry of a list that holds its entries weakly, such as a
// document's live ranges - across one may find the object freed, and the
// list changed, when the call returns. Such a list is walked through a
// cursor its removals move (dom.live_range_list; lane rangeuaf: the
// live-range walks read a slot a torn-down Range had vacated).
//
// A wrapper owns one reference to a counted instance (VTable.counted: the
// nodes, refcount design 2.1): the adapter acquires it when it makes and
// caches the wrapper and releases it, on the agent's thread and never inside a
// collection, when the wrapper is finalized - through runtime.lifetime, whose
// owner (dom.refcount) decides what the reference means. Until refcount step
// 7 that is shadow mode: the counts are kept and checked and decide nothing.
//
// A node's teardown - its whole subtree's, for a collected root - is deferred
// further, when the host gave the agent a queue (AgentOptions.deferred_teardown):
// the adapter queues the node there, and the host frees it a slice at a time
// from its event loop. The checks above are made again when the queue reaches
// it - script has run since - so a node wrapped again, put back in a tree, or
// freed by someone else in between is not the queue's to free.

/// WebIDL 3.7.2 [[Construct]]: constructor steps run "with O as the this
/// value", O being the object the call returns. An impl's steps make the
/// instance themselves, and the binding makes O its wrapper once they have
/// returned it; steps that need the wrapper sooner - a stream's draw edges
/// between it and its controller - say here, as soon as they have made
/// `instance`, that it is the one: O is its wrapper from then on, and no
/// second object is made for it.
///
/// From a call that succeeds inside a construct call, the instance is its
/// wrapper's: steps that fail afterwards free it with `releaseIfUnwrapped`,
/// which leaves a wrapped one to the collector. An error leaves it the
/// caller's, unwrapped. Outside a construct call of the instance's interface
/// - an algorithm that makes a stream of its own - nothing happens.
///
/// True when O is `instance`'s wrapper now, which the call keeps until it has
/// returned: the steps need no hold of their own on what O reaches.
pub inline fn bindConstructed(instance: *Instance) Error!bool {
    return impl.bindConstructed(instance);
}

/// Whether `instance` has a wrapper in ANY world: its relevant realm's, or
/// an isolated world's (section 4.2a) - "has script seen it" asks every
/// world, so a caller that frees an instance it finds unwrapped never frees
/// one only a world's wrapper reaches (Blink keeps a wrapper per world in
/// each world's DOMDataStore, and any of them keeps its object). A caller
/// that needs the relevant realm's own wrapper - to keep it, or to hang an
/// edge on it - makes it with `retainValue`. JavaScriptCore and QuickJS have
/// no worlds: their relevant realm's wrapper. (Main's ruling of 2026-11-23
/// 12:17 PM ET, lane rc8: before it V8 read the relevant realm's cache
/// alone.)
pub inline fn hasWrapper(instance: *Instance) bool {
    return impl.hasWrapper(instance);
}

/// What `instance` keeps in storage of its own is not what it was when its
/// wrapper was made, or when this was last called: the engine counts it again.
///
/// A wrapper is a few words of the engine's heap and keeps alive an object
/// whose memory only the host sees, so an adapter tells its engine what that
/// is, for the collector's schedule, when it makes the wrapper. Storage an
/// object makes LATER is told here, by the code that has just made it: a live
/// collection's array of the elements it found, filled when script reads the
/// list of a page that grew (GitHub #321). Untold, a page that asks for lists
/// and drops them keeps every array until something else makes the engine
/// collect. WebKit tells its collector the same difference at the same place
/// (reportExtraMemoryAllocatedForCollectionIndexCache, called by
/// CollectionIndexCache::computeNodeCountUpdatingListCache,
/// Source/WebCore/dom/CollectionIndexCacheInlines.h); in Blink the array is on
/// the heap V8 counts.
///
/// Call it where the storage changed, not where it is read. An instance with
/// no wrapper costs one read and nothing else: its wrap counts what it holds
/// then. What the engine is told is the difference, so telling it the same
/// storage twice adds nothing. It runs no script and collects nothing inside
/// the call: the engine hears of it at the agent's next safe point. On the
/// agent's thread, outside the collector.
pub inline fn instanceStorageChanged(instance: *Instance) void {
    impl.instanceStorageChanged(instance);
}

/// `instance` has pending activity: its wrapper is kept alive whatever script
/// holds, until its realm ends or every keep is released. COUNTED: each call
/// is one keep, ended by exactly one `releasePlatformObject` - so independent
/// owners (a script element's queued task and its fetch) keep it each for
/// their own reason, and one owner's release never ends another's (WebKit's
/// ActiveDOMObject `m_pendingActivityInstanceCount`; refcount design 2.3). An
/// owner whose reason toggles keeps once and releases once, with a flag of
/// its own. A keep taken before the instance has a wrapper is taken by the
/// wrapper when it is made.
///
/// FALLIBLE (lane traceerr1, ruling traceerr1-1): `error.OutOfMemory` when the
/// keep could not be recorded - an instance with no wrapper yet is kept in a
/// table of its realm's, a node in its agent's keep table, and Crane's own
/// bookkeeping fails as an error (ruling traceerr1-2; V8's and cppgc's heaps
/// end the process, as in the browsers). Then NO keep was taken: the caller
/// releases nothing and fails its step. A keep on an instance that has a
/// wrapper in its realm is a count on the wrapper's record and cannot fail.
pub inline fn keepPlatformObjectAliveChecked(instance: *Instance) Error!void {
    return impl.keepPlatformObjectAliveChecked(instance);
}

/// DEBT (lane traceerr1): `keepPlatformObjectAliveChecked` with its failure
/// dropped - a caller that cannot know whether it holds a keep. The call sites
/// left are a ratchet, each classified leak-shape in
/// tools/traced_edges_baseline.txt (`zig build lint-traced-edges`); when they
/// reach none this helper goes and the checked operation takes its name.
pub fn keepPlatformObjectAlive(instance: *Instance) void {
    keepPlatformObjectAliveChecked(instance) catch {};
}

/// End ONE keep `keepPlatformObjectAlive` began - the caller's own. A release
/// with no keep left ends nothing; it is a bug in its caller (V8: an error log
/// in Debug builds, counted on the realm's wrapper cache).
pub inline fn releasePlatformObject(instance: *Instance) void {
    impl.releasePlatformObject(instance);
}

/// The host has freed `instance`: its wrapper must not free it again - nor a
/// teardown the adapter deferred past a collection (4.12) run for it.
pub inline fn platformObjectDestroyed(instance: *Instance) void {
    impl.platformObjectDestroyed(instance);
}

/// Hold the teardowns of the collected platform objects of `realm`'s agent -
/// every realm of it - until the matching `resumeTeardowns`. Collections still run while they are held:
/// the collector still takes wrappers, and the adapter still makes each
/// collected instance unreachable through the binding at once (a later wrap
/// makes a new wrapper). Only the instances' teardowns - the vtable deinit
/// and the storage it returns, which the adapter otherwise runs at the points
/// "Where those points are" names above - wait, and they run at the
/// `resumeTeardowns` that ends the outermost hold, before it returns. That is
/// a point where engine calls are allowed: the caller's own native step, no
/// collection in progress, so a deinit there may do whatever a teardown may.
///
/// For native code that walks pointers to platform objects nothing keeps
/// alive - a document's live ranges and NodeIterators, which the mutation
/// algorithms walk - across engine calls that can allocate: inside a hold no
/// such call tears an object down under the walk, neither one the walk has
/// not reached nor the one it is stepping. WebKit's DeferGC and Blink's
/// GCForbiddenScope defer the collection itself; this defers only what
/// Crane runs after it.
///
/// COUNTED: holds nest, and each is ended by exactly one `resumeTeardowns`.
/// Script must not run inside a hold - no callback, event dispatch or
/// microtask checkpoint - since what it lets go would wait with no bound;
/// nor may either operation run while the collector does. Callers use
/// `holdTeardowns`, whose `release` pairs them. The realm, not the agent,
/// names the hold so that taking one costs a walk no lookup of its agent; a
/// realm with no engine behind it holds nothing. An engine that tears nothing
/// down from a collection (it wraps no platform objects yet) does nothing.
pub inline fn deferTeardowns(realm: Context) void {
    impl.deferTeardowns(realm);
}

/// End ONE hold `deferTeardowns` began. Ending the outermost runs every
/// teardown the hold kept waiting, one at a time, before returning; a
/// teardown run there may allocate and start a collection, whose own
/// teardowns then run at once, as they would outside a hold.
pub inline fn resumeTeardowns(realm: Context) void {
    impl.resumeTeardowns(realm);
}

/// A hold `holdTeardowns` began: `release` ends it, exactly once.
pub const TeardownHold = struct {
    realm: ?Context,

    pub fn release(self: TeardownHold) void {
        if (self.realm) |realm| resumeTeardowns(realm);
    }
};

/// Hold the teardowns of `realm`'s agent for a native walk
/// (`deferTeardowns`), the one way callers take a hold:
/// `const hold = engine.holdTeardowns(realm); defer hold.release();`, so no
/// return path leaves one held. A null realm holds nothing.
///
/// No script may run while a hold lasts. In Debug builds the adapter checks
/// it where it runs script, as Blink's ScriptForbiddenScope
/// (third_party/blink/renderer/platform/bindings/script_forbidden_scope.h)
/// is checked at Blink's own script entry points: runClassicScript,
/// runClassicScriptRethrowingErrors, evaluateClassicScript,
/// evaluateClassicScriptToString, evaluateModule, runInRealm, runTaskInRealm,
/// performMicrotaskCheckpoint, invokeCallbackFunction,
/// constructCallbackFunction and callUserObjectOperation panic with "script
/// inside a teardown hold (engine.holdTeardowns)". The engine's own API use
/// stays free. V8's v8::Isolate::DisallowJavascriptExecutionScope does not
/// fit: it also refuses the builtins V8's API invokes on the embedder's
/// behalf - v8::Set::Add, which a new wrapper's tree edges use - and a walk
/// legitimately wraps the node a range moves to.
pub fn holdTeardowns(realm: ?Context) TeardownHold {
    if (realm) |r| deferTeardowns(r);
    return .{ .realm = realm };
}

/// A native frame the host opened (`enterNativeFrame`): `leave` ends it,
/// exactly once, on the agent's thread, before the agent ends.
pub const NativeFrame = struct {
    agent: ?*Agent,
    /// Where the frame began, the engine's to read.
    mark: usize = 0,

    pub fn leave(self: NativeFrame) void {
        if (self.agent) |agent| endNativeFrame(agent, self.mark);
    }
};

/// `enterNativeFrame`'s engine half: a frame of `agent`'s begins; the answer
/// is where, for the matching `endNativeFrame`. Callers use
/// `enterNativeFrame`, whose `NativeFrame.leave` pairs them.
pub inline fn beginNativeFrame(agent: *Agent) usize {
    return impl.beginNativeFrame(agent);
}

/// End the native frame `beginNativeFrame` began at `mark`: what it kept
/// goes.
pub inline fn endNativeFrame(agent: *Agent, mark: usize) void {
    impl.endNativeFrame(agent, mark);
}

/// A native algorithm the host runs with no binding call below it on
/// `agent`'s stack - an event loop's task and the microtask checkpoint after
/// it - begins: `const frame = engine.enterNativeFrame(agent); defer
/// frame.leave();`. Until it leaves, what the algorithm hands to script -
/// the platform object it passes to a callback as `this` or an argument
/// (invokeCallbackFunction, callUserObjectOperation, constructCallbackFunction
/// and their typed forms; every listener call of a dispatch) - keeps its
/// wrapper, and with it every value the object keeps on traced edges from it
/// (`traceValueChecked`, `traceChildChecked`): the algorithm goes on holding
/// the object after the callback returns - a dispatch from one listener to
/// the next, with script between them (an exception's report, a microtask)
/// - and a collection there would take the wrapper and those values while
/// the instance lives on, and the next listener would get a NEW wrapper
/// without them (lane wedge1, GitHub #604, [rulings wedge1-2, wedge1-3]).
/// A conversion the algorithm makes outside a binding call keeps its object
/// for the frame too, as a binding call's conversions are kept for the call
/// (GitHub #505).
///
/// Inside a binding call the call itself is the frame: what a native
/// algorithm it runs hands to script is kept until the binding returns. The
/// keep is a root for the frame's length only - never a cycle that outlives
/// it: a removed frame's realm, its document and every value they hold go
/// once the task that removed it is over (tests/html/
/// wedge1_handoff_frame_leak_test.zig). It holds no finalizer back:
/// collections run as before, and keep only what a frame handed out.
///
/// Frames nest (a spun event loop's task inside another task). A null agent
/// opens nothing. An engine whose wrappers are kept by nothing a frame need
/// know (JavaScriptCore, QuickJS, the test adapter) opens nothing.
/// Blink keeps what a native frame holds by scanning the stack (Oilpan;
/// `ScriptWrappable::Trace` reaches the wrapper), Gecko by the counted
/// reference the frame holds, which keeps the object's JS holders traced.
pub fn enterNativeFrame(agent: ?*Agent) NativeFrame {
    const a = agent orelse return .{ .agent = null };
    return .{ .agent = a, .mark = beginNativeFrame(a) };
}

/// Keep `instance`'s wrapper in its relevant realm, made now if script has not
/// seen the object, for the native algorithm under way - as handing the object
/// to script would (`enterNativeFrame`), and as long: until the binding call
/// that runs the algorithm returns, or the host's native frame leaves. For an
/// algorithm that hands one object to script again and again, so that it can
/// say of each call that the wrapper is kept (CallbackInterface.this_rooted,
/// arguments_rooted): DOM dispatch's event, when the browser made it, and a
/// target that is no node. A second keep of the same object in one algorithm
/// adds nothing. False, with nothing kept that was not, outside any frame, for
/// an object that cannot be wrapped, and where an isolated world may be handed
/// the object: the caller says nothing then, and each call keeps what it hands
/// over. An engine whose wrappers a frame need not keep says false.
pub inline fn keepInNativeFrame(instance: *Instance) bool {
    return impl.keepInNativeFrame(instance);
}

/// `keepInNativeFrame` for an algorithm that is the last to look at its object:
/// "fire an event", whose event nobody but the listeners ever sees. Its own
/// frame keeps the wrapper, from `enter` to `leave`, and nothing keeps it after
/// that. Where the other one makes a handle that the frame below lets go of, a
/// stack of the engine's own does (V8: a handle scope with one local): holds
/// nest, so that the last one entered is the first one left, and a hold does not
/// move while it stands. A Debug build refuses one that is left in another's
/// place, and one that is not where it was entered.
///
/// Blink's event is a pointer on the stack there, which Oilpan scans; WebKit's
/// is on the stack that JavaScriptCore scans; Gecko's DOM event is held by the
/// caller's RefPtr, which keeps its wrapper traced.
pub const FrameHold = struct {
    of: impl.FrameHold = .{},

    /// Whether `instance`'s wrapper in its relevant realm, made now if script
    /// has not seen the object, stays until `leave`. False, with nothing kept
    /// and nothing to leave, for an object that this is not said of -
    /// `keepInNativeFrame` may be asked then.
    pub inline fn enter(self: *FrameHold, instance: *Instance) bool {
        return self.of.enter(instance);
    }

    pub inline fn leave(self: *FrameHold) void {
        self.of.leave();
    }
};

/// Keep `value` until the innermost binding call or native frame on the stack
/// of `realm`'s agent returns (`enterNativeFrame`): what an algorithm made for
/// script and hands to its caller by the instance alone, across whatever runs
/// before the binding converts it - a [CEReactions] member's reactions. TAKES
/// `value`, unless it answers false: outside any frame, and in an engine whose
/// wrappers a frame need not keep, it is the caller's still. Out of memory it
/// is taken, and gone.
pub inline fn keepForCall(realm: Context, value: Owned) Error!bool {
    return impl.keepForCall(realm, value);
}

/// Which of its children an owner keeps through `traceChild`: the member that
/// holds it, by name ("selection", "navigator") - Blink's `Member<>` field that
/// the owner's `Trace` visits. A key, never a property: script cannot see or
/// reach it. One child per (owner, slot); a name is unique within its owner's
/// interface, not across interfaces.
pub const TracedSlot = struct {
    name: []const u8,
    /// The child is the value of the owner's [SameObject] attribute `name`:
    /// its edge is the one the engine's binding ties a script's read of the
    /// attribute with, child to owner too, so the read that made the child
    /// finds it tied (GitHub #767).
    same_object: bool = false,
    /// The place of the edge in its owner's wrapper itself, for an interface
    /// whose every object has it - a stream's controller, a reader's stream -
    /// and whose impl says how many such edges its objects have
    /// (`traced_fields` on its InternalState: runtime.lifetime.tracedFieldsOf).
    /// V8: an internal field, eight bytes the interface's template gives every
    /// wrapper, written with one store - where an edge kept by name is a
    /// private property, whose key is found and whose first one moves the
    /// wrapper to another map. Null, or past what the owner's interface
    /// declares: kept by `name`. A child's place only (`traceChildChecked`,
    /// `traceEachOther`, `forgetTracedChild`), never a value's: a field
    /// that holds undefined holds nothing. (A value of script's is put there
    /// by `keepValueInPlace`, or by a member that the binding answers in the
    /// call itself, of its caller's, and `valueInPlace` reads it.)
    ///
    /// With `same_object`: a child that has no need of its owner, which no
    /// edge back keeps then - a controller's signal, which script may hold
    /// long after the controller - and that no other object ever hands out.
    field: ?u8 = null,

    /// `traceChildFromWrappers` alone: the walk of the owner's tree names the
    /// child to the collector itself (`traceWrapperOf`), wherever it visits the
    /// owner. So an engine with such a walk draws no edge from the wrapper the
    /// owner has in its relevant realm: it makes the child's wrapper, and notes
    /// that the pair is tied, for the binding's next read of a [SameObject]
    /// attribute. A wrapper with no edge is one the collector may drop in a
    /// young collection.
    by_walk: bool = false,

    /// Why this slot's edge keeps a NODE. An object that keeps a node for
    /// script holds it by a counted hold its `traceHeldNodes` names to the
    /// collector (dom.node_holds): an edge to it writes a private property at
    /// each change, 4,500 instructions, and makes a wrapper for a node nobody
    /// asked for (GitHub #785). So a slot keeps none unless it says why: in
    /// Debug an edge to a node from any other panics (`expectAdmits`). The
    /// slots that say it are counted, each with its reason
    /// (`zig build lint-traced-edges`), and the count only goes down.
    to_node: ToNode = .no,

    /// Kept in Debug, where it is asked; no bits of a slot anywhere else.
    pub const ToNode = if (@import("builtin").mode == .debug) enum {
        /// The edge keeps no node.
        no,
        /// The node keeps the owner, natively or by an edge of its own, which
        /// is a strong hold while the node has no wrapper: a counted hold back
        /// would be a cycle.
        kept_by_the_node,
        /// The edge is drawn once for each node the owner is given, never at
        /// a change.
        written_once,
    } else struct {
        pub const no: @This() = .{};
        pub const kept_by_the_node: @This() = .{};
        pub const written_once: @This() = .{};
    };

    /// Whether this slot's edge may keep `child`: anything but a node, or a
    /// node it says why of. Always, outside Debug.
    pub fn admits(self: TracedSlot, child: *const Instance) bool {
        if (comptime @import("builtin").mode != .debug) return true;
        return self.to_node != .no or child.vtable.counted == null;
    }

    inline fn expectAdmits(self: TracedSlot, owner: *const Instance, child: *const Instance) void {
        if (comptime @import("builtin").mode != .debug) return;
        if (!self.admits(child)) std.debug.panic("an edge keeps a node: {s}'s \"{s}\", a {s}: hold it by a counted hold its owner's traceHeldNodes names (dom.node_holds), or say in the slot why not (engine.TracedSlot.to_node)", .{ owner.vtable.name, self.name, child.vtable.name });
    }
};

// What a slot says of a node costs the shipped build nothing.
comptime {
    const Shipped = struct { name: []const u8, same_object: bool, field: ?u8, by_walk: bool };
    if (@import("builtin").mode != .debug and @sizeOf(TracedSlot) != @sizeOf(Shipped)) @compileError("a TracedSlot says why its edge keeps a node in Debug alone");
}

/// `owner` keeps `child` alive: `child`'s wrapper lives for exactly as long as
/// `owner`'s wrapper does - an edge the collector traces, never a root, so an
/// owner and a child that keep each other (a shadow root and its host) still
/// go together once script holds neither. Blink: `owner`'s `Trace` visiting a
/// `Member<>`; WebKit: `visitChildren`; V8: a private property on `owner`'s
/// wrapper; JavaScriptCore: an opaque root / `JSManagedValue` owner.
///
/// Makes `child`'s wrapper if script has not seen it yet, in its relevant
/// realm - never `owner`'s (a Window's wrapper is its global object). An
/// owner script has not seen yet - a Zig-made event before its dispatch, a
/// constructor's instance before the binding caches `this` - holds `child`
/// STRONGLY until its wrapper is made, and the edge is drawn on that wrapper
/// then: a wrapper made here would be the collector's to free the owner
/// with, and a constructor's `this` would replace it. An owner that can be
/// freed without ever being wrapped ends such an edge in its teardown
/// (`forgetTracedChild`). An owner no realm of its group has wrapped is such
/// an owner; one an isolated world has wrapped (section 4.2a) is not - a
/// world's script holds it - and gets its wrapper in its relevant realm made
/// for the edge, which every world's wrapper of it keeps and is kept by, as
/// Blink keeps the object from every world's wrapper (lane worlds2, GitHub
/// #108). Tracing a new child into an occupied slot replaces the edge. Does
/// nothing when `owner`'s realm has no engine realm left.
///
/// The edge keeps `child` only while `owner`'s wrapper lives, so that wrapper
/// must live as long as `owner` does: true of a Window (its global object),
/// of an owner script holds, and of anything a traced edge itself keeps. Not
/// of an owner the host keeps while the collector may take its wrapper.
/// THE RULE for whatever holds `owner` natively (lane wedge1, GitHub #604,
/// [rulings wedge1-2, wedge1-3]): a holder outside the wrapper graph KEEPS
/// its wrapper - same_object.Pin, node_holds.TaskHold or ReachableHold,
/// `keepPlatformObjectAlive`, each turned into an edge at its realm's detach;
/// a holder inside the graph TRACES it (`traceChildChecked`, a `traceHeldNodes`
/// of its own); a native frame is covered by V8's argument slots, the call
/// roots - what a binding call converted, and what a native algorithm handed
/// to script (`enterNativeFrame`) - or a StackRoot of its own. A Debug build
/// fails loudly where the rule was broken: a traced value read from an owner
/// whose wrapper the collector took while it lived on (`tracedValue`, a
/// TracedHold read), a native free of such an owner, and a new wrap of a
/// non-node one, which would hand script the object without what its old
/// wrapper carried (a counter first: a bug-finding run of the whole 0.1
/// worklist found none); a node's new wrap is counted (diagnosticCounters'
/// `node_rewraps_after_collection`) - its counts keep it past a wrapper by
/// design, and the next read makes one script cannot tell apart.
/// Never call it while the collector runs - no teardown does (4.12).
/// OWNED: nothing - the edge dies with `owner`'s wrapper.
///
/// FALLIBLE (lane traceerr1, ruling traceerr1-1): `error.OutOfMemory` when the
/// edge could not be drawn or kept waiting - the child's wrapper could not be
/// recorded in its realm's wrapper cache, or the strong hold for an owner
/// script has not seen could not be. Crane's own bookkeeping fails as an
/// error (ruling traceerr1-2); the wrapper object, its anchor and its handles
/// live on V8's and cppgc's heaps, whose exhaustion ends the process, as in
/// the browsers (Blink's DOMDataStore::SetWrapper has no failure path). On
/// error NOTHING changed: no edge is drawn or waiting, the slot keeps the edge
/// it had, and a child that had no wrapper still has none (and no mark that
/// one reaches it), so the collector cannot take it - the owner that made it
/// frees it (runtime.gc.releaseOwned) and fails its step. A child the owner
/// keeps with no edge would be freed by the first collection after any wrap
/// of it: the caller never keeps a pointer to a child whose edge failed. An
/// owner whose realm has no engine realm left draws nothing and succeeds.
pub inline fn traceChildChecked(owner: *Instance, child: *Instance, slot: TracedSlot) Error!void {
    slot.expectAdmits(owner, child);
    return impl.traceChildChecked(owner, child, slot);
}

/// `a` keeps `b` in `to_b` and `b` keeps `a` in `to_a`: a stream and its
/// controller, a stream and its reader. `traceChildChecked` both ways, with
/// each object's wrapper made first if script has not seen it, so neither edge
/// waits for one. They are kept whole while anything reaches either, and
/// collected together otherwise.
///
/// `b` may be the object of a [SameObject] attribute of `a`'s
/// (`TracedSlot.same_object` in `to_b`): then the binding finds the pair tied, as
/// after `traceChildChecked`'s own link, and draws nothing at a read.
///
/// Success: both have a wrapper and both edges are drawn. error.OutOfMemory:
/// not both - an object with no wrapper then is its maker's to free
/// (`Instance.releaseIfUnwrapped`), a wrapped one the collector's. Must not run
/// while the collector does.
pub inline fn traceEachOther(a: *Instance, to_b: TracedSlot, b: *Instance, to_a: TracedSlot) Error!void {
    to_b.expectAdmits(a, b);
    to_a.expectAdmits(b, a);
    return impl.traceEachOther(a, to_b, b, to_a);
}

/// DEBT (lane traceerr1): `traceChildChecked` with its failure dropped - an
/// owner that cannot know whether its child is kept. The call sites left are
/// a ratchet, each classified leak-shape in tools/traced_edges_baseline.txt
/// (`zig build lint-traced-edges`); when they reach none this helper goes and
/// the checked operation takes its name.
pub fn traceChild(owner: *Instance, child: *Instance, slot: TracedSlot) void {
    traceChildChecked(owner, child, slot) catch {};
}

/// Which wrappers of its owner `traceChildFromWrappers` drew the edge from.
pub const TracedFrom = enum {
    /// The owner's wrapper in its relevant realm (a Window's: its retained
    /// store) - and each isolated world's wrapper it has.
    relevant_realm,
    /// Only wrappers the owner has in isolated worlds of its realm group: it
    /// has none in its relevant realm yet.
    other_worlds,
    /// None: the owner has no wrapper in any world, or its realm has no
    /// engine realm left. No edge, nothing held.
    none,
};

/// `owner` keeps `child` as `traceChildChecked` does - an edge in `slot`
/// to `child`'s wrapper in its relevant realm, made if script has not seen
/// it - but from EVERY wrapper `owner` has: its relevant realm's and each
/// isolated world's of its realm group (section 4.2a). It NEVER WAITS: an
/// owner wrapped in no world gets no edge and nothing is held (`.none`),
/// where `traceChildChecked` holds the child strongly until the relevant
/// realm wraps the owner (lane isoedge1, queue 124, GitHub #91; [ruling
/// isoedge1-1]).
///
/// ONLY for a child whose owner's cache of it is WEAK - a live collection
/// (dom.same_object_cache.keepCollection), whose cache lets it go when it is
/// freed: a child kept by no edge (`.none`), or by a world's wrapper that
/// dies while the relevant realm's lives, is then freed and made again,
/// never read freed. A child behind a bare pointer needs
/// `traceChildChecked`'s wait.
///
/// Blink's model: every world's wrapper keeps its object - the main world's
/// inline in the ScriptWrappable (`ScriptWrappable::Trace` visits
/// `wrapper_`), each other world's in its DOMDataStore's ephemeron map
/// (`HeapHashMap<WeakMember<const ScriptWrappable>,
/// TraceWrapperV8Reference<v8::Object>> wrapper_map_`: "V8 wrapper will be
/// kept alive as long as ScriptWrappable is";
/// platform/bindings/dom_data_store.h, script_wrappable.cc) - and the node
/// keeps its collections as traced Members (NodeListsNodeData's
/// `Member<NodeList> child_node_list_`, `Member<HTMLCollection> children_`
/// and the atomic_name_caches_ Members; core/dom/node_lists_node_data.h, which
/// is LGPL-2.0-or-later; chromium 0ee8b45cee63). So whichever world's wrapper reaches the
/// owner keeps them, and none waits for a main-world wrapper. Crane hangs
/// the edge on each wrapper instead of on the object.
///
/// `.relevant_realm` when the relevant realm's wrapper got the edge (it
/// lives as long as the owner script holds there); `.other_worlds` when
/// only isolated worlds' wrappers did - a world's wrapper can die while a
/// relevant-realm wrapper made later lives, so a caller that remembers the
/// keep draws it again on its next read. FALLIBLE as `traceChildChecked`:
/// `error.OutOfMemory` when the child's wrapper could not be recorded,
/// before any edge is drawn - then NOTHING changed. Must not run while the
/// collector does. JavaScriptCore and QuickJS: `.none` (no edges, no
/// worlds). With `slot.by_walk` nothing is drawn from the relevant realm's.
pub inline fn traceChildFromWrappers(owner: *Instance, child: *Instance, slot: TracedSlot) Error!TracedFrom {
    slot.expectAdmits(owner, child);
    return impl.traceChildFromWrappers(owner, child, slot);
}

/// End the edge `traceChild` drew from `owner` in `slot` (the member was
/// cleared: Selection's range removed), or the one waiting for `owner`'s
/// wrapper. A no-op when there is none; never makes a wrapper. The teardown
/// of an owner script has seen need not call it - the edge dies with the
/// wrapper. An owner that can be freed unwrapped calls it from its teardown,
/// where it only lets the waiting edge go: an owner the collector frees has
/// no wrapper left by then. Like `traceChild`, it must not run while the
/// collector does - no teardown does (4.12).
pub inline fn forgetTracedChild(owner: *Instance, slot: TracedSlot) void {
    impl.forgetTracedChild(owner, slot);
}

/// `owner` keeps `value` - a JavaScript value it holds for script, such as a
/// FileReader's result, a CustomEvent's detail or a NavigateEvent's info -
/// alive for exactly as long as `owner`'s wrapper: an edge the collector
/// traces, never a root, so a value that reaches back to its owner (a detail
/// that closes over its event, a result kept on the reader's own realm's
/// global) still goes with it once script holds neither. Blink: a
/// `TraceWrapperV8Reference` the owner's `Trace` visits; V8: a private
/// property on `owner`'s wrapper; JavaScriptCore: a property under a private
/// symbol on the owner's JSObject, or a JSManagedValue it owns.
///
/// `slot` names the member, in `traceChild`'s namespace: one value or child
/// per (owner, slot), a new one replacing the old. `tracedValue` reads it
/// back and `forgetTracedChild` ends it. `value` is BORROWED, and may be any
/// value - a platform object is kept as its wrapper in its relevant realm, a
/// primitive as itself. As with `traceChild`: an owner no realm of its group
/// has wrapped yet holds `value` strongly until its wrapper is made (one an
/// isolated world wrapped gets its relevant realm's made); the owner's wrapper
/// must live as long as the owner; it must not be called while the
/// collector runs; it does nothing when `owner`'s realm has no engine realm
/// left. An engine that keeps no traced values does nothing, and its
/// `tracedValue` answers null. OWNED: nothing - the edge dies with `owner`'s
/// wrapper.
///
/// FALLIBLE (lane traceerr1, ruling traceerr1-1), as `traceChildChecked`:
/// `error.OutOfMemory` when a platform object `value` could not be wrapped in
/// its relevant realm, or the value could not wait for `owner`'s wrapper. On
/// error nothing changed: the slot keeps what it kept, and the caller does
/// not report the value as kept (a reader of the slot would find none).
pub inline fn traceValueChecked(owner: *Instance, value: JSValue, slot: TracedSlot) Error!void {
    return impl.traceValueChecked(owner, value, slot);
}

/// The value of script's that `owner`'s wrapper keeps in the place `place`
/// (`TracedSlot.field`), where a direct member of the interface left it in its
/// call (AbortController's abort(), its reason): OWNED. Null when nothing is
/// there, and for an owner with no wrapper.
pub inline fn valueInPlace(owner: *Instance, place: u8) ?Owned {
    return impl.valueInPlace(owner, place);
}

/// Keep `value`, one of script's or an object that has its wrapper, in the
/// place `place` of the wrapper that `owner` has in its relevant realm. The
/// two go together from here, in a young collection too, where a hold that
/// `owner` traces is a root (`keepValueTraced`). False, with nothing kept, for
/// an `owner` or an object that has no wrapper there, for a text of native
/// code's, and in an engine whose wrappers have no places. BORROWED: the place
/// keeps it by itself. Runs no script and makes nothing.
pub inline fn keepValueInPlace(owner: *Instance, place: u8, value: JSValue) bool {
    return impl.keepValueInPlace(owner, place, value);
}

/// What an object keeps of script's for one of its attributes, as a member that
/// the binding answers in the call itself gives it (a direct member, src/
/// webidl/codegen/direct_members.zig).
pub const KeptValue = union(enum) {
    /// The value, BORROWED.
    value: JSValue,
    /// The place of the object's wrapper that has it (`keepValueInPlace`): the
    /// call's receiver is that wrapper.
    in_place: u8,
};

/// DEBT (lane traceerr1): `traceValueChecked` with its failure dropped. The
/// call sites left are a ratchet, each classified leak-shape in
/// tools/traced_edges_baseline.txt (`zig build lint-traced-edges`); when they
/// reach none this helper goes and the checked operation takes its name.
pub fn traceValue(owner: *Instance, value: JSValue, slot: TracedSlot) void {
    traceValueChecked(owner, value, slot) catch {};
}

/// The value `traceValue` keeps in `owner`'s `slot` - the same value, not a
/// copy - as an `Owned` the caller releases (a getter hands it on with
/// `take()`); null when the slot holds none: never set, ended
/// (`forgetTracedChild`), or gone with `owner`'s wrapper. Never makes a
/// wrapper; must not be called while the collector runs.
pub inline fn tracedValue(owner: *Instance, slot: TracedSlot) ?Owned {
    return impl.tracedValue(owner, slot);
}

// Node tracing's opaque root (refcount design 2.2, section 7 step 4). WebKit
// keeps a node's wrapper alive while the node's opaque root - its
// shadow-including root - is reachable (JSNodeOwner::isReachableFromOpaqueRoots,
// JSNodeCustom.cpp): any reachable wrapper of a tree keeps every wrapper of
// it. The host says when a subtree's root changes; the engine keeps the rule.
// The host calls these only for a member that has a wrapper - one field test,
// so a parse or an innerHTML of unwrapped nodes calls nothing.

/// `member` - a node with a wrapper, the root of a subtree just inserted
/// under `parent` (DOM insert, append, move's new parent) - now shares its
/// opaque root with `parent`'s tree: from here on, any reachable wrapper of
/// either keeps the wrappers of both, and `member`'s wrapper keeps its
/// tree's root wrapper - and through it, the tree's node document. An edge,
/// never a root: a tree script holds nothing of still goes whole.
///
/// The host calls it only for an engine whose `wrapper_tracing` is
/// `.emulated`: one with native wrapper tracing (V8 since the redesign's P7)
/// finds a tree's wrappers from its nodes while it marks, and does nothing
/// here. JavaScriptCore's public-API path would keep the edges in a
/// per-realm WeakMap (design 2.5, 5.2); it and QuickJS wrap no node today and
/// do nothing. Never call it while the collector runs; does nothing when
/// `member` has no wrapper.
pub inline fn joinOpaqueRoot(member: *Instance, parent: *Instance) void {
    impl.joinOpaqueRoot(member, parent);
}

/// `member` - a node with a wrapper - left `old_parent`'s tree (DOM remove,
/// move's old parent) and is the root of its own opaque root: `old_parent`'s
/// wrappers no longer keep `member`'s, nor `member`'s theirs; a root keeps
/// its node document. A move is a leave followed by a join. Called only for
/// an `.emulated` engine, as joinOpaqueRoot is: nothing on V8 (native),
/// JavaScriptCore, QuickJS or the test adapter (no node is wrapped there).
/// Never call it while the collector runs; does nothing when `member` has no
/// wrapper.
pub inline fn leaveOpaqueRoot(member: *Instance, old_parent: *Instance) void {
    impl.leaveOpaqueRoot(member, old_parent);
}

/// `owner` - a platform object that holds `member`, a node, for script: a
/// MutationRecord's nodes, a static NodeList's - keeps `member`'s opaque root
/// for as long as `owner`'s wrapper lives: an edge, never a root, in `slot`
/// (`traceChild`'s namespace: a new member replaces the slot's old one, and
/// `forgetTracedChild` ends it). WebKit's non-node visitors do this at
/// marking time (`ChildListRecord::visitNodesInGCThread` ->
/// `addWebCoreOpaqueRoot`, MutationRecord.cpp). It keeps wrapper IDENTITY
/// only - expandos, `===` - never the native node, whose lifetime is its
/// counted holders' (refcount design 2.3-2.4).
///
/// The host calls it for a node `member` only on an `.emulated` engine: with
/// native wrapper tracing (V8 since the redesign's P7) the holder's own trace
/// keeps its nodes (VTable.trace_held_nodes), and V8 empties the slot for a
/// node. A member that is not a node is kept as `traceChild` keeps it, on
/// every engine. Never makes a wrapper. JavaScriptCore, QuickJS and the test
/// adapter keep nothing (no node is wrapped there). Never call it while the
/// collector runs.
pub inline fn keepOpaqueRoot(owner: *Instance, member: *Instance, slot: TracedSlot) void {
    impl.keepOpaqueRoot(owner, member, slot);
}

// Wrapper tracing: the engine's collector asks the host which node wrappers a
// reachable one keeps (the wrapper redesign's P5,
// tmp/redesign/wrapper-redesign-design.md 3.2-3.3 and 4.4). The rule is the
// browsers': a wrapper of a node is kept while any wrapper of its
// host-including tree is (Blink's Node::Trace visits the parent, the
// siblings, the children, the tree scope and the wrapper; WebKit's
// JSNodeOwner::isReachableFromOpaqueRoots), and a node keeps its node
// document's tree. The host computes it when the collector runs - a
// read-only walk, dom.wrapper_tracing, reached through runtime.lifetime's
// `traceTree` hook - and names each wrapper with the two operations below.

/// `keep` true: `instance` - a platform object - is kept for script from now
/// on by something the collector reaches only in a FULL collection's
/// marking: a node below another that keeps values the walk traces from it
/// (refcount step 8: a listener's callback, a registered observer;
/// dom.wrapper_tracing.stay), or a MutationObserver a node's registered observer
/// list holds (DOM 4.3; the walk's engine.traceWrapperOf). Each wrapper it
/// has - in every world it is wrapped in (section 4.2a) - is kept by
/// young-generation collections from here, and is still no root in a full
/// collection, where the walk keeps it or nothing does. Why: an engine that
/// drops in a young collection a wrapper script cannot tell from a fresh
/// one would take the object with it when its wrapper owns it - a
/// MutationObserver script no longer names was freed by a scavenge while
/// the node it observed still listed it (lane worlds2, queue 180, GitHub
/// #112) - or, for a node, leave it unvisited by the walk, whose next full
/// collection would take its listeners while script can still reach the
/// node. Blink needs none of this: its MutationObserver is a traced Member
/// of the node's registration and its listeners die with the cppgc node,
/// whatever their wrappers do. For a node with no wrapper it costs nothing:
/// the engine asks runtime.lifetime's `keepsValues` where it makes a node's
/// wrapper, in any world.
///
/// `keep` false ends it, for an object that is no node, once nothing the
/// walk traces names it any more (a MutationObserver no node lists: after
/// disconnect(), or once its nodes are gone): its wrappers are droppable in
/// a young collection again, as they were made. A keep that outlived its
/// registrations kept every dropped observer through every scavenge until a
/// full collection (perf_bench observers.mutation-construct: 4.3 times its
/// base's peak memory). A node's keep is never ended: its callers pass true
/// only, and false does nothing for a node. On the agent's thread, outside
/// the collector; nothing for an object whose realm has no engine left.
/// Writes nothing on the wrapper. V8: the wrapper's traced reference - a
/// node's slot, any other object's wrapper cache record - becomes a default
/// TracedReference (a root in a scavenge), or droppable again.
/// JavaScriptCore, QuickJS and the test adapter drop no wrapper in a young
/// collection: nothing.
pub inline fn keepWrapperInYoungCollections(instance: *Instance, keep: bool) void {
    impl.keepWrapperInYoungCollections(instance, keep);
}

/// Inside runtime.lifetime's `traceTree` hook only (`tracer` is the one the
/// engine passed it): the engine keeps `slot`'s wrapper, if the slot holds
/// one, as reachable as the wrapper being traced - and the node's wrapper in
/// each isolated world of its relevant realm (section 4.2a), which the slot
/// does not hold: the walk names every node it visits, an empty slot
/// included. Allocates nothing, runs
/// no script, and no other operation may be called while the hook runs.
/// V8: `cppgc::Visitor::Trace` of the slot's TracedReference (Blink's
/// ScriptWrappable::Trace of `wrapper_`); WebKit: `visitor.append` of the
/// weak wrapper. An engine with no wrapper tracing does nothing.
pub inline fn traceNodeWrapper(tracer: *Tracer, slot: *const NodeWrapperSlot) void {
    impl.traceNodeWrapper(tracer, slot);
}

/// The walk's, or a holder anchor's, step for a value its owner holds: the
/// collector keeps `hold`'s value - inside a VTable.trace_held_nodes hook, in
/// the collection's atomic pause, as `traceNodeWrapper` (refcount step 8;
/// Blink's `visitor->Trace(TraceWrapperV8Reference)`). Allocates nothing,
/// runs no script. An engine with no wrapper tracing does nothing (its holds
/// are strong).
pub inline fn traceHeld(tracer: *Tracer, hold: TracedHold) void {
    impl.traceHeld(tracer, hold);
}

/// The same step for a platform object the owner holds for script - a
/// MutationObserver a node's registered observer list names: the collector
/// keeps `instance`'s wrapper in every world (a node's: `traceNodeWrapper`),
/// and with it whatever that wrapper's anchor traces. Blink:
/// `visitor->Trace(Member<MutationObserver>)` from the registration. Inside a
/// trace_held_nodes hook only; read-only. An engine with no wrapper tracing
/// does nothing.
pub inline fn traceWrapperOf(tracer: *Tracer, instance: *Instance) void {
    impl.traceWrapperOf(tracer, instance);
}

/// `instance`, a platform object that is no node, gets its relevant realm's
/// wrapper if it has none - an object that native code makes for script has none
/// yet, one that a constructor made has - and a walk of native objects names
/// that one to the collector (`traceWrapperOf`, inside a trace_held_nodes hook)
/// for as long as script may ask for the object again: a style sheet's rule,
/// which script reads from the sheet. So what is on the wrapper is on it at the
/// next look, whoever wrote it. A full collection keeps the wrapper where the walk comes
/// by, whatever edges the binding draws from it; a young one, which walks
/// nothing, drops it only while script cannot tell it from a new one. The
/// object is its wrapper's from here, and a holder that names it asks before
/// it hands it out again whether the collector took that
/// (instance_lifecycle.isWrapperCollected). On an error it has none, and is
/// the caller's as before.
///
/// Blink: a rule's object is a traced Member of its sheet's
/// (CSSStyleSheet::child_rule_cssom_wrappers_), and its wrapper a droppable
/// reference of it. V8: the record's traced reference, from the start - a new
/// object's is a handle that V8 asks nothing of and no walk can trace
/// (young_objects.zig). JavaScriptCore, QuickJS and the test adapter drop no
/// wrapper in a young collection, and none of their walks is there yet.
pub inline fn wrapForWalk(instance: *Instance) Error!void {
    return impl.wrapForWalk(instance);
}

/// Inside runtime.lifetime's `traceTree` hook - and its `dyingWith` hook,
/// at the end of the same collection's marking, with the same set: a root
/// the walk kept answers false there, and each tree of the dead is taken
/// once - only: true the first time `key` (a tree's root) is offered in
/// this collection's marking, false after - the walk's dedupe, so a tree is
/// walked once per collection however many of its wrappers the collector
/// reaches. The set is the engine's and lives for the marking's length,
/// the dying hook's call included. WebKit: `addOpaqueRoot` /
/// `containsOpaqueRoot`. An engine with no wrapper tracing answers true.
pub inline fn traceVisitOnce(tracer: *Tracer, key: *const anyopaque) bool {
    return impl.traceVisitOnce(tracer, key);
}

// ============================================================================
// 4.13 Diagnostics tier (tools only; never spec code)
// ============================================================================

pub inline fn heapStatistics(agent: *Agent) HeapStatistics {
    comptime gate(.heap_statistics, "heapStatistics");
    return impl.heapStatistics(agent);
}

/// Write a heap snapshot of `agent` to `path`; whether it was written.
pub inline fn writeHeapSnapshot(agent: *Agent, path: [:0]const u8) bool {
    comptime gate(.heap_snapshots, "writeHeapSnapshot");
    return impl.writeHeapSnapshot(agent, path);
}

/// The adapter's own counters, allocated with `allocator`.
pub inline fn diagnosticCounters(allocator: std.mem.Allocator) Error![]Counter {
    comptime gate(.diagnostic_counters, "diagnosticCounters");
    return impl.diagnosticCounters(allocator);
}

// ============================================================================
// 4.14 Languages
// ============================================================================

/// What knows the words of the languages that `words_of_languages` names: tables that an engine
/// has for script (ECMA-402 Intl.Segmenter), and a page's lines need. No script and no realm is in
/// it; one thread at a time asks one.
pub const LanguageWords = opaque {};

/// OWNED: `closeLanguageWords`. Null without memory, or data.
pub inline fn openLanguageWords() ?*LanguageWords {
    comptime gate(.words_of_languages, "openLanguageWords");
    return impl.openLanguageWords();
}

pub inline fn closeLanguageWords(words: *LanguageWords) void {
    comptime gate(.words_of_languages, "closeLanguageWords");
    impl.closeLanguageWords(words);
}

/// Where a line may end in `text`, letters of one of these scripts without a space: where a word
/// begins that another is right before (UAX #14, LB1, class SA). In bytes of `text`, which is
/// UTF-8, going up, neither 0 nor its length: as many as `out` has room for are written there, and
/// the count is that of all. Null where the engine has no words of its language.
pub inline fn wordsIn(words: *LanguageWords, text: []const u8, out: []u32) ?u32 {
    comptime gate(.words_of_languages, "wordsIn");
    return impl.wordsIn(words, text, out);
}

// ============================================================================
// Helpers over the operations (not operations: an adapter provides nothing
// for them)
// ============================================================================

/// A dictionary member of type boolean, as WebIDL 3.2.18 reads one: Get(O,
/// P), then - when it is not undefined - ToBoolean. Null when the member is
/// not present. What a getter throws is pending (ExceptionPending); an
/// `object` that is not an Object is a TypeError.
pub fn getPropertyBoolean(realm: Context, object: JSValue, property: []const u8) Error!?bool {
    const member = try getProperty(realm, object, property);
    defer member.release();
    if (typeOf(realm, member.value) == .undefined) return null;
    return toBoolean(realm, member.value);
}

/// A dictionary member of an interface type, as WebIDL 3.2.18 reads one:
/// null when not present (undefined); the platform object otherwise, or a
/// TypeError when it is not one (null included). BORROWED: the object lives
/// as long as its wrapper, which `object` keeps.
pub fn getPropertyPlatformObject(realm: Context, object: JSValue, property: []const u8) Error!?*Instance {
    const member = try getProperty(realm, object, property);
    defer member.release();
    if (typeOf(realm, member.value) == .undefined) return null;
    return convertToPlatformObject(realm, member.value) orelse error.TypeError;
}

// ============================================================================
// The contract, checked
// ============================================================================

comptime {
    @setEvalBranchQuota(100_000);
    const protocol = @This();
    for (@typeInfo(protocol).@"struct".decl_names) |decl_name| {
        const expected = switch (@typeInfo(@TypeOf(@field(protocol, decl_name)))) {
            .@"fn" => |f| f,
            else => continue,
        };
        // Every public inline function is an operation.
        if (expected.attrs.@"callconv" != .@"inline") continue;
        conforms(decl_name, expected);
        // In a test build, compile the adapter's function whole: a stub
        // nothing calls still has to type-check. Not an adapter with an
        // engine behind it: compiling every operation whole links the
        // engine, and a test of engine-neutral code that reaches the facade
        // (an impl's Zig state) links none. That adapter's own tests compile
        // it whole (tests/v8, "every protocol operation's V8 function
        // compiles").
        if (@import("builtin").is_test and !impl.links_engine and !expected.is_generic) _ = &@field(impl, decl_name);
    }
}

// NodeWrapperSlot's contract, checked as the operations are: the adapter's
// type has `.empty` of its own type and the host's `isEmpty`.
comptime {
    const adapter = name ++ " engine adapter (engine_impl.protocol)";
    const Slot = impl.NodeWrapperSlot;
    if (!@hasDecl(Slot, "empty") or @TypeOf(Slot.empty) != Slot)
        @compileError(adapter ++ ": NodeWrapperSlot lacks `pub const empty: NodeWrapperSlot`");
    if (!@hasDecl(Slot, "isEmpty") or @TypeOf(Slot.isEmpty) != fn (*const Slot) bool)
        @compileError(adapter ++ ": NodeWrapperSlot lacks `pub fn isEmpty(*const NodeWrapperSlot) bool`");
}

/// The adapter declares `operation` with exactly the protocol's parameter and
/// return types.
fn conforms(comptime operation: []const u8, comptime expected: std.builtin.Type.Fn) void {
    const adapter = name ++ " engine adapter (engine_impl.protocol)";
    if (!@hasDecl(impl, operation)) @compileError(adapter ++ " lacks protocol operation `" ++ operation ++ "`");
    const Actual = @TypeOf(@field(impl, operation));
    const actual = switch (@typeInfo(Actual)) {
        .@"fn" => |f| f,
        else => @compileError(adapter ++ ": `" ++ operation ++ "` is not a function"),
    };
    var same = actual.is_generic == expected.is_generic and
        actual.param_types.len == expected.param_types.len and
        (expected.is_generic or actual.return_type == expected.return_type);
    if (same) {
        for (actual.param_types, expected.param_types) |a, e| {
            if (a != e) same = false;
        }
    }
    if (!same) @compileError(adapter ++ ": `" ++ operation ++ "` is " ++ @typeName(Actual) ++
        "; the protocol's signature is " ++ signature(expected));
}

fn signature(comptime f: std.builtin.Type.Fn) []const u8 {
    var text: []const u8 = "fn (";
    for (f.param_types, 0..) |p, i| text = text ++ (if (i == 0) "" else ", ") ++ (if (p) |t| @typeName(t) else "anytype/comptime");
    return text ++ ") " ++ (if (f.return_type) |r| @typeName(r) else "<generic>");
}
