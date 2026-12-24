//! HTML 6.11.5 "Drag and drop: processing model", for the drags a pointer
//! makes on the page: a press on a draggable element, a move past the drag
//! threshold, the DND events through the drag, and the drop or cancellation
//! at the release.
//!
//! The pointer is the embedder's (html.user_input.Pointer, which owns the
//! `DragOperation` while a drag lasts); user_input hands its moves and its
//! release here first, and suppresses its own events while a drag is in
//! progress ("From the moment that the user agent is to initiate the
//! drag-and-drop operation, until the end of the drag-and-drop operation,
//! device input events ... must be suppressed").
//!
//! Where the browsers depart from the spec text, golden rule 2 decides,
//! each case noted where it applies:
//!   * The drop target follows the element under the pointer (the
//!     immediate user selection): dragenter at the new one, dragleave at the
//!     one before, dragover and drop at the one under the pointer - Blink
//!     EventHandler::UpdateDragAndDrop, WebKit EventHandler::
//!     updateDragAndDrop and Gecko EventStateManager::
//!     GenerateDragDropEnterExit all do; none redirects an unaccepted
//!     target to the body, as the spec's "current target element" steps
//!     would (a page that cancels only dragover - the common pattern - gets
//!     its drop in all three).
//!   * dragenter's relatedTarget is the element left, dragleave's the one
//!     entered (HTML gives dragenter none): Chrome and Firefox
//!     (html/editing/dnd/events/dragenter-dragleave-related-target.html,
//!     wpt.fyi 2358bd4835: Chrome 157 1/1, Firefox 160 1/1, Safari 27.2 0/1);
//!     a related target in another document is null (Blink
//!     MouseEventManager::DispatchDragEvent).
//!   * DND events are composed (Blink DispatchDragEvent setComposed(true),
//!     Gecko's drag events); HTML's "fire a DND event" leaves it unset.
//!   * A drag begins once the pointer, still pressed on a draggable element,
//!     moved 4 CSS pixels or more on either axis (Blink MouseEventManager::
//!     DragThresholdExceeded, kDragThresholdX/Y = 4), and only after a
//!     press whose pointerdown and mousedown were not canceled (Blink skips
//!     HandleMousePressEvent for a swallowed press). Crane has no layout: a
//!     move to another element is taken to pass the threshold; one within
//!     the same element compares the offsets from its centre.
//!   * No application/microdata+json item (step 6): no browser ships
//!     microdata extraction.
//!   * Files that the user drops on a file input are its selection
//!     (`takes`; HTML 4.10.5.1.18 names it as one of the ways, and all three
//!     browsers do it).
//!
//! The browser's client may direct a drag in place of the pointer (`direct`,
//! `cancel`; CDP's Input.setInterceptDrags and Input.dispatchDragEvent, GitHub
//! #720): one that began in the page, which the pointer hands over
//! (`Pointer.hands_drags_over`, `takeHandedOver`), or one that comes from
//! outside, with data and files of the client's. Its commands take the place of
//! the timer: each goes on with the processing model at the place that it names.
//!
//! What a headless engine has no source for stays out, as host concerns:
//! drops into other applications (a non-DOM current target), drawing the drag
//! feedback, and drags of a text selection, whose source is the text under the
//! press point - a caret from a point, which needs layout.
//!
//! Lifetimes: the source and targets are held weakly (user_input.Weak, a
//! generation check). A drag data store is owned by a DataTransfer the
//! operation makes and never exposes (`Data.anchor`), kept alive while the drag
//! lasts (engine.keepPlatformObjectAlive) - its edges keep the store's
//! Files - and released at the end. Each DND event gets a DataTransfer of its
//! own, associated with the store only while its event is dispatched.
//!
//! Spec: https://html.spec.whatwg.org/multipage/dnd.html#drag-and-drop-processing-model

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const user_input = @import("user_input.zig");
const form_associated = @import("form_associated.zig");
const file_selection = @import("file_selection.zig");
const focus = @import("focus.zig");

const Instance = runtime.Instance;
const Weak = user_input.Weak;
const Pointer = user_input.Pointer;
const Modifiers = user_input.Modifiers;
const drag_data_store = dom.drag_data_store;
const log = std.log.scoped(.drag_and_drop);

/// The current drag operation (HTML 6.11.5).
pub const Operation = enum {
    none,
    copy,
    link,
    move,

    fn name(self: Operation) []const u8 {
        return @tagName(self);
    }
};

/// Blink's kDragThresholdX / kDragThresholdY, in CSS pixels.
const drag_threshold = 4;

/// "Every 350ms (±200ms) thereafter".
const iteration_interval_ms = 350;

/// What is dragged: a drag data store (HTML 6.11.2) and its allowed effects
/// state.
const Data = struct {
    /// The DataTransfer whose store it is. Kept alive by a keep of its own
    /// (`kept`), never handed to script.
    anchor: Weak,
    kept: bool,
    allowed_effects: []const u8 = "uninitialized",
    /// Which data of a client's it is made of (`Given.key`), if any.
    key: u64 = 0,

    /// "Create a drag data store": a DataTransfer's, emptied to a drag data
    /// store's defaults - an empty item list, protected mode.
    fn make(realm: runtime.Context) ?Data {
        const anchor = interfaces.DataTransfer.call_constructor(realm) catch return null;
        const kept = realm.hasEngine();
        const made: Data = .{ .anchor = Weak.of(anchor), .kept = kept };
        const own = drag_data_store.storeOf(anchor);
        if (own) |s| s.setMode(.protected);
        // A drag whose data store could not be kept does not start (lane
        // traceerr1), as one with no memory for its operation.
        const held = own != null and (!kept or if (engine.keepPlatformObjectAliveChecked(anchor)) |_| true else |_| false);
        if (held) return made;
        anchor.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(anchor));
        return null;
    }

    fn store(self: *const Data) ?*drag_data_store.Store {
        return drag_data_store.storeOf(self.anchor.get() orelse return null);
    }

    fn release(self: *Data) void {
        const anchor = self.anchor.get() orelse return;
        if (self.kept) engine.releasePlatformObject(anchor);
        anchor.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(anchor));
    }
};

/// A drag-and-drop operation in progress. OWNED by its Pointer
/// (`Pointer.drag`), freed by `finish` or `abandon`.
pub const DragOperation = struct {
    allocator: std.mem.Allocator,
    /// The source node (step 3): the element being dragged. Null for a drag
    /// that comes from outside the page.
    source: ?Weak,
    data: Data,
    /// What the targets are shown in place of `data`: a client that directs a
    /// drag of the page's gave other data than it was told of.
    given: ?Data = null,
    /// The browser's client moves it and ends it (`direct`), not the pointer
    /// and no timer.
    directed: bool = false,
    /// The client has been told of it (`takeHandedOver`).
    told: bool = false,
    /// Its last command came to a new target, whose dragover the next one brings
    /// (`direct`).
    over_due: bool = false,
    /// The current target element, and the immediate user selection of the
    /// last iteration.
    current_target: ?Weak = null,
    immediate: ?Weak = null,
    operation: Operation = .none,
    /// What is being dragged is an a element with an href (step 7's table:
    /// "uninitialized" then means link).
    link_drag: bool,
    /// The event loop timer of the next 350ms iteration.
    timer: ?runtime.timer.TimerInterface = null,
    timer_id: ?runtime.timer.TimerId = null,
    /// The pointer whose drag this is (it owns this operation).
    pointer: *Pointer,
    modifiers: Modifiers = .{},
    /// Step 1 of an iteration: one at a time.
    in_iteration: bool = false,
    /// What the mouse was over when the drag began: the last that the page heard of
    /// it.
    began_over: ?Weak = null,

    /// What its targets are shown.
    fn shown(self: *DragOperation) *Data {
        return if (self.given) |*given| given else &self.data;
    }
};

// ============================================================================
// The pointer's side: press, moves, release
// ============================================================================

/// What a press on `hit` would drag (step 1), found as the press is made,
/// before its pointerdown and mousedown listeners run: the browsers find the
/// draggable node from the press point (Blink MouseEventManager::HandleDrag
/// hit-tests mouse_down_pos), and with no layout the point is `hit` as it
/// was then - a listener that moves the pressed element elsewhere does not
/// change what lies under the press point
/// (html/editing/dnd/platform/mousedown-move-inner-when-dragging-1.html and
/// -2.html, all three browsers).
pub fn candidateAt(hit: *Instance) ?*Instance {
    return draggableAncestor(hit);
}

/// A primary press whose pointerdown and mousedown were not canceled, whose
/// draggable candidate is `candidate` (`candidateAt`).
pub fn pressed(pointer: *Pointer, candidate: ?*Instance) void {
    pointer.drag_press = if (candidate) |c| Weak.of(c) else null;
    pointer.press_position = pointer.position;
}

/// The pointer moved onto `hit`. True when a drag in progress took the move, and
/// the pointer's own events are suppressed.
pub fn moved(pointer: *Pointer, hit: *Instance, modifiers: Modifiers) bool {
    const operation = pointer.drag orelse return false;
    if (operation.directed) {
        // The client moves it, unless the page that it began in has gone.
        if (liveTarget(operation.source) != null) return true;
        free(operation);
        return false;
    }
    operation.modifiers = modifiers;
    pointer.placeOver(hit);
    iterate(operation, false);
    return true;
}

/// The pointer has moved, to `hit`, and the page has heard it: past the threshold a
/// press on something that can be dragged begins a drag.
pub fn begin(pointer: *Pointer, hit: *Instance, modifiers: Modifiers) void {
    const press = pointer.drag_press orelse return;
    if (pointer.buttons & 1 == 0) {
        pointer.drag_press = null;
        return;
    }
    if (!thresholdExceeded(pointer)) return;
    pointer.drag_press = null;
    start(pointer, press.get() orelse return, hit, modifiers);
}

/// The pointer's `button` went up. True when it ended a drag: the drop (or
/// the cancellation) ran, and pointerup, mouseup and click are not fired.
pub fn released(pointer: *Pointer, button: u3, modifiers: Modifiers) bool {
    if (button == 0) pointer.drag_press = null;
    const operation = pointer.drag orelse return false;
    if (button != 0 or operation.directed) return true;
    operation.modifiers = modifiers;
    // "the user ended the drag-and-drop operation (e.g. by releasing the
    // mouse button in a mouse-driven drag-and-drop interface)": the last
    // iteration.
    iterate(operation, true);
    return true;
}

/// The embedder's input session ended with a drag in progress: it is
/// dropped without events (the page or the device has gone).
pub fn abandon(pointer: *Pointer) void {
    const operation = pointer.drag orelse return;
    free(operation);
}

/// Whether the pointer moved far enough from where it was pressed for a
/// drag to begin (see the module comment).
fn thresholdExceeded(pointer: *Pointer) bool {
    const from = pointer.press_position orelse return true;
    const to = pointer.position orelse return true;
    const from_origin = from.origin.get() orelse return true;
    const to_origin = to.origin.get() orelse return true;
    if (from_origin != to_origin) return true;
    return @abs(to.x - from.x) >= drag_threshold or @abs(to.y - from.y) >= drag_threshold;
}

// ============================================================================
// The client's side (CDP; GitHub #720)
// ============================================================================

/// What a client drags, as it says so with each of its commands.
pub const Given = struct {
    texts: []const Text = &.{},
    /// Paths on the browser's own disk.
    files: []const []const u8 = &.{},
    /// The drag data store allowed effects state (effectAllowed's values).
    effects: []const u8 = "all",

    pub const Text = struct { type: []const u8, data: []const u8 };

    /// The same for the same data, so that a client's commands, which all
    /// bring it, make one drag data store.
    fn key(self: Given) u64 {
        var hash: std.hash.Wyhash = .init(1);
        const Field = struct {
            fn add(h: *std.hash.Wyhash, bytes: []const u8) void {
                h.update(std.mem.asBytes(&bytes.len));
                h.update(bytes);
            }
        };
        Field.add(&hash, self.effects);
        for (self.texts) |text| {
            Field.add(&hash, text.type);
            Field.add(&hash, text.data);
        }
        hash.update("files");
        for (self.files) |path| Field.add(&hash, path);
        return hash.final();
    }

    /// Whether it is what `data` holds, a File of the page's apart: the client is
    /// not told of those.
    fn isIn(self: Given, data: *const Data) bool {
        const uninitialized = std.mem.eql(u8, data.allowed_effects, "uninitialized") and std.mem.eql(u8, self.effects, "all");
        if (self.files.len != 0 or !(uninitialized or std.mem.eql(u8, data.allowed_effects, self.effects))) return false;
        const store = data.store() orelse return false;
        var texts = self.texts;
        for (store.items.items) |item| if (item.kind == .text) {
            if (texts.len == 0 or !std.mem.eql(u8, texts[0].type, item.type_string) or !std.mem.eql(u8, texts[0].data, item.data.text)) return false;
            texts = texts[1..];
        };
        return texts.len == 0;
    }

    fn make(self: Given, realm: runtime.Context) !Data {
        var data = Data.make(realm) orelse return error.OutOfMemory;
        errdefer data.release();
        const store = data.store() orelse return error.OutOfMemory;
        store.setMode(.read_write);
        defer store.setMode(.protected);
        for (self.texts) |text| _ = store.addText(text.data, text.type) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // A second item of the same type is none (DataTransferItemList.add).
            error.NotSupportedError => continue,
        };
        for (self.files) |path| {
            const file = try file_selection.fileAt(realm, path);
            const generation = runtime.SlabAllocator.generationOf(file);
            defer file.releaseIfUnwrapped(generation);
            _ = try store.addFile(file);
        }
        data.allowed_effects = self.effects;
        data.key = self.key();
        return data;
    }
};

/// What a client is told of a drag that it is to direct.
pub const HandedOver = struct { store: *const drag_data_store.Store, allowed_effects: []const u8 };

/// The drag that `pointer` has begun and that its client is to direct, once.
pub fn takeHandedOver(pointer: *Pointer) ?HandedOver {
    const operation = pointer.drag orelse return null;
    if (!operation.directed or operation.told) return null;
    operation.told = true;
    return .{ .store = operation.data.store() orelse return null, .allowed_effects = operation.data.allowed_effects };
}

/// The client that directs `pointer`'s drag has it over `hit`, where the pointer
/// has been placed, with `given`, and lets go of it there or not. With no drag in
/// progress one comes in from outside.
///
/// The page hears what it hears of Chrome's Input.dispatchDragEvent, which the
/// clients' own tests count (Playwright's "should not send dragover on the first
/// mousemove", Puppeteer's "should emit a dragEnter" and "can be dropped"): a
/// command that comes to a new target is its dragenter, and the dragover of that
/// iteration comes with the next one (Blink's EventHandler::UpdateDragAndDrop,
/// should_only_fire_drag_over_event_); a drop is a dragover and then the drop,
/// with no `drag` between. Unlike in Chrome a drop at a new target, or with no
/// command before it, is taken too: its dragover, not its dragenter, is what
/// says whether the target takes it.
pub fn direct(pointer: *Pointer, hit: *Instance, given: Given, modifiers: Modifiers, step: enum { over, drop }) !void {
    if (liveTarget(Weak.of(hit)) == null) return;
    const operation = pointer.drag orelse try comeIn(pointer, hit.ctx, given);
    // Its last command is not done: script waits in it.
    if (operation.in_iteration) return;
    operation.directed = true;
    disarmTimer(operation);
    operation.modifiers = modifiers;
    try bring(operation, hit.ctx, given);
    pointer.placeOver(hit);
    operation.in_iteration = true;
    const goes_on = operation.over_due and pointer.currentTarget() == liveTarget(operation.immediate);
    operation.over_due = false;
    if (!goes_on) {
        if (!fireDrag(operation)) return finish(operation);
        operation.over_due = changeTarget(operation) and step != .drop;
    }
    if (!operation.over_due) dragOver(operation);
    if (step == .drop) return finish(operation);
    operation.in_iteration = false;
}

/// Whether a client directs `pointer`'s drag.
pub fn isDirected(pointer: *const Pointer) bool {
    return if (pointer.drag) |operation| operation.directed else false;
}

/// The drag of `pointer` is given up, as by the Escape key: dragleave at its
/// target and dragend at its source - or for `.source_only` dragend alone, which
/// is all that Chrome's Input.dispatchDragEvent `dragCancel` comes to and what
/// Playwright asks for in its tests ("should cancel on escape"). A drag from
/// outside has no source to hear of it: its target always does.
pub fn cancel(pointer: *Pointer, modifiers: Modifiers, who: enum { both, source_only }) void {
    const operation = pointer.drag orelse return;
    if (operation.in_iteration) return;
    operation.in_iteration = true;
    operation.modifiers = modifiers;
    operation.operation = .none;
    if (who == .source_only and operation.source != null) operation.current_target = null;
    finish(operation);
}

/// A drag from outside the page, which has no source node there.
fn comeIn(pointer: *Pointer, realm: runtime.Context, given: Given) !*DragOperation {
    var data = try given.make(realm);
    errdefer data.release();
    const operation = try realm.allocator.create(DragOperation);
    operation.* = .{ .allocator = realm.allocator, .source = null, .data = data, .link_drag = false, .pointer = pointer };
    pointer.drag = operation;
    return operation;
}

/// What the client says that it drags, for the targets in `realm`: the data store
/// that the page's own drag has, with the Files that the client is not told of,
/// as long as the client gives back what it was told ("Use this data with
/// Input.dispatchDragEvent to restore normal drag and drop behavior"); else one of
/// the client's.
fn bring(operation: *DragOperation, realm: runtime.Context, given: Given) !void {
    const slot: *?Data = &operation.given;
    if (operation.source != null and given.isIn(&operation.data)) {
        if (slot.*) |*old| old.release();
        slot.* = null;
        return;
    }
    const now = operation.shown();
    if (now.key == given.key()) if (now.anchor.get()) |anchor| if (anchor.ctx == realm) return;
    var made = try given.make(realm);
    if (operation.source == null) {
        std.mem.swap(Data, &made, &operation.data);
        made.release();
        return;
    }
    if (slot.*) |*old| old.release();
    slot.* = made;
}

// ============================================================================
// Beginning a drag (6.11.5, "When the user attempts to begin a drag")
// ============================================================================

fn start(pointer: *Pointer, candidate: *Instance, hit: *Instance, modifiers: Modifiers) void {
    // 1. "It is the first element, going up the ancestor chain, starting at
    // the node that the user tried to drag, that has the IDL attribute
    // draggable set to true. If there is no such element, then nothing is
    // being dragged; return." Found at the press (`candidateAt`); a
    // listener may have made it undraggable since.
    if (candidate.stateAs(interfaces.HTMLElement.State) == null) return;
    if (!(interfaces.HTMLElement.get_draggable(candidate) catch false)) return;
    if (liveTarget(Weak.of(candidate)) == null) return;
    const source = candidate;
    const realm = source.ctx;
    // What script leaves of it is where the drag begins.
    const over = Weak.of(hit);
    // 2. "Create a drag data store".
    var data = Data.make(realm) orelse return;
    const operation = realm.allocator.create(DragOperation) catch {
        data.release();
        return;
    };
    operation.* = .{
        .allocator = realm.allocator,
        .source = Weak.of(source),
        .data = data,
        .link_drag = form_associated.isElementNamed(source, "a") and form_associated.hasAttribute(source, "href"),
        .pointer = pointer,
        .modifiers = modifiers,
        .timer = realm.getTimer() catch null,
    };
    // 3-4. The source node, and the list of dragged nodes: the element.
    // 5. Nothing selected, no files. 6. No microdata (module comment).
    // 7. The URLs of the dragged a and img elements, as text/uri-list.
    if (data.store()) |store| addUrls(store, source) catch {};
    // 8. The default feedback is the host's.
    // 9. "Fire a DND event named dragstart at the source node. If the event
    // is canceled, then the drag-and-drop operation should not occur;
    // return."
    // It says where the press was, as every browser's does (Blink's
    // MouseEventManager::TryStartDrag, `mouse_down_`).
    const now_at = pointer.point;
    if (pointer.press_position) |pressed_at| pointer.point = pressed_at.point() orelse now_at;
    const begins = fire(operation, "dragstart", source, null).not_canceled;
    pointer.point = now_at;
    if (!begins) {
        free(operation);
        return;
    }
    // A dragstart listener may have taken the source's document away; one
    // that only removed the source from it leaves the drag going, its events
    // still fired at the source (html/editing/dnd/remove/*.html: Chrome).
    if (liveTarget(operation.source) == null) {
        free(operation);
        return;
    }
    // 10. "Fire a pointer event at the source node named pointercancel,
    // and fire any other follow-up events as required by Pointer Events":
    // the pointer's event stream is suppressed (Pointer Events 3.1.3.3:
    // pointercancel, pointerout, pointerleave).
    user_input.suppressPointerStream(pointer, modifiers);
    // The move that began the drag put the pointer over `hit`: the first
    // immediate user selection.
    operation.began_over = pointer.hit;
    if (over.get()) |still| pointer.placeOver(still);
    // 11. "Initiate the drag-and-drop operation": the pointer's moves are
    // the operation's from now on; its first iteration runs at once, the
    // next every 350ms - unless its client is to direct it, who is told now.
    pointer.drag = operation;
    operation.directed = pointer.hands_drags_over;
    if (!operation.directed) iterate(operation, false);
}

/// Step 1: the element itself or the first ancestor in the flat tree (its
/// assigned slot, a shadow root's host: Blink's DragController::
/// DraggableNode walks FlatTreeTraversal::Parent) whose draggable IDL
/// attribute is true. Only an HTML element has the attribute.
fn draggableAncestor(node: *Instance) ?*Instance {
    var current: ?*Instance = node;
    while (current) |n| : (current = flatParentOf(n)) {
        if (n.stateAs(interfaces.HTMLElement.State) == null) continue;
        if (interfaces.HTMLElement.get_draggable(n) catch false) return n;
    }
    return null;
}

/// Step 7: for an a element with an href, or an img with a src, the URL
/// "encoding-parsed-and-serialized" relative to its node document, as a
/// text/uri-list item.
fn addUrls(store: *drag_data_store.Store, source: *Instance) !void {
    const attribute: []const u8 = if (form_associated.isElementNamed(source, "a")) "href" else if (form_associated.isElementNamed(source, "img")) "src" else return;
    const view = dom.element_data.of(source) orelse return;
    const value = view.findValue(null, attribute) orelse return;
    const url = (try dom.encoding_parse.encodingParseAndSerialize(source, value)) orelse return;
    defer source.ctx.allocator.free(url);
    // "If urls is still empty, then return." 4-5: one URL, no CRLF.
    store.setMode(.read_write);
    defer store.setMode(.protected);
    _ = store.addText(url, "text/uri-list") catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotSupportedError => {},
    };
}

// ============================================================================
// The iterations (6.11.5, "as soon as the drag operation is initiated and
// every 350ms (±200ms) thereafter")
// ============================================================================

fn armTimer(operation: *DragOperation) void {
    const timer = operation.timer orelse return;
    disarmTimer(operation);
    if (operation.directed) return;
    operation.timer_id = timer.setTimeout(iteration_interval_ms, &timerFired, operation);
}

fn disarmTimer(operation: *DragOperation) void {
    const id = operation.timer_id orelse return;
    if (operation.timer) |timer| _ = timer.clearTimeout(id);
    operation.timer_id = null;
}

fn timerFired(data: ?*anyopaque) void {
    const operation: *DragOperation = @ptrCast(@alignCast(data orelse return));
    operation.timer_id = null;
    iterate(operation, false);
}

/// One iteration of the drag-and-drop operation; `ended`: the user released
/// the pointer, the last one.
fn iterate(operation: *DragOperation, ended: bool) void {
    // 1. "If the user agent is still performing the previous iteration of
    // the sequence (if any) when the next iteration becomes due, return."
    if (operation.in_iteration) return;
    operation.in_iteration = true;
    if (fireDrag(operation) and !ended) {
        // 3. Check the state of the drag-and-drop operation.
        _ = changeTarget(operation);
        dragOver(operation);
        operation.in_iteration = false;
        armTimer(operation);
        return;
    }
    // 4. The user ended the operation, or drag was canceled: the last
    // iteration.
    finish(operation);
}

/// Step 2: "Fire a DND event named drag at the source node. If this event is
/// canceled, the user agent must set the current drag operation to "none"."
/// Whether the drag goes on.
fn fireDrag(operation: *DragOperation) bool {
    const source = liveTarget(operation.source) orelse return true;
    if (fire(operation, "drag", source, null).not_canceled) return true;
    operation.operation = .none;
    return false;
}

/// Steps 3.1 and 3.2: the element under the pointer is the immediate user
/// selection; dragenter and dragleave as it changes (module comment, golden rule
/// 2). Whether it did.
fn changeTarget(operation: *DragOperation) bool {
    const selection = operation.pointer.currentTarget();
    const previous = liveTarget(operation.immediate);
    if (selection == previous) return false;
    operation.immediate = if (selection) |s| Weak.of(s) else null;
    if (selection) |entered| {
        _ = fire(operation, "dragenter", entered, previous);
    }
    if (previous) |left| {
        if (isReachable(left)) _ = fire(operation, "dragleave", left, liveTarget(operation.immediate));
    }
    operation.current_target = operation.immediate;
    return true;
}

/// Steps 3.3 and 3.4: dragover at the current target element, and the current
/// drag operation from what its listeners did.
fn dragOver(operation: *DragOperation) void {
    // 3.3. "If the current target element is a DOM element, then fire a DND
    // event named dragover at this current target element."
    const target = liveTarget(operation.current_target) orelse {
        // 3.4: no target: no operation.
        operation.operation = .none;
        return;
    };
    const result = fire(operation, "dragover", target, null);
    if (result.not_canceled) {
        // "If the current target element is a text control ... or an
        // editing host or editable element, and the drag data store item
        // list has an item with the drag data item type string "text/plain"
        // and the drag data item kind text": copy (Crane drags no
        // selection, so nothing is moved); otherwise none. Copy too for
        // files over a file input.
        operation.operation = if (takes(operation, target) != .nothing) .copy else .none;
    } else {
        operation.operation = operationFromEffects(result.effects);
    }
}

/// Step 3.3's table: the current drag operation from a canceled dragover's
/// effectAllowed and dropEffect.
fn operationFromEffects(effects: drag_data_store.Effects) Operation {
    const allowed = effects.effect_allowed;
    const drop = effects.drop_effect;
    if (std.mem.eql(u8, drop, "copy") and oneOf(allowed, &.{ "uninitialized", "copy", "copyLink", "copyMove", "all" })) return .copy;
    if (std.mem.eql(u8, drop, "link") and oneOf(allowed, &.{ "uninitialized", "link", "copyLink", "linkMove", "all" })) return .link;
    if (std.mem.eql(u8, drop, "move") and oneOf(allowed, &.{ "uninitialized", "move", "copyMove", "linkMove", "all" })) return .move;
    return .none;
}

fn oneOf(value: []const u8, choices: []const []const u8) bool {
    for (choices) |choice| if (std.mem.eql(u8, value, choice)) return true;
    return false;
}

/// What `target` takes of the drag by itself, with no listener that says so: files,
/// an input in the File Upload state - as many as it can have (Blink's
/// DragController::TryDocumentDrag: without `multiple` one, and no drop of two) -
/// and the text/plain item, a text control, an editing host or an editable element.
fn takes(operation: *DragOperation, target: *Instance) enum { nothing, files, text } {
    const store = operation.shown().store() orelse return .nothing;
    if (store.hasFiles() and isFileInput(target)) {
        var count: usize = 0;
        for (store.items.items) |item| count += @intFromBool(item.kind == .file);
        const room = count == 1 or form_associated.hasAttribute(target, "multiple");
        return if (room and !form_associated.isDisabled(target)) .files else .nothing;
    }
    if (store.textIndex("text/plain") == null) return .nothing;
    return if (user_input.isMutableTextControl(target) or isEditable(target)) .text else .nothing;
}

fn isFileInput(target: *Instance) bool {
    if (!form_associated.isInput(target)) return false;
    var buffer: [16]u8 = undefined;
    return std.mem.eql(u8, form_associated.inputType(target, &buffer), "file");
}

fn isEditable(target: *Instance) bool {
    return @import("execcommand/root.zig").isEditableTarget(target);
}

/// Step 4: the drop, or the failure, then dragend.
fn finish(operation: *DragOperation) void {
    const target = liveTarget(operation.current_target);
    if (operation.operation == .none or target == null) {
        // 4.1 "the drag operation failed": dragleave at the current target
        // element, and no operation.
        if (target) |t| if (isReachable(t)) {
            _ = fire(operation, "dragleave", t, null);
        };
        operation.operation = .none;
    } else {
        // "the drag operation might be a success".
        const drop_target = target.?;
        const result = fire(operation, "drop", drop_target, null);
        if (!result.not_canceled) {
            // "set the current drag operation to the value of the dropEffect
            // attribute ... as it stood after the event dispatch finished."
            operation.operation = operationNamed(result.effects.drop_effect);
        } else switch (takes(operation, drop_target)) {
            // The default action: insert the first text/plain item's data
            // into the text control or editing host - at the end of a text
            // control (the spec's own "inserting it at the end of the
            // field"; where the pointer is would need layout).
            .text => insertTextData(operation, drop_target),
            .files => if (operation.shown().store()) |store| file_selection.setFilesOf(drop_target, store) catch |err|
                log.debug("dropped files not taken: {}", .{err}),
            // The spec has it "none" now: "Otherwise: Reset the current drag operation
            // to "none"". The page took the drop, by canceling dragover, and most pages
            // cancel no drop, so the source would be told that nothing became of it -
            // and would keep what it has moved. Every browser tells it the operation of
            // the last dragover (Chrome 160; Playwright's test asks for it of Firefox
            // and WebKit too, and html/editing/dnd/drop/030.html of all). docs/
            // deviations.md.
            .nothing => {},
        }
    }
    // 4.2. "Fire a DND event named dragend at the source node."
    if (liveTarget(operation.source)) |source| _ = fire(operation, "dragend", source, null);
    // 4.3. dragend's default action: Crane drags no selection, so nothing
    // is deleted; a failed drag is the host's to show.
    // The pointer's event stream was suppressed when the drag began: its
    // next move enters what it is over afresh (pointerover, pointerenter), and its
    // mouse goes on from where the page heard it last.
    if (liveTarget(operation.began_over)) |element| operation.pointer.placeOver(element);
    // The press that began it is no click, though its button may be down still
    // (Blink's MouseEventManager::InvalidateClick).
    user_input.forgetPresses(operation.pointer);
    free(operation);
}

fn operationNamed(name: []const u8) Operation {
    inline for (.{ Operation.copy, Operation.link, Operation.move }) |op| {
        if (std.mem.eql(u8, name, op.name())) return op;
    }
    return .none;
}

fn insertTextData(operation: *DragOperation, target: *Instance) void {
    const store = operation.shown().store() orelse return;
    const data = store.textData("text/plain") orelse return;
    // A copy: the insertion runs script, which may change the store.
    const text = operation.allocator.dupe(u8, data) catch return;
    defer operation.allocator.free(text);
    if (user_input.isMutableTextControl(target)) {
        // The user goes on in the field that he has dropped into (Chrome 160).
        focus.focusForUserGesture(target);
        user_input.dropIntoTextControl(target, text);
        return;
    }
    // An editing host or editable element: the caret at its end, then the
    // insertText action as user input (execcommand.insertFromDrop).
    const document = nodeDocument(target) orelse return;
    const selection = (interfaces.Document.call_getSelection(document) catch return) orelse return;
    interfaces.Selection.call_selectAllChildren(selection, target) catch return;
    interfaces.Selection.call_collapseToEnd(selection) catch return;
    // Input Events 2: insertFromDrop's dataTransfer in an editing host holds
    // what is dropped - a read-only DataTransfer, as the paste's
    // (execcommand/clipboard.zig pastedDataTransfer).
    const dropped: ?*Instance = blk: {
        const made = interfaces.DataTransfer.call_constructor(document.ctx) catch break :blk null;
        const made_store = drag_data_store.storeOf(made) orelse break :blk made;
        _ = made_store.addText(text, "text/plain") catch {};
        made_store.setMode(.read_only);
        break :blk made;
    };
    const dropped_generation: u64 = if (dropped) |d| runtime.SlabAllocator.generationOf(d) else 0;
    defer if (dropped) |d| d.releaseIfUnwrapped(dropped_generation);
    _ = @import("execcommand/root.zig").insertFromDrop(document, text, dropped);
}

/// End the operation: no more iterations, its stores' DataTransfers let go.
fn free(operation: *DragOperation) void {
    disarmTimer(operation);
    if (operation.pointer.drag == operation) operation.pointer.drag = null;
    if (operation.given) |*given| given.release();
    operation.data.release();
    operation.allocator.destroy(operation);
}

// ============================================================================
// "Fire a DND event" (6.11.4)
// ============================================================================

const Fired = struct {
    not_canceled: bool = true,
    /// effectAllowed and dropEffect as they stood after the dispatch.
    effects: drag_data_store.Effects = .{},
};

fn fire(operation: *DragOperation, comptime event_type: []const u8, target: *Instance, related_in: ?*Instance) Fired {
    // The source's own events have the source's data, a target's what the client
    // that directs the drag gives (`DragOperation.given`).
    const at_source = comptime std.mem.eql(u8, event_type, "dragstart") or std.mem.eql(u8, event_type, "drag") or std.mem.eql(u8, event_type, "dragend");
    const data = if (at_source) &operation.data else operation.shown();
    const store = data.store() orelse return .{};
    const anchor = data.anchor.get() orelse return .{};
    const realm = target.ctx;
    // 1. dataDragStoreWasChanged.
    var changed = false;
    // 2. No related target: null. A related target in another document is
    // not exposed (Blink MouseEventManager::DispatchDragEvent).
    const related: ?*Instance = if (related_in) |r| (if (nodeDocument(r) == nodeDocument(target)) r else null) else null;
    // 3. The target's Document's relevant global object.
    const window: ?*Instance = if (nodeDocument(target)) |d| (interfaces.Document.get_defaultView(d) catch null) else null;
    // 4. dragstart: read/write mode; drop: read-only mode.
    if (comptime std.mem.eql(u8, event_type, "dragstart")) {
        store.setMode(.read_write);
        changed = true;
    }
    if (comptime std.mem.eql(u8, event_type, "drop")) store.setMode(.read_only);
    // 5. "a newly created DataTransfer object associated with the given
    // drag data store".
    const data_transfer = drag_data_store.makeForStore(realm, store) catch {
        if (changed) store.setMode(.protected);
        return .{};
    };
    const data_transfer_generation = runtime.SlabAllocator.generationOf(data_transfer);
    // 6. effectAllowed: the drag data store allowed effects state. 7.
    // dropEffect.
    drag_data_store.setEffects(data_transfer, .{ .effect_allowed = data.allowed_effects, .drop_effect = dropEffectFor(operation, data.allowed_effects, event_type) });
    // 8-11. A DragEvent: it bubbles, is cancelable unless dragleave or
    // dragend, its view the window, its relatedTarget and dataTransfer;
    // the mouse attributes as the input device's state is.
    const cancelable = comptime !(std.mem.eql(u8, event_type, "dragleave") or std.mem.eql(u8, event_type, "dragend"));
    const buttons: u16 = if (comptime std.mem.eql(u8, event_type, "drop") or std.mem.eql(u8, event_type, "dragend")) 0 else operation.pointer.buttons;
    const modifiers = operation.modifiers;
    const at: user_input.Coordinates = .of(operation.pointer, target);
    const init: dictionaries.DragEventInit = .{
        .base = .{
            .base = .{
                .base = .{
                    .base = .{ .bubbles = true, .cancelable = cancelable, .composed = true },
                    .view = window,
                    .detail = 0,
                },
                .ctrlKey = modifiers.ctrl,
                .shiftKey = modifiers.shift,
                .altKey = modifiers.alt,
                .metaKey = modifiers.meta,
            },
            .button = 0,
            .buttons = buttons,
            .relatedTarget = related,
            .screenX = at.screen[0],
            .screenY = at.screen[1],
            .clientX = at.client[0],
            .clientY = at.client[1],
        },
        .dataTransfer = data_transfer,
    };
    var result: Fired = .{};
    const event = interfaces.DragEvent.call_constructor(realm, runtime.DOMString.initInterned(event_type), webidl.Opt(dictionaries.DragEventInit).passed(init)) catch |err| {
        log.debug("{s} not fired: {}", .{ event_type, err });
        // No event holds it: it goes now.
        drag_data_store.disassociate(data_transfer);
        data_transfer.releaseIfUnwrapped(data_transfer_generation);
        if (interfaces.DataTransfer.get_files(anchor)) |files| store.setFiles(files) else |_| {}
        if (changed) store.setMode(.protected);
        return result;
    };
    const event_generation = runtime.SlabAllocator.generationOf(event);
    // 12. Dispatch. The event keeps its DataTransfer (DragEvent's traced
    // edge), so the DataTransfer is the event's from here, as a clipboard
    // event's is (execcommand/clipboard.zig).
    result.not_canceled = dom.fire_event.dispatchTrusted(target, event) catch true;
    // 13. "Set the drag data store allowed effects state to the current
    // value of dataTransfer's effectAllowed attribute."
    result.effects = drag_data_store.effectsOf(data_transfer);
    data.allowed_effects = result.effects.effect_allowed;
    // 15. Break the association; the store's files list is the anchor's
    // again.
    drag_data_store.disassociate(data_transfer);
    event.releaseIfUnwrapped(event_generation);
    if (interfaces.DataTransfer.get_files(anchor)) |files| store.setFiles(files) else |_| {}
    // 14. "If dataDragStoreWasChanged is true, then set the drag data store
    // mode back to the protected mode."
    if (changed) store.setMode(.protected);
    return result;
}

/// Step 7: dropEffect for an event of `event_type`.
fn dropEffectFor(operation: *DragOperation, allowed: []const u8, comptime event_type: []const u8) []const u8 {
    if (comptime std.mem.eql(u8, event_type, "dragstart") or std.mem.eql(u8, event_type, "drag") or std.mem.eql(u8, event_type, "dragleave")) return "none";
    if (comptime std.mem.eql(u8, event_type, "drop") or std.mem.eql(u8, event_type, "dragend")) return operation.operation.name();
    // dragenter and dragover: from effectAllowed and the drag-and-drop
    // source. Where the source allows a move that is what a drag is with no key
    // held, on every platform ("copy, or, if appropriate, move"; Chrome 160, and
    // Playwright asks it of Firefox and WebKit); else the first of the row's values.
    if (std.mem.eql(u8, allowed, "none")) return "none";
    if (oneOf(allowed, &.{ "move", "copyMove", "linkMove" })) return "move";
    if (oneOf(allowed, &.{ "copy", "copyLink", "all" })) return "copy";
    if (std.mem.eql(u8, allowed, "link")) return "link";
    // "uninitialized": an a element with an href, link; anything else that
    // Crane drags (no selection), copy.
    return if (operation.link_drag) "link" else "copy";
}

// ============================================================================
// Helpers
// ============================================================================

fn nodeDocument(node: *Instance) ?*Instance {
    return interfaces.Node.get_ownerDocument(node) catch null;
}

/// The flat tree parent element of `node`: its assigned slot, else its
/// parent element, else its shadow root's host.
fn flatParentOf(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    if (dom.slot_helpers.slottable(base)) |s| if (s.state.assignedSlot()) |slot| {
        const ptr = dom.instance_bridge.getInstance(slot) orelse return null;
        return @ptrCast(@alignCast(ptr));
    };
    return parentOf(node);
}

fn parentOf(node: *Instance) ?*Instance {
    const parent = form_associated.parentOf(node) orelse return null;
    if (parent.stateAs(interfaces.ShadowRoot.State) != null) return interfaces.ShadowRoot.get_host(parent) catch null;
    if (!form_associated.isElement(parent)) return null;
    return parent;
}

fn isReachable(node: *Instance) bool {
    if (!(interfaces.Node.get_isConnected(node) catch false)) return false;
    const document = nodeDocument(node) orelse return false;
    return dom.document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document));
}

/// The node `weak` names, while it is allocated and its document is fully
/// active (user_input's rule for what an input device remembers).
fn liveTarget(weak: ?Weak) ?*Instance {
    const node = (weak orelse return null).get() orelse return null;
    const document = nodeDocument(node) orelse return null;
    if (!dom.document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document))) return null;
    return node;
}
