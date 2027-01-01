//! SVG animation elements in a document: where the timing model
//! (timed_element.zig, time_container.zig) meets the DOM.
//!
//! - An outermost svg element that is connected has a timeline (SVG
//!   Animations 2 4.1: "The outermost svg element of an SVG document
//!   fragment defines a timeline"); its document lists it. The timeline
//!   begins when the document's load event has fired, or at once for an svg
//!   element inserted into a document that has loaded (SVG Animations 2 4.1
//!   'timelinebegin' "loadend"; Blink SVGSVGElement::InsertedInto and
//!   Document::DispatchLoadAndPageshowEvents -> StartAnimations).
//!
//!   Whose timeline an animation element is on: its outermost svg
//!   element's, as SVG Animations 2 4.1 and 5.8 define it and Firefox does
//!   (SVGAnimationElement::GetTimeContainer -> the outer svg element).
//!   Chrome and Safari give every svg element a timeline of its own and an
//!   animation element its nearest svg ancestor's (Blink
//!   SVGSMILElement::InsertedInto, ownerSVGElement()). Golden rule 2: the
//!   spec changed (SVG 1.1 made each svg element a document fragment) and
//!   one browser ships the newer text, so Crane implements it.
//!
//! - A connected animation element is scheduled on that timeline, with its
//!   target element (SVG Animations 2 2.5: its href's element, else its
//!   parent), its syncbase conditions connected to the timed elements their
//!   ids name, and a listener at each eventbase element (`EventCondition`).
//!   The ids are watched (dom.svg_use_shadow `watchId`): when an element with
//!   one comes or goes, whoever names it looks again (`idMoved`), at once, so
//!   that a click at a base that was just inserted is heard. One that
//!   conditional processing excludes is on no timeline (`playOrNot`).
//!
//! - HTML "update the rendering" step 11 moves every started timeline of the
//!   document to the document's animation time (Blink runs SMIL in the same
//!   frame step, PageAnimator::ServiceScriptedAnimations ->
//!   SVGDocumentExtensions::ServiceSmilOnAnimationFrame), queues the
//!   TimeEvents each element's change raised - a task per element on its
//!   realm's loop, the DOM manipulation task source, as Blink
//!   (EnqueueEvent) and Gecko (FireTimeEventAsync) dispatch them, after the
//!   sample - and asks for the next frame while a timeline has a time to
//!   come.
//!
//! - The animated values: each target attribute's sandwich of contributing
//!   <set>, <animate> and <animateTransform> elements, folded lowest
//!   priority first over the attribute's base value (SMIL Animation 3.5:
//!   later begin is higher, then later in tree order; "each additive
//!   animation adds its effect to the result of all sandwich layers
//!   below"), as the CSS property sandwich is (computedOverrideBlock). An
//!   <animate>'s value comes from its animation function
//!   (animation_function.zig) in the attribute's type (attribute_types.zig):
//!   a string, enumeration or boolean discretely here, every typed attribute
//!   through dom.svg_animation_values (lane svgtyped1, batch D). Read by the
//!   SVG DOM's animVal; computed again on read after any change
//!   (`values_dirty`); the DOM attribute itself never changes. A transform's
//!   is the element's style too (`buildStyles`), and a class's is the class
//!   that selectors match (`giveClasses`).
//!
//! - An <animateMotion> gives no attribute a value: it moves its target
//!   (motion.zig). Which ones do, and where each is in time, is kept beside
//!   the values (`DocumentState.motions`); the matrix is made when somebody
//!   asks where the element is (dom.svg_geometry), because the path may be
//!   that of another element, whose style it is made of.
//!
//! Lifetimes. The per-element states are their impls' (SVGAnimationElement
//! owns an `AnimationState`, SVGSVGElement a `Timeline`), reached through
//! the hooks the impls install. Elements are held weakly - a document's
//! list of timelines, an animation's target - by same_object.Link: nothing
//! here keeps a node alive. A queued TimeEvent task holds its element
//! (node_holds.ElementTask) until it runs.
//!
//! lint-impls: hook for SVGAnimationElement, SVGSVGElement
const std = @import("std");
const sorting = @import("sorting");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dictionaries = @import("dictionaries");
const Hook = @import("process").hook.Hook;
const Known = @import("process").hook.Known;
const attribute_change_steps = @import("../attribute_change_steps.zig");
const attribute_values = @import("../attribute_values.zig");
const element_data = @import("../element_data.zig");
const element_references = @import("../element_references.zig");
const instance_bridge = @import("../instance_bridge.zig");
const NodeBase = @import("../node_base.zig").NodeBase;
const same_object = @import("../same_object.zig");
const node_holds = @import("../node_holds.zig");
const update_the_rendering = @import("../update_the_rendering.zig");
const animations_registry = @import("../animations/registry.zig");
const document_internals = @import("../document_internals.zig");
const document_lifecycle = @import("../document_lifecycle.zig");
const event_construction = @import("../event_construction.zig");
const refcount = @import("../refcount.zig");
const fire_event = @import("../fire_event.zig");
const reflected_with_fallback = @import("../reflected_with_fallback.zig");
const event_handlers = @import("../event_handlers.zig");
const event_listener_list = @import("../event_listener_list.zig");
const css = @import("css");
const infra = @import("infra");
const resource_loading = @import("../style/resource_loading.zig");
const style_engine = @import("../style/engine.zig");
const style_hooks = @import("../style/hooks.zig");
const csp_violations = @import("../csp_violations.zig");
const time_mod = @import("time.zig");
const parse = @import("parse.zig");
const timed = @import("timed_element.zig");
const animation_function = @import("animation_function.zig");
const attribute_types = @import("attribute_types.zig");
const css_values = @import("css_values.zig");
const motion = @import("motion.zig");
const svg_animation_values = @import("../svg_animation_values.zig");
const svg_conditions = @import("../svg_conditions.zig");
const svg_lengths = @import("../svg_lengths.zig");
const svg_use_shadow = @import("../svg_use_shadow.zig");
const effect_stack = @import("../animations/effect_stack.zig");
const TimeContainer = @import("time_container.zig").TimeContainer;

const Time = time_mod.Time;
const TimedElement = timed.TimedElement;
const Link = same_object.Link;
const ValueId = attribute_values.ValueId;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.smil);

pub const svg_namespace = "http://www.w3.org/2000/svg";
const xlink_namespace = "http://www.w3.org/1999/xlink";

// ============================================================================
// The states the impls own
// ============================================================================

/// The animation elements (SVG Animations 2 2.1).
pub const Kind = enum(u2) { set, animate, animate_motion, animate_transform };

pub fn kindOf(local_name: []const u8) ?Kind {
    if (std.mem.eql(u8, local_name, "set")) return .set;
    if (std.mem.eql(u8, local_name, "animate")) return .animate;
    if (std.mem.eql(u8, local_name, "animateMotion")) return .animate_motion;
    if (std.mem.eql(u8, local_name, "animateTransform")) return .animate_transform;
    return null;
}

/// An animation element's state: its timed element, its target, and the
/// timeline it is on. OWNED by the SVGAnimationElement impl, a block of its
/// Browser's arena in a side table (dom.orphan_states.Swept): `detach` then
/// `deinit` in the element's own teardown, `deinit` alone in an orphan's
/// sweep. Never moved once made: the timed element is pointed at.
pub const AnimationState = struct {
    /// The animation element's insertion and removing steps, dispatched by
    /// kind (dom.node_steps; GitHub #653/#676): SVGAnimationElement's
    /// InternalState is this type. SVGSVGElement declares the same two.
    pub const node_steps: @import("../node_steps.zig").Steps = .{ .insertion = &insertionSteps, .removing = &removingSteps, .attribute_changed = .ofEvery(attributeChanged) };

    allocator: Allocator,
    timed: TimedElement,
    /// The animation element. Its own state: never a hold.
    element: *runtime.Instance,
    /// SVG Animations 2 2.5: the element this animation modifies, while it
    /// is connected. A weak link.
    target: ?Link = null,
    /// The outermost svg element whose timeline this animation is on, while it
    /// is connected: `timed` is scheduled there, unless conditional processing
    /// excludes it.
    timeline_svg: ?Link = null,
    /// The event values of its begin and its end attribute. Each slice OWNED,
    /// and never moved: they listen.
    events: [2][]EventCondition = .{ &.{}, &.{} },
    /// The ids that its attributes name, while it is connected: watched in its
    /// document (`nameIds`).
    named: std.ArrayListUnmanaged(ValueId) = .empty,
    /// The animation element that this one was made of, for the tree of a `use`
    /// element (`instanceMade`). A weak link.
    original: ?Link = null,
    /// It is the original of one.
    has_instances: bool = false,

    pub fn init(allocator: Allocator, element: *runtime.Instance) AnimationState {
        return .{ .allocator = allocator, .timed = TimedElement.init(allocator), .element = element };
    }

    /// Off the timeline, the syncbases and the eventbases (the element's own
    /// teardown).
    pub fn detach(self: *AnimationState) void {
        self.timed.detach();
        self.stopListening();
    }

    /// What the state owns (dom.orphan_states: no instance is read).
    pub fn deinit(self: *AnimationState) void {
        self.timed.deinit();
        for (self.events) |events| self.freeEvents(events);
        self.named.deinit(self.allocator);
    }

    fn fromTimed(timed_element: *TimedElement) *AnimationState {
        return @fieldParentPtr("timed", timed_element);
    }

    /// The event values of the begin or the end attribute are those among
    /// `conditions` now, whose strings are taken. None is heard before
    /// `connectEvents`.
    fn setEvents(self: *AnimationState, which: parse.BeginOrEnd, conditions: []parse.Condition) Allocator.Error!void {
        const slot = &self.events[@backingInt(which)];
        for (slot.*) |*event| event.stop();
        self.freeEvents(slot.*);
        slot.* = &.{};
        var count: usize = 0;
        for (conditions) |condition| count += @intFromBool(condition.kind == .event);
        if (count == 0) return;
        const events = try self.allocator.alloc(EventCondition, count);
        var made: usize = 0;
        for (conditions) |*condition| if (condition.kind == .event) {
            events[made] = .{ .state = self, .which = which, .offset = condition.offset, .base_id = condition.base_id, .name = condition.name };
            condition.base_id = &.{};
            condition.name = &.{};
            made += 1;
        };
        slot.* = events;
    }

    fn freeEvents(self: *AnimationState, events: []EventCondition) void {
        for (events) |event| {
            self.allocator.free(event.base_id);
            self.allocator.free(event.name);
        }
        self.allocator.free(events);
    }

    fn stopListening(self: *AnimationState) void {
        for (self.events) |events| for (events) |*event| event.stop();
    }
};

/// An event value of an animation's begin or end attribute (SMIL Animation
/// 3.6.7, "Event values"): "each time the event happens, the condition yields a
/// single instance time" (3.6.8).
const EventCondition = struct {
    native: event_listener_list.Native = .{ .heard = &heard },
    state: *AnimationState,
    which: parse.BeginOrEnd,
    offset: Time,
    /// The id of the eventbase element; empty for the animation's target. Owned.
    base_id: []u8,
    /// The type of the event. Owned.
    name: []u8,
    /// Where it listens, and as what.
    base: ?Link = null,
    listener: event_listener_list.Id = 0,

    /// It listens at `base` from now on, or nowhere.
    fn listenAt(self: *EventCondition, base: ?*runtime.Instance) void {
        if (self.base) |link| if (link.isLive() and link.instance == base) return;
        self.stop();
        const target = base orelse return;
        self.listener = event_handlers.listen(target, self.name, &self.native) catch return;
        self.base = Link.to(target);
    }

    fn stop(self: *EventCondition) void {
        const link = self.base orelse return;
        self.base = null;
        // (The listeners of one that has ended went with it.)
        if (link.isLive()) event_handlers.unlisten(link.instance, self.listener);
    }

    /// The event has come to the base: the instance time is the timeline's time
    /// now, and the offset (Blink's ConditionEventListener::Invoke and Gecko's
    /// SMILTimeValueSpec::HandleEvent take that, not the event's timestamp).
    fn heard(native: *const event_listener_list.Native, _: *runtime.Instance) void {
        const self: *const EventCondition = @fieldParentPtr("native", native);
        const state = self.state;
        const document = documentOf(state.element) orelse return;
        const now = documentNow(document) orelse return;
        const origin: timed.Origin = if (self.base_id.len == 0) .event else .named_event;
        state.timed.addInstanceTimeAndUpdate(self.which, state.timed.elapsed(now).add(self.offset), origin) catch return;
        markValuesDirty(state.element);
        requestFrameIfNeeded(document);
    }
};

/// An outermost svg element's timeline. OWNED by the SVGSVGElement impl,
/// made the first time an animation needs it, a block of its Browser's arena
/// in a side table (dom.orphan_states.Swept): `detach` then `deinit` in the
/// svg element's own teardown, `deinit` alone in an orphan's sweep.
pub const Timeline = struct {
    container: TimeContainer,

    pub fn init(allocator: Allocator) Timeline {
        return .{ .container = TimeContainer.init(allocator) };
    }

    /// Leave the animations on no timeline (the svg element's teardown).
    pub fn detach(self: *Timeline) void {
        self.container.detachAll();
    }

    /// What the timeline owns (dom.orphan_states: no instance is read).
    pub fn deinit(self: *Timeline) void {
        self.container.deinit();
    }
};

pub const AnimationElementSteps = struct {
    /// The state of `element`, an animation element; null for any other.
    state_of: *const fn (element: *runtime.Instance) ?*AnimationState,
};

pub const SvgElementSteps = struct {
    /// The timeline of `svg`, an svg element - made when `create` is set;
    /// null for any other element.
    timeline_of: *const fn (svg: *runtime.Instance, create: bool) ?*Timeline,
    /// Whether `element` is an svg element: its brand, no lookup.
    is_svg: *const fn (element: *runtime.Instance) bool,
};

/// Process-wide, written once at start-up (hook.zig).
var animation_steps: Known(AnimationElementSteps) = .init(null);
/// Process-wide, written once at start-up (hook.zig).
var svg_steps: Hook(?SvgElementSteps) = .init(null);

/// Called by SVGAnimationElement's installHooks, once, at process start.
pub fn installAnimationElement(comptime steps: AnimationElementSteps) void {
    animation_steps.install(steps);
    for ([_][]const u8{ "requiredExtensions", "systemLanguage" }) |attribute| {
        attribute_change_steps.installForAttribute(svg_namespace, attribute, .{ .change = &conditionChanged, .in_document_alone = true });
    }
}

/// Called by SVGSVGElement's installHooks, once, at process start.
pub fn installSvgElement(steps: SvgElementSteps) void {
    svg_steps.install(steps);
}

pub fn stateOf(element: *runtime.Instance) ?*AnimationState {
    const steps = animation_steps.get() orelse return null;
    return steps.state_of(element);
}

fn timelineOf(svg: *runtime.Instance, create: bool) ?*Timeline {
    const steps = svg_steps.get() orelse return null;
    return steps.timeline_of(svg, create);
}

// ============================================================================
// A document's timelines and animated values
// ============================================================================

/// One target attribute's animated value.
pub const AnimatedValue = struct {
    target: Link,
    /// The attribute's namespace and local name, and its value. Owned.
    namespace: ?[]u8,
    local_name: []u8,
    value: []u8,
    /// The attribute's own value that the animations were applied to; null
    /// where the element had no such attribute.
    base: ?attribute_values.Hold,

    fn deinit(self: *AnimatedValue, allocator: Allocator) void {
        if (self.base) |base| base.end();
        if (self.namespace) |ns| allocator.free(ns);
        allocator.free(self.local_name);
        allocator.free(self.value);
    }

    /// Whether the attribute still has the value that the animations were
    /// applied to. "If a base value is modified while an animation element is
    /// animating the corresponding attribute or property, the animations are
    /// required to adjust dynamically to the new base value" (SVG Animations
    /// 2 3): nobody tells the animations of it, so who reads the value asks,
    /// and has the new one at once; Chrome's and Firefox's readers have it at
    /// the next frame.
    fn isOfBase(self: *const AnimatedValue) bool {
        const data = element_data.of(self.target.instance) orelse return true;
        const now: ?attribute_values.ValueId = if (data.indexOfAttribute(self.namespace, self.local_name)) |index| data.valueIdAt(index) else null;
        const base = self.base orelse return now == null;
        return if (now) |id| id == base.id else false;
    }
};

/// One target element's override style: the CSS properties animations set
/// on it (SVG Animations 2 2.6), as a declaration block. Owned.
pub const AnimatedStyle = struct {
    target: Link,
    block: css.declarations.DeclarationBlock,
    /// The animated value (`DocumentState.values`) that the block's transform
    /// is made of.
    transform: ?usize = null,
};

/// When an outermost svg element's timeline began, for one that has no
/// timeline yet. The link tells a reused address from the element.
pub const LateBegin = struct {
    svg: Link,
    at: Time,
};

/// A document's SVG animation state, in its rare data: the outermost svg
/// elements with a timeline, and the animated values computed last. `values`,
/// `styles`, `computed` and `motions` are each in the order of their targets'
/// addresses (`entriesOf`).
pub const DocumentState = struct {
    timelines: std.ArrayListUnmanaged(Link) = .empty,
    values: std.ArrayListUnmanaged(AnimatedValue) = .empty,
    styles: std.ArrayListUnmanaged(AnimatedStyle) = .empty,
    /// The CSS property animations whose values must be COMPUTED on their
    /// target (css_values.zig): every layer of each (target, property) that
    /// has one, lowest priority first. The style engine folds them over the
    /// target's style without SMIL (computedOverrideBlock).
    computed: std.ArrayListUnmanaged(ComputedLayer) = .empty,
    /// The <animateMotion> elements that move their targets, lowest priority first at each.
    motions: std.ArrayListUnmanaged(MotionLayer) = .empty,
    /// Each element whose style has something of `styles` or `computed`, and
    /// what that was when the style engine was last told of it (`tellStyles`).
    told: std.ArrayListUnmanaged(Told) = .empty,
    values_dirty: bool = false,
    /// The elements whose class an animation gives, as `giveClasses` left
    /// them: in the order of their addresses.
    classes: std.ArrayListUnmanaged(Link) = .empty,
    /// What an animation makes of a class may be another than `giveClasses`
    /// left: the next frame gives the classes again.
    classes_dirty: bool = false,
    /// The animations that conditional processing excludes: a change of an
    /// attribute may let them play.
    excluded: std.ArrayListUnmanaged(Link) = .empty,
    /// The animations that name an ID, by the ID (`idMoved`).
    named: std.AutoArrayHashMapUnmanaged(ValueId, std.ArrayListUnmanaged(Link)) = .empty,
    /// The time the document's timelines began at its load: the begin of
    /// every outermost svg element connected then that has no timeline yet.
    loaded_at: ?Time = null,
    /// The outermost svg elements inserted after the load that have no
    /// timeline yet, with the time each was inserted - the time its
    /// timeline began (Blink SVGSVGElement::InsertedInto, Gecko
    /// SVGSVGElement::BindToTree, WebKit SVGSVGElement::insertedIntoAncestor
    /// start the time container then, animations or not). Only the time is
    /// kept until an animation or a timeline method needs the timeline;
    /// an entry goes with its element's removal.
    late_begins: std.AutoHashMapUnmanaged(*runtime.Instance, LateBegin) = .empty,
    /// An svg element moved in and out of a loaded document puts and
    /// removes its entry each time (infra.tombstones).
    late_begins_guard: infra.tombstones.TombstoneGuard = .{},

    pub fn deinit(self: *DocumentState, allocator: Allocator) void {
        self.late_begins.deinit(allocator);
        self.timelines.deinit(allocator);
        for (self.values.items) |*value| value.deinit(allocator);
        self.values.deinit(allocator);
        for (self.styles.items) |*style| style.block.deinit();
        self.styles.deinit(allocator);
        self.computed.deinit(allocator);
        self.told.deinit(allocator);
        self.motions.deinit(allocator);
        self.classes.deinit(allocator);
        self.excluded.deinit(allocator);
        for (self.named.values()) |*links| links.deinit(allocator);
        self.named.deinit(allocator);
    }
};

/// One layer of a computed CSS property animation's sandwich (SMIL
/// Animation 3.5). Its strings are BORROWED from the animation element's
/// attributes: an attribute change sets `values_dirty`, and every reader
/// computes the layers again first.
pub const ComputedLayer = struct {
    target: Link,
    /// The <animate> or <set> element.
    animation: Link,
    property: []const u8,
    /// A <set>'s value; null for an <animate>, whose value attributes are
    /// read again when the style asks.
    fixed: ?[]const u8,
    /// The animation's simple-time fraction and iteration at the sample.
    fraction: f64,
    repeat: u32,

    /// Everything that its value is made of but the target's own style: each
    /// frame of an interpolation moves the fraction.
    fn hash(self: ComputedLayer, hasher: *std.hash.Wyhash) void {
        const source: usize = @intFromPtr(self.animation.instance);
        hasher.update(std.mem.asBytes(&source));
        hasher.update(self.property);
        hasher.update(&.{0});
        if (self.fixed) |fixed| hasher.update(fixed) else if (element_data.of(self.animation.instance)) |view| {
            // An <animate>'s value attributes: changing one while the sample
            // stands still changes the value.
            for (value_attribute_names) |name| {
                hasher.update(view.findValue(null, name) orelse "\x01");
                hasher.update(&.{0});
            }
        }
        hasher.update(&.{0});
        hasher.update(std.mem.asBytes(&self.fraction));
        hasher.update(std.mem.asBytes(&self.repeat));
    }
};

/// An <animateMotion> element that moves its target, at the sample (SVG
/// Animations 2 2.15).
pub const MotionLayer = struct {
    target: Link,
    animation: Link,
    moment: motion.Moment,
};

fn documentState(document: *runtime.Instance, create: bool) ?*DocumentState {
    const internal = document_internals.getInternal(document) orelse return null;
    if (!create) {
        const rare = internal.rareData() orelse return null;
        return &rare.smil;
    }
    const rare = internal.ensureRareData(document) catch return null;
    return &rare.smil;
}

fn documentOf(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_ownerDocument(node) catch null;
}

/// The document timeline's time (Web Animations 4.3: the document's
/// animation time), or null while the document is not fully active.
fn documentNow(document: *runtime.Instance) ?Time {
    const ms = animations_registry.documentTime(document) orelse return null;
    return Time.fromMilliseconds(ms);
}

/// The document timeline's time for `node`'s document, or 0 when it has
/// none (a document that is not fully active: its timelines do not move).
fn nowOf(node: *runtime.Instance) Time {
    const document = documentOf(node) orelse return .zero;
    return documentNow(document) orelse .zero;
}

fn isConnected(node: *runtime.Instance) bool {
    return interfaces.Node.get_isConnected(node) catch false;
}

fn svgName(element: *runtime.Instance) ?[]const u8 {
    const view = element_data.of(element) orelse return null;
    if (view.name.namespace != .svg) return null;
    return view.name.local_name;
}

/// The outermost svg element of the SVG document fragment `element` is in
/// (SVG 2 5.1.1: an svg element "that is not a child of another SVG
/// element"): up through its SVG ancestors, the last svg element met.
pub fn outermostSvgElement(element: *runtime.Instance) ?*runtime.Instance {
    var outermost: ?*runtime.Instance = null;
    var current: ?*runtime.Instance = element;
    while (current) |node| {
        const name = svgName(node) orelse break;
        if (std.mem.eql(u8, name, "svg")) outermost = node;
        current = elementAround(node);
    }
    return outermost;
}

fn isOutermost(svg: *runtime.Instance) bool {
    const parent = elementAround(svg) orelse return true;
    return svgName(parent) == null;
}

/// The parent of `element`; for the root of what a `use` element shows, that
/// element: "all animations within a use-element shadow tree operate in the same
/// document timeline as for the host use element" (SVG 2 5.5.4).
fn elementAround(element: *runtime.Instance) ?*runtime.Instance {
    const parent = (instance_bridge.getNodeBase(element) orelse return null).parent_node orelse return null;
    if (parent.node_type == NodeBase.ELEMENT_NODE) return parent.instance();
    return svg_use_shadow.useHostOfRoot(parent);
}

/// The timeline `svg` (an outermost svg element) defines, listed in its
/// document.
fn registeredTimeline(svg: *runtime.Instance) ?*Timeline {
    const timeline = ensureTimeline(svg) orelse return null;
    const document = documentOf(svg) orelse return timeline;
    const state = documentState(document, true) orelse return timeline;
    for (state.timelines.items) |link| {
        if (link.instance == svg and link.isLive()) return timeline;
    }
    state.timelines.append(document.ctx.allocator, Link.to(svg)) catch return timeline;
    return timeline;
}

/// `svg`'s timeline, made if it has none. A connected outermost svg
/// element's timeline began at the load or at its insertion after it, so
/// one made later starts at that time, not now: an animation added to it
/// is on the timeline the element has had since (Blink
/// SMILTimeContainer::Start from SVGSVGElement::InsertedInto, for every
/// outermost svg element).
fn ensureTimeline(svg: *runtime.Instance) ?*Timeline {
    if (timelineOf(svg, false)) |timeline| return timeline;
    const timeline = timelineOf(svg, true) orelse return null;
    if (!isConnected(svg) or !isOutermost(svg)) return timeline;
    const document = documentOf(svg) orelse return timeline;
    if (!canStart(document)) return timeline; // startAnimations starts it
    const state = documentState(document, false);
    const began = if (state) |s| takeBegin(s, svg) else null;
    timeline.container.start(began orelse documentNow(document).?);
    return timeline;
}

/// When `svg`'s timeline began, for an svg element with none yet: its
/// insertion after the load, else the load. Null when neither is known.
fn beganAt(state: *DocumentState, svg: *runtime.Instance) ?Time {
    if (state.late_begins.get(svg)) |late| {
        if (late.svg.instance == svg and late.svg.isLive()) return late.at;
    }
    return state.loaded_at;
}

/// `beganAt`, and the entry goes: the timeline holds the time from now on.
fn takeBegin(state: *DocumentState, svg: *runtime.Instance) ?Time {
    const began = beganAt(state, svg);
    forgetBegin(state, svg);
    return began;
}

fn forgetBegin(state: *DocumentState, svg: *runtime.Instance) void {
    if (state.late_begins.count() == 0) return;
    if (state.late_begins.remove(svg)) state.late_begins_guard.noteRemoval(&state.late_begins);
}

/// An outermost svg element with no timeline became connected: a loaded
/// document's keeps the time it began, for the timeline an animation or a
/// timeline method makes later; before the load, the document is told to
/// keep the load's time.
fn noteBegin(svg: *runtime.Instance, document: *runtime.Instance) void {
    // A document that is not fully active (DOMParser's, an inert one) has
    // no animation time, and its timelines do not begin.
    const now = documentNow(document) orelse return;
    const state = documentState(document, true) orelse return;
    if (!document_lifecycle.isCompletelyLoaded(document)) return;
    state.late_begins_guard.beforeInsert(&state.late_begins);
    state.late_begins.put(document.ctx.allocator, svg, .{ .svg = Link.to(svg), .at = now }) catch return;
}

fn unregisterTimeline(svg: *runtime.Instance, document: *runtime.Instance) void {
    const state = documentState(document, false) orelse return;
    forgetBegin(state, svg);
    var kept: usize = 0;
    for (state.timelines.items) |link| {
        if (!link.isLive() or link.instance == svg) continue;
        state.timelines.items[kept] = link;
        kept += 1;
    }
    state.timelines.shrinkRetainingCapacity(kept);
}

/// The animation or svg element `node` changed what its document's animated
/// values are.
fn markValuesDirty(node: *runtime.Instance) void {
    const document = documentOf(node) orelse return;
    const state = documentState(document, false) orelse return;
    state.values_dirty = true;
    state.classes_dirty = true;
    // An element that has a style of the animations' is read again: nothing
    // of its own says that they changed, and the animation may be anywhere.
    if (style_hooks.engineOf(document)) |engine| {
        engine.drawings = .unknown;
        if (state.styles.items.len != 0 or state.computed.items.len != 0) engine.animatedOverrideStyleChanged();
    }
    // animVal and a style ask for the values when they are read. A selector
    // asks nobody: the next frame gives the elements their classes.
    if (state.classes.items.len != 0 or animatesClass(node)) update_the_rendering.requestFrame(document);
}

/// Whether `element`, an animation element, animates its target's class.
fn animatesClass(element: *runtime.Instance) bool {
    const view = element_data.of(element) orelse return false;
    return std.mem.eql(u8, view.findValue(null, "attributeName") orelse return false, "class");
}

/// Whether the document's timelines can start: its load event fired, and
/// it is fully active (the timeline runs on its animation time).
fn canStart(document: *runtime.Instance) bool {
    return document_lifecycle.isCompletelyLoaded(document) and documentNow(document) != null;
}

// ============================================================================
// Insertion, removal, attribute changes
// ============================================================================

/// DOM insertion steps, for every inserted node (dom.mutation).
pub fn insertionSteps(node: *NodeBase) bool {
    if (node.node_type != 1 or !node.is_connected) return false;
    const element = instanceOf(node) orelse return false;
    // Two brand checks (one ancestry entry each) before any lookup: nearly
    // every inserted element is neither an svg nor an animation element.
    if (isSvgElement(element)) {
        if (!isOutermost(element)) return false;
        svgInserted(element);
        return true;
    }
    const state = stateOf(element) orelse return false;
    animationInserted(state);
    return true;
}

/// DOM removing steps (dom.mutation): `node` left a connected tree.
pub fn removingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    _ = old_parent;
    if (node.node_type != 1) return false;
    const element = instanceOf(node) orelse return false;
    if (isSvgElement(element)) {
        const document = documentOf(element) orelse return false;
        unregisterTimeline(element, document);
        return true;
    }
    const state = stateOf(element) orelse return false;
    animationRemoved(state);
    return true;
}

/// Whether `element` is an svg element (SVGSVGElement's brand).
fn isSvgElement(element: *runtime.Instance) bool {
    const steps = svg_steps.get() orelse return false;
    return steps.is_svg(element);
}

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    const ptr = instance_bridge.getInstance(node) orelse return null;
    return @ptrCast(@alignCast(ptr));
}

/// An outermost svg element became connected: its timeline is listed, and
/// begins at once in a document that has loaded.
fn svgInserted(svg: *runtime.Instance) void {
    const document = documentOf(svg) orelse return;
    if (instance_bridge.getNodeBase(document)) |base| base.documentBits().svg_seen = true;
    // Only an svg element an animation or a timeline method gave a timeline
    // has one: most never do, and keep only the time theirs began.
    if (timelineOf(svg, false) == null) return noteBegin(svg, document);
    const timeline = registeredTimeline(svg) orelse return;
    if (!timeline.container.started and canStart(document)) {
        timeline.container.start(documentNow(document).?);
        dispatchQueued(&timeline.container);
        markValuesDirty(svg);
    }
    requestFrameIfNeeded(document);
}

fn animationInserted(state: *AnimationState) void {
    const element = state.element;
    // The timing attributes, as they are now (the parser set them before
    // the element was inserted; script may have set them while it was out).
    readTimingAttributes(state);
    const outermost = outermostSvgElement(element) orelse return;
    if (registeredTimeline(outermost) == null) return;
    const document = documentOf(element) orelse return;
    state.timeline_svg = Link.to(outermost);
    resolveTarget(state);
    nameIds(state, document);
    playOrNot(state, document);
    markValuesDirty(element);
    requestFrameIfNeeded(document);
}

fn animationRemoved(state: *AnimationState) void {
    const container = state.timed.container;
    const document = documentOf(state.element);
    if (container != null) stopPlaying(state);
    if (state.timeline_svg != null) if (document) |its| {
        forgetIds(state, its);
        if (documentState(its, false)) |known| removeLink(&known.excluded, state.element);
    };
    state.timeline_svg = null;
    const target = state.target;
    state.target = null;
    markValuesDirty(state.element);
    if (target) |link| if (link.isLive()) classAnimationRemoved(state.element, link.instance, container);
}

/// The animation, connected and on a timeline, is scheduled there and looks for
/// its bases - or not, where conditional processing excludes it: "if the
/// conditional statement on the requiredExtensions and systemLanguage attributes
/// on animation elements fails, the animation will never be triggered" (SVG
/// Animations 2 4.2), and it "prevents animation elements from playing" (SVG 2
/// 5.6.1) where an element around it fails, or a `switch` has chosen another.
fn playOrNot(state: *AnimationState, document: *runtime.Instance) void {
    const element = state.element;
    if (!mayPlay(element)) {
        if (state.timed.container != null) {
            stopPlaying(state);
            state.timed.exclude();
        }
        const known = documentState(document, true) orelse return;
        for (known.excluded.items) |link| if (link.instance == element and link.isLive()) return;
        known.excluded.append(document.ctx.allocator, Link.to(element)) catch {};
        return;
    }
    if (state.timed.container != null) return;
    if (documentState(document, false)) |known| removeLink(&known.excluded, element);
    const timeline = timelineOfAnimation(state) orelse return;
    connectSyncBases(state);
    connectEvents(state);
    const now = documentNow(document) orelse Time.zero;
    if (state.original) |link| if (link.isLive()) if (stateOf(link.instance)) |original| {
        state.timed.takeShared(&original.timed, timeline.container.elapsed(now).sub(original.timed.elapsed(now)));
    };
    timeline.container.schedule(&state.timed, now) catch return;
    if (state.timed.addedToTimeContainer()) queueEvents(element, .{ .begin = true }, 0);
}

/// Off the timeline: it hears no base any more.
fn stopPlaying(state: *AnimationState) void {
    const container = state.timed.container.?;
    // An active element raises its end as it leaves its timeline
    // (Blink SVGSMILElement::RemovedFromTimeContainer).
    if (state.timed.active_state == .active and container.started) queueEvents(state.element, .{ .end = true }, 0);
    container.unschedule(&state.timed);
    state.timed.disconnectSyncBases();
    state.stopListening();
}

/// Whether what the conditional processing attributes of `element` and of the
/// elements around it in its drawing ask holds, and each `switch` among them
/// has chosen the one that it is in.
///
/// Gecko asks the same (SVGAnimationElement::IsDisabled), but does not look
/// again when an attribute of an element around the animation changes, and Blink
/// (SVGAnimationElement::IsValid) does not ask the `switch`. A change of which
/// children a `switch` has is not looked at here either.
fn mayPlay(element: *runtime.Instance) bool {
    var asks_languages = false;
    var at = element;
    while (true) {
        const view = element_data.of(at) orelse return true;
        if (view.name.namespace != .svg) return true;
        if (!svg_conditions.hold(view, at, &asks_languages)) return false;
        const around = elementAround(at) orelse return true;
        if (svgName(around)) |name| if (std.mem.eql(u8, name, "switch")) {
            const holder = instance_bridge.getNodeBase(around).?;
            if (svg_conditions.chosenOf(holder, &asks_languages) != instance_bridge.getNodeBase(at)) return false;
        };
        at = around;
    }
}

/// The attribute change steps of `requiredExtensions` and `systemLanguage`, of
/// any element of SVG: the animations of the document play now, or not, as they
/// say, and the focus is looked at.
fn conditionChanged(element: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
    if (!isConnected(element)) return;
    const document = documentOf(element) orelse return;
    // What has the focus may be drawn no more, and no style says so (html.focus `fixupWaits`).
    style_engine.stylesStillMoved(document);
    const state = documentState(document, false) orelse return;
    var animations: std.ArrayListUnmanaged(*AnimationState) = .empty;
    const allocator = document.ctx.allocator;
    defer animations.deinit(allocator);
    for (state.timelines.items) |link| {
        const timeline = if (link.isLive()) timelineOf(link.instance, false) orelse continue else continue;
        for (timeline.container.elements.items) |timed_element| animations.append(allocator, .fromTimed(timed_element)) catch return;
    }
    for (state.excluded.items) |link| if (link.isLive()) animations.append(allocator, stateOf(link.instance) orelse continue) catch return;
    if (animations.items.len == 0) return;
    for (animations.items) |animation| playOrNot(animation, document);
    markValuesDirty(element);
    requestFrameIfNeeded(document);
}

/// `element` is not among `links` any more, nor is any that has ended.
fn removeLink(links: *std.ArrayListUnmanaged(Link), element: *runtime.Instance) void {
    var kept: usize = 0;
    for (links.items) |link| {
        if (!link.isLive() or link.instance == element) continue;
        links.items[kept] = link;
        kept += 1;
    }
    links.shrinkRetainingCapacity(kept);
}

// ============================================================================
// The ids that animations name
// ============================================================================

/// The ids that the attributes of `state`'s element name - its target's, and its
/// bases' - are watched in `document` from now on, and no other.
fn nameIds(state: *AnimationState, document: *runtime.Instance) void {
    forgetIds(state, document);
    if (hrefId(state.element)) |id| nameId(state, document, id);
    for (state.timed.sync_conditions.items) |condition| nameId(state, document, condition.base_id);
    for (state.events) |events| for (events) |event| nameId(state, document, event.base_id);
}

fn nameId(state: *AnimationState, document: *runtime.Instance, text: []const u8) void {
    if (text.len == 0) return;
    const known = documentState(document, true) orelse return;
    const id = svg_use_shadow.watchId(document, text) orelse return;
    if (std.mem.indexOfScalar(ValueId, state.named.items, id) != null) return svg_use_shadow.unwatchId(document, id);
    const allocator = document.ctx.allocator;
    const named = known.named.getOrPutValue(allocator, id, .empty) catch return svg_use_shadow.unwatchId(document, id);
    state.named.ensureUnusedCapacity(state.allocator, 1) catch return svg_use_shadow.unwatchId(document, id);
    named.value_ptr.append(allocator, Link.to(state.element)) catch return svg_use_shadow.unwatchId(document, id);
    state.named.appendAssumeCapacity(id);
}

fn forgetIds(state: *AnimationState, document: *runtime.Instance) void {
    const known = documentState(document, false) orelse return state.named.clearRetainingCapacity();
    for (state.named.items) |id| {
        if (known.named.getPtr(id)) |links| {
            removeLink(links, state.element);
            if (links.items.len == 0) {
                links.deinit(document.ctx.allocator);
                _ = known.named.swapRemove(id);
            }
        }
        svg_use_shadow.unwatchId(document, id);
    }
    state.named.clearRetainingCapacity();
}

/// An element with the ID `id` came to a tree of `document` or left it, or has
/// it now or no more (dom.svg_use_shadow): the animations that name it look for
/// their targets and their bases again (Blink observes the ids,
/// IdTargetObserver).
pub fn idMoved(document: *runtime.Instance, id: ValueId) void {
    const known = documentState(document, false) orelse return;
    const links = (known.named.get(id) orelse return).items;
    // (None of them names another ID by this.)
    for (links) |link| {
        const state = if (link.isLive()) stateOf(link.instance) orelse continue else continue;
        if (state.timeline_svg == null) continue;
        lookAgain(state);
    }
    requestFrameIfNeeded(document);
}

/// The target and the bases of `state` are looked for again.
fn lookAgain(state: *AnimationState) void {
    const before = state.target;
    resolveTarget(state);
    const same = if (before) |link| if (state.target) |now| link.instance == now.instance and link.isLive() else false else state.target == null;
    if (!same) markValuesDirty(state.element);
    if (state.timed.container == null) return;
    connectSyncBases(state);
    connectEvents(state);
    state.timed.instanceListsMayHaveChanged();
}

/// An animation of `target` left `container`: the class it gave goes with it,
/// at once, as in Chrome and Firefox. Another animation of the class shows
/// what it gives.
fn classAnimationRemoved(animation: *runtime.Instance, target: *runtime.Instance, container: ?*TimeContainer) void {
    const view = element_data.of(target) orelse return;
    if (!view.hasAnimatedClass() or !animatesClass(animation)) return;
    const others = if (container) |c| c.elements.items else &.{};
    for (others) |timed_element| {
        const other = AnimationState.fromTimed(timed_element);
        const link = other.target orelse continue;
        if (link.instance == target and animatesClass(other.element)) return refreshValues(documentOf(animation) orelse return);
    }
    giveClass(target, null);
}

/// Read every timing attribute of `state`'s element into its timed element.
fn readTimingAttributes(state: *AnimationState) void {
    const view = element_data.of(state.element) orelse return;
    setBeginOrEnd(state, .begin, view.findValue(null, "begin"));
    setBeginOrEnd(state, .end, view.findValue(null, "end"));
    state.timed.setDur(view.findValue(null, "dur"));
    state.timed.setRepeatDur(view.findValue(null, "repeatDur"));
    state.timed.setRepeatCount(view.findValue(null, "repeatCount"));
    state.timed.setMin(view.findValue(null, "min"));
    state.timed.setMax(view.findValue(null, "max"));
    state.timed.setRestart(view.findValue(null, "restart"));
    state.timed.setFill(view.findValue(null, "fill"));
}

fn setBeginOrEnd(state: *AnimationState, which: parse.BeginOrEnd, text: ?[]const u8) void {
    var list = state.timed.setBeginOrEnd(which, text) catch return;
    defer list.deinit(state.allocator);
    state.setEvents(which, list.conditions.items) catch {};
}

/// The attribute change steps of an animation element (installed for the
/// SVG animation elements' local names: dom.attribute_change_steps).
pub fn attributeChanged(element: *runtime.Instance, local_name: []const u8, old_value: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
    _ = old_value;
    const state = stateOf(element) orelse return;
    if (namespace != null) {
        // xlink:href names the target as href does.
        if (std.mem.eql(u8, namespace.?, xlink_namespace) and std.mem.eql(u8, local_name, "href")) targetChanged(state);
        return;
    }
    if (std.mem.eql(u8, local_name, "begin") or std.mem.eql(u8, local_name, "end")) {
        setBeginOrEnd(state, if (local_name[0] == 'b') .begin else .end, value);
        if (state.timeline_svg != null) if (documentOf(element)) |document| nameIds(state, document);
        if (state.timed.container != null) {
            connectSyncBases(state);
            connectEvents(state);
            state.timed.instanceListsMayHaveChanged();
        }
    } else if (std.mem.eql(u8, local_name, "dur")) {
        state.timed.setDur(value);
    } else if (std.mem.eql(u8, local_name, "repeatDur")) {
        state.timed.setRepeatDur(value);
    } else if (std.mem.eql(u8, local_name, "repeatCount")) {
        state.timed.setRepeatCount(value);
    } else if (std.mem.eql(u8, local_name, "min")) {
        state.timed.setMin(value);
    } else if (std.mem.eql(u8, local_name, "max")) {
        state.timed.setMax(value);
    } else if (std.mem.eql(u8, local_name, "restart")) {
        state.timed.setRestart(value);
    } else if (std.mem.eql(u8, local_name, "fill")) {
        state.timed.setFill(value);
        markValuesDirty(element);
    } else if (std.mem.eql(u8, local_name, "href")) {
        targetChanged(state);
        return;
    } else if (isAnimationValueAttribute(local_name)) {
        markValuesDirty(element);
        return;
    } else if (handlerEventType(local_name)) |event_type| {
        handlerAttributeChanged(element, event_type, value);
        return;
    } else {
        return;
    }
    if (documentOf(element)) |document| requestFrameIfNeeded(document);
}

/// The attributes that decide an animation's values: its target attribute
/// (SVG Animations 2 2.6), the animation value and addition attributes
/// (2.10, 2.11), and a motion's own (2.15).
fn isAnimationValueAttribute(local_name: []const u8) bool {
    const names = [_][]const u8{ "attributeName", "attributeType", "to", "from", "by", "values", "calcMode", "keyTimes", "keySplines", "additive", "accumulate", "path", "keyPoints", "rotate" };
    for (names) |name| {
        if (std.mem.eql(u8, local_name, name)) return true;
    }
    return false;
}

/// The animation event attributes (SVG 2 15.8: onbegin, onend, onrepeat)
/// and the events their handlers are for.
fn handlerEventType(local_name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, local_name, "onbegin")) return "beginEvent";
    if (std.mem.eql(u8, local_name, "onend")) return "endEvent";
    if (std.mem.eql(u8, local_name, "onrepeat")) return "repeatEvent";
    return null;
}

/// HTML 8.1.8.1's attribute change steps for an event handler content
/// attribute, for the animation event attributes: Element's own steps cover
/// the global event handlers, whose event type is the name less "on"; these
/// three name another (SVG 2 15.8; Blink SVGSMILElement::ParseAttribute).
fn handlerAttributeChanged(element: *runtime.Instance, event_type: []const u8, value: ?[]const u8) void {
    const body = value orelse {
        // The main world's handler (event_handlers.deactivateForContentAttribute).
        event_handlers.deactivateForContentAttribute(element, event_type);
        return;
    };
    // Step 5.1: a CSP-blocked replacement leaves the old handler value.
    if (csp_violations.shouldBlockInline(element, .script_attribute, body, .{})) return;
    const document = documentOf(element) orelse return;
    const url = interfaces.Document.get_URL(document) catch return;
    defer document.ctx.allocator.free(url);
    event_handlers.setRaw(element, event_type, .{ .body = body, .url = url }) catch {};
}

fn targetChanged(state: *AnimationState) void {
    if (state.timeline_svg == null) return;
    if (documentOf(state.element)) |document| nameIds(state, document);
    resolveTarget(state);
    if (state.timed.container != null) connectEvents(state);
    markValuesDirty(state.element);
}

/// The id that `element`'s href names; null for no href, and for one that is not
/// "a same-document reference".
fn hrefId(element: *runtime.Instance) ?[]const u8 {
    const reference = (reflected_with_fallback.value(element, "href", xlink_namespace) catch null) orelse return null;
    const hash = std.mem.indexOfScalar(u8, reference, '#') orelse return null;
    // Only a reference into this document names a target.
    return if (std.mem.trim(u8, reference[0..hash], " \t\r\n").len == 0) reference[hash + 1 ..] else null;
}

/// SVG Animations 2 2.5: the href's element (a same-document reference),
/// else the parent element; an SVG element that is connected, or none.
fn resolveTarget(state: *AnimationState) void {
    state.target = null;
    const element = state.element;
    const target: ?*runtime.Instance = if (reflected_with_fallback.value(element, "href", xlink_namespace) catch null) |_|
        if (hrefId(element)) |id| element_references.byId(element, id) else null
    else
        interfaces.Node.get_parentElement(element) catch null;
    const resolved = target orelse return;
    if (svgName(resolved) == null or !isConnected(resolved)) return;
    state.target = Link.to(resolved);
}

/// The element that a base's `id` names for `element`: one of its own tree; and
/// for an instance in the tree of a `use` element, where that has none, the one
/// that its original names ("all animation elements, in the document or in the
/// shadow trees, which are timed to begin or end in response to an event on
/// another element identified by its id attribute", SVG 2 5.5.4).
fn baseById(element: *runtime.Instance, id: []const u8) ?*runtime.Instance {
    var at = element;
    while (true) {
        if (element_references.byId(at, id)) |found| return found;
        at = svg_use_shadow.useHostOfRoot((instance_bridge.getNodeBase(at) orelse return null).getRoot()) orelse return null;
    }
}

/// Connect each syncbase condition to the animation element its id names
/// in the element's tree scope (Blink SVGSMILElement::Condition::
/// ConnectSyncBase).
fn connectSyncBases(state: *AnimationState) void {
    for (state.timed.sync_conditions.items, 0..) |condition, i| {
        const base_element = baseById(state.element, condition.base_id);
        const base_state: ?*AnimationState = if (base_element) |b| stateOf(b) else null;
        state.timed.connectSyncBase(i, if (base_state) |b| &b.timed else null) catch continue;
    }
}

/// Listen at the eventbase element of each event value: the element that its id
/// names, of any namespace, or the target element.
fn connectEvents(state: *AnimationState) void {
    for (state.events) |events| for (events) |*event| {
        event.listenAt(if (event.base_id.len != 0) baseById(state.element, event.base_id) else targetElement(state));
    };
}

// ============================================================================
// The rendering step and the load
// ============================================================================

/// HTML "update the rendering" step 11, after Web Animations: every started
/// timeline of `document` moves to the document's animation time.
pub fn serviceAnimations(document: *runtime.Instance) void {
    const state = documentState(document, false) orelse return;
    const now = documentNow(document) orelse return;
    var any = false;
    var index: usize = 0;
    while (index < state.timelines.items.len) : (index += 1) {
        const link = state.timelines.items[index];
        if (!link.isLive()) continue;
        const timeline = timelineOf(link.instance, false) orelse continue;
        const container = &timeline.container;
        if (!container.started) continue;
        if (container.paused and !container.needs_update) continue;
        container.update(container.elapsed(now), .normal);
        dispatchQueued(container);
        any = true;
    }
    if (any or state.values_dirty) recomputeValues(document, state);
    if (any or state.classes_dirty) giveClasses(document, state);
    requestFrameIfNeeded(document);
}

/// The document's load event has fired (HTML "the end" step 9 and the
/// completely-loaded time): its timelines begin (Blink
/// Document::DispatchLoadAndPageshowEvents -> SVGDocumentExtensions::
/// StartAnimations).
pub fn startAnimations(document: *runtime.Instance) void {
    const state = documentState(document, false) orelse return;
    const now = documentNow(document) orelse return;
    // Every outermost svg element connected now begins here, those with no
    // timeline yet too (svgInserted made the state for them).
    state.loaded_at = now;
    var index: usize = 0;
    while (index < state.timelines.items.len) : (index += 1) {
        const link = state.timelines.items[index];
        if (!link.isLive()) continue;
        const timeline = timelineOf(link.instance, false) orelse continue;
        if (timeline.container.started) continue;
        timeline.container.start(now);
        dispatchQueued(&timeline.container);
        state.values_dirty = true;
    }
    if (state.values_dirty) refreshValues(document);
    requestFrameIfNeeded(document);
}

/// Ask for the next frame while any timeline of `document` has an update
/// pending or a time to come.
pub fn requestFrameIfNeeded(document: *runtime.Instance) void {
    const state = documentState(document, false) orelse return;
    for (state.timelines.items) |link| {
        if (!link.isLive()) continue;
        const timeline = timelineOf(link.instance, false) orelse continue;
        const container = &timeline.container;
        if (!container.started) continue;
        if (container.needs_update or (!container.paused and container.nextTime().isFinite())) {
            update_the_rendering.requestFrame(document);
            return;
        }
    }
}

// ============================================================================
// TimeEvents
// ============================================================================

fn dispatchQueued(container: *TimeContainer) void {
    const dispatches = container.takeDispatches() catch return;
    defer container.allocator.free(dispatches);
    for (dispatches) |dispatch| {
        const state = AnimationState.fromTimed(dispatch.element);
        queueEvents(state.element, dispatch.events, dispatch.repeat);
    }
}

const EventTaskPayload = struct {
    pub const held_count = 1;
    /// SVG Animations names no task source for its timing events; HTML 8.1.7.5: "pick one of the
    /// generic task sources that sounds most applicable".
    pub const task_source: @import("runtime").EventLoopTask.Source = .dom_manipulation;
    events: timed.Events,
    repeat: u32,

    pub fn steps(self: *EventTaskPayload, held: []const node_holds.TaskHold) void {
        const element = held[0].get() orelse return;
        // End, then begin (an element that restarts "will raise an end
        // event and another begin event"), then repeat.
        if (self.events.end) fireTimeEvent(element, "endEvent", 0);
        if (self.events.begin) fireTimeEvent(element, "beginEvent", 0);
        if (self.events.repeat) {
            fireTimeEvent(element, "repeatEvent", std.math.cast(i32, self.repeat) orelse std.math.maxInt(i32));
            // Chrome and Safari also fire an Event named "repeatn" after
            // each repeatEvent (Blink SVGSMILElement::DispatchEvents, WebKit
            // SVGSMILElement); Firefox does not. No specification names it;
            // golden rule 2's majority decides.
            fireRepeatN(element);
        }
    }
};

const EventTask = node_holds.ElementTask(EventTaskPayload);

fn queueEvents(element: *runtime.Instance, events: timed.Events, repeat: u32) void {
    if (events.isEmpty()) return;
    if (!EventTask.queue(.{element}, .{ .events = events, .repeat = repeat })) {
        log.debug("SMIL events not queued", .{});
    }
}

/// Fire a TimeEvent `event_type` at `element` (SVG Animations 2 5.1: it
/// neither bubbles nor can be canceled; its view is the element's Window).
fn fireTimeEvent(element: *runtime.Instance, event_type: []const u8, detail: i32) void {
    const realm = element.ctx;
    const document = documentOf(element);
    const view: ?*runtime.Instance = if (document) |d| (interfaces.Document.get_defaultView(d) catch null) else null;
    const event = interfaces.TimeEvent.initWith(realm.allocator, realm, .{ .time_view = view, .time_detail = detail }) catch return;
    const generation = runtime.SlabAllocator.generationOf(event);
    event_construction.innerEventCreationSteps(event, runtime.DOMString.initInterned(event_type), .{}) catch {
        event.releaseIfUnwrapped(generation);
        return;
    };
    _ = fire_event.dispatchTrusted(element, event) catch {};
    event.releaseIfUnwrapped(generation);
}

fn fireRepeatN(element: *runtime.Instance) void {
    const event = interfaces.Event.call_constructor(element.ctx, runtime.DOMString.initInterned("repeatn"), webidl.Opt(dictionaries.EventInit).passed(.{})) catch return;
    const generation = runtime.SlabAllocator.generationOf(event);
    _ = fire_event.dispatchTrusted(element, event) catch {};
    event.releaseIfUnwrapped(generation);
}

// ============================================================================
// The IDL members' steps (SVG Animations 2 5.2, 5.8)
// ============================================================================

/// The current time of `state`'s timeline, in seconds (0 off any).
pub fn currentTime(state: *AnimationState) f32 {
    const container = &(timelineOfAnimation(state) orelse return 0).container;
    const document = documentOf(state.element) orelse return 0;
    const now = documentNow(document) orelse return @floatCast(container.latest_update_time.seconds());
    return @floatCast(container.elapsed(now).seconds());
}

/// beginElementAt(offset) / endElementAt(offset): an instance time at the
/// current time plus `offset`, for the instances of the element too, which no
/// script reaches (Blink's PropagateInstanceTimeToInstances; Firefox leaves them
/// as they are).
pub fn addScriptInstanceTime(state: *AnimationState, which: parse.BeginOrEnd, offset: f32) void {
    const document = documentOf(state.element) orelse return;
    const now = documentNow(document) orelse Time.zero;
    addSharedTime(state, document, which, .fromSeconds(offset), .script, now);
    refreshValues(document);
    requestFrameIfNeeded(document);
}

/// An instance time of `state`'s element `offset` from now, and of its instances.
fn addSharedTime(state: *AnimationState, document: *runtime.Instance, which: parse.BeginOrEnd, offset: Time, origin: timed.Origin, now: Time) void {
    state.timed.addInstanceTimeAndUpdate(which, state.timed.elapsed(now).add(offset), origin) catch return;
    if (!state.has_instances) return;
    const known = documentState(document, false) orelse return;
    for (known.timelines.items) |link| {
        const timeline = if (link.isLive()) timelineOf(link.instance, false) orelse continue else continue;
        // (Nothing that this does takes an element off a timeline.)
        for (timeline.container.elements.items) |timed_element| {
            const original = AnimationState.fromTimed(timed_element).original orelse continue;
            if (original.instance != state.element or !original.isLive()) continue;
            timed_element.addInstanceTimeAndUpdate(which, timed_element.elapsed(now).add(offset), origin) catch return;
        }
    }
}

/// `copy` was made of `element` for the tree of a `use` element
/// (dom.svg_use_shadow): an instance of the animation, if it is one, that plays
/// in that tree.
///
/// DEPARTURE (docs/deviations.md): SVG 2 5.5.4 has the user agent "generate an
/// element instance" of an animation that is not in what the `use` element shows
/// and targets an element of it. There is none here, as in Chrome 159 and
/// Firefox 162: the original moves and its picture does not.
pub fn instanceMade(copy: *runtime.Instance, element: *runtime.Instance) void {
    const original = stateOf(element) orelse return;
    const state = stateOf(copy) orelse return;
    state.original = Link.to(element);
    original.has_instances = true;
}

/// The timeline that `state`'s element is on, whether it plays or not.
fn timelineOfAnimation(state: *AnimationState) ?*Timeline {
    const link = state.timeline_svg orelse return null;
    return if (link.isLive()) timelineOf(link.instance, false) else null;
}

/// A hyperlink to `element` was followed: nothing where it is no animation
/// element. SMIL Animation 3.6.5, which SVG Animations 2 2.3 makes SVG's: the
/// timeline goes to where the animation begins, and if that is not known it
/// begins now.
///
/// So in Firefox, by any link and at any navigation to the fragment
/// (PresShell::GoToAnchor -> SVGAnimationElement::ActivateByHyperlink). Chrome
/// and Safari know it of an `a` element of SVG, and begin the animation now
/// whatever its begin says.
pub fn followLink(element: *runtime.Instance) void {
    const state = stateOf(element) orelse return;
    const container = state.timed.container orelse return;
    const document = documentOf(element) orelse return;
    const now = documentNow(document) orelse return;
    if (state.timed.hyperlinkTime()) |begin| {
        container.setElapsed(now, .max(begin, .zero));
        dispatchQueued(container);
    } else addSharedTime(state, document, .begin, .zero, .link_activation, now);
    refreshValues(document);
    requestFrameIfNeeded(document);
}

/// The target element, while it is still the one resolved and connected.
pub fn targetElement(state: *AnimationState) ?*runtime.Instance {
    const link = state.target orelse return null;
    if (!link.isLive() or !isConnected(link.instance)) return null;
    return link.instance;
}

/// The timeline an svg element's methods act on: its own, if it is an
/// outermost svg element (5.8 "If the current svg element is not the
/// outermost svg element, then return").
fn ownTimeline(svg: *runtime.Instance) ?*Timeline {
    if (!isOutermost(svg)) return null;
    if (isConnected(svg)) return registeredTimeline(svg);
    return ensureTimeline(svg);
}

pub fn pauseAnimations(svg: *runtime.Instance) void {
    const timeline = ownTimeline(svg) orelse return;
    timeline.container.pause(nowOf(svg));
}

pub fn unpauseAnimations(svg: *runtime.Instance) void {
    const timeline = ownTimeline(svg) orelse return;
    timeline.container.unpause(nowOf(svg));
    if (documentOf(svg)) |d| requestFrameIfNeeded(d);
}

/// animationsPaused(): whether the timeline of the fragment `svg` is in has
/// been paused.
pub fn animationsPaused(svg: *runtime.Instance) bool {
    const outermost = outermostSvgElement(svg) orelse svg;
    const timeline = timelineOf(outermost, false) orelse return false;
    return timeline.container.paused;
}

/// getCurrentTime(): 0 before the timeline began, else its time in seconds.
pub fn svgCurrentTime(svg: *runtime.Instance) f32 {
    const outermost = outermostSvgElement(svg) orelse svg;
    if (timelineOf(outermost, false)) |timeline| {
        return @floatCast(timeline.container.elapsed(nowOf(svg)).seconds());
    }
    // No timeline made yet: the time since the one it has began.
    if (!isConnected(outermost)) return 0;
    const document = documentOf(outermost) orelse return 0;
    if (!canStart(document)) return 0;
    const state = documentState(document, false) orelse return 0;
    const began = beganAt(state, outermost) orelse return 0;
    const now = documentNow(document).?;
    return @floatCast(Time.max(now.sub(began), .zero).seconds());
}

/// setCurrentTime(seconds): seek a timeline that began; record the time for
/// one that has not.
pub fn setCurrentTime(svg: *runtime.Instance, seconds: f32) void {
    const timeline = ownTimeline(svg) orelse return;
    const document = documentOf(svg);
    timeline.container.setElapsed(nowOf(svg), Time.fromSeconds(@max(seconds, 0)));
    dispatchQueued(&timeline.container);
    if (document) |d| {
        refreshValues(d);
        requestFrameIfNeeded(d);
    }
}

// ============================================================================
// Animated values (SMIL Animation 3.5, the animation sandwich)
// ============================================================================

/// The animated value of `target`'s attribute (`namespace`, `local_name`):
/// the highest-priority <set> or <animate> contributing to it, or null when no
/// animation does. BORROWED until the document's animations next change.
pub fn animatedAttributeValue(target: *runtime.Instance, namespace: ?[]const u8, local_name: []const u8) ?[]const u8 {
    // The class that selectors match, which a frame gives.
    if (namespace == null and std.mem.eql(u8, local_name, "class")) {
        const view = element_data.of(target) orelse return null;
        return if (view.hasAnimatedClass()) view.classValue() else null;
    }
    const document = documentOf(target) orelse return null;
    const state = documentState(document, false) orelse return null;
    if (state.values_dirty) recomputeValues(document, state);
    const value = valueOf(state, target, namespace, local_name) orelse return null;
    if (value.isOfBase()) return value.value;
    recomputeValues(document, state);
    return (valueOf(state, target, namespace, local_name) orelse return null).value;
}

fn valueOf(state: *const DocumentState, target: *runtime.Instance, namespace: ?[]const u8, local_name: []const u8) ?*const AnimatedValue {
    for (entriesOf(AnimatedValue, state.values.items, target)) |*value| {
        if (optionalEql(value.namespace, namespace) and std.mem.eql(u8, value.local_name, local_name)) return value;
    }
    return null;
}

/// The entries of `items` whose target is `element`. The style engine asks it
/// for every SVG element that it matches, a page's animated ones among them.
fn entriesOf(comptime T: type, items: []T, element: *runtime.Instance) []T {
    const range = std.sort.equalRange(T, items, @intFromPtr(element), struct {
        fn order(address: usize, item: T) std.math.Order {
            return std.math.order(address, @intFromPtr(item.target.instance));
        }
    }.order);
    const found = items[range[0]..range[1]];
    // Another element's, whose place it has now.
    return if (found.len != 0 and !found[0].target.isLive()) found[0..0] else found;
}

fn optionalEql(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

/// The attribute an animation element's attributeName names (SVG Animations
/// 2 2.6): a prefix resolves in the animation element's scope; a name that
/// is no QName, or whose prefix resolves to nothing, names none.
const AttributeName = struct { namespace: ?[]u8, local_name: []const u8 };

fn resolveAttributeName(allocator: Allocator, element: *runtime.Instance, attribute_name: []const u8) ?AttributeName {
    if (attribute_name.len == 0) return null;
    const colon = std.mem.indexOfScalar(u8, attribute_name, ':') orelse return .{ .namespace = null, .local_name = attribute_name };
    const prefix = attribute_name[0..colon];
    const local = attribute_name[colon + 1 ..];
    if (prefix.len == 0 or local.len == 0 or std.mem.indexOfScalar(u8, local, ':') != null) return null;
    var namespace = (interfaces.Node.call_lookupNamespaceURI(element, runtime.DOMString.initInterned(prefix)) catch return null) orelse return null;
    defer namespace.deinit(element.ctx.allocator);
    if (namespace.asSlice().len == 0) return null;
    const owned = allocator.dupe(u8, namespace.asSlice()) catch return null;
    return .{ .namespace = owned, .local_name = local };
}

/// One CSS property an animation sets, before the blocks are built:
/// borrowed from the animation element's attributes for the computation.
const CssCandidate = struct {
    target: *runtime.Instance,
    property: []const u8,
    /// The specified value; unused for a computed layer.
    value: []const u8,
    source: *TimedElement,
    time: Time,
    /// An <animate> whose value is computed on the target (css_values.zig).
    computed: bool = false,
};

fn recomputeValues(document: *runtime.Instance, state: *DocumentState) void {
    const allocator = document.ctx.allocator;
    for (state.values.items) |*value| value.deinit(allocator);
    state.values.clearRetainingCapacity();
    for (state.styles.items) |*style| style.block.deinit();
    state.styles.clearRetainingCapacity();
    state.computed.clearRetainingCapacity();
    state.motions.clearRetainingCapacity();
    state.values_dirty = false;
    var attribute_candidates: std.ArrayListUnmanaged(AttributeCandidate) = .empty;
    defer {
        for (attribute_candidates.items) |candidate| if (candidate.namespace) |ns| allocator.free(ns);
        attribute_candidates.deinit(allocator);
    }
    var css_candidates: std.ArrayListUnmanaged(CssCandidate) = .empty;
    defer css_candidates.deinit(allocator);
    var motion_candidates: std.ArrayListUnmanaged(MotionCandidate) = .empty;
    defer motion_candidates.deinit(allocator);
    for (state.timelines.items) |link| {
        if (!link.isLive()) continue;
        const timeline = timelineOf(link.instance, false) orelse continue;
        const container = &timeline.container;
        if (container.document_order_dirty) numberInTreeOrder(link.instance, container);
        const time = container.latest_update_time;
        for (container.elements.items) |timed_element| {
            if (!timed_element.isContributing(time)) continue;
            const animation = AnimationState.fromTimed(timed_element);
            const target = targetElement(animation) orelse continue;
            const view = element_data.of(animation.element) orelse continue;
            const kind = kindOf(view.name.local_name) orelse continue;
            if (kind == .animate_motion) {
                motion_candidates.append(allocator, .{ .target = target, .source = timed_element, .time = time }) catch {};
                continue;
            }
            const attribute_name = view.findValue(null, "attributeName") orelse continue;
            // SVG Animations 2 2.6: "the implementation must first search
            // through the list of CSS properties for a matching property
            // name" - the properties an SVG element's presentation
            // attributes name (Blink SVGElement::CssPropertyIdForSVGAttributeName;
            // Gecko SMILCSSProperty::IsPropertyAnimatable). <animateTransform>
            // animates the transform list itself (2.16): its value is the
            // attribute's, read by animVal, and declared as the property's
            // (buildStyles).
            const target_name = svgName(target) orelse continue;
            if (kind != .animate_transform and std.mem.indexOfScalar(u8, attribute_name, ':') == null and
                css.svg_presentation.lookup(svg_namespace, target_name, attribute_name) != null)
            {
                // "Remove animation support of transform attribute with
                // animate and set elements" (CSS Transforms 1, changes):
                // <animateTransform> alone animates one, in every browser.
                if (isTransform(attribute_name)) continue;
                var candidate: CssCandidate = .{ .target = target, .property = attribute_name, .value = "", .source = timed_element, .time = time };
                switch (kind) {
                    // <set>: the value is its 'to' attribute (SVG Animations 2 2.14).
                    .set => candidate.value = view.findValue(null, "to") orelse continue,
                    .animate => switch (animateCssValue(allocator, view, timed_element, time, target, target_name, attribute_name)) {
                        .none => continue,
                        .value => |value| candidate.value = value,
                        .computed => candidate.computed = true,
                    },
                    else => invariant.fail(@src(), "only set and animate reach the CSS candidates"),
                }
                css_candidates.append(allocator, candidate) catch continue;
                // SVG 2's geometry properties are also SVG DOM lengths
                // (SVGRectElement.x, SVGCircleElement.r, ...): their animVal
                // is the animation's value in that type, units and all, as
                // Blink's is (an SVGAnimatedLength whose value the
                // presentation style maps: SVGAnimatedPropertyBase::
                // HasPresentationAttributeMapping), so they get an attribute
                // sandwich too, which only the SVG DOM reads.
                if (geometryLength(attribute_name)) {
                    attribute_candidates.append(allocator, .{
                        .target = target,
                        .target_name = target_name,
                        .namespace = null,
                        .local_name = attribute_name,
                        .animation = animation.element,
                        .kind = kind,
                        .source = timed_element,
                        .time = time,
                    }) catch {};
                }
                continue;
            }
            const name = resolveAttributeName(allocator, animation.element, attribute_name) orelse continue;
            attribute_candidates.append(allocator, .{
                .target = target,
                .target_name = target_name,
                .namespace = name.namespace,
                .local_name = name.local_name,
                .animation = animation.element,
                .kind = kind,
                .source = timed_element,
                .time = time,
            }) catch {
                if (name.namespace) |ns| allocator.free(ns);
                continue;
            };
        }
    }
    foldAttributes(allocator, state, attribute_candidates.items);
    orderMotions(allocator, state, motion_candidates.items);
    const specified = splitComputed(allocator, state, css_candidates.items);
    var declared: std.ArrayListUnmanaged(Declared) = .empty;
    defer declared.deinit(allocator);
    for (specified) |candidate| declared.append(allocator, .{ .target = candidate.target, .property = candidate.property, .value = candidate.value }) catch break;
    for (state.values.items, 0..) |*value, index| {
        if (value.namespace != null or !isTransform(value.local_name)) continue;
        declared.append(allocator, .{ .target = value.target.instance, .property = value.local_name, .value = value.value, .transform = index }) catch break;
    }
    sorting.stable(Declared, declared.items, {}, struct {
        fn lessThan(_: void, a: Declared, b: Declared) bool {
            return @intFromPtr(a.target) < @intFromPtr(b.target);
        }
    }.lessThan);
    buildStyles(document, state, declared.items);
}

/// An <animateMotion> that contributes, before they are in order.
const MotionCandidate = struct { target: *runtime.Instance, source: *TimedElement, time: Time };

fn orderMotions(allocator: Allocator, state: *DocumentState, candidates: []MotionCandidate) void {
    sorting.stable(MotionCandidate, candidates, {}, struct {
        fn lessThan(_: void, a: MotionCandidate, b: MotionCandidate) bool {
            if (a.target != b.target) return @intFromPtr(a.target) < @intFromPtr(b.target);
            return b.source.isHigherPriorityThan(a.source, a.time);
        }
    }.lessThan);
    for (candidates) |candidate| {
        const progress = candidate.source.calculateProgress(candidate.time);
        state.motions.append(allocator, .{
            .target = Link.to(candidate.target),
            .animation = Link.to(AnimationState.fromTimed(candidate.source).element),
            .moment = .{ .fraction = progress.fraction, .repeat = progress.repeat },
        }) catch return;
    }
}

/// Whether a motion moves any element of `document` now.
pub fn hasMotions(document: *runtime.Instance) bool {
    const state = documentState(document, false) orelse return false;
    if (state.timelines.items.len == 0) return false;
    if (state.values_dirty) recomputeValues(document, state);
    return state.motions.items.len != 0;
}

/// The motions that move `element` of `document`, the lowest priority first: BORROWED until the animations next change.
pub fn motionsOf(document: *runtime.Instance, element: *runtime.Instance) []const MotionLayer {
    const state = documentState(document, false) orelse return &.{};
    return entriesOf(MotionLayer, state.motions.items, element);
}

/// What the attributes of `layer`'s element say, but for its path (motion.Attributes): BORROWED from them.
pub fn motionAttributes(layer: MotionLayer) ?motion.Attributes {
    if (!layer.animation.isLive()) return null;
    const view = element_data.of(layer.animation.instance) orelse return null;
    const state = stateOf(layer.animation.instance) orelse return null;
    return .{
        .spec = valueAttributes(view),
        .key_points = view.findValue(null, "keyPoints"),
        .rotate = view.findValue(null, "rotate"),
        .simple_duration_indefinite = state.timed.simpleDuration().isIndefinite(),
    };
}

/// Whether `name` is a presentation attribute of the transform property.
fn isTransform(name: []const u8) bool {
    const value_type = attribute_types.ofCssProperty(name) orelse return false;
    return value_type == .transform_list;
}

/// The class that selectors match on each animation's target is what its
/// animations come to (`DocumentState.values`), and its attribute's where they
/// come to nothing (GitHub #140). "class" is no presentation attribute: what
/// is animated is the attribute, and its animated value is what the element
/// uses. All three browsers match selectors on it, and leave the attribute to
/// those who read the attribute: getAttribute(), classList, className.baseVal
/// and an attribute selector (Blink SVGElement::SvgAttributeChanged gives
/// ClassAttributeChanged the current value, as WebKit's svgAttributeChanged
/// does; Gecko Element::DoGetClasses asks GetAnimatedClassName).
///
/// Given at a frame, a seek and a script's begin and end, when no style is
/// being resolved and no query runs; an animation's removal is told at once.
fn giveClasses(document: *runtime.Instance, state: *DocumentState) void {
    state.classes_dirty = false;
    const allocator = document.ctx.allocator;
    var given: std.ArrayListUnmanaged(Link) = .empty;
    for (state.values.items) |*value| {
        if (value.namespace != null or !std.mem.eql(u8, value.local_name, "class") or !value.target.isLive()) continue;
        given.append(allocator, value.target) catch break;
        giveClass(value.target.instance, value.value);
    }
    // Both lists are in the order of the elements' addresses.
    var next: usize = 0;
    for (state.classes.items) |link| {
        if (!link.isLive()) continue;
        while (next < given.items.len and @intFromPtr(given.items[next].instance) < @intFromPtr(link.instance)) next += 1;
        if (next < given.items.len and given.items[next].instance == link.instance) continue;
        giveClass(link.instance, null);
    }
    state.classes.deinit(allocator);
    state.classes = given;
}

/// Selectors match the class `text` on `element` from now on; null: its class
/// attribute's. The styles, the collections and the queries that read the one
/// before are told, as when the attribute changes.
fn giveClass(element: *runtime.Instance, text: ?[]const u8) void {
    const view = element_data.of(element) orelse return;
    const scope = view.scope;
    const id: ?attribute_values.ValueId = if (text) |bytes| attribute_values.intern(scope, bytes) catch return else null;
    defer if (id) |held| attribute_values.release(scope, held);
    if (id) |given| {
        if (view.hasAnimatedClass() and view.classId() == given) return;
    } else if (!view.hasAnimatedClass()) return;
    const old: attribute_values.Hold = .take(scope, view.classId());
    defer old.end();
    const data: *element_data.ElementData = @constCast(view.data);
    data.animateClass(scope, id) catch return;
    const new = view.classId();
    if (new == old.id) return;
    refcount.animatedClassChanged(element);
    style_engine.animatedClassChanged(instance_bridge.getNodeBase(element) orelse return, old.id, new);
}

/// One declaration of the override style: a specified value, by the
/// presentation attribute that takes it. Its strings are borrowed from the
/// animation elements' attributes and from `DocumentState.values`.
const Declared = struct {
    target: *runtime.Instance,
    property: []const u8,
    value: []const u8,
    /// A transform list that animations gave (`AnimatedStyle.transform`).
    transform: ?usize = null,
};

/// SVG 2's geometry properties (geometry.html) that the SVG DOM reflects as
/// lengths: x, y, width, height (rect, svg, image, foreignObject, use), cx,
/// cy, r (circle, ellipse), rx, ry (rect, ellipse).
fn geometryLength(name: []const u8) bool {
    const names = [_][]const u8{ "x", "y", "width", "height", "cx", "cy", "r", "rx", "ry" };
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// One SVG attribute an animation sets, before the sandwiches are folded:
/// its strings borrowed from the target's and the animation element's
/// attributes (no attribute changes during recomputeValues), `namespace`
/// OWNED.
const AttributeCandidate = struct {
    target: *runtime.Instance,
    target_name: []const u8,
    namespace: ?[]u8,
    local_name: []const u8,
    /// The <set>, <animate> or <animateTransform> element.
    animation: *runtime.Instance,
    kind: Kind,
    source: *TimedElement,
    time: Time,

    fn sameAttribute(a: AttributeCandidate, b: AttributeCandidate) bool {
        return a.target == b.target and optionalEql(a.namespace, b.namespace) and std.mem.eql(u8, a.local_name, b.local_name);
    }
};

/// Each (target, attribute)'s sandwich (SMIL Animation 3.5), folded into
/// `state.values`: grouped in place by a sort on target, attribute and then
/// priority, ascending - the order splitComputed gives the CSS property
/// layers.
fn foldAttributes(allocator: Allocator, state: *DocumentState, candidates: []AttributeCandidate) void {
    sorting.stable(AttributeCandidate, candidates, {}, struct {
        fn lessThan(_: void, a: AttributeCandidate, b: AttributeCandidate) bool {
            if (a.target != b.target) return @intFromPtr(a.target) < @intFromPtr(b.target);
            const by_namespace = std.mem.order(u8, a.namespace orelse "", b.namespace orelse "");
            if (by_namespace != .eq) return by_namespace == .lt;
            const by_name = std.mem.order(u8, a.local_name, b.local_name);
            if (by_name != .eq) return by_name == .lt;
            return b.source.isHigherPriorityThan(a.source, a.time);
        }
    }.lessThan);
    var start: usize = 0;
    while (start < candidates.len) {
        var end = start + 1;
        while (end < candidates.len and candidates[end].sameAttribute(candidates[start])) end += 1;
        foldAttribute(allocator, state, candidates[start..end]) catch {};
        start = end;
    }
}

/// One attribute's sandwich, lowest priority first (SMIL Animation 3.5),
/// over the attribute's base value - its text, or none when it is absent
/// (Blink SVGAnimateElement::ResetAnimatedType reads the base value the
/// same way): a <set> replaces the layers below with its value; an
/// <animate> or <animateTransform> gives its value over them (to-, by- and
/// additive animation combine with the layer below, 3.2.2 and 3.3.6); a
/// layer with no effect leaves them. The top's value is the attribute's
/// animated value.
fn foldAttribute(allocator: Allocator, state: *DocumentState, layers: []const AttributeCandidate) Allocator.Error!void {
    const first = layers[0];
    // Held: script may give the attribute another value while the animated
    // one stands (AnimatedValue.isOfBase).
    var held: ?attribute_values.Hold = blk: {
        const data = element_data.of(first.target) orelse break :blk null;
        const index = data.indexOfAttribute(first.namespace, first.local_name) orelse break :blk null;
        break :blk attribute_values.Hold.take(data.scope, data.valueIdAt(index) orelse break :blk null);
    };
    defer if (held) |hold| hold.end();
    const base: ?[]const u8 = if (held) |hold| hold.bytes() else null;
    var current: ?[]u8 = null;
    defer if (current) |c| allocator.free(c);
    for (layers) |layer| {
        const below: ?[]const u8 = current orelse base;
        const next = (try layerValue(allocator, layer, below)) orelse continue;
        if (current) |c| allocator.free(c);
        current = next;
    }
    const value = current orelse return;
    const local_copy = try allocator.dupe(u8, first.local_name);
    errdefer allocator.free(local_copy);
    const namespace_copy: ?[]u8 = if (first.namespace) |ns| try allocator.dupe(u8, ns) else null;
    errdefer if (namespace_copy) |ns| allocator.free(ns);
    try state.values.append(allocator, .{ .target = Link.to(first.target), .namespace = namespace_copy, .local_name = local_copy, .value = value, .base = held });
    current = null;
    held = null;
}

/// One layer's value over `below` (the layer below's value, or the base
/// value), OWNED; null when the layer has no effect.
fn layerValue(allocator: Allocator, layer: AttributeCandidate, below: ?[]const u8) Allocator.Error!?[]u8 {
    const view = element_data.of(layer.animation) orelse return null;
    switch (layer.kind) {
        // <set>: the value is its 'to' attribute (SVG Animations 2 2.14).
        .set => return try allocator.dupe(u8, view.findValue(null, "to") orelse return null),
        .animate => {
            const value_type = attribute_types.ofAttribute(layer.target_name, layer.namespace, layer.local_name) orelse
                (if (layer.namespace == null and geometryLength(layer.local_name)) attribute_types.Type.length else return null);
            switch (value_type) {
                .string, .enumeration, .boolean => {
                    const value = animateAttributeValue(allocator, view, layer.source, layer.time, layer.target_name, layer.namespace, layer.local_name) orelse return null;
                    return try allocator.dupe(u8, value);
                },
                else => {},
            }
            // A typed attribute (dom.svg_animation_values): its values
            // parsed, combined and written in its own type, lengths in the
            // target's context and the attribute's direction - Blink
            // SVGAnimateElement::CalculateAnimationValue through each SVG
            // property type's CalculateAnimatedValue (SVGLength::
            // CalculateAnimatedValue: the "from" length in the "to" one's
            // unit).
            var function = animationFunction(allocator, view, layer.source, value_type.supportsAddition()) orelse return null;
            defer function.deinit();
            const progress = layer.source.calculateProgress(layer.time);
            return svg_animation_values.animateValue(allocator, value_type, &function, progress.fraction, progress.repeat, below, .{
                .element = layer.target,
                .direction = svg_lengths.directionOf(layer.local_name),
            });
        },
        .animate_transform => {
            // <animateTransform> animates a transform list attribute only
            // (2.16): transform, gradientTransform, patternTransform.
            const value_type = attribute_types.ofAttribute(layer.target_name, layer.namespace, layer.local_name) orelse return null;
            if (value_type != .transform_list) return null;
            var function = animationFunction(allocator, view, layer.source, true) orelse return null;
            defer function.deinit();
            const progress = layer.source.calculateProgress(layer.time);
            return svg_animation_values.animateTransformValue(allocator, view.findValue(null, "type"), &function, progress.fraction, progress.repeat, below);
        },
        // It has no attribute to give a value to.
        .animate_motion => return null,
    }
}

/// Every (target, property) with a computed layer moves its whole sandwich
/// to `state.computed`, lowest priority first (SMIL Animation 3.5: "Each
/// additive animation adds its effect to the result of all sandwich layers
/// below"); every other keeps its highest-priority specified value, as
/// before. Returns the specified candidates, kept in `candidates`' storage.
fn splitComputed(allocator: Allocator, state: *DocumentState, candidates: []CssCandidate) []CssCandidate {
    var specified: usize = 0;
    var start: usize = 0;
    // Group by (target, property) in place: a stable sort by target address,
    // property, then priority, ascending.
    sorting.stable(CssCandidate, candidates, {}, struct {
        fn lessThan(_: void, a: CssCandidate, b: CssCandidate) bool {
            if (a.target != b.target) return @intFromPtr(a.target) < @intFromPtr(b.target);
            const order = std.mem.order(u8, a.property, b.property);
            if (order != .eq) return order == .lt;
            return b.source.isHigherPriorityThan(a.source, a.time);
        }
    }.lessThan);
    while (start < candidates.len) {
        var end = start + 1;
        while (end < candidates.len and candidates[end].target == candidates[start].target and std.mem.eql(u8, candidates[end].property, candidates[start].property)) end += 1;
        const group = candidates[start..end];
        const any_computed = for (group) |c| {
            if (c.computed) break true;
        } else false;
        if (any_computed) {
            for (group) |c| {
                const animation = AnimationState.fromTimed(c.source);
                const progress = c.source.calculateProgress(c.time);
                state.computed.append(allocator, .{
                    .target = Link.to(c.target),
                    .animation = Link.to(animation.element),
                    .property = c.property,
                    .fixed = if (c.computed) null else c.value,
                    .fraction = progress.fraction,
                    .repeat = progress.repeat,
                }) catch {};
            }
        } else {
            // The highest priority is the group's last.
            candidates[specified] = group[group.len - 1];
            specified += 1;
        }
        start = end;
    }
    return candidates[0..specified];
}

// ============================================================================
// <animate>'s value (SMIL Animation 3.2.2-3.2.3; animation_function.zig)
// ============================================================================

/// The animation function the animation value attributes of `view` (an
/// <animate> element) describe, for a target type with or without addition;
/// null when the animation has no effect (SMIL Animation 3.4).
fn animationFunction(allocator: Allocator, view: anytype, timed_element: *const TimedElement, supports_addition: bool) ?animation_function.Function {
    return animation_function.Function.init(allocator, valueAttributes(view), .{
        .supports_addition = supports_addition,
        .simple_duration_indefinite = timed_element.simpleDuration().isIndefinite(),
    }) catch null;
}

/// The animation value and addition attributes of an animation element, BORROWED from them.
fn valueAttributes(view: anytype) animation_function.Spec {
    return .{
        .values = view.findValue(null, "values"),
        .from = view.findValue(null, "from"),
        .to = view.findValue(null, "to"),
        .by = view.findValue(null, "by"),
        .calc_mode = view.findValue(null, "calcMode"),
        .key_times = view.findValue(null, "keyTimes"),
        .key_splines = view.findValue(null, "keySplines"),
        .additive = view.findValue(null, "additive"),
        .accumulate = view.findValue(null, "accumulate"),
    };
}

/// The animation value and addition attributes (SVG Animations 2 2.10, 2.11).
const value_attribute_names = [_][]const u8{ "values", "from", "to", "by", "calcMode", "keyTimes", "keySplines", "additive", "accumulate" };

/// A value chosen, never computed: the strings are the animation element's.
const DiscreteOps = struct {
    pub fn interpolate(_: DiscreteOps, a: []const u8, b: []const u8, t: f64) ![]const u8 {
        return if (t < 1) a else b;
    }
    pub fn add(_: DiscreteOps, underlying: []const u8, value: []const u8) ![]const u8 {
        _ = underlying;
        return value;
    }
    pub fn accumulate(_: DiscreteOps, value: []const u8, last: []const u8, count: u32) ![]const u8 {
        _ = last;
        _ = count;
        return value;
    }
    pub fn zero(_: DiscreteOps, like: []const u8) ![]const u8 {
        return like;
    }
    pub fn retain(_: DiscreteOps, v: []const u8) []const u8 {
        return v;
    }
    pub fn release(_: DiscreteOps, v: []const u8) void {
        _ = v;
    }
};

/// The value of a discrete animation function at `time`: the value string
/// its sample falls on (borrowed from the animation element's attributes),
/// or null for a to-animation's first half, which is the underlying value
/// (SVG Animations 2 2.10) - no contribution, so the lower layers of the
/// sandwich show.
fn discreteValue(function: *const animation_function.Function, timed_element: *const TimedElement, time: Time) ?[]const u8 {
    // The fraction of the simple duration and the iteration, frozen at the
    // active end (SMIL Animation 3.3.5), f(0) for an indefinite simple
    // duration (3.2.2).
    const progress = timed_element.calculateProgress(time);
    const sample = function.sample(progress.fraction, null);
    return animation_function.effectValue([]const u8, DiscreteOps{}, function, function.values.items, sample, progress.repeat, null) catch null;
}

/// <animate> of SVG attribute (`namespace`, `local_name`) of a `target_name`
/// element: its value at `time`, or null when it contributes none. The
/// attribute's type (attribute_types) decides: a string, enumeration or
/// boolean has no addition and animates discretely (SMIL Animation 3.2.3).
fn animateAttributeValue(allocator: Allocator, view: anytype, timed_element: *const TimedElement, time: Time, target_name: []const u8, namespace: ?[]const u8, local_name: []const u8) ?[]const u8 {
    const value_type = attribute_types.ofAttribute(target_name, namespace, local_name) orelse return null;
    switch (value_type) {
        .string, .enumeration, .boolean => {},
        // Every typed attribute's value is dom.svg_animation_values'
        // (layerValue).
        else => return null,
    }
    var function = animationFunction(allocator, view, timed_element, false) orelse return null;
    defer function.deinit();
    // SMIL Animation 3.2.2: "If any values ... are not legal, the animation
    // will have no effect." A boolean is "true" or "false" (SVG 2
    // types.html, <boolean>).
    // An enumeration's are its keywords, matched literally (SVG 2 types.html
    // #InvalidValues; dom.svg_enumerations), as Blink's SVGEnumeration::
    // SetValueAsString and Gecko's SVGAnimatedEnumeration::SMILEnum::
    // ValueFromString refuse any other: no effect then. Golden rule 2's
    // majority (probes 2026-12-02, patternUnits="userSpaceOnUse" with
    // values="objectBoundingBox;bogus" at 1 s of 4: Chrome 157 and Firefox 1,
    // the base value; Safari 27.0 2, the first value applied; ruling
    // smil2-11). This differs from a CSS keyword property's illegal value
    // (animateCssValue, ruling smil2-6: Safari's behaviour, decided mechanism
    // by mechanism), because there the three probes split three ways and
    // here two browsers agree.
    if (value_type == .boolean) {
        for (function.values.items) |value| {
            if (!std.mem.eql(u8, value, "true") and !std.mem.eql(u8, value, "false")) return null;
        }
    }
    if (value_type == .enumeration and namespace == null) {
        if (attribute_types.enumerationOf(target_name, local_name)) |keywords| {
            for (function.values.items) |value| {
                const known = for (keywords.keywords) |keyword| {
                    if (std.mem.eql(u8, keyword.name, value)) break true;
                } else false;
                if (!known) return null;
            }
        }
    }
    return discreteValue(&function, timed_element, time);
}

/// <animate> of CSS property `property` (SVG Animations 2 2.6) on `target`:
/// its value at `time` for the override style, or null when it contributes
/// none. The property's type is Chrome's and Safari's (attribute_types.
/// ofCssProperty, ruling smil2-2): a keyword property animates discretely.
const CssContribution = union(enum) {
    none,
    /// A specified value for the override block.
    value: []const u8,
    /// Computed on the target by the style engine (computedOverrideBlock).
    computed,
};

fn animateCssValue(allocator: Allocator, view: anytype, timed_element: *const TimedElement, time: Time, target: *runtime.Instance, target_name: []const u8, property: []const u8) CssContribution {
    const value_type = attribute_types.ofCssProperty(property) orelse return .none;
    // <animateTransform> alone animates a transform (SVG Animations 2 2.16).
    if (value_type == .transform_list) return .none;
    const additive_type = value_type.supportsAddition();
    var function = animationFunction(allocator, view, timed_element, additive_type) orelse return .none;
    defer function.deinit();
    // A color, number, length, length list or path: its values are computed
    // on the target (css_values.zig), and an illegal one gives the whole
    // animation no effect (SMIL Animation 3.2.2), as in all three browsers
    // (svg/animations/svgcolor-animation-invalid-value-1.html passes in
    // Chrome, Firefox and Safari) - computedOverrideBlock checks them.
    if (additive_type) return .computed;
    // A keyword property: each value on its own. SMIL Animation 3.2.2 has one
    // illegal value make the whole animation have no effect; the browsers
    // split three ways (probes 2026-12-02, stroke-linecap="butt" with
    // values="round;nonsense" dur=4s, at 1 s / 3 s: Chrome 157 round/round,
    // Safari 27.0 round/butt, Firefox butt/butt). Golden rule 2's
    // no-majority case, mechanism by mechanism (ruling smil2-6): (a) the
    // legal values still apply - Chrome and Safari; (b) an illegal value's
    // own period contributes nothing, the underlying value showing - Safari
    // and Firefox. Together that is Safari's behaviour.
    const value = discreteValue(&function, timed_element, time) orelse return .none;
    if (!cssValueParses(allocator, target, target_name, property, value)) return .none;
    return .{ .value = value };
}

/// Whether `value` parses as the presentation attribute `property` of
/// `target` would (SVG 2 6.6: a property value, attribute syntax).
fn cssValueParses(allocator: Allocator, target: *runtime.Instance, target_name: []const u8, property: []const u8, value: []const u8) bool {
    var context = resource_loading.inlineParseContext(target, allocator, false, value) catch return false;
    defer context.deinit();
    var assignments: std.ArrayList(css.properties.Assignment) = .empty;
    defer {
        for (assignments.items) |a| a.value.release();
        assignments.deinit(allocator);
    }
    return css.svg_presentation.parse(context.options(), svg_namespace, target_name, property, value, &assignments) catch false;
}

/// Each target's override style block, from what its animations declare.
///
/// An animated transform list is among them: "transform" is the name of a CSS
/// property, so the animation of it is the property's (SVG Animations 2 2.6),
/// over the style sheets' and the style attribute's normal declarations, as an
/// animated fill is. gradientTransform and patternTransform are presentation
/// attributes of the same property (CSS Transforms 1 6.1) and go the same way.
/// Firefox 162 does it (SVGElement::DidAnimateTransformList sets the SMIL
/// override style); Chrome 160 gives the property the animated value at the
/// presentation attribute's level, where a rule of the page's stops the
/// animation; Safari's computed transform has neither the attribute nor the
/// animation.
///
/// `candidates` are in the order of their targets' addresses.
fn buildStyles(document: *runtime.Instance, state: *DocumentState, candidates: []const Declared) void {
    const allocator = document.ctx.allocator;
    var assignments: std.ArrayList(css.properties.Assignment) = .empty;
    defer assignments.deinit(allocator);
    for (candidates) |candidate| {
        const target_name = svgName(candidate.target) orelse continue;
        const property = css.svg_presentation.lookup(svg_namespace, target_name, candidate.property) orelse continue;
        const count = state.styles.items.len;
        if (count == 0 or state.styles.items[count - 1].target.instance != candidate.target) {
            state.styles.append(allocator, .{ .target = Link.to(candidate.target), .block = css.declarations.DeclarationBlock.init(allocator) }) catch continue;
        }
        const style = &state.styles.items[state.styles.items.len - 1];
        if (candidate.transform) |index| style.transform = index;
        // The value parses as the presentation attribute's would (SVG 2
        // 6.6: a property value, attribute syntax).
        var context = resource_loading.inlineParseContext(candidate.target, allocator, false, candidate.value) catch continue;
        defer context.deinit();
        assignments.clearRetainingCapacity();
        const parsed = css.svg_presentation.parse(context.options(), svg_namespace, target_name, candidate.property, candidate.value, &assignments) catch continue;
        defer for (assignments.items) |a| a.value.release();
        if (!parsed) continue;
        _ = style.block.setValidatedProperty(property, assignments.items) catch {};
    }
    tellStyles(document, state, candidates);
}

/// What the animations gave a target's style, as a number: another one, another
/// style.
const Told = struct {
    target: Link,
    signature: u64,

    fn address(self: Told) usize {
        return @intFromPtr(self.target.instance);
    }
};

/// The style engine is told of each target whose style has something else of the
/// animations' than when it was last told, or has nothing of theirs any more: a
/// sample changes the style of its target, and of what inherits from it, and of
/// nothing else. Blink's SmilAnimateUpdate::Apply marks the target alone
/// (SetNeedsStyleRecalc, kLocalStyleChange), and so do Gecko's
/// SMILAnimationController::PreTraverseInSubtree (RESTYLE_SMIL) and WebKit's
/// SVGAttributeAnimator::applyAnimatedStylePropertyChange (invalidateStyle).
///
/// `candidates` and `state.computed` are in the order of their targets'
/// addresses.
fn tellStyles(document: *runtime.Instance, state: *DocumentState, candidates: []const Declared) void {
    const allocator = document.ctx.allocator;
    var before = state.told;
    defer before.deinit(allocator);
    state.told = .empty;
    const engine = style_hooks.engineOf(document) orelse return;
    var declared: usize = 0;
    var layered: usize = 0;
    while (declared < candidates.len or layered < state.computed.items.len) {
        const target = first: {
            const own = if (declared < candidates.len) candidates[declared].target else break :first state.computed.items[layered].target.instance;
            const other = if (layered < state.computed.items.len) state.computed.items[layered].target.instance else break :first own;
            break :first if (@intFromPtr(own) <= @intFromPtr(other)) own else other;
        };
        var hasher = std.hash.Wyhash.init(0x534d_494c);
        while (declared < candidates.len and candidates[declared].target == target) : (declared += 1) {
            hasher.update(candidates[declared].property);
            hasher.update(&.{0});
            hasher.update(candidates[declared].value);
            hasher.update(&.{0});
        }
        while (layered < state.computed.items.len and state.computed.items[layered].target.instance == target) : (layered += 1) state.computed.items[layered].hash(&hasher);
        // Without room for one, every style is made again, now and at the next sample.
        state.told.append(allocator, .{ .target = Link.to(target), .signature = hasher.final() }) catch {
            state.told.clearRetainingCapacity();
            return engine.animatedOverrideStyleChanged();
        };
    }
    var was: usize = 0;
    for (state.told.items) |told| {
        while (was < before.items.len and before.items[was].address() < told.address()) : (was += 1) tell(engine, document, before.items[was]);
        if (was < before.items.len and before.items[was].address() == told.address()) {
            defer was += 1;
            // Another element may have the place of one that is gone.
            if (before.items[was].target.isLive() and before.items[was].signature == told.signature) continue;
        }
        tell(engine, document, told);
    }
    for (before.items[was..]) |gone| tell(engine, document, gone);
}

fn tell(engine: *@import("../style/engine.zig").StyleEngine, document: *runtime.Instance, told: Told) void {
    if (!told.target.isLive()) return;
    engine.animatedDeclarationsChanged(document, instance_bridge.getNodeBase(told.target.instance) orelse return);
}

/// Before styles are read: the values are those of the animations as they are,
/// and of the attributes that they add to, and what they declare has re-keyed the
/// styles where it is another thing (`buildStyles`). Whether they declare any.
pub fn settle(document: *runtime.Instance) bool {
    const state = documentState(document, false) orelse return false;
    for (state.styles.items) |style| {
        if (state.values_dirty) break;
        if (style.transform) |index| state.values_dirty = !state.values.items[index].isOfBase();
    }
    if (state.values_dirty) recomputeValues(document, state);
    return state.styles.items.len != 0 or state.computed.items.len != 0;
}

/// The override style of `element` (an SVG element of `document`) from
/// its SVG animations, or null. BORROWED until the animations next change.
pub fn animatedStyleBlock(document: *runtime.Instance, element: *runtime.Instance) ?*const css.declarations.DeclarationBlock {
    const state = documentState(document, false) orelse return null;
    if (!areCurrent(state, element)) recomputeValues(document, state);
    const styles = entriesOf(AnimatedStyle, state.styles.items, element);
    if (styles.len == 0 or styles[0].block.length() == 0) return null;
    return &styles[0].block;
}

/// Whether the values are those of the animations as they are, and of
/// `element`'s transform attribute as it is.
fn areCurrent(state: *const DocumentState, element: *runtime.Instance) bool {
    if (state.values_dirty) return false;
    for (entriesOf(AnimatedStyle, state.styles.items, element)) |style| {
        if (style.transform) |index| return state.values.items[index].isOfBase();
    }
    return true;
}

/// Whether `element` (an SVG element of `document`) has a CSS property
/// animation whose values are computed on it: the style engine then folds
/// computedOverrideBlock over its style without SMIL.
pub fn hasComputedEffects(document: *runtime.Instance, element: *runtime.Instance) bool {
    const state = documentState(document, false) orelse return false;
    if (!areCurrent(state, element)) recomputeValues(document, state);
    return entriesOf(ComputedLayer, state.computed.items, element).len != 0;
}

/// The computed values `element`'s CSS property animations give, as a
/// declaration block for the override style (SVG Animations 2 2.6), OWNED;
/// null when none applies. `underlying` is the element's style without SMIL
/// (the sandwich's bottom layer, SMIL Animation 3.5; Gecko
/// SMILCSSProperty::GetBaseValue); `cascader` computes a value as declared on
/// the element (Web Animations 1 5.3.2 "compute a property value", the
/// style engine's AboveCascade) - inherit, currentcolor and em mean what they
/// mean on the target (Gecko SMILCSSValueType::ValueFromString through the
/// element's style).
pub fn computedOverrideBlock(allocator: Allocator, document: *runtime.Instance, element: *runtime.Instance, underlying: *const css.computed_style.ComputedStyle, cascader: effect_stack.Cascader) Allocator.Error!?css.declarations.DeclarationBlock {
    const state = documentState(document, false) orelse return null;
    if (state.values_dirty) recomputeValues(document, state);
    const target_name = svgName(element) orelse return null;
    var block = css.declarations.DeclarationBlock.init(allocator);
    errdefer block.deinit();
    var any = false;
    const layers = entriesOf(ComputedLayer, state.computed.items, element);
    var i: usize = 0;
    while (i < layers.len) {
        // The layers of one property are adjacent, lowest priority first.
        var end = i + 1;
        while (end < layers.len and std.mem.eql(u8, layers[end].property, layers[i].property)) end += 1;
        if (try foldProperty(allocator, element, target_name, layers[i..end], underlying, cascader, &block)) any = true;
        i = end;
    }
    if (!any) {
        block.deinit();
        return null;
    }
    return block;
}

/// One property's sandwich over `underlying`, its result set in `block`.
/// Whether it set one.
fn foldProperty(allocator: Allocator, element: *runtime.Instance, target_name: []const u8, layers: []const ComputedLayer, underlying: *const css.computed_style.ComputedStyle, cascader: effect_stack.Cascader, block: *css.declarations.DeclarationBlock) Allocator.Error!bool {
    const property_name = layers[0].property;
    const property = css.svg_presentation.lookup(svg_namespace, target_name, property_name) orelse return false;
    if (property != .longhand) return false;
    const longhand = property.longhand;
    const value_type = attribute_types.ofCssProperty(property_name) orelse return false;
    const computer: ValueComputer = .{ .allocator = allocator, .element = element, .target_name = target_name, .property_name = property_name, .longhand = longhand, .is_color = value_type == .color, .cascader = cascader };
    const ops: css_values.Ops = .{ .allocator = allocator, .longhand = longhand };
    // The bottom of the sandwich: the underlying value.
    var current: ?css_values.Value = computer.fromStyle(underlying);
    defer if (current) |v| ops.release(v);
    var applied = false;
    for (layers) |layer| {
        if (!layer.animation.isLive()) continue;
        const next: ?css_values.Value = if (layer.fixed) |text|
            // A <set>: its value replaces the layers below.
            try computer.compute(text)
        else
            try animateLayer(allocator, layer, computer, ops, current);
        const value = next orelse continue;
        if (current) |v| ops.release(v);
        current = value;
        applied = true;
    }
    if (!applied) return false;
    const final = try css_values.finish(allocator, longhand, ops.retain(current.?));
    defer final.release();
    const assignment: css.properties.Assignment = .{ .longhand = longhand, .value = .{ .value = final } };
    _ = block.setValidatedProperty(property, &.{assignment}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return false,
    };
    return true;
}

/// An <animate> layer's value over `below` (OWNED), or null when it has no
/// effect: an illegal value (SMIL Animation 3.2.2), or a value that needs an
/// underlying value there is none of.
fn animateLayer(allocator: Allocator, layer: ComputedLayer, computer: ValueComputer, ops: css_values.Ops, below: ?css_values.Value) Allocator.Error!?css_values.Value {
    const view = element_data.of(layer.animation.instance) orelse return null;
    const state = stateOf(layer.animation.instance) orelse return null;
    var function = animationFunction(allocator, view, &state.timed, true) orelse return null;
    defer function.deinit();
    var parsed: std.ArrayListUnmanaged(css_values.Value) = .empty;
    defer {
        for (parsed.items) |v| ops.release(v);
        parsed.deinit(allocator);
    }
    for (function.values.items) |text| {
        const value = (try computer.compute(text)) orelse return null;
        parsed.append(allocator, value) catch |err| {
            ops.release(value);
            return err;
        };
    }
    // calcMode paced (SVG Animations 2 2.8): key times from the distances.
    var paced_buffer: [64]f64 = undefined;
    var distances: [63]f64 = undefined;
    var paced: ?[]const f64 = null;
    if (function.calc_mode == .paced and function.mode == .values and parsed.items.len > 1 and parsed.items.len <= paced_buffer.len) {
        const n = parsed.items.len;
        const all = for (0..n - 1) |k| {
            distances[k] = css_values.distance(parsed.items[k], parsed.items[k + 1]) orelse break false;
        } else true;
        if (all) paced = animation_function.pacedKeyTimes(distances[0 .. n - 1], &paced_buffer);
    }
    const sample = function.sample(layer.fraction, paced);
    return animation_function.effectValue(css_values.Value, ops, &function, parsed.items, sample, layer.repeat, below) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // Values that do not combine: the layer has no effect.
        error.NotCombinable => return null,
    };
}

/// Computes value strings of one property on one element.
const ValueComputer = struct {
    allocator: Allocator,
    element: *runtime.Instance,
    target_name: []const u8,
    property_name: []const u8,
    longhand: css.properties.Longhand,
    is_color: bool,
    cascader: effect_stack.Cascader,

    /// The property's value in `style` as SMIL combines it, OWNED: a color as
    /// one, unless it is none (`fill="none"`).
    fn fromStyle(self: ValueComputer, style: *const css.computed_style.ComputedStyle) css_values.Value {
        const value = style.get(self.longhand);
        if (self.is_color) if (css_values.colorOf(value, style.get(.color))) |color| return color;
        value.retain();
        return .{ .css = value };
    }

    /// `text` parsed as the presentation attribute (SVG Animations 2 2.10:
    /// "parsed using the rules for parsing the attribute") and computed on
    /// the element, OWNED; null when it does not parse.
    fn compute(self: ValueComputer, text: []const u8) Allocator.Error!?css_values.Value {
        var context = resource_loading.inlineParseContext(self.element, self.allocator, false, text) catch return null;
        defer context.deinit();
        var assignments: std.ArrayList(css.properties.Assignment) = .empty;
        defer {
            for (assignments.items) |a| a.value.release();
            assignments.deinit(self.allocator);
        }
        const parsed = css.svg_presentation.parse(context.options(), svg_namespace, self.target_name, self.property_name, text, &assignments) catch return null;
        if (!parsed) return null;
        const property = css.svg_presentation.lookup(svg_namespace, self.target_name, self.property_name) orelse return null;
        var block = css.declarations.DeclarationBlock.init(self.allocator);
        defer block.deinit();
        _ = block.setValidatedProperty(property, assignments.items) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => return null,
        };
        // SMIL values take the document's tree scope (0) for tree-scoped
        // names (a <dashed-function>'s, GH #609). A SMIL animation inside a
        // shadow tree is the open question, should CSS Mixins or SVG ever
        // say its values resolve in the shadow tree.
        const style = try self.cascader.cascadeAbove(self.cascader.context, null, &block, 0);
        defer style.destroy();
        return self.fromStyle(style);
    }
};

/// Compute the animated values now, after a change that moved no tree
/// version (a timeline's update, a seek, a script instance time): a changed
/// override style must re-key the cached styles before the next read, and an
/// element must have its class before the next query.
fn refreshValues(document: *runtime.Instance) void {
    const state = documentState(document, false) orelse return;
    recomputeValues(document, state);
    giveClasses(document, state);
}

/// Number `container`'s elements in tree order (the sandwich's tie-break).
fn numberInTreeOrder(svg: *runtime.Instance, container: *TimeContainer) void {
    container.document_order_dirty = false;
    var index: u32 = 0;
    numberBelow(instance_bridge.getNodeBase(svg) orelse return, &index);
}

/// The animation elements below `root` have the numbers from `index` on, those
/// of what a `use` element shows among them.
fn numberBelow(root: *NodeBase, index: *u32) void {
    var at: ?*NodeBase = root.firstChild();
    while (at) |node| : (at = nextInTree(node, root)) {
        if (node.node_type != 1) continue;
        const element = instanceOf(node) orelse continue;
        if (stateOf(element)) |state| {
            state.timed.document_order_index = index.*;
            index.* += 1;
        } else if (std.mem.eql(u8, svgName(element) orelse continue, "use")) {
            if (svg_use_shadow.presentRootOf(node)) |shown| numberBelow(shown.parent_node.?, index);
        }
    }
}

fn nextInTree(node: *NodeBase, boundary: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var current = node;
    while (current != boundary) {
        if (current.next_sibling) |sibling| return sibling;
        current = current.parent_node orelse return null;
    }
    return null;
}
