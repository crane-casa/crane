//! Largest Contentful Paint: of all that a page has shown, the picture or the block of text that took the most room when it was first seen (GitHub #2460).
//!
//! Spec: https://w3c.github.io/largest-contentful-paint/ (specs/w3c/largest-contentful-paint.md), 4.2 to 4.4.
//!
//! WHO ASKS. An observer alone is told (the registry: availableFromTimeline false), and a client that records a trace. Until then nothing is measured.
//!
//! WHILE SOMEBODY LISTENS a change of the page is followed by an update of the rendering, as one that a ResizeObserver waits for, and at the end of its styles and
//! boxes (dom.paint_timing `look`) the texts and the pictures that nobody had seen before are measured: each once, 5.3.2 of Paint Timing. Then it rests, twice as
//! long each time and three seconds at most (`Largest.rests`): a page that turns its pictures or writes a clock would be laid out for this in each frame of its life.
//! A look asks first whether what has come may be larger than the largest until now (`News`): letters enough, pixels enough, or something that was hidden. Where it may, the page is
//! laid out, and what has come is measured alone. All that is there is measured where more than that may be seen (`Largest.looksWhole`).
//! It ends where the specification does, when the user scrolls or gives the page an input.
//!
//! WHO ASKS LATE, as most scripts that measure a page do, asks for what has been. Every object has a number, and a higher one than those made before it
//! (runtime.SlabAllocator.generationNow). So a few moments, each with the number that was next then, say of each element and each text when it came (`Moments`), and
//! a picture has the moment of its own. They are taken where the end of a task is timed already, 8 ms apart or more: no change of a page costs anything for it. The
//! page is measured once then, as it is when it is asked: docs/deviations.md.

const std = @import("std");
const dropping = @import("dropping");
const html_core = @import("html_core");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const browser_state = @import("browser_state.zig");
const frame_timing = @import("frame_timing.zig");
const intersection_margin = @import("intersection_margin.zig");
const performance_timeline = @import("performance_timeline.zig");
const same_object = @import("same_object.zig");
const element_data = @import("element_data.zig");
const image_sources = @import("image_sources.zig");
const Encoded = image_sources.Encoded;
const GeneratingNames = @import("style/generating_names.zig").GeneratingNames;

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const Link = same_object.Link;

/// When the objects of a document came: for each of a few moments the number that the next object had then. Each object with a lower one was there.
pub const Moments = struct {
    list: std.ArrayListUnmanaged(Moment) = .empty,
    /// How far one is at least from the last but one. Of the tasks that end sooner behind another the last has a moment, and those before it have that. A long life has fewer for each second of it.
    apart_ns: i64 = frame_ns,

    pub const Moment = struct { next: u64, at_ns: i64 };

    /// (Shorter than a frame: what two frames bring has two moments.)
    const frame_ns = 8 * std.time.ns_per_ms;
    const most = 128;

    /// A task is over at `at_ns`, and `next` is the number of the next object.
    // inline: every task of a page ends here.
    pub inline fn note(self: *Moments, allocator: Allocator, next: u64, at_ns: i64) void {
        const all = self.list.items;
        if (all.len != 0 and next == all[all.len - 1].next) return;
        if (all.len < 2 or at_ns - all[all.len - 2].at_ns >= self.apart_ns) return self.add(allocator, next, at_ns);
        all[all.len - 1] = .{ .next = next, .at_ns = at_ns };
    }

    pub noinline fn add(self: *Moments, allocator: Allocator, next: u64, at_ns: i64) void {
        if (self.list.items.len == most) {
            for (0..most / 2) |i| self.list.items[i] = self.list.items[2 * i + 1];
            dropping.from(&self.list, most / 2);
            self.apart_ns *= 2;
        }
        // (Without the memory for it the next one says it.)
        self.list.append(allocator, .{ .next = next, .at_ns = at_ns }) catch {};
    }

    /// The first moment at which the object of the number `own` was there; null for one that came behind them all.
    pub fn of(self: *const Moments, own: u64) ?i64 {
        const at = std.sort.partitionPoint(Moment, self.list.items, own, struct {
            fn isBefore(number: u64, moment: Moment) bool {
                return moment.next <= number;
            }
        }.isBefore);
        return if (at < self.list.items.len) self.list.items[at].at_ns else null;
    }

    /// All that had come was looked at.
    pub fn clear(self: *Moments) void {
        dropping.all(&self.list);
        self.apart_ns = frame_ns;
    }

    pub fn deinit(self: *Moments, allocator: Allocator) void {
        self.list.deinit(allocator);
        self.* = .{};
    }
};

/// What is kept of a document whose largest paint somebody asked for.
pub const Largest = struct {
    allocator: Allocator,
    /// The number of the next object when it was asked for: what has a lower one came before, at its own moment.
    asked_at: u64,
    /// What came before this moment had been painted when it was asked for, and is told of to who asks for what has been.
    past_ns: i64,
    /// The observer asked for the entries that had been ("buffered").
    wants_past: bool,
    /// Blocks with a text, and elements with a picture, that were seen ("reported exactly once").
    // tombstones: nothing is taken out.
    seen: std.AutoHashMapUnmanaged(Seen, void) = .empty,
    /// The size of the largest until now.
    current: ?f64 = null,
    /// How many there were.
    count: u32 = 0,
    /// Those of the update that goes on, in the order of their moments.
    next: std.ArrayList(Candidate) = .empty,
    /// The page has changed since it was looked at for them.
    has_moved: bool = true,
    /// When that was, and the number of the next object then: what has a lower one and was not seen has come into sight since.
    looked_ns: i64 = std.math.minInt(i64),
    looked_at: u64 = 0,
    /// How long it rests until the next look, and the timer of that while it does.
    rest_ms: u64 = shortest_rest_ms,
    rest: ?struct { timer: runtime.TimerInterface, id: runtime.TimerId } = null,

    /// A look is for all that is there, whatever has come: a picture of a style came that may be larger, or a font that a text waited for, or the page was scrolled.
    looks_whole: bool = false,
    /// A text was there whose font was not.
    waits_for_font: bool = false,
    /// What was hidden with all that is in it when it was looked at.
    hidden: std.ArrayList(Link) = .empty,
    /// The elements and the texts that the last look came by, by their numbers: one that was made before it and is in the tree only since is none of them.
    there: Numbers = .empty,
    /// Those of the look that goes on.
    coming_by: Numbers = .empty,
    /// The elements that a style may give a text, as far as the sheets were looked at.
    generating: GeneratingNames,

    /// The one look for all that is there that a page gets of itself has been.
    had_whole: bool = false,

    const shortest_rest_ms = 100;
    /// A page that changes all the time is looked at five times in its first two seconds, and every three seconds in the end.
    const longest_rest_ms = shortest_rest_ms << 5;
    /// The look behind this rest is for all that is there.
    const whole_from_ms = shortest_rest_ms << 4;

    const Seen = struct { number: u64, picture: usize };
    // tombstones: nothing is taken out, but all at once.
    const Numbers = std.AutoHashMapUnmanaged(u64, void);

    pub fn create(allocator: Allocator, asked_at: u64, past_ns: i64, wants_past: bool) Allocator.Error!*Largest {
        const self = try allocator.create(Largest);
        self.* = .{ .allocator = allocator, .generating = .init(allocator), .asked_at = asked_at, .past_ns = past_ns, .wants_past = wants_past };
        return self;
    }

    pub fn destroy(self: *Largest) void {
        self.goesOn();
        self.dropNext();
        self.next.deinit(self.allocator);
        self.seen.deinit(self.allocator);
        self.hidden.deinit(self.allocator);
        self.there.deinit(self.allocator);
        self.coming_by.deinit(self.allocator);
        self.generating.deinit();
        self.allocator.destroy(self);
    }

    /// It was looked at, at `now_ns`. The next look is after a rest, each twice as long as the one before: the page is laid out for it, and each of its elements is asked. What comes
    /// meanwhile loses nothing but that it is told of later, for it has its moment (`Moments`); what comes and goes in between is missing. The loop is idle for all that it rests.
    pub fn rests(self: *Largest, document: *Instance, now_ns: i64) void {
        self.looked_ns = now_ns;
        self.looked_at = runtime.SlabAllocator.ownerOf(document).generationNow();
        const timer = document.ctx.getOptionalTimer() orelse return;
        const id = timer.setUnreferencedTimeout(self.rest_ms, &restIsOver, document, &timerWent);
        if (id == 0) return;
        self.rest = .{ .timer = timer, .id = id };
        self.rest_ms = @min(2 * self.rest_ms, longest_rest_ms);
    }

    /// `element` is hidden, and all that is in it.
    pub fn hides(self: *Largest, element: *Instance) Allocator.Error!void {
        for (self.hidden.items) |link| if (link.instance == element and link.isLive()) return;
        try self.hidden.append(self.allocator, .to(element));
    }

    pub fn looksWhole(self: *const Largest) bool {
        return self.looks_whole or self.current == null or self.givesWhole();
    }

    /// Whether this is the one look for all that is there that a page gets of itself.
    pub fn givesWhole(self: *const Largest) bool {
        return self.rest_ms >= whole_from_ms and !self.had_whole;
    }

    /// Whether `node` has come into the tree since the last look.
    pub fn isNew(self: *const Largest, node: *const Instance) bool {
        const number = runtime.SlabAllocator.generationOf(node);
        return number >= self.looked_at or !self.there.contains(number);
    }

    /// Whether a picture may be larger than the largest until now, wherever it is shown: its pixels bound it, and a drawing its bytes.
    pub fn mayBe(self: *const Largest, encoded: *const Encoded, natural: [2]f64) bool {
        const most = if (isDrawing(encoded)) @as(f64, @floatFromInt(encoded.bytes.len)) / least_bytes else natural[0] * natural[1];
        return most > self.current orelse 0;
    }

    /// The look that goes on came by `node`.
    pub fn comesBy(self: *Largest, node: *const Instance) Allocator.Error!void {
        try self.coming_by.put(self.allocator, runtime.SlabAllocator.generationOf(node), {});
    }

    /// The look came to its end.
    pub fn cameToEnd(self: *Largest) void {
        std.mem.swap(Numbers, &self.there, &self.coming_by);
        dropping.all(&self.coming_by);
    }

    /// It rests no more.
    pub fn goesOn(self: *Largest) void {
        const rest = self.rest orelse return;
        self.rest = null;
        _ = rest.timer.clearTimeout(rest.id);
    }

    fn restIsOver(context: ?*anyopaque) void {
        const document: *Instance = @ptrCast(@alignCast(context.?));
        timerWent(context);
        @import("paint_timing.zig").rested(document);
    }

    fn timerWent(context: ?*anyopaque) void {
        const document: *Instance = @ptrCast(@alignCast(context.?));
        if (@import("paint_timing.zig").largestOf(document)) |self| self.rest = null;
    }

    /// Whether what moves by the time alone is looked at: a text that fades in is seen with no other change. One that goes on and on is no reason to look at a page for its life.
    pub fn follows(self: *const Largest, document: *Instance) bool {
        return self.rest_ms < longest_rest_ms and @import("animations/registry.zig").needsFrames(document);
    }

    fn dropNext(self: *Largest) void {
        for (self.next.items) |*candidate| self.allocator.free(candidate.url);
        dropping.all(&self.next);
    }

    /// Whether the text of `element` was seen (`picture` is 0), one of its pictures (1), or that one (`identityOf`).
    pub fn hasSeen(self: *const Largest, element: *const Instance, picture: usize) bool {
        return self.seen.contains(.{ .number = runtime.SlabAllocator.generationOf(element), .picture = picture });
    }

    /// 4.2, "compute a new largest contentful paint candidate" and its entry, for each moment of `next`. `now_ns`: that of what came now.
    pub fn report(self: *Largest, document: *Instance, now_ns: i64, first_ns: ?i64, ended_ns: ?i64) void {
        defer self.dropNext();
        for (self.next.items) |*candidate| {
            candidate.at_ns = @min(@max(candidate.at_ns orelse now_ns, first_ns orelse 0), now_ns);
            if (candidate.loaded_ns) |*at| at.* = @min(at.*, now_ns);
        }
        std.sort.insertion(Candidate, self.next.items, {}, struct {
            fn isBefore(_: void, a: Candidate, b: Candidate) bool {
                return a.at_ns.? < b.at_ns.?;
            }
        }.isBefore);
        var i: usize = 0;
        var is_new = false;
        while (i < self.next.items.len) {
            const at = self.next.items[i].at_ns;
            // 1 to 5. The largest of those that came at that moment.
            var largest: ?*const Candidate = null;
            while (i < self.next.items.len and self.next.items[i].at_ns == at) : (i += 1) {
                const one = &self.next.items[i];
                if (one.size > (if (largest) |found| found.size else self.current orelse 0)) largest = one;
            }
            const found = largest orelse continue;
            // 4.2 step 2: not behind the first scroll or input.
            if (ended_ns) |end| if (at.? > end) return;
            // 6. (One that is hardly larger is one too, as in every browser and for the tests of the web platform: docs/deviations.md.)
            self.current = found.size;
            self.count += 1;
            self.tell(document, found);
            self.queue(document, found) catch {};
            is_new = true;
        }
        // (More may be to come: the next rest is no longer than this one.)
        if (is_new) self.rest_ms = @max(shortest_rest_ms, self.rest_ms / 2);
    }

    /// A client that records a trace hears of it.
    fn tell(self: *const Largest, document: *Instance, candidate: *const Candidate) void {
        if (!candidate.element.isLive()) return;
        const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
        const navigable = browser_state.browsingContextOf(window) orelse return;
        html_core.navigation.observer.notify(navigable.navigables, .{ .navigable_id = navigable.id, .event = .{ .largest_painted = .{
            .document = .{ .document = document, .generation = runtime.SlabAllocator.generationOf(document) },
            .element = candidate.element.instance,
            .size = candidate.wholeSize(),
            .index = self.count,
            .is_picture = candidate.loaded_ns != null,
            .at_ns = candidate.at_ns.?,
        } } });
    }

    /// 4.4 "create a LargestContentfulPaint entry", and "queue" it.
    fn queue(self: *const Largest, document: *Instance, candidate: *const Candidate) !void {
        const realm = document.ctx;
        if (!realm.hasEngine() or !candidate.element.isLive()) return;
        const timeline = performance_timeline.timelineOf(realm) orelse return;
        const entry = try interfaces.LargestContentfulPaint.initWith(realm.allocator, realm, .{ .largest_paint = Entry{
            .size = candidate.wholeSize(),
            .load_time = if (candidate.loaded_ns) |at| frame_timing.relativeTimeMs(realm, at) else 0,
            .url = candidate.url,
            .element = candidate.element.instance,
        } });
        const generation = runtime.SlabAllocator.generationOf(entry);
        defer entry.releaseIfUnwrapped(generation);
        const at = frame_timing.relativeTimeMs(realm, candidate.at_ns.?);
        try performance_timeline.initializeEntry(entry, at, .@"largest-contentful-paint", "", at);
        if (candidate.is_past and !self.wants_past) return performance_timeline.bufferEntry(timeline, entry);
        try performance_timeline.queueEntry(timeline, entry);
    }
};

/// What a LargestContentfulPaint is made of. BORROWED: it copies what it keeps.
pub const Entry = struct { size: u32, load_time: f64, url: []const u8, element: *Instance };

pub const Candidate = struct {
    element: Link,
    size: f64,
    /// OWNED; "" for a text.
    url: []u8,
    /// When its picture came.
    loaded_ns: ?i64,
    /// Null: now.
    at_ns: ?i64,
    /// It came before anybody asked.
    is_past: bool,

    /// (What is divided and multiplied again is less by its last digit.)
    fn wholeSize(self: *const Candidate) u32 {
        return std.math.lossyCast(u32, self.size + 1e-6);
    }
};

/// Whether what has come to a page since it was looked at may be larger than its largest until now (dom.paint_timing `mayBeLarger`).
pub const News = struct {
    largest: *Largest,
    /// The room that the texts may take, together: they may all stand in one block.
    texts: f64 = 0,

    /// A text of so many `letters` has come, each `em` pixels large.
    pub fn hasText(self: *News, letters: usize, em: f64) bool {
        // (No letter takes more than its own square and the room between two lines that half the letters' size is.)
        self.texts += @as(f64, @floatFromInt(letters)) * em * em * 1.5;
        return self.texts > self.largest.current.?;
    }

    /// ... or a picture that `element` shows.
    pub fn hasPicture(self: *const News, element: *Instance, data: element_data.View) bool {
        const encoded, const size, const request = if (data.name.is(.html, "img")) img: {
            const file = image_sources.imageFile(element) orelse return false;
            break :img .{ file.encoded, image_sources.imageSize(element) orelse return false, file.request };
        } else if (data.name.is(.html, "video")) poster: {
            const poster = image_sources.posterOf(element) orelse return false;
            break :poster .{ poster.encoded orelse return false, image_sources.Picture.of(poster), 0 };
        } else return data.name.is(.svg, "svg") and self.largest.isNew(element);
        // (Another one for an element that was seen with one may be a file that had come before.)
        const is_another = self.largest.hasSeen(element, 1) and !self.largest.hasSeen(element, identityOf(encoded, request));
        if (!is_another and !self.largest.isNew(element) and std.math.lossyCast(i64, encoded.came_ns) <= self.largest.looked_ns) return false;
        return self.largest.mayBe(encoded, .{ size.width, size.height });
    }
};

/// By which the picture `encoded` of an element is told from another that it shows later: one that it asks for again is another.
pub fn identityOf(encoded: *const Encoded, request: u64) usize {
    return @intFromPtr(encoded) +% @as(usize, @truncate(request *% 0x9E3779B97F4A7C15));
}

/// 4.3 8.4: a picture with fewer bytes for a pixel has nothing to see in it.
const least_bytes = 0.004;

fn isDrawing(encoded: *const Encoded) bool {
    return std.mem.eql(u8, encoded.mime, "image/svg+xml");
}

/// One look at a page for what nobody had seen: dom.paint_timing's search tells it of each text and each picture that is shown.
pub const Gather = struct {
    allocator: Allocator,
    largest: *Largest,
    moments: *const Moments,
    document: *Instance,
    now_ns: i64,
    /// The viewport of the page, and how far its user has scrolled it: what came before that was seen where it was then.
    viewport: [2]f64,
    scrolled: platform.Point,
    /// For all that is there, and not for what has come since the last look alone.
    is_whole: bool = true,
    /// The blocks with a text that nobody had seen, with the box around those texts and the first moment of one.
    texts: std.AutoArrayHashMapUnmanaged(*Instance, struct { first: *Instance, box: Area, at_ns: ?i64, is_past: bool }) = .empty,

    const visible_area = @import("html").visible_area;
    const layout_reads = @import("html").layout_reads;
    const Area = visible_area.Area;

    pub const Error = Allocator.Error;

    pub fn deinit(self: *Gather) void {
        self.texts.deinit(self.allocator);
    }

    /// `is_new`: nobody has looked since it came.
    const When = struct { at_ns: ?i64, is_past: bool, is_new: bool };

    /// When `node` came, if nobody has looked since.
    fn momentOf(self: *const Gather, node: *const Instance) When {
        const number = runtime.SlabAllocator.generationOf(node);
        if (number < self.largest.looked_at) return .{ .at_ns = null, .is_past = false, .is_new = false };
        const at = self.moments.of(number);
        return .{ .at_ns = at, .is_past = at != null and number < self.largest.asked_at and at.? < self.largest.past_ns, .is_new = true };
    }

    /// The text of `node`, which stands in the block `block`, is drawn at `rects`.
    pub fn text(self: *Gather, block: *Instance, node: *Instance, rects: []const platform.Rect) Error!void {
        for (rects) |rect| {
            if (rect.width <= 0 or rect.height <= 0) continue;
            const when = self.momentOf(node);
            const entry = try self.texts.getOrPut(self.allocator, block);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .first = node, .box = .of(rect), .at_ns = when.at_ns, .is_past = when.is_past };
                continue;
            }
            const all = entry.value_ptr;
            all.box = .{ .left = @min(all.box.left, rect.x), .top = @min(all.box.top, rect.y), .right = @max(all.box.right, rect.x + rect.width), .bottom = @max(all.box.bottom, rect.y + rect.height) };
            if (when.is_past and (!all.is_past or when.at_ns.? < all.at_ns.?)) {
                all.at_ns = when.at_ns;
                all.is_past = true;
            }
        }
    }

    pub const Picture = struct {
        encoded: *const Encoded,
        url: []const u8,
        natural: [2]f64,
        /// Where it is painted in the element's border box, as if nothing were transformed.
        at: platform.Rect,

        /// The element's request for it (image_sources.File).
        request: u64 = 0,

        fn identity(self: *const Picture) usize {
            return identityOf(self.encoded, self.request);
        }
    };

    /// 4.2 step 4, of a picture that is shown.
    pub fn picture(self: *Gather, element: *Instance, its: *const Picture) Error!void {
        if (self.largest.hasSeen(element, its.identity())) return;
        try self.pictureAt(element, its, layout_reads.mapRect(element, its.at, .out_of) orelse return);
    }

    /// ... and that is painted at `painted` of the page, transformed as it is.
    pub fn pictureAt(self: *Gather, element: *Instance, its: *const Picture, painted: platform.Rect) Error!void {
        if (self.largest.hasSeen(element, its.identity())) return;
        const shown = self.shownOf(element, .of(painted)) orelse return;
        // It is seen, and no other time.
        try self.see(element, its.identity());
        try self.see(element, 1);
        // 4.3. 7. What covers the whole view is a background.
        if (@ceil(shown.width) * @ceil(shown.height) >= self.viewport[0] * self.viewport[1]) return;
        const is_drawing = isDrawing(its.encoded);
        const natural = its.natural[0] * its.natural[1];
        // 8.4. A picture of few bytes for its size has nothing to see in it. (For the pixels that it has, where it is blown up: docs/deviations.md.)
        const shown_area = its.at.width * its.at.height;
        if (@as(f64, @floatFromInt(its.encoded.bytes.len)) < (if (is_drawing) shown_area else @min(shown_area, natural)) * least_bytes) return;
        // 8.7 to 8.9. (Not rounded up: the tests of the web platform ask for the size of a picture that is scaled by a half as it is.)
        var size = shown.width * shown.height;
        // 8.10 to 8.14. One that is shown larger than it is counts as it is. (A drawing has no pixels to be enlarged, and is as good at any size: docs/deviations.md.)
        if (natural <= 0) return;
        const scale = painted.width * painted.height / natural;
        if (scale > 1 and !is_drawing) size /= scale;
        const when = self.momentOf(element);
        // (A picture that was there before is one of the page's from when its element shows it: for a file that another element had already, and for an element that is in the page only now.)
        const came_ns = std.math.lossyCast(i64, its.encoded.came_ns);
        const loaded_ns = if (when.at_ns) |at| @max(came_ns, at) else if (!when.is_new and came_ns > self.largest.looked_ns) came_ns else @max(came_ns, self.now_ns);
        try self.add(.{
            .element = .to(element),
            .size = size,
            .url = try self.largest.allocator.dupe(u8, its.url),
            .loaded_ns = loaded_ns,
            .at_ns = loaded_ns,
            .is_past = when.is_past and loaded_ns < self.largest.past_ns,
        });
    }

    /// 4.2 step 5, of each block whose text was told.
    pub fn finish(self: *Gather) Error!void {
        for (self.texts.keys(), self.texts.values()) |block, *all| {
            // 3. "Intersected with the visual viewport."
            const shown = self.shownOf(block, if (self.clippedAt(all.first, all.box)) |left| left else continue) orelse continue;
            try self.see(block, 0);
            const size = @ceil(shown.width) * @ceil(shown.height);
            if (size >= self.viewport[0] * self.viewport[1]) continue;
            try self.add(.{ .element = .to(block), .size = size, .url = &.{}, .loaded_ns = null, .at_ns = all.at_ns, .is_past = all.is_past });
        }
    }

    fn see(self: *Gather, element: *const Instance, picture_: usize) Error!void {
        try self.largest.seen.put(self.largest.allocator, .{ .number = runtime.SlabAllocator.generationOf(element), .picture = picture_ }, {});
    }

    fn add(self: *Gather, candidate: Candidate) Error!void {
        errdefer self.largest.allocator.free(candidate.url);
        // (One pixel is nothing to see: a picture that holds a place, or a text for a reader of the screen alone.)
        if (candidate.size <= 1) return self.largest.allocator.free(candidate.url);
        try self.largest.next.append(self.largest.allocator, candidate);
    }

    /// What the block of the text `first` shows itself of `area`, which is behind its edges where it clips: a text for a reader of the screen alone stands in a box of one pixel.
    fn clippedAt(self: *const Gather, first: *Instance, area: Area) ?Area {
        _ = self;
        const shown = visible_area.shownOf(first, area, .page, intersection_margin.zero) orelse return null;
        return shown.area;
    }

    /// "The intersection rect algorithm using imageElement as the target and viewport as the root": what of `area` is seen; null for nothing.
    fn shownOf(self: *const Gather, target: *Instance, area: Area) ?platform.Rect {
        const shown = visible_area.shownOf(target, area, .page, intersection_margin.zero) orelse return null;
        const at: Area = .{ .left = shown.area.left + self.scrolled.x, .top = shown.area.top + self.scrolled.y, .right = shown.area.right + self.scrolled.x, .bottom = shown.area.bottom + self.scrolled.y };
        const seen = (at.within(.size(self.viewport[0], self.viewport[1])) orelse return null).rect();
        return if (seen.width > 0 and seen.height > 0) seen else null;
    }
};

test "the moment of an object is the first at which it was there, however many there were" {
    const testing = std.testing;
    var moments: Moments = .{};
    defer moments.deinit(testing.allocator);
    try testing.expectEqual(null, moments.of(5));
    const ms = std.time.ns_per_ms;
    moments.note(testing.allocator, 10, 1 * ms);
    // Hardly behind it, where the last has one alone, and then with nothing new.
    moments.note(testing.allocator, 15, 2 * ms);
    moments.note(testing.allocator, 20, 3 * ms);
    moments.note(testing.allocator, 20, 40 * ms);
    try testing.expectEqual(1 * ms, moments.of(9).?);
    try testing.expectEqual(3 * ms, moments.of(14).?);
    try testing.expectEqual(3 * ms, moments.of(19).?);
    try testing.expectEqual(null, moments.of(20));
    moments.note(testing.allocator, 30, 50 * ms);
    try testing.expectEqual(50 * ms, moments.of(20).?);
    for (0..100_000) |i| moments.note(testing.allocator, 31 + i, @intCast((60 + 20 * i) * ms));
    try testing.expect(moments.list.items.len <= 128);
    // What came at the 5,000th of them is told later by no more than they are apart.
    const late = moments.of(31 + 5_000 - 1).? - (60 + 20 * 5_000) * ms;
    try testing.expect(late >= 0 and late <= 2 * moments.apart_ns);
}
