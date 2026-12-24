//! The pointer lock (Pointer Lock 2.0, specs/w3c/pointerlock.md; GitHub #1095): requestPointerLock(), exitPointerLock(), which element
//! has it, and what ends it. While one does, every event of a mouse is that element's (html.user_input asks `targetOf`).
//!
//! It is state and nothing is shown, as fullscreen is (fullscreen.zig): there is no cursor to hide and none to hold, so a request that the
//! specification lets through is granted, as in headless Chrome 160. A 3D page waits for `pointerlockchange` before it lets the user look
//! around; an agent's moves are the device's, and turn its camera by `movementX` and `movementY`.
//! TODO(platform pointer_lock): a platform with a window and a cursor of its own is asked first (platform.requestPointerLock), and told of
//! the end; none is built yet.
//!
//! One element of a tab has the lock. The tab keeps which document that is in (`BrowsingContext.pointer_lock`, on a top-level context),
//! and the document which element (`DocumentRareData.pointer_lock_element`, which `pointerLockElement` reads).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const engine = @import("engine");
const dom = @import("dom");
const html_core = @import("html_core");
const user_activation = @import("user_activation.zig");

const Instance = runtime.Instance;
const Lock = @FieldType(html_core.BrowsingContext, "pointer_lock");
const Rare = dom.document_rare_data.DocumentRareData;

/// The lock of the tab that shows `document`; null for a document that none does.
fn lockOf(document: *Instance) ?*Lock {
    return &(tabOf(document) orelse return null).pointer_lock;
}

fn tabOf(document: *Instance) ?*html_core.BrowsingContext {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return null;
    const context = dom.browser_state.browsingContextOf(window) orelse return null;
    return context.getTop();
}

/// The document of the lock's target, while it is one that is shown.
fn documentOf(lock: *const Lock) ?*Instance {
    const document = dom.pointer_capture.get(lock.document) orelse return null;
    return if (isShown(document)) document else null;
}

fn isShown(document: *Instance) bool {
    return dom.document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document));
}

fn rareOf(document: *Instance) ?*Rare {
    return (dom.document_internals.getInternal(document) orelse return null).rareData();
}

fn nodeDocument(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    if (base.node_type == dom.NodeBase.DOCUMENT_NODE) return node;
    return if (base.documentIsLive()) base.documentInstance() else null;
}

/// The pointer-lock target of the tab that `node` is in: "a single DOM element (...) receives all mouse events". Null while nothing is
/// locked.
pub fn targetOf(node: *Instance) ?*Instance {
    const lock = lockOf(nodeDocument(node) orelse return null) orelse return null;
    if (lock.document == null) return null;
    return (rareOf(documentOf(lock) orelse return null) orelse return null).pointer_lock_element;
}

// ============================================================================
// requestPointerLock() (section "Extensions to the Element Interface")
// ============================================================================

const Refusal = enum {
    NotAllowedError,
    WrongDocumentError,
    SecurityError,
    InvalidStateError,

    fn message(self: Refusal) []const u8 {
        return switch (self) {
            .NotAllowedError => "The pointer is locked only after the user has acted on the page.",
            .WrongDocumentError => "The element is not in a document that is shown.",
            .SecurityError => "The document is in a sandbox that does not allow a pointer lock.",
            .InvalidStateError => "An element of another document has the pointer lock.",
        };
    }
};

/// The requestPointerLock(options) method steps, for `this`.
pub fn request(this: *Instance, options: dictionaries.PointerLockOptions) !runtime.JSValue {
    // 1. "Let promise be a new promise."
    var capability = try engine.createPromise(this.ctx);
    const result = engine.retainValue(this.ctx, capability.promiseValue().?) catch |err| {
        engine.releasePromiseCapability(&capability);
        return err;
    };
    // From here the task's payload owns the capability, or its queueing has let go of it.
    errdefer result.release();
    // 2 to 5 have the same end, "Queue an element task on the user interaction task source, given this", which the task of step 6's own
    // queue is too: each request is one task, and they are answered in the order that they came in. 7. "Return promise."
    // 5. A platform "does not support unadjustedMovement" where a system has bent the movements before the browser sees them. Here they are
    // what the embedder gave, so there are no others.
    if (!RequestTask.queue(.{this}, .{ .capability = capability, .refusal = refusalOf(this), .unadjusted = options.unadjustedMovement orelse false })) return error.OutOfMemory;
    return result.take();
}

/// Steps 2 to 4.
fn refusalOf(this: *Instance) ?Refusal {
    // 2. "If the this's shadow-including root is the active document of a browsing context (...) that is not in focus" - every tab has the
    // focus here - or of none at all: an element that is in no document, or in one that is not shown (Chrome 160, Firefox 162).
    const document = placeOf(this) orelse return .WrongDocumentError;
    // 3. "If the relevant global object does not have transient activation and the Document has not previously released a successful pointer
    // lock with exitPointerLock()".
    const released = if (rareOf(document)) |rare| rare.pointer_lock_released else false;
    if (!released) {
        const window = user_activation.windowOfRealm(this.ctx) orelse return .NotAllowedError;
        if (!user_activation.hasTransientActivation(window)) return .NotAllowedError;
    }
    // 4. "If this's node document's active sandboxing flag set has the sandboxed pointer lock browsing context flag set".
    if (dom.document_scripts.activeSandboxingFlags(document).pointer_lock) return .SecurityError;
    return null;
}

/// The document that `element` is shown in, or null.
fn placeOf(element: *Instance) ?*Instance {
    if (!(interfaces.Node.get_isConnected(element) catch false)) return null;
    const document = nodeDocument(element) orelse return null;
    return if (isShown(document)) document else null;
}

const RequestPayload = struct {
    pub const held_count = 1;
    pub const task_source: runtime.EventLoopTask.Source = .user_interaction;
    /// HTML "queue an element task": "let global be element's relevant global object". For an element of a document that no tab shows, the
    /// document's own global would never run it, and the promise would wait for good (Chrome 160 settles it).
    pub const queued_given_relevant_global = true;

    capability: engine.PromiseCapability,
    refusal: ?Refusal,
    unadjusted: bool,

    pub fn deinit(self: *RequestPayload) void {
        engine.releasePromiseCapability(&self.capability);
    }

    pub fn steps(self: *RequestPayload, held: []const dom.node_holds.TaskHold) void {
        const this = held[0].get() orelse return;
        const refusal = self.refusal orelse take(this, self.unadjusted);
        // Of each: fire an event "at this's node document", then settle the promise.
        if (nodeDocument(this)) |document| {
            if (refusal == null) fire(document, "pointerlockchange") else fire(document, "pointerlockerror");
        }
        if (!this.ctx.hasEngine()) return;
        const why = refusal orelse return engine.resolvePromise(&self.capability, .undefined) catch {};
        const exception = engine.createDOMException(this.ctx, @tagName(why), why.message()) catch return;
        defer exception.release();
        engine.rejectPromise(&self.capability, exception.borrow()) catch {};
    }
};
const RequestTask = dom.node_holds.ElementTask(RequestPayload);

/// Step 6, "enqueue the following steps to the lock requests queue": `this` has the lock, or it is said why not.
fn take(this: *Instance, unadjusted: bool) ?Refusal {
    // It may have left since it asked: it could not keep the lock ("Requirements": "pointer lock must be exited if the pointer-lock target
    // becomes disconnected").
    const document = placeOf(this) orelse return .WrongDocumentError;
    const tab = tabOf(document) orelse return .WrongDocumentError;
    const lock = &tab.pointer_lock;
    // 6.1. "If the user agent's pointer-lock target is an element whose shadow-including root is not equal to this's shadow-including root".
    if (documentOf(lock)) |other| if (other != document) return .InvalidStateError;
    // 6.2 and 6.3 differ in whether the platform is asked. "Set the user agent's pointer-lock target to this", "Set the pointer-lock options
    // to options". (The cursor position is each pointer's own: html.user_input Pointer.place.)
    const internal = dom.document_internals.getInternal(document) orelse return .WrongDocumentError;
    const rare = internal.ensureRareData(document) catch return .InvalidStateError;
    rare.pointer_lock_element = this;
    lock.* = .{ .document = dom.pointer_capture.refOf(document), .unadjusted = unadjusted };
    dom.pointer_states.markDesignation(document, this);
    // Pointer Events 4 8.5: "When a pointer lock is successfully applied on an element, the user agent MUST run the steps as if the
    // releasePointerCapture method has been called if any element is set to be captured or pending to be captured."
    for (tab.active_pointers.items[0..tab.active_pointers.count]) |*entry| entry.pending = null;
    return null;
}

fn fire(document: *Instance, comptime event_type: []const u8) void {
    if (!document.ctx.hasEngine()) return;
    const event = interfaces.Event.call_constructor(document.ctx, runtime.DOMString.initInterned(event_type), webidl.Opt(dictionaries.EventInit).notPassed()) catch return;
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    _ = dom.fire_event.dispatchTrusted(document, event) catch {};
}

// ============================================================================
// The end of a lock ("Exit Pointer Lock")
// ============================================================================

/// The exitPointerLock() method steps, for `document`.
pub fn exit(document: *Instance) void {
    // 1. "If the user agent's pointer-lock target is null, then return." 2. "If pointer-lock target's shadow-including root is not equal to
    // this's node document, return."
    const lock = lockOf(document) orelse return;
    if (lock.document == null or documentOf(lock) != document) return;
    // 3. "Exit pointer lock with the user agent's pointer-lock target."
    end(lock, document);
    if (rareOf(document)) |rare| rare.pointer_lock_released = true;
}

/// The default unlock gesture ("Requirements": "The ESC key is the recommended default unlock gesture"): Escape in the tab of `document`.
/// Whether a lock ended by it; the page does not see such a key then, as in Chrome and Firefox, and asks with an act of the user again.
pub fn escape(document: *Instance) bool {
    const lock = lockOf(document) orelse return false;
    const locked = documentOf(lock) orelse return false;
    end(lock, locked);
    if (rareOf(locked)) |rare| rare.pointer_lock_released = false;
    return true;
}

/// Removing steps, which dom.pointer_states runs for the root of what left `document`: "Pointer lock must be exited if the pointer-lock
/// target becomes disconnected". Whether it was.
pub fn removingSteps(document: *Instance, removed: *dom.NodeBase) bool {
    const rare = rareOf(document) orelse return false;
    const target = dom.instance_bridge.getNodeBase(rare.pointer_lock_element orelse return false) orelse return false;
    if (!dom.pointer_states.isShadowIncludingInclusiveDescendant(target, removed)) return false;
    if (lockOf(document)) |lock| end(lock, document) else rare.pointer_lock_element = null;
    return true;
}

/// HTML's unloading document cleanup steps: the document that is left has the lock no more, and nobody of it is told.
pub fn unloadingCleanup(environment: runtime.Context) void {
    const window = user_activation.windowOfRealm(environment) orelse return;
    const document = (interfaces.Window.get_document(window) catch null) orelse return;
    const rare = rareOf(document) orelse return;
    if (rare.pointer_lock_element == null) return;
    rare.pointer_lock_element = null;
    const lock = lockOf(document) orelse return;
    if (dom.pointer_capture.names(lock.document, document)) lock.* = .{};
}

/// "Exit pointer lock" for `document`, which has the target of `lock`.
fn end(lock: *Lock, document: *Instance) void {
    // 3. "Exit the pointer lock state by setting pointer-lock target, pointer-lock options, and cursor position to null."
    lock.* = .{};
    if (rareOf(document)) |rare| rare.pointer_lock_element = null;
    // 2. "Queue an element task on the user interaction task source to fire an event named pointerlockchange at the given element's node
    // document." The document is what is left where the element has gone.
    if (!ExitTask.queue(.{document}, .{})) std.log.scoped(.pointer_lock).warn("a pointerlockchange event was not queued", .{});
}

const ExitPayload = struct {
    pub const held_count = 1;
    pub const task_source: runtime.EventLoopTask.Source = .user_interaction;
    /// Given the document itself, whose relevant global is its own.
    pub const queued_given_relevant_global = true;

    pub fn steps(_: *ExitPayload, held: []const dom.node_holds.TaskHold) void {
        fire(held[0].get() orelse return, "pointerlockchange");
    }
};
const ExitTask = dom.node_holds.ElementTask(ExitPayload);
