//! The engine protocol's callback invocations (design section 4.4), as V8
//! implements them: WebIDL "invoke a callback function" (3.12) and "call a
//! user object's operation" (3.11), each returning ECMAScript's Completion
//! Record under the caller's exception behavior.
//!
//! The call runs in the callback's associated realm - "prepare to run script"
//! enters its context - and "clean up after running script" step 3, the
//! microtask checkpoint when the call was the outermost script, is the
//! host's own (`cleanUpAfterCallbackCall`), as it is for a script
//! (protocol_scripts.cleanUpAfterRunningScript): it runs as the call
//! returns, before the completion is reported, in WebIDL's order. V8's own
//! (kAuto, as the outermost call returns) is held off for these calls
//! (v8_Function_CallCatchingWithSite and its siblings): V8 skips it when
//! execution termination ended the call, and runs it, ahead of anything the
//! host could do, with a termination still pending.
//!
//! "Prepare to run a callback" pushes the callback's context - the
//! incumbent realm recorded when the value was converted - onto the backup
//! incumbent settings object stack: V8's Context::BackupIncumbentScope, held
//! on the C++ stack around the body of the invocation (Blink's
//! CallbackInvokeHelper does the same), so Isolate::GetIncumbentContext
//! answers it for a callback with no script frame of its own (a built-in
//! function); a script function is its own incumbent, as HTML says.
//!
//! The caller supplies the declared return type when it is not `any`.
//! Its conversion runs before either callback scope ends (step 13), as in
//! Blink's CallbackInvokeHelper. Promise return types are not supported here.

const std = @import("std");
const invariant = @import("invariant");
const engine = @import("engine");
const runtime = @import("runtime");
const dom = @import("dom");
const builtin = @import("builtin");

const ffi = @import("ffi.zig");
const js_scope = @import("js_scope.zig");
const realm_entry = @import("realm_entry.zig");
const context_manager = @import("context_manager.zig");
const support = @import("protocol_support.zig");
const protocol_realms = @import("protocol_realms.zig");
const protocol_worlds = @import("protocol_worlds.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const protocol_agents = @import("protocol_agents.zig");
const protocol_scripts = @import("protocol_scripts.zig");
const isolate_templates = @import("isolate_templates.zig");
const string_caches = @import("string_caches.zig");
const conv = @import("conversions.zig");
const interface = @import("interface.zig");

const Context = engine.Context;
const JSValue = engine.JSValue;
const Error = engine.Error;
const Completion = engine.Completion;

/// The most arguments a callback is called with here.
const max_arguments = 32;

/// The completion that is WebIDL's "the unique undefined IDL value".
const normal_undefined: Completion = .{ .normal = .{ .value = JSValue.jsUndefined } };

/// Where a callback runs: its associated realm's context, entered
/// ("prepare to run script" with the relevant settings object), and the
/// runtime realm the context manager hosts for it, when it hosts one.
const CallbackRealm = struct {
    scope: js_scope.JsScope,
    context: *ffi.Context,
    realm: ?Context,

    /// The associated realm of `object`: its creation context. A context V8
    /// cannot name (a revoked proxy's) is `fallback`'s.
    fn enter(object: *ffi.Value, fallback: support.Entered) Error!CallbackRealm {
        const context = ffi.v8_Object_GetCreationContext(@ptrCast(object)) orelse
            (ffi.v8_Isolate_GetCurrentContext(fallback.isolate) orelse return error.OperationFailed);
        const scope = js_scope.JsScope.initFromV8Context(context) orelse {
            ffi.v8_Context_Dispose(context);
            return error.OperationFailed;
        };
        return .{ .scope = scope, .context = context, .realm = support.associatedRealm(object) };
    }

    /// Why the callback is not run, or null when it is - nothing is called,
    /// thrown or reported either way:
    /// - ScriptAborted: its agent is killed (`engine.killAgent`, or its
    ///   script reached its memory limit: memory_limit.zig, GH #418), and
    ///   "every later entry into the agent's script fails as an aborted one
    ///   does" - the host's abort, not a failure (engine.Error.ScriptAborted;
    ///   GitHub #612);
    /// - ScriptAborted too: a client has switched the scripts of its tab off;
    /// - OperationFailed: its realm's Document is not fully active
    ///   (`runnable`).
    fn refusal(self: CallbackRealm) ?Error {
        const isolate = self.scope.isolate;
        if (protocol_agents.memoryLimitExceeded(isolate)) return terminated(isolate);
        if (!self.runnable()) return refused(isolate, whyNot(self.realm.?));
        return null;
    }

    /// `why`, for the callback that is not run for it: the agent counts one that
    /// the host keeps from running, not one of a document that is gone.
    fn refused(isolate: *ffi.Isolate, why: Error) Error {
        return if (why == error.ScriptAborted) terminated(isolate) else why;
    }

    /// Why `realm`, which is not `runnable`, is not.
    noinline fn whyNot(realm: Context) Error {
        return if (scriptsOff(realm)) error.ScriptAborted else error.OperationFailed;
    }

    /// A client has switched the page's scripts off (HTML "check if we can run
    /// script" step 2; Emulation.setScriptExecutionDisabled): the callbacks of
    /// its isolated worlds go on, which are the client's own.
    fn scriptsOff(realm: Context) bool {
        return realm.world == engine.main_world and runtime.TabScope.scriptingDisabled(realm);
    }

    /// Whether the callback may run: not when a client has switched the scripts of
    /// its tab off, nor when its associated realm's global
    /// is a Window whose associated Document is not fully active - a frame
    /// realm `destroyWindowRealm` detached, because a navigation replaced its
    /// document or its navigable was destroyed (protocol_realms.isDetached:
    /// its tasks no longer run either, HTML "destroy a document" step 7).
    ///
    /// DOM inner invoke step 8 skips such a listener; the browsers refuse
    /// every such callback, which is what this is: Blink
    /// (IsCallbackFunctionRunnable - the callback's relevant ExecutionContext
    /// is destroyed - and JSBasedEventListener::Invoke's ContextIsValid) and
    /// Gecko (CallbackObject::CallSetup: "Refusing to execute function from
    /// window whose document is no longer active"). wpt.fyi stable:
    /// html/semantics/scripting-1/the-script-element/execution-timing/083.html
    /// passes in Chrome 155, Firefox 157 and Safari 27. A worker's realm, or
    /// a realm the context manager does not host, is always runnable here.
    ///
    /// Nor when the Window's associated Document has been destroyed but its
    /// realm is not detached yet: "destroy a child navigable" destroys the
    /// frame's document at once (step 5) and ends its realm at a task of
    /// its own (dom.navigables.queueRemovedFrameRealmEnd), and in between a
    /// callback of the frame - a NodeFilter its script made for a parent
    /// document's iterator - must not run. Blink's IsCallbackFunctionRunnable
    /// refuses it the same way: the frame's ExecutionContext is destroyed
    /// (IsContextDestroyed) as the frame detaches. HTML "prepare to run
    /// script" with a Window whose Document is not fully active; WebIDL "call
    /// a user object's operation" step 7. dom/traversal/TreeWalker-acceptNode-
    /// filter-cross-realm-null-browsing-context.html: Chrome 155 and Firefox
    /// 158 pass, Safari 27 fails. Only a document that can never be fully
    /// active again (dom.document_activity `.gone`) is refused: a page the
    /// back/forward cache keeps (`.inactive`) is the cached-realm lesson's,
    /// for its phase C.
    fn runnable(self: CallbackRealm) bool {
        return realmRunnable(self.realm orelse return true);
    }

    /// `runnable` for `realm` (`invokeDirect`'s refusal too): one compare
    /// while the realm's Browser's activity epoch stands where it was found
    /// (runtime.ActivityMemo.callbacks_run; lane evt657 round 4, GitHub
    /// #657: finding it looked the realm up in its agent's and, for a
    /// frame's, walked the Browser's navigables, on every callback). Only
    /// "it may run" is kept. The epoch moves with a realm's parent and its
    /// detached record (protocol_realms.activityChanged) and with its
    /// document's activity. In line, as every step of a callback's call is
    /// that nothing usually stops in (docs/lessons/architecture-the-compiler-
    /// takes-a-call-behind-ten-early-returns-for-a-cold-one.md).
    inline fn realmRunnable(realm: Context) bool {
        const scope = realm.browser_scope orelse return findRunnable(realm);
        const epoch = scope.activityEpoch();
        if (realm.activity.epoch == epoch and realm.activity.callbacks_run) {
            if (comptime builtin.mode == .debug) {
                invariant.assert(findRunnable(realm), @src());
                if (protocol_agents.fastRecordOf(@ptrCast(@alignCast(realm.agent orelse return true)))) |record| record.read_path_counts.callback_runnable_kept += 1;
            }
            return true;
        }
        return findRunnableAt(realm, epoch);
    }

    /// `realmRunnable`, found where `epoch` stands, and kept for it.
    noinline fn findRunnableAt(realm: Context, epoch: u64) bool {
        if (!findRunnable(realm)) return false;
        realm.activity.at(epoch).callbacks_run = true;
        return true;
    }

    /// `realmRunnable`, found.
    fn findRunnable(realm: Context) bool {
        if (scriptsOff(realm)) return false;
        switch (protocol_realms.frameRunState(realm)) {
            .detached => return false,
            // Only a frame's realm stays attached after its document is
            // destroyed (its end is a task of its own); a top-level page's
            // realm ends or detaches with its document. (The activity check
            // walks the Browser's navigables: keep it off every top-level
            // callback.)
            .other => return true,
            .attached_frame => {},
        }
        // A realm no Browser made (WindowRealmOptions.browser_scope unset:
        // the engine's own tests) has no document state to consult - its
        // Window belongs to no navigable. (Not browserScope(), which falls
        // back to the process's standalone scope.)
        if (realm.browser_scope == null) return true;
        const record = realm.getRealm() orelse return true;
        const global: *engine.Instance = @ptrCast(@alignCast(record.global_object orelse return true));
        if (global.stateAs(@import("interfaces").Window.State) == null) return true;
        return @import("dom").document_activity.activity(global, runtime.SlabAllocator.generationOf(global)) != .gone;
    }

    /// Whether the callback's arguments are checked across worlds
    /// (`Arguments.across_worlds`): its realm's Browser made an isolated
    /// world. Two loads, no lookup - the fast path for every other Browser.
    fn acrossWorlds(self: CallbackRealm) bool {
        const realm = self.realm orelse return false;
        return protocol_worlds.realmMayHaveWorlds(realm);
    }

    /// Long Animation Frames 4.1 - "record timing info for user callback"
    /// given `function` (BORROWED: about to run) and relevant settings, the
    /// realm's (HostHooks.recordTimingInfoForUserCallback). After
    /// `refusal`: a callback that does not run records nothing.
    fn recordUserCallback(self: CallbackRealm, isolate: *ffi.Isolate, identifier: []const u8, function: *ffi.Value) void {
        protocol_agents.recordTimingInfoForUserCallback(isolate, self.realm, identifier, function);
    }

    /// "Clean up after running script".
    fn leave(self: CallbackRealm) void {
        self.scope.deinit();
        ffi.v8_Context_Dispose(self.context);
    }
};

/// WebIDL "convert a Web IDL arguments list to a JavaScript arguments list":
/// each argument converted in the callback's realm - a platform object to its
/// wrapper in its own relevant realm. `values` owns what was made for the
/// call.
///
/// A platform object handed over here outlives the call: its wrapper's
/// Global goes to the agent's call roots when the call is over (`release`,
/// dom_algorithm.keepHandedOff; lane wedge1, GitHub #604, [ruling
/// wedge1-2]), and stays until the frame below the callback returns - the
/// native algorithm that passed it goes on holding it. A sequence argument's
/// elements are the new Array's, which no native frame holds.
fn ArgumentsWith(comptime capacity: usize) type {
    return struct {
        const Self = @This();

        values: [capacity]realm_entry.EngineValue = undefined,
        pointers: [capacity]*ffi.Value = undefined,
        count: usize = 0,
        /// The isolate the arguments were converted in, once one was.
        isolate: ?*ffi.Isolate = null,
        /// The platform objects among the arguments, each with its index in
        /// `values` (`noteHanded`).
        handed: [capacity]Handed = undefined,
        handed_count: usize = 0,
        /// The callback's realm is of a Browser that made an isolated world
        /// (`CallbackRealm.acrossWorlds`): an object argument of another world is converted
        /// into the callback's (protocol_worlds.acrossWorlds) - an event's
        /// detail a world's script stored, handed to a page listener. Off - the
        /// fast path, every Browser with no world - nothing is compared.
        across_worlds: bool = false,
        /// The caller keeps the main-world wrapper of every platform object
        /// among the arguments (engine.CallbackInterface.arguments_rooted),
        /// for a callback of the main world: a wrapper made here is the call's
        /// own until it returns, and the call roots - which may keep another
        /// world's - are neither asked nor given one.
        rooted: bool = false,

        fn convert(self: *Self, isolate: *ffi.Isolate, context: *ffi.Context, args: []const JSValue) Error!void {
            if (args.len > capacity) return error.OperationFailed;
            // 4. While i < args's size: append the converted value.
            for (args) |arg| {
                self.values[self.count] = switch (arg) {
                    .instance => |instance| converted: {
                        if (self.keptHandOff(isolate, instance)) |kept| break :converted .{ .ptr = kept, .made = false };
                        const wrapper = try support.relevantWrapper(isolate, instance);
                        self.noteHanded(isolate, instance);
                        break :converted .{ .ptr = wrapper, .made = true };
                    },
                    else => converted: {
                        const value = realm_entry.EngineValue.of(isolate, context, arg) catch |err| return support.protocolError(err);
                        // A held value of another world than the callback's:
                        // its value in the callback's world, never the other
                        // world's object. One branch when no world exists.
                        if (self.across_worlds and arg == .handle) {
                            // A platform object whose wrapper in the callback's
                            // world could not be recorded fails the call, never
                            // hands it null (lane traceerr1, ruling traceerr1-4).
                            const across = protocol_worlds.acrossWorlds(isolate, value.ptr, context) catch |err| {
                                value.release();
                                return err;
                            };
                            if (across) |converted_across| {
                                value.release();
                                break :converted .{ .ptr = converted_across, .made = true };
                            }
                        }
                        break :converted value;
                    },
                };
                self.pointers[self.count] = self.values[self.count].ptr;
                self.count += 1;
            }
        }

        fn slice(self: *const Self) []const *ffi.Value {
            return self.pointers[0..self.count];
        }

        /// The next argument is one the call makes itself (`SequenceArguments`):
        /// its place, which the call does not read.
        fn leaveToCall(self: *Self) void {
            self.values[self.count] = .{ .ptr = undefined, .made = false };
            self.count += 1;
        }

        /// The Global the call roots already keep of `instance`'s wrapper, for
        /// an argument converted in the main world: the call passes it, BORROWED
        /// (dom_algorithm.handedOffHandle). Null across worlds, where the
        /// callback's world's wrapper is another object.
        fn keptHandOff(self: *const Self, isolate: *ffi.Isolate, instance: *runtime.Instance) ?*ffi.Value {
            if (self.across_worlds) return null;
            return dom_algorithm.handedOffHandle(isolate, instance);
        }

        /// The argument about to be appended at `count` is `instance`'s wrapper.
        fn noteHanded(self: *Self, isolate: *ffi.Isolate, instance: *runtime.Instance) void {
            self.isolate = isolate;
            self.handed[self.handed_count] = .{ .instance = instance, .index = self.count };
            self.handed_count += 1;
        }

        /// The call is over: each platform object's wrapper Global goes to the
        /// call roots (dom_algorithm.keepHandedOff), the rest is released.
        fn release(self: *Self) void {
            // A call with no argument (queueMicrotask's) keeps nothing.
            if (comptime capacity == 0) return;
            if (self.isolate) |isolate| for (self.handed[0..self.handed_count]) |handed| {
                const value = &self.values[handed.index];
                // The wrapper's Global, or - an instance with no interface to
                // wrap it with - an undefined's, which keeps nothing: no V8 call
                // to tell them apart on a listener call's path.
                if (!value.made) continue;
                value.made = false;
                dom_algorithm.keepHandedOff(isolate, handed.instance, value.ptr);
            };
            for (self.values[0..self.count]) |value| value.release();
        }

        /// Take each platform object of `args` as the main-world wrapper it
        /// has, BORROWED (`support.lentWrapper`: good until something
        /// allocates on V8's heap). False, with nothing taken, when one has
        /// none.
        fn lend(self: *Self, args: anytype) bool {
            const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
            inline for (names, 0..) |name, i| {
                const wrapper = support.lentWrapper(@field(args, name)) orelse return false;
                self.values[i] = .{ .ptr = wrapper, .made = false };
                self.pointers[i] = wrapper;
            }
            self.count = names.len;
            return true;
        }

        const Handed = struct { instance: *runtime.Instance, index: usize };

        /// WebIDL "convert a Web IDL arguments list to a JavaScript arguments list"
        /// for typed IDL arguments: a tuple of typed values (with `webidl.Opt(T)`
        /// trailing-missing truncation and middle-missing -> `undefined`, plus an
        /// optional trailing `[]const JSValue` variadic tail) or a `[]const JSValue`
        /// slice directly.
        fn convertTuple(self: *Self, isolate: *ffi.Isolate, context: *ffi.Context, args: anytype) Error!void {
            const Args = @TypeOf(args);
            if (comptime Args == []const JSValue) return self.convert(isolate, context, args);
            const info = @typeInfo(Args);
            if (comptime info != .@"struct") {
                @compileError("callback args must be a tuple of WebIDL values or []const JSValue, got " ++ @typeName(Args));
            }
            const field_names = info.@"struct".field_names;
            const field_types = info.@"struct".field_types;
            if (comptime field_names.len == 0) return;

            // WebIDL 3.11 / 3.12: compute the last present argument so trailing
            // "missing" (`webidl.Opt.notPassed()`) items are truncated while middle
            // missing items become `undefined`.
            var present: [field_names.len]bool = undefined;
            inline for (field_names, field_types, 0..) |field_name, FieldType, i| {
                const val = @field(args, field_name);
                if (comptime isWebIdlOpt(FieldType)) {
                    present[i] = val.wasPassed();
                } else if (comptime FieldType == []const JSValue and i == field_names.len - 1) {
                    present[i] = val.len > 0;
                } else {
                    present[i] = true;
                }
            }
            var last_present: usize = 0;
            for (present, 0..) |p, i| {
                if (p) last_present = i + 1;
            }

            inline for (field_names, field_types, 0..) |field_name, FieldType, i| {
                if (i < last_present) {
                    const val = @field(args, field_name);
                    if (comptime isWebIdlOpt(FieldType)) {
                        if (!val.wasPassed()) {
                            if (self.count >= capacity) return error.OperationFailed;
                            const undef = ffi.v8_Undefined(isolate) orelse return error.OperationFailed;
                            self.values[self.count] = .{ .ptr = undef, .made = true };
                            self.pointers[self.count] = undef;
                            self.count += 1;
                        } else {
                            try self.appendTyped(isolate, context, val.getValue());
                        }
                    } else if (comptime FieldType == []const JSValue and i == field_names.len - 1) {
                        try self.convert(isolate, context, val);
                    } else {
                        try self.appendTyped(isolate, context, val);
                    }
                }
            }
        }

        fn appendTyped(self: *Self, isolate: *ffi.Isolate, context: *ffi.Context, val: anytype) Error!void {
            const T = @TypeOf(val);
            if (comptime T == JSValue) return self.convert(isolate, context, &.{val});
            if (self.count >= capacity) return error.OperationFailed;
            if (comptime T == *runtime.Instance) {
                if (self.rooted) {
                    const wrapper = try support.relevantWrapperIn(isolate, val, engine.main_world);
                    self.values[self.count] = .{ .ptr = wrapper, .made = true };
                    self.pointers[self.count] = wrapper;
                    self.count += 1;
                    return;
                }
                if (self.keptHandOff(isolate, val)) |kept| {
                    self.values[self.count] = .{ .ptr = kept, .made = false };
                    self.pointers[self.count] = kept;
                    self.count += 1;
                    return;
                }
                const wrapper = try support.relevantWrapper(isolate, val);
                self.noteHanded(isolate, val);
                self.values[self.count] = .{ .ptr = wrapper, .made = true };
                self.pointers[self.count] = wrapper;
                self.count += 1;
                return;
            }
            if (comptime T == ?*runtime.Instance) {
                var made = true;
                const ptr = if (val) |inst| wrapped: {
                    if (self.keptHandOff(isolate, inst)) |kept| {
                        made = false;
                        break :wrapped kept;
                    }
                    const wrapper = try support.relevantWrapper(isolate, inst);
                    self.noteHanded(isolate, inst);
                    break :wrapped wrapper;
                } else ffi.v8_Null(isolate) orelse return error.OperationFailed;
                self.values[self.count] = .{ .ptr = ptr, .made = made };
                self.pointers[self.count] = ptr;
                self.count += 1;
                return;
            }
            // A union of interface types is the platform object it holds
            // (WebIDL 3.2.25): converted as one.
            if (comptime isPlatformObjectUnion(T)) switch (val) {
                inline else => |instance| return self.appendTyped(isolate, context, instance),
            };
            if (comptime T == []const *runtime.Instance) {
                const array = try sequenceOfPlatformObjects(isolate, context, val);
                self.values[self.count] = .{ .ptr = array, .made = true };
                self.pointers[self.count] = array;
                self.count += 1;
                return;
            }

            // Normalize string literals (`*const [N:0]u8` / `*const [N]u8`) and
            // comptime numeric literals for ergonomic typed calls.
            const NormT = comptime normalizedArgType(T);
            const norm_val: NormT = val;
            const converted = conv.toV8Value(NormT, isolate, context, norm_val) catch |err| return conversionErrorToProtocol(err);
            const owned_v8 = conv.memberValueIsOwned(NormT, norm_val);
            if (self.across_worlds) {
                // As `convert`'s (lane traceerr1).
                const across_or_null = conv.memberAcrossWorlds(NormT, norm_val, isolate, context, converted) catch |err| {
                    if (owned_v8) ffi.v8_Global_Dispose(converted);
                    return err;
                };
                if (across_or_null) |across| {
                    if (owned_v8) ffi.v8_Global_Dispose(converted);
                    self.values[self.count] = .{ .ptr = across, .made = true };
                    self.pointers[self.count] = across;
                    self.count += 1;
                    return;
                }
            }
            self.values[self.count] = .{ .ptr = converted, .made = owned_v8 };
            self.pointers[self.count] = converted;
            self.count += 1;
        }
    };
}

const Arguments = ArgumentsWith(max_arguments);

/// The one call's arguments (`invokeDirect`): exactly as many as the typed
/// tuple has fields (`directArgs`: each converts to one value), so the struct
/// a call declares is small - ReleaseSafe fills an undefined array with 0xaa
/// on every declaration: three 32-entry arrays were a 1,280-byte fill per
/// listener call, and three 8-entry ones still 320 bytes (lane evt657 round
/// 3); a listener's one argument is 40.
///
/// A slice of values, a timer's `any...`: the handles the caller keeps, passed
/// BORROWED (`directValues` said they all are handles). A sequence of platform
/// objects among them, an observer's records: `SequenceArguments`.
fn DirectArguments(comptime Args: type) type {
    if (Args == []const JSValue) return struct {
        const Self = @This();

        pointers: [max_direct_arguments]*ffi.Value = undefined,
        count: usize = 0,

        fn convertTuple(self: *Self, _: *ffi.Isolate, _: *ffi.Context, args: []const JSValue) Error!void {
            for (args) |value| {
                self.pointers[self.count] = support.handleOf(value) orelse return error.OperationFailed;
                self.count += 1;
            }
        }

        fn slice(self: *const Self) []const *ffi.Value {
            return self.pointers[0..self.count];
        }

        fn release(_: *Self) void {}
    };
    return if (sequenceAt(Args)) |at| SequenceArguments(Args, at) else ArgumentsWith(@typeInfo(Args).@"struct".field_types.len);
}

/// Which of `Args`, the tuple or the slice of values the one call takes, is a
/// sequence of platform objects; null for none, and for more than one
/// (`appendTyped` makes each its Array before the call).
fn sequenceAt(comptime Args: type) ?usize {
    if (Args == []const JSValue) return null;
    var found: ?usize = null;
    for (@typeInfo(Args).@"struct".field_types, 0..) |T, i| if (T == []const *runtime.Instance) {
        if (found != null) return null;
        found = i;
    };
    return found;
}

/// The arguments of a call that hands a callback a sequence of platform
/// objects - an observer's records or entries, and the observer: the wrappers
/// of the sequence's objects, of which the call makes the Array itself, in the
/// callback's realm it has entered (ffi.CallbackCall.sequence_at; WebIDL
/// 3.2.27, and what a wrap that fails does: `sequenceOfPlatformObjects`).
fn SequenceArguments(comptime Args: type, comptime at: usize) type {
    const names = @typeInfo(Args).@"struct".field_names;
    return struct {
        const Self = @This();

        others: ArgumentsWith(names.len) = .{},
        /// Each wrapper's Global, OWNED, until the call takes them.
        wrappers: []*ffi.Value = &.{},
        made: usize = 0,
        /// One change at a time is what an observer hears most.
        few: [4]*ffi.Value = undefined,
        /// Whose memory `wrappers` is past `few`.
        allocator: ?std.mem.Allocator = null,

        fn convertTuple(self: *Self, isolate: *ffi.Isolate, context: *ffi.Context, args: Args) Error!void {
            inline for (names, 0..) |name, i| {
                if (i == at) {
                    try self.wrap(isolate, @field(args, name));
                    self.others.leaveToCall();
                } else try self.others.appendTyped(isolate, context, @field(args, name));
            }
        }

        fn wrap(self: *Self, isolate: *ffi.Isolate, instances: []const *runtime.Instance) Error!void {
            if (instances.len <= self.few.len) {
                self.wrappers = self.few[0..instances.len];
            } else {
                self.allocator = instances[0].ctx.allocator;
                self.wrappers = self.allocator.?.alloc(*ffi.Value, instances.len) catch return error.OutOfMemory;
            }
            for (instances, self.wrappers) |instance, *wrapper| {
                wrapper.* = try support.relevantWrapper(isolate, instance);
                self.made += 1;
            }
        }

        fn slice(self: *const Self) []const *ffi.Value {
            return self.others.slice();
        }

        /// Give the sequence to `call`.
        fn give(self: *const Self, call: *ffi.CallbackCall) void {
            call.sequence_at = at;
            call.sequence_len = @intCast(self.wrappers.len);
            call.sequence = self.wrappers.ptr;
        }

        /// The call has ended: it took the wrappers, or ended before its
        /// arguments.
        fn took(self: *Self, call: *const ffi.CallbackCall) void {
            if (call.sequence_len == 0) self.made = 0;
        }

        fn release(self: *Self) void {
            for (self.wrappers[0..self.made]) |wrapper| ffi.v8_Global_Dispose(wrapper);
            if (self.allocator) |allocator| allocator.free(self.wrappers);
            self.others.release();
        }
    };
}

/// A generated invoker's Args as `invokeDirect` takes them: the slice itself
/// where a callback's only argument is its `any...` (a timer's handler).
fn directTuple(args: anytype) DirectTuple(@TypeOf(args)) {
    if (comptime DirectTuple(@TypeOf(args)) == @TypeOf(args)) return args;
    return @field(args, @typeInfo(@TypeOf(args)).@"struct".field_names[0]);
}

fn DirectTuple(comptime Args: type) type {
    const info = @typeInfo(Args);
    if (info != .@"struct") return Args;
    const types = info.@"struct".field_types;
    return if (types.len == 1 and types[0] == []const JSValue) types[0] else Args;
}

/// v8_Callback_Call reads the arguments into as many locals.
const max_direct_arguments = 8;

/// Whether the one call can pass `values` as they are: handles, and no more
/// than it has room for. A number or a string would be made in the callback's
/// realm, which the generic path enters for it.
fn directValues(values: []const JSValue) bool {
    if (values.len > max_direct_arguments) return false;
    for (values) |value| if (support.handleOf(value) == null) return false;
    return true;
}

/// WebIDL 3.2.27 for a typed `sequence<T>` argument whose T is an interface
/// type (step 10 of "invoke a callback function"): a new Array of `context` -
/// F's associated realm, entered - with each platform object as its wrapper
/// in its own relevant realm, seen from the converting world
/// (`support.relevantWrapper`, as the single-object argument converts). OWNED.
///
/// A wrap that fails - out of memory (its wrapper cache could not take the
/// object: Codex row 15 Q22), a realm whose wrapper cache is ending, another
/// agent's object - fails the conversion and so the call, which never runs:
/// the objects wrapped before it are their wrapper caches', the rest still
/// the caller's. The generic sequence conversion (conversions.toV8Sequence,
/// instanceToV8) turned that failure into an `undefined` element and ran the
/// callback (lane bindfix2; lesson architecture-a-conversion-that-fails-part-
/// way-converted-the-rest.md).
fn sequenceOfPlatformObjects(isolate: *ffi.Isolate, context: *ffi.Context, instances: []const *runtime.Instance) Error!*ffi.Value {
    const array = ffi.v8_Array_NewInContext(context, @intCast(instances.len)) orelse return error.OperationFailed;
    errdefer ffi.v8_Array_Dispose(array);
    for (instances, 0..) |instance, i| {
        // OWNED: a clone of the cache's handle, or an undefined made for an
        // object with no interface to wrap it with.
        const wrapper = try support.relevantWrapper(isolate, instance);
        defer ffi.v8_Global_Dispose(wrapper);
        if (!ffi.v8_Array_Set(array, context, @intCast(i), wrapper)) return error.OperationFailed;
    }
    return @ptrCast(array);
}

fn isWebIdlOpt(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasField(T, "was_passed") and @hasField(T, "value");
}

/// Whether `T` is a generated union whose members are interface types only
/// (`(ReadableStreamDefaultController or ReadableByteStreamController)`).
fn isPlatformObjectUnion(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .@"union" or T == JSValue) return false;
    inline for (info.@"union".field_types) |Field| if (Field != *runtime.Instance) return false;
    return info.@"union".field_types.len > 0;
}

fn normalizedArgType(comptime T: type) type {
    if (T == comptime_int or T == comptime_float) return f64;
    const info = @typeInfo(T);
    if (info == .pointer and info.pointer.size == .one) {
        const child_info = @typeInfo(info.pointer.child);
        if (child_info == .array and child_info.array.child == u8) return []const u8;
    }
    return T;
}

fn conversionErrorToProtocol(err: conv.ConversionError) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TypeError, error.RangeError, error.StringError => error.TypeError,
        error.ExceptionPending => error.ExceptionPending,
        error.NullContext, error.GlobalHandleCreationFailed => error.OperationFailed,
    };
}

/// The callback this value as a V8 receiver: undefined (null), `realm`'s
/// global this binding, or a value. `global` and `made` own what was made for
/// the call.
const Receiver = struct {
    value: ?*ffi.Value = null,
    global: ?*ffi.Object = null,
    made: ?*ffi.Value = null,
    /// A platform object `this` (a listener's current target, a reaction's
    /// element), whose `made` Global goes to the call roots at `release`, as
    /// a platform-object argument's does (`Arguments`).
    handed: ?*runtime.Instance = null,
    isolate: ?*ffi.Isolate = null,

    fn of(entered: support.Entered, this_arg: engine.CallbackThis) Error!Receiver {
        return switch (this_arg) {
            .undefined => .{},
            // Context::Global is the global proxy: a Window realm's WindowProxy.
            .global_this => blk: {
                // realm-global: the callback's `this` is the WindowProxy itself
                const global = ffi.v8_Context_Global(entered.context()) orelse return error.OperationFailed;
                break :blk .{ .value = @ptrCast(global), .global = global };
            },
            .value => |v| blk: {
                const handed: ?*runtime.Instance = switch (v) {
                    .instance => |instance| instance,
                    else => null,
                };
                // A `this` the call roots keep already, in the main world:
                // passed BORROWED, as an argument's is (Arguments.keptHandOff).
                if (handed) |instance| if (!protocol_worlds.realmMayHaveWorlds(instance.ctx)) {
                    if (dom_algorithm.handedOffHandle(entered.isolate, instance)) |kept| break :blk .{ .value = kept };
                };
                const held = try support.ownGlobal(entered, v);
                break :blk .{ .value = held, .made = held, .handed = handed, .isolate = entered.isolate };
            },
        };
    }

    fn release(self: Receiver) void {
        if (self.global) |global| ffi.v8_Object_Dispose(global);
        const made = self.made orelse return;
        if (self.handed) |instance| if (self.isolate) |isolate| {
            dom_algorithm.keepHandedOff(isolate, instance, made);
            return;
        };
        ffi.v8_Global_Dispose(made);
    }
};

/// WebIDL "invoke a callback function" (3.12) step 14.6.2 and "call a user
/// object's operation" (3.11) step 15.4.2 under "report": the exception, kept
/// for its report until the invocation is over.
///
/// The spec reports after step 14.1 "clean up after running a callback" and
/// step 14.2 "clean up after running script" (15.1-15.2): the realm
/// execution context the invocation pushed is gone when "report an
/// exception" fires the "error" event, so each of its listeners' own clean
/// up finds the JavaScript execution context stack empty and performs a
/// microtask checkpoint (HTML "clean up after running script" step 3). Here
/// the invocation's DOM-algorithm scope (protocol.zig's
/// dom_algorithm.enterCallback) is what tells a call's clean up whether the
/// stack is empty (`outermostCallbackCall`), and reported inside it the
/// listeners counted as nested script: no checkpoint, so the Long Animation
/// Frames script entry point each opened kept "script" on its frame's style
/// and layout stack, and a ResizeObserver callback or a rendering step's
/// listener that threw left it there for update the rendering steps 20-21
/// (queue 269: https://vercel.com/ panicked the 2026-12-06 nightly in
/// "queue a long animation frame entry" step 1, 4 runs of 4). So the
/// invocation keeps the exception here, with its error information taken
/// while its context is entered, and protocol.zig reports it (`run`) once
/// the DOM-algorithm scope has ended too. OWNED until `run`.
pub const DeferredReport = struct {
    /// The thrown value (a Global); null while nothing is to be reported.
    value: ?*ffi.Value = null,
    /// Its error information: where it was thrown, or - for an exception
    /// the call did not catch at its throw site, a TypeError made here -
    /// what the value itself carries.
    details: ?*ffi.V8ErrorInfo = null,
    /// The realm whose global the exception is reported for: the
    /// callback's associated realm (null: the reporter's own choice).
    realm: ?Context = null,
    reporter: engine.Reporter = undefined,

    /// Keep `thrown` (taken) for the report, with its error information.
    fn keep(self: *DeferredReport, thrown: Thrown, context: *ffi.Context, realm: ?Context, reporter: engine.Reporter) void {
        invariant.assert(self.value == null, @src());
        self.* = .{
            .value = thrown.value,
            .details = thrown.site orelse ffi.v8_Exception_GetErrorInfo(context, thrown.value),
            .realm = realm,
            .reporter = reporter,
        };
    }

    /// Step 14.6.2 (15.4.2): report an exception completion.[[Value]] for
    /// realm's global object; then what was kept goes. Nothing when the
    /// invocation reported nothing.
    pub inline fn run(self: *DeferredReport) void {
        if (self.value) |value| self.reportOf(value);
    }

    noinline fn reportOf(self: *DeferredReport, value: *ffi.Value) void {
        const details = self.details;
        const reporter = self.reporter;
        var info: engine.ErrorInfo = if (details) |d| protocol_scripts.protocolErrorInfo(d, self.realm) else .{
            .message = "Uncaught exception",
            .filename = "",
            .lineno = 0,
            .colno = 0,
            .error_value = JSValue.jsUndefined,
            .realm = self.realm,
        };
        info.error_value = support.borrowed(value);
        self.* = .{};
        defer ffi.v8_Global_Dispose(value);
        defer ffi.v8_FreeErrorInfo(details);
        reporter.report(reporter.host, &info);
    }
};

/// Steps 14.3-14.6 of "invoke" (15.3-15.4 of "call a user object's
/// operation"): the completion as the caller's exception behavior has it.
/// Takes `thrown`; under "report", into `deferred`.
fn abrupt(thrown: Thrown, context: *ffi.Context, realm: ?Context, behavior: engine.ExceptionBehavior, deferred: *DeferredReport) Completion {
    switch (behavior) {
        // 5. If exceptionBehavior is "rethrow", throw completion.[[Value]] -
        //    handed back, for the caller to throw on or handle.
        .rethrow => {
            ffi.v8_FreeErrorInfo(thrown.site);
            return .{ .throw = support.owned(thrown.value) };
        },
        // 6. Otherwise, if exceptionBehavior is "report":
        .report => |reporter| {
            // 2. Report an exception completion.[[Value]] for realm's global
            //    object - once the invocation is over (`DeferredReport`).
            deferred.keep(thrown, context, realm, reporter);
            // 3. Return the unique undefined IDL value.
            return normal_undefined;
        },
    }
}

/// What the body of an invocation ends with, before "clean up": the call's
/// value, or what was thrown. OWNED.
const Raw = union(enum) {
    normal: *ffi.Value,
    thrown: Thrown,
};

/// A thrown value, and the error information of where it was thrown when the
/// catch had it (null for an exception made here). Both OWNED.
const Thrown = struct {
    value: *ffi.Value,
    site: ?*ffi.V8ErrorInfo = null,
};

/// The step labeled "return", after clean up: the completion as the caller's
/// exception behavior has it (a report kept in `deferred`).
fn finish(raw: Raw, context: *ffi.Context, realm: ?Context, behavior: engine.ExceptionBehavior, deferred: *DeferredReport) Completion {
    return switch (raw) {
        .normal => |value| .{ .normal = support.owned(value) },
        .thrown => |thrown| abrupt(thrown, context, realm, behavior, deferred),
    };
}

/// The answer for a call the host's abort ended (engine.Error.ScriptAborted;
/// GitHub #612): HTML 8.1.4.5 "abort a running script" - abortRunningScript,
/// abortInterruptedScript, killAgent, the memory limit - ends it "without an
/// exception", and V8 hands the catching call no value: its TryCatch caught
/// the termination, which cannot continue (TryCatch::CanContinue false;
/// v8_Function_CallCatchingWithSite and its siblings return null then, and
/// only then once the caller has checked that the function is callable).
/// The caller cannot ask afterwards - the TryCatch at call depth zero
/// clears the termination (V8 api.cc TryCatch::~TryCatch and Reset), and
/// the call's clean up withdraws an interrupt's abort
/// (`cleanUpAfterCallbackCall`) - so the call says so: Gecko's CallSetup
/// marks such a call NS_ERROR_UNCATCHABLE_EXCEPTION, apart from a thrown
/// one (dom/bindings/BindingUtils.cpp ErrorResult::NoteJSContextException,
/// dom/bindings/CallbackObject.cpp CallSetup::~CallSetup; firefox
/// 2161b67e58b2; MPL - the design, not the code). Blink's callers ask
/// isolate->IsExecutionTerminating() inside the call's TryCatch instead
/// (bindings/core/v8/js_based_event_listener.cc JSBasedEventListener::Invoke;
/// chromium 28518395e752), where no protocol caller is. Never
/// OperationFailed, which callers log as the engine failing: IntersectionObserver
/// and MutationObserver warned for every abort that ended their callbacks.
///
/// The agent counts it, and one that the host did not let begin
/// (`CallbackRealm.refusal`): engine.scriptsCutShort.
noinline fn terminated(isolate: *ffi.Isolate) Error {
    @branchHint(.cold);
    if (protocol_agents.callbackRecordOf(isolate)) |record| protocol_agents.noteCutShort(record);
    return error.ScriptAborted;
}

/// Call(`function`, `receiver`, `args`) in `context`, its completion caught
/// - with where it was thrown, for "report an exception" - then the clean up
/// after running script's checkpoint (`cleanUpAfterCallbackCall`).
fn callRaw(isolate: *ffi.Isolate, context: *ffi.Context, function: *ffi.Value, receiver: ?*ffi.Value, args: []const *ffi.Value) Error!Raw {
    var threw = false;
    var site: ?*ffi.V8ErrorInfo = null;
    const result = ffi.v8_Function_CallCatchingWithSite(context, function, receiver, @intCast(args.len), if (args.len == 0) null else args.ptr, &threw, &site);
    cleanUpAfterCallbackCall(isolate, context);
    // No value: the host's abort ended the call (`terminated`).
    const value = result orelse {
        ffi.v8_FreeErrorInfo(site);
        return terminated(isolate);
    };
    return if (threw) .{ .thrown = .{ .value = value, .site = site } } else .{ .normal = value };
}

/// HTML "clean up after running script" step 3 for a call a callback
/// invocation made into script (`callRaw`, `constructRaw`, the Get of a
/// user object's operation): "If the JavaScript execution context stack is
/// now empty, perform a microtask checkpoint" - the host's own, as
/// protocol_scripts.cleanUpAfterRunningScript performs it for a script, an
/// interrupt's abort made in the call withdrawn first
/// (engine.abortInterruptedScript).
///
/// The call ran with V8's call depth held above zero
/// (v8_Function_CallCatchingWithSite, ConstructCatchingWithSite,
/// v8_Object_GetCatchingWithSite), so V8's kAuto policy performed no
/// checkpoint as it returned. That one was skipped when execution
/// termination ended the call (V8 9a99ed35076 isolate.cc
/// Isolate::FireCallCompletedCallbackInternal: `!is_execution_terminating()`)
/// - and with it HTML's "perform a microtask checkpoint" step 8, Long
/// Animation Frames' "record timing info for microtask checkpoint", whose
/// "finish the pending script" is the only end of the script entry point
/// the call opened (LoAF ED "create script entry point" step 13 pushes
/// "script" onto the frame's style and layout stack). A listener an abort
/// ended inside update the rendering then left it there, and "queue a long
/// animation frame entry" step 1 asserted at step 21 (GH #130: hung tab 13).
/// And that one ran before any call-completed callback, with a termination
/// asked at the call's last interrupt check still pending: the termination
/// ended the checkpoint instead, and V8 deleted every realm's queued jobs
/// (MicrotaskQueue::RunMicrotasks; hung tab 14).
///
/// The stack is empty when no checkpoint runs (a microtask's call ends in
/// its own checkpoint), no host script is prepared, and no DOM algorithm is
/// below this call: script reaches the DOM only through a binding, which
/// counts as one (dom_algorithm.zig; this invocation counts one itself,
/// protocol.zig). V8 performs no checkpoint anyway while a
/// SuppressMicrotaskExecutionScope is open (a script's, a native step's).
///
/// Blink's model: its isolates run the scoped microtask policy, and the
/// embedder decides where the checkpoint is - V8ScriptRunner::CallFunction
/// opens a v8::MicrotasksScope(kRunMicrotasks) around the call, whose end
/// at the outermost depth performs it
/// (third_party/blink/renderer/bindings/core/v8/v8_script_runner.cc at
/// Chromium 461c62b66d; BSD-3, the design, not the code). Its scope skips
/// the checkpoint when an exception is pending (V8 MicrotasksScope::
/// ~MicrotasksScope), and Blink's next one is at the task's end; Crane
/// performs it here regardless, once the abort is withdrawn, because the
/// rendering update has no task end before step 21 and Long Animation
/// Frames' script entry ends at a checkpoint (the Editor's Draft, ruling
/// R3 in dom.script_timing).
///
/// [window_agent_microtask_queues] The checkpoint is the callback's realm's
/// event loop's: its window agent's queue alone (`context`'s;
/// protocol_agents.cleanUpCheckpoint).
fn cleanUpAfterCallbackCall(isolate: *ffi.Isolate, context: *ffi.Context) void {
    if (!outermostCallbackCall(isolate)) return;
    if (protocol_agents.callbackRecordOf(isolate)) |record| protocol_agents.endInterruptedAbortAtCleanUp(record, isolate);
    protocol_agents.cleanUpCheckpoint(isolate, context);
}

/// Whether the call a callback invocation made was the outermost script on
/// its agent's stack (`cleanUpAfterCallbackCall`). An isolate with no
/// deferred teardown queue (one createAgent did not make) asks V8's stack.
fn outermostCallbackCall(isolate: *ffi.Isolate) bool {
    // Any of the agent's queues: a window agent's checkpoint is one too.
    if (protocol_agents.inMicrotaskCheckpoint(isolate)) return false;
    // protocol_scripts.hasPreparedScript, through the agent's record on the
    // isolate when this thread has it entered: every callback call's clean up
    // asks, and its registry lookup takes the lock (lane evt657, GitHub #665).
    const prepared = if (protocol_agents.fastRecordOf(isolate)) |record| record.prepared_scripts > 0 else protocol_scripts.hasPreparedScript(isolate);
    if (prepared) return false;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return !ffi.v8_Isolate_HasJavaScriptOnStack(isolate);
    const queue = storage.deferred_teardown orelse return !ffi.v8_Isolate_HasJavaScriptOnStack(isolate);
    return queue.algorithm_depth <= 1;
}

/// Not `outermostCallbackCall`, its commonest reason first: a DOM algorithm
/// is below this call - a listener called by a dispatch script asked for.
fn nestedCallbackCall(isolate: *ffi.Isolate) bool {
    if (isolate_templates.getTemplateStorage(isolate)) |storage| {
        if (storage.deferred_teardown) |queue| if (queue.algorithm_depth > 1) return true;
    }
    return !outermostCallbackCall(isolate);
}

/// HTML "prepare to run a callback" with `callback_context`, then `body.run()`,
/// then "clean up after running a callback": the context is on the backup
/// incumbent settings object stack for the body's extent. A context the
/// engine no longer hosts (a retired realm) pushes nothing.
fn withCallbackContext(isolate: *ffi.Isolate, callback_context: ?Context, body: anytype) void {
    const Body = @TypeOf(body.*);
    const Trampoline = struct {
        fn call(data: ?*anyopaque) callconv(.c) void {
            const self: *Body = @ptrCast(@alignCast(data.?));
            self.run();
        }
    };
    const incumbent: ?*ffi.Context = if (callback_context) |c|
        (if (c.engine_ctx) |engine_ctx| @ptrCast(@alignCast(engine_ctx)) else null)
    else
        null;
    ffi.v8_RunWithBackupIncumbent(isolate, incumbent, Trampoline.call, body);
}

/// The callback context a kept callback value gets, and whether it is a script function's (`callbackContext`).
const KeptContext = struct { realm: ?Context, script_function: bool = false };

/// The callback context of the callback value `handle`, for as long as it is
/// kept (WebIDL 3.2.16 and 3.2.19 step 2): the incumbent settings object's
/// realm now, which is the conversion's.
///
/// For a function whose code is a script's it is the function's own realm
/// instead. The callback context is only ever the backup incumbent
/// ("prepare to run a callback" pushes it), which HTML's incumbent settings
/// object is while no script's execution context is above it on the stack -
/// and this function is one, in its own realm, for the whole call. The
/// callback is over ("clean up after running a callback" takes the entry off)
/// before the microtask checkpoint of "clean up after running script". So
/// nothing can tell which realm was recorded, and asking V8 for the incumbent
/// is a walk of the stack, about 700 instructions of each addEventListener
/// (lane bind621, GitHub #621, with lane evt657's proof that the entry is not
/// seen: `invokeDirectIn`). What it says is of use: the listener's realm, which
/// DOM inner invoke asks before each call, is known from the start
/// (`script_function`).
///
/// A bound function, a built-in one, a platform object's operation and an
/// object with a handleEvent keep the incumbent: `window.postMessage` as a
/// listener reads it.
fn callbackContext(isolate: *ffi.Isolate, handle: *ffi.Value) KeptContext {
    if (context_manager.scriptFunctionRealm(isolate, handle)) |realm| {
        protocol_agents.countReadPath(isolate, "callback_own_realms");
        return .{ .realm = realm, .script_function = true };
    }
    return .{ .realm = context_manager.incumbentRealm(isolate) };
}

/// WebIDL "invoke a callback function" (3.12), `realm` being where the
/// callback is read: a realm of its agent (untyped / `any` / `undefined` return).
/// Under "report", step 14.6.2 is the caller's, after the invocation is over
/// (`deferred`, which protocol.zig runs).
pub fn invokeCallbackFunction(realm: Context, identifier: []const u8, callback: *const engine.CallbackFunction, this_arg: engine.CallbackThis, args: []const JSValue, behavior: engine.ExceptionBehavior, deferred: *DeferredReport) Error!Completion {
    const entered = try support.enter(realm);
    defer entered.leave();

    // 1. Let completion be an uninitialized variable.
    // 2. If thisArg was not given, let thisArg be undefined (CallbackThis's
    //    `undefined`).
    // 3. Let F be the JavaScript object corresponding to callable.
    // 4. If IsCallable(F) is false - only possible for a
    //    [LegacyTreatNonObjectAsNull] attribute's value - return undefined.
    const function = support.handleOf(callback.function.value) orelse return normal_undefined;
    // A callback of a realm the collector took (weak since the realm's
    // detach, protocol_realms) is empty: nothing to call.
    if (ffi.v8_Global_IsEmpty(function)) return normal_undefined;
    if (!ffi.v8_Value_IsFunction(function)) return normal_undefined;

    // 5. Let realm be F's associated realm.
    // 6. Let relevant settings be realm's settings object.
    // 7. Let stored settings be callable's callback context.
    // 8. Prepare to run script with relevant settings.
    const callback_realm = try CallbackRealm.enter(function, entered);
    var in_callback_realm = true;
    defer if (in_callback_realm) callback_realm.leave();
    // A Window realm whose Document is not fully active runs nothing, nor
    // does a killed agent: nothing is called, thrown or reported
    // (`CallbackRealm.refusal`).
    if (callback_realm.refusal()) |refused| return refused;
    // LoAF 4.1, record timing info for user callback: just before the call
    // (`body.run`), once everything that can fail before it has succeeded -
    // only the call's clean-up (callRaw's checkpoint) finishes the script
    // entry point it opens ([ruling geo2-24]).

    // The callback this value, from where it was read.
    const receiver = try Receiver.of(entered, this_arg);
    defer receiver.release();
    var js_args: Arguments = .{ .across_worlds = callback_realm.acrossWorlds() };
    defer js_args.release();

    var body: struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        function: *ffi.Value,
        receiver: ?*ffi.Value,
        args: []const JSValue,
        js_args: *Arguments,
        callback_realm: *const CallbackRealm,
        identifier: []const u8,
        result: Error!Raw = error.OperationFailed,
        pub fn run(self: *@This()) void {
            // 10. Let jsArgs be the result of converting args to a JavaScript
            //     arguments list.
            self.js_args.convert(self.isolate, self.context, self.args) catch |err| {
                self.result = err;
                return;
            };
            // LoAF 4.1: the arguments are converted, and nothing fails between
            // here and the call, whose clean-up finishes what this opens.
            self.callback_realm.recordUserCallback(self.isolate, self.identifier, self.function);
            // 11. Let callResult be Completion(Call(F, thisArg, jsArgs)).
            // 12. If callResult is an abrupt completion, set completion to
            //     callResult.
            self.result = callRaw(self.isolate, self.context, self.function, self.receiver, self.js_args.slice());
        }
    } = .{ .isolate = entered.isolate, .context = callback_realm.context, .function = function, .receiver = receiver.value, .args = args, .js_args = &js_args, .callback_realm = &callback_realm, .identifier = identifier };
    // 9. Prepare to run a callback with stored settings; 14.1. clean up after
    //    running a callback with stored settings.
    withCallbackContext(entered.isolate, callback.context, &body);
    // 14.2. Clean up after running script with relevant settings (and V8's
    //       checkpoint, as the outermost call returned).
    callback_realm.leave();
    in_callback_realm = false;
    // 14.3-14.6. The IDL value, or the abrupt completion as `behavior` has it.
    return finish(try body.result, entered.context(), callback_realm.realm, behavior, deferred);
}

/// WebIDL "construct a callback function" (3.12), `realm` as for
/// invokeCallbackFunction: the constructed object, or what was thrown -
/// always handed back (the algorithm's step 13.3 throws it; the caller does).
pub fn constructCallbackFunction(realm: Context, identifier: []const u8, callback: *const engine.CallbackFunction, args: []const JSValue) Error!Completion {
    const entered = try support.enter(realm);
    defer entered.leave();

    // 1. Let completion be an uninitialized variable.
    // 2. Let F be the JavaScript object corresponding to callable.
    // 3. If IsConstructor(F) is false, throw a TypeError exception. (A
    //    callback of a realm the collector took is empty: nothing to
    //    construct either.)
    const function = support.handleOf(callback.function.value) orelse return notAConstructor(entered);
    if (ffi.v8_Global_IsEmpty(function) or !ffi.v8_Value_IsConstructor(function)) return notAConstructor(entered);

    // 4. Let realm be F's associated realm.
    // 5. Let relevant settings be realm's settings object.
    // 6. Let stored settings be callable's callback context.
    // 7. Prepare to run script with relevant settings.
    const callback_realm = try CallbackRealm.enter(function, entered);
    var in_callback_realm = true;
    defer if (in_callback_realm) callback_realm.leave();
    // As for invokeCallbackFunction (`CallbackRealm.refusal`).
    if (callback_realm.refusal()) |refused| return refused;
    // LoAF 4.1, record timing info for user callback: just before the call
    // (`body.run`), once everything that can fail before it has succeeded -
    // only the call's clean-up (callRaw's checkpoint) finishes the script
    // entry point it opens ([ruling geo2-24]).

    var js_args: Arguments = .{ .across_worlds = callback_realm.acrossWorlds() };
    defer js_args.release();

    var body: struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        function: *ffi.Value,
        args: []const JSValue,
        js_args: *Arguments,
        callback_realm: *const CallbackRealm,
        identifier: []const u8,
        result: Error!Raw = error.OperationFailed,
        pub fn run(self: *@This()) void {
            // 9. Let jsArgs be the result of converting args to a JavaScript
            //    arguments list.
            self.js_args.convert(self.isolate, self.context, self.args) catch |err| {
                self.result = err;
                return;
            };
            // LoAF 4.1: the arguments are converted, and nothing fails between
            // here and the call, whose clean-up finishes what this opens.
            self.callback_realm.recordUserCallback(self.isolate, self.identifier, self.function);
            // 10. Let callResult be Completion(Construct(F, jsArgs)).
            // 11. If callResult is an abrupt completion, set completion to
            //     callResult.
            // 12. Set completion to callResult.[[Value]] (its conversion to
            //     the return type is the caller's).
            self.result = constructRaw(self.isolate, self.context, self.function, self.js_args.slice());
        }
    } = .{ .isolate = entered.isolate, .context = callback_realm.context, .function = function, .args = args, .js_args = &js_args, .callback_realm = &callback_realm, .identifier = identifier };
    // 8. Prepare to run a callback with stored settings; 13.1. clean up after
    //    running a callback with stored settings.
    withCallbackContext(entered.isolate, callback.context, &body);
    // 13.2. Clean up after running script with relevant settings.
    callback_realm.leave();
    in_callback_realm = false;
    // 13.3. If completion is an abrupt completion, throw completion.[[Value]]
    //       - handed back, for the caller to throw. 13.4. Return completion.
    //       ("rethrow": nothing is kept for a report.)
    var no_report: DeferredReport = .{};
    return finish(try body.result, entered.context(), callback_realm.realm, .rethrow, &no_report);
}

/// Step 3's TypeError, made in the entered realm before any script runs.
fn notAConstructor(entered: support.Entered) Error!Completion {
    const exception = try support.newTypeError(entered.isolate, entered.context(), "The callback is not a constructor");
    return .{ .throw = support.owned(exception) };
}

/// Construct(`function`, `args`) in `context`, its completion caught - with
/// where it was thrown, as `callRaw` has it, and its clean up's checkpoint.
fn constructRaw(isolate: *ffi.Isolate, context: *ffi.Context, function: *ffi.Value, args: []const *ffi.Value) Error!Raw {
    var threw = false;
    var site: ?*ffi.V8ErrorInfo = null;
    const result = ffi.v8_Function_ConstructCatchingWithSite(context, function, @intCast(args.len), if (args.len == 0) null else args.ptr, &threw, &site);
    cleanUpAfterCallbackCall(isolate, context);
    // No value: the host's abort ended the construction (`terminated`).
    const value = result orelse {
        ffi.v8_FreeErrorInfo(site);
        return terminated(isolate);
    };
    return if (threw) .{ .thrown = .{ .value = value, .site = site } } else .{ .normal = value };
}

/// WebIDL "call a user object's operation" (3.11), `realm` as for
/// invokeCallbackFunction. Under "report", step 15.4.2 is the caller's, after
/// the invocation is over (`deferred`, which protocol.zig runs).
pub fn callUserObjectOperation(realm: Context, identifier: []const u8, callback: *const engine.CallbackInterface, operation: []const u8, this_arg: engine.CallbackThis, args: []const JSValue, behavior: engine.ExceptionBehavior, deferred: *DeferredReport) Error!Completion {
    const entered = try support.enter(realm);
    defer entered.leave();

    // 1. Let completion be an uninitialized variable.
    // 2. If thisArg was not given, let thisArg be undefined.
    // 3. Let O be the JavaScript object corresponding to value.
    const object = support.handleOf(callback.object.value) orelse return error.TypeError;
    // Empty: a callback of a realm the collector took (protocol_realms).
    if (ffi.v8_Global_IsEmpty(object)) return error.TypeError;
    if (!ffi.v8_Value_IsObject(object)) return error.TypeError;

    // 4. Let realm be O's associated realm.
    // 5. Let relevant settings be realm's settings object.
    // 6. Let stored settings be value's callback context.
    // 7. Prepare to run script with relevant settings.
    const callback_realm = try CallbackRealm.enter(object, entered);
    var in_callback_realm = true;
    defer if (in_callback_realm) callback_realm.leave();
    // As for invokeCallbackFunction (`CallbackRealm.refusal`): a listener
    // of a frame a navigation replaced does not run (DOM inner invoke step 8).
    if (callback_realm.refusal()) |refused| return refused;

    const receiver = try Receiver.of(entered, this_arg);
    defer receiver.release();
    var js_args: Arguments = .{ .across_worlds = callback_realm.acrossWorlds() };
    defer js_args.release();

    var body: struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        object: *ffi.Value,
        operation: []const u8,
        receiver: ?*ffi.Value,
        args: []const JSValue,
        js_args: *Arguments,
        callback_realm: *const CallbackRealm,
        identifier: []const u8,
        got: ?*ffi.Value = null,
        result: Error!Raw = error.OperationFailed,
        pub fn run(self: *@This()) void {
            self.result = self.steps();
        }
        fn steps(self: *@This()) Error!Raw {
            // 9. Let X be O.
            var function = self.object;
            var this_value = self.receiver;
            // 10. If IsCallable(O) is false, then:
            if (!ffi.v8_Value_IsFunction(self.object)) {
                // 1. Let getResult be Completion(Get(O, opName)).
                var threw = false;
                var site: ?*ffi.V8ErrorInfo = null;
                const get_result = ffi.v8_Object_GetCatchingWithSite(self.context, self.object, self.operation.ptr, @intCast(self.operation.len), &threw, &site);
                cleanUpAfterCallbackCall(self.isolate, self.context);
                // 2. If getResult is an abrupt completion, set completion to
                //    getResult and jump to the step labeled return.
                if (threw) {
                    // No value: the host's abort ended the Get (`terminated`).
                    const value = get_result orelse {
                        ffi.v8_FreeErrorInfo(site);
                        return terminated(self.isolate);
                    };
                    return .{ .thrown = .{ .value = value, .site = site } };
                }
                // 3. Set X to getResult.[[Value]].
                self.got = get_result orelse return error.OperationFailed;
                function = self.got.?;
                // 4. If IsCallable(X) is false, then set completion to a throw
                //    completion of a new TypeError, and jump to return.
                if (!ffi.v8_Value_IsFunction(function)) {
                    return .{ .thrown = .{ .value = try support.newTypeError(self.isolate, self.context, "The callback's operation is not callable") } };
                }
                // 5. Set thisArg to O (overriding the provided value).
                this_value = self.object;
            }
            // 11. Let jsArgs be the result of converting args to a JavaScript
            //     arguments list.
            try self.js_args.convert(self.isolate, self.context, self.args);
            // LoAF 4.1 for a callback interface (the integrator's ruling R2:
            // Blink's CallbackInvokeHelper times X, once resolved), after the
            // arguments: nothing fails between here and the call, whose
            // clean-up finishes what this opens ([ruling geo2-24]).
            self.callback_realm.recordUserCallback(self.isolate, self.identifier, function);
            // 12. Let callResult be Completion(Call(X, thisArg, jsArgs)).
            // 13. If callResult is an abrupt completion, set completion to
            //     callResult.
            // 14. Set completion to callResult.[[Value]] (its conversion is
            //     the caller's).
            return callRaw(self.isolate, self.context, function, this_value, self.js_args.slice());
        }
    } = .{ .isolate = entered.isolate, .context = callback_realm.context, .object = object, .operation = operation, .receiver = receiver.value, .args = args, .js_args = &js_args, .callback_realm = &callback_realm, .identifier = identifier };
    defer if (body.got) |got| ffi.v8_Global_Dispose(got);
    // 8. Prepare to run a callback with stored settings; 15.1. clean up after
    //    running a callback with stored settings.
    withCallbackContext(entered.isolate, callback.context, &body);
    // 15.2. Clean up after running script with relevant settings.
    callback_realm.leave();
    in_callback_realm = false;
    // 15.3-15.4. The IDL value, or the abrupt completion as `behavior` has it.
    return finish(try body.result, entered.context(), callback_realm.realm, behavior, deferred);
}

/// Outcome of a typed callback invocation before clean-up and exception
/// behavior handling: either a converted `Held(R)` or a caught `Thrown`.
fn Converted(comptime R: type) type {
    return union(enum) {
        normal: engine.Held(R),
        thrown: Thrown,
    };
}

/// Synthesize a RangeError in `context` (the callback's associated realm).
fn newRangeError(isolate: *ffi.Isolate, context: *ffi.Context, message: []const u8) Error!*ffi.Value {
    const text = try support.newString(isolate, message);
    defer ffi.v8_String_Dispose(text);
    return ffi.v8_Exception_RangeErrorInContext(context, text) orelse error.OperationFailed;
}

/// Value returned after reporting an exception under `.report` (WebIDL 3.12
/// step 14.6 "Return the unique undefined IDL value").
fn reportedFallback(comptime R: type) Error!engine.Held(R) {
    const empty_js: engine.Owned = .{ .value = JSValue.jsUndefined };
    if (comptime R == void) return .{ .value = {}, .js = empty_js };
    if (comptime R == JSValue) return .{ .value = JSValue.jsUndefined, .js = empty_js };
    if (comptime R == runtime.DOMString) return .{ .value = runtime.DOMString.empty, .js = empty_js };
    if (comptime R == []const u8) return .{ .value = &[_]u8{}, .js = empty_js };
    return switch (@typeInfo(R)) {
        .optional => .{ .value = null, .js = empty_js },
        .bool => .{ .value = false, .js = empty_js },
        .int => .{ .value = 0, .js = empty_js },
        .float => .{ .value = std.math.nan(R), .js = empty_js },
        else => error.OperationFailed,
    };
}

/// Finalize a `Converted(R)` after clean-up according to `behavior` (steps
/// 14.3-14.6; 15.3-15.4): under "report", the exception is kept in
/// `deferred` for step 14.6.2, which runs once the invocation is over
/// (`DeferredReport`), and step 14.6.3's undefined is converted to `R`.
fn finishTyped(
    comptime R: type,
    converted: Converted(R),
    context: *ffi.Context,
    realm: ?Context,
    behavior: engine.ExceptionBehavior,
    deferred: *DeferredReport,
) Error!engine.Returned(R) {
    return switch (converted) {
        .normal => |held| .{ .normal = held },
        .thrown => |thrown| switch (behavior) {
            .rethrow => {
                ffi.v8_FreeErrorInfo(thrown.site);
                return .{ .throw = support.owned(thrown.value) };
            },
            .report => |reporter| {
                deferred.keep(thrown, context, realm, reporter);
                return .{ .normal = try reportedFallback(R) };
            },
        },
    };
}

/// Convert an OWNED `raw_value` to IDL type `R` inside `context` (F's
/// associated realm), catching any JS exception with its original throw site.
/// Always consumes `raw_value`: either moves it into `Held(R).js` or disposes
/// it on throw, error, or `void`.
fn convertRawAs(
    comptime R: type,
    comptime return_options: engine.ReturnOptions,
    allocator: std.mem.Allocator,
    isolate: *ffi.Isolate,
    context: *ffi.Context,
    raw_value: *ffi.Value,
) Error!Converted(R) {
    // WebIDL 3.2.2 `undefined`: ignore the JS value without running script.
    if (comptime R == void) {
        ffi.v8_Global_Dispose(raw_value);
        return .{ .normal = .{ .value = {}, .js = .{ .value = JSValue.jsUndefined } } };
    }
    // WebIDL `any`: hand the JS value through directly.
    if (comptime R == JSValue) {
        const js = support.owned(raw_value);
        return .{ .normal = .{ .value = js.borrow(), .js = js } };
    }

    const copied = comptime interface.argHandleIsCopied(R);
    const input: *ffi.Value = if (comptime copied) raw_value else (ffi.v8_Global_Clone(raw_value) orelse {
        ffi.v8_Global_Dispose(raw_value);
        return error.OperationFailed;
    });

    const mode: interface.ArgMode = .{
        .interface = return_options.interface,
        .restricted = return_options.restricted_float,
        .byte_string = return_options.byte_string,
    };

    const Body = struct {
        allocator: std.mem.Allocator,
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        input: *ffi.Value,
        result: conv.ConversionError!R = error.TypeError,

        fn run(data: ?*anyopaque) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            if (comptime copied) {
                var value = conv.fromV8ValueAs(R, return_options.interface, self.allocator, self.isolate, self.context, self.input) catch |err| {
                    self.result = err;
                    return;
                };
                if (comptime return_options.restricted_float) {
                    conv.requireFinite(R, value) catch |err| {
                        interface.freeConvertedArg(R, self.allocator, value);
                        self.result = err;
                        return;
                    };
                }
                if (comptime return_options.byte_string) {
                    conv.encodeByteStringOwned(R, self.allocator, &value) catch |err| {
                        interface.freeConvertedArg(R, self.allocator, value);
                        self.result = err;
                        return;
                    };
                }
                self.result = value;
            } else {
                // `convertArgChecked` consumes `self.input`: disposes it on
                // error or when `conversionLeavesHandle(R, value)` is true;
                // otherwise `value` owns `self.input` (freed by `freeArgument`).
                self.result = interface.convertArgChecked(R, mode, self.allocator, self.isolate, self.context, self.input);
            }
        }
    };

    var body: Body = .{
        .allocator = allocator,
        .isolate = isolate,
        .context = context,
        .input = input,
    };
    var caught_exc: ?*ffi.Value = null;
    var caught_site: ?*ffi.V8ErrorInfo = null;
    var aborted = false;
    const caught = ffi.v8_RunCatchingWithSite(isolate, context, Body.run, &body, &caught_exc, &caught_site, &aborted);

    if (aborted) {
        if (body.result) |val| {
            if (comptime copied) interface.freeConvertedArg(R, allocator, val) else interface.freeArgument(R, allocator, val);
        } else |_| {}
        ffi.v8_FreeErrorInfo(caught_site);
        if (caught_exc) |exc| ffi.v8_Global_Dispose(exc);
        ffi.v8_Global_Dispose(raw_value);
        // The host's abort ended the conversion's script (`terminated`).
        return terminated(isolate);
    }

    // Check `caught` FIRST: a V8 helper can leave an exception pending even if
    // the Zig conversion returned a fallback value instead of an error.
    if (caught) {
        if (body.result) |val| {
            if (comptime copied) interface.freeConvertedArg(R, allocator, val) else interface.freeArgument(R, allocator, val);
        } else |_| {}
        ffi.v8_Global_Dispose(raw_value);
        const exc = caught_exc orelse {
            ffi.v8_FreeErrorInfo(caught_site);
            return error.OperationFailed;
        };
        return .{ .thrown = .{ .value = exc, .site = caught_site } };
    }

    const value = body.result catch |err| {
        ffi.v8_Global_Dispose(raw_value);
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.RangeError => .{ .thrown = .{ .value = try newRangeError(isolate, context, "Value is out of range") } },
            error.TypeError, error.StringError => .{ .thrown = .{ .value = try support.newTypeError(isolate, context, "Failed to convert value") } },
            error.ExceptionPending, error.NullContext, error.GlobalHandleCreationFailed => error.OperationFailed,
        };
    };

    return .{ .normal = .{ .value = value, .js = support.owned(raw_value) } };
}

/// Create a new `%Promise%` in `context` resolved (if `fulfilled`) or rejected
/// (if `!fulfilled`) with `value` (BORROWED). WebIDL 3.2.24 / 3.12 step 14.7.
fn settledPromiseInContext(isolate: *ffi.Isolate, context: *ffi.Context, value: *ffi.Value, fulfilled: bool) Error!engine.Owned {
    const resolver = ffi.v8_PromiseResolver_New(context) orelse return error.OperationFailed;
    defer ffi.v8_PromiseResolver_Dispose(resolver);
    const promise = ffi.v8_PromiseResolver_GetPromise(resolver) orelse return error.OperationFailed;
    errdefer ffi.v8_Promise_Dispose(promise);
    const ok = if (fulfilled)
        ffi.v8_PromiseResolver_Resolve(resolver, context, value)
    else
        ffi.v8_PromiseResolver_Reject(resolver, context, value);
    // V8 settles a new resolver or it is terminating: the host's abort ended
    // the script that reading `value`'s `then` ran.
    if (!ok) return terminated(isolate);
    return support.owned(@ptrCast(promise));
}

// ---- The short ways into V8 are in line in the source ----
//
// Between a dispatch, an event handler or a queued function and the one call
// into V8 that runs it, every function is `inline`, and the long way of each -
// what the one call does not cover - is a function of its own. The compiler is
// not left the choice, because it chooses by how often it guesses a call site
// is reached: one behind ten early returns is cold to it, and a cold call is
// put in line only when it is tiny, not even when it is the function's only
// one (LLVM, llvm/lib/Analysis/InlineCost.cpp: isColdCallSite, under 2 in 100
// of the caller's entries, and updateThreshold, which then takes the bonus of
// the last call to a local function away). So these fell out of their callers
// when functions elsewhere changed, for 143 instructions a listener call and
// 155 a queued microtask (lane node650, GitHub #650).

/// WebIDL "invoke a callback function" (3.12) with typed WebIDL arguments
/// (step 10) and typed return conversion to `R` (step 13, inside the prepared
/// realm and callback context). Under "report", step 14.6.2 is the caller's,
/// after the invocation is over (`deferred`, which protocol.zig runs).
pub inline fn invokeCallbackFunctionAs(
    comptime R: type,
    comptime return_options: engine.ReturnOptions,
    realm: Context,
    callback: *const engine.CallbackFunction,
    this_arg: engine.CallbackThis,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    allocator: std.mem.Allocator,
    deferred: *DeferredReport,
) Error!engine.Returned(R) {
    // The callback by one call into V8, where it covers the call (lane evt657).
    if (support.handleOf(callback.function.value)) |handle| {
        const hint: DirectHint = .{ .realm = callback.realm, .timing_recorded = callback.timing_recorded, .script_function = callback.script_function, .this_rooted = callback.this_rooted, .arguments_rooted = callback.arguments_rooted };
        const direct_args = directTuple(args);
        // An event handler that script's own dispatch calls, first.
        if (comptime R == JSValue and onePlatformObject(@TypeOf(args))) if (callback.return_boolean) {
            const event = @field(args, @typeInfo(@TypeOf(args)).@"struct".field_names[0]);
            known: {
                if (!callback.script_function or !callback.this_rooted or !callback.arguments_rooted) break :known;
                const known: KnownFunction = .{ .realm = callback.realm orelse break :known, .timing_recorded = callback.timing_recorded, .identifier = return_options.identifier };
                if (callKnownFunction(BooleanResult, realm, handle, known, platformObjectOf(this_arg) orelse break :known, .{event}, behavior, deferred)) |answer| return answer;
            }
            if (invokeDirect(BooleanResult, return_options.identifier, realm, handle, callback.context, hint, null, this_arg, direct_args, behavior, deferred)) |answer| return answer;
        };
        // A callback the caller knows, with nothing to pass, or values that
        // need nothing that runs script (`KnownValues`), and nothing read of
        // what it returns, first.
        if (comptime (R == void or R == JSValue) and mayBeNoArguments(@TypeOf(direct_args))) known: {
            if (!callback.script_function or !callback.this_rooted or (R == JSValue and !callback.return_unread)) break :known;
            const known: KnownFunction = .{ .realm = callback.realm orelse break :known, .timing_recorded = callback.timing_recorded, .identifier = return_options.identifier };
            const this = platformObjectOf(this_arg) orelse break :known;
            if (comptime @TypeOf(direct_args) == []const JSValue) if (direct_args.len != 0) {
                if (!KnownValues.takes(direct_args)) break :known;
                const answer = callKnownFunction(void, realm, handle, known, this, KnownValues{ .values = direct_args }, behavior, deferred) orelse break :known;
                return if (comptime R == void) answer else unreadAnswer(answer);
            };
            const answer = callKnownFunction(void, realm, handle, known, this, .{}, behavior, deferred) orelse break :known;
            return if (comptime R == void) answer else unreadAnswer(answer);
        }
        // An observer's, which is its `this` and its second argument, after
        // the records or entries it is handed.
        if (comptime R == void and observerArguments(@TypeOf(args))) known: {
            if (!callback.script_function or !callback.this_rooted) break :known;
            const known: KnownFunction = .{ .realm = callback.realm orelse break :known, .timing_recorded = callback.timing_recorded, .identifier = return_options.identifier };
            const names = @typeInfo(@TypeOf(args)).@"struct".field_names;
            const observer = @field(args, names[1]);
            if (platformObjectOf(this_arg) != observer) break :known;
            const objects = @field(args, names[0]);
            // Each is wrapped in the realm the call has entered, its own.
            for (objects) |object| if (object.ctx != known.realm) break :known;
            if (callKnownFunction(void, realm, handle, known, observer, .{ objects, observer }, behavior, deferred)) |answer| return answer;
        }
        // An `any` nobody reads: as a callback that returns nothing.
        const unread = if (comptime R == JSValue) callback.return_unread else false;
        if (!unread) {
            if (invokeDirect(R, return_options.identifier, realm, handle, callback.context, hint, null, this_arg, direct_args, behavior, deferred)) |answer| return answer;
        } else if (comptime R == JSValue) {
            if (invokeDirect(void, return_options.identifier, realm, handle, callback.context, hint, null, this_arg, direct_args, behavior, deferred)) |answer| return unreadAnswer(answer);
        }
    }
    return invokeCallbackFunctionTheLongWay(R, return_options, realm, callback, this_arg, args, behavior, allocator, deferred);
}

/// `invokeCallbackFunctionAs` for a call the one call into V8 does not cover:
/// the caller's realm entered, then the callback's. Never in line: its variables
/// took 1.7 KB of the caller's frame at each level of events that a page nests,
/// which goes the short way (GitHub #911).
noinline fn invokeCallbackFunctionTheLongWay(
    comptime R: type,
    comptime return_options: engine.ReturnOptions,
    realm: Context,
    callback: *const engine.CallbackFunction,
    this_arg: engine.CallbackThis,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    allocator: std.mem.Allocator,
    deferred: *DeferredReport,
) Error!engine.Returned(R) {
    const entered = try support.enter(realm);
    defer entered.leave();

    // 3-4. If IsCallable(F) is false, return the result of converting
    // undefined to the callback function's return type.
    const function = support.handleOf(callback.function.value);
    if (function == null or ffi.v8_Global_IsEmpty(function.?) or !ffi.v8_Value_IsFunction(function.?)) {
        const undef = ffi.v8_Undefined(entered.isolate) orelse return error.OperationFailed;
        const converted = try convertRawAs(R, return_options, allocator, entered.isolate, entered.context(), undef);
        return finishTyped(R, converted, entered.context(), realm, behavior, deferred);
    }

    // 5-8. Prepare to run script with F's associated realm's settings object.
    const callback_realm = try CallbackRealm.enter(function.?, entered);
    var in_callback_realm = true;
    defer if (in_callback_realm) callback_realm.leave();
    if (callback_realm.refusal()) |refused| return refused;
    // LoAF 4.1, record timing info for user callback: just before the call
    // (`body.run`), once everything that can fail before it has succeeded -
    // only the call's clean-up (callRaw's checkpoint) finishes the script
    // entry point it opens ([ruling geo2-24]).

    const receiver = try Receiver.of(entered, this_arg);
    defer receiver.release();
    var js_args: Arguments = .{ .across_worlds = callback_realm.acrossWorlds() };
    defer js_args.release();

    const Args = @TypeOf(args);
    var body: struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        function: *ffi.Value,
        receiver: ?*ffi.Value,
        args: Args,
        js_args: *Arguments,
        callback_realm: *const CallbackRealm,
        allocator: std.mem.Allocator,
        result: Error!Converted(R) = error.OperationFailed,

        pub fn run(self: *@This()) void {
            // 10. Convert args to a JavaScript arguments list.
            self.js_args.convertTuple(self.isolate, self.context, self.args) catch |err| {
                self.result = err;
                return;
            };
            // LoAF 4.1: the arguments are converted, and nothing fails between
            // here and the call, whose clean-up finishes what this opens.
            self.callback_realm.recordUserCallback(self.isolate, return_options.identifier, self.function);
            // 11-12. Call(F, thisArg, jsArgs).
            const raw = callRaw(self.isolate, self.context, self.function, self.receiver, self.js_args.slice()) catch |err| {
                self.result = err;
                return;
            };
            // 13. Convert normal return to R inside prepared scopes.
            self.result = switch (raw) {
                .thrown => |t| .{ .thrown = t },
                .normal => |v| convertRawAs(R, return_options, self.allocator, self.isolate, self.context, v),
            };
        }
    } = .{
        .isolate = entered.isolate,
        .context = callback_realm.context,
        .function = function.?,
        .receiver = receiver.value,
        .args = args,
        .js_args = &js_args,
        .callback_realm = &callback_realm,
        .allocator = allocator,
    };

    // 9 & 14.1. Prepare to run a callback / clean up after running a callback.
    withCallbackContext(entered.isolate, callback.context, &body);
    // 14.2. Clean up after running script.
    callback_realm.leave();
    in_callback_realm = false;
    // 14.3-14.6. Return value or handle abrupt completion under `behavior`.
    return finishTyped(R, try body.result, entered.context(), callback_realm.realm, behavior, deferred);
}

/// WebIDL "invoke a callback function" (3.12) for a callback returning a
/// Promise type: step 13 converts a normal return via ECMAScript
/// `PromiseResolve(%Promise%, V)` in F's associated realm (golden rule 2
/// 2-of-3 Chrome+Firefox majority; see `engine_protocol.zig`); step 14.7-14.9
/// wraps an abrupt completion (from the call or from `Get(V, "constructor")`)
/// in a rejected `%Promise%` in F's associated realm.
pub fn invokeCallbackFunctionToPromise(
    comptime resolution: engine.PromiseResolution,
    comptime identifier: []const u8,
    realm: Context,
    callback: *const engine.CallbackFunction,
    this_arg: engine.CallbackThis,
    args: anytype,
) Error!engine.Owned {
    const promise = try invokeToPromise(switch (resolution) {
        .webidl => .webidl,
        .promise_resolve => .promise_resolve,
    }, identifier, realm, callback, this_arg, args);
    return promise orelse error.OperationFailed;
}

/// `invokeCallbackFunctionToPromise(.webidl, ...)`, or null where the promise
/// would be one resolved with a value that is no object, never made (the
/// contract: engine_protocol.zig): by the one call where it covers the
/// callback, else as that one is run.
pub fn invokeCallbackFunctionToResult(
    comptime identifier: []const u8,
    realm: Context,
    callback: *const engine.CallbackFunction,
    this_arg: engine.CallbackThis,
    args: anytype,
) Error!?engine.Owned {
    if (support.handleOf(callback.function.value)) |handle| {
        // Never used: what the callback throws rejects the promise.
        var deferred: DeferredReport = .{};
        if (invokeDirect(PromiseResult, identifier, realm, handle, callback.context, .{}, null, this_arg, args, .rethrow, &deferred)) |answer| return answer;
    }
    return invokeToPromise(.webidl_or_null, identifier, realm, callback, this_arg, args);
}

/// What `invokeToPromise` makes of a normal result: `engine.PromiseResolution`,
/// or `.webidl` with null for a result that is no object
/// (`invokeCallbackFunctionToResult`).
const ToPromise = enum { webidl, promise_resolve, webidl_or_null };

fn invokeToPromise(
    comptime resolution: ToPromise,
    comptime identifier: []const u8,
    realm: Context,
    callback: *const engine.CallbackFunction,
    this_arg: engine.CallbackThis,
    args: anytype,
) Error!?engine.Owned {
    const entered = try support.enter(realm);
    defer entered.leave();

    // 3-4. If IsCallable(F) is false, return a promise resolved with undefined.
    const function = support.handleOf(callback.function.value);
    if (function == null or ffi.v8_Global_IsEmpty(function.?) or !ffi.v8_Value_IsFunction(function.?)) {
        if (resolution == .webidl_or_null) return null;
        const undef = ffi.v8_Undefined(entered.isolate) orelse return error.OperationFailed;
        defer ffi.v8_Global_Dispose(undef);
        return try settledPromiseInContext(entered.isolate, entered.context(), undef, true);
    }

    // 5-8. Prepare to run script with F's associated realm's settings object.
    const callback_realm = try CallbackRealm.enter(function.?, entered);
    var scope_active = true;
    defer if (scope_active) callback_realm.scope.deinit();
    defer ffi.v8_Context_Dispose(callback_realm.context);
    if (callback_realm.refusal()) |refused| return refused;
    // LoAF 4.1, record timing info for user callback: just before the call
    // (`body.run`), once everything that can fail before it has succeeded -
    // only the call's clean-up (callRaw's checkpoint) finishes the script
    // entry point it opens ([ruling geo2-24]).

    const receiver = try Receiver.of(entered, this_arg);
    defer receiver.release();
    var js_args: Arguments = .{ .across_worlds = callback_realm.acrossWorlds() };
    defer js_args.release();

    const PromiseOutcome = union(enum) {
        resolved: ?engine.Owned,
        thrown: Thrown,
    };

    const Args = @TypeOf(args);
    var body: struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        function: *ffi.Value,
        receiver: ?*ffi.Value,
        args: Args,
        js_args: *Arguments,
        callback_realm: *const CallbackRealm,
        identifier: []const u8,
        result: Error!PromiseOutcome = error.OperationFailed,

        pub fn run(self: *@This()) void {
            // 10. Convert args to a JavaScript arguments list.
            self.js_args.convertTuple(self.isolate, self.context, self.args) catch |err| {
                self.result = err;
                return;
            };
            // LoAF 4.1: the arguments are converted, and nothing fails between
            // here and the call, whose clean-up finishes what this opens.
            self.callback_realm.recordUserCallback(self.isolate, self.identifier, self.function);
            // 11-12. Call(F, thisArg, jsArgs).
            const raw = callRaw(self.isolate, self.context, self.function, self.receiver, self.js_args.slice()) catch |err| {
                self.result = err;
                return;
            };
            // 13. Convert normal return inside prepared scopes:
            // - `.webidl`: WebIDL 3.2.24 (always a new %Promise% resolved with V).
            // - `.promise_resolve`: ECMAScript PromiseResolve(%Promise%, V)
            //   (same-realm %Promise% passes through with 0 extra microtask ticks).
            switch (raw) {
                .thrown => |t| self.result = .{ .thrown = t },
                .normal => |v| {
                    defer ffi.v8_Global_Dispose(v);
                    switch (resolution) {
                        .webidl, .webidl_or_null => {
                            if (resolution == .webidl_or_null and !ffi.v8_Value_IsObject(v)) {
                                self.result = .{ .resolved = null };
                                return;
                            }
                            const promise = settledPromiseInContext(self.isolate, self.context, v, true) catch |err| {
                                self.result = err;
                                return;
                            };
                            self.result = .{ .resolved = promise };
                        },
                        .promise_resolve => {
                            const at: struct {
                                isolate: *ffi.Isolate,
                                ctx: *ffi.Context,
                                pub fn context(s: @This()) *ffi.Context {
                                    return s.ctx;
                                }
                            } = .{ .isolate = self.isolate, .ctx = self.context };
                            const resolved = support.promiseResolve(at, v) catch |err| {
                                self.result = err;
                                return;
                            };
                            switch (resolved) {
                                .normal => |promise| self.result = .{ .resolved = support.owned(promise) },
                                .thrown => |exc| self.result = .{ .thrown = .{ .value = exc } },
                            }
                        },
                    }
                },
            }
        }
    } = .{
        .isolate = entered.isolate,
        .context = callback_realm.context,
        .function = function.?,
        .receiver = receiver.value,
        .args = args,
        .js_args = &js_args,
        .callback_realm = &callback_realm,
        .identifier = identifier,
    };

    // 9 & 14.1. Prepare to run a callback / clean up after running a callback.
    withCallbackContext(entered.isolate, callback.context, &body);
    // 14.2. Clean up after running script (keep `callback_realm.context` until
    // step 14.7-14.9 creates any rejected promise in F's associated realm).
    callback_realm.scope.deinit();
    scope_active = false;

    const outcome = try body.result;
    return switch (outcome) {
        .resolved => |promise| promise,
        .thrown => |thrown| blk: {
            defer ffi.v8_Global_Dispose(thrown.value);
            defer ffi.v8_FreeErrorInfo(thrown.site);
            // 14.7-14.9. Return a promise rejected with completion.[[Value]]
            // in F's associated realm.
            ffi.v8_Context_Enter(callback_realm.context);
            defer ffi.v8_Context_Exit(callback_realm.context);
            break :blk try settledPromiseInContext(entered.isolate, callback_realm.context, thrown.value, false);
        },
    };
}

/// WebIDL "construct a callback function" (3.12) with typed arguments (step 9)
/// and typed return conversion to `R` (step 12, inside the prepared scopes).
pub fn constructCallbackFunctionAs(
    comptime R: type,
    comptime return_options: engine.ReturnOptions,
    realm: Context,
    callback: *const engine.CallbackFunction,
    args: anytype,
    allocator: std.mem.Allocator,
) Error!engine.Returned(R) {
    const entered = try support.enter(realm);
    defer entered.leave();

    // 2-3. If IsConstructor(F) is false, throw a TypeError in the entered realm.
    const function = support.handleOf(callback.function.value) orelse return .{
        .throw = support.owned(try support.newTypeError(entered.isolate, entered.context(), "The callback is not a constructor")),
    };
    if (ffi.v8_Global_IsEmpty(function) or !ffi.v8_Value_IsConstructor(function)) {
        return .{
            .throw = support.owned(try support.newTypeError(entered.isolate, entered.context(), "The callback is not a constructor")),
        };
    }

    // 4-7. Prepare to run script with F's associated realm's settings object.
    const callback_realm = try CallbackRealm.enter(function, entered);
    var in_callback_realm = true;
    defer if (in_callback_realm) callback_realm.leave();
    if (callback_realm.refusal()) |refused| return refused;
    // LoAF 4.1, record timing info for user callback: just before the call
    // (`body.run`), once everything that can fail before it has succeeded -
    // only the call's clean-up (callRaw's checkpoint) finishes the script
    // entry point it opens ([ruling geo2-24]).

    var js_args: Arguments = .{ .across_worlds = callback_realm.acrossWorlds() };
    defer js_args.release();

    const Args = @TypeOf(args);
    var body: struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        function: *ffi.Value,
        args: Args,
        js_args: *Arguments,
        callback_realm: *const CallbackRealm,
        allocator: std.mem.Allocator,
        result: Error!Converted(R) = error.OperationFailed,

        pub fn run(self: *@This()) void {
            // 9. Convert args to a JavaScript arguments list.
            self.js_args.convertTuple(self.isolate, self.context, self.args) catch |err| {
                self.result = err;
                return;
            };
            // LoAF 4.1: the arguments are converted, and nothing fails between
            // here and the call, whose clean-up finishes what this opens.
            self.callback_realm.recordUserCallback(self.isolate, return_options.identifier, self.function);
            // 10-11. Construct(F, jsArgs).
            const raw = constructRaw(self.isolate, self.context, self.function, self.js_args.slice()) catch |err| {
                self.result = err;
                return;
            };
            // 12. Convert constructed object to R inside prepared scopes.
            self.result = switch (raw) {
                .thrown => |t| .{ .thrown = t },
                .normal => |v| convertRawAs(R, return_options, self.allocator, self.isolate, self.context, v),
            };
        }
    } = .{
        .isolate = entered.isolate,
        .context = callback_realm.context,
        .function = function,
        .args = args,
        .js_args = &js_args,
        .callback_realm = &callback_realm,
        .allocator = allocator,
    };

    // 8 & 13.1. Prepare to run a callback / clean up after running a callback.
    withCallbackContext(entered.isolate, callback.context, &body);
    // 13.2. Clean up after running script.
    callback_realm.leave();
    in_callback_realm = false;
    // 13.3-13.4. Always rethrow on abrupt completion (nothing is kept for a
    // report).
    var no_report: DeferredReport = .{};
    return finishTyped(R, try body.result, entered.context(), callback_realm.realm, .rethrow, &no_report);
}

/// A construction of a custom element's class that `constructElement` runs, for the constructor callback of the interface the
/// class extends (binding_plumbing.constructKnownElement): in `constructElement`'s frame, and the innermost one is the agent's
/// (isolate_templates.IsolateTemplates.element_construction).
pub const ElementConstruction = struct {
    maker: *engine.ElementMaker,
    /// The class, BORROWED.
    function: *ffi.Value,
    realm: Context,
    /// The realm's.
    context: *ffi.Context,
    /// The element that the maker gave last, by its generation: script may have let it go since.
    given: ?*runtime.Instance = null,
    generation: u64 = 0,
    outer: ?*ElementConstruction,
};

/// engine.constructsPlainly, `entered` in `realm`: a script's own function of that realm (`callbackContext` says why nobody can see
/// its callback context), with a `prototype` for good.
pub fn constructsPlainly(entered: support.Entered, realm: Context, value: JSValue) bool {
    const function = support.handleOf(value) orelse return false;
    if (ffi.v8_Global_IsEmpty(function) or context_manager.scriptFunctionRealm(entered.isolate, function) != realm) return false;
    return ffi.v8_Value_IsConstructor(function) and ffi.v8_Function_HasFixedPrototype(entered.context(), function);
}

/// `constructCallbackFunctionAs` for a class whose call of super() `maker` answers, by one entry into V8 (GitHub #951): as
/// `callKnownFunction` calls a function, below other script, in the class's own realm, with no clean up after it and no backup
/// incumbent anyone could see. Null, with nothing run, when any of that does not hold.
///
/// The general way entered two realms, made a handle for each context, the arguments' vector and the result, converted the
/// result and handed its handle on to a list that a microtask emptied: 3,000 of the 13,700 instructions of
/// `document.createElement('x-thing')`, and as many again where the collector went over the handles.
pub fn constructElement(comptime return_options: engine.ReturnOptions, realm: Context, constructor: *const engine.CallbackFunction, maker: *engine.ElementMaker, keeper: engine.ElementKeeper, allocator: std.mem.Allocator) Error!?engine.ConstructedElement {
    if (realm.world != engine.main_world) return null;
    const isolate = realm_entry.agentOf(realm) orelse return null;
    if (ffi.v8_Isolate_GetCurrent() != isolate) return null;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const record: *protocol_agents.AgentRecord = @ptrCast(@alignCast(storage.agent_record orelse return null));
    const queue = storage.deferred_teardown orelse return null;
    if (queue.algorithm_depth <= 1 and outermostCallbackCall(isolate)) return null;
    if (record.stale_document_caches != 0 or refusalOf(record, realm) != null) return null;
    if (keeper == .frame and storage.call_roots.frames == 0) return null;
    const function = support.handleOf(constructor.function.value) orelse return null;
    const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx orelse return null));
    // Long Animation Frames 4.1, just before the call, as the general way: nothing that a page's own call of a class opens.
    protocol_agents.recordTimingInfoForUserCallback(isolate, realm, return_options.identifier, function);

    var construction: ElementConstruction = .{ .maker = maker, .function = function, .realm = realm, .context = context, .outer = storage.element_construction };
    storage.element_construction = &construction;
    var call: ffi.KnownConstruct = .{ .isolate = isolate, .function = function, .context = context, .in_callback = @intFromBool(keeper == .binding_call) };
    const status = ffi.v8_Callback_ConstructKnown(&call);
    storage.element_construction = construction.outer;
    switch (status) {
        0 => {
            if (construction.given) |element| {
                const node: *dom.NodeBase = dom.node_base.ofState(element.state);
                if (runtime.SlabAllocator.generationOf(element) == construction.generation and call.slot == @as(?*anyopaque, @ptrCast(&node.wrapper))) {
                    if (call.value) |result| {
                        if (keeper == .frame) try dom_algorithm.keepForCall(isolate, result) else ffi.v8_Global_Dispose(result);
                    }
                    return .{ .made = element };
                }
            }
            // Another object: converted where the constructor ran (step 12).
            const result = call.value orelse ffi.v8_Global_Clone(@ptrCast(call.slot.?)) orelse return error.OperationFailed;
            ffi.v8_Context_Enter(context);
            defer ffi.v8_Context_Exit(context);
            var no_report: DeferredReport = .{};
            return .{ .returned = try finishTyped(*runtime.Instance, try convertRawAs(*runtime.Instance, return_options, allocator, isolate, context, result), context, realm, .rethrow, &no_report) };
        },
        1 => {
            ffi.v8_FreeErrorInfo(call.site);
            return .{ .returned = .{ .throw = support.owned(call.value.?) } };
        },
        2 => return terminated(isolate),
        else => return error.OperationFailed,
    }
}

/// WebIDL "call a user object's operation" (3.11) with typed arguments
/// (step 11) and typed return conversion to `R` (step 14, inside the prepared
/// scopes).
pub inline fn callUserObjectOperationAs(
    comptime R: type,
    comptime return_options: engine.ReturnOptions,
    realm: Context,
    callback: *const engine.CallbackInterface,
    operation: []const u8,
    this_arg: engine.CallbackThis,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    allocator: std.mem.Allocator,
    deferred: *DeferredReport,
) Error!engine.Returned(R) {
    // The callback by one call into V8, where it covers the call (lane evt657).
    if (support.handleOf(callback.object.value)) |handle| {
        // A listener that script's own dispatch calls, first: a function, or
        // an object whose operation is called on it, whatever `this_arg` is.
        if (comptime R == void and onePlatformObject(@TypeOf(args))) known: {
            if (!callback.arguments_rooted) break :known;
            const known: KnownFunction = .{ .realm = callback.realm orelse break :known, .timing_recorded = callback.timing_recorded, .identifier = return_options.identifier };
            const argument = @field(args, @typeInfo(@TypeOf(args)).@"struct".field_names[0]);
            if (callback.script_function) {
                if (!callback.this_rooted) break :known;
                if (callKnownFunction(void, realm, handle, known, platformObjectOf(this_arg) orelse break :known, .{argument}, behavior, deferred)) |answer| return answer;
            } else if (callback.script_object) {
                const object: KnownOperation = .{ .name = operation, .incumbent = callback.context };
                if (callKnownFunction(void, realm, handle, known, object, .{argument}, behavior, deferred)) |answer| return answer;
            }
        }
        // A filter of a traverser's, whose method script calls: the one
        // operation that returns a number. It is given a node, which the call
        // finds the wrapper of, and called on nothing, or on itself.
        if (comptime integerResult(R) and onePlatformObject(@TypeOf(args))) known: {
            const known: KnownFunction = .{ .realm = callback.realm orelse break :known, .timing_recorded = callback.timing_recorded, .identifier = return_options.identifier };
            const argument = @field(args, @typeInfo(@TypeOf(args)).@"struct".field_names[0]);
            if (callback.script_function) {
                if (this_arg != .undefined) break :known;
                if (callKnownFunction(R, realm, handle, known, {}, .{argument}, behavior, deferred)) |answer| return answer;
            } else if (callback.script_object) {
                const object: KnownOperation = .{ .name = operation, .incumbent = callback.context };
                if (callKnownFunction(R, realm, handle, known, object, .{argument}, behavior, deferred)) |answer| return answer;
            }
        }
        if (invokeDirect(R, return_options.identifier, realm, handle, callback.context, .{ .realm = callback.realm, .timing_recorded = callback.timing_recorded, .script_function = callback.script_function, .this_rooted = callback.this_rooted, .arguments_rooted = callback.arguments_rooted }, operation, this_arg, args, behavior, deferred)) |answer| return answer;
    }
    return callUserObjectOperationTheLongWay(R, return_options, realm, callback, operation, this_arg, args, behavior, allocator, deferred);
}

/// `callUserObjectOperationAs` for a call the one call into V8 does not cover:
/// the caller's realm entered, then the callback's. Never in line: its variables
/// took 1.7 KB of the caller's frame at each level of events that a page nests,
/// which goes the short way (GitHub #911).
noinline fn callUserObjectOperationTheLongWay(
    comptime R: type,
    comptime return_options: engine.ReturnOptions,
    realm: Context,
    callback: *const engine.CallbackInterface,
    operation: []const u8,
    this_arg: engine.CallbackThis,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    allocator: std.mem.Allocator,
    deferred: *DeferredReport,
) Error!engine.Returned(R) {
    const entered = try support.enter(realm);
    defer entered.leave();

    // 3. Let O be the JavaScript object corresponding to value.
    const object = support.handleOf(callback.object.value) orelse return error.TypeError;
    if (ffi.v8_Global_IsEmpty(object)) return error.TypeError;
    if (!ffi.v8_Value_IsObject(object)) return error.TypeError;

    // 4-7. Prepare to run script with O's associated realm's settings object.
    const callback_realm = try CallbackRealm.enter(object, entered);
    var in_callback_realm = true;
    defer if (in_callback_realm) callback_realm.leave();
    if (callback_realm.refusal()) |refused| return refused;

    const receiver = try Receiver.of(entered, this_arg);
    defer receiver.release();
    var js_args: Arguments = .{ .across_worlds = callback_realm.acrossWorlds() };
    defer js_args.release();

    const Args = @TypeOf(args);
    var body: struct {
        isolate: *ffi.Isolate,
        context: *ffi.Context,
        object: *ffi.Value,
        operation: []const u8,
        receiver: ?*ffi.Value,
        args: Args,
        js_args: *Arguments,
        allocator: std.mem.Allocator,
        callback_realm: *const CallbackRealm,
        got: ?*ffi.Value = null,
        /// O, held by the call: the Get below runs script, which may let go
        /// of the handle the caller lent (engine protocol: the callback is
        /// read before any script runs and never after; lane evt657).
        held_object: ?*ffi.Value = null,
        result: Error!Converted(R) = error.OperationFailed,

        pub fn run(self: *@This()) void {
            self.result = self.steps();
        }

        fn steps(self: *@This()) Error!Converted(R) {
            // 9. Let X be O.
            var function = self.object;
            var this_value = self.receiver;
            // 10. If IsCallable(O) is false, get O[opName].
            if (!ffi.v8_Value_IsFunction(self.object)) {
                self.held_object = ffi.v8_Global_Clone(self.object) orelse return error.OperationFailed;
                self.object = self.held_object.?;
                var threw = false;
                var site: ?*ffi.V8ErrorInfo = null;
                const get_result = ffi.v8_Object_GetCatchingWithSite(self.context, self.object, self.operation.ptr, @intCast(self.operation.len), &threw, &site);
                cleanUpAfterCallbackCall(self.isolate, self.context);
                if (threw) {
                    // No value: the host's abort ended the Get (`terminated`).
                    const value = get_result orelse {
                        ffi.v8_FreeErrorInfo(site);
                        return terminated(self.isolate);
                    };
                    return .{ .thrown = .{ .value = value, .site = site } };
                }
                self.got = get_result orelse return error.OperationFailed;
                function = self.got.?;
                if (!ffi.v8_Value_IsFunction(function)) {
                    return .{ .thrown = .{ .value = try support.newTypeError(self.isolate, self.context, "The callback's operation is not callable") } };
                }
                this_value = self.object;
            }
            // 11. Convert args to a JavaScript arguments list.
            try self.js_args.convertTuple(self.isolate, self.context, self.args);
            // LoAF 4.1 for a callback interface (ruling R2), once X is known
            // and the arguments are converted ([ruling geo2-24]).
            self.callback_realm.recordUserCallback(self.isolate, return_options.identifier, function);
            // 12-13. Call(X, thisArg, jsArgs).
            const raw = try callRaw(self.isolate, self.context, function, this_value, self.js_args.slice());
            // 14. Convert normal return to R inside prepared scopes.
            return switch (raw) {
                .thrown => |t| .{ .thrown = t },
                .normal => |v| convertRawAs(R, return_options, self.allocator, self.isolate, self.context, v),
            };
        }
    } = .{
        .isolate = entered.isolate,
        .context = callback_realm.context,
        .object = object,
        .operation = operation,
        .receiver = receiver.value,
        .args = args,
        .js_args = &js_args,
        .allocator = allocator,
        .callback_realm = &callback_realm,
    };
    defer if (body.got) |got| ffi.v8_Global_Dispose(got);
    defer if (body.held_object) |held| ffi.v8_Global_Dispose(held);

    // 8 & 15.1. Prepare to run a callback / clean up after running a callback.
    withCallbackContext(entered.isolate, callback.context, &body);
    // 15.2. Clean up after running script.
    callback_realm.leave();
    in_callback_realm = false;
    // 15.3-15.4. Return value or handle abrupt completion under `behavior`
    // (15.4.2's report the caller's, after the invocation: `deferred`).
    return finishTyped(R, try body.result, entered.context(), callback_realm.realm, behavior, deferred);
}

/// Release what a `Held(R)` owns: the converted value's allocations/handles
/// (allocated with `allocator`) and the underlying `js` handle.
pub fn releaseReturned(comptime R: type, allocator: std.mem.Allocator, held: engine.Held(R)) void {
    if (comptime R == void) {
        held.js.release();
        return;
    }
    if (comptime R == JSValue) {
        // `held.value` borrows `held.js`'s Global directly; do not release twice.
        held.js.release();
        return;
    }
    if (comptime interface.argHandleIsCopied(R)) {
        interface.freeConvertedArg(R, allocator, held.value);
    } else {
        interface.freeArgument(R, allocator, held.value);
    }
    held.js.release();
}

/// A borrowed callback function value (the binding's Global, BORROWED for the
/// call: an argument's, or a dictionary member's, union arm's or sequence
/// element's own Get handle), kept as a CallbackFunction of the caller's own:
/// the function MOVES out of the binding's Global into one of the caller's
/// (`keptHandle`), tagged with the realm whose API keeps it, with its callback
/// context (`callbackContext`). A value kept already gives undefined.
pub fn keepCallbackFunction(callback: engine.BorrowedCallbackFunction) engine.CallbackFunction {
    const function = keptHandle(callback);
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return .{ .function = .{ .value = function }, .context = null };
    const handle = support.handleOf(function) orelse return .{ .function = .{ .value = function }, .context = context_manager.incumbentRealm(isolate) };
    tagWithCurrentRealm(isolate, handle);
    return .{ .function = .{ .value = function }, .context = callbackContext(isolate, handle).realm };
}

/// engine.keepCallbackFunctionTraced: the function's value in a traced hold
/// (v8_TracedHold_New: a TracedReference its owner traces, no root, in a
/// cell of the agent's hold slab), with its
/// callback context (`callbackContext`). The binding's hold of it, if it made
/// one, stays the binding's; no realm tag - a traced value
/// roots nothing, so a detached realm has nothing to weaken. A value with no
/// handle gives an empty hold.
pub fn keepCallbackFunctionTraced(callback: engine.BorrowedCallbackFunction) engine.TracedCallback {
    return keptTraced(callback.function).callback;
}

/// engine.keepCallbackInterfaceTraced, as keepCallbackFunctionTraced.
pub fn keepCallbackInterfaceTraced(callback: engine.BorrowedCallbackInterface) engine.KeptCallbackInterface {
    return keptTraced(callback.object);
}

fn keptTraced(value: JSValue) engine.KeptCallbackInterface {
    const none: engine.KeptCallbackInterface = .{ .callback = .{ .hold = .{}, .context = null } };
    const handle = support.handleOf(value) orelse return none;
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return none;
    // `callbackContext`'s two answers, the first from the call that makes the
    // hold.
    var script_realm: ?*anyopaque = null;
    const hold: engine.TracedHold = .{ .handle = ffi.v8_TracedHold_NewCallback(isolate, handle, &script_realm) };
    if (script_realm) |entry| if (context_manager.hosted(isolate, entry)) |realm| {
        protocol_agents.countReadPath(isolate, "callback_own_realms");
        return .{ .callback = .{ .hold = hold, .context = realm }, .script_function = true };
    };
    return .{ .callback = .{ .hold = hold, .context = context_manager.incumbentRealm(isolate) } };
}

/// A borrowed callback interface value, kept as keepCallbackFunction keeps a
/// function (WebIDL 3.2.16 step 2).
pub fn keepCallbackInterface(callback: engine.BorrowedCallbackInterface) engine.CallbackInterface {
    const object = keptHandle(callback);
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return .{ .object = .{ .value = object }, .context = null };
    const handle = support.handleOf(object) orelse return .{ .object = .{ .value = object }, .context = context_manager.incumbentRealm(isolate) };
    tagWithCurrentRealm(isolate, handle);
    const context = callbackContext(isolate, handle);
    return .{ .object = .{ .value = object }, .context = context.realm, .script_function = context.script_function };
}

/// A borrowed callback value in a Global of the caller's own.
///
/// One the binding made a Global for is MOVED out of it (v8_Global_TakeOver:
/// no V8 handle made, one 16 B box; a weak Global is copied instead, its arm
/// left on the box). The binding's Global is left empty, still the binding's
/// to free when the call returns (v8_Global_DisposeCallbackValue deletes an
/// emptied one without the general dispose's lookups). An empty one - kept
/// already - gives undefined.
///
/// An argument read where the call's frame keeps it (HandleOwner.frame:
/// interface.zig frameCallback) has no Global to move from, so the caller's
/// own is the first one made for it, and somebody else's hold (`.holder`) is
/// not the caller's to empty: keeping either is a new Global.
fn keptHandle(callback: anytype) JSValue {
    const own = switch (callback.owner) {
        .binding => ffi.v8_Global_TakeOver(interface.callbackGlobal(callback)),
        .frame, .holder => own: {
            const handle = interface.callbackHandle(callback) orelse break :own null;
            // Empty: its call has ended, and nothing keeps a borrowed value until then.
            if (comptime builtin.mode == .debug) invariant.assert(callback.owner != .frame or !ffi.v8_Global_IsEmpty(handle), @src());
            break :own ffi.v8_Global_Clone(handle);
        },
    } orelse return JSValue.jsUndefined;
    return realm_entry.owned(@ptrCast(own));
}

/// Tag a callback's handle with the realm whose API is storing it - the
/// current realm: V8 runs an API function in its own context, so a frame
/// target's `onmessage` setter or `addEventListener` is the frame's,
/// whichever realm called it. If that realm's navigable is destroyed, its
/// detach makes the handle weak (protocol_realms) - a listener whose closure
/// reaches the frame must not be a root that keeps the frame forever.
fn tagWithCurrentRealm(isolate: *ffi.Isolate, handle: *ffi.Value) void {
    ffi.v8_Global_TagRealm(handle, ffi.v8_Isolate_CurrentRealmKey(isolate));
}

// ============================================================================
// Lane evt657 (GitHub #665, #657): a callback invoked by one call into V8
// ============================================================================

/// `invokeDirect`'s `R` for a callback whose return type is a promise
/// (`invokeCallbackFunctionToResult`).
const PromiseResult = struct {};

/// `invokeDirect`'s `R` for a callback whose return type is `any` and whose
/// caller looks only whether it returned exactly true or exactly false
/// (engine.CallbackFunction.return_boolean): an event handler. Any other value
/// is answered as undefined, and nothing is kept of it.
const BooleanResult = struct {};

/// What an invocation with result type `R` answers.
fn DirectOutcome(comptime R: type) type {
    return if (R == PromiseResult) ?engine.Owned else if (R == BooleanResult) engine.Returned(JSValue) else engine.Returned(R);
}

/// A normal return, as `BooleanResult`'s caller reads it.
fn returnedBoolean(returned: ffi.ExactBoolean) engine.Returned(JSValue) {
    const value: JSValue = switch (returned) {
        .true => .{ .boolean = true },
        .false => .{ .boolean = false },
        .other => JSValue.jsUndefined,
    };
    return .{ .normal = .{ .value = value, .js = .{ .value = value } } };
}

/// `invokeDirect`'s answer: the invocation's, or null - the generic path
/// runs it, nothing of it done yet.
///
/// NULL IS FOR A CALL THAT RAN NOTHING, always: once v8_Callback_Call or
/// v8_Callback_CallScriptFunction has run anything, the generic path would
/// call the callback a second time. So whether a result TYPE is covered is
/// decided before the call (`directResult`), and a result that cannot be
/// converted after it is an error.
fn DirectAnswer(comptime R: type) type {
    return ?(Error!DirectOutcome(R));
}

/// Whether `invokeDirectIn` has the return type `R`: nothing to convert -
/// `undefined`, or `any`, which is the value as it is - or a promise the call
/// itself makes in the callback's realm.
fn directResult(comptime R: type) bool {
    return R == void or R == JSValue or R == PromiseResult or R == BooleanResult;
}

/// Whether a typed argument tuple converts with no realm entered: platform
/// objects (each its wrapper in its own relevant realm,
/// `support.relevantWrapper`, which enters that realm itself), sequences
/// of them (a new Array of the callback's realm, made in it by the call:
/// `SequenceArguments`), and `any`: a value of the engine's, lent as
/// the handle it is, or a primitive, which has no realm - an event, an
/// observer's records and the observer, a stream's chunk and controller,
/// nothing at all - or a slice of values, whose elements decide at the call
/// (`directValues`). Anything else (a string type, a dictionary, a number
/// type) the generic path converts in the entered callback realm.
fn directArgs(comptime Args: type) bool {
    if (Args == []const JSValue) return true;
    const info = @typeInfo(Args);
    if (info != .@"struct") return false;
    if (info.@"struct".field_types.len > max_direct_arguments) return false;
    inline for (info.@"struct".field_types) |T| if (!directArg(T)) return false;
    return true;
}

fn directArg(comptime T: type) bool {
    if (T == *runtime.Instance or T == ?*runtime.Instance or T == []const *runtime.Instance or T == JSValue) return true;
    if (isWebIdlOpt(T)) return @FieldType(T, "value") == JSValue;
    return isPlatformObjectUnion(T);
}

/// The `this` of a direct call: undefined when it is none of the three.
const DirectThis = struct {
    /// A platform object: its wrapper, found or made (`directReceiver`).
    instance: ?*runtime.Instance = null,
    /// Any other object, by the caller's handle: BORROWED. It goes into
    /// `Receiver.value` only - never `.made`, which `Receiver.release`
    /// disposes, nor `.handed`, which gives it to the call roots - as a lent
    /// argument goes into `ArgumentsWith.pointers` with a value not `made`.
    lent: ?*ffi.Value = null,
    /// The global of the callback's own realm, a WindowProxy for a Window's:
    /// the call takes it from the context it confirmed (a timer's handler).
    global: bool = false,
};

/// The clean up `v8_Callback_Call` runs after the Get of the operation and
/// after the call: `cleanUpAfterCallbackCall` in the callback's realm, as the
/// generic path's callRaw and Get run it.
const DirectCleanUp = struct {
    isolate: *ffi.Isolate,
    context: *ffi.Context,

    fn run(data: ?*anyopaque) callconv(.c) void {
        const self: *DirectCleanUp = @ptrCast(@alignCast(data.?));
        cleanUpAfterCallbackCall(self.isolate, self.context);
    }
};

/// What `v8_Callback_Call` hands Long Animation Frames 4.1 for a function the
/// Get of the operation returned (the callable case records before the call).
const DirectRecord = struct {
    clean_up: DirectCleanUp,
    isolate: *ffi.Isolate,
    realm: Context,
    identifier: []const u8,

    fn record(data: ?*anyopaque, function: *ffi.Value) callconv(.c) void {
        const clean_up: *DirectCleanUp = @ptrCast(@alignCast(data.?));
        const self: *DirectRecord = @fieldParentPtr("clean_up", clean_up);
        protocol_agents.recordTimingInfoForUserCallback(self.isolate, self.realm, self.identifier, function);
    }
};

/// What the caller of "call a user object's operation" found for this call
/// (engine.CallbackInterface.realm and .timing_recorded): none for "invoke a
/// callback function".
const DirectHint = struct {
    realm: ?Context = null,
    timing_recorded: bool = false,
    /// Not a hint: the callback is a script function of `realm`.
    script_function: bool = false,
    /// Not a hint: the caller keeps the wrapper of `this`
    /// (engine.CallbackInterface.this_rooted).
    this_rooted: bool = false,
    /// Not a hint: and of every platform object among the arguments
    /// (engine.CallbackInterface.arguments_rooted).
    arguments_rooted: bool = false,
};

/// WebIDL "call a user object's operation" (3.11, `op` its name) or "invoke
/// a callback function" (3.12, `op` null) whose return takes no conversion
/// (`directResult`), by one
/// call into V8 (v8_Callback_Call): steps 7-12 on locals of one C++ frame,
/// where the generic path entered the caller's realm, entered the callback's
/// twice over (its creation context, once to enter it and once to name its
/// realm), made a Global for each context and for the call's result, and
/// built the arguments in a std::vector - about 8,300 instructions an event
/// listener call, linux-2, main 081f928ea (Blink's generated invoker works
/// on locals: bindings/core/v8/callback_invoke_helper.cc).
///
/// Every step stays, in its order: the callback read once, before any
/// script runs (its realm's id, then the call's own local - so the caller
/// may lend it borrowed from a list that script can change: engine
/// protocol's callUserObjectOperationAs); its realm refused when killed or
/// not fully active (`refusalOf`); the receiver and arguments converted
/// (platform objects: `directArgs`); Long Animation Frames' user callback
/// recorded just before the call; the stored callback context the backup
/// incumbent; the Get of the operation for an object that is not callable,
/// its TypeError; clean up after running script after the Get and after the
/// call, in the callback's realm (`DirectCleanUp`); the report kept for after
/// the invocation (`deferred`).
///
/// Null - the generic path runs everything - for what it does not cover: a
/// return to convert (`directResult`), an argument that needs the callback's
/// realm entered (`directArgs`, `directValues`), a `this` that is a primitive,
/// or the global of a realm the callback is not known to be of, another
/// thread, a realm the context manager does not host, a callback of an
/// isolated world (which is handed that world's wrappers: the generic path
/// reads the converting world from the realm it enters) and, in a Browser
/// that made one, a call whose platform objects the caller does not keep
/// itself (what the call roots keep of an object may then be any world's
/// wrapper), an agent with a stale cached `document` (realm_entry.enter points it
/// again before script runs), a callback that is not callable for 3.12
/// (step 4's undefined is the generic path's).
inline fn invokeDirect(
    comptime R: type,
    comptime identifier: []const u8,
    realm: Context,
    callable: *ffi.Value,
    callback_context: ?Context,
    hint: DirectHint,
    op: ?[]const u8,
    this_arg: engine.CallbackThis,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    deferred: *DeferredReport,
) DirectAnswer(R) {
    return @call(in_line_in_a_release, invokeDirectly, .{ R, identifier, realm, callable, callback_context, hint, op, this_arg, args, behavior, deferred });
}

/// How `invokeDirect` calls its body: in line in a release, as everything
/// between a dispatch and V8 is. A Debug build gives each variable of what is in
/// line a place of its own in the caller's frame, used or not, and an event
/// handler's caller has this body three times beside the call that a nested
/// event takes (`callKnownFunction`): 16 levels of `navigate` handlers did not
/// fit in V8's stack (GitHub #911).
const in_line_in_a_release: std.builtin.CallModifier = if (builtin.mode == .debug) .never_inline else .always_inline;

fn invokeDirectly(
    comptime R: type,
    comptime identifier: []const u8,
    realm: Context,
    callable: *ffi.Value,
    callback_context: ?Context,
    hint: DirectHint,
    op: ?[]const u8,
    this_arg: engine.CallbackThis,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    deferred: *DeferredReport,
) DirectAnswer(R) {
    if (comptime !directResult(R) or !directArgs(@TypeOf(args))) return null;
    if (comptime @TypeOf(args) == []const JSValue) if (!directValues(args)) return null;
    const this: DirectThis = switch (this_arg) {
        .undefined => .{},
        .global_this => .{ .global = true },
        .value => |v| switch (v) {
            .instance => |instance| .{ .instance = instance },
            .handle => .{ .lent = support.handleOf(v) },
            else => return null,
        },
    };
    const isolate = realm_entry.agentOf(realm) orelse return null;
    const record = protocol_agents.fastRecordOf(isolate) orelse return null;
    if (record.stale_document_caches != 0) return null;
    const caller_context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx orelse return null));
    // Every platform object this call hands over is one the caller keeps: it
    // goes to a callback of the main world as the wrapper its own record
    // names, whatever other worlds there are.
    const rooted = (comptime platformObjects(@TypeOf(args))) and hint.this_rooted and hint.arguments_rooted;
    if (!rooted) {
        if (protocol_worlds.realmMayHaveWorlds(realm)) return null;
        if (this.instance) |instance| if (instance.ctx != realm and protocol_worlds.realmMayHaveWorlds(instance.ctx)) return null;
    }
    // 3-5 by the caller's hint (lane evt657 round 3, [ruling evt657-10]):
    // the realm DOM inner invoke found for the listener, with no realm id
    // read and no context looked up here. The call confirms it is the
    // callback's creation context before anything runs (v8_Callback_Call's
    // status 3); a hint it is not, and one this agent does not host, refused
    // or of a realm with isolated worlds, are decided below as with none.
    if (hint.realm) |hinted| hinted: {
        // Its own world, which a realm keeps for good (ContextData.world).
        if (hinted.world != engine.main_world) return null;
        // The same realm as the caller's is known already.
        if (hinted != realm) {
            if (realm_entry.agentOf(hinted) != isolate) break :hinted;
            if (!rooted and protocol_worlds.realmMayHaveWorlds(hinted)) break :hinted;
        }
        const hinted_context: *ffi.Context = @ptrCast(@alignCast(hinted.engine_ctx orelse break :hinted));
        if (refusalOf(record, hinted) != null) break :hinted;
        // `this` is `realm`'s global, which the call takes from the context it
        // confirmed: a timer's window's WindowProxy (lane evt657 round 5).
        if (this.global and hinted != realm) break :hinted;
        if (comptime directResult(R) and directArgs(@TypeOf(args))) {
            const recorded = hint.timing_recorded;
            const how: DirectRealm = if (hint.script_function and !this.global) .{ .script_function = .{ .timing_recorded = recorded, .this_rooted = hint.this_rooted } } else .{ .confirm = .{ .timing_recorded = recorded } };
            const confirmed = invokeDirectIn(R, identifier, isolate, record, caller_context, callable, how, rooted, hinted, hinted_context, callback_context, op, this, args, behavior, deferred) catch |err| return err;
            // An outcome that is itself null (`PromiseResult`) is an answer.
            if (confirmed) |answer| return @as(Error!DirectOutcome(R), answer);
        }
    }
    // The callback is of another realm than the global that is its `this`.
    if (this.global) return null;
    // 3-5. The callback's object, and its associated realm.
    var is_function = false;
    const id = ffi.v8_Callback_RealmId(isolate, callable, &is_function);
    if (id == 0) return null;
    if (op == null and !is_function) return null;
    // The context manager's entry for it, through the record in hand (what
    // context_manager.getByKey answers, with no second record lookup).
    const entry = record.realms.contexts.get(id) orelse return null;
    const callback_realm: Context = &entry.runtime_ctx;
    const context: *ffi.Context = @ptrCast(@alignCast(callback_realm.engine_ctx orelse return null));
    if (callback_realm.world != engine.main_world) return null;
    if (!rooted and callback_realm != realm and protocol_worlds.realmMayHaveWorlds(callback_realm)) return null;
    // Nothing is called, thrown or reported for a refused callback.
    if (refusalOf(record, callback_realm)) |why| return CallbackRealm.refused(isolate, why);
    // Instantiated for what the one call covers only (checked above, at
    // comptime): the generic path's types never reach invokeDirectIn.
    if (comptime directResult(R) and directArgs(@TypeOf(args))) {
        // With no hint to confirm, v8_Callback_Call never answers status 3.
        const found = invokeDirectIn(R, identifier, isolate, record, caller_context, callable, .{ .is_function = is_function }, rooted, callback_realm, context, callback_context, op, this, args, behavior, deferred) catch |err| return err;
        if (found) |answer| return @as(Error!DirectOutcome(R), answer);
        return error.OperationFailed;
    }
    return null;
}

/// How `invokeDirectIn` knows the callback's realm: found by its id, whether
/// it is callable known with it (Long Animation Frames records a callable
/// one before the call), or the caller's hint, for the call to confirm, or
/// known by the caller: the callback is a script function made in it.
const DirectRealm = union(enum) {
    is_function: bool,
    script_function: struct { timing_recorded: bool, this_rooted: bool },
    confirm: struct {
        /// The caller recorded the event listener entry point in this realm:
        /// the user callback one is left out (create script entry point
        /// step 7 would return at once).
        timing_recorded: bool,
    },
};

/// Whether `Args` is a tuple of platform objects and nothing else.
fn platformObjects(comptime Args: type) bool {
    const info = @typeInfo(Args);
    if (info != .@"struct") return false;
    for (info.@"struct".field_types) |T| if (T != *runtime.Instance) return false;
    return true;
}

/// A direct call's `this`, a platform object: its wrapper, from the call
/// roots when a recent hand-off kept it (Receiver.of's), else held for the
/// call and then kept there for the algorithm that made the call. `rooted`:
/// its caller keeps the object's main-world wrapper, so one made here is the
/// call's alone and the call roots are left out of it (`ArgumentsWith.rooted`).
fn directReceiver(isolate: *ffi.Isolate, instance: *runtime.Instance, rooted: bool) Error!Receiver {
    if (rooted) {
        const own = try support.relevantWrapperIn(isolate, instance, engine.main_world);
        return .{ .value = own, .made = own };
    }
    if (dom_algorithm.handedOffHandle(isolate, instance)) |kept| return .{ .value = kept };
    const held = try support.relevantWrapper(isolate, instance);
    return .{ .value = held, .made = held, .handed = instance, .isolate = isolate };
}

/// Debug builds: `lent`, passed as the wrapper `instance` has, is what the
/// generic path would have handed a callback of the main world.
fn checkLent(isolate: *ffi.Isolate, instance: *runtime.Instance, lent: *ffi.Value) void {
    const found = support.relevantWrapperIn(isolate, instance, engine.main_world) catch return;
    defer ffi.v8_Global_Dispose(found);
    invariant.assert(ffi.v8_Value_StrictEquals(lent, found), @src());
}

/// The one call in `callback_realm` (its context `context`), known as `how`
/// says; `rooted`, its caller keeps the wrapper of every platform object it
/// hands over. Null - nothing ran - when `how` is a hint the call did not
/// confirm, and for nothing else (`DirectAnswer`).
fn invokeDirectIn(
    comptime R: type,
    comptime identifier: []const u8,
    isolate: *ffi.Isolate,
    record: *protocol_agents.AgentRecord,
    caller_context: *ffi.Context,
    callable: *ffi.Value,
    how: DirectRealm,
    rooted: bool,
    callback_realm: Context,
    context: *ffi.Context,
    callback_context: ?Context,
    op: ?[]const u8,
    this: DirectThis,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    deferred: *DeferredReport,
) Error!?DirectOutcome(R) {
    const records = record.hooks.recordTimingInfoForUserCallback != null;
    const timing_recorded = switch (how) {
        .is_function => false,
        .confirm => |c| c.timing_recorded,
        .script_function => |s| s.timing_recorded,
    };
    // `this`, whose wrapper the caller keeps, is passed as the wrapper it has
    // (`support.lentWrapper`): read once the arguments are made, with nothing
    // that allocates between here and the call's own locals - an entry point
    // recorded for this call would.
    const lend_this = switch (how) {
        .script_function => |s| s.this_rooted and (timing_recorded or !records),
        else => false,
    };
    var receiver: Receiver = .{ .value = this.lent };
    defer receiver.release();
    // 11 (3.11) / 10 (3.12). The arguments (`directArgs`).
    var js_args: DirectArguments(@TypeOf(args)) = .{};
    defer js_args.release();
    // And the arguments with it, when the caller keeps theirs too and each
    // object has its wrapper: two reads, and nothing made. An object that has
    // none is given one, which allocates: then every wrapper is the call's
    // own.
    const lend_all = (comptime platformObjects(@TypeOf(args))) and lend_this and rooted and lent: {
        const wrapper = support.lentWrapper(this.instance orelse break :lent false) orelse break :lent false;
        if (!js_args.lend(args)) break :lent false;
        receiver.value = wrapper;
        break :lent true;
    };
    if (!lend_all) {
        if (!lend_this) if (this.instance) |instance| {
            receiver = try directReceiver(isolate, instance, rooted);
        };
        if (comptime platformObjects(@TypeOf(args))) js_args.rooted = rooted;
        try js_args.convertTuple(isolate, context, args);
        if (lend_this) if (this.instance) |instance| {
            receiver = if (support.lentWrapper(instance)) |wrapper| .{ .value = wrapper } else try directReceiver(isolate, instance, rooted);
        };
    }
    if (comptime builtin.mode == .debug) {
        if (lend_this and receiver.made == null) if (this.instance) |instance| checkLent(isolate, instance, receiver.value.?);
        if (comptime platformObjects(@TypeOf(args))) if (lend_all) {
            inline for (@typeInfo(@TypeOf(args)).@"struct".field_names, 0..) |name, i| checkLent(isolate, @field(args, name), js_args.pointers[i]);
        };
    }
    var recording: DirectRecord = .{
        .clean_up = .{ .isolate = isolate, .context = context },
        .isolate = isolate,
        .realm = callback_realm,
        .identifier = identifier,
    };
    // Long Animation Frames 4.1, just before the call: a callable callback
    // here (nothing fails between this and the call, whose clean up finishes
    // what it opens - [ruling geo2-24]), or by v8_Callback_Call for a hinted
    // callback, whose callability this does not know (`record_callable`); a
    // function the Get returned, by v8_Callback_Call once it has it. Left
    // out entirely where the caller recorded the event listener entry point
    // for this realm, which the call has confirmed (lane evt657 round 3).
    switch (how) {
        .is_function => |is_function| if (is_function) protocol_agents.recordTimingInfoForUserCallback(isolate, callback_realm, identifier, callable),
        .script_function => if (records and !timing_recorded) protocol_agents.recordTimingInfoForUserCallback(isolate, callback_realm, identifier, callable),
        .confirm => {},
    }
    // A call made below other script, or inside a microtask checkpoint, has
    // nothing to clean up (`cleanUpAfterCallbackCall`), and whether it is one
    // is asked once, before the call: every count it is read from is a depth
    // of this stack, back to what it is now when the call returns, whatever
    // the callback did.
    const nested = nestedCallbackCall(isolate);
    const operation = op orelse "";
    const argv = js_args.slice();
    var call: ffi.CallbackCall = .{
        .isolate = isolate,
        .callable = callable,
        .incumbent = if (callback_context) |c| (if (c.engine_ctx) |engine_ctx| @ptrCast(@alignCast(engine_ctx)) else null) else null,
        .receiver = receiver.value,
        .argv = argv.ptr,
        .argc = @intCast(argv.len),
        .op_len = @intCast(operation.len),
        .op = operation.ptr,
        .data = &recording.clean_up,
        .record_function = if (records and !timing_recorded) &DirectRecord.record else null,
        .clean_up = if (nested) null else &DirectCleanUp.run,
        .want_result = if (R == PromiseResult) 2 else if (R == BooleanResult) 3 else @intFromBool(R == JSValue),
        .expected_context = if (how == .is_function) null else context,
        .record_callable = @intFromBool(how == .confirm and records and !timing_recorded),
        .receiver_is_global = @intFromBool(this.global),
    };
    const has_sequence = comptime sequenceAt(@TypeOf(args)) != null;
    if (has_sequence) js_args.give(&call);
    defer if (has_sequence) js_args.took(&call);
    if (how == .script_function) {
        // The backup incumbent is seen while no script function newer than it
        // is on the stack (HTML "incumbent settings object"; V8's
        // Isolate::GetIncumbentContextSlow compares the topmost script frame
        // with the scope's place on the stack). Here the callback is that
        // function for as long as the entry is there, and a nested call's
        // clean up runs nothing: no one can see it. The outermost call keeps
        // it - its microtask checkpoint runs with it, as it did.
        if (nested) call.incumbent = null;
        ffi.v8_Callback_CallScriptFunction(&call);
    } else ffi.v8_Callback_Call(&call);
    // 3: the hint was not the callback's realm - nothing ran.
    if (call.status == 3) return null;
    if (builtin.mode == .debug) {
        record.read_path_counts.callback_one_call_invokes += 1;
        if (how == .confirm) record.read_path_counts.callback_realm_hints += 1;
        if (how == .script_function) record.read_path_counts.callback_script_functions += 1;
        if (nested) record.read_path_counts.callback_clean_ups_skipped += 1;
        if (lend_this and receiver.value != null and receiver.made == null) record.read_path_counts.callback_receivers_lent += 1;
        if (lend_all) record.read_path_counts.callback_arguments_lent += 1;
        if (timing_recorded) record.read_path_counts.callback_timing_skips += 1;
        if (call.context_was_entered != 0) record.read_path_counts.callback_context_reentries_skipped += 1;
    }
    switch (call.status) {
        0 => {
            // The promise, made in the callback's realm by the call, or none.
            if (R == PromiseResult) return @as(DirectOutcome(R), if (call.value) |promise| support.owned(promise) else null);
            if (R == BooleanResult) return @as(DirectOutcome(R), returnedBoolean(call.returned));
            // The value returned, or none for undefined.
            if (R == JSValue) {
                const returned: engine.Owned = if (call.value) |value| support.owned(value) else .{ .value = JSValue.jsUndefined };
                return .{ .normal = .{ .value = returned.borrow(), .js = returned } };
            }
            if (call.value) |value| ffi.v8_Global_Dispose(value);
            return .{ .normal = .{ .value = {}, .js = .{ .value = JSValue.jsUndefined } } };
        },
        // Never a promise's: what is thrown rejects it, with status 0.
        1 => {
            if (R == PromiseResult) return error.OperationFailed;
            return try finishTyped(if (R == BooleanResult) JSValue else R, .{ .thrown = .{ .value = call.value.?, .site = call.site } }, caller_context, callback_realm, behavior, deferred);
        },
        2 => return terminated(isolate),
        else => return error.OperationFailed,
    }
}

/// Whether `Args` is one platform object and nothing else: an EventListener's.
fn onePlatformObject(comptime Args: type) bool {
    return platformObjects(Args) and @typeInfo(Args).@"struct".field_types.len == 1;
}

/// Whether `R` is an integer type that `callKnownFunction` reads of what the
/// callback returns: NodeFilter's, the only callback type with one.
fn integerResult(comptime R: type) bool {
    return R == u16;
}

/// Whether a call's arguments, as `directTuple` gives them, can be none: a
/// callback type with no argument, or one whose only one is variadic
/// (`Function`), which then has none at run time.
fn mayBeNoArguments(comptime Args: type) bool {
    return Args == []const JSValue or (@typeInfo(Args) == .@"struct" and @typeInfo(Args).@"struct".field_types.len == 0);
}

/// Whether `Args` is an observer's callback's: a sequence of platform objects,
/// and one object after it.
fn observerArguments(comptime Args: type) bool {
    const info = @typeInfo(Args);
    if (info != .@"struct" or info.@"struct".field_types.len != 2) return false;
    return info.@"struct".field_types[0] == []const *runtime.Instance and info.@"struct".field_types[1] == *runtime.Instance;
}

/// The platform object a callback is called on, or null for another `this`.
fn platformObjectOf(this_arg: engine.CallbackThis) ?*runtime.Instance {
    return switch (this_arg) {
        .value => |value| switch (value) {
            .instance => |instance| instance,
            else => null,
        },
        else => null,
    };
}

/// The answer of a callback whose `any` nobody reads
/// (engine.CallbackFunction.return_unread), called as one that returns
/// nothing.
fn unreadAnswer(answer: Error!engine.Returned(void)) Error!engine.Returned(JSValue) {
    return switch (try answer) {
        .normal => .{ .normal = .{ .value = JSValue.jsUndefined, .js = .{ .value = JSValue.jsUndefined } } },
        .throw => |thrown| .{ .throw = thrown },
    };
}

/// What `callKnownFunction`'s caller knows of the callback: a script function
/// (`script_function`) made in `realm`.
const KnownFunction = struct {
    realm: Context,
    /// CallbackInterface.timing_recorded.
    timing_recorded: bool,
    /// The IDL callback's identifier, for Long Animation Frames 4.1.
    identifier: []const u8,
};

/// `callKnownFunction`'s `this` for a callback that is an object of a script's
/// (engine.CallbackInterface.script_object): the callable itself, whose
/// operation `name` is read of it and called.
const KnownOperation = struct {
    name: []const u8,
    /// The stored callback context.
    incumbent: ?Context,
};

/// `callKnownFunction`'s `args` for a callback whose arguments are primitive
/// values that its call into V8 makes: a text, null, undefined, a boolean, a
/// number. BORROWED for the call.
const KnownValues = struct {
    values: []const JSValue,

    /// Whether the call has room for `values`, and each is such a value.
    fn takes(values: []const JSValue) bool {
        if (values.len > ffi.KnownValuesCall.capacity) return false;
        for (values) |value| switch (value) {
            .undefined, .null, .boolean, .number, .string => {},
            .handle, .instance => return false,
        };
        return true;
    }

    /// `values` as the call reads them, in `made`; null when one is a text
    /// that the call does not take (string_caches.known).
    fn of(self: KnownValues, isolate: *ffi.Isolate, made: *[ffi.KnownValuesCall.capacity]ffi.KnownValue) ?[]const ffi.KnownValue {
        for (self.values, 0..) |value, i| made[i] = switch (value) {
            .undefined => .{ .kind = .undefined },
            .null => .{ .kind = .null },
            .boolean => |boolean| .{ .kind = if (boolean) .true else .false },
            .number => |number| .{ .kind = .number, .of = .{ .number = number } },
            .string => |string| if (string.data.len == 0) .{ .kind = .ascii, .of = .{ .bytes = "" } } else string_caches.known(isolate, string.data, made[0..i]) orelse return null,
            .handle, .instance => return null,
        };
        return made[0..self.values.len];
    }
};

/// The sequence argument of `callKnownFunction`, made by its call into V8 once
/// the callback's realm is entered (ffi.KnownObserverCall.wrap; WebIDL 3.2.27).
const KnownSequence = struct {
    isolate: *ffi.Isolate,
    objects: []const *runtime.Instance,
    known: KnownFunction,
    callable: *ffi.Value,

    /// The wrapper of the object at `index`, whose realm is entered: made
    /// here, for most are handed to script for the first time. The call has a
    /// handle of it before it asks for the next. Null: it could not be made,
    /// and the call fails, as `sequenceOfPlatformObjects` says.
    fn wrap(data: ?*anyopaque, index: i32) callconv(.c) ?*ffi.Value {
        const self: *KnownSequence = @ptrCast(@alignCast(data.?));
        const storage = self.known.realm.getV8WrapperCacheStorage() orelse return null;
        const cache: *@import("wrapper_cache.zig").WrapperCache = @ptrCast(@alignCast(storage));
        // A cache being torn down takes no more (`support.relevantWrapperIn`).
        if (cache.is_tearing_down) return null;
        const conversions = @import("conversions.zig");
        const object = self.objects[@intCast(index)];
        if (conversions.plainWrapper(self.isolate, object)) |wrapper| return wrapper;
        const wrapper = conversions.instanceToV8InWorld(self.isolate, object, engine.main_world) catch return null;
        if (!ffi.v8_Value_IsUndefined(wrapper)) return wrapper;
        // No template for its interface: undefined, this call's to let go of.
        ffi.v8_Global_Dispose(wrapper);
        return null;
    }

    fn record(data: ?*anyopaque) callconv(.c) void {
        const self: *KnownSequence = @ptrCast(@alignCast(data.?));
        protocol_agents.recordTimingInfoForUserCallback(self.isolate, self.known.realm, self.known.identifier, self.callable);
    }
};

/// `invokeDirect` for a callback its caller knows: a script function of a
/// realm of the main world, called while script is running below or inside a
/// microtask checkpoint, on an object, and with an argument or none, whose
/// wrappers the caller keeps (`this_rooted`, `arguments_rooted`). A listener
/// that script's own dispatchEvent() calls is the most frequent one; a custom
/// element reaction, an observer's delivery and an event handler are others
/// (`R`: nothing read of what it returns, or `BooleanResult`), and a node
/// filter (`integerResult`). Then nothing is left of the steps but the
/// questions whose answers script can have changed since the last call, the read
/// of each wrapper and the call: no clean up after it (the stack is not empty),
/// no backup incumbent (the function is its own), nothing converted, held or
/// handed on. Every one of these a call of
/// `invokeDirectIn` found and passed on in a struct of 22 fields: 550 of the
/// 3,280 instructions a listener call took in the published dispatch row (lane
/// evt657 round 9, GitHub #657).
///
/// `args` is a tuple: of nothing, of one platform object, or of a sequence of
/// them and one after it, whose Array the call makes - or a KnownValues.
/// `this` is the platform object the function is called on, or a KnownOperation:
/// the callable is an object then, and what is said of a function here holds for
/// what the call finds it to have; or nothing (`{}`), for undefined. What a call
/// has none of is not compiled into it: the listener's is the one that counts.
///
/// A filter's argument may be a node script has not seen: its wrapper is made
/// here, and held by the call alone (`support.wrapperIn`).
///
/// Null - nothing ran, and `invokeDirect` decides - when any of it does not
/// hold.
inline fn callKnownFunction(
    comptime R: type,
    realm: Context,
    callable: *ffi.Value,
    known: KnownFunction,
    this: anytype,
    args: anytype,
    behavior: engine.ExceptionBehavior,
    deferred: *DeferredReport,
) DirectAnswer(R) {
    const has_values = comptime @TypeOf(args) == KnownValues;
    const arity = comptime if (has_values) 0 else @typeInfo(@TypeOf(args)).@"struct".field_types.len;
    const has_sequence = comptime arity == 2;
    const has_operation = comptime @TypeOf(this) == KnownOperation;
    const has_this = comptime !has_operation and @TypeOf(this) != void;
    const integer = comptime integerResult(R);
    comptime std.debug.assert(R == void or ((R == BooleanResult or integer) and !has_sequence));
    comptime std.debug.assert(!has_operation or ((R == void or integer) and arity == 1));
    comptime std.debug.assert(has_this or has_operation or integer);
    const callback_realm = known.realm;
    if (callback_realm.world != engine.main_world) return null;
    const isolate = realm_entry.agentOf(realm) orelse return null;
    if (callback_realm != realm and realm_entry.agentOf(callback_realm) != isolate) return null;
    // The agent's record as `fastRecordOf` finds it, and its queue beside it:
    // the call is a nested one (`nestedCallbackCall`).
    if (ffi.v8_Isolate_GetCurrent() != isolate) return null;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const record: *protocol_agents.AgentRecord = @ptrCast(@alignCast(storage.agent_record orelse return null));
    const queue = storage.deferred_teardown orelse return null;
    if (queue.algorithm_depth <= 1 and outermostCallbackCall(isolate)) return null;
    if (record.stale_document_caches != 0) return null;
    const caller_context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx orelse return null));
    const context: *ffi.Context = @ptrCast(@alignCast(callback_realm.engine_ctx orelse return null));
    if (refusalOf(record, callback_realm) != null) return null;
    // The values' texts, before anything of the call is recorded or read: a
    // String the table takes in is made here.
    var made: if (has_values) [ffi.KnownValuesCall.capacity]ffi.KnownValue else void = undefined;
    const values = if (comptime has_values) args.of(isolate, &made) orelse return null else {};
    // Long Animation Frames 4.1, just before the call, unless the caller says
    // it is a no-op. It may allocate, so the wrappers are read after it - and
    // before it, for a call that does not go this way records its own.
    // The Array of a sequence may allocate, and fail: with one, the call
    // records it itself, after it has made that.
    const records = !known.timing_recorded and record.hooks.recordTimingInfoForUserCallback != null;
    // An object's is recorded with the function it turns out to have: the
    // general way does.
    if (comptime has_operation) if (records) return null;
    const recorded = records and !has_sequence;
    if (recorded) {
        if (comptime has_this) if (support.lentWrapper(this) == null) return null;
        if (comptime arity == 1) if ((if (comptime integer) support.wrapperIn(isolate, realm, args[0]) else support.lentWrapper(args[0])) == null) return null;
        protocol_agents.recordTimingInfoForUserCallback(isolate, callback_realm, known.identifier, callable);
    }
    // Last, with nothing between here and the call's own locals that
    // allocates on V8's heap (`support.lentWrapper`).
    var call: ffi.KnownCall = .{
        .isolate = isolate,
        .function = callable,
        .context = context,
        .receiver = if (comptime !has_this) callable else support.lentWrapper(this) orelse return if (recorded) error.OperationFailed else null,
        .argument = if (comptime arity == 0) null else (if (comptime integer) support.wrapperIn(isolate, realm, args[0]) else support.lentWrapper(args[arity - 1])) orelse return if (recorded) error.OperationFailed else null,
    };
    if (comptime builtin.mode == .debug) {
        if (comptime has_this) checkLent(isolate, this, call.receiver);
        if (comptime arity != 0) checkLent(isolate, args[arity - 1], call.argument.?);
    }
    const status = if (comptime has_sequence) called: {
        // The handles above are the call's locals before it wraps the first.
        var sequence: KnownSequence = .{ .isolate = isolate, .objects = args[0], .known = known, .callable = callable };
        var observer: ffi.KnownObserverCall = .{
            .call = call,
            .sequence_len = @intCast(sequence.objects.len),
            .wrap = &KnownSequence.wrap,
            // Once nothing can fail before the call ([ruling geo2-24]).
            .record = if (records) &KnownSequence.record else null,
            .data = &sequence,
        };
        const answered = ffi.v8_Callback_CallKnownObserver(&observer);
        call = observer.call;
        break :called answered;
    } else if (comptime has_operation) called: {
        var object: ffi.KnownObjectCall = .{
            .call = call,
            .op = this.name.ptr,
            .op_len = @intCast(this.name.len),
            .incumbent = if (this.incumbent) |incumbent| @ptrCast(@alignCast(incumbent.engine_ctx)) else null,
        };
        const answered = if (comptime integer) ffi.v8_Callback_CallKnownObjectFilter(&object) else ffi.v8_Callback_CallKnownObject(&object);
        call = object.call;
        break :called answered;
    } else if (comptime has_values) called: {
        var given: ffi.KnownValuesCall = .{ .call = call, .count = @intCast(values.len), .values = values.ptr };
        const answered = ffi.v8_Callback_CallKnownValues(&given);
        call = given.call;
        break :called answered;
    } else if (comptime integer) ffi.v8_Callback_CallKnownFilter(&call) else if (R == BooleanResult) ffi.v8_Callback_CallKnownHandler(&call) else ffi.v8_Callback_CallKnownFunction(&call);
    if (comptime builtin.mode == .debug) if (status >= 0) {
        const counts = &record.read_path_counts;
        counts.callback_known_calls += 1;
        counts.callback_one_call_invokes += 1;
        if (comptime !has_operation) counts.callback_script_functions += 1;
        counts.callback_clean_ups_skipped += 1;
        if (comptime has_this) counts.callback_receivers_lent += 1;
        if (comptime arity != 0) counts.callback_arguments_lent += 1;
        if (known.timing_recorded) counts.callback_timing_skips += 1;
        if (call.context_was_entered != 0) counts.callback_context_reentries_skipped += 1;
    };
    if (status == 0) {
        if (comptime R == BooleanResult) return returnedBoolean(@fromBackingInt(@intCast(call.returned)));
        // WebIDL ConvertToInt's last steps: the number modulo 2 to the type's
        // bits, which are ToInt32's low ones.
        return .{ .normal = .{ .value = if (comptime integer) @truncate(@as(u32, @bitCast(call.returned))) else {}, .js = .{ .value = JSValue.jsUndefined } } };
    }
    return switch (status) {
        1 => finishTyped(if (R == BooleanResult) JSValue else R, .{ .thrown = .{ .value = call.thrown.?, .site = call.site } }, caller_context, callback_realm, behavior, deferred),
        2 => terminated(isolate),
        else => error.OperationFailed,
    };
}

/// `CallbackRealm.refusal` for a realm named by id (`invokeDirect`), the
/// agent's record in hand (memoryLimitExceeded's).
inline fn refusalOf(record: *protocol_agents.AgentRecord, realm: Context) ?Error {
    if (record.memory_limit.isExceeded()) return error.ScriptAborted;
    if (!CallbackRealm.realmRunnable(realm)) return CallbackRealm.whyNot(realm);
    return null;
}
