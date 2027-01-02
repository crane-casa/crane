//! Implementation for HTMLCanvasElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const HTMLCanvasElement = interfaces.HTMLCanvasElement;
const engine = @import("engine");
const dom = @import("dom");
const same_object = @import("dom").same_object;
const reflection = @import("dom").reflection;
const html = @import("html");
const Bitmap = dom.image_bitmaps.Bitmap;
const CanvasHolder = dom.image_bitmaps.CanvasHolder;

const log = std.log.scoped(.html_canvas);

pub const State = HTMLCanvasElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// HTML 4.12.5: the canvas context mode (webgl, webgl2 and webgpu are not
/// modelled: getContext answers null for them).
const ContextMode = enum { none, @"2d", bitmaprenderer, placeholder };

/// A canvas's context mode and its rendering context. Its bitmap is the
/// context's output bitmap ("they are shared", the 2D context creation
/// algorithm step 4); with no context it is transparent black of the
/// width and height attributes' size, which nothing stores.
///
/// Kept by value in this interface's own State (runtime.OwnState), made with
/// the context: the State block takes it back whichever exit the canvas
/// leaves by. A canvas removed from its tree while nothing wrapped it - an
/// orphan nothing deinits - is reached by its Browser's final sweep, which
/// sends its context whole (`deinit`). A block of the arena of its own was
/// left once per orphaned canvas (lane orphanleak,
/// crane/cl-orphan-canvas.html), and with the per-block heap its context's
/// bitmap too (GH #411).
pub const InternalState = struct {
    /// The canvas's own steps, dispatched by kind (dom.node_steps).
    pub const node_steps: dom.node_steps.Steps = .{ .attribute_changed = .of(Stepped, attributeChangeSteps) };
    /// A canvas that never had a context is its attributes (dom.plain_teardown, dom.prepared_elements).
    pub const plain_teardown: dom.plain_teardown.Level = .nothing_until_made;

    mode: ContextMode = .none,
    /// The 2D context, made once and handed out by every getContext("2d"),
    /// which the canvas keeps for as long as its wrapper lives (a traced edge:
    /// same_object.KeptChild), as Blink's HTMLCanvasElement::Trace visits
    /// context_. Read through `context`.
    context_kept: same_object.KeptChild = .{},
    /// What a placeholder shows: the last frame of its OffscreenCanvas (dom.canvas_frames), OWNED. Null: none has come, and it is transparent black.
    shown: ?*Bitmap = null,
    /// The DOM memory of its Browser (runtime.BrowserScope.dom_memory), which has the pixels of `shown`: they are a node's. (Those of a context count with the context.)
    told: ?*runtime.gc.ExternalMemory = null,
    /// The size of that.
    size: [2]u32 = .{ 0, 0 },

    pub const embedded_in_state = true;

    /// The 2D context, while it lives: the end of the realm it was wrapped in
    /// frees it, bitmap and all, and the canvas can outlive that.
    fn context(self: *const InternalState) ?*runtime.Instance {
        return self.context_kept.get();
    }

    /// `frame`, which it takes, is what it shows from here on.
    fn show(self: *InternalState, frame: ?*Bitmap) void {
        if (self.told) |memory| {
            memory.add(runtime.gc.ExternalMemory.blockBytes(Bitmap.heldBytes(frame)));
            memory.sub(runtime.gc.ExternalMemory.blockBytes(Bitmap.heldBytes(self.shown)));
        }
        if (self.shown) |before| before.destroy();
        self.shown = frame;
    }

    /// What the state owns, with no canvas, realm or engine call: the final
    /// sweep's (`sweepRemaining`). The context, if it is still the one this
    /// canvas made, goes whole, as the canvas's own teardown sends it - its
    /// bitmap with it (GH #411: an orphan's 2D context kept its bitmap past
    /// its Browser's end).
    pub fn deinit(self: *InternalState) void {
        self.show(null);
        if (self.context()) |made| self.context_kept.releaseOwned(made);
    }
};

const Own = runtime.OwnState(State, InternalState);

/// The canvas's state, or null while it has none: it is in the none mode.
fn internalOf(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// `dom.teardown_sweeps`: the contexts of every canvas of `scope` no deinit
/// reached.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Own.deinitAllAndClear(scope);
}

/// The context's edge from its canvas.
const context_slot: engine.TracedSlot = .{ .name = "getContext" };

/// The size of the bitmap: of a placeholder its OffscreenCanvas's, as of the last frame, and of any other what its attributes say.
fn sizeOf(instance: *runtime.Instance) struct { u32, u32 } {
    if (shownSize(instance)) |size| return .{ size[0], size[1] };
    const width, const height = bitmapSize(instance);
    return .{ width, height };
}

fn shownSize(instance: *runtime.Instance) ?[2]u32 {
    const internal = internalOf(instance) orelse return null;
    return if (internal.mode == .placeholder) internal.size else null;
}

/// A frame of the OffscreenCanvas. "The placeholder canvas element's natural size will only be updated during the OffscreenCanvas's relevant agent's event loop's update the
/// rendering steps" (4.12.5.3): now. Its attributes say the new size too, as in Chrome and Firefox (web-platform-tests' offscreencanvas.resize.html): HTML has a page no other way to
/// hear of it.
fn showFrame(instance: *runtime.Instance, frame: *Bitmap) void {
    const internal = internalOf(instance) orelse return frame.destroy();
    if (internal.mode != .placeholder) return frame.destroy();
    internal.told = &runtime.BrowserScope.ofInstance(instance).dom_memory;
    internal.show(frame);
    const before = internal.size;
    internal.size = .{ frame.width, frame.height };
    if (before[0] != frame.width) reflection.set(u32, instance, .{ .name = "width", .default = 300 }, frame.width) catch {};
    if (before[1] != frame.height) reflection.set(u32, instance, .{ .name = "height", .default = 150 }, frame.height) catch {};
    looksOtherwise(instance);
    if (documentOf(instance)) |document| dom.paint_timing.mayShow(document);
}

/// The width and height content attributes' numeric values: the rules for
/// parsing non-negative integers, with the defaults 300 and 150 for a
/// missing or erroneous value - as their reflection reads them (a value
/// above 2147483647 is the default too).
fn bitmapSize(instance: *runtime.Instance) struct { u32, u32 } {
    const width = reflection.get(u32, instance, .{ .name = "width", .default = 300 }) catch 300;
    const height = reflection.get(u32, instance, .{ .name = "height", .default = 150 }) catch 150;
    return .{ width, height };
}

/// HTMLCanvasElement's own teardown: the generated chain runs HTMLElement's
/// after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Own.get(instance)) |internal| {
        // The context, if it is still the one this canvas made, loses its
        // state: script that still holds it gets InvalidStateError.
        internal.context_kept.endHandOut(instance, context_slot);
        internal.deinit();
    }
    Own.remove(instance);
}

/// The hooks this type owns: its width and height attributes' change steps
/// (they set the bitmap dimensions), and its bitmap as a 2D context's image
/// source.
pub fn installHooks() void {
    dom.attribute_change_steps.install("canvas", InternalState.node_steps.attribute_changed.?);
    dom.image_sources.installCanvasElement(canvasUsability, paintedBitmapOf, shownSize, showFrame);
    dom.teardown_sweeps.install(.element_types, &sweepRemaining);
}

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { width, height };

/// "Whenever the width and height content attributes are set, removed,
/// changed, or redundantly set to the value they already have": in the 2d
/// context mode, set bitmap dimensions to their numeric values; in none, do
/// nothing.
fn attributeChangeSteps(element: *runtime.Instance, _: Stepped, _: ?[]const u8, _: ?[]const u8) void {
    const internal = internalOf(element) orelse return;
    const context = internal.context() orelse return;
    const width, const height = bitmapSize(element);
    switch (internal.mode) {
        .none, .placeholder => {},
        .@"2d" => dom.image_sources.setBitmapDimensions(context, width, height) catch {},
        .bitmaprenderer => dom.image_sources.bitmapRenderer().resized(context, width, height) catch {},
    }
}

/// HTML "check the usability of the image argument" for a canvas: a zero
/// dimension is an InvalidStateError; otherwise its bitmap.
fn canvasUsability(instance: *runtime.Instance) dom.image_sources.Usability {
    const width, const height = sizeOf(instance);
    if (width == 0 or height == 0) return .invalid_state;
    tellWhoSees(instance);
    return .{ .good = bitmapOf(instance) };
}

/// The output bitmap of its 2D context, where that is what it shows.
fn outputBitmapOf(instance: *runtime.Instance) ?*dom.image_sources.OutputBitmap {
    const internal = internalOf(instance) orelse return null;
    if (internal.shown != null or internal.mode != .@"2d") return null;
    return dom.image_sources.outputBitmap(internal.context() orelse return null);
}

/// `outputBitmapOf`, for who paints the page.
fn paintedBitmapOf(instance: *runtime.Instance) ?*dom.image_sources.OutputBitmap {
    tellWhoSees(instance);
    return outputBitmapOf(instance);
}

/// Where somebody sees the tab (dom.frame_viewers), the context's bitmap says from here on when something is drawn on it. (Its context holds the element.)
fn tellWhoSees(instance: *runtime.Instance) void {
    const document = documentOf(instance) orelse return;
    if (!dom.frame_viewers.any(document)) return;
    const bitmap = outputBitmapOf(instance) orelse return;
    if (bitmap.shown_by == null) bitmap.shown_by = .{ .context = instance, .changed = looksOtherwise };
}

fn looksOtherwise(context: *anyopaque) void {
    dom.frame_viewers.looksOtherwise(documentOf(@ptrCast(@alignCast(context))) orelse return);
}

fn documentOf(instance: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_ownerDocument(instance) catch null;
}

/// This canvas element's bitmap: its context's output bitmap ("they are shared"), or with no context transparent black of the size that its attributes say, which
/// nothing stores (`pixels` empty): drawing it changes no pixel and keeps the target origin-clean.
fn bitmapOf(instance: *runtime.Instance) dom.image_sources.ImageSource {
    if (internalOf(instance)) |internal| if (internal.shown) |frame| return frame.source() else if (internal.context()) |context| switch (internal.mode) {
        .none, .placeholder => {},
        .@"2d" => if (dom.image_sources.outputBitmap(context)) |bitmap| return bitmap.source(),
        .bitmaprenderer => return dom.image_sources.bitmapRenderer().source(context),
    };
    const width, const height = sizeOf(instance);
    return .{ .width = width, .height = height, .pixels = &.{}, .alpha = .premultiplied, .origin_clean = true };
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// Getter for width: it reflects the width content attribute, default 300.
pub fn get_width(instance: *runtime.Instance) anyerror!u32 {
    return bitmapSize(instance)[0];
}

/// Getter for height: it reflects the height content attribute, default 150.
pub fn get_height(instance: *runtime.Instance) anyerror!u32 {
    return bitmapSize(instance)[1];
}

/// Setter for width: reflection of an unsigned long with the default 300 -
/// a value above 2147483647 sets the default. The attribute's change steps
/// set the bitmap dimensions. "When setting the value of the width or height
/// IDL attribute, if the context mode of the canvas element is set to
/// placeholder, the user agent must throw an "InvalidStateError"
/// DOMException and leave the attribute's value unchanged."
pub fn set_width(instance: *runtime.Instance, value: u32) anyerror!void {
    if (shownSize(instance) != null) return error.InvalidStateError;
    try reflection.set(u32, instance, .{ .name = "width", .default = 300 }, value);
}

/// Setter for height: as width's, with the default 150.
pub fn set_height(instance: *runtime.Instance, value: u32) anyerror!void {
    if (shownSize(instance) != null) return error.InvalidStateError;
    try reflection.set(u32, instance, .{ .name = "height", .default = 150 }, value);
}

/// Operation: captureStream
pub fn call_captureStream(instance: *runtime.Instance, frameRequestRate: webidl.Opt(f64)) anyerror!*runtime.Instance {
    _ = instance;
    _ = frameRequestRate;
    return error.NotImplemented;
}

/// Operation: getContext
/// Returns a rendering context for the canvas, or null if the contextId is not supported.
/// Per HTML spec: https://html.spec.whatwg.org/multipage/canvas.html#dom-canvas-getcontext
///
/// Not modelled, stated: the other context types, which answer null as an
/// unsupported value does.
pub fn call_getContext(instance: *runtime.Instance, contextId: runtime.DOMString, options: webidl.Opt(runtime.JSValue)) anyerror!?typedefs.RenderingContext {
    const kinds = std.StaticStringMap(ContextMode).initComptime(.{ .{ "2d", .@"2d" }, .{ "bitmaprenderer", .bitmaprenderer }, .{ "webgl", .none }, .{ "webgl2", .none }, .{ "webgpu", .none } });
    const asked = kinds.get(contextId.asSlice()) orelse return null;
    // Of a placeholder: "Throw an "InvalidStateError" DOMException", for each kind that there is.
    if (shownSize(instance) != null) return error.InvalidStateError;
    if (asked == .none) return null;
    const kept = if (internalOf(instance)) |internal| kept: {
        if (internal.mode == .none) break :kept null;
        // One of another kind: null.
        if (internal.mode != asked) return null;
        // "Return the same object as was returned the last time the method
        // was invoked with this same first argument."
        break :kept internal.context();
    } else null;
    const context = kept orelse made: {
        const width, const height = bitmapSize(instance);
        // 1. Let settings be the result of converting options to the
        //    dictionary type of the context's settings. (This can throw an
        //    exception.) Absent, options is null: every member its default.
        const context = if (asked == .@"2d") context: {
            const settings: dom.canvas_2d.Settings = if (options.wasPassed())
                try dom.canvas_2d.convertSettings(engine.currentRealm() orelse instance.ctx, options.getValue(), instance.ctx.allocator)
            else
                .{};
            const context = try interfaces.CanvasRenderingContext2D.init(instance.ctx.allocator, instance.ctx);
            errdefer interfaces.CanvasRenderingContext2D.deinit(context);
            try dom.image_sources.attachContext(context, instance, width, height, settings);
            break :context context;
        } else try interfaces.ImageBitmapRenderingContext.initWith(instance.ctx.allocator, instance.ctx, .{
            .canvas = instance,
            .width = width,
            .height = height,
            .alpha = try dom.canvas_2d.convertAlpha(engine.currentRealm() orelse instance.ctx, options.getOrDefault(.jsNull), instance.ctx.allocator),
        });
        const internal = internalOf(instance) orelse first: {
            const own = try Own.create(instance);
            own.* = .{};
            break :first own;
        };
        internal.context_kept.made(context);
        internal.mode = asked;
        tellWhoSees(instance);
        if (documentOf(instance)) |document| dom.paint_timing.mayShow(document);
        break :made context;
    };
    try internalOf(instance).?.context_kept.handOut(instance, context, context_slot);
    return if (asked == .@"2d") .{ .canvas_rendering_context2d = context } else .{ .image_bitmap_rendering_context = context };
}

/// What a file is made of; null for a canvas that has no pixels.
fn serializable(bitmap: dom.image_sources.ImageSource) ?dom.bitmap_serialization.Bitmap {
    if (bitmap.width == 0 or bitmap.height == 0) return null;
    return .{ .width = bitmap.width, .height = bitmap.height, .pixels = if (bitmap.pixels.len == 0) null else bitmap.pixels, .space = bitmap.space };
}

/// The `type` argument, when given (its IDL default "image/png" counts as
/// given: the serialization's PNG either way).
fn typeArgument(@"type": webidl.Opt(runtime.DOMString)) ?[]const u8 {
    if (!@"type".was_passed) return null;
    return @"type".value.asSlice();
}

/// HTML 4.12.5.5: "if quality is a Number in the range 0.0 to 1.0
/// inclusive, the user agent must treat quality as the desired quality
/// level. Otherwise, the user agent must use its default quality value" -
/// null. ("The use of type-testing here, instead of simply declaring quality
/// as a Web IDL double, is a historical artifact.")
fn qualityArgument(quality: webidl.Opt(runtime.JSValue)) ?f64 {
    if (!quality.was_passed) return null;
    return switch (quality.value) {
        .number => |n| if (n >= 0.0 and n <= 1.0) n else null,
        else => null,
    };
}

/// HTML 4.12.5.1, toDataURL(type, quality).
///
/// Spec: https://html.spec.whatwg.org/multipage/canvas.html#dom-canvas-todataurl
pub fn call_toDataURL(instance: *runtime.Instance, @"type": webidl.Opt(runtime.DOMString), quality: webidl.Opt(runtime.JSValue)) anyerror!runtime.USVString {
    const allocator = instance.ctx.allocator;
    const bitmap = bitmapOf(instance);
    // 1. "If this canvas element's bitmap's origin-clean flag is set to
    //    false, then throw a "SecurityError" DOMException."
    if (!bitmap.origin_clean) return error.SecurityError;
    // 2. "If this canvas element's bitmap has no pixels (i.e. either its
    //    horizontal dimension or its vertical dimension is zero), then
    //    return the string "data:,"."
    const pixels = serializable(bitmap) orelse return allocator.dupe(u8, "data:,");
    // 3. "Let file be a serialization of this canvas element's bitmap as a
    //    file, passing type and quality if given."
    const file = dom.bitmap_serialization.serialize(allocator, pixels, typeArgument(@"type"), qualityArgument(quality)) orelse {
        // 4. "If file is null, then return "data:,"."
        return allocator.dupe(u8, "data:,");
    };
    defer file.deinit(allocator);
    // 5. "Return a data: URL representing file."
    return dom.bitmap_serialization.dataUrl(allocator, &file);
}

/// HTML 4.12.5.1, toBlob(callback, type, quality).
///
/// Deviation, stated (the integrator's condition, 2026-11-12): step 4's
/// serialization runs "in parallel" in the spec, and here on the agent's
/// thread, before the call returns - as image decoding runs today. The task
/// that hands the Blob over is still queued, so script sees the same order.
/// TODO(platform thread pool): move the encode to the platform's thread
/// pool when it exists (queued by the integrator), with the copy of step 3
/// as its input.
///
/// Spec: https://html.spec.whatwg.org/multipage/canvas.html#dom-canvas-toblob
pub fn call_toBlob(instance: *runtime.Instance, _callback: callbacks.BlobCallback, @"type": webidl.Opt(runtime.DOMString), quality: webidl.Opt(runtime.JSValue)) anyerror!void {
    // The callback is BORROWED for the call: kept before anything can fail.
    const callback = _callback.keep();
    var callback_owned = true;
    defer if (callback_owned) callback.release();
    const allocator = instance.ctx.allocator;
    const bitmap = bitmapOf(instance);
    // 1. "If this canvas element's bitmap's origin-clean flag is set to
    //    false, then throw a "SecurityError" DOMException."
    if (!bitmap.origin_clean) return error.SecurityError;
    // 2-3. "Let result be null." "If this canvas element's bitmap has pixels
    //    ..., then set result to a copy of this canvas element's bitmap."
    // 4.1. "If result is non-null, then set result to a serialization of
    //    result as a file with type and quality if given" (stated above).
    const file: ?dom.bitmap_serialization.File = if (serializable(bitmap)) |pixels|
        dom.bitmap_serialization.serialize(allocator, pixels, typeArgument(@"type"), qualityArgument(quality))
    else
        null;
    var file_owned = true;
    defer if (file_owned) if (file) |f| f.deinit(allocator);

    // 4.2. "Queue an element task on the canvas blob serialization task
    //    source given the canvas element".
    const global = realmGlobal(instance.ctx) orelse return;
    if (instance.ctx.getOptionalEventLoop() == null) return error.InvalidStateError;
    const task = try allocator.create(BlobTask);
    task.* = .{
        .allocator = allocator,
        .global = global,
        .global_generation = runtime.SlabAllocator.generationOf(global),
        .callback = callback,
        .file = file,
    };
    callback_owned = false;
    file_owned = false;
    // The canvas's OWN relevant global names the task, the HTML text's
    // reading - not its node document's, as dom.element_tasks reads every
    // other element task ([ruling queuetask1-3]): Chrome 157 and 158,
    // Firefox 161 and Safari 27.0 all call back for a canvas of a
    // createHTMLDocument document and for one adopted into a frame that is
    // then removed (lane queuetask1's probe, 2026-12-03). It named the
    // canvas's node Document before, so both were dropped.
    runtime.global_tasks.queueGlobalTask(global, .canvas_blob_serialization, BlobTask.run, task, BlobTask.drop) catch BlobTask.drop(task);
}

/// The global of `realm`.
fn realmGlobal(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.getRealm() orelse return null;
    return @ptrCast(@alignCast(record.global_object orelse return null));
}

/// toBlob step 4.2's task: the file and the callback, OWNED until it runs
/// or is dropped. It keeps the canvas's relevant global, not the canvas: the
/// Blob is made in the canvas's relevant realm, and the canvas itself may be
/// gone by then (document.open removes it from its tree;
/// opening-the-input-stream/tasks.window.js "canvas.toBlob()").
const BlobTask = struct {
    allocator: std.mem.Allocator,
    global: *runtime.Instance,
    global_generation: u64,
    callback: engine.CallbackFunction,
    file: ?dom.bitmap_serialization.File,

    fn deinit(self: *BlobTask) void {
        self.callback.release();
        if (self.file) |file| file.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *BlobTask = @ptrCast(@alignCast(data.?));
        self.deinit();
    }

    fn run(data: ?*anyopaque) void {
        const self: *BlobTask = @ptrCast(@alignCast(data.?));
        defer self.deinit();
        // A realm that has gone runs nothing.
        if (runtime.SlabAllocator.generationOf(self.global) != self.global_generation) return;
        const realm = self.global.ctx;
        if (!realm.hasEngine()) return;
        // 4.2.1. "If result is non-null, then set result to a new Blob
        //    object, created in the relevant realm of this canvas element,
        //    representing result." Its type is the file's.
        const blob: ?*runtime.Instance = if (self.file) |*file| dom.blob_bytes.create(realm, file.bytes, file.mime()) catch |err| blk: {
            // Not modelled, stated: a Blob that cannot be made hands null
            // over, as a failed serialization does.
            log.debug("toBlob: the Blob was not made: {s}", .{@errorName(err)});
            break :blk null;
        } else null;
        // Wrapped, the Blob is its wrapper's; never wrapped, it is ours.
        const generation = if (blob) |b| runtime.SlabAllocator.generationOf(b) else 0;
        defer if (blob) |b| runtime.Instance.releaseIfUnwrapped(b, generation);
        // 4.2.2. "Invoke callback with « result » and "report"" - its
        // generated invoker converts the Blob? (null, or its wrapper).
        const returned = callbacks.call.BlobCallback.invoke(realm, &self.callback, .undefined, .{ .blob = blob }, .{
            .report = html.report_exception.realmReporter(realm),
        }, self.allocator) catch |err| {
            log.debug("toBlob: the callback was not invoked: {s}", .{@errorName(err)});
            return;
        };
        switch (returned) {
            .normal => |held| held.release(self.allocator),
            .throw => |thrown| thrown.release(),
        }
    }
};

/// Operation: transferControlToOffscreen (HTML 4.12.5).
///
/// Steps 2, 3, 5 and 6 - its size, its placeholder canvas element, its inherited language and its inherited direction - are what a transferred
/// OffscreenCanvas has of its data holder.
pub fn call_transferControlToOffscreen(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // 1. "If this canvas element's context mode is not set to none, throw an InvalidStateError DOMException."
    if (internalOf(instance)) |internal| if (internal.mode != .none) return error.InvalidStateError;
    const width, const height = bitmapSize(instance);
    const allocator = instance.ctx.allocator;
    const node = dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidStateError;
    const holder = try allocator.create(CanvasHolder);
    holder.* = .{
        .allocator = allocator,
        .width = width,
        .height = height,
        .direction = switch (html.form_associated.directionality(instance)) {
            .ltr => .ltr,
            .rtl => .rtl,
        },
    };
    errdefer holder.destroy();
    holder.language = try allocator.dupe(u8, dom.selector_matching.languageOf(node));
    holder.placeholder = try dom.canvas_frames.Placeholder.create(instance);
    const internal = internalOf(instance) orelse first: {
        const own = try Own.create(instance);
        own.* = .{};
        break :first own;
    };
    const offscreen = try interfaces.OffscreenCanvas.initWith(allocator, instance.ctx, .{ .transferred = holder });
    // 4. "Set this canvas element's context mode to placeholder."
    internal.mode = .placeholder;
    internal.size = .{ width, height };
    // 7. "Return offscreenCanvas."
    return offscreen;
}
