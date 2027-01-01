//! CSS Custom Highlight API 1 §2.3: the highlight registry - the ordered
//! map of names to custom highlights (`maplike<DOMString, Highlight>`) that
//! CSS.highlights answers.
//!
//! The map entries are dom.style.highlights.HighlightMap, which traces each
//! highlight from the registry; their maplike members (size, get, has, set,
//! delete, clear, forEach and the iterators) are the binding's (WebIDL
//! 3.7.11), which reaches them through the generated `maplikeEntries`.
//!
//! Spec: https://drafts.csswg.org/css-highlight-api-1/#registration (specs/w3c/css-highlight-api-1.md)

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const highlights = dom.style.highlights;
const page_text = @import("html").page_text;
const Seen = page_text.Seen;
const HighlightRegistry = interfaces.HighlightRegistry;

pub const State = HighlightRegistry.State;

pub const ImplError = error{InvalidStateError};

pub const InternalState = struct {
    map: highlights.HighlightMap,
};

fn internalOf(instance: *runtime.Instance) !*InternalState {
    const state = instance.stateAs(State) orelse return error.InvalidStateError;
    return state.own._internal orelse error.InvalidStateError;
}

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = args;
    const internal = try allocator.create(InternalState);
    internal.* = .{ .map = .init(instance, allocator) };
    instance.getState(StateType).own._internal = internal;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    const allocator = internal.map.allocator;
    internal.map.deinit();
    allocator.destroy(internal);
    state.own._internal = null;
}

/// highlightsFromPoint(x, y, options) (§6): which highlights the letter at the point has, or the picture there, and by which of their ranges.
///
/// The steps ask each range for its getClientRects(), which has the box of an element that is in the range as a whole: a highlight would be found beside the letters, and on those of a shadow tree
/// whose host is in the range, which has none of it. "The exact details are out of scope": what is found is what is painted, as in Chrome 159, Firefox 162 and Safari 27.3
/// (shadow-dom/HighlightRegistry-highlightsFromPoint.html).
pub fn call_highlightsFromPoint(instance: *runtime.Instance, x: f32, y: f32, options: webidl.Opt(dictionaries.HighlightsFromPointOptions)) anyerror!runtime.JSValue {
    const realm = engine.currentRealm() orelse instance.ctx;
    const internal = try internalOf(instance);
    // 2. "Let results be an empty sequence."
    var results: std.ArrayList(engine.Owned) = .empty;
    const allocator = instance.ctx.allocator;
    defer {
        for (results.items) |result| result.release();
        results.deinit(allocator);
    }
    if (seenFrom(instance, x, y, if (options.was_passed) options.value.shadowRoots orelse &.{} else &.{})) |seen| {
        // 3. "For each Highlight highlight in this HighlightRegistry", and 4. "by descending order of priority": of one priority the last one that was registered, which is painted over the others.
        const Found = struct { highlight: *runtime.Instance, priority: i32 };
        var found: std.ArrayList(Found) = .empty;
        defer found.deinit(allocator);
        var at: u64 = 0;
        const map = internal.map.view();
        while (map.after(at)) |entry| {
            at = entry.sequence;
            const highlight: *runtime.Instance = @ptrCast(@alignCast(entry.value));
            const one: Found = .{ .highlight = highlight, .priority = interfaces.Highlight.get_priority(highlight) catch 0 };
            var place: usize = 0;
            while (place < found.items.len and found.items[place].priority > one.priority) place += 1;
            try found.insert(allocator, place, one);
        }
        for (found.items) |one| {
            // 3.2. "For each AbstractRange abstractRange in highlight."
            const entries = interfaces.Highlight.setlikeEntries(one.highlight) orelse continue;
            var ranges: std.ArrayList(*runtime.Instance) = .empty;
            defer ranges.deinit(allocator);
            var range: u64 = 0;
            while (entries.after(range)) |entry| {
                range = entry.sequence;
                const abstract_range: *runtime.Instance = @ptrCast(@alignCast(entry.value));
                if (hasIn(abstract_range, &seen)) try ranges.append(allocator, abstract_range);
            }
            // 3.3. "If result.ranges is not empty, append result to results."
            if (ranges.items.len == 0) continue;
            const list = try engine.createSequenceOfPlatformObjects(realm, ranges.items);
            defer list.release();
            const result = try engine.createDictionaryObject(realm, &.{
                .{ .name = "highlight", .value = .fromInstance(one.highlight) },
                .{ .name = "ranges", .value = list.borrow() },
            });
            results.append(allocator, result) catch |err| {
                result.release();
                return err;
            };
        }
    }
    // 5. "Return results."
    const values = try allocator.alloc(runtime.JSValue, results.items.len);
    defer allocator.free(values);
    for (results.items, values) |result, *value| value.* = result.borrow();
    return (try engine.createSequenceOfValues(realm, values)).take();
}

/// What is at the point, in the document of the registry. Step 1: null outside the viewport, and where "the topmost box [...] has an element associated to it that's in a shadow tree whose shadow
/// root is not contained by options.shadowRoots".
fn seenFrom(instance: *runtime.Instance, x: f64, y: f64, shadow_roots: []const *runtime.Instance) ?Seen {
    const realm = instance.ctx.getRealm() orelse return null;
    const window: *runtime.Instance = @ptrCast(@alignCast(realm.global_object orelse return null));
    if (window.stateAs(interfaces.Window.State) == null) return null;
    const seen = page_text.seenAt(interfaces.Window.get_document(window) catch return null, x, y) orelse return null;
    const element = dom.instance_bridge.getNodeBase(seen.element) orelse return null;
    const root = dom.retarget.rootOf(element);
    if (!dom.retarget.isShadowRoot(root)) return seen;
    return for (shadow_roots) |given| {
        if (dom.instance_bridge.getNodeBase(given) == root) break seen;
    } else null;
}

/// Whether `range` has all of `seen` in it, and is valid (step 3.2.1).
fn hasIn(range: *runtime.Instance, seen: *const Seen) bool {
    const bounds = dom.range_boundaries.of(range) orelse return false;
    const node = dom.instance_bridge.getNodeBase(seen.node) orelse return false;
    const start = dom.instance_bridge.getNodeBase(bounds.start_container) orelse return false;
    const end = dom.instance_bridge.getNodeBase(bounds.end_container) orelse return false;
    const from = dom.boundary_points.positionInTree(dom.boundary_points.Links, start, bounds.start_offset, node, seen.from) orelse return false;
    const to = dom.boundary_points.positionInTree(dom.boundary_points.Links, node, seen.to, end, bounds.end_offset) orelse return false;
    return from != .after and to != .after and dom.highlight_paint.isValid(&bounds);
}

/// The map entries (WebIDL 2.5.11) for the binding's maplike members; null
/// once the instance's state is gone.
pub fn maplikeEntries(instance: *runtime.Instance) ?*webidl.maplike.PlatformObjects {
    const internal = internalOf(instance) catch return null;
    return internal.map.view();
}
