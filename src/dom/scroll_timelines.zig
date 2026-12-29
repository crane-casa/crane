//! Scroll and view progress timelines (Scroll-driven Animations 1): what each goes by, and how far it was when it was looked at last.
//!
//! - A script makes one, and an `animation-timeline` with scroll() or view() has one of its own for each animation; what `scroll-timeline` and `view-timeline` name is made when an
//!   animation asks for the name (dom.style.timeline_names). All are ScrollTimeline and ViewTimeline objects, and `Progress` is what their model has beside a document timeline's.
//! - A time is a percentage here, 100 the whole of the timeline: a script reads and writes it as one (animations.times), and what an animation has in seconds is put in
//!   relation to that (animations.timing `within`). Blink and Gecko have a hundred seconds for the whole, for their clocks count in whole microseconds.
//! - It is looked at once in each frame that something may have moved it, before the animations are (animations.registry `sampleTimelines`; 5.1), and stands still between: what a script
//!   scrolls is seen in the next frame, by every style that is read. A new one, and one whose places have moved since, is looked at again behind the layout of the same frame.
//!   (Blink's ScrollSnapshotTimeline::UpdateSnapshot and ValidateSnapshot, Gecko's ScrollTimeline::UpdateCachedCurrentTime, WebKit's
//!   ScrollTimeline::cacheCurrentTime.)
//!
//! The boxes are html.scroll_progress's to ask for.

const std = @import("std");
const css = @import("css");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const containing_block = @import("containing_block.zig");
const dictionary_event = @import("dictionary_event.zig");
const style_engine = @import("style/engine.zig");
const hooks = @import("animations/hooks.zig");
const registry = @import("animations/registry.zig");
const Link = @import("animations/model.zig").Link;

const Instance = runtime.Instance;
const Allocator = std.mem.Allocator;
const properties = css.properties;
const scroll_progress = html.scroll_progress;

pub const Axis = scroll_progress.Axis;
pub const Insets = scroll_progress.Insets;
pub const Subject = scroll_progress.Subject;
pub const Range = css.keyframe_values.Range;

/// What a ScrollTimeline's own attributes return. A ViewTimeline, which is one too, has the axis there, and finds its source when it is asked (`sourceOf`).
pub const Scroll = struct { source: ?*Instance, axis: enums.ScrollAxis };
pub const ScrollState = dictionary_event.DictionaryObject(interfaces.ScrollTimeline, Scroll);

/// And a ViewTimeline's.
pub const Subjected = struct { subject: *Instance };
pub const ViewState = dictionary_event.DictionaryObject(interfaces.ViewTimeline, Subjected);

/// What `create` is given: how a timeline is driven.
pub const Drive = struct {
    source: Source,
    axis: Axis,
    view: ?View = null,
    function: ?css.animation_values.Timeline = null,
    of_nobody: bool = false,
};

/// A ScrollTimeline or a ViewTimeline that a style of `element` makes, whose insets are held once more. The caller gives it to an animation, which keeps it.
pub fn create(element: *Instance, drive: Drive) !*Instance {
    const realm = element.ctx;
    const document = (try interfaces.Node.get_ownerDocument(element)) orelse return error.InvalidStateError;
    const instance = if (drive.view != null) try interfaces.ViewTimeline.init(realm.allocator, realm) else try interfaces.ScrollTimeline.init(realm.allocator, realm);
    errdefer instance.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(instance));
    if (drive.view) |view| try ViewState.keep(instance, Subjected{ .subject = view.subject.get() orelse return error.InvalidStateError });
    try ScrollState.keep(instance, Scroll{ .source = if (drive.source == .given) (if (drive.source.given) |link| link.get() else null) else null, .axis = enumOf(drive.axis) });
    try start(instance, document, drive, false);
    return instance;
}

/// `instance` goes by the scrolling from here on. `drive`'s insets are held once more.
pub fn start(instance: *Instance, document: *Instance, drive: Drive, of_script: bool) !void {
    const timeline = hooks.timelineOf(instance) orelse return error.InvalidStateError;
    timeline.progress = try Progress.create(timeline.instance.ctx.allocator, .{
        .document = Link.to(document),
        .source = drive.source,
        .axis = drive.axis,
        .view = drive.view,
        .function = drive.function,
        .of_nobody = drive.of_nobody,
        .of_script = of_script,
    });
    if (drive.view) |view| view.insets.ref();
    if (!drive.of_nobody) registry.registerProgress(timeline);
}

pub fn axisOf(axis: enums.ScrollAxis) Axis {
    return switch (axis) {
        ._block_ => .block,
        ._inline_ => .@"inline",
        ._x_ => .x,
        ._y_ => .y,
    };
}

pub fn enumOf(axis: Axis) enums.ScrollAxis {
    return switch (axis) {
        .block => ._block_,
        .@"inline" => ._inline_,
        .x => ._x_,
        .y => ._y_,
    };
}

/// Where a timeline's scroll container is found. Each time that it is asked: a box may scroll from one style to the next.
pub const Source = union(enum) {
    /// What a script gave, or the element that has the name; null for none.
    given: ?Link,
    /// The page of the document.
    page: Link,
    /// The nearest one around the element, or around what is in it, a pseudo-element, which may be the element itself.
    nearest: struct { of: Link, inside: bool = false },
};

/// A view progress timeline's own.
pub const View = struct {
    subject: Link,
    pseudo: @FieldType(Subject, "pseudo") = .none,
    /// OWNED.
    insets: Insets = .{},
};

/// How far a timeline was when it was looked at last.
pub const Sample = struct {
    scrolled: scroll_progress.Scrolled,
    /// The positions of 0 % and of 100 %.
    from: f64,
    to: f64,
    /// A view progress timeline's.
    ranges: ?scroll_progress.Ranges = null,

    pub fn time(self: *const Sample) f64 {
        return self.at(self.scrolled.at);
    }

    /// Nothing more can be scrolled to, on one side or on both.
    pub fn atBoundary(self: *const Sample) bool {
        return self.scrolled.at <= 0 or self.scrolled.at >= self.scrolled.most;
    }

    /// The time at the scroll position `position`.
    fn at(self: *const Sample, position: f64) f64 {
        return (position - self.from) / (self.to - self.from) * whole;
    }

    /// Where a place in the named range `name` is as a time, `offset` a <length-percentage> of the range; without a name, of the whole timeline. Null where the timeline has no such range:
    /// a scroll progress timeline has `cover` and `scroll`, both the whole of it, and none of the others (Chrome 160 and Safari 27.3; Firefox 162 has none).
    pub fn placeIn(self: *const Sample, allocator: Allocator, name: ?Range, offset: css.numeric_values.Number) ?f64 {
        const whole_of_it = [2]f64{ self.from, self.to };
        const span = if (name) |range| (if (self.ranges) |ranges| ranges.get(range) else if (range == .cover or range == .scroll) whole_of_it else return null) else whole_of_it;
        return self.at(span[0] + @import("layout_source.zig").usedNumber(allocator, offset, span[1] - span[0]));
    }

    fn samePlaces(a: *const Sample, b: *const Sample) bool {
        return a.from == b.from and a.to == b.to and a.scrolled.most == b.scrolled.most and std.meta.eql(a.ranges, b.ranges);
    }
};

/// The whole of a progress timeline, as a time.
pub const whole: f64 = 100;

/// What makes a timeline one of these. OWNED by the model of its object (animations.model.Timeline).
pub const Progress = struct {
    allocator: Allocator = undefined,
    /// The document in whose frames it is looked at, and whose animation events those on it are.
    document: Link,
    source: Source,
    axis: Axis,
    view: ?View = null,
    /// The scroll() or view() that a style made it for: one that says the same keeps it. Its insets are `view`'s.
    function: ?css.animation_values.Timeline = null,
    /// A style asks for a name that no element has: the animation waits as on an inactive timeline, and a script finds no timeline there.
    of_nobody: bool = false,
    /// A script made it, or has asked for its time: one of a style is first looked at in a frame.
    of_script: bool = false,
    /// Null while it is inactive, and until it was looked at.
    sample: ?Sample = null,
    looked_at: bool = false,
    is_behind: bool = false,
    /// What `measure` found, for `take`.
    next: ?Sample = null,
    /// What the last look found.
    moved: Moved = .nothing,
    /// The layout that its places are of, and the scroll container then, where nothing has to be measured again but how far it is scrolled.
    layout: u32 = 0,
    scroller: ?struct { link: Link, axis: scroll_progress.Scroller } = null,

    pub fn create(allocator: Allocator, given: Progress) Allocator.Error!*Progress {
        const self = try allocator.create(Progress);
        self.* = given;
        self.allocator = allocator;
        return self;
    }

    pub fn destroy(self: *Progress) void {
        if (self.view) |view| view.insets.release();
        self.allocator.destroy(self);
    }

    /// Null: the timeline is inactive.
    pub fn time(self: *const Progress) ?f64 {
        const sample = self.sample orelse return null;
        return sample.time();
    }

    /// 2.2.2 and 3.3.2, `source`.
    pub fn sourceElement(self: *const Progress) ?*Instance {
        switch (self.source) {
            .given => |link| return (link orelse return null).get(),
            .page => |document| return interfaces.Document.get_scrollingElement(document.get() orelse return null) catch null,
            .nearest => |around| {
                const element = around.of.get() orelse return null;
                return nearestAround(element, self.axis, around.inside);
            },
        }
    }

    pub const Moved = enum { nothing, time, places };

    /// Looks where it is now. The page is laid out for it, so styles may be read meanwhile: it is where it was until `take`.
    pub fn look(self: *Progress) void {
        self.next = self.measure();
    }

    /// It is where it was found, from here on: the caller tells its animations. What of it has moved since it was looked at last.
    pub fn take(self: *Progress) Moved {
        const before = self.sample;
        const first = !self.looked_at;
        self.looked_at = true;
        self.is_behind = false;
        self.sample = self.next;
        const now = if (self.sample) |*sample| sample else return if (before != null or first) .places else .nothing;
        const old = if (before) |*sample| sample else return .places;
        if (!now.samePlaces(old)) return .places;
        return if (now.scrolled.at == old.scrolled.at) .nothing else .time;
    }

    /// `take`, behind the layout of a frame that has looked at it already: "if any timelines' named timeline ranges have changed" (5.1). One that was scrolled alone since is where it was,
    /// and moves in the next frame (`is_behind`).
    pub fn takeAgain(self: *Progress) Moved {
        const before = self.sample;
        const moved = self.take();
        if (moved != .time) return moved;
        self.sample = before;
        self.is_behind = true;
        return .nothing;
    }

    fn measure(self: *Progress) ?Sample {
        const document = self.document.get() orelse return null;
        const layout = html.layout_reads.currentLayout(document);
        if (self.scroller) |found| if (layout != 0 and layout == self.layout and found.link.get() != null) if (self.sample) |old| {
            var sample = old;
            sample.scrolled = found.axis.again(old.scrolled.most);
            return sample;
        };
        self.scroller = null;
        self.layout = 0;
        const source = self.sourceElement() orelse return null;
        const scroller = scroll_progress.Scroller.of(source, self.axis) orelse return null;
        const scrolled = scroller.scrolled() orelse return null;
        var sample: Sample = .{ .scrolled = scrolled, .from = 0, .to = scrolled.most };
        if (self.view) |view| {
            const subject = view.subject.get() orelse return null;
            if (!style_engine.generatesPrincipalBox(subject)) return null;
            const ranges = scroller.ranges(.{ .element = subject, .pseudo = view.pseudo }, view.insets) orelse return null;
            sample.from, sample.to = ranges.get(.cover);
            sample.ranges = ranges;
        }
        // "If the 0% position and 100% position coincide, the timeline is inactive" (2.1, 3.2). (3.3.2 has a view progress timeline inactive too where its scroll container has nothing
        // to scroll. Chrome 160, Firefox 162 and Safari 27.3 have the time that such a box is at, and so has Crane: a row of cards that fits its window shows them as it does one that
        // does not. docs/deviations.md; WPT css/view-timeline-subject-in-shadow-root-with-timeline-scope.html.)
        if (sample.from == sample.to) return null;
        self.scroller = .{ .link = Link.to(source), .axis = scroller };
        self.layout = html.layout_reads.currentLayout(document);
        return sample;
    }
};

/// 3.3.2, `source`: "the nearest ancestor of the subject whose principal box establishes a scroll container in the specified axis". Null for a subject without a box.
/// The box that is asked is the one that contains the other's, as in Chrome 159: an absolutely positioned subject passes a scroll container that it does not move with.
/// `inside`: it is a pseudo-element of `element`, whose own box is the first to ask.
fn nearestAround(element: *Instance, axis: Axis, inside: bool) ?*Instance {
    if (!style_engine.generatesPrincipalBox(element)) return null;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const scrolling = interfaces.Document.get_scrollingElement(document) catch null;
    const root = interfaces.Document.get_documentElement(document) catch null;
    var at = element;
    if (inside and element != root and element != scrolling and scrolls(element, axis)) return element;
    while (true) switch (containing_block.containerOf(at)) {
        // The page itself scrolls.
        .viewport, .initial => return scrolling,
        .element => |ancestor| {
            // (The root's overflow is the viewport's, and so is that of a body which gives the page its own.)
            if (ancestor == root) return scrolling;
            if (ancestor != scrolling and scrolls(ancestor, axis)) return ancestor;
            at = ancestor;
        },
    };
}

/// CSS Overflow 3 3.1: a box whose overflow is neither `visible` nor `clip` is a scroll container, by script if not by its user. What an svg element shows is clipped by it, not scrolled in
/// it (SVG 2 3.5.1), but for the HTML in a foreignObject.
fn scrolls(element: *Instance, axis: Axis) bool {
    if (@import("element_data.zig").of(element)) |data| if (data.name.namespace == .svg and !data.name.is(.svg, "foreignObject")) return false;
    const held = (style_engine.computedStyle(element, null) catch return false) orelse return false;
    defer held.release();
    const upright = held.style.keyword(.writing_mode) == .horizontal_tb;
    const horizontal = switch (axis) {
        .x => true,
        .y => false,
        .@"inline" => upright,
        .block => !upright,
    };
    return switch (if (horizontal) held.style.keyword(.overflow_x) else held.style.keyword(.overflow_y)) {
        .visible, .clip => false,
        else => true,
    };
}

/// 3.3.2 step 4: `inset` as the constructor of a ViewTimeline takes it, one or two of `auto` and a length or a percentage. Null for what is not. OWNED.
pub fn insetsOf(allocator: Allocator, inset: @FieldType(dictionaries.ViewTimelineOptions, "inset")) !?Insets {
    switch (inset orelse return .{}) {
        .domstring => |text| return insetsIn(allocator, text.asSlice()),
        inline else => |values| {
            if (values.len == 0 or values.len > 2) return null;
            var out: Insets = .{};
            errdefer out.release();
            for (values, 0..) |value, i| {
                const read = (switch (value) {
                    .domstring => |text| try insetsIn(allocator, text.asSlice()),
                    .csskeyword_value => |keyword| word: {
                        const word = try interfaces.CSSKeywordValue.get_value(keyword);
                        defer keyword.ctx.allocator.free(word);
                        break :word if (std.ascii.eqlIgnoreCase(word, "auto")) Insets{} else null;
                    },
                    .cssnumeric_value => |number| number: {
                        const text = try @import("style/typed_om.zig").serializeNumeric(number);
                        defer number.ctx.allocator.free(text);
                        break :number try insetsIn(allocator, text);
                    },
                }) orelse {
                    out.release();
                    return null;
                };
                defer read.release();
                out.sides[i] = read.sides[0];
                if (out.sides[i]) |side| side.ref();
            }
            // "If the sequence has only one value, it is duplicated."
            if (values.len == 1) if (out.sides[0]) |side| {
                side.ref();
                out.sides[1] = side;
            };
            return out;
        },
    }
}

/// 3.4.3, "[ auto | <length-percentage> ]{1,2}", in no unit of a font or of the window (w3c/csswg-drafts#13852).
fn insetsIn(allocator: Allocator, text: []const u8) Allocator.Error!?Insets {
    var tokenizer = css.tokenizer.Tokenizer.init(text);
    while (true) {
        const token = tokenizer.next();
        if (token.token_type == .eof) break;
        if (token.token_type == .dimension and @import("animations/ranges.zig").isRelative(token)) return null;
    }
    var block = css.declarations.DeclarationBlock.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, "view-timeline-inset", text, "")) return null;
    const entry = block.entries.items[0];
    if (entry != .typed or entry.typed.value != .value) return null;
    return switch (entry.typed.value.value) {
        .keyword => .{},
        .animation_list => |list| if (list.items.items.len != 1 or list.items.items[0] != .insets) null else try list.items.items[0].insets.compute(allocator, .{}),
        else => null,
    };
}

test "a view progress timeline's inset is one or two of auto and a length" {
    const allocator = std.testing.allocator;
    for ([_][]const u8{ "auto", "10px", " 10px  20% ", "AUTO 5px", "1cm", "-5px", "calc(1px + 1%)", "0" }) |text| {
        const read = (try insetsIn(allocator, text)) orelse return error.NotTaken;
        read.release();
    }
    for ([_][]const u8{ "", "none", "10px 10px 10px", "10", "10deg", "inherit", "10px, 5px", "calc(1deg)", "1em 2em", "1vw", "calc(1px + 1lh)" }) |text| try std.testing.expectEqual(null, try insetsIn(allocator, text));
}
