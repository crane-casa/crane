//! CSS View Transitions 1 (with Level 2's active types and transition
//! root): a Document's same-document view transition, from
//! document.startViewTransition() through its update callback, its
//! activation and its frames to its end - the ViewTransition object's model
//! (`Transition`, owned by the ViewTransition impl) and the document's part
//! (`DocumentState`, kept in its style engine beside the dynamic view
//! transition style sheet the transition writes).
//!
//! A capture measures each box as the renderer has it: how large it is, and the matrix that brings it to where it is seen (`Box`). Its picture is view_transition_pictures.zig's.
//! The pseudo-elements have boxes (dom.layout_source `TransitionPart`), which the painter shows those pictures in (dom.box_paint `Captured`). The rules that the transition generates (setup transition pseudo-elements, update pseudo-element styles)
//! are a style sheet of the document (dom.style.engine matches it for them), which getComputedStyle() and the animations read. Without a renderer every box is 0x0 at the snapshot containing
//! block's origin, and the document element's is that block, the viewport.
//!
//! Lifetime: the document's active view transition and each transition in
//! its update callback queue are traced from the Document (a child edge per
//! slot), so script needs no reference to keep one going; a transition
//! keeps its update callback (a traced value) and its captured new elements
//! (traced children) itself. Links back from the model are generation-
//! checked and weak.
//!
//! Spec: https://drafts.csswg.org/css-view-transitions-1/#api
//! Spec: https://drafts.csswg.org/css-view-transitions-2/

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const callbacks = @import("callbacks");
const css = @import("css");
const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");
const update_the_rendering = @import("update_the_rendering.zig");
const style_engine = @import("style/engine.zig");
const style_hooks = @import("style/hooks.zig");
const animations = @import("animations/root.zig");
const pictures = @import("view_transition_pictures.zig");

/// A weak, generation-checked link to a platform object.
pub const Link = struct {
    instance: *runtime.Instance,
    generation: u64,

    pub fn to(instance: *runtime.Instance) Link {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    pub fn get(self: Link) ?*runtime.Instance {
        if (!self.instance.ctx.hasEngine()) return null;
        if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return null;
        return self.instance;
    }
};

// ============================================================================
// The document's part (§7.1.1)
// ============================================================================

/// A Document's view transition state (View Transitions 1 §7.1.1).
pub const DocumentState = struct {
    /// "active view transition": traced from the document (`active_slot`).
    active: ?Link = null,
    /// "rendering suppression for view transitions": the document has no frames (browser/rendering.zig), and who looks for what is at a point
    /// finds the document element (html.layout_reads.hitTest).
    rendering_suppression: bool = false,
    /// What is seen of the document as long as that is true, where no picture that the transition has is the same.
    held_page: ?HeldPage = null,
    /// "show view transition tree".
    show_tree: bool = false,
    /// How many trees were shown until now: a box of one is none of the next.
    trees: u8 = 0,
    /// The layout has been told that the styles of all its boxes may be others since it began to read them last (dom.layout_source `TransitionBoxes`).
    styles_told: bool = false,
    /// "update callback queue": each traced from the document in a slot of
    /// its own (`queueSlot`).
    queue: std.ArrayList(QueueEntry) = .empty,
    next_queue_id: u64 = 0,
    /// "inbound view transition params": what the page before this one looked like (Level 2 12.1.1), until the document is revealed. OWNED.
    inbound: ?*Params = null,

    pub const QueueEntry = struct { transition: Link, id: u64 };

    pub fn deinit(self: *DocumentState, allocator: Allocator) void {
        // The edges die with the document's wrapper; nothing else is held.
        self.queue.deinit(allocator);
        if (self.held_page) |*page| page.deinit();
        if (self.inbound) |params| params.destroy();
        self.* = .{};
    }

    /// "Rendering suppression for view transitions" ends: the page is seen as it is.
    fn goOn(self: *DocumentState) void {
        self.rendering_suppression = false;
        if (self.held_page) |*page| page.deinit();
        self.held_page = null;
    }
};

pub const HeldPage = pictures.Picture;

/// What is seen of `document` while its rendering is suppressed for a view transition: the page as it was when its old state was captured (§7.3 step 4; "the visual output of the document does not
/// change"). Null for any other one, and where no picture of it could be taken. BORROWED until script runs.
pub fn heldPage(document: *runtime.Instance) ?*const HeldPage {
    const state = stateOf(document) orelse return null;
    if (!state.rendering_suppression) return null;
    if (state.held_page) |*page| return page;
    const transition = transitionOf(activeOf(document) orelse return null) orelse return null;
    return if (transition.onlyRoot()) |captured| &captured.old_picture.? else null;
}

const active_slot: engine.TracedSlot = .{ .name = "Document:activeViewTransition" };

fn queueSlot(id: u64, buffer: *[64]u8) engine.TracedSlot {
    return .{ .name = std.fmt.bufPrint(buffer, "Document:viewTransitionQueue:{d}", .{id}) catch |err| invariant.unexpected(err, @src()) };
}

/// `document`'s state, or null before its first startViewTransition() (or
/// with no style engine): a read never makes it.
fn stateOf(document: *runtime.Instance) ?*DocumentState {
    return style_engine.viewTransitionState(document);
}

/// `document`'s active view transition (the activeViewTransition getter).
pub fn activeOf(document: *runtime.Instance) ?*runtime.Instance {
    const state = stateOf(document) orelse return null;
    const link = state.active orelse return null;
    return link.get();
}

/// Whether `document` shows a transition, whose groups follow the boxes of the page and the size of its window (§7.8).
pub fn isShown(document: *runtime.Instance) bool {
    return shownTransition(document) != null;
}

/// Whether `document` stands still for a transition whose update callback works ("rendering suppression for view transitions").
pub fn isHeld(document: *runtime.Instance) bool {
    const state = stateOf(document) orelse return false;
    return state.rendering_suppression;
}

// ============================================================================
// The ViewTransition's model (§6.2)
// ============================================================================

pub const Phase = enum { pending_capture, update_callback_called, animating, done };

/// A promise made with its owner and kept by it: OWNED resolving state while
/// pending, then a traced edge from the owner (animations.promise.Slot's
/// model, made eagerly: §6.2's promises exist from the start, so their
/// rejections reach unhandledrejection whether or not script read them).
pub const OwnedPromise = struct {
    slot: engine.TracedSlot,
    capability: ?engine.PromiseCapability = null,
    made: bool = false,
    status: enum { pending, fulfilled, rejected } = .pending,

    fn make(self: *OwnedPromise, owner: *runtime.Instance) !void {
        self.capability = try engine.createPromise(owner.ctx);
        self.made = true;
    }

    pub fn get(self: *OwnedPromise, owner: *runtime.Instance) !engine.Owned {
        if (!self.made) try self.make(owner);
        if (self.capability) |capability| return engine.retainValue(owner.ctx, capability.promiseValue().?);
        return engine.tracedValue(owner, self.slot) orelse error.InvalidStateError;
    }

    fn promiseValue(self: *OwnedPromise) ?runtime.JSValue {
        const capability = self.capability orelse return null;
        return capability.promiseValue().?;
    }

    pub fn resolve(self: *OwnedPromise, owner: *runtime.Instance, value: runtime.JSValue) void {
        if (self.status != .pending) return;
        self.status = .fulfilled;
        const capability = if (self.capability) |*pending| pending else return;
        engine.resolvePromise(capability, value) catch {};
        self.keepSettled(owner);
    }

    pub fn reject(self: *OwnedPromise, owner: *runtime.Instance, reason: runtime.JSValue) void {
        if (self.status != .pending) return;
        self.status = .rejected;
        const capability = if (self.capability) |*pending| pending else return;
        engine.rejectPromise(capability, reason) catch {};
        self.keepSettled(owner);
    }

    pub fn markHandled(self: *OwnedPromise, owner: *runtime.Instance) void {
        if (self.capability) |capability| {
            engine.markPromiseAsHandled(owner.ctx, capability.promiseValue().?);
        } else if (engine.tracedValue(owner, self.slot)) |kept| {
            defer kept.release();
            engine.markPromiseAsHandled(owner.ctx, kept.borrow());
        }
    }

    fn keepSettled(self: *OwnedPromise, owner: *runtime.Instance) void {
        const capability = if (self.capability) |*pending| pending else return;
        // A promise the owner could not keep from its wrapper stays held by
        // its capability (lane traceerr1): kept until the owner's end.
        engine.traceValueChecked(owner, capability.promiseValue().?, self.slot) catch return;
        engine.releasePromiseCapability(capability);
        self.capability = null;
    }

    pub fn deinit(self: *OwnedPromise, owner: *runtime.Instance) void {
        if (self.capability) |*capability| {
            engine.releasePromiseCapability(capability);
        } else if (self.made) engine.forgetTracedChild(owner, self.slot);
        self.capability = null;
        self.made = false;
    }
};

/// The two that a transition goes between.
const State = enum { old, new };

/// §7.1.3 a captured element: what the old state kept, and the new element.
/// Computed values are kept as their serializations, for the dynamic
/// sheet's rules.
pub const Captured = struct {
    /// The view transition name (the named elements map's key). Owned.
    name: []u8,
    /// Whether there is an "old image", and with it a `::view-transition-old()`. What it shows is `old_picture`.
    has_old_image: bool = false,
    /// What the element looked like, or null where no picture can be taken of it: the pseudo-element is there then too, and shows nothing.
    old_picture: ?pictures.Picture = null,
    /// Whether the element was the document's, whose picture is the page's: what is in the window, and the canvas under it.
    old_is_root: bool = false,
    /// "old width", "old height" and "old transform".
    old_box: Box = .{},
    /// The same of the new element as it is now: written anew at each frame, by `updatePseudoElementStyles`, and never by who lays the page out.
    new_box: Box = .{},
    /// old writing-mode, direction, text-orientation, mix-blend-mode,
    /// backdrop-filter and color-scheme, as serialized computed values.
    old_values: [captured_properties.len]?[]u8 = @splat(null),
    /// Level 2 §10: the captured element's class list (its
    /// view-transition-class), the new element's when there is one. Owned.
    classes: [][]u8 = &.{},
    /// "new element": traced from the transition (`newSlot`).
    new_element: ?Link = null,
    new_id: u64 = 0,
    /// Level 2 "containing group name", of the new state where there is a new element. Owned.
    containing: ?[]u8 = null,
    /// Which captured element that is, whose `::view-transition-group-children()` its group is in; null where that is in `::view-transition`.
    group: ?usize = null,
    /// Whether it is that of another one.
    has_children: bool = false,
    /// What the edges of `old_box` and `new_box` look like, which those of its `::view-transition-group-children()` follow.
    old_edges: Edges = .{},
    new_edges: Edges = .{},

    fn deinit(self: *Captured, allocator: Allocator) void {
        allocator.free(self.name);
        if (self.containing) |name| allocator.free(name);
        if (self.old_picture) |*picture| picture.deinit();
        for (self.old_values) |value| if (value) |v| allocator.free(v);
        freeClasses(allocator, self.classes);
        self.* = undefined;
    }

    /// What the next page gets of it: all but the new element, which there is none of. The picture goes over and is not copied.
    fn handOver(self: *Captured, allocator: Allocator) Allocator.Error!Captured {
        var copy: Captured = .{ .name = try allocator.dupe(u8, self.name), .has_old_image = self.has_old_image, .old_is_root = self.old_is_root, .old_box = self.old_box, .old_edges = self.old_edges };
        errdefer copy.deinit(allocator);
        if (self.containing) |name| copy.containing = try allocator.dupe(u8, name);
        for (&copy.old_values, self.old_values) |*to, from| if (from) |value| {
            to.* = try allocator.dupe(u8, value);
        };
        copy.classes = try copyNames(allocator, self.classes);
        copy.old_picture = self.old_picture;
        self.old_picture = null;
        return copy;
    }

    /// Its new element, as long as that is there: what `::view-transition-new()` shows, live.
    pub fn newElement(self: *const Captured) ?*runtime.Instance {
        return (self.new_element orelse return null).get();
    }

    /// Whether `part`, one of the four that have a name, is in the tree for it.
    pub fn has(self: *const Captured, part: Part) bool {
        return switch (part) {
            .group, .image_pair => true,
            .old => self.has_old_image,
            .new => self.new_element != null,
            .group_children => self.has_children,
        };
    }

    /// Where its group begins its way, and where it ends: the box that it has in that state, or in the other one if it has none there.
    fn at(self: *const Captured, state: State) struct { *const Box, *const Edges } {
        const is_old = if (state == .old) self.has_old_image else self.new_element == null;
        return if (is_old) .{ &self.old_box, &self.old_edges } else .{ &self.new_box, &self.new_edges };
    }

    /// The natural size of one of its two images: the border box that it is a picture of.
    pub fn imageBox(self: *const Captured, part: Part) *const Box {
        return if (part == .old) &self.old_box else &self.new_box;
    }
};

/// The computed values §7.3.1 captures and §7.9 copies onto the group, in
/// the group styles rule's order.
const captured_properties = [_]css.properties.Longhand{ .writing_mode, .direction, .text_orientation, .mix_blend_mode, .backdrop_filter, .color_scheme };

fn freeClasses(allocator: Allocator, classes: [][]u8) void {
    for (classes) |class| allocator.free(class);
    if (classes.len != 0) allocator.free(classes);
}

/// OWNED by the caller.
fn copyNames(allocator: Allocator, names: []const []const u8) Allocator.Error![][]u8 {
    if (names.len == 0) return &.{};
    const copies = try allocator.alloc([]u8, names.len);
    var made: usize = 0;
    errdefer {
        for (copies[0..made]) |copy| allocator.free(copy);
        allocator.free(copies);
    }
    for (names) |name| {
        copies[made] = try allocator.dupe(u8, name);
        made += 1;
    }
    return copies;
}

/// Level 2 12.1.4 "view transition params": what the page that is left looked like, for the one that comes. Nothing in it is of the old page's realm (GitHub #2505).
pub const Params = struct {
    allocator: Allocator,
    named: std.ArrayList(Captured) = .empty,
    size: [2]f64,
    /// When the navigation began to wait for it: a page that is revealed `update_timeout_ms` later does without.
    began: u64,

    pub fn destroy(self: *Params) void {
        for (self.named.items) |*captured| captured.deinit(self.allocator);
        self.named.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn isLate(began: u64) bool {
        return now() -| began > update_timeout_ms * std.time.ns_per_ms;
    }

    fn now() u64 {
        return @import("platform").monotonicNow().ns;
    }
};

/// "outbound post-capture steps": the navigation that waits until the page it leaves is captured. `go` is called once, whatever becomes of the transition: with what was captured, which is its to
/// destroy, or null. It runs in the middle of a frame, and leaves the navigation itself for a task.
pub const Outbound = struct {
    context: *anyopaque,
    go: *const fn (context: *anyopaque, params: ?*Params) void,
    /// The params' own.
    allocator: Allocator,
};

pub const Transition = struct {
    allocator: Allocator,
    /// The ViewTransition object.
    owner: *runtime.Instance,
    phase: Phase = .pending_capture,
    /// Its "update callback" is traced from the owner (`update_slot`).
    has_update_callback: bool = false,
    /// The document whose transition this is: its relevant global's
    /// associated document, set by startViewTransition.
    document: ?Link = null,
    update_callback_done: OwnedPromise = .{ .slot = .{ .name = "ViewTransition:updateCallbackDone" } },
    ready: OwnedPromise = .{ .slot = .{ .name = "ViewTransition:ready" } },
    finished: OwnedPromise = .{ .slot = .{ .name = "ViewTransition:finished" } },
    /// "named elements", in insertion order.
    named: std.ArrayList(Captured) = .empty,
    next_new_id: u64 = 0,
    /// "initial snapshot containing block size".
    initial_size: ?[2]f64 = null,
    /// §7.5 step 8 waits on the update callback done promise; it had not
    /// settled when the transition was skipped.
    finish_after_update: bool = false,
    /// The navigation that waits for its capture, and when it began to: a transition to another page, in the old one.
    outbound: ?Outbound = null,
    outbound_began: u64 = 0,
    /// It is one, whether that navigation waits still or not: this document's own frames do nothing more for it.
    is_outbound: bool = false,
    /// What ends the wait for the update callback (§7.4 step 9), while that goes on.
    timeout: ?*Timeout = null,
    /// The rules of the dynamic style sheet as they were written last. Owned.
    rules: ?[]u8 = null,
    /// The elements that a capture is at, whose pictures leave each other out: for as long as that takes. BORROWED.
    capturing: []const Named = &.{},
    /// Level 2 §9: the "active types": those that startViewTransition was
    /// given, and then what the ViewTransitionTypeSet has that the `types`
    /// attribute answers (`typesChanged`). Owned.
    active_types: [][]u8 = &.{},

    pub const update_slot: engine.TracedSlot = .{ .name = "ViewTransition:update" };
    const reason_slot: engine.TracedSlot = .{ .name = "ViewTransition:updateReason" };

    pub fn init(allocator: Allocator, owner: *runtime.Instance) Transition {
        return .{ .allocator = allocator, .owner = owner };
    }

    /// The ViewTransition's construction: §6.2's promises, made now; the
    /// finished promise "marked as handled".
    pub fn makePromises(self: *Transition) !void {
        try self.update_callback_done.make(self.owner);
        try self.ready.make(self.owner);
        try self.finished.make(self.owner);
        self.finished.markHandled(self.owner);
    }

    /// With its owner, whatever became of the owner's realm: the edges it has go by name (engine.forgetTracedChild).
    pub fn deinit(self: *Transition) void {
        self.endTimeout();
        self.proceed(null);
        if (self.rules) |rules| self.allocator.free(rules);
        self.rules = null;
        self.update_callback_done.deinit(self.owner);
        self.ready.deinit(self.owner);
        self.finished.deinit(self.owner);
        self.clearNamed();
        self.named.deinit(self.allocator);
        freeClasses(self.allocator, self.active_types);
        self.active_types = &.{};
        if (self.has_update_callback) engine.forgetTracedChild(self.owner, update_slot);
        self.has_update_callback = false;
    }

    fn clearNamed(self: *Transition) void {
        for (self.named.items) |*captured| {
            if (captured.new_element != null) {
                var buffer: [64]u8 = undefined;
                engine.forgetTracedChild(self.owner, newSlot(captured.new_id, &buffer));
            }
            captured.deinit(self.allocator);
        }
        self.named.clearRetainingCapacity();
    }

    /// The navigation that waited goes on, with `params`.
    fn proceed(self: *Transition, params: ?*Params) void {
        const outbound = self.outbound orelse return;
        self.outbound = null;
        outbound.go(outbound.context, params);
    }

    fn endTimeout(self: *Transition) void {
        if (self.timeout) |timeout| timeout.forget();
    }

    fn documentInstance(self: *const Transition) ?*runtime.Instance {
        const link = self.document orelse return null;
        return link.get();
    }

    fn find(self: *const Transition, name: []const u8) ?*Captured {
        for (self.named.items) |*captured| if (std.mem.eql(u8, captured.name, name)) return captured;
        return null;
    }

    /// The captured document element, where that is the only one and has an old picture.
    fn onlyRoot(self: *const Transition) ?*const Captured {
        if (self.named.items.len != 1) return null;
        const captured = &self.named.items[0];
        return if (captured.old_is_root and captured.old_picture != null) captured else null;
    }

    /// Level 2 §10.4: whether the class list captured for `name` contains
    /// every one of `classes`.
    pub fn hasClasses(self: *const Transition, name: []const u8, classes: []const []const u8) bool {
        for (self.named.items) |*captured| {
            if (!std.mem.eql(u8, captured.name, name)) continue;
            outer: for (classes) |wanted| {
                for (captured.classes) |class| if (std.mem.eql(u8, class, wanted)) continue :outer;
                return false;
            }
            return true;
        }
        return false;
    }
};

fn newSlot(id: u64, buffer: *[64]u8) engine.TracedSlot {
    // traced-edges: to-node: drawn once for each element a view transition captures
    return .{ .name = std.fmt.bufPrint(buffer, "ViewTransition:new:{d}", .{id}) catch |err| invariant.unexpected(err, @src()), .to_node = .written_once };
}

/// The model of a ViewTransition object, through its impl.
pub fn transitionOf(instance: *runtime.Instance) ?*Transition {
    return style_hooks.viewTransitionOf(instance);
}

// ============================================================================
// §6.1.1 startViewTransition()
// ============================================================================

/// What startViewTransition's argument gave (Level 2's
/// `(ViewTransitionUpdateCallback or StartViewTransitionOptions)`).
pub const Start = struct {
    /// The update callback, BORROWED, or null.
    update: ?runtime.JSValue = null,
    /// StartViewTransitionOptions' types, OWNED by the transition once
    /// `start` took them.
    types: [][]u8 = &.{},
};

/// §6.1.1 steps 2-7 for the new `transition` (step 1 is the caller's: it
/// made the ViewTransition in this's relevant realm), on `document`.
pub fn start(document: *runtime.Instance, transition_instance: *runtime.Instance, options: Start) !void {
    const transition = transitionOf(transition_instance) orelse {
        freeClasses(document.ctx.allocator, options.types);
        return error.InvalidStateError;
    };
    transition.document = Link.to(document);
    freeClasses(transition.allocator, transition.active_types);
    transition.active_types = options.types;
    // 2. "If updateCallback is provided, set transition's update callback
    // to updateCallback."
    if (options.update) |callback| {
        try engine.traceValueChecked(transition_instance, callback, Transition.update_slot);
        transition.has_update_callback = true;
    }
    // The document's state is made here, by the first transition: every
    // other path reads it (stateOf).
    const state = (try style_engine.ensureViewTransitionState(document)) orelse {
        // A document with no style engine renders nothing: as hidden.
        try skipWithException(transition, "InvalidStateError", "The document is not rendered.");
        return;
    };
    // 4. "If document's visibility state is "hidden", then skip transition
    // with an "InvalidStateError" DOMException, and return transition."
    const visibility = interfaces.Document.get_visibilityState(document) catch ._hidden_;
    if (visibility != ._visible_) {
        try skipWithException(transition, "InvalidStateError", "The document is hidden.");
        return;
    }
    // 5. "If document's active view transition is not null, then skip that
    // view transition with an "AbortError" DOMException in this's relevant
    // Realm."
    if (state.active) |link| if (link.get()) |previous| if (transitionOf(previous)) |previous_transition| {
        if (previous_transition.phase != .done) try skipWithException(previous_transition, "AbortError", "A new view transition started.");
    };
    // 6. "Set document's active view transition to transition."
    setActive(document, state, transition_instance);
    stateMoved(document);
    // "The view transition process continues in setup view transition, via
    // perform pending transition operations": at the next rendering
    // opportunity.
    update_the_rendering.requestFrame(document);
}

/// Level 2 9.3, `:active-view-transition` and, with `types`, `:active-view-transition-type()`: of `root`, a document element.
pub fn inTransition(root: *runtime.Instance, types: ?[]const []const u8) bool {
    const node = instance_bridge.getNodeBase(root) orelse return false;
    const document = (node.getNodeDocument() orelse return false).registeredInstance() orelse return false;
    const transition = transitionOf(activeOf(document) orelse return false) orelse return false;
    const wanted = types orelse return true;
    for (transition.active_types) |its| for (wanted) |name| if (std.mem.eql(u8, its, name)) return true;
    return false;
}

/// Its document has an active view transition from here on, or none, or one of other types: the styles that ask for it are read again.
fn stateMoved(document: *runtime.Instance) void {
    const root = (interfaces.Document.get_documentElement(document) catch return) orelse return;
    style_engine.dynamicStateChanged(root);
}

/// Level 2 9.1: the active types are "mutated at any time, using the transition's types", which is `types` now. Without memory for them they stay as they were.
pub fn typesChanged(instance: *runtime.Instance, types: anytype) void {
    const transition = transitionOf(instance) orelse return;
    const allocator = transition.allocator;
    var next: std.ArrayList([]u8) = .empty;
    for (types.entries.items) |entry| {
        const own = allocator.dupe(u8, entry.value) catch return freeTypes(allocator, &next);
        next.append(allocator, own) catch {
            allocator.free(own);
            return freeTypes(allocator, &next);
        };
    }
    const all = next.toOwnedSlice(allocator) catch return freeTypes(allocator, &next);
    freeClasses(allocator, transition.active_types);
    transition.active_types = all;
    const document = transition.documentInstance() orelse return;
    if (activeOf(document) == instance) stateMoved(document);
}

fn freeTypes(allocator: Allocator, types: *std.ArrayList([]u8)) void {
    for (types.items) |name| allocator.free(name);
    types.deinit(allocator);
}

fn setActive(document: *runtime.Instance, state: *DocumentState, transition: ?*runtime.Instance) void {
    if (transition) |instance| {
        // traced-edges: leak-shape: state.active is a generation Link (Link.get answers null once the transition is freed), so a lost edge loses the active transition, never reads freed memory
        engine.traceChild(document, instance, active_slot);
        state.active = Link.to(instance);
    } else {
        if (state.active != null) engine.forgetTracedChild(document, active_slot);
        state.active = null;
    }
}

// ============================================================================
// §7.2 perform pending transition operations (update the rendering step 18)
// ============================================================================

/// HTML "update the rendering" step 18 for `document`.
pub fn performPendingTransitionOperations(document: *runtime.Instance, frame: update_the_rendering.Frame) void {
    _ = frame;
    const state = stateOf(document) orelse return;
    const link = state.active orelse return;
    const instance = link.get() orelse {
        state.active = null;
        return;
    };
    const transition = transitionOf(instance) orelse return;
    switch (transition.phase) {
        // (Level 2 12.5.1.5.)
        .pending_capture => if (transition.is_outbound) captureOutbound(transition, document) else setup(transition) catch {},
        // 1.1 above.
        // 1.2
        .animating => handleTransitionFrame(transition) catch {},
        else => {},
    }
}

// ============================================================================
// §7.3 setup and activation
// ============================================================================

/// §7.3 "setup view transition".
fn setup(transition: *Transition) !void {
    // 1.
    const document = transition.documentInstance() orelse return;
    // 2. "Flush the update callback queue."
    flushUpdateCallbackQueue(document);
    if (transition.phase != .pending_capture) return;
    // 3. "Capture the old state for transition. If failure is returned, then
    // skip the view transition for transition with an "InvalidStateError"
    // DOMException in transition's relevant Realm, and return."
    if (try captureOldState(transition, document)) |why| {
        try skipWithException(transition, "InvalidStateError", why);
        return;
    }
    // 4. "Set document's rendering suppression for view transitions to
    // true." (Who asks for a picture of it until the new state is there has this one. Of a page with nothing but its root captured, which is most, that is the old image of the root. One that is too
    // large to be kept is seen as it is.)
    if (stateOf(document)) |state| {
        state.goOn();
        if (transition.onlyRoot() == null) state.held_page = pictures.Picture.take(transition.allocator, document) catch null;
        state.rendering_suppression = true;
    }
    // 5. Queue a global task on the DOM manipulation task source.
    try queueTask(transition, .after_capture);
}

const TaskKind = enum { after_capture, flush_queue, page_hidden, timed_out };

const Task = struct {
    allocator: Allocator,
    transition: Link,
    kind: TaskKind,
    kept: bool,

    fn run(context: ?*anyopaque) void {
        const self: *Task = @ptrCast(@alignCast(context orelse return));
        defer drop(self);
        const instance = self.transition.get() orelse return;
        engine.runTaskInRealm(instance.ctx, steps, self) catch {};
    }

    fn steps(context: ?*anyopaque) void {
        const self: *Task = @ptrCast(@alignCast(context orelse return));
        const instance = self.transition.get() orelse return;
        const transition = transitionOf(instance) orelse return;
        const document = transition.documentInstance() orelse return;
        switch (self.kind) {
            .after_capture => {
                // 5.1 "If transition's phase is "done", then abort these
                // steps."
                if (transition.phase == .done) return;
                // 5.2 "schedule the update callback for transition."
                scheduleUpdateCallback(transition) catch {};
                // 5.3 "Flush the update callback queue."
                flushUpdateCallbackQueue(document);
            },
            .flush_queue => flushUpdateCallbackQueue(document),
            // §7.6 (`pageVisibilityChanged`).
            .page_hidden => skipWithException(transition, "InvalidStateError", "The document became hidden.") catch {},
            // §7.4 steps 9.2.1 and 9.2.2. (Its callback may have answered since: it is no wait any more.)
            .timed_out => if (transition.outbound != null) {
                skipWithException(transition, "TimeoutError", "The page was not captured in time.") catch {};
            } else if (transition.phase == .update_callback_called and transition.update_callback_done.status == .pending) skipWithException(transition, "TimeoutError", "The update callback took too long.") catch {},
        }
    }

    fn drop(context: ?*anyopaque) void {
        const self: *Task = @ptrCast(@alignCast(context orelse return));
        if (self.kept) if (self.transition.get()) |instance| engine.releasePlatformObject(instance);
        self.allocator.destroy(self);
    }
};

/// Queue a global task on the DOM manipulation task source, given the
/// transition's relevant global object.
fn queueTask(transition: *Transition, kind: TaskKind) !void {
    if (transition.owner.ctx.getOptionalEventLoop() == null) return;
    const task = try transition.allocator.create(Task);
    task.* = .{ .allocator = transition.allocator, .transition = Link.to(transition.owner), .kind = kind, .kept = true };
    // A keep the engine could not record is not the task's to release
    // (lane traceerr1): its release would end another owner's keep.
    engine.keepPlatformObjectAliveChecked(transition.owner) catch |err| {
        transition.allocator.destroy(task);
        return err;
    };
    // The global names the task (runtime.global_tasks; lane queuetask1).
    runtime.global_tasks.queueRealmGlobalTask(transition.owner.ctx, .dom_manipulation, Task.run, task, Task.drop) catch Task.drop(task);
}

/// The snapshot containing block's size: the viewport's (Crane's media
/// values), the document element's captured rectangle.
fn snapshotContainingBlockSize(document: *runtime.Instance) [2]f64 {
    const media = style_hooks.mediaValues(document);
    return .{ media.width, media.height };
}

/// Where a captured element is: its border box, and the matrix that brings that from the origin of the snapshot containing block to where it is seen, as `transform` has it, which turns a box
/// about its middle.
pub const Box = struct {
    width: f64 = 0,
    height: f64 = 0,
    /// Three rows for x, y and 1, whose third answer divides the others: with a perspective around the element it is no matrix of six numbers.
    matrix: [3][3]f64 = identity,

    const identity: [3][3]f64 = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };

    fn of(element: *runtime.Instance, is_root: bool, document: *runtime.Instance) Box {
        if (is_root) {
            const size = snapshotContainingBlockSize(document);
            return .{ .width = size[0], .height = size[1] };
        }
        if (@import("platform").capabilities.layout == .unsupported) return .{};
        const layout_reads = @import("html").layout_reads;
        if (layout_reads.isDrawn(element)) {
            const allocator = document.ctx.allocator;
            const rects = layout_reads.clientRects(element, allocator) catch return .{};
            defer allocator.free(rects);
            return if (rects.len == 0) .{} else .{ .width = rects[0].width, .height = rects[0].height, .matrix = .{ .{ 1, 0, rects[0].x }, .{ 0, 1, rects[0].y }, .{ 0, 0, 1 } } };
        }
        const size = (layout_reads.boxSize(element) orelse return .{}).offset;
        const zoom = @import("zoom.zig").used(element);
        var box: Box = .{ .width = size.width * zoom, .height = size.height * zoom };
        // Its corners say it: a box without a size has them a pixel apart.
        const across = if (box.width > 0) box.width else 1;
        const down = if (box.height > 0) box.height else 1;
        var corners: [4][2]f64 = undefined;
        for (&corners, [_][2]f64{ .{ 0, 0 }, .{ across, 0 }, .{ 0, down }, .{ across, down } }) |*corner, at| {
            const seen = layout_reads.mapRect(element, .{ .x = at[0], .y = at[1], .width = 0, .height = 0 }, .out_of) orelse return box;
            corner.* = .{ seen.x, seen.y };
        }
        const from = cornerOfAll(element);
        const seen = product(quad(corners, across, down) orelse return box, translation(from[0], from[1]));
        box.matrix = product(product(translation(-box.width / 2, -box.height / 2), seen), translation(box.width / 2, box.height / 2));
        return box;
    }

    /// Where the rectangle around all pieces of `element` begins, which is its size, from the corner of the first one: an inline box that goes on on another line, or has a block in it, begins farther to
    /// the left there.
    fn cornerOfAll(element: *runtime.Instance) [2]f64 {
        const layout_reads = @import("html").layout_reads;
        const allocator = element.ctx.allocator;
        const rects = layout_reads.clientRects(element, allocator) catch return .{ 0, 0 };
        defer allocator.free(rects);
        var out: [2]f64 = .{ 0, 0 };
        if (rects.len > 1) for (rects) |rect| {
            const own = layout_reads.mapRect(element, rect, .into) orelse continue;
            out = .{ @min(out[0], own.x), @min(out[1], own.y) };
        };
        return out;
    }

    /// The one that brings 0, 0 and `across`, 0 and 0, `down` and the corner opposite to `corners`.
    fn quad(corners: [4][2]f64, across: f64, down: f64) ?[3][3]f64 {
        const a, const b, const c, const d = corners;
        // What the fourth one is off by where nothing but lines that are parallel stay so.
        const rest: [2]f64 = .{ a[0] - b[0] - c[0] + d[0], a[1] - b[1] - c[1] + d[1] };
        var g: f64 = 0;
        var h: f64 = 0;
        if (@abs(rest[0]) > 1e-6 or @abs(rest[1]) > 1e-6) {
            const from_right: [2]f64 = .{ b[0] - d[0], b[1] - d[1] };
            const from_below: [2]f64 = .{ c[0] - d[0], c[1] - d[1] };
            const area = from_right[0] * from_below[1] - from_below[0] * from_right[1];
            if (@abs(area) < 1e-9) return null;
            g = (rest[0] * from_below[1] - from_below[0] * rest[1]) / area;
            h = (from_right[0] * rest[1] - rest[0] * from_right[1]) / area;
        }
        return .{
            .{ (b[0] - a[0] + g * b[0]) / across, (c[0] - a[0] + h * c[0]) / down, a[0] },
            .{ (b[1] - a[1] + g * b[1]) / across, (c[1] - a[1] + h * c[1]) / down, a[1] },
            .{ g / across, h / down, 1 },
        };
    }

    fn translation(x: f64, y: f64) [3][3]f64 {
        return .{ .{ 1, 0, x }, .{ 0, 1, y }, .{ 0, 0, 1 } };
    }

    fn product(outer: [3][3]f64, inner: [3][3]f64) [3][3]f64 {
        var out: [3][3]f64 = undefined;
        for (&out, outer) |*row, by| for (row, 0..) |*cell, n| {
            cell.* = by[0] * inner[0][n] + by[1] * inner[1][n] + by[2] * inner[2][n];
        };
        return out;
    }

    /// The same box as it is from the padding box of `outer` with `edges`, whose group-children's it is in (Level 2 "adjust nested view transition group transform"). One that is flattened to nothing has
    /// no inverse, and nothing in it is seen: as it was, then.
    fn within(self: *const Box, outer: *const Box, edges: *const Edges) Box {
        const from = product(product(translation(outer.width / 2, outer.height / 2), outer.matrix), translation(-outer.width / 2, -outer.height / 2));
        const back = inverse(from) orelse return self.*;
        const own = product(product(translation(self.width / 2, self.height / 2), self.matrix), translation(-self.width / 2, -self.height / 2));
        const in_it = product(translation(-edges.widths[3], -edges.widths[0]), product(back, own));
        var out = self.*;
        out.matrix = product(product(translation(-self.width / 2, -self.height / 2), in_it), translation(self.width / 2, self.height / 2));
        return out;
    }

    fn inverse(m: [3][3]f64) ?[3][3]f64 {
        var out: [3][3]f64 = undefined;
        for (&out, 0..) |*row, i| for (row, 0..) |*cell, j| {
            const a, const b = .{ (j + 1) % 3, (j + 2) % 3 };
            const c, const d = .{ (i + 1) % 3, (i + 2) % 3 };
            cell.* = m[a][c] * m[b][d] - m[a][d] * m[b][c];
        };
        const all = m[0][0] * out[0][0] + m[0][1] * out[1][0] + m[0][2] * out[2][0];
        if (@abs(all) < 1e-9) return null;
        // (The same place for w = 1 in the last corner, as all that is made here has it.)
        for (&out) |*row| for (row) |*cell| {
            cell.* /= all;
        };
        return out;
    }

    /// As a style sheet has it. (The corners are doubles: what is beyond the tenth digit is none of the page's.)
    pub fn format(self: *const Box, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const m = &self.matrix;
        const w = m[2][2];
        const is_flat = m[2][0] == 0 and m[2][1] == 0;
        if (w == 0 or (is_flat and w != 1)) return writer.writeAll("none");
        if (is_flat) return writer.print("matrix({d}, {d}, {d}, {d}, {d}, {d})", .{ kept(m[0][0]), kept(m[1][0]), kept(m[0][1]), kept(m[1][1]), kept(m[0][2]), kept(m[1][2]) });
        return writer.print("matrix3d({d}, {d}, 0, {d}, {d}, {d}, 0, {d}, 0, 0, 1, 0, {d}, {d}, 0, {d})", .{
            kept(m[0][0] / w), kept(m[1][0] / w), kept(m[2][0] / w), kept(m[0][1] / w), kept(m[1][1] / w), kept(m[2][1] / w), kept(m[0][2] / w), kept(m[1][2] / w), 1,
        });
    }

    fn kept(value: f64) f64 {
        const rounded = @round(value * 1e10) / 1e10;
        // (No `-0`.)
        return if (rounded == 0) 0 else rounded;
    }
};

/// The border and the corners of a captured element, in px of the page: what its `::view-transition-group-children()` has by itself, so that an `overflow: clip` on that cuts its groups off as the element
/// does its contents.
pub const Edges = struct {
    /// Top, right, bottom, left.
    widths: [4]f64 = @splat(0),
    /// From the top left corner round, along the top or the bottom and along the side.
    radii: [4][2]f64 = @splat(.{ 0, 0 }),
    /// The superellipse parameter of each.
    shapes: [4]f64 = @splat(1),

    /// (The box of the document element is the window, which has none.)
    fn of(element: *runtime.Instance, is_root: bool, style: *const css.computed_style.ComputedStyle, box: *const Box) Edges {
        if (is_root or @import("platform").capabilities.layout == .unsupported) return .{};
        const layout_reads = @import("html").layout_reads;
        if (layout_reads.isDrawn(element)) return .{};
        var out: Edges = .{ .widths = (layout_reads.usedBox(element, .none) orelse return .{}).border };
        const zoom = @import("zoom.zig").used(element);
        const corners = (css.used_corners.of(element.ctx.allocator, style, box.width / zoom, box.height / zoom) catch null) orelse return out;
        out.radii, out.shapes = .{ corners.radii, corners.shapes };
        for (&out.radii) |*radius| for (radius) |*axis| {
            axis.* *= zoom;
        };
        return out;
    }

    /// As the declarations of a rule.
    pub fn format(self: *const Edges, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const w = &self.widths;
        const r = &self.radii;
        try writer.print("border-width: {d}px {d}px {d}px {d}px; border-radius: {d}px {d}px {d}px {d}px / {d}px {d}px {d}px {d}px; corner-shape:", .{ w[0], w[1], w[2], w[3], r[0][0], r[1][0], r[2][0], r[3][0], r[0][1], r[1][1], r[2][1], r[3][1] });
        for (self.shapes) |shape| if (std.math.isInf(shape)) try writer.print(" superellipse({s}infinity)", .{if (shape < 0) "-" else ""}) else try writer.print(" superellipse({d})", .{shape});
        try writer.writeByte(';');
    }
};

test "the box of a group in another one is counted from that one's padding box" {
    const turned: Box = .{ .width = 100, .height = 100, .matrix = .{ .{ 0, -1, 60 }, .{ 1, 0, 20 }, .{ 0, 0, 1 } } };
    // 7 px from both edges of its padding box, 20 by 20, and turned with it.
    const own: Box = .{ .width = 20, .height = 20, .matrix = .{ .{ 0, -1, 131 }, .{ 1, 0, 30 }, .{ 0, 0, 1 } } };
    const inside = own.within(&turned, &.{ .widths = .{ 2, 0, 0, 3 } });
    for (inside.matrix, [3][3]f64{ .{ 1, 0, 7 }, .{ 0, 1, 7 }, .{ 0, 0, 1 } }) |row, want| for (row, want) |cell, number| try std.testing.expectApproxEqAbs(number, cell, 1e-9);
    // And nothing is in one that is as wide as nothing.
    const none: Box = .{ .width = 10, .height = 10, .matrix = .{ .{ 0, 0, 5 }, .{ 0, 0, 5 }, .{ 0, 0, 1 } } };
    try std.testing.expectEqual(own, own.within(&none, &.{}));
}

test "the matrix of a captured box goes by its corners" {
    const written = struct {
        fn written(corners: [4][2]f64) ![]u8 {
            var box: Box = .{ .width = 100, .height = 50 };
            box.matrix = Box.quad(corners, 100, 50).?;
            return std.fmt.allocPrint(std.testing.allocator, "{f}", .{&box});
        }
    }.written;
    for ([_]struct { [4][2]f64, []const u8 }{
        .{ .{ .{ 10.5, 20 }, .{ 110.5, 20 }, .{ 10.5, 70 }, .{ 110.5, 70 } }, "matrix(1, 0, 0, 1, 10.5, 20)" },
        .{ .{ .{ 0, 0 }, .{ 0, 100 }, .{ -50, 0 }, .{ -50, 100 } }, "matrix(0, 1, -1, 0, 0, 0)" },
        // Its right side is half as high: farther away.
        .{ .{ .{ 0, 0 }, .{ 100, 12.5 }, .{ 0, 50 }, .{ 100, 37.5 } }, "matrix3d(2, 0.25, 0, 0.01, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)" },
    }) |case| {
        const said = try written(case[0]);
        defer std.testing.allocator.free(said);
        try std.testing.expectEqualStrings(case[1], said);
    }
}

/// An element's "document-scoped view transition name" (Level 2 §11.4):
/// its computed view-transition-name, null for `none`. `auto` and
/// `match-element` name the element itself ("-ua-element-" and its
/// identity), so its old and new captures pair; an `auto` element with an
/// id is named by it (§11.4 step 3).
fn transitionNameOf(allocator: Allocator, element: *runtime.Instance, style: *const css.computed_style.ComputedStyle) !?[]u8 {
    const value = style.get(.view_transition_name);
    switch (value) {
        .keyword => |keyword| switch (keyword) {
            .none => return null,
            .auto => {
                if (@import("element_data.zig").of(element)) |data| {
                    const id = data.idValue();
                    if (id.len != 0) return try allocator.dupe(u8, id);
                }
                return try std.fmt.allocPrint(allocator, "-ua-element-{x}", .{@intFromPtr(element)});
            },
            .match_element => return try std.fmt.allocPrint(allocator, "-ua-element-{x}", .{@intFromPtr(element)}),
            else => return null,
        },
        .text => |text| {
            // The serialization is the escaped <custom-ident>: the name is
            // the identifier it spells.
            return try css.tokenizer.decode(allocator, text.bytes);
        },
        else => return null,
    }
}

/// The element's view-transition-class (Level 2 §10.2), owned.
fn classesOf(allocator: Allocator, style: *const css.computed_style.ComputedStyle) ![][]u8 {
    const value = style.get(.view_transition_class);
    if (value != .text) return &.{};
    var list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (list.items) |class| allocator.free(class);
        list.deinit(allocator);
    }
    var it = std.mem.tokenizeScalar(u8, value.text.bytes, ' ');
    while (it.next()) |escaped| try list.append(allocator, try css.tokenizer.decode(allocator, escaped));
    return list.toOwnedSlice(allocator);
}

/// Every element of `document`'s tree in tree order (the paint order this
/// engine can know without a renderer).
const ElementWalk = struct {
    root: *NodeBase,
    current: ?*NodeBase,

    fn init(document: *runtime.Instance) ?ElementWalk {
        const node = instance_bridge.getNodeBase(document) orelse return null;
        return .{ .root = node, .current = node.firstChild() };
    }

    fn next(self: *ElementWalk) ?*runtime.Instance {
        while (self.current) |node| {
            self.current = following(node, self.root);
            if (node.node_type != NodeBase.ELEMENT_NODE) continue;
            const instance = node.registeredInstance() orelse continue;
            return instance;
        }
        return null;
    }

    fn following(node: *NodeBase, root: *NodeBase) ?*NodeBase {
        if (node.firstChild()) |child| return child;
        var current: *NodeBase = node;
        while (current != root) {
            if (current.next_sibling) |sibling| return sibling;
            current = current.parent_node orelse return null;
        }
        return null;
    }
};

fn serializeComputed(allocator: Allocator, style: *const css.computed_style.ComputedStyle, longhand: css.properties.Longhand) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try style.serializeResolved(longhand, &out, allocator);
    return out.toOwnedSlice(allocator);
}

/// An element that captures, and its name.
pub const Named = struct {
    element: *runtime.Instance,
    name: []u8,
    /// Its `view-transition-group`, null for `normal`.
    says: ?Nesting = null,
    /// Its "used group name" (Level 2 12.5.4.3): the name of the one whose group its own is in.
    containing: ?[]const u8 = null,

    const Nesting = union(enum) { contain, nearest, name: []const u8 };
};

/// An element's "document-scoped view transition group" (Level 2 12.5.4.1); null for `normal`.
fn nestingOf(arena: Allocator, style: *const css.computed_style.ComputedStyle) !?Named.Nesting {
    return switch (style.get(.view_transition_group)) {
        .keyword => |keyword| switch (keyword) {
            .contain => .contain,
            .nearest => .nearest,
            .none => .{ .name = "" },
            else => null,
        },
        .text => |text| .{ .name = try css.tokenizer.decode(arena, text.bytes) },
        else => null,
    };
}

/// Level 2 12.5.4.2, 12.5.4.3: in whose group the group of each of `elements` is. Nothing is looked for where the page has said nothing of it.
fn nest(arena: Allocator, elements: []Named) !void {
    for (elements) |*one| {
        if (one.says != null) break;
    } else return;
    var places: std.AutoHashMapUnmanaged(*runtime.Instance, usize) = .empty;
    for (elements, 0..) |*one, i| try places.put(arena, one.element, i);
    for (elements) |*one| {
        const own = one.says orelse .contain;
        var up = style_engine.flatTreeParentElement(one.element);
        while (up) |element| : (up = style_engine.flatTreeParentElement(element)) {
            const ancestor = &elements[places.get(element) orelse continue];
            switch (own) {
                .nearest => {
                    one.containing = ancestor.name;
                    break;
                },
                .contain => if (ancestor.says != null) {
                    one.containing = ancestor.name;
                    break;
                },
                // "A child of the [group] generated by this element's flat tree ancestor element with a view-transition-name value that matches, if any. If no such element is present, (...) a direct child of
                // the ::view-transition" (3.3). So in Chrome 159, and in the web platform tests: `none` leaves every group. (12.5.4.3 step 4 has "otherwise containingGroupName", which the same
                // specification says nowhere else.)
                .name => |name| if (std.mem.eql(u8, name, ancestor.name)) {
                    one.containing = ancestor.name;
                    break;
                },
            }
        }
    }
}

const same_name = "Two elements have the same view-transition-name.";

/// The elements of `document` that capture (§7.3.1 steps 3, 4 and 7, §7.3.2 steps 2 to 4), in paint order: null where two have one name. Their names are `arena`'s.
fn namedElements(arena: Allocator, document: *runtime.Instance) !?[]Named {
    var found: std.ArrayList(Named) = .empty;
    var walk = ElementWalk.init(document) orelse return &.{};
    while (walk.next()) |element| {
        // 7.3-7.4: "If transitionName is none, or element is not rendered,
        // then continue."
        const style_hold = (try style_engine.computedStyle(element, null)) orelse continue;
        defer style_hold.release();
        const name = try transitionNameOf(arena, element, style_hold.style) orelse continue;
        if (!try style_engine.isBeingRendered(element)) continue;
        // 7.1, 7.2: "If any flat tree ancestor of this element skips its contents, then continue. If element has more than one box fragment, then continue."
        if (!pictures.isWhole(document, element)) continue;
        // 7.5 "If usedTransitionNames contains transitionName, then ...
        // return failure."
        for (found.items) |one| if (std.mem.eql(u8, one.name, name)) return null;
        // 7.6-7.8
        try found.append(arena, .{ .element = element, .name = name, .says = try nestingOf(arena, style_hold.style) });
    }
    try nest(arena, found.items);
    pictures.sortByPaint(document, found.items);
    return found.items;
}

/// §7.3.1 "capture the old state": null, or for failure what went wrong.
fn captureOldState(transition: *Transition, document: *runtime.Instance) !?[]const u8 {
    const allocator = transition.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    // 5. No implementation-defined maximum is reached by a viewport.
    // 6. "Set transition's initial snapshot containing block size."
    transition.initial_size = snapshotContainingBlockSize(document);
    const root = interfaces.Document.get_documentElement(document) catch null;
    const elements = try namedElements(arena_state.allocator(), document) orelse return same_name;
    // 7.7, and 9 at the end: each is "captured in a view transition" as long as the pictures are taken.
    transition.capturing = elements;
    defer transition.capturing = &.{};
    // 8. "For each element in captureElements": the capture.
    for (elements) |one| {
        const element = one.element;
        const style_hold = (try style_engine.computedStyle(element, null)) orelse continue;
        defer style_hold.release();
        const style = style_hold.style;
        var capture: Captured = .{ .name = try allocator.dupe(u8, one.name), .has_old_image = true };
        errdefer capture.deinit(allocator);
        // 7.3-7.6: the snapshot containing block for the document element,
        // else the element's border box.
        capture.old_is_root = root != null and root.? == element;
        capture.old_box = .of(element, capture.old_is_root, document);
        // Level 2 12.5.4.4 "compute the old view-transition-group".
        capture.containing = if (one.containing) |name| try allocator.dupe(u8, name) else null;
        capture.old_edges = .of(element, capture.old_is_root, style, &capture.old_box);
        // 8.7-8.12
        for (captured_properties, 0..) |longhand, i| capture.old_values[i] = try serializeComputed(allocator, style, longhand);
        capture.classes = try classesOf(allocator, style);
        // 8.3 "capturing the image". (One that is too large is no picture to go on with: [ruling web1-16].)
        // What a navigation waits for goes with that, and is from its memory.
        capture.old_picture = pictures.Picture.take(if (transition.outbound) |its| its.allocator else allocator, element) catch |err| switch (err) {
            error.TooLarge => {
                capture.deinit(allocator);
                return "What an element with a view-transition-name shows is too large to be kept.";
            },
            error.OutOfMemory => |its| return its,
        };
        // 8.14 "Set namedElements[transitionName] to capture."
        if (transition.find(one.name)) |existing| {
            existing.deinit(allocator);
            existing.* = capture;
        } else try transition.named.append(allocator, capture);
    }
    return null;
}

/// §7.3.2 "capture the new state": null, or for failure what went wrong.
fn captureNewState(transition: *Transition, document: *runtime.Instance) !?[]const u8 {
    const allocator = transition.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    for (try namedElements(arena_state.allocator(), document) orelse return same_name) |one| {
        const style_hold = (try style_engine.computedStyle(one.element, null)) orelse continue;
        defer style_hold.release();
        // 4.7 "If namedElements[transitionName] does not exist, then set
        // namedElements[transitionName] to a new captured element struct."
        const captured = transition.find(one.name) orelse blk: {
            const name = try allocator.dupe(u8, one.name);
            errdefer allocator.free(name);
            try transition.named.append(allocator, .{ .name = name });
            break :blk &transition.named.items[transition.named.items.len - 1];
        };
        // 4.8 "Set namedElements[transitionName]'s new element to element."
        const id = transition.next_new_id;
        transition.next_new_id += 1;
        var buffer: [64]u8 = undefined;
        try engine.traceChildChecked(transition.owner, one.element, newSlot(id, &buffer));
        captured.new_element = Link.to(one.element);
        captured.new_id = id;
        freeClasses(allocator, captured.classes);
        captured.classes = &.{};
        captured.classes = try classesOf(allocator, style_hold.style);
        // Level 2 12.5.4.5 "compute the new view-transition-group".
        const containing = if (one.containing) |name| try allocator.dupe(u8, name) else null;
        if (captured.containing) |old| allocator.free(old);
        captured.containing = containing;
    }
    // 12.5.4.6 "reparent a ::view-transition-group() to its specified containing group". (None is in itself: a new element's is in a new one's, and one that is gone in one that was around it.)
    for (transition.named.items) |*captured| if (captured.containing) |name| for (transition.named.items, 0..) |*other, i| if (other != captured and std.mem.eql(u8, other.name, name)) {
        captured.group = i;
        other.has_children = true;
        break;
    };
    return null;
}

/// §7.3 "activate view transition".
fn activate(transition: *Transition) !void {
    // 1. "If transition's phase is "done", then return."
    if (transition.phase == .done) return;
    const document = transition.documentInstance() orelse return;
    // 2.
    if (stateOf(document)) |state| state.goOn();
    // 3. "If transition's initial snapshot containing block size is not
    // equal to the snapshot containing block size, then skip".
    if (transition.initial_size) |initial| {
        const now = snapshotContainingBlockSize(document);
        if (initial[0] != now[0] or initial[1] != now[1]) {
            try skipWithException(transition, "InvalidStateError", "The snapshot containing block changed size.");
            return;
        }
    }
    // 4. "Capture the new state for transition."
    if (try captureNewState(transition, document)) |why| {
        try skipWithException(transition, "InvalidStateError", why);
        return;
    }
    // 5. Each new element's "captured in a view transition": painting only.
    // 6. "Setup transition pseudo-elements for transition."
    if (stateOf(document)) |state| state.show_tree = true;
    // 7. "Update pseudo-element styles for transition." (with step 6's
    // rules: the dynamic sheet is written whole)
    if (!try updatePseudoElementStyles(transition, document)) {
        try skipWithException(transition, "InvalidStateError", "A captured element is not rendered.");
        return;
    }
    // 8.
    transition.phase = .animating;
    if (stateOf(document)) |state| state.trees +%= 1;
    treeMoved(document);
    // 9. "Resolve transition's ready promise."
    transition.ready.resolve(transition.owner, .undefined);
    update_the_rendering.requestFrame(document);
}

// ============================================================================
// Level 2 §12.5: from one page to the next
// ============================================================================

/// 12.3 "resolve @view-transition rule": the types of `document`'s rule, or null for "skip transition". BORROWED, until script runs.
fn ruleOf(document: *runtime.Instance) ?[]const []const u8 {
    // 1.
    if ((interfaces.Document.get_visibilityState(document) catch ._hidden_) != ._visible_) return null;
    // 2-5.
    const rule = (style_engine.viewTransitionRule(document) catch null) orelse return null;
    if (rule.navigation != .auto) return null;
    // 6-8.
    return rule.typeList();
}

/// "can initiate outbound view transition" of `document`, which has been revealed. (Asked when it is wanted: a navigation ends in the thread of the page that it leaves.)
pub fn canStartOutbound(document: *runtime.Instance) bool {
    return ruleOf(document) != null;
}

/// A new ViewTransition that is `document`'s active one, with `types`, which are copied.
fn newActive(document: *runtime.Instance, types: []const []const u8) !*Transition {
    const state = (try style_engine.ensureViewTransitionState(document)) orelse return error.InvalidStateError;
    const copies = try copyNames(document.ctx.allocator, types);
    const instance = interfaces.ViewTransition.init(document.ctx.allocator, document.ctx) catch |err| {
        freeClasses(document.ctx.allocator, copies);
        return err;
    };
    const transition = transitionOf(instance) orelse {
        freeClasses(document.ctx.allocator, copies);
        return error.InvalidStateError;
    };
    transition.active_types = copies;
    transition.document = Link.to(document);
    setActive(document, state, instance);
    stateMoved(document);
    return transition;
}

/// 12.5.1.2 "setup cross-document view-transition" in `document`, which a navigation is about to replace: its new ViewTransition, which `pageswap` is fired with, or null where there is none; only
/// then is `outbound` not called. The document is captured at its next frame.
pub fn startOutbound(document: *runtime.Instance, outbound: Outbound) ?*runtime.Instance {
    // 2-4.
    if (ruleOf(document) == null) return null;
    // 5. "If oldDocument's active view transition is not null, then skip [it] with an "AbortError" DOMException".
    if (activeOf(document)) |previous| if (transitionOf(previous)) |transition| skipWithException(transition, "AbortError", "The page is left.") catch {};
    // 6, 7 and 9.
    const transition = newActive(document, ruleOf(document) orelse return null) catch return null;
    // 8.
    transition.is_outbound = true;
    transition.outbound = outbound;
    transition.outbound_began = Params.now();
    // (One that gets no frame.)
    Timeout.start(transition);
    update_the_rendering.requestFrame(document);
    // 11.
    return transition.owner;
}

/// 12.5.1.5: `document`, which a navigation waits for, is captured, and the navigation goes on. What the page does from then on is in no picture, and its ViewTransition is skipped as the page is hidden.
fn captureOutbound(transition: *Transition, document: *runtime.Instance) void {
    const outbound = transition.outbound orelse return;
    transition.endTimeout();
    // 2-6. (The page stands still for no longer than this takes.)
    transition.proceed(captureFor(transition, document, outbound.allocator) catch null);
}

fn captureFor(transition: *Transition, document: *runtime.Instance, allocator: Allocator) !?*Params {
    if (Params.isLate(transition.outbound_began) or try captureOldState(transition, document) != null) return null;
    const params = try allocator.create(Params);
    params.* = .{ .allocator = allocator, .size = transition.initial_size orelse .{ 0, 0 }, .began = transition.outbound_began };
    errdefer params.destroy();
    try params.named.ensureTotalCapacityPrecise(allocator, transition.named.items.len);
    for (transition.named.items) |*captured| params.named.appendAssumeCapacity(try captured.handOver(allocator));
    transition.clearNamed();
    return params;
}

/// `document`, just made or about to be shown again, comes after a page that looked like `params`, which are its from here on.
pub fn setInbound(document: *runtime.Instance, params: *Params) void {
    const state = (style_engine.ensureViewTransitionState(document) catch null) orelse return params.destroy();
    if (state.inbound) |old| old.destroy();
    state.inbound = params;
}

/// 12.5.2 "resolve inbound cross-document view-transition" for `document`, which is being revealed: its ViewTransition, for `pagereveal`, or null.
pub fn resolveInbound(document: *runtime.Instance) !?*runtime.Instance {
    const state = stateOf(document) orelse return null;
    // 4-6.
    const params = state.inbound orelse return null;
    state.inbound = null;
    defer params.destroy();
    if (Params.isLate(params.began)) return null;
    // 7.
    if (activeOf(document) != null) return null;
    // 8-11 and 14.
    const transition = try newActive(document, ruleOf(document) orelse return null);
    errdefer clear(transition, document);
    transition.initial_size = params.size;
    try transition.named.ensureTotalCapacityPrecise(transition.allocator, params.named.items.len);
    for (params.named.items) |*captured| transition.named.appendAssumeCapacity(try captured.handOver(transition.allocator));
    // 12.
    transition.update_callback_done.resolve(transition.owner, .undefined);
    // 13.
    transition.phase = .update_callback_called;
    return transition.owner;
}

/// HTML "reveal" step 5: `instance`, which `resolveInbound` made, is activated, and what its promises are waited for with runs before the frame goes on.
pub fn activateInbound(instance: *runtime.Instance) void {
    engine.runTaskInRealm(instance.ctx, struct {
        fn steps(data: ?*anyopaque) void {
            const transition = transitionOf(@ptrCast(@alignCast(data.?))) orelse return;
            activate(transition) catch {};
        }
    }.steps, instance) catch {};
}

// ============================================================================
// §7.3.3 and §7.9: the dynamic view transition style sheet
// ============================================================================

/// §7.9 "update pseudo-element styles", with §7.3.3's rules: the document's
/// dynamic view transition style sheet rewritten from the named elements.
/// False for failure (a new element no longer rendered).
fn updatePseudoElementStyles(transition: *Transition, document: *runtime.Instance) !bool {
    const allocator = transition.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(allocator);
    const root = interfaces.Document.get_documentElement(document) catch null;
    // (First where each of them is: one that is in the group of another is counted from there.)
    for (transition.named.items) |*captured| if (captured.newElement()) |element| {
        // 3.1 "Return failure if ... capturedElement's new element has a flat tree ancestor that skips its contents", "is not rendered" or "has more than one box fragment".
        if (!try style_engine.isBeingRendered(element) or !pictures.isWhole(document, element)) return false;
        // 3.2-3.5: the snapshot containing block, else its border box.
        const is_root = root != null and root.? == element;
        captured.new_box = .of(element, is_root, document);
        if (!captured.has_children) continue;
        const style_hold = (try style_engine.computedStyle(element, null)) orelse return false;
        defer style_hold.release();
        captured.new_edges = .of(element, is_root, style_hold.style, &captured.new_box);
    };
    for (transition.named.items) |*captured| {
        var name_buffer: std.ArrayList(u8) = .empty;
        defer name_buffer.deinit(allocator);
        try css.serialize.appendIdentifier(&name_buffer, allocator, captured.name);
        const name = name_buffer.items;
        const new_element = captured.newElement();
        // Level 2 12.5.4.7 "adjust the group's transform to be relative to its containing ::view-transition-group()".
        const around_it: ?*const Captured = if (captured.group) |at| &transition.named.items[at] else null;
        const old_box = placed(&captured.old_box, around_it, .old);
        // §7.3.3 step 3.7-3.9: the animation rules.
        if (!captured.has_old_image) {
            try appendRule(&text, allocator, ":root::view-transition-new({s}) {{ animation-name: -ua-view-transition-fade-in; }}\n", .{name});
        } else if (new_element == null) {
            try appendRule(&text, allocator, ":root::view-transition-old({s}) {{ animation-name: -ua-view-transition-fade-out; }}\n", .{name});
        } else {
            try appendRule(&text, allocator, "@keyframes -ua-view-transition-group-anim-{s} {{ from {{ transform: {f}; width: {d}px; height: {d}px; backdrop-filter: {s}; }} }}\n", .{ name, &old_box, old_box.width, old_box.height, captured.old_values[4] orelse "none" });
            try appendRule(&text, allocator, ":root::view-transition-group({s}) {{ animation-name: -ua-view-transition-group-anim-{s}; }}\n", .{ name, name });
            try appendRule(&text, allocator, ":root::view-transition-image-pair({s}) {{ isolation: isolate; }}\n", .{name});
            try appendRule(&text, allocator, ":root::view-transition-old({s}) {{ animation-name: -ua-view-transition-fade-out, -ua-mix-blend-mode-plus-lighter; }}\n", .{name});
            try appendRule(&text, allocator, ":root::view-transition-new({s}) {{ animation-name: -ua-view-transition-fade-in, -ua-mix-blend-mode-plus-lighter; }}\n", .{name});
        }
        // §7.9 step 1: the group styles rule.
        // (What is gone goes along with what it was in.)
        const box = placed(captured.at(.new)[0], around_it, if (new_element != null) .new else .old);
        var owned_values: [captured_properties.len]?[]u8 = @splat(null);
        defer for (owned_values) |value| if (value) |v| allocator.free(v);
        var values: [captured_properties.len][]const u8 = undefined;
        if (new_element) |element| {
            const style_hold = (try style_engine.computedStyle(element, null)) orelse return false;
            defer style_hold.release();
            const style = style_hold.style;
            // 3.6-3.11
            for (captured_properties, 0..) |longhand, i| {
                owned_values[i] = try serializeComputed(allocator, style, longhand);
                values[i] = owned_values[i].?;
            }
        } else for (captured_properties, 0..) |_, i| {
            values[i] = captured.old_values[i] orelse "initial";
        }
        try appendRule(&text, allocator, ":root::view-transition-group({s}) {{ width: {d}px; height: {d}px; transform: {f}; writing-mode: {s}; direction: {s}; text-orientation: {s}; mix-blend-mode: {s}; backdrop-filter: {s}; color-scheme: {s}; }}\n", .{ name, box.width, box.height, &box, values[0], values[1], values[2], values[3], values[4], values[5] });
        // (The specification has no text for these. Chrome 159 has them so; Firefox 162 and Safari 27.3 have no such pseudo-element.)
        if (captured.has_children) {
            const moves = captured.has_old_image and new_element != null;
            if (moves) try appendRule(&text, allocator, "@keyframes -ua-view-transition-group-children-anim-{s} {{ from {{ {f} }} }}\n", .{ name, &captured.old_edges });
            try appendRule(&text, allocator, ":root::view-transition-group-children({s}) {{ {f} animation-name: {s}{s}; }}\n", .{ name, captured.at(.new)[1], if (moves) "-ua-view-transition-group-children-anim-" else "none", if (moves) name else "" });
        }
    }
    // (Each frame asks, and each new sheet has every style of the page made again.)
    if (transition.rules) |rules| if (std.mem.eql(u8, text.items, rules)) return true;
    const rules = try text.toOwnedSlice(allocator);
    if (transition.rules) |old| allocator.free(old);
    transition.rules = rules;
    try style_engine.setViewTransitionSheet(document, rules);
    return true;
}

/// `box` in the group of `around_it`, where that begins or ends its way, if it is in one: so it is where the element was at the one end and where it is at the other, whichever of the two is new.
fn placed(box: *const Box, around_it: ?*const Captured, state: State) Box {
    const outer, const edges = (around_it orelse return box.*).at(state);
    return box.within(outer, edges);
}

fn appendRule(text: *std.ArrayList(u8), allocator: Allocator, comptime format: []const u8, args: anytype) !void {
    try text.print(allocator, format, args);
}

// ============================================================================
// §7.4 the update callback
// ============================================================================

/// §7.4 "schedule the update callback".
fn scheduleUpdateCallback(transition: *Transition) !void {
    const document = transition.documentInstance() orelse return;
    const state = stateOf(document) orelse return;
    // 1. "Append transition to transition's relevant settings object's
    // update callback queue."
    const id = state.next_queue_id;
    state.next_queue_id += 1;
    try state.queue.append(transition.allocator, .{ .transition = Link.to(transition.owner), .id = id });
    var buffer: [64]u8 = undefined;
    // A transition the document could not keep leaves the queue (lane
    // traceerr1).
    engine.traceChildChecked(document, transition.owner, queueSlot(id, &buffer)) catch |err| {
        _ = state.queue.pop();
        return err;
    };
    // 2. "Queue a global task ... to flush the update callback queue."
    try queueTask(transition, .flush_queue);
}

/// §7.4 "flush the update callback queue".
fn flushUpdateCallbackQueue(document: *runtime.Instance) void {
    const state = stateOf(document) orelse return;
    if (state.queue.items.len == 0) return;
    // Taken first: a callback can schedule another.
    const allocator = document.ctx.allocator;
    const entries = state.queue.toOwnedSlice(allocator) catch return;
    defer allocator.free(entries);
    // 1. "For each transition in document's update callback queue, call the
    // update callback given transition."
    for (entries) |entry| {
        const instance = entry.transition.get() orelse continue;
        if (transitionOf(instance)) |transition| callUpdateCallback(transition) catch {};
        var buffer: [64]u8 = undefined;
        if (stateOf(document) != null) engine.forgetTracedChild(document, queueSlot(entry.id, &buffer));
    }
    // 2. "Set document's update callback queue to an empty list."
}

/// §7.4 "call the update callback".
fn callUpdateCallback(transition: *Transition) !void {
    const owner = transition.owner;
    const realm = owner.ctx;
    // 1-2.
    if (transition.phase != .done) transition.phase = .update_callback_called;
    // 3-5. callbackPromise: "a promise resolved with undefined", or the
    // result of invoking the update callback (a Promise<any>-returning
    // callback: what it throws is a rejection).
    var callback_promise: engine.Owned = undefined;
    const callback_value = if (transition.has_update_callback) engine.tracedValue(owner, Transition.update_slot) else null;
    if (callback_value) |function| {
        defer function.release();
        const callback: engine.CallbackFunction = .{ .function = .{ .value = function.borrow() }, .context = realm };
        // Golden rule 2 (live probes of Chrome 157 & Firefox 159/161): both pass
        // a same-realm %Promise% through with 0 extra microtask ticks.
        callback_promise = callbacks.call.ViewTransitionUpdateCallback.invokePromiseResolve(realm, &callback, .undefined, .{}) catch |err| switch (err) {
            // A Window whose document is not fully active runs no callback.
            error.OutOfMemory => return err,
            else => return,
        };
    } else callback_promise = try engine.createResolvedPromise(realm, .undefined);
    defer callback_promise.release();
    // 6-8. "React to callbackPromise with fulfillSteps and rejectSteps."
    const reaction = try transition.allocator.create(Reaction);
    reaction.* = .{ .allocator = transition.allocator, .transition = Link.to(owner) };
    // A keep the engine could not record is not the reaction's to release
    // (lane traceerr1).
    engine.keepPlatformObjectAliveChecked(owner) catch |err| {
        transition.allocator.destroy(reaction);
        return err;
    };
    engine.reactToPromise(realm, callback_promise.borrow(), &Reaction.steps, reaction) catch |err| {
        Reaction.dropped(reaction);
        return err;
    };
    // 9. "To skip a transition after a timeout": the page stands still until then.
    if (transition.phase != .done) Timeout.start(transition);
}

/// How long an update callback may take, in ms: "an implementation-defined duration". Chrome 160 waits for 4 s and Firefox 162 for 10 (asked), and WebKit for 4 (ViewTransition.h, `defaultTimeout`).
const update_timeout_ms = 4000;

/// The timer of §7.4 step 9. Its timer owns it, or the transition once that has taken the timer back.
const Timeout = struct {
    allocator: Allocator,
    transition: ?*Transition,
    timer: runtime.TimerInterface,
    id: runtime.TimerId = 0,

    fn start(transition: *Transition) void {
        transition.endTimeout();
        const timer = transition.owner.ctx.getOptionalTimer() orelse return;
        const self = transition.allocator.create(Timeout) catch return;
        self.* = .{ .allocator = transition.allocator, .transition = transition, .timer = timer };
        const id = timer.setTimeoutOwned(update_timeout_ms, &fire, self, &drop);
        if (id == 0) return self.allocator.destroy(self);
        self.id = id;
        transition.timeout = self;
    }

    fn forget(self: *Timeout) void {
        if (self.transition) |transition| transition.timeout = null;
        self.transition = null;
        if (self.timer.clearTimeout(self.id)) self.allocator.destroy(self);
    }

    /// 9.2: a task then skips it.
    fn fire(data: ?*anyopaque) void {
        const self: *Timeout = @ptrCast(@alignCast(data orelse return));
        const transition = self.transition;
        drop(self);
        queueTask(transition orelse return, .timed_out) catch {};
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Timeout = @ptrCast(@alignCast(data orelse return));
        if (self.transition) |transition| transition.timeout = null;
        self.allocator.destroy(self);
    }
};

const Reaction = struct {
    allocator: Allocator,
    transition: Link,

    const steps: engine.PromiseReactionSteps = .{ .fulfilled = fulfilled, .rejected = rejected, .dropped = dropped };

    fn fulfilled(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *Reaction = @ptrCast(@alignCast(data orelse return));
        defer dropped(self);
        const instance = self.transition.get() orelse return;
        const transition = transitionOf(instance) orelse return;
        transition.endTimeout();
        // fulfillSteps 1. "Resolve transition's update callback done
        // promise with undefined."
        transition.update_callback_done.resolve(instance, .undefined);
        if (transition.finish_after_update) {
            transition.finish_after_update = false;
            transition.finished.resolve(instance, .undefined);
        }
        // 2. "Activate transition."
        activate(transition) catch {};
    }

    fn rejected(data: ?*anyopaque, reason: runtime.JSValue) void {
        const self: *Reaction = @ptrCast(@alignCast(data orelse return));
        defer dropped(self);
        const instance = self.transition.get() orelse return;
        const transition = transitionOf(instance) orelse return;
        transition.endTimeout();
        // rejectSteps 1. "Reject transition's update callback done promise
        // with reason."
        transition.update_callback_done.reject(instance, reason);
        // traced-edges: leak-shape: the reason is a JavaScript value no native pointer names, so a lost edge leaves it unread (tracedValue answers null), never freed memory read
        engine.traceValue(instance, reason, Transition.reason_slot);
        // 2. "If transition's phase is "done", then return." - its finished
        // promise rejects along (§7.5 step 8).
        if (transition.phase == .done) {
            if (transition.finish_after_update) {
                transition.finish_after_update = false;
                transition.finished.reject(instance, reason);
            }
            return;
        }
        // 3. "Mark as handled transition's ready promise."
        transition.ready.markHandled(instance);
        // 4. "Skip the view transition transition with reason."
        skip(transition, reason) catch {};
    }

    fn dropped(data: ?*anyopaque) void {
        const self: *Reaction = @ptrCast(@alignCast(data orelse return));
        if (self.transition.get()) |instance| engine.releasePlatformObject(instance);
        self.allocator.destroy(self);
    }
};

// ============================================================================
// §7.5 skip, §7.8 transition frames, §7.10 clear
// ============================================================================

/// Skip `transition` with a new DOMException named `name` in its relevant
/// realm.
pub fn skipWithException(transition: *Transition, name: []const u8, message: []const u8) !void {
    const exception = try engine.createDOMException(transition.owner.ctx, name, message);
    defer exception.release();
    try skip(transition, exception.borrow());
}

/// §7.5 "skip the view transition" with `reason` (BORROWED).
pub fn skip(transition: *Transition, reason: runtime.JSValue) !void {
    const owner = transition.owner;
    // 1. 2. (a skipped transition is not skipped again)
    if (transition.phase == .done) return;
    const document = transition.documentInstance();
    // 3. "If transition's phase is before "update-callback-called", then
    // schedule the update callback for transition."
    if (transition.phase == .pending_capture) try scheduleUpdateCallback(transition);
    transition.endTimeout();
    // 4. "Set rendering suppression for view transitions to false."
    if (document) |doc| if (stateOf(doc)) |state| {
        if (state.rendering_suppression) {
            state.goOn();
            update_the_rendering.requestFrame(doc);
        }
        // 5. "If document's active view transition is transition, Clear view
        // transition transition."
        if (state.active) |link| if (link.get() == owner) clear(transition, doc);
    };
    // 6.
    transition.phase = .done;
    // (Level 2 12.5.1.4.)
    transition.proceed(null);
    // 7. "Reject transition's ready promise with reason."
    transition.ready.reject(owner, reason);
    // 8. "Resolve transition's finished promise with the result of reacting
    // to transition's update callback done promise": undefined when it
    // fulfilled, its reason when it rejected - now if it settled, else when
    // it does (Reaction).
    switch (transition.update_callback_done.status) {
        .fulfilled => transition.finished.resolve(owner, .undefined),
        .rejected => if (engine.tracedValue(owner, Transition.reason_slot)) |kept| {
            defer kept.release();
            transition.finished.reject(owner, kept.borrow());
        } else transition.finished.reject(owner, reason),
        .pending => transition.finish_after_update = true,
    }
}

/// §7.6 "view transition page-visibility change steps", HTML's "update the
/// visibility state" step 5 for `document`: one that became hidden skips its
/// active view transition, in a task of the DOM manipulation task source. It is
/// not rendered any more, so nothing else would end the transition.
///
/// The spec's task asks for the visibility state itself, and asserts that a
/// visible document has no active view transition. That of a page which the
/// back/forward cache keeps runs when the page is shown again, and is visible,
/// with the transition that it was left with. So the state is asked here, and the
/// task skips the transition that it was queued for.
pub fn pageVisibilityChanged(document: *runtime.Instance) void {
    if ((interfaces.Document.get_visibilityState(document) catch ._hidden_) == ._visible_) return;
    // What the page before it looked like is for one that is seen at once (Level 2 12.3, asked as it is revealed): one that was hidden meanwhile does without.
    if (stateOf(document)) |state| if (state.inbound) |params| {
        state.inbound = null;
        params.destroy();
    };
    const transition = transitionOf(activeOf(document) orelse return) orelse return;
    if (transition.phase == .done) return;
    queueTask(transition, .page_hidden) catch {};
}

/// `document` is destroyed - an unloading document cleanup step
/// (ViewTransition's `endTransitionsOf`): every view transition of it is
/// done, and the document keeps none of them. The spec reaches a destroyed
/// document's transition only through §7.6, whose skip is a global task the
/// destroyed document never runs (HTML "destroy a document" step 5), so its
/// active view transition, traced from the document, stayed for as long as
/// script held the document - a removed frame's transition lived as long as
/// the parent held the frame's Window (lane keepaudit1, queue 245: +1 live
/// per frame in gc_bench). The browsers end it at the context's destruction,
/// with nothing settled for script:
/// - Blink ViewTransition::ContextDestroyed (core/view_transition/
///   view_transition.cc): "Don't try to interact with script after the
///   Document starts shutdown" - script_delegate_.Clear(), then
///   SkipTransition(kRejectAbort, kContextDestroyed), which clears the
///   document's transition;
/// - WebKit ViewTransition::stop() (Source/WebCore/dom/ViewTransition.cpp):
///   `m_phase = ViewTransitionPhase::Done`, and clearViewTransition() when it
///   is the document's active view transition.
/// - Gecko Document::Destroy() (dom/base/Document.cpp, firefox main
///   3e9b55ee9bf8; MPL-2.0, read, not copied) calls
///   MaybeSkipActiveViewTransition(SkipTransitionReason::DocumentHidden),
///   which clears the document's active transition and rejects its ready
///   promise with an InvalidStateError.
/// All three clear the document's transition; two of three (Chrome, Safari)
/// settle nothing script can see, and nor does this (golden rule 2, no newer
/// spec involved; [ruling keepaudit1-3]): the phase is "done" and the
/// document's edges to the transitions go (§7.10 "clear view transition" for
/// the active one), so a held transition reads done, the document's
/// activeViewTransition reads null, and one nobody holds is collected once
/// its last task or reaction lets it go.
pub fn documentDestroyed(document: *runtime.Instance) void {
    const state = stateOf(document) orelse return;
    // The update callback queue's transitions (§7.4): none is called now.
    if (state.queue.items.len != 0) {
        const allocator = document.ctx.allocator;
        const entries = state.queue.toOwnedSlice(allocator) catch return;
        defer allocator.free(entries);
        for (entries) |entry| {
            if (entry.transition.get()) |instance| if (transitionOf(instance)) |transition| {
                transition.phase = .done;
            };
            var buffer: [64]u8 = undefined;
            engine.forgetTracedChild(document, queueSlot(entry.id, &buffer));
        }
    }
    // The active view transition.
    const link = state.active orelse return;
    const instance = link.get() orelse return setActive(document, state, null);
    const transition = transitionOf(instance) orelse return setActive(document, state, null);
    transition.phase = .done;
    transition.endTimeout();
    transition.proceed(null);
    state.goOn();
    // (No style of a document that goes hears of it.)
    setActive(document, state, null);
    clear(transition, document);
}

/// §7.8 "handle transition frame".
fn handleTransitionFrame(transition: *Transition) !void {
    // 1.
    const document = transition.documentInstance() orelse return;
    // 2-3. Any animation of the transition root pseudo-element or its
    // descendants that is paused or running.
    // 4. "If hasActiveAnimations is false": the end.
    if (!hasActiveAnimations(document)) {
        transition.phase = .done;
        clear(transition, document);
        transition.finished.resolve(transition.owner, .undefined);
        return;
    }
    // 5.
    if (transition.initial_size) |initial| {
        const now = snapshotContainingBlockSize(document);
        if (initial[0] != now[0] or initial[1] != now[1]) {
            try skipWithException(transition, "InvalidStateError", "The snapshot containing block changed size.");
            return;
        }
    }
    // 6. "Update pseudo-element styles for transition."
    if (!try updatePseudoElementStyles(transition, document)) {
        try skipWithException(transition, "InvalidStateError", "A captured element is not rendered.");
        return;
    }
    // (The next frame comes with what makes one: an animation that runs, or a change of the document, which is watched while this is shown: `isShown`. One whose animations are paused costs nothing.)
}

/// Whether an animation of `document`'s document timeline targets one of
/// the document element's view transition pseudo-elements and is paused or
/// running (§7.8 step 3; the pending animation event queue is the
/// animations module's, and an animation it holds an event for is running
/// or just finished there).
fn hasActiveAnimations(document: *runtime.Instance) bool {
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return false;
    const registry = animations.registry.of(document.ctx) orelse return false;
    for (registry.animations.items) |link| {
        const instance = link.get() orelse continue;
        const animation = animations.hooks.animationOf(instance) orelse continue;
        const effect = animation.effectModel() orelse continue;
        const target = effect.targetElement() orelse continue;
        if (target != root) continue;
        const pseudo = effect.pseudo orelse continue;
        // An effect's pseudo-element is written with its "::" (CSS
        // Animations' and KeyframeEffect's alike).
        if (!std.mem.startsWith(u8, std.mem.trimStart(u8, pseudo, ":"), "view-transition")) continue;
        switch (animation.playState()) {
            .paused, .running => return true,
            else => {},
        }
    }
    return false;
}

/// The layout of `document` hears that the pseudo-elements of a transition have come, or have gone: they are the last in the document element.
fn treeMoved(document: *runtime.Instance) void {
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return;
    @import("layout_source.zig").changed(root, .tree);
}

/// §7.10 "clear view transition".
fn clear(transition: *Transition, document: *runtime.Instance) void {
    const state = stateOf(document) orelse return;
    // 1-2. "Set document's active view transition to null."
    if (state.active) |link| if (link.get() == transition.owner or link.get() == null) {
        setActive(document, state, null);
        stateMoved(document);
    };
    // 3. Each named element's new element's "captured in a view
    // transition" (painting only); its edge goes.
    // 4. "Set document's show view transition tree to false."
    state.show_tree = false;
    treeMoved(document);
    // 5. Remove the transition's rules from the dynamic sheet: it holds
    // this transition's only.
    style_engine.setViewTransitionSheet(document, null) catch {};
    transition.clearNamed();
}

// ============================================================================
// §3.2 the view transition pseudo-element tree
// ============================================================================

/// The transition whose pseudo-element tree `document` shows: its active
/// view transition, once §7.7 "setup transition pseudo-elements" ran (the
/// "show view transition tree" flag; the phase is animating then) and until
/// §7.10 "clear view transition".
fn shownTransition(document: *runtime.Instance) ?*Transition {
    const state = stateOf(document) orelse return null;
    if (!state.show_tree) return null;
    const instance = activeOf(document) orelse return null;
    const transition = transitionOf(instance) orelse return null;
    if (transition.phase != .animating) return null;
    return transition;
}

// ----------------------------------------------------------------------------
// What the layout and the painter ask (GitHub #2506)
// ----------------------------------------------------------------------------

/// The transition that `document` shows, or null where the tree does not show. Each change of what it answers comes with a new dynamic style sheet (style_engine.setViewTransitionSheet), which has every
/// style of the document made again: nobody is told apart from that.
pub fn shown(document: *runtime.Instance) ?Shown {
    return .{ .transition = shownTransition(document) orelse return null, .state = stateOf(document).? };
}

pub const Shown = struct {
    transition: *const Transition,
    state: *DocumentState,

    /// A number that this tree has, and not the one before it.
    pub fn serial(self: Shown) u8 {
        return self.state.trees;
    }

    /// The captured elements, in the order of their groups in the tree: the last one is painted above the others. BORROWED until script runs.
    pub fn captured(self: Shown) []const Captured {
        return self.transition.named.items;
    }

    /// Whether the layout is to be told now that the styles of all boxes may be others: it has not been since it read them.
    pub fn tellsStyles(self: Shown) bool {
        defer self.state.styles_told = true;
        return !self.state.styles_told;
    }

    /// The layout reads them from here on.
    pub fn read(self: Shown) void {
        self.state.styles_told = false;
    }

    /// Which of the captured elements, and which part of it, the pseudo-element is that is called `name` (without "::"); null for any other.
    pub fn placeOf(self: Shown, name: []const u8) ?struct { usize, Part } {
        const named = splitNamed(name) orelse return null;
        for (self.captured(), 0..) |*one, index| if (std.mem.eql(u8, one.name, named.argument)) return if (one.has(named.part)) .{ index, named.part } else null;
        return null;
    }

    /// The size of the snapshot containing block, which `::view-transition` fills: the window, its scroll bars in it, and it does not change as long as the transition goes on.
    pub fn size(self: Shown) [2]f64 {
        return self.transition.initial_size orelse .{ 0, 0 };
    }
};

/// The elements of `document` that are "captured in a view transition" now: what there is of one is painted into its picture, and not where it stands, nor hit there. So it is for the new elements of a
/// transition that shows, and, while the pictures of the old state are taken, for each that one is taken of. Null where there is neither.
pub fn capturedIn(document: *runtime.Instance) ?CapturedElements {
    const transition = transitionOf(activeOf(document) orelse return null) orelse return null;
    const tree = shownTransition(document);
    if (tree == null and transition.capturing.len == 0) return null;
    return .{ .capturing = transition.capturing, .shown = if (tree) |its| its.named.items else &.{} };
}

pub fn isCaptured(document: *runtime.Instance, element: *runtime.Instance) bool {
    var all = capturedIn(document) orelse return false;
    while (all.next()) |one| if (one == element) return true;
    return false;
}

pub const CapturedElements = struct {
    capturing: []const Named,
    shown: []const Captured,

    pub fn next(self: *CapturedElements) ?*runtime.Instance {
        if (self.capturing.len != 0) {
            defer self.capturing = self.capturing[1..];
            return self.capturing[0].element;
        }
        while (self.shown.len != 0) {
            defer self.shown = self.shown[1..];
            if (self.shown[0].newElement()) |element| return element;
        }
        return null;
    }
};

/// The parts of the tree for one captured element (§3.2), from the outside in.
pub const Part = enum(u3) {
    group,
    image_pair,
    old,
    new,
    /// What the groups are in that are in this one's.
    group_children,

    /// The pseudo-element's name without its "::": `view-transition-group(`, the name, `)`. Who asks for its style (style_engine.computedStyle of the document element) says it so. OWNED by the caller.
    pub fn pseudoElement(self: Part, allocator: Allocator, name: []const u8) Allocator.Error![]u8 {
        return std.fmt.allocPrint(allocator, "{s}{s})", .{ self.prefix(), name });
    }

    pub fn prefix(self: Part) []const u8 {
        return switch (self) {
            .group => "view-transition-group(",
            .image_pair => "view-transition-image-pair(",
            .old => "view-transition-old(",
            .new => "view-transition-new(",
            .group_children => "view-transition-group-children(",
        };
    }
};

/// A bare pseudo-element name ("view-transition-group(x)") as its kind and
/// its argument; null for any other name.
fn splitNamed(name: []const u8) ?struct { part: Part, argument: []const u8 } {
    for (std.enums.values(Part)) |part| {
        const prefix = part.prefix();
        if (!std.ascii.startsWithIgnoreCase(name, prefix)) continue;
        if (name.len <= prefix.len or name[name.len - 1] != ')') return null;
        return .{ .part = part, .argument = name[prefix.len .. name.len - 1] };
    }
    return null;
}

/// §3.2: whether `element` originates, right now, the view transition
/// pseudo-element whose bare name is `name` - "view-transition", or a named
/// one whose argument is a captured name: `element` is its document's
/// document element and the document shows the tree of a transition that
/// generated it (§7.7: a group and an image pair for each named element, an
/// old image where the old state was captured, a new image where there is a
/// new element). False for any other name, and for an argument with a class
/// list or the universal selector, which select pseudo-elements but name
/// none.
pub fn originatesPseudoElement(element: *runtime.Instance, name: []const u8) bool {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return false;
    if (root != element) return false;
    const transition = shownTransition(document) orelse return false;
    if (std.ascii.eqlIgnoreCase(name, "view-transition")) return true;
    const named = splitNamed(name) orelse return false;
    const captured = transition.find(named.argument) orelse return false;
    return captured.has(named.part);
}

/// The pseudo-element of `element` that the one with the bare name `name` is in (§3.2); null for ::view-transition, which is in the document element, and for any other pseudo-element.
pub fn around(element: *runtime.Instance, name: []const u8) ?Around {
    const named = splitNamed(name) orelse return null;
    if (named.part != .group) return aroundIn(null, named.part, named.argument);
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return aroundIn(null, named.part, named.argument);
    return aroundIn(shownTransition(document), named.part, named.argument);
}

fn aroundIn(tree: ?*const Transition, part: Part, argument: []const u8) Around {
    return switch (part) {
        .group => {
            const transition = tree orelse return .{ .part = null, .argument = argument };
            const captured = transition.find(argument) orelse return .{ .part = null, .argument = argument };
            return if (captured.group) |at| .{ .part = .group_children, .argument = transition.named.items[at].name } else .{ .part = null, .argument = argument };
        },
        .image_pair, .group_children => .{ .part = .group, .argument = argument },
        .old, .new => .{ .part = .image_pair, .argument = argument },
    };
}

pub const Around = struct {
    /// Null for ::view-transition itself.
    part: ?Part,
    argument: []const u8,

    /// Its bare name. OWNED by the caller.
    pub fn allocName(self: Around, allocator: Allocator) Allocator.Error![]u8 {
        return if (self.part) |part| part.pseudoElement(allocator, self.argument) else allocator.dupe(u8, "view-transition");
    }
};

/// Whether `name` (bare) is a view transition pseudo-element's.
pub fn isViewTransitionPseudoElement(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "view-transition") or splitNamed(name) != null;
}

/// Append to `names` the bare names of the view transition pseudo-elements
/// `document` shows, in tree order: ::view-transition, then for each named
/// element its group, image pair, old and new image. Each is allocated with
/// `allocator` and owned by the list; one already there is not added again.
/// Nothing when no tree is shown.
pub fn appendPseudoElementNames(document: *runtime.Instance, allocator: Allocator, names: *std.ArrayList([]u8)) Allocator.Error!void {
    const transition = shownTransition(document) orelse return;
    try appendOwned(allocator, names, try allocator.dupe(u8, "view-transition"));
    try appendGroups(transition, null, allocator, names);
}

/// Those that are in the `::view-transition-group-children()` of the captured element at `group`, or in `::view-transition`. (No deeper than the page's elements are.)
fn appendGroups(transition: *const Transition, group: ?usize, allocator: Allocator, names: *std.ArrayList([]u8)) Allocator.Error!void {
    for (transition.named.items, 0..) |*captured, i| if (captured.group == group) {
        for (std.enums.values(Part)) |part| if (captured.has(part)) try appendOwned(allocator, names, try part.pseudoElement(allocator, captured.name));
        if (captured.has_children) try appendGroups(transition, i, allocator, names);
    };
}

/// Append `name` (OWNED) to `names`, or free it when it is there already.
fn appendOwned(allocator: Allocator, names: *std.ArrayList([]u8), name: []u8) Allocator.Error!void {
    for (names.items) |n| if (std.mem.eql(u8, n, name)) {
        allocator.free(name);
        return;
    };
    names.append(allocator, name) catch |err| {
        allocator.free(name);
        return err;
    };
}

/// §3.2's tree, by name: whether the view transition pseudo-element
/// `descendant` of `element` (a bare name) is a descendant of `ancestor`.
/// Whether either exists is the caller's question.
pub fn isPseudoElementDescendant(element: *runtime.Instance, ancestor: []const u8, descendant: []const u8) bool {
    if (splitNamed(descendant) == null) return false;
    const document = interfaces.Node.get_ownerDocument(element) catch null;
    return isUnder(if (document) |own| shownTransition(own) else null, ancestor, descendant);
}

fn isUnder(tree: ?*const Transition, ancestor: []const u8, descendant: []const u8) bool {
    const below = splitNamed(descendant) orelse return false;
    if (std.ascii.eqlIgnoreCase(ancestor, "view-transition")) return true;
    const above = splitNamed(ancestor) orelse return false;
    var at = aroundIn(tree, below.part, below.argument);
    while (at.part) |part| : (at = aroundIn(tree, part, at.argument)) if (part == above.part and std.mem.eql(u8, at.argument, above.argument)) return true;
    return false;
}

test "view transition pseudo-element tree: descendants by name" {
    try std.testing.expect(isUnder(null, "view-transition", "view-transition-group(a)"));
    try std.testing.expect(isUnder(null, "view-transition", "view-transition-new(a)"));
    try std.testing.expect(isUnder(null, "view-transition-group(a)", "view-transition-image-pair(a)"));
    try std.testing.expect(isUnder(null, "view-transition-group(a)", "view-transition-old(a)"));
    try std.testing.expect(isUnder(null, "view-transition-image-pair(a)", "view-transition-new(a)"));
    try std.testing.expect(!isUnder(null, "view-transition-group(a)", "view-transition-group(a)"));
    try std.testing.expect(!isUnder(null, "view-transition-group(a)", "view-transition-image-pair(b)"));
    try std.testing.expect(!isUnder(null, "view-transition-image-pair(a)", "view-transition-group(a)"));
    try std.testing.expect(!isUnder(null, "view-transition-new(a)", "view-transition-old(a)"));
    try std.testing.expect(!isUnder(null, "view-transition-group(a)", "before"));
    try std.testing.expect(!isUnder(null, "before", "view-transition-group(a)"));
    try std.testing.expect(!isUnder(null, "view-transition-group(a)", "view-transition"));
    try std.testing.expect(isViewTransitionPseudoElement("view-transition-old(x)"));
    try std.testing.expect(!isViewTransitionPseudoElement("before"));
}

/// Level 2 §10.4 (the view_transition_classes style hook): whether
/// `originating` - the document element - has an active view transition
/// that captured `name` with every one of `classes`.
pub fn viewTransitionClasses(originating: *runtime.Instance, name: []const u8, classes: []const []const u8) bool {
    const document = (interfaces.Node.get_ownerDocument(originating) catch null) orelse return false;
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return false;
    if (root != originating) return false;
    const instance = activeOf(document) orelse return false;
    const transition = transitionOf(instance) orelse return false;
    if (transition.phase != .animating) return false;
    return transition.hasClasses(name, classes);
}

/// §3.1 (the view_transition_only_child style hook): whether the view
/// transition pseudo-element `pseudo` ("view-transition-new(name)") of the
/// tree `originating` - the document element - shows has no sibling, which
/// is when :only-child matches it. The groups are the root's children or
/// another's group-children's; an image pair is its group's one child where
/// that has no group-children; an old image has a sibling when the
/// pair holds a new one, and the other way round. False when no tree is
/// shown, or it holds no such pseudo-element.
pub fn viewTransitionOnlyChild(originating: *runtime.Instance, pseudo: []const u8) bool {
    const document = (interfaces.Node.get_ownerDocument(originating) catch null) orelse return false;
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return false;
    if (root != originating) return false;
    const transition = shownTransition(document) orelse return false;
    const named = splitNamed(pseudo) orelse return false;
    const captured = transition.find(named.argument) orelse return false;
    return switch (named.part) {
        .group => for (transition.named.items) |*other| {
            if (other != captured and other.group == captured.group) break false;
        } else true,
        .image_pair => !captured.has_children,
        .group_children => false,
        .old => captured.has_old_image and captured.new_element == null,
        .new => captured.new_element != null and !captured.has_old_image,
    };
}
