//! What one read asks of the frames around a document, each of them once (GitHub #1373).
//!
//! The window of a frame is as large as its container's box (Window `childViewport`), and nothing in it is rendered where its container is not
//! (dom.style.engine `frameRendered`). For either answer the document around it has its styles and its layout made, which ask the same two things of its own
//! window, and more than once: one `innerHeight` in the innermost of eleven hidden frames took two seconds.
//!
//! The first such question begins a read, the ones that are asked on the way to its answer are in it, and what a frame answered in a read it answers to the
//! end of that. Nothing makes that another answer: no script runs in a read and no node moves, and before a frame has its answer the styles and the layout that
//! it is from are made.
//!
//! The next read has the same answers while the page around the frame stands still (`PageAround`; GitHub #2292): the proof of its styles is of the same epoch, and
//! its layout has the same number, of which it says itself that none is due. Both are looked at in that read, so there is no change of a container that somebody has
//! to tell of; and for a frame in a frame that proof looks at the page around that one in the same way. Where either is another, everything is asked again.
//!
//! (In Blink, Gecko and WebKit a frame keeps the size that the layout of the page around it gave it - LocalFrameView, nsSubDocumentFrame, FrameView -, for they lay a
//! page out from the outside in, before script asks. Crane lays a document out when somebody asks.)

const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");

const Allocator = std.mem.Allocator;
const style_engine = @import("style/engine.zig");
const PageAround = style_engine.PageAround;

/// What the container of a frame answers for the frame's viewport: the size of its content box; `.none` for one with no box, whose document nobody sees;
/// `.unplaced` for one that would have a box, had a renderer laid it out; `.unknown` where that could not be read, for want of memory.
pub const Viewport = union(enum) { size: [2]i32, none, unplaced, unknown };

/// What of the page around may keep a document from being rendered, for who asks (dom.style.engine): what something skips there is hidden, or is not.
pub const Skipped = enum {
    /// Not rendered.
    hidden,
    /// Those of a closed details as if it were open.
    open,
    /// As if nothing skipped any of them: they have styles, and boxes for who asks
    /// for those.
    boxed,
};

/// The color scheme that a frame's element is shown in (Media Queries 5 12.5), which is what the frame's document is told that the user prefers.
pub const Scheme = enum { light, dark };

/// What the page around a frame gives the media values of the frame's document, where the frame is shown at all.
pub const Seen = struct { width: f64, height: f64, is_dark: bool };

/// The reads of the windows of one Browser, which are on its thread.
pub const Reads = struct {
    pub const scope_slot: runtime.BrowserScope.Slot = .frame_reads;

    allocator: Allocator,
    /// How many reads go on, each in the one before it.
    depth: usize = 0,
    /// Which read goes on, the first of them: a number of its own for each.
    read: u64 = 0,
    /// The frames that were asked, in this read or in one before.
    frames: std.ArrayList(Frame) = .empty,
    /// How often a container was asked for the size of its frame's window, and whether it is rendered (tests).
    containers: u64 = 0,
    renderings: u64 = 0,

    /// So many are kept from one read to the next. (A page has a few frames; the windows of those that went are found out here.)
    const most_kept = 32;
    /// The page around a frame is asked how it stands at the second read at one version of its tree, and where that was for nothing after twice as many reads as the
    /// last time, up to this many: its first reads still make styles, and in some pages something always moves.
    const most_reads_between = 64;

    const Frame = struct {
        window: *const runtime.Instance,
        /// The window's: another one may be made in its place.
        generation: u64,
        /// The last read that it answered in.
        read: u64,
        viewport: ?Viewport = null,
        rendered: std.enums.EnumArray(Skipped, ?bool) = .initFill(null),
        scheme: ?Scheme = null,
        /// What these came to for the frame's document, at one look (dom.style.engine `frameHolds`).
        seen: ?Seen = null,
        /// How the page around it stood at the end of the read that these answers are of; null while that was not asked, or was not to be said.
        around: ?PageAround = null,
        /// The version of that page's tree at the last read. A page that changes between two reads is not asked at all.
        tree: ?u64 = null,
        /// How many reads there are to be between two such questions, and how many are left.
        between: u8 = 1,
        left: u8 = 0,
        /// Debug: the answers of an earlier read that this one has compared with new ones.
        checked: packed struct { viewport: bool = false, scheme: bool = false, rendered: bool = false } = .{},

        fn again(self: *Frame, read: u64) void {
            self.* = .{ .window = self.window, .generation = self.generation, .read = read, .tree = self.tree, .between = self.between, .left = self.left };
        }
    };

    pub fn init(allocator: Allocator) Reads {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Reads) void {
        self.frames.deinit(self.allocator);
    }

    fn find(self: *const Reads, window: *const runtime.Instance) ?*Frame {
        for (self.frames.items) |*frame| if (frame.window == window) {
            const generation = runtime.SlabAllocator.generationOf(window);
            // (It was another window's.)
            if (frame.generation != generation) frame.* = .{ .window = window, .generation = generation, .read = 0 };
            return frame;
        };
        return null;
    }

    /// The place for what `window` answers in this read; null without memory for it, which has it asked again.
    fn frameOf(self: *Reads, window: *const runtime.Instance) ?*Frame {
        if (self.find(window)) |known| {
            if (known.read != self.read) known.again(self.read);
            return known;
        }
        if (self.frames.items.len >= most_kept) {
            var kept: usize = 0;
            for (self.frames.items) |frame| if (frame.read == self.read) {
                self.frames.items[kept] = frame;
                kept += 1;
            };
            self.frames.shrinkRetainingCapacity(kept);
        }
        const frame = self.frames.addOne(self.allocator) catch return null;
        frame.* = .{ .window = window, .generation = runtime.SlabAllocator.generationOf(window), .read = self.read };
        return frame;
    }

    /// What the frame of `window` answered, where it answers that in this read: it did in it, or in one before since which the page around it stands still.
    fn current(self: *Reads, window: *const runtime.Instance) ?*Frame {
        const known = self.find(window) orelse return null;
        if (known.read == self.read) return known;
        const around = known.around orelse return null;
        const stands = style_engine.standsAround(window, &around) catch false;
        // (Others may have been asked for it.)
        const frame = self.find(window) orelse return null;
        if (!stands) {
            frame.again(self.read);
            return null;
        }
        frame.read = self.read;
        frame.between = 1;
        frame.checked = .{};
        return frame;
    }

    /// The first of the reads ends: how the pages around the frames stand that answered in it, for the next.
    fn standing(self: *Reads) void {
        var at: usize = 0;
        while (at < self.frames.items.len) : (at += 1) {
            const frame = &self.frames.items[at];
            if (frame.read != self.read or frame.around != null) continue;
            const window = frame.window;
            const tree = style_engine.treeAround(window) orelse continue;
            if (frame.tree != tree) {
                frame.tree = tree;
                frame.between = 1;
                frame.left = 0;
                continue;
            }
            if (frame.left != 0) {
                frame.left -= 1;
                continue;
            }
            frame.left = frame.between - 1;
            frame.between = @min(2 * frame.between, most_reads_between);
            const around = style_engine.pageAround(window) catch null;
            if (self.find(window)) |found| found.around = around;
        }
    }
};

/// A question to the frame that shows `window`: a read, or in one.
pub const Read = struct {
    reads: ?*Reads,
    window: *const runtime.Instance,

    pub fn begin(window: *const runtime.Instance) Read {
        const reads = runtime.BrowserScope.ofInstance(window).of(Reads) catch return .{ .reads = null, .window = window };
        if (reads.depth == 0) reads.read += 1;
        reads.depth += 1;
        return .{ .reads = reads, .window = window };
    }

    pub fn end(self: Read) void {
        const reads = self.reads orelse return;
        if (reads.depth == 1) reads.standing();
        reads.depth -= 1;
    }

    /// The answer that the frame gives in this read, or null: it is asked, and `keepViewport` has what it says.
    pub fn viewport(self: Read) ?Viewport {
        const reads = self.reads orelse return null;
        if (reads.current(self.window)) |frame| if (frame.viewport) |known| return known;
        reads.containers += 1;
        return null;
    }

    pub fn keepViewport(self: Read, answer: Viewport) void {
        if (answer == .unknown) return;
        const frame = (self.reads orelse return).frameOf(self.window) orelse return;
        frame.viewport = answer;
    }

    /// `viewport` for the color scheme.
    pub fn scheme(self: Read) ?Scheme {
        const frame = (self.reads orelse return null).current(self.window) orelse return null;
        return frame.scheme;
    }

    pub fn keepScheme(self: Read, answer: Scheme) void {
        const frame = (self.reads orelse return).frameOf(self.window) orelse return;
        frame.scheme = answer;
    }

    /// Whether the frame's document is shown, and is given what `seen` has: where not, the page around it is to be asked.
    pub fn sees(self: Read, seen: Seen) bool {
        const frame = (self.reads orelse return false).current(self.window) orelse return false;
        const kept = frame.seen orelse return false;
        return kept.width == seen.width and kept.height == seen.height and kept.is_dark == seen.is_dark;
    }

    pub fn keepSeen(self: Read, seen: Seen) void {
        const frame = (self.reads orelse return).frameOf(self.window) orelse return;
        frame.seen = seen;
    }

    /// `viewport` for whether the frame, and what it is in, is rendered.
    pub fn rendered(self: Read, skipped: Skipped) ?bool {
        const reads = self.reads orelse return null;
        if (reads.current(self.window)) |frame| if (frame.rendered.get(skipped)) |known| return known;
        reads.renderings += 1;
        return null;
    }

    pub fn keepRendered(self: Read, skipped: Skipped, answer: bool) void {
        const frame = (self.reads orelse return).frameOf(self.window) orelse return;
        frame.rendered.set(skipped, answer);
    }

    /// Debug: whether the answer `which` is one of an earlier read, and is to be compared with a new one: once in a read. What that asks counts for nobody
    /// (`Checking.end`).
    pub fn check(self: Read, comptime which: enum { viewport, scheme, rendered }) ?Checking {
        if (builtin.mode != .debug) return null;
        const reads = self.reads orelse return null;
        const frame = reads.find(self.window) orelse return null;
        if (frame.around == null or @field(frame.checked, @tagName(which))) return null;
        @field(frame.checked, @tagName(which)) = true;
        return .{ .reads = reads, .containers = reads.containers, .renderings = reads.renderings };
    }

    pub const Checking = struct {
        reads: *Reads,
        containers: u64,
        renderings: u64,

        pub fn end(self: Checking) void {
            self.reads.containers = self.containers;
            self.reads.renderings = self.renderings;
        }
    };
};
