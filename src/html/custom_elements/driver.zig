//! HTML §4.13.6: select the relevant agent and invoke its queued reactions.
const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");
const callbacks = @import("callbacks");
const dom = @import("dom");
const interfaces = @import("interfaces");
const core = @import("html_core");
const infra = @import("infra");
const ce = dom.custom_elements;
pub const AgentState = ce.AgentState;
pub const Definition = ce.Definition;
pub const Reaction = ce.Reaction;
pub const CallbackType = ce.CallbackType;

/// The custom element reactions state of the similar-origin window agent
/// `realm` is in (HTML: "each similar-origin window agent has a custom element
/// reactions stack" and its backup element queue), made on first use:
/// [window_agent_microtask_queues] each window agent's own (html
/// AgentHost.customElementsOf; lane mtq1, GH #162), since its backup queue's
/// microtask goes into that window agent's own microtask queue. Blink:
/// CustomElementReactionStack, a Supplement<Agent>.
pub fn stateForRealm(realm: runtime.Context) ?*AgentState {
    const host: *core.agent_host.AgentHost = @import("dom").agent_hosts.ofOwnAgent(realm) orelse return null;
    const window_agent = host.windowAgentOfRealm(realm.window_agent_state, dom.mutation_observer_algorithms.windowAgentKeyOf(realm)) orelse return &host.custom_elements;
    return &window_agent.custom_elements;
}

/// `stateForRealm`, made by nothing: for a teardown that only takes
/// something out.
fn existingStateForRealm(realm: runtime.Context) ?*AgentState {
    const host: *core.agent_host.AgentHost = @import("dom").agent_hosts.ofOwnAgent(realm) orelse return null;
    return host.existingCustomElementsOf(dom.mutation_observer_algorithms.windowAgentKeyOf(realm));
}

pub fn hasDefinitions(realm: runtime.Context) bool {
    return (stateForRealm(realm) orelse return false).definition_count != 0;
}

pub fn pushConstructor(realm: runtime.Context, definition: *Definition) !*AgentState {
    const state = stateForRealm(realm) orelse return error.InvalidStateError;
    // A definition that outlived its registry has none to construct with
    // (Definition.setRegistry: teardown order only).
    const registry = definition.liveRegistry() orelse return error.InvalidStateError;
    const constructor = try engine.retainValue(realm, definition.constructorValue());
    errdefer constructor.release();
    const registry_root = try engine.retainValue(realm, .{ .instance = registry });
    errdefer registry_root.release();
    try state.pushConstructor(.{ .constructor = constructor, .registry = registry, .registry_root = registry_root, .realm = realm });
    return state;
}

pub fn activeRegistry(realm: runtime.Context, constructor: runtime.JSValue) ?*runtime.Instance {
    const state = stateForRealm(realm) orelse return null;
    var index = state.active_constructors.len;
    while (index != 0) {
        index -= 1;
        const entry = state.active_constructors.get(index).?;
        const held = entry.constructor orelse continue;
        if (engine.sameValue(realm, held.value, constructor)) return entry.registry;
    }
    return null;
}

fn relevantRealm(instance: ?*runtime.Instance) ?runtime.Context {
    return if (instance) |object| object.ctx else engine.currentRealm();
}

pub fn begin(instance: ?*runtime.Instance) runtime.CEReactions.Scope {
    const realm = relevantRealm(instance) orelse return .{};
    const agent = realm.agent orelse return .{};
    const state = stateForRealm(realm) orelse return .{};
    state.begin();
    return .{ .agent = agent, .scopes = &state.queues.scopes };
}

pub fn end(scope: runtime.CEReactions.Scope) void {
    // The state the scope was counted in (`begin`, and ContextData.reaction_scopes, which the Window sets to the same field).
    const state = ce.stateOfScopes(scope.scopes orelse return);
    // [CEReactions] step 3 invokes even after abrupt completion. Empty queues
    // make no exception operation, which is the common no-definition path.
    if (!state.hasCurrentQueue()) {
        state.end({}, invokeReaction);
        return;
    }
    // Neither the receiver nor any realm survives by assumption. The engine
    // suspends the agent's pending exception while the popped queue invokes.
    const agent = scope.agent orelse invariant.fail(@src(), "a scope that runs reactions has an agent");
    var current: CurrentQueue = .{ .state = state };
    engine.withPendingExceptionSetAside(agent, CurrentQueue.invoke, &current) catch {
        // [CEReactions] step 3 pops the scope once, whatever its reactions
        // did (Blink: ~CEReactionsScope calls
        // CustomElementReactionStack::PopInvokingReactions once, then
        // rethrows what its v8::TryCatch holds - ce_reactions_scope.cc). The
        // closure pops it when it runs, so only a closure that did not run
        // leaves the pop to this path: GH #468, where a termination that began
        // in a reaction came back as an error after the closure had popped,
        // and this popped again - the open-scope assertion at depth 1, the
        // enclosing scope's queue at depth 2.
        if (current.popped) return;
        // NotSupported/termination before the closure: pop without script
        // and defer the elements until the exception unwinds.
        const schedule = state.deferCurrent() catch return;
        if (schedule) engine.queueMicrotask(agent, runBackup, state) catch state.cancelBackup();
    };
}

/// [CEReactions] for the attribute that a direct writer changed (dom.custom_elements.OwedChange), from the writer's exit: the
/// element's one reaction is invoked as step 3 would, with nothing before it and the member's element queue the current one.
/// What the callback enqueues outside of any [CEReactions] member of its own joins that queue, and is invoked after it, as it
/// would be after a reaction of the queue's (reactions.zig `end`). The writer returned, so no exception is pending.
pub fn settle(scopes: *infra.ReactionScopes) void {
    const waiting = &ce.stateOfScopes(scopes).waiting;
    const change = waiting.owed orelse invariant.fail(@src(), "a stack that is settled has a change that owes its reaction");
    waiting.owed = null;
    defer change.release();
    const element = change.node.instance();
    // A realm that ended runs no script (agent.zig's Dispatcher).
    if (!element.ctx.hasEngine()) return;
    const queue = dom.refcount_teardown.queueOf(element) orelse return;
    var kept: ce.OwedChange.Kept = .{ .change = &change };
    kept.begin(waiting, queue);
    defer kept.end(waiting, queue);
    const scope: runtime.CEReactions.Scope = .{ .agent = element.ctx.agent, .scopes = scopes };
    scopes.depth += 1;
    defer runtime.CEReactions.end(scope);
    // Null: the registry the definition was in went with its functions.
    const callback = asCalled(change.definition.lifecycleCallback(.attribute_changed) orelse return, change.definition, .attribute_changed, element);
    const arguments = attributeArguments(change.local_name, change.oldValue(), change.newValue(), null);
    invokeCallback(element, &callback, &arguments);
}

/// The current element queue, invoked and popped by the closure
/// withPendingExceptionSetAside runs; `popped` says whether it ran.
const CurrentQueue = struct {
    state: *AgentState,
    popped: bool = false,

    fn invoke(data: ?*anyopaque) void {
        const self: *CurrentQueue = @ptrCast(@alignCast(data orelse return));
        self.popped = true;
        self.state.end({}, invokeReaction);
    }
};

/// A queued element's record holds it by count (`ce.QueuedElement`).
fn acquireRoot(_: void, element: *runtime.Instance) !ce.QueuedElement {
    return ce.QueuedElement.take(element);
}

fn enqueue(state: *AgentState, element: *runtime.Instance, reaction: Reaction) !void {
    const schedule = try state.enqueue({}, element, element.ctx, reaction, acquireRoot);
    ce.markEnqueued(element);
    if (!schedule) return;
    if (element.ctx.agent == null) invariant.fail(@src(), "an element that enqueues a reaction has an agent");
    // [window_agent_microtask_queues] In the element's window agent's queue
    // (engine.queueAgentMicrotask): the backup element queue is that agent's.
    engine.queueAgentMicrotask(element.ctx, runBackup, state) catch {
        // No microtask was accepted. Drop the queued work; it must not stay
        // held on a queue that no future checkpoint will visit.
        state.cancelBackup();
    };
}

fn runBackup(data: ?*anyopaque) void {
    const state: *AgentState = @ptrCast(@alignCast(data orelse return));
    state.invokeBackup({}, invokeReaction);
}

/// An Instance return is not a wrapper root. Bridge the owned constructor
/// result across CEReactions.end and the binding's return conversion. Takes
/// value on EVERY exit. A separate Owned cannot end a built-in's activity hold.
pub fn takeReturnedValue(realm: runtime.Context, value: engine.Owned) !void {
    var accepted = false;
    defer if (!accepted) value.release();
    const state = stateForRealm(realm) orelse return error.InvalidStateError;
    if (realm.agent == null) return error.InvalidStateError;
    const schedule = try state.returns.append(realm, value);
    accepted = true;
    if (schedule) engine.queueAgentMicrotask(realm, releaseReturns, state) catch |err| {
        // No callback can release this list. Drop every accepted root now and
        // reject the operation instead of exposing an unrooted Instance result.
        state.returns.releaseAll();
        return err;
    };
}

fn releaseReturns(data: ?*anyopaque) void {
    const state: *AgentState = @ptrCast(@alignCast(data orelse return));
    state.returns.releaseAll();
}

pub fn clearRealm(realm: runtime.Context) void {
    const state = existingStateForRealm(realm) orelse return;
    state.waiting.clearRealm(realm);
    state.clearRealm(realm);
}

pub fn clearElement(element: *runtime.Instance) void {
    const state = existingStateForRealm(element.ctx) orelse return;
    state.clearElement(element);
}

pub fn cancelElement(element: *runtime.Instance) void {
    // endAgent may already have forgotten its host during final collection.
    const state = existingStateForRealm(element.ctx) orelse return;
    state.cancelElement(element);
}

/// Mutation hooks enqueue callbacks only for custom elements. Upgrade's
/// pre-construction callbacks use enqueueCallback with the definition directly.
pub fn callbackFromMutation(element: *runtime.Instance, kind: CallbackType, args: Reaction.CallbackArgs) void {
    const data = ce.get(element) orelse return;
    if (data.state != .custom) return;
    enqueueCallback(element, data.definition orelse return, kind, args) catch {};
}

pub fn enqueueCallback(element: *runtime.Instance, definition: *Definition, kind: CallbackType, args: Reaction.CallbackArgs) !void {
    // Enqueue a callback reaction steps 1–2: select the callback, or for a
    // missing connectedMoveCallback enqueue disconnected then connected.
    if (kind == .connected_move and definition.lifecycle_callbacks.connectedMoveCallback == null) {
        try enqueueCallback(element, definition, .disconnected, .none);
        return enqueueCallback(element, definition, .connected, .none);
    }
    if (definition.lifecycleCallback(kind) == null) return;
    // Step 3.
    if (kind == .attribute_changed and !definition.observes(args.attribute_changed.local_name)) return;
    const state = stateForRealm(element.ctx) orelse return;
    var reaction = try Reaction.initCallback(state.allocator, element.ctx, definition, kind, args);
    errdefer reaction.deinit();
    try enqueue(state, element, reaction);
}

pub fn enqueueUpgrade(element: *runtime.Instance, definition: *Definition) !void {
    const state = stateForRealm(element.ctx) orelse return;
    var reaction = Reaction.initUpgrade(definition);
    errdefer reaction.deinit();
    try enqueue(state, element, reaction);
}

/// `function`, `definition`'s callback for `kind`, as its call for `element` wants it.
fn asCalled(function: engine.CallbackFunction, definition: *const Definition, kind: CallbackType, element: *runtime.Instance) engine.CallbackFunction {
    var callback = function;
    // What the engine's one call asks first: the function is most often of the element's own realm, and nobody looks at what
    // a lifecycle callback returns. One that a script wrote is known to be of the realm that made it.
    callback.realm = element.ctx;
    callback.return_unread = true;
    if (definition.script_functions.contains(kind)) if (callback.context) |own| {
        callback.realm = own;
        callback.script_function = true;
    };
    // The element's record keeps its wrapper, through every collection, until no reaction of the agent runs or waits
    // (agent.zig releaseRecords, dom.custom_elements.Waiting), and `settle` that of a change that has none.
    callback.this_rooted = true;
    return callback;
}

/// attributeChangedCallback's arguments.
fn attributeArguments(local_name: []const u8, old_value: ?[]const u8, new_value: ?[]const u8, namespace: ?[]const u8) [4]runtime.JSValue {
    return .{ runtime.JSValue.fromStringRef(local_name), stringOrNull(old_value), stringOrNull(new_value), stringOrNull(namespace) };
}

fn invokeReaction(_: void, element: *runtime.Instance, reaction: *Reaction) void {
    const kind = reaction.callback orelse return invokeUpgrade(element, reaction.definition);
    // Null: the registry the definition was in went with its functions.
    const callback = asCalled(reaction.callbackFunction() orelse return, reaction.definition, kind, element);
    var arguments: [4]runtime.JSValue = undefined;
    const args = switch (kind) {
        .connected, .disconnected, .connected_move, .form_reset => arguments[0..0],
        .adopted => blk: {
            const values = reaction.adoptedValues() orelse return;
            arguments[0] = values[0];
            arguments[1] = values[1];
            break :blk arguments[0..2];
        },
        .attribute_changed => blk: {
            const attribute = reaction.attributeChange() orelse return;
            arguments = attributeArguments(attribute.local_name, attribute.old_value, attribute.new_value, attribute.namespace);
            break :blk arguments[0..4];
        },
        .form_associated => blk: {
            arguments[0] = reaction.formValue();
            break :blk arguments[0..1];
        },
        .form_disabled => blk: {
            arguments[0] = .{ .boolean = reaction.disabled };
            break :blk arguments[0..1];
        },
        .form_state_restore => blk: {
            arguments[0] = reaction.formValue();
            arguments[1] = runtime.JSValue.fromStringRef(@tagName(reaction.restoreMode()));
            break :blk arguments[0..2];
        },
    };
    invokeCallback(element, &callback, args);
}

/// Invoke reactions step 1.2.2: "Invoke callback with reaction's
/// arguments and "report", and callback this value set to
/// element" - a lifecycle callback is a Function, its arguments
/// its `any...` (the generated invoker). WebIDL invocation reports
/// a callback exception in its own realm and continues with the
/// next reaction.
fn invokeCallback(element: *runtime.Instance, callback: *const engine.CallbackFunction, args: []const runtime.JSValue) void {
    const allocator = element.ctx.allocator;
    const returned = callbacks.call.Function.invoke(element.ctx, callback, .{ .value = .{ .instance = element } }, .{ .arguments = args }, .{
        .report = .{ .report = reportException, .host = element.ctx },
    }, allocator) catch return;
    switch (returned) {
        .normal => |held| held.release(allocator),
        .throw => |thrown| thrown.release(),
    }
}

/// Invoke reactions step 1.2.1, an upgrade reaction: "Upgrade reaction's
/// custom element definition's element", its exception reported.
fn invokeUpgrade(element: *runtime.Instance, definition: *Definition) void {
    const realm = element.ctx;
    const exception = @import("../upgrade.zig").upgradeElement(element, definition) catch return;
    if (exception) |value| {
        defer value.release();
        if (realm.hasEngine()) reportThrown(realm, value.value);
    }
}

fn stringOrNull(value: ?[]const u8) runtime.JSValue {
    return if (value) |text| runtime.JSValue.fromStringRef(text) else .null;
}

pub fn reportException(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
    const fallback: runtime.Context = @ptrCast(@alignCast(host orelse return));
    const realm = info.realm orelse fallback;
    if (!realm.hasEngine()) return;
    const record = realm.getRealm() orelse return;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return));
    const extracted: runtime.ErrorInfo = .{
        .message = info.message,
        .filename = info.filename,
        .lineno = info.lineno,
        .colno = info.colno,
        .error_value = if (info.error_value == .undefined) null else info.error_value,
        .muted = info.muted,
    };
    _ = @import("../report_exception.zig").reportErrorInfo(global, &extracted, .{});
}

pub fn reportThrown(realm: runtime.Context, value: runtime.JSValue) void {
    const allocator = realm.allocator;
    const info = engine.extractErrorInformation(realm, value, allocator) catch return;
    defer allocator.free(info.message);
    defer allocator.free(info.filename);
    reportException(realm, &info);
}
