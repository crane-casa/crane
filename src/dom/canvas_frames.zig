//! The canvas element that shows what an OffscreenCanvas has on its bitmap (HTML 4.12.5, transferControlToOffscreen(); GitHub #243): its *placeholder canvas element*.
//!
//! "The bitmap of the OffscreenCanvas object is pushed to the placeholder canvas element as part of the OffscreenCanvas's relevant agent's event loop's update the rendering
//! steps" (4.12.5.3). The two may be of two agents, on two threads, and neither waits for the other: a frame is a copy of the bitmap, the newest one alone waits for the element,
//! and it is put there by a task of the element's agent. Drawing is kept as a list and painted when somebody asks (canvas_drawing.zig), and here nobody asks: so a canvas that is drawn on
//! all the time is painted and copied ten times in a second, not at each frame of a display that is not there, and what was drawn last is always among them.
//!
//! lint-impls: hook for HTMLCanvasElement, OffscreenCanvas
const std = @import("std");
const runtime = @import("runtime");
const platform = @import("platform");
const invariant = @import("invariant");
const image_bitmaps = @import("image_bitmaps.zig");
const image_sources = @import("image_sources.zig");

const Allocator = std.mem.Allocator;
const Bitmap = image_bitmaps.Bitmap;

/// The least time from one frame to the next.
const between_ms = 100;

/// The weak reference to the element, which an OffscreenCanvas holds, or the data holder of one that is on its way to another realm. Each has a count of its own, and any thread may.
pub const Placeholder = struct {
    /// Of memory that every thread may free, for as long as the sink is there.
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    /// The loop of the element's agent. Null: it has none (a context built for tests), and there is no other thread.
    sink: ?*runtime.TaskSink,
    /// Read by that agent alone.
    element: *runtime.Instance,
    generation: u64,
    mutex: std.Io.Mutex = .init,
    /// The newest frame, and a task is on its way that takes it. OWNED.
    frame: ?*Bitmap = null,

    /// Of `element`, on its own thread. One reference is the caller's.
    pub fn create(element: *runtime.Instance) error{OutOfMemory}!*Placeholder {
        const sink = element.ctx.task_sink;
        const allocator = if (sink) |its| its.allocator else element.ctx.allocator;
        const self = try allocator.create(Placeholder);
        self.* = .{
            .allocator = allocator,
            .sink = if (sink) |its| its.retain() else null,
            .element = element,
            .generation = runtime.SlabAllocator.generationOf(element),
        };
        return self;
    }

    pub fn retain(self: *Placeholder) *Placeholder {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Placeholder) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        if (self.frame) |frame| frame.destroy();
        const sink = self.sink;
        self.allocator.destroy(self);
        if (sink) |its| its.release();
    }

    /// `frame`, which it takes, is what the element shows from the next task on. Any thread.
    pub fn push(self: *Placeholder, frame: *Bitmap) void {
        const sink = self.sink orelse return self.show(frame);
        const before = self.swap(frame);
        // One that the element never came to see: the task that it was put there with takes this one.
        if (before) |old| return old.destroy();
        _ = sink.post(.{ .run = arrived, .drop = dropped, .data = self.retain(), .source = .bitmap });
    }

    fn swap(self: *Placeholder, frame: ?*Bitmap) ?*Bitmap {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        defer self.frame = frame;
        return self.frame;
    }

    fn arrived(data: ?*anyopaque) void {
        const self: *Placeholder = @ptrCast(@alignCast(data.?));
        defer self.release();
        self.show(self.swap(null) orelse return);
    }

    /// The element's loop has ended.
    fn dropped(data: ?*anyopaque) void {
        const self: *Placeholder = @ptrCast(@alignCast(data.?));
        self.release();
    }

    fn show(self: *Placeholder, frame: *Bitmap) void {
        const step = image_sources.installed().show_frame;
        if (runtime.SlabAllocator.generationOf(self.element) != self.generation or step == null) return frame.destroy();
        step.?(self.element, frame);
    }
};

/// What an OffscreenCanvas has that such an element belongs to: it sends the element what the canvas has on its bitmap.
pub const Frames = struct {
    allocator: Allocator,
    placeholder: *Placeholder,
    canvas: *runtime.Instance,
    /// A copy of the bitmap of `canvas`, in memory of the allocator; null where none could be had.
    copy: *const fn (canvas: *runtime.Instance, allocator: Allocator) ?*Bitmap,
    /// Something is drawn that has not been sent: the canvas lives until it is.
    waiting: ?struct { hold: runtime.ObjectHold, timer: runtime.TimerInterface, id: runtime.TimerId } = null,
    /// When the last one was sent, in ms.
    last: ?i64 = null,

    /// It takes `placeholder`, also on failure.
    pub fn create(canvas: *runtime.Instance, placeholder: *Placeholder, copy: @FieldType(Frames, "copy")) error{OutOfMemory}!*Frames {
        errdefer placeholder.release();
        const allocator = canvas.ctx.allocator;
        const self = try allocator.create(Frames);
        self.* = .{ .allocator = allocator, .placeholder = placeholder, .canvas = canvas, .copy = copy };
        return self;
    }

    /// The canvas goes, as its realm does where a frame still waits: nothing is held any more, and the element keeps what it has.
    pub fn end(self: *Frames) void {
        if (self.waiting) |waiting| invariant.assert(waiting.timer.clearTimeout(waiting.id), @src());
        self.placeholder.release();
        self.allocator.destroy(self);
    }

    /// The control of the element goes to another realm, with the data holder that has the placeholder from here on.
    pub fn take(self: *Frames) *Placeholder {
        const placeholder = self.placeholder;
        if (self.waiting) |waiting| {
            invariant.assert(waiting.timer.clearTimeout(waiting.id), @src());
            self.waiting = null;
            self.send();
            waiting.hold.give();
        }
        self.allocator.destroy(self);
        return placeholder;
    }

    /// For a bitmap, which says when something is drawn on it.
    pub fn watcher(self: *Frames) image_sources.OutputBitmap.Watcher {
        const step = struct {
            fn step(context: *anyopaque) void {
                changed(@ptrCast(@alignCast(context)));
            }
        }.step;
        return .{ .context = self, .changed = step };
    }

    /// The canvas has something else on its bitmap from now on, or another size.
    pub fn changed(self: *Frames) void {
        if (self.waiting != null) return;
        const timer = self.canvas.ctx.getOptionalTimer() orelse return self.send();
        const hold = runtime.ObjectHold.take(self.canvas) catch return;
        const since: i64 = if (self.last) |last| platform.monotonicMillis() - last else between_ms;
        const id = timer.setTimeoutOwned(@intCast(std.math.clamp(between_ms - since, 0, between_ms)), due, self, timersEnded);
        if (id == 0) {
            hold.give();
            return self.send();
        }
        self.waiting = .{ .hold = hold, .timer = timer, .id = id };
    }

    fn due(data: ?*anyopaque) void {
        const self: *Frames = @ptrCast(@alignCast(data.?));
        const hold = self.waiting.?.hold;
        self.waiting = null;
        self.send();
        hold.give();
    }

    fn timersEnded(data: ?*anyopaque) void {
        const self: *Frames = @ptrCast(@alignCast(data.?));
        // (The realm goes too, and with it what holds the canvas.)
        self.waiting = null;
    }

    fn send(self: *Frames) void {
        self.last = platform.monotonicMillis();
        self.placeholder.push(self.copy(self.canvas, self.placeholder.allocator) orelse return);
    }
};
