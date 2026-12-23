//! Event Timing's processing model (w3c/event-timing, specs/w3c/
//! event-timing.md §3; lane bindfix2 batch 2, [ruling bindfix2-3],
//! [ruling bindfix2-5]): what DOM dispatch, HTML's update the rendering and
//! the Performance Timeline do for it, and each Window's state.
//!
//! - DOM dispatch, right after step 1 (§3.1): compute interactionId (§3.6)
//!   and initialize event timing (§3.7) - `beginDispatch`; right before it
//!   returns, finalize event timing (§3.8) - `endDispatch`.
//! - Update the rendering, right after mark paint timing (§3.2): dispatch
//!   pending Event Timing entries (§3.9) - `dispatchPendingEntries`.
//!
//! A Window's state (§3.2's associated concepts) is its Performance's
//! timeline's (`performance_timeline.Timeline.event_timing`): one per
//! global, which the Performance of a Window keeps. While a Window has work
//! pending, its Performance is on its Browser's `.event_timings` list
//! (dom.browser_object_lists), which the rendering step walks: a document
//! with none makes no Performance.
//!
//! What §3.7 and §3.8 put in a PerformanceEventTiming is kept as it is
//! (`Entry`) until §3.9 queues one, which is when script can first see it:
//! then the object is made (`queue`), through
//! `performance_timeline.EventTimings`, which PerformanceEventTiming
//! installs. Most never are: an event whose page is painted within 16 ms is
//! counted and let go. Each had an object, a wrapper and an edge from its
//! Window's Performance, which kept it until the next rendering update
//! (GitHub #947). WebKit keeps a PerformanceEventTimingCandidate the same way
//! (page/LocalDOMWindow.cpp initializeEventTiming, WebKit main 2026-12-23);
//! Blink and Gecko make the object at each event, which costs either one
//! allocation of its own heap.
//!
//! lint-impls: hook for PerformanceEventTiming, EventCounts

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const performance_timeline = @import("performance_timeline.zig");
const browser_object_lists = @import("browser_object_lists.zig");
const update_the_rendering = @import("update_the_rendering.zig");
const document_activity = @import("document_activity.zig");
const element_data = @import("element_data.zig");
const instance_bridge = @import("instance_bridge.zig");
const WeakNode = @import("refcount.zig").WeakRef(@import("node_base.zig").NodeBase);

const Instance = runtime.Instance;
const log = std.log.scoped(.event_timing);

/// §1.4 step 2: the event types considered for Event Timing, which are also
/// eventCounts' keys (§3.2: "a map containing 0s for all event types that
/// the user agent supports from the list"), in the spec's order.
pub const supported_types = [_][]const u8{
    "auxclick",          "click",             "contextmenu",        "dblclick",
    "mousedown",         "mouseenter",        "mouseleave",         "mouseout",
    "mouseover",         "mouseup",           "pointerover",        "pointerenter",
    "pointerdown",       "pointerup",         "pointercancel",      "pointerout",
    "pointerleave",      "gotpointercapture", "lostpointercapture", "touchstart",
    "touchend",          "touchcancel",       "keydown",            "keypress",
    "keyup",             "beforeinput",       "input",              "compositionstart",
    "compositionupdate", "compositionend",    "dragstart",          "dragend",
    "dragenter",         "dragleave",         "dragover",           "drop",
};

/// `supported_types`' indices by name, bucketed by length: a type of
/// another length - most of what the user agent fires (load, message,
/// progress) - is turned away by its length alone, or by a compare or two.
const type_indices = std.StaticStringMap(usize).initComptime(blk: {
    var kvs: [supported_types.len]struct { []const u8, usize } = undefined;
    for (supported_types, 0..) |name, i| kvs[i] = .{ name, i };
    break :blk kvs;
});

/// The index of `name` in `supported_types`, or null.
pub fn typeIndex(name: []const u8) ?usize {
    return type_indices.get(name);
}

/// §3.5 step 1 and §3.8 step 9.4.2.1: "a small number chosen by the user
/// agent" - a constant, as Chrome's (kInteractionIdIncrement in
/// third_party/blink/renderer/core/timing/responsiveness_metrics.cc, 7;
/// read, not copied). Never a value shared between Windows: each Window's
/// user interaction value starts at its own random point.
const user_interaction_value_increment = 7;

/// A PerformanceEventTiming's Event Timing fields (§2.1), which its impl
/// keeps.
pub const Record = struct {
    processing_start: f64,
    processing_end: f64 = 0,
    cancelable: bool,
    interaction_id: u64,
    /// The duration (PerformanceEntry's, at 8 ms granularity), 0 until
    /// "set event timing entry duration" sets it.
    duration: f64 = 0,
};

/// What the processing model knows of one event: a PerformanceEventTiming
/// that no script has seen, whose object is made if it is queued (`queue`).
pub const Entry = struct {
    /// Its name: `supported_types[type_index]`.
    type_index: usize,
    start_time: f64,
    record: Record,
    /// eventTarget (§3.8 step 6), weak, as the object's is.
    target: ?WeakNode = null,
    /// targetSelector (§3.8 step 7), OWNED by the timeline's allocator.
    selector: []const u8 = &.{},

    /// §3.8 steps 5-7. "Assert: target is a Node" - every considered type
    /// targets one. One that does not (a script's dispatch cannot reach
    /// here: untrusted) has no eventTarget and no selector.
    fn setTarget(self: *Entry, allocator: std.mem.Allocator, target: *Instance) void {
        const base = instance_bridge.getNodeBase(@ptrCast(target)) orelse return;
        self.target = .of(base);
        self.selector = generateSelector(allocator, target) catch "";
    }

    fn deinit(self: *Entry, allocator: std.mem.Allocator) void {
        if (self.selector.len > 0) allocator.free(self.selector);
        self.selector = &.{};
    }
};

/// A Window's Event Timing state (§3.2).
pub const WindowState = struct {
    /// entries to be queued.
    entries_to_be_queued: std.ArrayListUnmanaged(Entry) = .empty,
    /// has dispatched input event.
    has_dispatched_input_event: bool = false,
    /// user interaction value: a random integer between 100 and 10000 at
    /// first.
    user_interaction_value: u64,
    /// pending key downs: keyCode -> entry.
    pending_key_downs: std.AutoArrayHashMapUnmanaged(u32, Entry) = .empty,
    /// pointer interaction value map: pointerId -> interaction value.
    pointer_interaction_value_map: std.AutoArrayHashMapUnmanaged(i32, u64) = .empty,
    /// pending pointer downs: pointerId -> entry.
    pending_pointer_downs: std.AutoArrayHashMapUnmanaged(i32, Entry) = .empty,
    /// is contextmenu triggered.
    is_contextmenu_triggered: bool = false,
    /// eventCounts: one count per `supported_types` entry, 0 at first.
    event_counts: [supported_types.len]u64 = @splat(0),
    /// The EventCounts object `performance.eventCounts` returns, once made
    /// ([SameObject]): kept by a traced edge of the Performance; mirrors
    /// `event_counts`.
    event_counts_object: ?*Instance = null,
    /// interactionCount.
    interaction_count: u64 = 0,
    /// Whether the Performance is on its Browser's `.event_timings` list.
    listed: bool = false,

    pub fn init(random: std.Random) WindowState {
        return .{ .user_interaction_value = random.intRangeAtMost(u64, 100, 10000) };
    }

    pub fn deinit(self: *WindowState, allocator: std.mem.Allocator) void {
        for (self.entries_to_be_queued.items) |*entry| entry.deinit(allocator);
        for (self.pending_key_downs.values()) |*entry| entry.deinit(allocator);
        for (self.pending_pointer_downs.values()) |*entry| entry.deinit(allocator);
        self.entries_to_be_queued.deinit(allocator);
        self.pending_key_downs.deinit(allocator);
        self.pointer_interaction_value_map.deinit(allocator);
        self.pending_pointer_downs.deinit(allocator);
    }

    /// Whether "dispatch pending Event Timing entries" has anything to do:
    /// entries to be queued, or a pending down whose duration is unset.
    fn hasWork(self: *const WindowState) bool {
        if (self.entries_to_be_queued.items.len > 0) return true;
        for (self.pending_pointer_downs.values()) |entry| if (entry.record.duration == 0) return true;
        for (self.pending_key_downs.values()) |entry| if (entry.record.duration == 0) return true;
        return false;
    }
};

/// §3.5 "increase interaction count" on `state`'s Window.
fn increaseInteractionCount(state: *WindowState) void {
    // 1. Increase the user interaction value by a small number.
    state.user_interaction_value += user_interaction_value_increment;
    // 2-3. interactionCount + 1.
    state.interaction_count += 1;
}

/// What a dispatch keeps of its event's timing from its start to its end.
pub const Started = struct {
    type_index: usize,
    processing_start: f64,
    interaction_id: u64,
};

// ============================================================================
// DOM dispatch (§3.1)
// ============================================================================

/// DOM dispatch, right after step 1: "Let interactionId be the result of
/// computing interactionId given event" and "Let timingEntry be the result
/// of initializing event timing given event, the current high resolution
/// time, and interactionId" (§3.7), whose other steps read of the event what
/// no listener can change: they are `endDispatch`'s. `trusted` is the
/// event's isTrusted. Null when the event is not considered.
pub inline fn beginDispatch(event: *Instance, trusted: bool, event_type: []const u8) ?Started {
    // §1.4 step 1 and §3.6 step 1: an untrusted event is neither considered
    // nor part of an interaction - the one branch every script dispatch
    // pays.
    if (!trusted) return null;
    return beginTrustedDispatch(event, event_type);
}

fn beginTrustedDispatch(event: *Instance, event_type: []const u8) ?Started {
    // §1.4 step 2: considered only for a listed type. §3.6's types are all
    // listed, so an event of any other type has interactionId 0 and no
    // entry: nothing below runs for it.
    const type_index = typeIndex(event_type) orelse return null;
    // §3.6 step 4: the event's relevant global object - a Window's alone
    // (PerformanceEventTiming and its state are [Exposed=Window]).
    const realm = event.ctx;
    if (!realm.isWindow()) return null;
    const timeline = performance_timeline.timelineOf(realm) orelse return null;
    // "Let interactionId be the result of computing interactionId given
    // event."
    const interaction_id = computeInteractionId(timeline, event, event_type);
    // The current high resolution time.
    const processing_start = performance_timeline.now(realm) orelse return null;
    return .{ .type_index = type_index, .processing_start = processing_start, .interaction_id = interaction_id };
}

/// DOM dispatch, right before it returns: "Finalize event timing passing
/// timingEntry, event, target, and the current high resolution time".
pub inline fn endDispatch(timing: ?Started, event: *Instance, target: *Instance) void {
    finalizeEventTiming(timing orelse return, event, target);
}

// ============================================================================
// §3.6 Computing interactionId
// ============================================================================

fn pointerIdOf(event: *Instance) i32 {
    if (event.stateAs(interfaces.PointerEvent.State) == null) return 0;
    return interfaces.PointerEvent.get_pointerId(event) catch 0;
}

fn computeInteractionId(timeline: *performance_timeline.Timeline, event: *Instance, event_type: []const u8) u64 {
    // 1. Not trusted: 0 (the caller's check).
    // 2-3. type: one of keyup, compositionstart, input, pointercancel,
    // pointerup, click or contextmenu; else 0.
    const Kind = enum { keyup, compositionstart, input, pointercancel, pointerup, click, contextmenu };
    const kind = std.meta.stringToEnum(Kind, event_type) orelse return 0;
    // 4-7. The Window's pending key downs, pointer interaction value map
    // and pending pointer downs.
    const state = &timeline.event_timing;
    const allocator = timeline.allocator;
    switch (kind) {
        // 8.
        .keyup => {
            // 8.1. isComposing: 0.
            if (interfaces.KeyboardEvent.get_isComposing(event) catch false) return 0;
            // 8.2-8.4. The pending keydown of its keyCode, or 0.
            const code = interfaces.KeyboardEvent.get_keyCode(event) catch return 0;
            // 8.9. It is removed from the pending key downs.
            var entry = (state.pending_key_downs.fetchSwapRemove(code) orelse return 0).value;
            // 8.5. Increase interaction count.
            increaseInteractionCount(state);
            // 8.6-8.7. The keydown's interactionId is the user interaction
            // value.
            const interaction_id = state.user_interaction_value;
            entry.record.interaction_id = interaction_id;
            // 8.8. Add entry to the entries to be queued.
            appendToBeQueued(timeline, entry);
            // 8.10.
            return interaction_id;
        },
        // 9.
        .compositionstart => {
            // 9.1. Every pending keydown to the entries to be queued.
            for (state.pending_key_downs.values()) |entry| appendToBeQueued(timeline, entry);
            // 9.2. Clear the pending key downs. 9.3. 0.
            state.pending_key_downs.clearRetainingCapacity();
            return 0;
        },
        // 10.
        .input => {
            // 10.1. Not an InputEvent: 0.
            if (event.stateAs(interfaces.InputEvent.State) == null) return 0;
            // 10.2. Not composing: 0.
            if (!(interfaces.InputEvent.get_isComposing(event) catch false)) return 0;
            // 10.3-10.4.
            increaseInteractionCount(state);
            return state.user_interaction_value;
        },
        // 11. pointercancel, pointerup, click or contextmenu.
        .pointercancel, .pointerup, .click, .contextmenu => {
            // 11.1.
            const pointer_id = pointerIdOf(event);
            // 11.2. click: the pointer's interaction value, removed, or 0.
            if (kind == .click) {
                const value = state.pointer_interaction_value_map.get(pointer_id) orelse return 0;
                _ = state.pointer_interaction_value_map.swapRemove(pointer_id);
                return value;
            }
            // 11.4. No pending pointerdown for the pointer. (11.9: it is
            // removed from the pending pointer downs.)
            var pointer_down_entry = if (state.pending_pointer_downs.fetchSwapRemove(pointer_id)) |removed| removed.value else {
                // 11.4.1.
                if (kind == .contextmenu) return state.user_interaction_value;
                // 11.4.2.
                if (kind == .pointerup and state.is_contextmenu_triggered) {
                    state.is_contextmenu_triggered = false;
                    return state.user_interaction_value;
                }
                // 11.4.3.
                return 0;
            };
            // 11.7. pointerup or contextmenu: a new interaction, which the
            // pointerdown's entry takes too.
            if (kind == .pointerup or kind == .contextmenu) {
                increaseInteractionCount(state);
                state.pointer_interaction_value_map.put(allocator, pointer_id, state.user_interaction_value) catch {};
                pointer_down_entry.record.interaction_id = state.user_interaction_value;
            }
            // 11.8. Append pointerDownEntry to the entries to be queued.
            appendToBeQueued(timeline, pointer_down_entry);
            // 11.10.
            if (kind == .contextmenu) state.is_contextmenu_triggered = true;
            // 11.11.
            if (kind == .pointercancel) return 0;
            // 11.12.
            return state.pointer_interaction_value_map.get(pointer_id) orelse state.user_interaction_value;
        },
    }
}

// ============================================================================
// §3.8 Finalize event timing
// ============================================================================

/// §3.8, with the steps of §3.7 that read the event (`beginDispatch`).
fn finalizeEventTiming(timing: Started, event: *Instance, target: *Instance) void {
    // 2-3. The target's relevant global must be a Window. (The event is of
    // its realm: the user agent fires it there.)
    const realm = target.ctx;
    const timeline = (if (realm.isWindow()) performance_timeline.timelineOf(realm) else null) orelse return;
    const state = &timeline.event_timing;
    var entry: Entry = .{
        .type_index = timing.type_index,
        // §3.7 steps 4 and 6-8: startTime the event's timeStamp, cancelable
        // and interactionId.
        .start_time = interfaces.Event.get_timeStamp(event) catch timing.processing_start,
        .record = .{
            .processing_start = timing.processing_start,
            // 4. processingEnd.
            .processing_end = performance_timeline.now(realm) orelse timing.processing_start,
            .cancelable = interfaces.Event.get_cancelable(event) catch false,
            .interaction_id = timing.interaction_id,
        },
    };
    entry.setTarget(timeline.allocator, target);
    const event_type = supported_types[timing.type_index];
    if (std.mem.eql(u8, event_type, "pointerdown")) {
        // 8.1-8.2.
        const pointer_id = pointerIdOf(event);
        // 8.3. A previous pending pointerdown of the pointer is queued.
        if (state.pending_pointer_downs.fetchSwapRemove(pointer_id)) |previous| appendToBeQueued(timeline, previous.value);
        // 8.4.
        state.pending_pointer_downs.put(timeline.allocator, pointer_id, entry) catch return entry.deinit(timeline.allocator);
        // 8.5.
        state.is_contextmenu_triggered = false;
    } else if (std.mem.eql(u8, event_type, "keydown") and !(interfaces.KeyboardEvent.get_isComposing(event) catch false)) {
        // 9.2-9.3. (9.1. Composing: queued now, below.)
        const code = interfaces.KeyboardEvent.get_keyCode(event) catch 0;
        // 9.4. A previous pending keydown of the code.
        if (state.pending_key_downs.fetchSwapRemove(code)) |kv| {
            var previous = kv.value;
            // 9.4.2. Not 229 (an IME's): a new interaction for it.
            if (code != 229) {
                state.user_interaction_value += user_interaction_value_increment;
                previous.record.interaction_id = state.user_interaction_value;
            }
            // 9.4.3.
            appendToBeQueued(timeline, previous);
        }
        // 9.5.
        state.pending_key_downs.put(timeline.allocator, code, entry) catch return entry.deinit(timeline.allocator);
    } else {
        // 9.1, 10.1.
        appendToBeQueued(timeline, entry);
    }
    noteWork(timeline);
}

/// An event named `event_type`, a plain Event with no interaction, is fired
/// at `target` and nobody hears it, so none was made (dom.fire_event `fire`):
/// it is considered as one whose dispatch took no time.
pub fn considerUnheard(target: *Instance, event_type: []const u8) void {
    const type_index = typeIndex(event_type) orelse return;
    const realm = target.ctx;
    if (!realm.isWindow()) return;
    const timeline = performance_timeline.timelineOf(realm) orelse return;
    const time = performance_timeline.now(realm) orelse return;
    var entry: Entry = .{ .type_index = type_index, .start_time = time, .record = .{ .processing_start = time, .processing_end = time, .cancelable = false, .interaction_id = 0 } };
    entry.setTarget(timeline.allocator, target);
    appendToBeQueued(timeline, entry);
    noteWork(timeline);
}

/// Append `entry`, OWNED, to the entries to be queued. One with no room is
/// let go.
fn appendToBeQueued(timeline: *performance_timeline.Timeline, entry: Entry) void {
    timeline.event_timing.entries_to_be_queued.append(timeline.allocator, entry) catch {
        var dropped = entry;
        dropped.deinit(timeline.allocator);
    };
}

/// The Window has work for "dispatch pending Event Timing entries": its
/// Performance joins its Browser's `.event_timings` list, and the Window's
/// document asks for an opportunity that dispatches the entries and does
/// nothing else ([ruling bindfix2-7] option B; update_the_rendering.
/// requestEventTimingDispatch has Chrome's presentation-feedback path this
/// stands for): browsers always have frames, Crane renders only on request,
/// and an input with no visible effect expects no rendering update (Long
/// Animation Frames §3.2.1 record task end time step 7). Queue 52 (frame
/// over-request) is related.
fn noteWork(timeline: *performance_timeline.Timeline) void {
    const state = &timeline.event_timing;
    if (!state.listed) {
        const list = browser_object_lists.of(timeline.owner, .event_timings) catch return;
        list.add(timeline.owner) catch return;
        state.listed = true;
    }
    const global = performance_timeline.globalOf(timeline.owner.ctx) orelse return;
    const document = interfaces.Window.get_document(global) catch return;
    update_the_rendering.requestEventTimingDispatch(document);
}

/// The Timeline ends: off its Browser's list.
pub fn timelineEnded(timeline: *performance_timeline.Timeline) void {
    if (!timeline.event_timing.listed) return;
    timeline.event_timing.listed = false;
    const list = browser_object_lists.existing(timeline.owner, .event_timings) orelse return;
    list.remove(timeline.owner);
}

// ============================================================================
// §3.10 Target Selectors
// ============================================================================

/// "generate a CSS selector" given `target` (a Node): its nodeName, with
/// `#id` or `[src=...]` for an Element that has one. OWNED by `allocator`.
fn generateSelector(allocator: std.mem.Allocator, target: *Instance) ![]const u8 {
    // 1.1.
    var node_name = try interfaces.Node.get_nodeName(target);
    defer node_name.deinit(target.ctx.allocator);
    // 1.2. An Element.
    if (element_data.of(target)) |element| {
        // 1.2.1. Its id attribute.
        if (element.findAttribute(null, "id")) |id| return std.mem.concat(allocator, u8, &.{ node_name.asSlice(), "#", id.value });
        // 1.2.2. Its src attribute.
        if (element.findAttribute(null, "src")) |src| return std.mem.concat(allocator, u8, &.{ node_name.asSlice(), "[src=", src.value, "]" });
    }
    // 1.3.
    return allocator.dupe(u8, node_name.asSlice());
}

// ============================================================================
// §3.9 Dispatch pending Event Timing entries
// ============================================================================

/// Update the rendering, right after mark paint timing, for `document`
/// (fully active): "dispatch pending Event Timing entries" for it - when its
/// Window's Performance has work (the Browser's `.event_timings` list).
pub fn dispatchPendingEntries(document: *Instance) void {
    const list = browser_object_lists.existing(document, .event_timings) orelse return;
    for (list.slice()) |performance| {
        if (performance.ctx != document.ctx) continue;
        const timeline = performance_timeline.timelineOfPerformanceFor(performance) orelse return;
        dispatchPendingFor(timeline) catch |err| log.warn("dispatching pending event timing entries failed: {s}", .{@errorName(err)});
        return;
    }
}

fn dispatchPendingFor(timeline: *performance_timeline.Timeline) !void {
    const state = &timeline.event_timing;
    const realm = timeline.owner.ctx;
    // 1. window: the document's relevant global (the timeline's).
    // 2. renderingTimestamp: the current high resolution time.
    const rendering_timestamp = performance_timeline.now(realm) orelse return;
    // 3. For each timingEntry of the entries to be queued - taken, so that
    // what queueing runs (an observer task is queued, never run here) sees
    // an empty list.
    var taken = state.entries_to_be_queued;
    state.entries_to_be_queued = .empty;
    defer {
        for (taken.items) |*entry| entry.deinit(timeline.allocator);
        taken.deinit(timeline.allocator);
    }
    for (taken.items) |*timing_entry| {
        // 3.1.
        setDuration(timing_entry, rendering_timestamp);
        countWhenQueued(state, timing_entry);
        firstInput(timeline, timing_entry);
        // 3.2. 16 ms or more: queued.
        if (timing_entry.record.duration >= 16) queue(timeline, timing_entry, .event) catch |err| log.warn("an event's timing entry was not made: {s}", .{@errorName(err)});
    }
    // 4. Empty the entries to be queued (taken above).
    // 5. Each pending pointerdown's duration.
    for (state.pending_pointer_downs.values()) |*entry| setDuration(entry, rendering_timestamp);
    // 6. Each pending keydown's duration.
    for (state.pending_key_downs.values()) |*entry| setDuration(entry, rendering_timestamp);
    // Nothing left to dispatch: off the Browser's list until new work.
    if (!state.hasWork()) timelineEnded(timeline);
}

/// "Queue the PerformanceEntry" that `entry` is, as one of `entry_type`: its
/// object is made (§3.7 step 2: of the event's relevant realm), and kept from
/// here by the timeline's buffer or an observer's.
fn queue(timeline: *performance_timeline.Timeline, entry: *const Entry, entry_type: performance_timeline.EntryType) !void {
    const made = try performance_timeline.createEventTiming(timeline.owner.ctx, supported_types[entry.type_index], entry_type, entry);
    // The Performance keeps it while it is queued, and after that when its
    // buffer took it: the buffer's edge is that same edge.
    performance_timeline.holdEntry(timeline.owner, made) catch |err| {
        made.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(made));
        return err;
    };
    const buffered = performance_timeline.queueEntryBuffered(timeline, made) catch false;
    if (!buffered) performance_timeline.releaseEntry(timeline.owner, made);
}

/// "set event timing entry duration" steps 1-3 given `entry` and
/// `rendering_timestamp`: unless set, the duration from startTime to the
/// rendering timestamp, rounded to the nearest 8 ms ("with granularity of
/// 8ms or less"; WPT's verifyEvent reads it as rounded to the nearest 8 ms,
/// as Chrome rounds).
fn setDuration(entry: *Entry, rendering_timestamp: f64) void {
    // 1. Nonzero: set already.
    if (entry.record.duration != 0) return;
    // 2-3.
    entry.record.duration = @max(0, @round((rendering_timestamp - entry.start_time) / 8) * 8);
}

/// [ruling bindfix2-6] (the user, 2026-11-29: eventCounts timing) - "set
/// event timing entry duration" step 5, "update the event counts", as
/// Firefox and Safari do it: an entry is counted ONCE, here, when it is
/// dispatched from the entries to be queued - never a pointerdown or keydown
/// still pending, which counts only when its pointerup or keyup resolves it
/// (steps 5-6 set their durations only). Gecko: PerformanceMainThread::
/// DispatchPendingEventTimingEntries -> IncEventCount(entry->GetName())
/// (dom/performance/PerformanceMainThread.cpp:447, mozilla-firefox/firefox
/// main, 2026-11-29). WebKit: LocalDOMWindow::finalizeAndQueueEventTiming
/// Entries -> performance()->countEvent(candidateEntry.type)
/// (Source/WebCore/page/LocalDOMWindow.cpp:2987, WebKit main 7b383b2a637d).
/// Chrome counts at dispatch start instead (WindowPerformance::
/// EventTimingProcessingStart -> eventCounts()->Add(event_type),
/// third_party/blink/renderer/core/timing/window_performance.cc:666,
/// chromium main dd1400e7357), and the spec's step 5 counts in "set event
/// timing entry duration", which steps 5-6 also run for the pending downs.
/// Each read, not copied (golden rule 2: the browsers split; the user
/// followed the majority on the mechanism).
fn countWhenQueued(state: *WindowState, entry: *const Entry) void {
    // 5.1-5.3. eventCounts[name] + 1 (5.2: it contains name - every entry's
    // name is a supported type).
    const index = entry.type_index;
    state.event_counts[index] += 1;
    if (state.event_counts_object) |counts| performance_timeline.setEventCount(counts, supported_types[index], state.event_counts[index]);
}

/// "set event timing entry duration" step 6: the first entry with an
/// interaction becomes "first-input" - a copy, queued.
fn firstInput(timeline: *performance_timeline.Timeline, entry: *const Entry) void {
    const state = &timeline.event_timing;
    if (state.has_dispatched_input_event) return;
    if (entry.record.interaction_id == 0) return;
    // 6.1-6.3. A copy, entryType "first-input", queued. One there is no
    // memory for, or that the Performance could not keep (lane traceerr1), is
    // none.
    queue(timeline, entry, .@"first-input") catch return;
    // 6.4.
    state.has_dispatched_input_event = true;
}

// ============================================================================
// performance.eventCounts, performance.interactionCount (§2.3)
// ============================================================================

/// `timeline`'s Window's eventCounts as the [SameObject] EventCounts, made
/// on first use and kept from the Performance.
pub fn eventCountsOf(timeline: *performance_timeline.Timeline) !*Instance {
    const state = &timeline.event_timing;
    if (state.event_counts_object) |counts| return counts;
    const counts = try performance_timeline.createEventCounts(timeline.owner.ctx, &supported_types, &state.event_counts);
    // Kept only once the edge is drawn (lane traceerr1).
    performance_timeline.holdEntry(timeline.owner, counts) catch |err| {
        runtime.gc.releaseOwned(counts);
        return err;
    };
    state.event_counts_object = counts;
    return counts;
}

/// `timeline`'s Window's interactionCount.
pub fn interactionCountOf(timeline: *const performance_timeline.Timeline) u64 {
    return timeline.event_timing.interaction_count;
}

/// Paint Timing "exposed for paint timing" given `node` and null (§2.1's
/// target getter, step 1): connected, its relevant global's associated
/// document fully active, and its root that document.
pub fn exposedForPaintTiming(node: *Instance) bool {
    // 1.
    if (!(interfaces.Node.get_isConnected(node) catch false)) return false;
    // 2. document: the node's relevant global's associated document.
    const global = performance_timeline.globalOf(node.ctx) orelse return false;
    if (global.stateAs(interfaces.Window.State) == null) return false;
    const document = interfaces.Window.get_document(global) catch return false;
    // 3. Fully active.
    if (document_activity.activity(document, runtime.SlabAllocator.generationOf(document)) != .fully_active) return false;
    // 4. Its root is document.
    const root = interfaces.Node.call_getRootNode(node, .{ .was_passed = false, .value = undefined }) catch return false;
    return root == document;
}
