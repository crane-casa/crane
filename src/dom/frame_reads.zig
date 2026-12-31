//! What one read asks of the frames around a document, each of them once (GitHub #1373).
//!
//! The window of a frame is as large as its container's box (Window `childViewport`), and nothing in it is rendered where its container is not
//! (dom.style.engine `frameRendered`). For either answer the document around it has its styles and its layout made, which ask the same two things of its own
//! window, and more than once: one `innerHeight` in the innermost of eleven hidden frames took two seconds.
//!
//! The first such question begins a read, the ones that are asked on the way to its answer are in it, and what a frame answered in a read it answers to the
//! end of that. Nothing makes that another answer: no script runs in a read and no node moves, and before a frame has its answer the styles and the layout that
//! it is from are made. The next read asks everything again, so that there is no change of a container that somebody has to tell of.
//!
//! (In Blink, Gecko and WebKit a frame keeps the size that the layout of the page around it gave it - LocalFrameView, nsSubDocumentFrame, FrameView -, for they lay a
//! page out from the outside in, before script asks. Crane lays a document out when somebody asks.)

const std = @import("std");
const runtime = @import("runtime");

const Allocator = std.mem.Allocator;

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

/// The reads of the windows of one Browser, which are on its thread.
pub const Reads = struct {
    pub const scope_slot: runtime.BrowserScope.Slot = .frame_reads;

    allocator: Allocator,
    /// How many reads go on, each in the one before it.
    depth: usize = 0,
    /// The frames that were asked since the first of them began. As many as there are around a document.
    frames: std.ArrayList(Frame) = .empty,
    /// How often a container was asked for the size of its frame's window, and whether it is rendered (tests).
    containers: u64 = 0,
    renderings: u64 = 0,

    const Frame = struct {
        window: *const runtime.Instance,
        viewport: ?Viewport = null,
        rendered: std.enums.EnumArray(Skipped, ?bool) = .initFill(null),
        scheme: ?Scheme = null,
    };

    pub fn init(allocator: Allocator) Reads {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Reads) void {
        self.frames.deinit(self.allocator);
    }

    fn find(self: *const Reads, window: *const runtime.Instance) ?*Frame {
        for (self.frames.items) |*frame| if (frame.window == window) return frame;
        return null;
    }

    /// The place for what `window` answers; null without memory for it, which has it asked again.
    fn frameOf(self: *Reads, window: *const runtime.Instance) ?*Frame {
        if (self.find(window)) |known| return known;
        const frame = self.frames.addOne(self.allocator) catch return null;
        frame.* = .{ .window = window };
        return frame;
    }
};

/// A question to the frame that shows `window`: a read, or in one.
pub const Read = struct {
    reads: ?*Reads,
    window: *const runtime.Instance,

    pub fn begin(window: *const runtime.Instance) Read {
        const reads = runtime.BrowserScope.ofInstance(window).of(Reads) catch return .{ .reads = null, .window = window };
        reads.depth += 1;
        return .{ .reads = reads, .window = window };
    }

    pub fn end(self: Read) void {
        const reads = self.reads orelse return;
        reads.depth -= 1;
        if (reads.depth == 0) reads.frames.clearRetainingCapacity();
    }

    /// The answer that the frame gave in this read, or null: it is asked, and `keepViewport` has what it says.
    pub fn viewport(self: Read) ?Viewport {
        const reads = self.reads orelse return null;
        if (reads.find(self.window)) |frame| if (frame.viewport) |known| return known;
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
        const frame = (self.reads orelse return null).find(self.window) orelse return null;
        return frame.scheme;
    }

    pub fn keepScheme(self: Read, answer: Scheme) void {
        const frame = (self.reads orelse return).frameOf(self.window) orelse return;
        frame.scheme = answer;
    }

    /// `viewport` for whether the frame, and what it is in, is rendered.
    pub fn rendered(self: Read, skipped: Skipped) ?bool {
        const reads = self.reads orelse return null;
        if (reads.find(self.window)) |frame| if (frame.rendered.get(skipped)) |known| return known;
        reads.renderings += 1;
        return null;
    }

    pub fn keepRendered(self: Read, skipped: Skipped, answer: bool) void {
        const frame = (self.reads orelse return).frameOf(self.window) orelse return;
        frame.rendered.set(skipped, answer);
    }
};
